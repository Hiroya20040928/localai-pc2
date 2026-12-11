# Send a change notice written by hand.
#   notify.ps1 -File notices\<name>.txt -To you@g.wakayama-u.jp   test: only to that address
#   notify.ps1 -File notices\<name>.txt -All                      everyone registered (once per notice)
# Notice file (UTF-8): first line = subject, the rest = body. The file name is the notice id.
param([Parameter(Mandatory)][string]$File, [string]$To, [switch]$All)
$ErrorActionPreference = 'Stop'
. 'C:\Users\wakay\LocalAI\notify-lib.ps1'
if (-not (Test-Path $File)) { $File = Join-Path $NotifyRoot $File }
$lines = Get-Content $File -Encoding utf8
$id = [IO.Path]::GetFileNameWithoutExtension($File)
$subject = $lines[0].Trim()
$body = ($lines | Select-Object -Skip 1) -join "`n"
if ($To) { $n = Send-ChangeNotice -Id $id -Subject $subject -Body $body -To $To }
elseif ($All) { $n = Send-ChangeNotice -Id $id -Subject $subject -Body $body }
else { throw 'give -To <address> for a test, or -All to send to every registered user' }
"sent: $n"
