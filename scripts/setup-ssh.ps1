# Run elevated. Installs OpenSSH Server, limits it to LAN + Tailscale, PowerShell as login shell.
$log = 'C:\Users\wakay\LocalAI\logs\setup-ssh.log'
Start-Transcript -Path $log -Force | Out-Null
try {
  $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*'
  if ($cap.State -ne 'Installed') { Add-WindowsCapability -Online -Name $cap.Name | Out-Null }

  # start once so the default config and host keys are generated
  Start-Service sshd; Stop-Service sshd

  $cfg = "$env:ProgramData\ssh\sshd_config"
  $c = Get-Content $cfg -Raw
  $c = $c -replace '(?m)^#?\s*PubkeyAuthentication .*$',   'PubkeyAuthentication yes'
  $c = $c -replace '(?m)^#?\s*PasswordAuthentication .*$', 'PasswordAuthentication yes'
  $c = $c -replace '(?m)^#?\s*AllowTcpForwarding .*$',     'AllowTcpForwarding yes'
  $c = $c -replace '(?m)^#?\s*GatewayPorts .*$',           'GatewayPorts no'
  if ($c -notmatch '(?m)^AllowTcpForwarding') { $c = "AllowTcpForwarding yes`r`n" + $c }
  Set-Content -Path $cfg -Value $c -Encoding ascii

  # keys for members of Administrators are read from here (wakay is one)
  $ak = "$env:ProgramData\ssh\administrators_authorized_keys"
  if (-not (Test-Path $ak)) { New-Item -ItemType File $ak | Out-Null }
  icacls $ak /inheritance:r /grant 'Administrators:F' /grant 'SYSTEM:F' | Out-Null

  New-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -PropertyType String -Force `
    -Value "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" | Out-Null

  $rule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
  if (-not $rule) { New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH Server (sshd)' -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow | Out-Null }
  Set-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -Enabled True -Profile Any -RemoteAddress @('LocalSubnet', '100.64.0.0/10')

  Set-Service sshd -StartupType Automatic
  Start-Service sshd
  'SETUP-OK'
} catch { "SETUP-FAILED: $_" }
Stop-Transcript | Out-Null
