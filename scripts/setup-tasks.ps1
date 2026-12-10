# Run elevated. Boot-time start without logon, input monitor at logon, daily auto-update, Funnel.
$log = 'C:\Users\wakay\LocalAI\logs\setup-tasks.log'
Start-Transcript -Path $log -Force | Out-Null
try {
  $user = "$env:COMPUTERNAME\wakay"
  $ps   = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
  $root = 'C:\Users\wakay\LocalAI'

  # stop the old logon-based governor and everything it started
  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -like '*LocalAI\governor.ps1*' | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  Get-Process 'ollama app', ollama, llama-server, caddy -ErrorAction SilentlyContinue | Where-Object { $_.Path -like 'C:\Users\wakay\*' } | Stop-Process -Force
  Unregister-ScheduledTask -TaskName 'LocalAI Governor' -Confirm:$false -ErrorAction SilentlyContinue

  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
           -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
  # 1) governor: at boot, no logon needed (S4U = runs as wakay without storing a password)
  Register-ScheduledTask -TaskName 'LocalAI Governor' -Settings $set `
    -Trigger (New-ScheduledTaskTrigger -AtStartup) `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Limited) `
    -Action (New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\governor.ps1`"") | Out-Null

  # 2) input monitor: in the desktop session while logged on
  Register-ScheduledTask -TaskName 'LocalAI InputMonitor' -Settings $set -Force `
    -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $user) `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited) `
    -Action (New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless $ps -NoProfile -ExecutionPolicy Bypass -File `"$root\input-monitor.ps1`"") | Out-Null

  # 3) daily update 04:30 (runs later if the PC was off), elevated for machine-wide installers
  $uset = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName 'LocalAI Update' -Settings $uset -Force `
    -Trigger (New-ScheduledTaskTrigger -Daily -At '04:30') `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType S4U -RunLevel Highest) `
    -Action (New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$root\update.ps1`"") | Out-Null

  Start-ScheduledTask 'LocalAI Governor'
  Start-ScheduledTask 'LocalAI InputMonitor'

  # Tailscale: public HTTPS -> Caddy, and keep Tailscale itself updated
  $ts = 'C:\Program Files\Tailscale\tailscale.exe'
  & $ts set --auto-update 2>&1
  & $ts funnel --bg 11435 2>&1
  & $ts funnel status 2>&1
  'SETUP-OK'
} catch { "SETUP-FAILED: $_" }
Stop-Transcript | Out-Null
