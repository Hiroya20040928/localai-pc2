# Minimal SMTP sender (STARTTLS on 587 or implicit TLS on 465, AUTH PLAIN, UTF-8).
# Used instead of System.Net.Mail.SmtpClient, which fails against Gmail on this machine
# (connection closed before AUTH) although the same exchange works when done step by step.
function Send-SmtpMail {
  param([string]$SmtpHost, [int]$Port, [string]$User, [string]$Password,
        [string]$From, [string]$To, [string]$Subject, [string]$Body)
  $tcp = New-Object Net.Sockets.TcpClient($SmtpHost, $Port)
  try {
    $raw = $tcp.GetStream(); $raw.ReadTimeout = 30000; $raw.WriteTimeout = 30000
    $stream = $raw
    if ($Port -eq 465) {
      $stream = New-Object Net.Security.SslStream($raw, $false)
      $stream.AuthenticateAsClient($SmtpHost, $null, [Security.Authentication.SslProtocols]::Tls12, $true)
    }
    $script:smtpR = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII)
    $script:smtpW = New-Object IO.StreamWriter($stream, [Text.Encoding]::ASCII); $script:smtpW.NewLine = "`r`n"; $script:smtpW.AutoFlush = $true
    function Expect([string]$code) {
      $lines = @(); do { $l = $script:smtpR.ReadLine(); if ($null -eq $l) { throw "SMTP connection closed (waiting for $code)" }; $lines += $l } while ($l.Length -ge 4 -and $l[3] -eq '-')
      if (-not $lines[-1].StartsWith($code)) { throw "SMTP: expected $code, got: $($lines -join ' ')" }
    }
    function Cmd([string]$line, [string]$code) { $script:smtpW.WriteLine($line); Expect $code }

    Expect '220'
    Cmd "EHLO $env:COMPUTERNAME" '250'
    if ($Port -ne 465) {
      Cmd 'STARTTLS' '220'
      $stream = New-Object Net.Security.SslStream($raw, $false)
      $stream.AuthenticateAsClient($SmtpHost, $null, [Security.Authentication.SslProtocols]::Tls12, $true)
      $script:smtpR = New-Object IO.StreamReader($stream, [Text.Encoding]::ASCII)
      $script:smtpW = New-Object IO.StreamWriter($stream, [Text.Encoding]::ASCII); $script:smtpW.NewLine = "`r`n"; $script:smtpW.AutoFlush = $true
      Cmd "EHLO $env:COMPUTERNAME" '250'
    }
    $plain = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("`0$User`0$Password"))
    Cmd "AUTH PLAIN $plain" '235'
    Cmd "MAIL FROM:<$From>" '250'
    Cmd "RCPT TO:<$To>" '250'
    Cmd 'DATA' '354'
    $subj = '=?UTF-8?B?' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Subject)) + '?='
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Body -replace "`r?`n", "`r`n")), 'InsertLineBreaks')
    $domain = ($From -split '@')[-1]
    # build the date first: inside @( a, b + c ) PowerShell's comma binds tighter than +, which split this header
    $now  = [DateTimeOffset]::Now
    $date = $now.ToString('ddd, dd MMM yyyy HH:mm:ss ', [Globalization.CultureInfo]::InvariantCulture) + $now.ToString('zzz').Replace(':', '')
    $msg = @(
      "From: <$From>", "To: <$To>", "Subject: $subj",
      "Date: $date",
      "Message-ID: <$([guid]::NewGuid().ToString('N'))@$domain>",
      'MIME-Version: 1.0', 'Content-Type: text/plain; charset=UTF-8', 'Content-Transfer-Encoding: base64', '', $b64
    ) -join "`r`n"
    $script:smtpW.Write($msg + "`r`n.`r`n"); Expect '250'
    try { $script:smtpW.WriteLine('QUIT') } catch {}
  } finally { $tcp.Close() }
}
