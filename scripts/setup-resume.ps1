# Register task "LocalAI Resume Claude": at startup (3 min delay), as wakay without logon (S4U). Run elevated.
$log = 'C:\Users\wakay\LocalAI\logs\setup-resume.log'
try {
  $a = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Users\wakay\LocalAI\resume-claude.ps1"' -WorkingDirectory 'C:\Users\wakay\LocalAI'
  $t = New-ScheduledTaskTrigger -AtStartup; $t.Delay = 'PT3M'
  $p = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\wakay" -LogonType S4U -RunLevel Limited
  $s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 72) -StartWhenAvailable
  Register-ScheduledTask -TaskName 'LocalAI Resume Claude' -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null
  Add-Content $log "$(Get-Date -Format s) registered" -Encoding utf8
} catch { Add-Content $log "$(Get-Date -Format s) FAILED: $_" -Encoding utf8 }
