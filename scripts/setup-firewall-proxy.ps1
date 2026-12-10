# Run elevated. Allows the Caddy proxy (port 11435) from campus 133.42.0.0/16 and the lab LAN only.
$log = 'C:\Users\wakay\LocalAI\logs\setup-firewall-proxy.log'
Start-Transcript -Path $log -Force | Out-Null
try {
  $prog = 'C:\Users\wakay\LocalAI\bin\caddy.exe'
  # remove any rules Windows auto-created for caddy (e.g. a dismissed prompt that blocks it)
  Get-NetFirewallApplicationFilter -Program $prog -ErrorAction SilentlyContinue | Get-NetFirewallRule | Remove-NetFirewallRule
  Get-NetFirewallRule -Name 'LocalAI-Proxy-In' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
  New-NetFirewallRule -Name 'LocalAI-Proxy-In' -DisplayName 'LocalAI proxy (campus only)' -Direction Inbound -Action Allow `
    -Protocol TCP -LocalPort 11435 -Program $prog -Profile Any -RemoteAddress @('133.42.0.0/16', 'LocalSubnet') | Out-Null
  'SETUP-OK'
} catch { "SETUP-FAILED: $_" }
Stop-Transcript | Out-Null
