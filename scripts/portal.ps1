# Self-service personal API keys for university members, dot-sourced by governor.ps1.
#   GET  /portal                 form: name + university e-mail
#   POST /portal/request         sends a one-time confirmation link to that e-mail
#   GET  /portal/confirm?t=...   page with a button (mail scanners only GET, so keys are not burned)
#   POST /portal/confirm         issues the key, shows it once, replaces that e-mail's previous key
# Only addresses @*.wakayama-u.ac.jp and @g.wakayama-u.jp are accepted.

$UsersPath = Join-Path $Root 'users.json'
$MailPath  = Join-Path $Root 'mail.json'
$EmailRx   = '^[A-Za-z0-9._%+-]+@((?:[A-Za-z0-9-]+\.)*wakayama-u\.ac\.jp|g\.wakayama-u\.jp)$'
$script:pending = @{}          # token -> @{ email; name; expires }
$script:reqLog  = New-Object System.Collections.ArrayList   # @{ email; time }

function ConvertTo-Html([string]$s) { [System.Net.WebUtility]::HtmlEncode($s) }

function Get-Users {
  # emits user objects one by one; callers wrap with @() (PS 5.1 turns a 1-element JSON array into a scalar)
  if (Test-Path $UsersPath) { (Get-Content $UsersPath -Raw -Encoding utf8 | ConvertFrom-Json).users | Where-Object { $_ -and $_.email } }
}
function Save-Users($users) {
  [IO.File]::WriteAllText($UsersPath, (@{ users = @($users) } | ConvertTo-Json -Depth 4), [Text.UTF8Encoding]::new($false))
}

function Send-PortalMail([string]$to, [string]$subject, [string]$body) {
  if (-not (Test-Path $MailPath)) { throw 'mail is not configured (run set-mail.ps1)' }
  $m = Get-Content $MailPath -Raw | ConvertFrom-Json
  Add-Type -AssemblyName System.Security
  $pw = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect(
          [Convert]::FromBase64String($m.password), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine))
  Send-SmtpMail -SmtpHost $m.host -Port ([int]$m.port) -User $m.user -Password $pw -From $m.from -To $to -Subject $subject -Body $body
}
. (Join-Path $Root 'mail-lib.ps1')

