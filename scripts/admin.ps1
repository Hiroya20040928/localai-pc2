# Remote-management endpoints, dot-sourced by governor.ps1.
# Listens on 127.0.0.1 only; Caddy (campus IP + API key check) forwards /admin/* here.
#   GET  /admin/status            current mode, GPUs, RAM, disk, loaded models
#   GET  /admin/config            config.json
#   PUT  /admin/config            replace config.json (Host / ModelsDir are kept), backup kept
#   POST /admin/restart           restart Ollama now (?when=idle waits until no work)
#   GET  /admin/logs?file=governor|ollama&lines=200
# Model add/remove uses the normal Ollama API: POST /api/pull, DELETE /api/delete.

$script:adminListener = $null
$script:restartRequested = $null   # $null | 'now' | 'idle'

function Start-AdminListener {
  try {
    $script:adminListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, [int]$cfg.AdminPort)
    $script:adminListener.Start()
    # .NET Framework sockets are inheritable: Ollama/Caddy/gateway started later would keep this port
    # bound after a governor restart (seen 2026-12-11: the gateway held 11500, portal unreachable). Stop that.
    if (-not ('Win32.NoInherit' -as [type])) {
      Add-Type -Namespace Win32 -Name NoInherit -MemberDefinition '[DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetHandleInformation(IntPtr h, uint mask, uint flags);'
    }
    [void][Win32.NoInherit]::SetHandleInformation($script:adminListener.Server.Handle, 1, 0)
    Write-Log "admin listener on 127.0.0.1:$($cfg.AdminPort)"
  } catch {
    if (-not $script:adminListenerFailed) { Write-Log "admin listener failed (will retry): $_" }
    $script:adminListenerFailed = $true; $script:adminListener = $null
  }
}

function Send-AdminResponse($stream, [int]$code, $obj) {
  $body = if ($obj -is [string]) { $obj } else { $obj | ConvertTo-Json -Depth 8 }
  $bytes = [Text.Encoding]::UTF8.GetBytes($body)
  $reason = @{ 200 = 'OK'; 202 = 'Accepted'; 400 = 'Bad Request'; 404 = 'Not Found'; 405 = 'Method Not Allowed'; 429 = 'Too Many Requests'; 500 = 'Internal Server Error' }[$code]
  $ctype = if ($body.StartsWith('<!DOCTYPE')) { 'text/html' } elseif ($obj -is [string]) { 'text/plain' } else { 'application/json' }
  $head = "HTTP/1.1 $code $reason`r`nContent-Type: $ctype; charset=utf-8`r`nCache-Control: no-store`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n"
  $h = [Text.Encoding]::ASCII.GetBytes($head)
  $stream.Write($h, 0, $h.Length); $stream.Write($bytes, 0, $bytes.Length); $stream.Flush()
}

function Read-AdminRequest($stream) {
  $stream.ReadTimeout = 5000
  $buf = New-Object byte[] 65536; $ms = New-Object IO.MemoryStream; $headerEnd = -1
  while ($headerEnd -lt 0) {
    $n = $stream.Read($buf, 0, $buf.Length); if ($n -le 0) { break }
    $ms.Write($buf, 0, $n)
    $headerEnd = [Text.Encoding]::ASCII.GetString($ms.ToArray()).IndexOf("`r`n`r`n")
    if ($ms.Length -gt 1MB) { throw 'request too large' }
  }
  $all = $ms.ToArray()
  $head = [Text.Encoding]::ASCII.GetString($all, 0, $headerEnd)
  $lines = $head -split "`r`n"
  $method, $target, $null = $lines[0] -split ' '
  $len = 0; foreach ($l in $lines[1..($lines.Count - 1)]) { if ($l -match '^Content-Length:\s*(\d+)') { $len = [int]$Matches[1] } }
  if ($len -gt 1MB) { throw 'body too large' }
  $bodyStart = $headerEnd + 4
  $body = New-Object IO.MemoryStream; $body.Write($all, $bodyStart, $all.Length - $bodyStart)
  while ($body.Length -lt $len) { $n = $stream.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; $body.Write($buf, 0, $n) }
  $path, $query = $target -split '\?', 2
  $q = @{}; if ($query) { foreach ($kv in $query -split '&') { $k, $v = $kv -split '=', 2; $q[$k] = [Uri]::UnescapeDataString("$v") } }
  [pscustomobject]@{ Method = $method; Path = $path; Query = $q; Body = [Text.Encoding]::UTF8.GetString($body.ToArray()) }
}

