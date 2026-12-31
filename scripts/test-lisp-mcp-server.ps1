#!/usr/bin/env pwsh
#Requires -Version 7.5
# Tests for `lisp-mcp.ps1 server …` (one shared HTTP server, lisp-mcp#118). PowerShell version
# of test-lisp-mcp-server.sh, for Windows; change the two together.
# A fake server (pwsh, answers every request with "lisp-mcp <version>") stands in for lisp-mcp,
# under a temporary state directory and a free port, so no Lisp starts and the real
# ~/.local/state/lisp-mcp is never touched.
#
#   pwsh scripts/test-lisp-mcp-server.ps1
#
# Checks: three starts at once start one server; status; headers JSON (token, root); a stale
# pid file, also one whose pid now belongs to another program (#326); a version newer than the running server is told, not acted on; stop; the token is
# readable by its owner only; the reason of an exit is kept; a busy server and a taken port.

$ErrorActionPreference = 'Stop'
$L = Join-Path $PSScriptRoot 'lisp-mcp.ps1'
$Pwsh = (Get-Process -Id $PID).Path
$T = Join-Path ([IO.Path]::GetTempPath()) "lisp-mcp-server.$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
$null = New-Item -ItemType Directory -Path $T, "$T/project"

$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $probe.Start()
$Port = $probe.LocalEndpoint.Port; $probe.Stop()

$env:LISP_MCP_STATE_DIR = "$T/state"; $env:LISP_MCP_PORT = "$Port"; $env:LISP_MCP_VERSION = '9.9.9'
$env:LISP_MCP_START_TIMEOUT = '20'; $env:LISP_MCP_ROOT = "$T/project"; $env:LISP_MCP_SOURCE = $null
$env:LISP_MCP_SERVER_ROOTS = "$T\x1;$T\x2"; $env:LISP_MCP_INDEX_CACHE = $null; $env:LISP_MCP_ORPHAN_TIMEOUT = $null; $env:LISP_MCP_SAVE_IDLE = $null; $env:XDG_CACHE_HOME = "$T\cache"
$env:FAKE_VERSION = '9.9.9'; $env:FAKE_PORT = "$Port"; $env:FAKE_STARTS = "$T/starts"; $env:FAKE_HANG = "$T/hang"; $env:FAKE_IMAGE = "$T/image"