function Get-PortalPage([string]$title, [string]$inner) {
@"
<!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$title</title><style>
body{font-family:"Yu Gothic UI","Hiragino Sans",sans-serif;max-width:640px;margin:40px auto;padding:0 16px;color:#1d2330;line-height:1.7}
h1{font-size:1.4em;color:#1f5fa8}label{display:block;margin:12px 0 4px;font-weight:600}
input{width:100%;padding:8px;font-size:1em;box-sizing:border-box;border:1px solid #b8c2d0;border-radius:6px}
button{margin-top:16px;padding:10px 20px;font-size:1em;background:#1f5fa8;color:#fff;border:0;border-radius:6px;cursor:pointer}
code,pre{background:#f3f6fa;border-radius:4px;padding:2px 6px;font-family:Consolas,monospace}pre{padding:10px;white-space:pre-wrap;word-break:break-all}
.key{font-size:1.1em;border:2px solid #1f5fa8;padding:10px;word-break:break-all}.muted{color:#556070;font-size:.9em}
</style></head><body><h1>$title</h1>$inner</body></html>
"@
}

function Read-Form([string]$body) {
  $f = @{}
  foreach ($kv in ($body -split '&')) { if ($kv) { $k, $v = $kv -split '=', 2; $f[[Uri]::UnescapeDataString($k)] = [Uri]::UnescapeDataString(("$v" -replace '\+', ' ')) } }
  $f
}

function Invoke-PortalRequest($req) {
  $base = $cfg.PublicUrl.TrimEnd('/')
  $now = Get-Date
  foreach ($t in @($script:pending.Keys)) { if ($script:pending[$t].expires -lt $now) { $script:pending.Remove($t) } }

  switch -Regex ("$($req.Method) $($req.Path)") {
    '^GET /portal/?$' {
      return 200, (Get-PortalPage 'PC2 ローカル AI：個人キーの発行' @"
<p>和歌山大学の構成員（<code>@wakayama-u.ac.jp</code>・<code>@g.wakayama-u.jp</code>）向けに、研究室のローカル LLM を使うための個人キーを発行します。</p>
<form method="post" action="/portal/request">
<label>氏名</label><input name="name" maxlength="40" required>
<label>大学のメールアドレス</label><input name="email" type="email" maxlength="100" required placeholder="xxxx@g.wakayama-u.jp">
<button type="submit">確認メールを送る</button></form>
<p class="muted">同じアドレスで再発行すると、以前のキーは無効になります。キーは本人だけが使ってください。研究・教育目的の非営利利用に限ります。</p>
"@)
    }
    '^POST /portal/request$' {
      $f = Read-Form $req.Body
      $email = "$($f.email)".Trim().ToLower(); $name = "$($f.name)".Trim()
      if ($name.Length -gt 40) { $name = $name.Substring(0, 40) }
      if ($email -notmatch $EmailRx -or -not $name) {
        return 400, (Get-PortalPage '受け付けできません' '<p>和歌山大学のメールアドレス（@wakayama-u.ac.jp または @g.wakayama-u.jp）と氏名を入力してください。</p><p><a href="/portal">戻る</a></p>')
      }
      # rate limits: 3 per address per hour, 30 overall per hour
      $hourAgo = $now.AddHours(-1)
      foreach ($r in @($script:reqLog)) { if ($r.time -lt $hourAgo) { $script:reqLog.Remove($r) } }
      $sameAddr = @($script:reqLog | Where-Object { $_.email -eq $email }).Count
      if ($sameAddr -ge 3 -or $script:reqLog.Count -ge 30) {
        Write-Log "portal: rate limited $email"
        return 429, (Get-PortalPage 'しばらくお待ちください' '<p>申請が多すぎます。1 時間ほど待ってからやり直してください。</p>')
      }
      [void]$script:reqLog.Add(@{ email = $email; time = $now })
      $b = New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
      $token = ($b | ForEach-Object { $_.ToString('x2') }) -join ''
      $script:pending[$token] = @{ email = $email; name = $name; expires = $now.AddMinutes(30) }
      try {
        Send-PortalMail $email '【PC2 ローカル AI】個人キー発行の確認' @"
$name 様

PC2 ローカル AI の個人キー発行を受け付けました。
30 分以内に次のリンクを開き、「キーを発行する」を押してください。

$base/portal/confirm?t=$token

心当たりがない場合は、このメールを破棄してください（キーは発行されません）。
"@
        Write-Log "portal: confirmation mail sent to $email"
      } catch {
        Write-Log "portal: mail failed for ${email}: $_"; $script:pending.Remove($token)
        return 500, (Get-PortalPage '送信できませんでした' '<p>確認メールを送信できませんでした。時間をおいてやり直すか、管理者に連絡してください。</p>')
      }
      return 200, (Get-PortalPage '確認メールを送信しました' "<p><b>$(ConvertTo-Html $email)</b> に確認メールを送りました。30 分以内にメール内のリンクを開いてください。</p>")
    }
    '^GET /portal/confirm$' {
      $t = "$($req.Query.t)"
      if (-not $script:pending.ContainsKey($t)) { return 400, (Get-PortalPage 'リンクが無効です' '<p>リンクの有効期限が切れたか、すでに使われています。<a href="/portal">もう一度申請</a>してください。</p>') }
      $p = $script:pending[$t]
      return 200, (Get-PortalPage '個人キーの発行' @"
<p>$(ConvertTo-Html $p.name) さん（$(ConvertTo-Html $p.email)）の個人キーを発行します。以前のキーがあれば無効になります。</p>
<form method="post" action="/portal/confirm"><input type="hidden" name="t" value="$t"><button type="submit">キーを発行する</button></form>
"@)
    }
    '^POST /portal/confirm$' {
      $t = "$((Read-Form $req.Body).t)"
      if (-not $script:pending.ContainsKey($t)) { return 400, (Get-PortalPage 'リンクが無効です' '<p>リンクの有効期限が切れたか、すでに使われています。<a href="/portal">もう一度申請</a>してください。</p>') }
      $p = $script:pending[$t]; $script:pending.Remove($t)
      $b = New-Object byte[] 24; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
      $key = 'sk-pc2-' + (($b | ForEach-Object { $_.ToString('x2') }) -join '')
      $all = @(Get-Users)
      $old = $all | Where-Object { $_.email -eq $p.email } | Select-Object -First 1
      $users = @($all | Where-Object { $_.email -ne $p.email })
      $entry = [pscustomobject]@{ email = $p.email; name = $p.name; key = $key; issued = (Get-Date).ToString('s') }
      if ($old -and $old.PSObject.Properties.Name -contains 'notify') { $entry | Add-Member -NotePropertyName notify -NotePropertyValue $old.notify }
      $users += $entry
      Save-Users $users
      if (-not $old) {   # first registration: mail the specifications and usage, in the background
        try { Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'send-welcome.ps1'), '-Email', $p.email } catch { Write-Log "portal: welcome mail not started: $_" }
      }
      try {   # tell the administrator about every registration and re-issue
        Start-Process powershell.exe -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'send-admin-alert.ps1'), '-Email', $p.email, '-Name', "`"$($p.name -replace '["\r\n]', '')`"", '-Kind', $(if ($old) { 'reissue' } else { 'new' })
      } catch { Write-Log "portal: admin alert not started: $_" }
      $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root 'build-caddy.ps1') 2>&1
      Write-Log "portal: key issued for $($p.email) ($($users.Count) users) caddy: $(($out | Select-Object -Last 1))"
      return 200, (Get-PortalPage '個人キーを発行しました' @"
<p>このキーは <b>この画面でしか表示されません</b>。安全な場所に保存してください。</p>
<p class="key"><code>$key</code></p>
<h2 style="font-size:1.1em">使い方</h2>
<p>接続先：<code>$base</code>（学内・学外どちらからでも）</p>
<pre>curl $base/api/chat -H "Authorization: Bearer $key" \
  -d '{"model":"qwen3:4b","stream":false,"messages":[{"role":"user","content":"こんにちは"}]}'</pre>
<p>Claude Code（PowerShell）：</p>
<pre>`$env:ANTHROPIC_BASE_URL = "$base"
`$env:ANTHROPIC_AUTH_TOKEN = "$key"
`$env:ANTHROPIC_API_KEY = ""
claude --model qwen3:4b</pre>
<p class="muted">紛失・漏洩したときは同じ手順で再発行してください（古いキーは無効になります）。</p>
"@)
    }
    default { return 404, (Get-PortalPage 'ページがありません' '<p><a href="/portal">個人キーの発行ページへ</a></p>') }
  }
}
