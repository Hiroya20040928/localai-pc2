# Local AI resource governor for Ollama on 2x Quadro P2000.
#  Active mode (user at PC)  : GPU1 only (no display), BelowNormal priority, smaller context.
#  Idle mode   (away >= N s) : GPU0 + GPU1, larger context.
#  Safety: GPU temp / RAM limits unload models. Keeps PC awake only while AI is computing.
$ErrorActionPreference = 'Continue'
$Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$CfgPath = Join-Path $Root 'config.json'
$LogDir  = Join-Path $Root 'logs'
$LogPath = Join-Path $LogDir 'governor.log'
$Status  = Join-Path $Root 'status.json'
$Ollama  = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'
New-Item -ItemType Directory -Force $LogDir | Out-Null

$mutex = New-Object System.Threading.Mutex($false, 'Local\LocalAIGovernor')
if (-not $mutex.WaitOne(0)) { exit 0 }

Add-Type @'
using System; using System.Runtime.InteropServices;
public static class LocalAINative {
  [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
}
'@

# The governor starts at boot (no desktop). input-monitor.ps1 runs while someone is logged on
# and writes input.json every second. Missing or stale => nobody at the desktop => idle.
$InputFile = Join-Path $Root 'input.json'
function Get-UserIdleSeconds {
  try {
    $i = [IO.File]::ReadAllText($InputFile) | ConvertFrom-Json
    if (([DateTime]::UtcNow - [DateTime]::Parse($i.utc).ToUniversalTime()).TotalSeconds -le 10) { return [double]$i.idleSec }
  } catch {}
  return 999999999   # nobody logged on
}

function Write-Log($msg) {
  if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 5MB) { Move-Item $LogPath "$LogPath.old" -Force }
  Add-Content -Path $LogPath -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg) -Encoding utf8
}

$script:cfgStamp = $null
function Get-Config {
  $t = (Get-Item $CfgPath).LastWriteTimeUtc
  if ($t -ne $script:cfgStamp) {
    try {
      $new = Get-Content $CfgPath -Raw -Encoding utf8 | ConvertFrom-Json
      if ($script:cfg -and (($script:cfg.Active, $script:cfg.Idle | ConvertTo-Json -Depth 4 -Compress) -ne ($new.Active, $new.Idle | ConvertTo-Json -Depth 4 -Compress))) {
        if (-not $script:restartRequested) { $script:restartRequested = 'idle' }   # apply new mode params when not busy
      }
      $script:cfg = $new; $script:cfgStamp = $t; Write-Log "config loaded"
    } catch { Write-Log "config parse error: $_" }
  }
  $script:cfg
}

function Get-GpuInfo {
  $rows = & nvidia-smi --query-gpu=index,uuid,utilization.gpu,temperature.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>$null
  foreach ($r in $rows) {
    $c = $r -split ',\s*'
    [pscustomobject]@{ Index=[int]$c[0]; Uuid=$c[1]; Util=[int]$c[2]; Temp=[int]$c[3]; MemUsed=[int]$c[4]; MemTotal=[int]$c[5] }
  }
}

function Get-RamPercent {
  $os = Get-CimInstance Win32_OperatingSystem
  [math]::Round(100 * (1 - $os.FreePhysicalMemory / $os.TotalVisibleMemorySize), 1)
}

function Get-Api($path) {
  try { Invoke-RestMethod -Uri "http://$($cfg.Host)$path" -TimeoutSec 3 } catch { $null }
}

