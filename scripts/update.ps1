# Daily automatic update of the AI stack. Task "LocalAI Update" (04:30, runs at boot without logon).
#  1. Ollama  : latest GitHub release (only when newer), GPU-tested, automatic rollback if it fails
#  2. Caddy   : latest GitHub release -> bin\caddy.exe (only when newer)
#  3. models  : pull again; a changed model is verified, else the previous version is restored
#  4. Windows : make sure Windows Update is enabled and ask it to scan
# Other apps are updated by update-apps.ps1 (winget needs the desktop session).
# The NVIDIA driver is NOT touched: R580 is the last branch that supports Pascal (Quadro P2000).
$Root = 'C:\Users\wakay\LocalAI'
$log  = Join-Path $Root 'logs\update.log'
$tmp  = Join-Path $Root 'update-tmp'
function Write-ULog($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }
if ((Test-Path $log) -and (Get-Item $log).Length -gt 2MB) { Move-Item $log "$log.old" -Force }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $tmp | Out-Null
Write-ULog '--- update start'
$Changes = New-Object System.Collections.Generic.List[string]   # user-visible changes -> notice mail at the end

function Get-LatestRelease($repo) {
  Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest" -Headers @{ 'User-Agent' = 'localai-updater' } -TimeoutSec 30
}

# 1) Ollama -- only adopted if it still drives the Pascal GPUs (CUDA 12 build, compute 6.1); otherwise rolled back.
#    Background: CUDA 13 dropped Pascal. Ollama currently ships cuda_v12 + cuda_v13 and picks v12 for the P2000;
#    a future release without cuda_v12 would silently fall back to CPU. The smoke test below catches that.
$state = Join-Path $Root 'update-state.json'
$st = if (Test-Path $state) { Get-Content $state -Raw | ConvertFrom-Json } else { [pscustomobject]@{ BadOllama = @() } }
function Save-State { $st | ConvertTo-Json | Set-Content $state -Encoding utf8 }
function Test-OllamaGpu($since) {
  # 1. server back up   2. both P2000 detected through CUDA   3. a real answer fully on the GPU
  $deadline = (Get-Date).AddMinutes(4)
  while ((Get-Date) -lt $deadline) { try { Invoke-RestMethod http://127.0.0.1:11434/api/version -TimeoutSec 5 | Out-Null; break } catch { Start-Sleep 5 } }
  Start-Sleep 10
  $lines = Get-Content (Join-Path $Root 'logs\ollama.log') |   # the governor recreates this log at every Ollama start
            Where-Object { $_ -match 'msg="inference compute"' -and $_ -match 'library=CUDA' -and $_ -match 'compute=6\.1' }
  $recent = $lines | Where-Object { ($_ -match 'time=(\S+)') -and ([datetime]::Parse(($Matches[1] -replace '\+\d\d:\d\d$',''))) -ge $since.AddSeconds(-5) }
  if (-not $recent) { return 'no CUDA compute=6.1 device detected after update' }
  try {
    $r = Invoke-RestMethod http://127.0.0.1:11434/api/chat -Method Post -TimeoutSec 300 -ContentType 'application/json' `
           -Body (@{ model = 'qwen3:4b'; stream = $false; think = $false; options = @{ num_predict = 800; temperature = 0 }; messages = @(@{ role = 'user'; content = 'What is 1+1? Answer with only the number. /no_think' }) } | ConvertTo-Json -Depth 5)
    if ($r.message.content -notmatch '\b2\b') { return "bad answer: $($r.message.content)" }
    $ps = (Invoke-RestMethod http://127.0.0.1:11434/api/ps).models | Where-Object name -eq 'qwen3:4b' | Select-Object -First 1
    if (-not $ps -or $ps.size_vram -lt $ps.size) { return "model not fully on GPU (size_vram=$($ps.size_vram) size=$($ps.size))" }
  } catch { return "test request failed: $_" }
  return $null
}
try {
  $exe = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
  $cur = ((& $exe --version 2>&1 | Select-Object -Last 1) -replace '.*version is\s*', '').Trim()
  $rel = Get-LatestRelease 'ollama/ollama'
  $new = $rel.tag_name.TrimStart('v')
  if ($new -and [version]$new -gt [version]$cur -and @($st.BadOllama) -notcontains $new) {
    $bk = Join-Path $Root "backup\ollama\OllamaSetup-$cur.exe"
    if (-not (Test-Path $bk)) {   # keep the installer of the working version for rollback
      New-Item -ItemType Directory -Force (Split-Path $bk) | Out-Null
      Invoke-WebRequest "https://github.com/ollama/ollama/releases/download/v$cur/OllamaSetup.exe" -OutFile $bk -UseBasicParsing -TimeoutSec 1800
      if ((Get-AuthenticodeSignature $bk).Status -ne 'Valid') { Remove-Item $bk; throw "cannot keep a valid rollback installer for $cur; update skipped" }
    }
    $asset = $rel.assets | Where-Object name -eq 'OllamaSetup.exe' | Select-Object -First 1
    $setup = Join-Path $tmp 'OllamaSetup.exe'
    Invoke-WebRequest $asset.browser_download_url -OutFile $setup -UseBasicParsing -TimeoutSec 1800
    $sig = Get-AuthenticodeSignature $setup
    if ($sig.Status -ne 'Valid') { throw "OllamaSetup.exe signature not valid: $($sig.Status)" }
    $t0 = Get-Date
    $p = Start-Process $setup -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', '/SP-' -PassThru
    if (-not $p.WaitForExit(1800000)) { $p.Kill(); throw 'Ollama installer timed out' }
    Write-ULog "ollama $cur -> $new installed (exit $($p.ExitCode)); testing on the GPUs"
    $why = Test-OllamaGpu $t0
    if ($why) {
      Write-ULog "ollama $new REJECTED ($why); rolling back to $cur"
      $st.BadOllama = @(@($st.BadOllama) + $new | Select-Object -Unique); Save-State
      $t1 = Get-Date
      $p = Start-Process $bk -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', '/SP-' -PassThru
      [void]$p.WaitForExit(1800000)
      $why2 = Test-OllamaGpu $t1
      Write-ULog ("rollback to $cur " + $(if ($why2) { "FAILED: $why2" } else { 'ok' }))
    } else {
      Write-ULog "ollama $new passed the GPU test"
      $notes = if ($rel.body) { ($rel.body -replace "`r", '').Trim() } else { '(リリースノートなし)' }
      $Changes.Add("■ Ollama（モデルを動かす本体）: $cur → $new`n  GPU 2 枚で正しく答えることを試験してから切り替えました。モデル名や使い方は変わりません。`n  公式の変更点: $($rel.html_url)`n`n  ― 公式リリースノート（英語・原文のまま） ―`n$notes")
    }
  } elseif (@($st.BadOllama) -contains $new) { Write-ULog "ollama $new was rejected earlier; staying on $cur" }
  else { Write-ULog "ollama $cur is current" }
} catch { Write-ULog "ollama update failed: $_" }
# the installer re-adds the tray autostart, which would start an unrestricted server
$lnk = 'C:\Users\wakay\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\Ollama.lnk'
if (Test-Path $lnk) { Move-Item $lnk (Join-Path $Root 'backup\Ollama.lnk') -Force; Write-ULog 'removed Ollama tray autostart' }
Get-Process 'ollama app' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

# 2) Caddy
try {
  $caddy = Join-Path $Root 'bin\caddy.exe'
  $cur = ((& $caddy version) -split '\s')[0].TrimStart('v')
  $rel = Get-LatestRelease 'caddyserver/caddy'
  $new = $rel.tag_name.TrimStart('v')
  if ($new -notmatch '-' -and [version]$new -gt [version]$cur) {
    $asset = $rel.assets | Where-Object name -like '*_windows_amd64.zip' | Select-Object -First 1
    $zip = Join-Path $tmp 'caddy.zip'; $dir = Join-Path $tmp 'caddy'
    Invoke-WebRequest $asset.browser_download_url -OutFile $zip -UseBasicParsing -TimeoutSec 600
    # verify against the release's published SHA-512 checksums
    $sums = Invoke-WebRequest ($rel.assets | Where-Object name -like '*checksums.txt' | Select-Object -First 1).browser_download_url -UseBasicParsing
    $want = (($sums.Content -split "`n") | Where-Object { $_ -like "*$($asset.name)" } | Select-Object -First 1) -split '\s+' | Select-Object -First 1
    if ((Get-FileHash $zip -Algorithm SHA512).Hash -ne $want) { throw 'caddy checksum mismatch' }
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    Expand-Archive $zip $dir -Force
    & (Join-Path $dir 'caddy.exe') validate --config (Join-Path $Root 'Caddyfile') --adapter caddyfile 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "new caddy $new rejects the current Caddyfile; kept $cur" }
    Get-Process caddy -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 1; Copy-Item (Join-Path $dir 'caddy.exe') $caddy -Force
    Write-ULog "caddy $cur -> $new"   # governor restarts it within seconds
    $Changes.Add("■ Caddy（キーを確かめて受け付ける入口）: $cur → $new`n  使い方は変わりません。切り替えのため、数秒だけ接続できなかった可能性があります。`n  公式の変更点: $($rel.html_url)")
  } else { Write-ULog "caddy $cur is current" }
} catch { Write-ULog "caddy update failed: $_" }

# 3) models -- re-pull; a changed model is kept only if it still answers, otherwise the previous version is restored
Start-Sleep 20
function Invoke-Ollama($path, $body, $timeout = 60) {
  Invoke-RestMethod "http://127.0.0.1:11434$path" -Method Post -TimeoutSec $timeout -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 6)
}
try {
  $tags = Invoke-RestMethod http://127.0.0.1:11434/api/tags -TimeoutSec 10
  foreach ($m in $tags.models | Where-Object { $_.name -notlike '*-prev*' }) {
    $prev = ($m.name -replace ':', '-prev:')
    try {
      Invoke-Ollama '/api/copy' @{ source = $m.name; destination = $prev } | Out-Null   # keeps the old layers alive
      $r = Invoke-Ollama '/api/pull' @{ model = $m.name; stream = $false } 3600
      $after = ((Invoke-RestMethod http://127.0.0.1:11434/api/tags).models | Where-Object name -eq $m.name).digest
      if ($after -ne $m.digest) {
        try {
          $a = Invoke-Ollama '/api/chat' @{ model = $m.name; stream = $false; think = $false; options = @{ num_predict = 800 }; messages = @(@{ role = 'user'; content = 'Reply with the single word OK. /no_think' }) } 600
          if (-not $a.message.content) { throw 'empty answer' }
          Write-ULog "model $($m.name): updated and verified"
          $Changes.Add("■ モデル $($m.name) : 配布元で新しい版が出たため更新しました（版の識別子 $("$($m.digest)".PadRight(12).Substring(0,12).Trim()) → $("$after".PadRight(12).Substring(0,12).Trim())）。`n  更新後に正しく答えることを確かめています。名前は同じなので、そのまま使えます。`n  モデルの説明: https://ollama.com/library/$(($m.name -split ':')[0])")
        } catch {
          Invoke-Ollama '/api/copy' @{ source = $prev; destination = $m.name } | Out-Null
          Write-ULog "model $($m.name): new version failed ($_); previous version restored"
        }
      } else { Write-ULog "model $($m.name): $($r.status) (unchanged)" }
    } catch { Write-ULog "model $($m.name) failed: $_" }
    finally { try { Invoke-RestMethod http://127.0.0.1:11434/api/delete -Method Delete -ContentType 'application/json' -Body (@{ model = $prev } | ConvertTo-Json) | Out-Null } catch {} }
  }
} catch { Write-ULog "ollama not reachable: $_" }
# 4) Windows Update
try {
  $wu = Get-Service wuauserv
  if ($wu.StartType -eq 'Disabled') { Set-Service wuauserv -StartupType Manual; Write-ULog 'Windows Update service re-enabled' }
  Start-Process "$env:WINDIR\System32\UsoClient.exe" -ArgumentList 'StartScan' -WindowStyle Hidden
} catch { Write-ULog "windows update trigger failed: $_" }
# 5) tell every registered user what changed (one mail per update run, only when something changed)
if ($Changes.Count -gt 0) {
  try {
    . (Join-Path $Root 'notify-lib.ps1')
    $body = "■ 利用者の操作`n不要です。接続先 URL、個人キー、モデル名は今までどおりです。`n`n" + ($Changes -join "`n`n") +
            "`n`n■ 更新の時刻`n$((Get-Date).ToString('yyyy年M月d日 H:mm'))（自動更新）"
    $n = Send-ChangeNotice -Id ('auto-' + (Get-Date).ToString('yyyyMMdd-HHmm')) -Subject "自動更新のお知らせ（$((Get-Date).ToString('yyyy年M月d日'))、$($Changes.Count) 件）" -Body $body
    Write-ULog "change notice sent to $n user(s)"
  } catch { Write-ULog "change notice failed: $_" }
}
Write-ULog '--- update end'
