# Daily automatic update of the AI stack. Task "LocalAI Update" (04:30, runs at boot without logon).
#  1. Ollama  : latest GitHub release, silent install (only when newer)
#  2. Caddy   : latest GitHub release -> bin\caddy.exe (only when newer)
#  3. models  : pull again (only changed layers are downloaded)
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

function Get-LatestRelease($repo) {
  Invoke-RestMethod "https://api.github.com/repos/$repo/releases/latest" -Headers @{ 'User-Agent' = 'localai-updater' } -TimeoutSec 30
}

# 1) Ollama
try {
  $exe = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
  $cur = ((& $exe --version 2>&1 | Select-Object -Last 1) -replace '.*version is\s*', '').Trim()
  $rel = Get-LatestRelease 'ollama/ollama'
  $new = $rel.tag_name.TrimStart('v')
  if ($new -and [version]$new -gt [version]$cur) {
    $asset = $rel.assets | Where-Object name -eq 'OllamaSetup.exe' | Select-Object -First 1
    $setup = Join-Path $tmp 'OllamaSetup.exe'
    Invoke-WebRequest $asset.browser_download_url -OutFile $setup -UseBasicParsing -TimeoutSec 1800
    $sig = Get-AuthenticodeSignature $setup
    if ($sig.Status -ne 'Valid') { throw "OllamaSetup.exe signature not valid: $($sig.Status)" }
    $p = Start-Process $setup -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES', '/SP-' -PassThru
    if (-not $p.WaitForExit(1800000)) { $p.Kill(); throw 'Ollama installer timed out' }
    Write-ULog "ollama $cur -> $new (exit $($p.ExitCode))"   # governor restarts the server with its limits
  } else { Write-ULog "ollama $cur is current" }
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
  } else { Write-ULog "caddy $cur is current" }
} catch { Write-ULog "caddy update failed: $_" }

# 3) models
Start-Sleep 20
try {
  $tags = Invoke-RestMethod http://127.0.0.1:11434/api/tags -TimeoutSec 10
  foreach ($m in $tags.models) {
    try {
      $r = Invoke-RestMethod http://127.0.0.1:11434/api/pull -Method Post -TimeoutSec 3600 -ContentType 'application/json' `
             -Body (@{ model = $m.name; stream = $false } | ConvertTo-Json)
      Write-ULog "model $($m.name): $($r.status)"
    } catch { Write-ULog "model $($m.name) failed: $_" }
  }
} catch { Write-ULog "ollama not reachable: $_" }

# 4) Windows Update
try {
  $wu = Get-Service wuauserv
  if ($wu.StartType -eq 'Disabled') { Set-Service wuauserv -StartupType Manual; Write-ULog 'Windows Update service re-enabled' }
  Start-Process "$env:WINDIR\System32\UsoClient.exe" -ArgumentList 'StartScan' -WindowStyle Hidden
} catch { Write-ULog "windows update trigger failed: $_" }
Write-ULog '--- update end'