# The fake: records each start, then answers every request with its version. A .cmd shim, so
# it starts the way an executable does (ShellExecute).
[IO.File]::WriteAllText("$T/fake.ps1", @'
Add-Content -LiteralPath $env:FAKE_STARTS -Value "start $($args -join ' ')"
if ($env:FAKE_CRASH) { [Console]::Error.WriteLine('fake: cannot open the log'); exit 1 }
if ($env:FAKE_IMAGE) {   # an image as repl-spawn starts it: a wrapper that ends by itself once its parent is gone, and the Lisp below it
  $i = [Diagnostics.ProcessStartInfo]::new($env:ComSpec, '/d /c "start /b ping.exe -n 300 127.0.0.1 >nul & set /p x="')
  $i.UseShellExecute = $false; $i.CreateNoWindow = $true; $i.RedirectStandardInput = $true
  $wrapper = [Diagnostics.Process]::Start($i); Set-Content -LiteralPath $env:FAKE_IMAGE -Value $wrapper.Id
}
Start-Sleep -Milliseconds 500   # a real start takes a moment: the racers must wait, not start more
$l = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, [int]$env:FAKE_PORT); $l.Start()
while ($true) {
  $c = $l.AcceptTcpClient(); while (Test-Path -LiteralPath $env:FAKE_HANG) { Start-Sleep -Milliseconds 100 }; $s = $c.GetStream(); $r = [IO.StreamReader]::new($s)
  while ($r.ReadLine()) { }
  $b = [Text.Encoding]::ASCII.GetBytes("HTTP/1.0 200 OK`r`nContent-Type: text/plain`r`nConnection: close`r`n`r`nlisp-mcp $env:FAKE_VERSION`n")
  $s.Write($b, 0, $b.Length); $s.Flush(); $c.Close()
}
'@)
[IO.File]::WriteAllText("$T/fake-lisp-mcp.cmd", "@`"$Pwsh`" -NoProfile -NonInteractive -File `"$T\fake.ps1`" %*`r`n")
$env:LISP_MCP_BIN = "$T\fake-lisp-mcp.cmd"

$fails = 0
function Check([string]$Description, [scriptblock]$Test) {
  $ok = try { [bool](& $Test) } catch { $false }
  if ($ok) { "ok   $Description" } else { "FAIL $Description (starts: $(Get-Starts))"; $script:fails++ }
}
function Invoke-L { $out = & $Pwsh -NoProfile -NonInteractive -File $L @args 2>&1; [pscustomobject]@{ Out = ($out -join "`n"); Code = $LASTEXITCODE } }
function Get-Starts { if (Test-Path -LiteralPath "$T/starts") { @(Get-Content -LiteralPath "$T/starts").Count } else { 0 } }

try {
  # the start lock and the build lock: one of several callers at once gets it (#327)
  $lockFile = Join-Path $PSScriptRoot 'launcher-lock.ps1'
  $won = 1..60 | ForEach-Object {
    $dir = "$T/lock$_"; $gate = [Threading.Barrier]::new(4)
    @(1..4 | ForEach-Object -ThrottleLimit 4 -Parallel { . $using:lockFile; ($using:gate).SignalAndWait(); New-LockDirectory $using:dir } | Where-Object { $_ }).Count
  }
  Check 'four callers at once: one gets the lock, 60 times' { @($won | Where-Object { $_ -eq 1 }).Count -eq 60 }
  Check 'and the others leave nothing' { @(Get-ChildItem -LiteralPath $T -Filter 'lock*.new.*').Count -eq 0 }

  # three at once
  $jobs = 1..3 | ForEach-Object { Start-ThreadJob -ScriptBlock { & $using:Pwsh -NoProfile -NonInteractive -File $using:L server start *> $null; $LASTEXITCODE } }
  $codes = @($jobs | Wait-Job | Receive-Job)
  Check 'three starts at once all succeed' { @($codes | Where-Object { $_ -eq 0 }).Count -eq 3 }
  Check 'three starts at once start one server' { (Get-Starts) -eq 1 }
  Check 'the server gets --transport http, the port and the token file' {
    (Get-Content -LiteralPath "$T/starts" -Raw).Contains("--transport http --host 127.0.0.1 --port $Port --root ") -and
    (Get-Content -LiteralPath "$T/starts" -Raw).Contains("--token-file $T\state\token --log $T\state\server.log") }
  Check 'LISP_MCP_SERVER_ROOTS: one --root each, after the first' { (Get-Content -LiteralPath "$T/starts" -Raw).Contains("--root $T\x1 --root $T\x2 --token-file") }
  Check 'the code index is kept in the cache directory' { (Get-Content -LiteralPath "$T/starts" -Raw).Contains("--index-cache $T\cache\lisp-mcp\index") }
  Check 'images of ended sessions are stopped after 4 h' { (Get-Content -LiteralPath "$T/starts" -Raw).Contains('--orphan-timeout 14400') }
  Check 'idle images stay in memory on Windows' { (Get-Content -LiteralPath "$T/starts" -Raw).Contains('--save-idle') -ne $IsWindows }
  Check 'token is readable by its owner only' {
    $acl = Get-Acl -LiteralPath "$T/state/token"
    $acl.AreAccessRulesProtected -and @($acl.Access).Count -eq 1 -and
    $acl.Access[0].IdentityReference.Translate([Security.Principal.SecurityIdentifier]) -eq [Security.Principal.WindowsIdentity]::GetCurrent().User }
  Check 'token is 64 hex digits' { (Get-Content -LiteralPath "$T/state/token" -TotalCount 1) -cmatch '^[0-9a-f]{64}$' }
  Check 'status says up' { (Invoke-L server status).Out.Contains('lisp-mcp 9.9.9: up') }
  Check 'start again: no second server' { (Invoke-L server start).Code -eq 0 -and (Get-Starts) -eq 1 }

  $h = (Invoke-L server headers).Out | ConvertFrom-Json
  Check 'headers: bearer token' { $h.Authorization -ceq "Bearer $(Get-Content -LiteralPath "$T/state/token" -TotalCount 1)" }
  Check 'headers: the project root' { $h.'Lisp-Mcp-Root' -ceq "$T/project" }
  Check 'url' { (Invoke-L server url).Out -ceq "http://127.0.0.1:$Port/mcp" }

  # a newer launcher is told, the server is left alone
  $env:LISP_MCP_VERSION = '10.0.0'
  Check 'a newer launcher version is reported' { (Invoke-L server status).Out.Contains('the server runs 9.9.9; this launcher has 10.0.0') }
  $env:LISP_MCP_VERSION = '9.9.9'
  Check 'and nothing was started or stopped' { (Get-Starts) -eq 1 -and (Invoke-L server status).Code -eq 0 }

  # stop, then a stale pid file
  $wrapper = [int](Get-Content -LiteralPath "$T/image")
  $image = Get-CimInstance Win32_Process -Filter "ParentProcessId=$wrapper AND Name='PING.EXE'" | ForEach-Object { [Diagnostics.Process]::GetProcessById($_.ProcessId) }
  Check 'stop' { (Invoke-L server stop).Out.Contains('stopped') }
  Check 'status after stop says down' { (Invoke-L server status).Code -ne 0 }
  Check 'the fake is gone (stop ends the process tree)' { -not (Get-Process pwsh -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*$T*fake.ps1*" }) }
  Check 'and so are its images, below a wrapper that ends by itself' { $image -and $image.WaitForExit(2000) }
  $env:FAKE_IMAGE = $null
  Start-Sleep -Milliseconds 500
  [IO.File]::WriteAllText("$T/state/server.pid", "999999`n")
  $env:LISP_MCP_INDEX_CACHE = 'off'; $env:LISP_MCP_ORPHAN_TIMEOUT = 'off'
  Check 'a stale pid file is replaced on start' { (Invoke-L server start).Code -eq 0 -and (Get-Starts) -eq 2 }
  Check 'LISP_MCP_INDEX_CACHE=off: no index on disk' { -not (Get-Content -LiteralPath "$T/starts" -Tail 1).Contains('--index-cache') }
  Check 'LISP_MCP_ORPHAN_TIMEOUT=off: images are kept' { -not (Get-Content -LiteralPath "$T/starts" -Tail 1).Contains('--orphan-timeout') }
  $env:LISP_MCP_INDEX_CACHE = $null; $env:LISP_MCP_ORPHAN_TIMEOUT = $null
  Check 'headers while up print only JSON' { (Invoke-L server headers).Out.StartsWith('{') }
  $null = Invoke-L server stop

  # the pid in server.pid now belongs to another program (#326): the decoy, a cmd as the server's wrapper is one
  $decoy = Start-Process -FilePath $env:ComSpec -ArgumentList '/d /c "ping.exe -n 600 127.0.0.1 >nul"' -WindowStyle Hidden -PassThru
  for ($i = 0; $i -lt 40 -and -not $decoyChild; $i++) {
    Start-Sleep -Milliseconds 250
    $decoyChild = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($decoy.Id) AND Name='PING.EXE'" | ForEach-Object { [Diagnostics.Process]::GetProcessById($_.ProcessId) }
  }
  $alive = { -not $decoy.HasExited -and $decoyChild -and -not $decoyChild.HasExited }
  $env:LISP_MCP_START_TIMEOUT = '5'
  foreach ($case in @{ Name = 'no start time recorded'; Start = $null }, @{ Name = 'another start time recorded'; Start = "$($decoy.Id) 1" }) {
    $reuse = {
      [IO.File]::WriteAllText("$T/state/server.pid", "$($decoy.Id)`n")
      if ($case.Start) { [IO.File]::WriteAllText("$T/state/server.start", "$($case.Start)`n") } else { Remove-Item -Force -LiteralPath "$T/state/server.start" -ErrorAction SilentlyContinue }
    }
    & $reuse
    Check "reused pid, $($case.Name): status says down" { $r = Invoke-L server status; $r.Code -eq 1 -and $r.Out.Contains('down on port') }
    Check "reused pid, $($case.Name): stop says not running and drops the pid file" { (Invoke-L server stop).Out.Contains('not running') -and -not (Test-Path -LiteralPath "$T/state/server.pid") }
    Check "reused pid, $($case.Name): stop kills nothing" $alive
    & $reuse; $n = Get-Starts
    Check "reused pid, $($case.Name): start starts" { (Invoke-L server start).Code -eq 0 -and (Get-Starts) -eq $n + 1 }
    $null = Invoke-L server stop; & $reuse; $n = Get-Starts
    Check "reused pid, $($case.Name): restart starts" { (Invoke-L server restart).Code -eq 0 -and (Get-Starts) -eq $n + 1 }
    Check "reused pid, $($case.Name): start and restart kill nothing" $alive
    & $reuse
    Check "reused pid, $($case.Name): status of a server that is up does not claim it" { $r = Invoke-L server status; $r.Code -eq 0 -and $r.Out.Contains('pid ?') }
    Get-Process pwsh | Where-Object { $_.CommandLine -like "*$T*fake.ps1*" } | ForEach-Object { $_.Kill() }; Start-Sleep -Milliseconds 500
  }
  # a server started by an older launcher has no server.start: still known by its command line
  $null = Invoke-L server start
  Remove-Item -Force -LiteralPath "$T/state/server.start" -ErrorAction SilentlyContinue
  [IO.File]::WriteAllText("$T/hang", '')
  Check 'a server of an older launcher that does not answer is not down (exit 3)' { (Invoke-L server status).Code -eq 3 }
  Remove-Item -LiteralPath "$T/hang"
  Check 'and stop ends it' { (Invoke-L server stop).Out.Contains('stopped') -and (Invoke-L server status).Code -eq 1 }
  Check 'the other program is still there at the end' $alive
  $env:LISP_MCP_START_TIMEOUT = '20'

  # headers when down: start in the background, JSON at once
  Check 'headers when down start it' { $o = Invoke-L server headers; $o.Out.StartsWith('{') -and $(Start-Sleep 1; (Invoke-L server status).Code -eq 0) }
  $null = Invoke-L server stop
  # a server that dies at start: its stderr is in the log, start fails
  $env:FAKE_CRASH = '1'; $env:LISP_MCP_START_TIMEOUT = '3'
  Check 'a crash at start fails the start' { (Invoke-L server start).Code -ne 0 }
  Check 'and its stderr is in server.out' { (Get-Content -LiteralPath "$T/state/server.out" -Raw).Contains('fake: cannot open the log') }
  $env:FAKE_CRASH = $null; $env:LISP_MCP_START_TIMEOUT = '20'

  # the reason a server ended survives the next start (lisp-mcp#192)
  $log = { Get-Content -LiteralPath "$T/state/server.log" -Raw }
  Check 'status when down says how the last server ended' { $r = Invoke-L server status; $r.Code -eq 1 -and $r.Out.Contains('exit status 1') -and $r.Out.Contains('fake: cannot open the log') }
  Check 'start after a crash' { (Invoke-L server start).Code -eq 0 }
  Check 'the log has the exit status and the last output of the server before' { (& $log) -match '\dZ lisp-mcp\.ps1: the server started before ended at \S+Z, exit status 1' -and (& $log).Contains('fake: cannot open the log') }
  Check 'its server.out is kept as server.out.1' { (Get-Content -LiteralPath "$T/state/server.out.1" -Raw).Contains('fake: cannot open the log') }

  # a live server that does not answer is not "down", and is not replaced
  $env:LISP_MCP_START_TIMEOUT = '2'; $n = Get-Starts
  [IO.File]::WriteAllText("$T/hang", '')
  Check 'status: a server that does not answer is not down (exit 3)' { $r = Invoke-L server status; $r.Code -eq 3 -and $r.Out.Contains('not answering') }
  Check 'start leaves a server that does not answer alone' { (Invoke-L server start).Code -ne 0 -and (Get-Starts) -eq $n }
  Remove-Item -LiteralPath "$T/hang"
  $null = Invoke-L server stop
  Check 'after stop, status does not tell of a crash' { -not (Invoke-L server status).Out.Contains('exit status') }

  # another process holds the port: say so at once, start nothing
  $env:LISP_MCP_START_TIMEOUT = '20'; $n = Get-Starts
  $held = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, $Port); $held.Start()
  try {
    Check 'start refuses a taken port and names its holder' { $r = Invoke-L server start; $r.Code -ne 0 -and $r.Out.Contains("port $Port is held by") -and $r.Out.Contains("$PID") -and (Get-Starts) -eq $n }
    Check 'status names the holder' { (Invoke-L server status).Out.Contains("held by") }
    Check 'headers with no server: JSON on stdout, the failure on stderr' {
      $o = & $Pwsh -NoProfile -NonInteractive -File $L server headers 2>"$T/err"
      "$o".StartsWith('{') -and (Get-Content -LiteralPath "$T/err" -Raw).Contains('did not come up') }
  } finally { $held.Stop() }
} finally {
  if ($image -and -not $image.HasExited) { $image.Kill() }
  foreach ($p in $decoyChild, $decoy) { if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } } }
  if (Test-Path -LiteralPath "$T/state/server.pid") { try { [Diagnostics.Process]::GetProcessById([int](Get-Content -LiteralPath "$T/state/server.pid")).Kill($true) } catch { } }
  Get-Process pwsh -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -like "*$T*" } | ForEach-Object { try { $_.Kill($true) } catch { } }
  Remove-Item -Recurse -Force -LiteralPath $T -ErrorAction SilentlyContinue
}

''
if ($fails -eq 0) { 'all passed' } else { "$fails failed"; exit 1 }
