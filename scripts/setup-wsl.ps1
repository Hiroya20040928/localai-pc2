# Enable WSL 2 (needed for the isolated Python sandbox). Run elevated. Takes effect after a reboot.
$log = 'C:\Users\wakay\LocalAI\logs\setup-wsl.log'
function L($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }
L 'SETUP-START'
foreach ($f in 'Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform') {
  try { $r = Enable-WindowsOptionalFeature -Online -FeatureName $f -All -NoRestart; L "$f enabled (restart needed: $($r.RestartNeeded))" }
  catch { L "$f FAILED: $_" }
}
try { $o = & wsl.exe --update 2>&1 | Out-String; L ("wsl --update: " + ($o -replace "`0", '').Trim()) } catch { L "wsl --update failed: $_" }
L 'SETUP-END'