function Test-ConfigCandidate($new) {
  foreach ($k in 'ForceMode','IdleSeconds','PollSeconds','Active','Idle','GpuTempLimitC','RamLimitPercent') {
    if ($null -eq $new.$k) { return "missing key: $k" }
  }
  if ($new.ForceMode -notin 'auto','active','idle') { return 'ForceMode must be auto|active|idle' }
  foreach ($m in 'Active','Idle') {
    $g = @($new.$m.Gpus)
    if ($g.Count -eq 0 -or ($g | Where-Object { $_ -notin 0, 1 })) { return "$m.Gpus must be a non-empty subset of [0,1]" }
    if ([int]$new.$m.ContextLength -lt 512) { return "$m.ContextLength too small" }
  }
  if ([int]$new.PollSeconds -lt 1) { return 'PollSeconds must be >= 1' }
  $null
}

function Invoke-AdminRequest($req) {
  if ($req.Path -like '/portal*') { return Invoke-PortalRequest $req }
  switch -Regex ("$($req.Method) $($req.Path)") {
    '^GET /admin/status$' {
      $st = if (Test-Path $Status) { Get-Content $Status -Raw -Encoding utf8 | ConvertFrom-Json } else { $null }
      return 200, @{ status = $st; models = (Get-Api '/api/ps').models; installed = @((Get-Api '/api/tags').models | ForEach-Object name) }
    }
    '^GET /admin/config$' { return 200, (Get-Content $CfgPath -Raw -Encoding utf8) }
    '^PUT /admin/config$' {
      try { $new = $req.Body | ConvertFrom-Json } catch { return 400, @{ error = "invalid JSON: $_" } }
      $err = Test-ConfigCandidate $new; if ($err) { return 400, @{ error = $err } }
      # paths and listen addresses stay owner-controlled
      foreach ($k in 'Host','ModelsDir','AdminPort','ProxyPort','MinFreeGB','PublicUrl','AdminEmail') { $new | Add-Member -NotePropertyName $k -NotePropertyValue $cfg.$k -Force }
      $bak = Join-Path $Root ("config-backups\config-{0:yyyyMMdd-HHmmss}.json" -f (Get-Date))
      New-Item -ItemType Directory -Force (Split-Path $bak) | Out-Null
      Copy-Item $CfgPath $bak
      Get-ChildItem (Split-Path $bak) | Sort-Object Name -Descending | Select-Object -Skip 20 | Remove-Item -Force
      [IO.File]::WriteAllText($CfgPath, ($new | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
      Write-Log "config replaced remotely (backup $bak)"
      return 200, @{ ok = $true; backup = (Split-Path $bak -Leaf); note = 'mode settings apply at the next Ollama restart (automatic when idle)' }
    }
    '^POST /admin/restart$' {
      $script:restartRequested = if ($req.Query.when -eq 'idle') { 'idle' } else { 'now' }
      Write-Log "restart requested remotely ($($script:restartRequested))"
      return 202, @{ ok = $true; when = $script:restartRequested }
    }
    '^GET /admin/logs$' {
      $file = @{ governor = 'governor.log'; ollama = 'ollama.log' }[$req.Query.file]
      if (-not $file) { return 400, @{ error = 'file must be governor or ollama' } }
      $n = [Math]::Min([Math]::Max([int]("0" + $req.Query.lines), 1), 2000)
      return 200, ((Get-Content (Join-Path $LogDir $file) -Tail $n -Encoding utf8) -join "`n")
    }
    '^(GET|PUT|POST) /admin/' { return 404, @{ error = 'unknown endpoint'; endpoints = 'status, config, restart, logs' } }
    default { return 405, @{ error = 'method not allowed' } }
  }
}

function Invoke-AdminPoll {
  if (-not $script:adminListener) {
    # the previous governor may still be shutting down; retry every 5 s
    if (-not $script:adminRetryAt -or (Get-Date) -ge $script:adminRetryAt) { $script:adminRetryAt = (Get-Date).AddSeconds(5); Start-AdminListener }
    if (-not $script:adminListener) { return }
  }
  while ($script:adminListener.Pending()) {
    $client = $script:adminListener.AcceptTcpClient()
    try {
      $stream = $client.GetStream()
      $req = Read-AdminRequest $stream
      $code, $obj = Invoke-AdminRequest $req
      Send-AdminResponse $stream $code $obj
    } catch {
      try { Send-AdminResponse $stream 500 @{ error = "$_" } } catch {}
      Write-Log "admin error: $_"
    } finally { $client.Close() }
  }
}