function Unload-AllModels($reason) {
  $ps = Get-Api '/api/ps'
  foreach ($m in @($ps.models)) {
    try {
      Invoke-RestMethod -Uri "http://$($cfg.Host)/api/generate" -Method Post -TimeoutSec 10 `
        -Body (@{ model = $m.name; keep_alive = 0 } | ConvertTo-Json) -ContentType 'application/json' | Out-Null
      Write-Log "unloaded $($m.name): $reason"
    } catch { Write-Log "unload failed $($m.name): $_" }
  }
}

function Get-OllamaProcs {
  $dir = Split-Path $Ollama
  # Path can be unreadable for processes left over from an earlier logon session: treat those as ours too
  Get-Process -Name ollama, llama-server -ErrorAction SilentlyContinue | Where-Object { -not $_.Path -or $_.Path -like "$dir*" }
}

function Set-OllamaPriority {
  Get-OllamaProcs | ForEach-Object {
    try { if ($_.PriorityClass -ne 'BelowNormal') { $_.PriorityClass = 'BelowNormal' } } catch {}
  }
}

# Ollama started by anything but this governor (tray app, CLI auto-start) has no GPU limits.
function Test-RogueOllama {
  if (Get-Process -Name 'ollama app' -ErrorAction SilentlyContinue) { return $true }
  $procs = Get-CimInstance Win32_Process -Filter "Name='ollama.exe'"
  [bool]($procs | Where-Object { $_.ProcessId -ne $script:servePid -and $_.CommandLine -match '\sserve(\s|$)' })
}

# In use = GPU computing, or a client connected (pull, streaming reply, agent session)
function Test-AiClients {
  $port = [int]($cfg.Host -split ':')[-1]
  [bool](Get-NetTCPConnection -LocalPort $port -State Established -ErrorAction SilentlyContinue)
}

function Stop-Ollama {
  Get-Process -Name 'ollama app' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Get-OllamaProcs | Stop-Process -Force -ErrorAction SilentlyContinue
  for ($i = 0; $i -lt 20 -and (Get-OllamaProcs); $i++) { Start-Sleep -Milliseconds 250 }
}

function Start-Ollama($mode, $gpus) {
  $p = $cfg.$mode
  $uuids = ($gpus | Where-Object { $p.Gpus -contains $_.Index } | ForEach-Object Uuid) -join ','
  $env:CUDA_VISIBLE_DEVICES     = $uuids
  $env:OLLAMA_HOST              = $cfg.Host
  $env:OLLAMA_MODELS            = $cfg.ModelsDir
  $env:OLLAMA_CONTEXT_LENGTH    = [string]$p.ContextLength
  $env:OLLAMA_KEEP_ALIVE        = $p.KeepAlive
  $env:OLLAMA_NUM_PARALLEL      = [string]$p.NumParallel
  $env:OLLAMA_MAX_LOADED_MODELS = '1'
  $env:OLLAMA_FLASH_ATTENTION   = '1'
  $env:OLLAMA_KV_CACHE_TYPE     = 'q8_0'
  # Vulkan ignores CUDA_VISIBLE_DEVICES and would expose the display GPU0: CUDA only.
  $env:OLLAMA_VULKAN            = '0'
  $env:GGML_VK_VISIBLE_DEVICES  = '-1'
  New-Item -ItemType Directory -Force $cfg.ModelsDir | Out-Null
  $out = Join-Path $LogDir 'ollama.out.log'; $err = Join-Path $LogDir 'ollama.log'
  $proc = Start-Process -FilePath $Ollama -ArgumentList 'serve' -WindowStyle Hidden -PassThru `
            -RedirectStandardOutput $out -RedirectStandardError $err
  try { $proc.PriorityClass = 'BelowNormal' } catch {}   # runners inherit BelowNormal
  $script:servePid = $proc.Id
  Write-Log "ollama serve started: mode=$mode gpus=$($p.Gpus -join ',') ctx=$($p.ContextLength) pid=$($proc.Id)"
}

$Caddy     = Join-Path $Root 'bin\caddy.exe'
$Caddyfile = Join-Path $Root 'Caddyfile'
function Confirm-Caddy {
  if (-not (Test-Path $Caddyfile) -or -not (Test-Path $Caddy)) { return }
  if ($script:caddyPid -and (Get-Process -Id $script:caddyPid -ErrorAction SilentlyContinue)) { return }
  Get-Process -Name caddy -ErrorAction SilentlyContinue | Where-Object { -not $_.Path -or $_.Path -eq $Caddy } | Stop-Process -Force
  $p = Start-Process -FilePath $Caddy -ArgumentList 'run', '--config', "`"$Caddyfile`"", '--adapter', 'caddyfile' `
         -WindowStyle Hidden -PassThru -RedirectStandardError (Join-Path $LogDir 'caddy.log') -RedirectStandardOutput (Join-Path $LogDir 'caddy.out.log')
  try { $p.PriorityClass = 'BelowNormal' } catch {}
  $script:caddyPid = $p.Id
  Write-Log "caddy started pid=$($p.Id)"
}

function Confirm-Gateway {
  # AI gateway (Python). Caddy falls back to Ollama while it is down, so this is best-effort.
  $gw = Join-Path $Root 'gateway\gateway.py'
  $py = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'
  if (-not (Test-Path $gw) -or -not (Test-Path $py)) { return }
  if ($script:gatewayPid -and (Get-Process -Id $script:gatewayPid -ErrorAction SilentlyContinue)) { return }
  if ($script:gatewayNext -and (Get-Date) -lt $script:gatewayNext) { return }
  $script:gatewayNext = (Get-Date).AddSeconds(30)   # back-off if it keeps crashing
  # adopt an already running gateway (e.g. after a governor restart)
  $existing = Get-CimInstance Win32_Process -Filter "Name='python.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like '*gateway\gateway.py*' } | Select-Object -First 1
  if ($existing) {
    # replace a gateway that is older than its code (the gateway also restarts itself on code changes)
    $codeTime = @((Get-Item $gw).LastWriteTime, (Get-Item (Join-Path $Root 'gateway\tools_worker.py')).LastWriteTime) | Sort-Object | Select-Object -Last 1
    if ($existing.CreationDate -lt $codeTime) {
      Stop-Process -Id $existing.ProcessId -Force -ErrorAction SilentlyContinue
      Write-Log "gateway pid=$($existing.ProcessId) older than its code; replaced"
      Start-Sleep 1
    } else { $script:gatewayPid = $existing.ProcessId; return }
  }
  $p = Start-Process -FilePath $py -ArgumentList "`"$gw`"" -WindowStyle Hidden -PassThru `
         -RedirectStandardError (Join-Path $LogDir 'gateway.err.log') -RedirectStandardOutput (Join-Path $LogDir 'gateway.out.log')
  $script:gatewayPid = $p.Id
  Write-Log "gateway started pid=$($p.Id)"
}

function Get-DiskFreeGB {
  $drive = (Split-Path -Qualifier $cfg.ModelsDir).TrimEnd(':')
  [math]::Round((Get-PSDrive $drive).Free / 1GB, 1)
}

. (Join-Path $Root 'admin.ps1')
. (Join-Path $Root 'portal.ps1')

# ---- main loop ----
$cfg = Get-Config
$mode = $null; $pendingSince = $null; $gpu0Calm = 0; $awake = $false; $diskTripped = $false
Write-Log "governor started"
Start-AdminListener
while ($true) {
  Confirm-Caddy
  Confirm-Gateway
  $cfg  = Get-Config
  $gpus = @(Get-GpuInfo)
  $idleS = Get-UserIdleSeconds
  $g0 = $gpus | Where-Object Index -eq 0

  # GPU0 heavy use while no input (video, rendering) still counts as "PC in use"
  if ($g0 -and $mode -ne 'Idle' -and $g0.Util -ge $cfg.Gpu0BusyPercent) { $gpu0Calm = 0 } else { $gpu0Calm++ }

  $want = switch ($cfg.ForceMode) {
    'active' { 'Active' } 'idle' { 'Idle' }
    default  { if ($idleS -ge $cfg.IdleSeconds -and $gpu0Calm -ge 5) { 'Idle' } else { 'Active' } }
  }

  $aiGpus = if ($mode) { $gpus | Where-Object { $cfg.$mode.Gpus -contains $_.Index } } else { @() }
  $gpuBusy = [bool]($aiGpus | Where-Object { $_.Util -ge $cfg.AiBusyPercent })
  $aiBusy  = $gpuBusy -or (Test-AiClients)
  $alive   = [bool]($script:servePid -and (Get-Process -Id $script:servePid -ErrorAction SilentlyContinue))

  if (-not $alive -or -not $mode -or (Test-RogueOllama)) {
    if ($mode) { Write-Log "ollama missing or foreign instance found; restarting" }
    Stop-Ollama; Start-Ollama $want $gpus; $mode = $want; $pendingSince = $null
  } elseif ($want -ne $mode) {
    # Never interrupt work to scale up. Scaling down (user returned) waits at most MaxSwitchWaitSeconds.
    if (-not $pendingSince) { $pendingSince = Get-Date }
    $waited = ((Get-Date) - $pendingSince).TotalSeconds
    if (-not $aiBusy -or ($want -eq 'Active' -and $waited -ge $cfg.MaxSwitchWaitSeconds)) {
      Write-Log "switch $mode -> $want (idle=$([int]$idleS)s busy=$aiBusy waited=$([int]$waited)s)"
      Stop-Ollama; Start-Ollama $want $gpus; $mode = $want; $pendingSince = $null
    }
  } else { $pendingSince = $null }

  # remote restart request or changed mode parameters
  if ($script:restartRequested -and ($script:restartRequested -eq 'now' -or -not $aiBusy)) {
    Write-Log "restarting ollama ($($script:restartRequested))"
    Stop-Ollama; Start-Ollama $mode $gpus; $script:restartRequested = $null
  }

  # disk guard: a remote pull must not fill the system drive. Restart aborts running downloads.
  $diskFree = Get-DiskFreeGB
  if (-not $diskTripped -and $diskFree -lt $cfg.MinFreeGB) {
    Write-Log "disk free $diskFree GB < $($cfg.MinFreeGB) GB: aborting downloads"
    Stop-Ollama; Start-Ollama $mode $gpus; $diskTripped = $true
  } elseif ($diskTripped -and $diskFree -ge $cfg.MinFreeGB + 5) { $diskTripped = $false }

  Set-OllamaPriority

  # safety limits
  $hot = $gpus | Where-Object { $_.Temp -ge $cfg.GpuTempLimitC }
  if ($hot) { Unload-AllModels "GPU$($hot[0].Index) temp $($hot[0].Temp)C" }
  $ram = Get-RamPercent
  if ($ram -ge $cfg.RamLimitPercent) { Unload-AllModels "RAM $ram%" }

  # keep the system awake only while AI is actually computing
  if ($gpuBusy -and -not $awake) { [void][LocalAINative]::SetThreadExecutionState(0x80000001); $awake = $true }
  elseif (-not $gpuBusy -and $awake) { [void][LocalAINative]::SetThreadExecutionState(0x80000000); $awake = $false }

  @{ time = (Get-Date).ToString('s'); mode = $mode; want = $want; userIdleSec = [int]$idleS; aiBusy = $aiBusy; ramPercent = $ram
     diskFreeGB = $diskFree; diskGuardTripped = $diskTripped; restartPending = $script:restartRequested
     gpus = @($gpus | ForEach-Object { @{ index = $_.Index; util = $_.Util; temp = $_.Temp; memUsedMiB = $_.MemUsed } }) } |
    ConvertTo-Json -Depth 4 | Set-Content -Path $Status -Encoding utf8

  # sleep in short slices so admin requests are answered promptly
  $until = (Get-Date).AddSeconds($cfg.PollSeconds)
  while ((Get-Date) -lt $until) { Invoke-AdminPoll; Start-Sleep -Milliseconds 100 }
}
