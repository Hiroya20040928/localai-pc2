# Updates every winget-managed app. Task "LocalAI Update Apps": at logon (+10 min) and daily 12:30,
# in the desktop session (winget does not work in the boot-time session). Runs elevated, no window.
$Root = 'C:\Users\wakay\LocalAI'
$log  = Join-Path $Root 'logs\update.log'
function Write-ULog($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }
Write-ULog '--- apps update start'
$winget = "$env:LOCALAPPDATA\Microsoft\WindowsApps\winget.exe"
$outFile = Join-Path $Root 'logs\winget-last.log'
$p = Start-Process $winget -ArgumentList 'upgrade', '--all', '--silent', '--disable-interactivity', '--accept-package-agreements', '--accept-source-agreements' `
       -PassThru -WindowStyle Hidden -RedirectStandardOutput $outFile
if (-not $p.WaitForExit(2700000)) { $p.Kill(); Write-ULog 'winget timed out after 45 min' }
else { Write-ULog ("winget exit $($p.ExitCode): " + ((Get-Content $outFile | Where-Object { $_ -match 'Successfully|失敗|成功|No installed package|No available upgrade|利用可能なアップグレード' }) -join ' / ')) }

# re-apply LocalAI fixes if Ollama or Caddy were among the upgrades
$lnk = 'C:\Users\wakay\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup\Ollama.lnk'
if (Test-Path $lnk) { Move-Item $lnk (Join-Path $Root 'backup\Ollama.lnk') -Force; Write-ULog 'removed Ollama tray autostart' }
Get-Process 'ollama app' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Write-ULog '--- apps update end'
