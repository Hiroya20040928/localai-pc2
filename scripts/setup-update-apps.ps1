# Run elevated. Registers "LocalAI Update Apps" (winget, desktop session, elevated, hidden).
$log = 'C:\Users\wakay\LocalAI\logs\setup-update-apps.log'
Start-Transcript -Path $log -Force | Out-Null
try {
  $user = "$env:COMPUTERNAME\wakay"
  $ps   = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
  $logon = New-ScheduledTaskTrigger -AtLogOn -User $user; $logon.Delay = 'PT10M'
  $daily = New-ScheduledTaskTrigger -Daily -At '12:30'
  $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName 'LocalAI Update Apps' -Force -Settings $set -Trigger @($logon, $daily) `
    -Principal (New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest) `
    -Action (New-ScheduledTaskAction -Execute "$env:WINDIR\System32\conhost.exe" -Argument "--headless $ps -NoProfile -ExecutionPolicy Bypass -File `"C:\Users\wakay\LocalAI\update-apps.ps1`"") | Out-Null
  'SETUP-OK'
} catch { "SETUP-FAILED: $_" }
Stop-Transcript | Out-Null
