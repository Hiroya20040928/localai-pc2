# Continue the PC2 work in Claude Code after a reboot, without anyone logging on.
# Task "LocalAI Resume Claude" (at startup, S4U) runs this; it does nothing unless resume\pending.json exists.
# pending.json: { "session": "<session id>" | "", "prompt": "<text>", "cwd": "<dir>" }
#   session ""  -> a fresh one-off run (used to test that Claude Code works without logon)
$Root = 'C:\Users\wakay\LocalAI'
$dir  = Join-Path $Root 'resume'
$flag = Join-Path $dir 'pending.json'
$log  = Join-Path $Root 'logs\resume-claude.log'
function L($m) { Add-Content $log ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $m) -Encoding utf8 }
if (-not (Test-Path $flag)) { exit 0 }
$job = Get-Content $flag -Raw -Encoding utf8 | ConvertFrom-Json
Move-Item $flag (Join-Path $dir ("started-{0:yyyyMMdd-HHmmss}.json" -f (Get-Date))) -Force   # run once
# wait until the network and the AI stack are up
$deadline = (Get-Date).AddMinutes(10)
while ((Get-Date) -lt $deadline) {
  try { Invoke-RestMethod http://127.0.0.1:11436/gateway/health -TimeoutSec 5 | Out-Null; Invoke-WebRequest https://api.anthropic.com -UseBasicParsing -TimeoutSec 10 -ErrorAction SilentlyContinue | Out-Null; break }
  catch { if ($_.Exception.Response) { break }; Start-Sleep 15 }
}
$claude = 'C:\Users\wakay\.local\bin\claude.exe'
$args = @('-p', $job.prompt, '--permission-mode', 'auto', '--output-format', 'text')
if ($job.session) { $args = @('--resume', $job.session) + $args }
L "start (session=$($job.session))"
Set-Location $job.cwd
$out = Join-Path $Root ("logs\resume-claude-{0:yyyyMMdd-HHmmss}.txt" -f (Get-Date))
& $claude @args *> $out
L "end exit=$LASTEXITCODE output=$out"
