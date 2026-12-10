# Restart the LocalAI governor. It runs at boot under Task Scheduler (outside the desktop session),
# so it is restarted through the task; the new governor cleans up the old Ollama/Caddy processes itself.
Stop-ScheduledTask 'LocalAI Governor'
Start-Sleep 2
Start-ScheduledTask 'LocalAI Governor'
Start-ScheduledTask 'LocalAI InputMonitor' -ErrorAction SilentlyContinue
