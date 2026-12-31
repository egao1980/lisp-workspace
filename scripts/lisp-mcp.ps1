#!/usr/bin/env pwsh
#Requires -Version 7.5
# lisp-mcp, the workspace's Lisp MCP server (stdio by default). PowerShell version of
# lisp-mcp.sh, for Windows: same arguments, environment, cache and build steps; change the two
# together. Tests: scripts/test-launcher-rebuild.ps1.
#
#   lisp-mcp.ps1 [server args]   serve; --root defaults to $LISP_MCP_ROOT, $CLAUDE_PROJECT_DIR or the
#                                current directory; other args pass through (e.g. --tools code | --tools image)
#   lisp-mcp.ps1 --build         install lisp-mcp from ghcr.io and write a fast-start executable
#   lisp-mcp.ps1 --which         print what would run
#
# Env: LISP_MCP_VERSION (OCI tag, default below), LISP_MCP_SOURCE=checkout (run the
# workspace checkouts: for developing lisp-mcp itself), LISP_MCP_BIN (executable path),
# LISP_MCP_COMPRESSION (the saved core: auto (default) = zstd when the SBCL has
# :sb-core-compression, a number = that zstd level, no = uncompressed),
# LISP_MCP_HEAP_MB (the server's heap, fixed when the executable is saved: 32768 on Windows, else
# 4096; running calls stop at half of it. Another size is another executable, -heap<MB>; #311).
# The first start builds the executable (lisp-mcp and deps from ghcr.io) into
# ~/.cache/lisp-mcp/ (XDG_CACHE_HOME); bootstrap does it ahead of time so the MCP client
# does not wait. A build is two Lisp processes (install with the cl-repository client, then
# load and save without it); several servers starting at once share one build under a lock.
# The lock names its owner's pid: a build that was killed is taken over at once (#228).
# A sidecar stamp ($BIN.stamp) records the Lisp, OS release, arch and cl-repo client the
# executable last started under; when one changes, `$BIN --version` runs once with a timeout
# and an executable that no longer starts is rebuilt once (lisp-workspace#199).
# The host setting of lisp-mcp.sh (LISP_MCP_HOST_LISP, issue #306) is not here: Miser as
# the server's Lisp is for macOS and Linux.
# On Windows the executable is lisp-mcp-<version>-heap<MB>.exe; a running one is renamed aside, not
# overwritten, when a build replaces it.

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$Here = $PSScriptRoot
$Workspace = (Resolve-Path (Join-Path $Here '../..')).ProviderPath
. (Join-Path $Here 'launcher-lock.ps1')
$UserHome = if ($env:HOME) { $env:HOME } else { $HOME }
$Version = if ($env:LISP_MCP_VERSION) { $env:LISP_MCP_VERSION } else { '0.38.2' }
$Cache = Join-Path $(if ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME } else { Join-Path $UserHome '.cache' }) 'lisp-mcp'
$ExeSuffix = if ($IsWindows) { '.exe' } else { '' }
$HeapMb = if ($env:LISP_MCP_HEAP_MB) { $env:LISP_MCP_HEAP_MB } elseif ($IsWindows) { '32768' } else { '4096' }
if ($HeapMb -notmatch '^[1-9][0-9]*$') { [Console]::Error.WriteLine("lisp-mcp: LISP_MCP_HEAP_MB must be a number of megabytes, not $HeapMb"); exit 2 }
$HeapKey = if ($HeapMb -eq '4096') { '' } else { "-heap$HeapMb" }
$Bin = if ($env:LISP_MCP_BIN) { $env:LISP_MCP_BIN } else { Join-Path $Cache "lisp-mcp-$Version$HeapKey$ExeSuffix" }
$Stamp = "$Bin.stamp"
$Registry = Join-Path $Cache "registry-$Version.sexp"   # the private tree's ASDF source registry, written by the install step
$Source = if ($env:LISP_MCP_SOURCE) { $env:LISP_MCP_SOURCE } else { 'oci' }
$Root = if ($env:LISP_MCP_ROOT) { $env:LISP_MCP_ROOT } elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }
$ProbeTimeout = if ($env:LISP_MCP_PROBE_TIMEOUT) { [int]$env:LISP_MCP_PROBE_TIMEOUT } else { 20 }
$env:PATH = (Join-Path $UserHome '.roswell/bin') + [IO.Path]::PathSeparator + $env:PATH
$ForceBuild = $false; $Rebuild = $false
$Joined = ''

function Write-Err([string]$Line) { [Console]::Error.WriteLine($Line) }

function Get-RosConfig([string]$Key) {   # a Roswell setting, read from its config file (no Lisp starts)
  $rh = if ($env:ROSWELL_HOME) { $env:ROSWELL_HOME } else { Join-Path $UserHome '.roswell' }
  $f = Join-Path $rh 'config'
  if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { return '' }
  foreach ($l in [IO.File]::ReadAllLines($f)) { $p = $l.Split("`t"); if ($p[0] -ceq $Key -and $p.Count -ge 3) { return $p[2] } }
  ''
}

function Get-LispKey {   # the Roswell default Lisp and its version, e.g. sbcl-bin-2.6.11
  $impl = Get-RosConfig 'default.lisp'; if (-not $impl) { $impl = 'sbcl-bin' }
  $ver = Get-RosConfig "$impl.version"
  # "system" is whatever sbcl is on PATH; --version is answered by the runtime alone
  if ($ver -ceq 'system' -and $impl.StartsWith('sbcl')) {
    try { $ver = ((& sbcl --version 2>$null) -join ' ').Split(' ')[1] } catch { $ver = '' }
  }
  "$impl-$(if ($ver) { $ver } else { 'unknown' })"
}

function Get-StampKey {   # what $Bin was built and last started under
  $client = if ($env:CL_REPOSITORY_DEST) { $env:CL_REPOSITORY_DEST } else { Join-Path $UserHome '.cl-repository-client' }
  $ck = 'none'
  if (Test-Path -LiteralPath $client -PathType Container) {
    $names = @(Get-ChildItem -Force -Name -LiteralPath $client); [Array]::Sort($names, [StringComparer]::Ordinal)
    $ck = (([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($names -join "`n")))[0..3] | ForEach-Object { $_.ToString('x2') }) -join '')
  }
  $os = [Environment]::OSVersion
  $arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
  "version=$Version lisp=$(Get-LispKey) os=$($os.Platform)-$($os.Version) arch=$arch client=$ck size=$((Get-Item -LiteralPath $Bin).Length)"
}

function Test-StampOk {
  if (-not (Test-Path -LiteralPath $Stamp -PathType Leaf) -or -not (Test-Path -LiteralPath $Bin -PathType Leaf)) { return $false }
  if ((Get-Item -LiteralPath $Bin).LastWriteTimeUtc -gt (Get-Item -LiteralPath $Stamp).LastWriteTimeUtc) { return $false }
  ([IO.File]::ReadAllText($Stamp)).TrimEnd("`r", "`n") -ceq (Get-StampKey)
}

function Write-Stamp { $t = "$Stamp.tmp.$PID"; [IO.File]::WriteAllText($t, "$(Get-StampKey)`n"); Move-Item -Force -LiteralPath $t -Destination $Stamp }

$ProbeLog = ''
function Invoke-Probe {   # does $Bin start? `--version`, stdin closed, a timeout; 124 when it ran out of time
  if (-not (Test-Path -LiteralPath $Bin -PathType Leaf)) { return 1 }
  $tmp = if ($env:TMPDIR) { $env:TMPDIR } else { [IO.Path]::GetTempPath() }
  $script:ProbeLog = Join-Path $tmp "lisp-mcp-probe.$PID"
  $psi = [Diagnostics.ProcessStartInfo]::new($Bin, '--version')
  $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
  try { $p = [Diagnostics.Process]::Start($psi) } catch { [IO.File]::WriteAllText($script:ProbeLog, "$($_.Exception.InnerException.Message)`n"); return 126 }
  $p.StandardInput.Close()
  $null = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
  if (-not $p.WaitForExit($ProbeTimeout * 1000)) { try { $p.Kill($true) } catch { }; return 124 }
  $p.WaitForExit()
  [IO.File]::WriteAllText($script:ProbeLog, $err.Result)
  $p.ExitCode
}
function Remove-ProbeLog { if ($script:ProbeLog) { Remove-Item -Force -LiteralPath $script:ProbeLog -ErrorAction SilentlyContinue } }

# The environment of one Lisp process running lisp-mcp-launch.lisp.
function Set-LispEnv([string]$Action, [string]$Output) {
  $vars = [ordered]@{ LISP_MCP_ACTION = $Action; LISP_MCP_SOURCE = $Source; LISP_MCP_VERSION = $Version; LISP_MCP_REGISTRY = $Registry
    LISP_MCP_OUTPUT = $Output; LISP_MCP_WORKSPACE = $Workspace; LISP_MCP_ARGS = $script:Joined; LISP_MCP_CACHE = $Cache }
  $saved = @{}
  foreach ($k in $vars.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $vars[$k]) }
  $saved
}
function Restore-Env($Saved) { foreach ($k in $Saved.Keys) { [Environment]::SetEnvironmentVariable($k, $Saved[$k]) } }
$RosArgs = @('+Q', 'run', '--', '--dynamic-space-size', $HeapMb, '--non-interactive', '--load', (Join-Path $Here 'lisp-mcp-launch.lisp'))

function Invoke-LispQuiet([string]$Action, [string]$Output) {   # stdin closed, all output to stderr; its exit status
  $saved = Set-LispEnv $Action $Output
  try {
    $global:LASTEXITCODE = 0
    $null | & ros @RosArgs 2>&1 | ForEach-Object { Write-Err ([string]$_) }
    $LASTEXITCODE
  } finally { Restore-Env $saved }
}

function Set-Joined([string[]]$A) { $script:Joined = ($A -join [char]0x1f) }

# Build: step 1, with the cl-repository client, installs into the private tree and writes
# $Registry; step 2 is another process without the client that writes the executable.
function Invoke-BuildSteps([string]$Output) {
  Set-Joined @()
  $s = Invoke-LispQuiet 'install' $Output
  if ($s -ne 0) { return $s }
  Invoke-LispQuiet 'build' $Output
}

function Set-Executable([string]$From) {   # $From becomes $Bin; a running $Bin is renamed aside first
  if (Test-Path -LiteralPath $Bin) {
    try { Move-Item -Force -LiteralPath $From -Destination $Bin -ErrorAction Stop; return }
    catch {
      $old = "$Bin.old.$PID"
      Move-Item -Force -LiteralPath $Bin -Destination $old
      Move-Item -Force -LiteralPath $From -Destination $Bin
      Remove-Item -Force -LiteralPath $old -ErrorAction SilentlyContinue
      return
    }
  }
  Move-Item -Force -LiteralPath $From -Destination $Bin
}

function Invoke-Build {   # build $Bin once: under a lock, into a temporary file, then renamed; its exit status
  Invoke-WithBuildLock 'lisp-mcp' $Bin {
    param($tmp)
    # Rebuild (the executable did not start): unless another start rebuilt it meanwhile
    if ((Test-Path -LiteralPath $Bin -PathType Leaf) -and -not $script:ForceBuild -and -not ($script:Rebuild -and (Invoke-Probe) -ne 0)) { return 0 }
    $status = Invoke-BuildSteps $tmp
    if ($status -ne 0) { return $status }
    if (-not (Test-Path -LiteralPath $tmp -PathType Leaf)) { Write-Err "lisp-mcp: the build wrote no $tmp"; return 1 }
    Set-Executable $tmp
    0
  }
}

function Confirm-Bin {   # make $Bin an executable that starts: build it when missing, rebuild once when it does not start
  if (-not (Test-Path -LiteralPath $Bin -PathType Leaf)) {
    # First start: install from ghcr.io and dump the executable. stdout is the
    # MCP channel, so the build talks on stderr only.
    Write-Err "lisp-mcp: building $Bin (first start; later starts are instant)"
    if ((Invoke-Build) -ne 0) { return $false }
  }
  if (Test-StampOk) { return $true }
  $status = Invoke-Probe
  if ($status -eq 0) { Remove-ProbeLog; Write-Stamp; return $true }
  if ($status -eq 124) {
    Remove-ProbeLog
    Write-Err "lisp-mcp: $Bin did not answer --version in ${ProbeTimeout}s; starting it anyway"
    return $true
  }
  $why = if ($ProbeLog -and (Test-Path -LiteralPath $ProbeLog)) { @(Get-Content -LiteralPath $ProbeLog -TotalCount 1)[0] } else { '' }
  Write-Err "lisp-mcp: $Bin does not start (exit $status$(if ($why) { ": $why" })); rebuilding it"
  $script:Rebuild = $true
  if ((Invoke-Build) -ne 0) { Remove-ProbeLog; return $false }
  $status = Invoke-Probe
  if ($status -ne 0) {
    Write-Err "lisp-mcp: the rebuilt $Bin does not start either (exit ${status}):"
    if ($ProbeLog -and (Test-Path -LiteralPath $ProbeLog)) { Get-Content -LiteralPath $ProbeLog | ForEach-Object { Write-Err $_ } }
    Remove-ProbeLog; return $false
  }
  Remove-ProbeLog; Write-Stamp
  $true
}

# --- One server for every session (lisp-mcp >= 0.22.0, lisp-mcp#118) ---------
# `lisp-mcp.ps1 server CMD` runs one long-lived lisp-mcp over HTTP on loopback
# for every client session; clients connect by URL (/mcp all tools, /code,
# /image). State: $StateDir (pid, its start time, port, version, token (owner-only), log, lock).
# A pid counts as the server only with the start time recorded for it: the system gives the
# number of a process that ended to another program (#326). Any other pid file is stale: status
# says down, start starts, stop and restart kill nothing.
#   start     start it unless it answers; safe when several callers race (lock).
#             A live server that does not answer is waited for, never replaced;
#             a port that another process holds is an error that names it
#   status    up (exit 0), alive but not answering (3) or down (1), pid, port,
#             version, log, how the last server ended; says when the launcher's
#             version is newer than the running one (it never kills it)
#   stop      stop it (its images stop with it)
#   restart   stop, then start
#   headers   start it if needed (in the background), then print the request
#             headers as JSON: the token and Lisp-Mcp-Root (the project).
#             Claude Code `headersHelper`; it runs on every connect. A server
#             that did not come up is reported on stderr.
#   url       the /mcp URL
# Env: LISP_MCP_PORT (7391), LISP_MCP_SERVER_ROOT ($HOME: the bound; sessions
# narrow it with Lisp-Mcp-Root), LISP_MCP_SERVER_ROOTS (more bounds, ';'-separated; Windows default:
# the starting project's drive when it is outside $HOME), LISP_MCP_STATE_DIR, LISP_MCP_START_TIMEOUT (60 s),
# LISP_MCP_LOG_MAX (10 MB: the log moves to server.log.1 at start past that),
# LISP_MCP_SAVE_IDLE (3600: seconds without a call until an image goes to disk, into images/
# in the state directory, and comes back with the next call, lisp-mcp#220; off: it stays in
# memory, as on Windows),
# LISP_MCP_ORPHAN_TIMEOUT (14400: seconds after a session's last call until the images
# of an ended session are stopped, lisp-mcp#219; off: kept),
# LISP_MCP_INDEX_CACHE (index/ in the cache directory: the code index on disk,
# lisp-mcp#217; off: none).
# Windows: the server starts hidden through ShellExecute (cmd /c, its stdout and stderr in
# $StateDir/server.out), so it holds none of the caller's handles (a hook's stdout pipe would
# keep Claude Code waiting). The pid file names that cmd; stop ends its process tree. When the
# server ends by itself, that cmd writes its exit status to server.exit; the next start logs it with
# the time and what the server printed last (SBCL's "Heap exhausted, game over" goes to stderr
# only) and keeps the output as server.out.1 (lisp-mcp#192).
$StateDir = if ($env:LISP_MCP_STATE_DIR) { $env:LISP_MCP_STATE_DIR } else {
  Join-Path $(if ($env:XDG_STATE_HOME) { $env:XDG_STATE_HOME } else { Join-Path $UserHome '.local/state' }) 'lisp-mcp' }
$Port = if ($env:LISP_MCP_PORT) { $env:LISP_MCP_PORT } else { '7391' }
$ServerRoot = if ($env:LISP_MCP_SERVER_ROOT) { $env:LISP_MCP_SERVER_ROOT } else { $UserHome }
# Every bound (one --root each, lisp-mcp >= 0.23.0, lisp-mcp#127): $ServerRoot first, then
# LISP_MCP_SERVER_ROOTS (';'-separated on Windows). Unset on Windows: also the drive of the project
# that starts the server when it is not under $ServerRoot (projects on D: with $HOME on C:).
$ServerRoots = @($ServerRoot)
if ($env:LISP_MCP_SERVER_ROOTS) { $ServerRoots += @($env:LISP_MCP_SERVER_ROOTS.Split([IO.Path]::PathSeparator) | Where-Object { $_ }) }
elseif ($IsWindows) {
  $full = [IO.Path]::GetFullPath($Root); $base = [IO.Path]::GetFullPath($ServerRoot).TrimEnd('\', '/') + '\'
  if (-not $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { $ServerRoots += [IO.Path]::GetPathRoot($full) }
}
$StartTimeout = if ($env:LISP_MCP_START_TIMEOUT) { [int]$env:LISP_MCP_START_TIMEOUT } else { 60 }
# images cannot be saved on Windows yet (cl-stack-micro#5)
$SaveIdle = if ($env:LISP_MCP_SAVE_IDLE) { $env:LISP_MCP_SAVE_IDLE } elseif ($IsWindows) { 'off' } else { '3600' }
$OrphanTimeout = if ($env:LISP_MCP_ORPHAN_TIMEOUT) { $env:LISP_MCP_ORPHAN_TIMEOUT } else { '14400' }
$IndexCache = if ($env:LISP_MCP_INDEX_CACHE) { $env:LISP_MCP_INDEX_CACHE } else { Join-Path $Cache 'index' }
if ($IndexCache -ceq 'off') { $IndexCache = ''; Remove-Item Env:LISP_MCP_INDEX_CACHE }   # the server reads it too
$LogMax = if ($env:LISP_MCP_LOG_MAX) { [long]$env:LISP_MCP_LOG_MAX } else { 10485760 }
$SLog = Join-Path $StateDir 'server.log'; $SPid = Join-Path $StateDir 'server.pid'; $SPort = Join-Path $StateDir 'server.port'
$SStart = Join-Path $StateDir 'server.start'   # "PID START": which process of that number it is
$SOut = Join-Path $StateDir 'server.out'; $SExit = Join-Path $StateDir 'server.exit'; $SVer = Join-Path $StateDir 'server.version'; $SToken = Join-Path $StateDir 'token'; $SLock = Join-Path $StateDir 'server.lock'
$LogErrors = $false   # a background start: errors go to the server log, nobody reads its stderr

function Write-ServerErr([string]$Line) { if ($script:LogErrors) { Write-Note $Line } else { Write-Err $Line } }

function Set-OwnerOnly([string]$Path, [switch]$Directory) {   # chmod 600 / 700
  if (-not $IsWindows) {
    [IO.File]::SetUnixFileMode($Path, $(if ($Directory) { 'UserRead, UserWrite, UserExecute' } else { 'UserRead, UserWrite' }))
    return
  }
  $acl = if ($Directory) { [Security.AccessControl.DirectorySecurity]::new() } else { [Security.AccessControl.FileSecurity]::new() }
  $acl.SetAccessRuleProtection($true, $false)
  $me = [Security.Principal.WindowsIdentity]::GetCurrent().User
  $inherit = if ($Directory) { 'ContainerInherit, ObjectInherit' } else { 'None' }
  $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($me, 'FullControl', $inherit, 'None', 'Allow'))
  Set-Acl -LiteralPath $Path -AclObject $acl
}

function New-StateDir {
  if (-not (Test-Path -LiteralPath $StateDir -PathType Container)) {
    $null = New-Item -ItemType Directory -Force -Path $StateDir
    Set-OwnerOnly $StateDir -Directory
  }
}

function Get-Health([int]$Seconds = 2) {   # the /health body, '' when nothing answers
  $c = [Net.Http.HttpClient]::new(); $c.Timeout = [TimeSpan]::FromSeconds($Seconds)
  try { $c.GetStringAsync("http://127.0.0.1:$Port/health").GetAwaiter().GetResult() } catch { '' } finally { $c.Dispose() }
}
function Test-ServerUp { (Get-Health).StartsWith('lisp-mcp ') }
function Get-RunningVersion { $h = Get-Health; if ($h -match '^lisp-mcp (\S+)') { $Matches[1] } else { '' } }
function Get-ServerPid {
  if (-not (Test-Path -LiteralPath $SPid -PathType Leaf)) { return $null }
  $t = ([IO.File]::ReadAllText($SPid)).Trim()
  if ($t -match '^[0-9]+$') { [int]$t } else { $null }
}
function Get-StartKey([Diagnostics.Process]$Process) { "$($Process.Id) $($Process.StartTime.ToFileTimeUtc())" }
function Test-PidAlive {   # does the pid file name our server, and does it run? Not when another program has that pid now
  $id = Get-ServerPid
  if ($null -eq $id) { return $false }
  try {
    $p = [Diagnostics.Process]::GetProcessById($id)
    if ($p.HasExited) { return $false }
    $key = Get-StartKey $p
    $recorded = if (Test-Path -LiteralPath $SStart -PathType Leaf) { ([IO.File]::ReadAllText($SStart)).Trim() } else { '' }
    if ($recorded.StartsWith("$id ")) { return $recorded -ceq $key }
    # no start time for this pid (a launcher before #326 wrote it): our cmd writes to this server.out
    $line = (Get-CimInstance Win32_Process -Filter "ProcessId=$id" -Property CommandLine).CommandLine
    [bool]$line -and $line.Contains("> `"$SOut`"", [StringComparison]::OrdinalIgnoreCase)
  } catch { $false }   # gone, or not ours to look at
}
function Get-PortHolder {   # who listens on $Port, for a message; '' when nobody does
  $id = if ($IsWindows) { @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | ForEach-Object OwningProcess)[0] }
        elseif (Get-Command lsof -ErrorAction SilentlyContinue) { @(& lsof -nP "-iTCP:$Port" -sTCP:LISTEN -t 2>$null)[0] }
  if (-not $id) { return '' }
  $p = Get-Process -Id $id -ErrorAction SilentlyContinue
  if ($p) { "pid $id ($($p.ProcessName))" } else { "pid $id, which has ended: a process it started still has its socket" }
}
function Get-LastEnd {   # how the last server ended, as lines; none after a stop or while one runs
  if (-not (Test-Path -LiteralPath $SExit -PathType Leaf)) { return }
  $at = (Get-Item -LiteralPath $SExit).LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
  "the server started before ended at $at, exit status $(([IO.File]::ReadAllText($SExit)).Trim())"
  if (Test-Path -LiteralPath $SOut -PathType Leaf) { Get-Content -LiteralPath $SOut -Tail 40 | Where-Object { $_.Trim() } | ForEach-Object { "  $_" } }
}
function Save-LastEnd {   # before a start: that into the log, its output aside
  $lines = @(Get-LastEnd)
  if ($lines.Count) { Write-Note ($lines -join "`n") }
  if ((Test-Path -LiteralPath $SOut -PathType Leaf) -and (Get-Item -LiteralPath $SOut).Length -gt 0) { Move-Item -Force -LiteralPath $SOut -Destination "$SOut.1" }
  Remove-Item -Force -LiteralPath $SExit -ErrorAction SilentlyContinue
}
function Write-Note([string]$Message) {
  try { New-StateDir; [IO.File]::AppendAllText($SLog, "$([DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')) lisp-mcp.ps1: $Message`n") } catch { }
}

function Confirm-Token {   # an owner-only file with 64 hex digits, made once
  New-StateDir
  if ((Test-Path -LiteralPath $SToken -PathType Leaf) -and (Get-Item -LiteralPath $SToken).Length -gt 0) { Set-OwnerOnly $SToken; return }
  $tok = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32)).ToLowerInvariant()
  $tmp = "$SToken.tmp.$PID"
  [IO.File]::WriteAllText($tmp, "$tok`n"); Set-OwnerOnly $tmp
  Move-Item -Force -LiteralPath $tmp -Destination $SToken
}

function Move-BigLog {
  if ((Test-Path -LiteralPath $SLog -PathType Leaf) -and (Get-Item -LiteralPath $SLog).Length -gt $LogMax) { Move-Item -Force -LiteralPath $SLog -Destination "$SLog.1" }
}

function Wait-Up([int]$Seconds) {   # $true once /health answers
  for ($i = 0; $i -lt $Seconds * 4; $i++) { if (Test-ServerUp) { return $true }; Start-Sleep -Milliseconds 250 }
  $false
}

function Show-VersionNote {   # the launcher has a newer lisp-mcp than the running server: tell, never kill
  $running = Get-RunningVersion
  if ($running -and $running -cne $Version) {
    "lisp-mcp: the server runs $running; this launcher has $Version. ``lisp-mcp.ps1 server restart`` switches (its images stop)."
  }
}

function Lock-Server {   # a directory lock; one older than START_TIMEOUT + 30 s is stale
  $waited = 0
  while ($true) {
    try { $null = New-Item -ItemType Directory -Path $SLock -ErrorAction Stop; return $true } catch { }
    $l = Get-Item -LiteralPath $SLock -ErrorAction SilentlyContinue
    if ($l -and $l.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddSeconds( - ($StartTimeout + 30))) { Remove-Item -Force -Recurse -LiteralPath $SLock -ErrorAction SilentlyContinue; continue }
    Start-Sleep -Milliseconds 250; $waited++
    if ($waited -gt ($StartTimeout + 30) * 4) { Write-ServerErr "lisp-mcp: $SLock is held"; return $false }
  }
}

function ConvertTo-ArgLine([string[]]$Items) {   # msvcrt quoting, for ShellExecute's one argument string
  ($Items | ForEach-Object {
      if ($_ -and $_ -notmatch '[\s"]') { $_ } else { '"' + ($_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"' }
    }) -join ' '
}

function Start-Server {   # 0 when it answers
  New-StateDir
  if (Test-ServerUp) { return 0 }
  if (-not (Lock-Server)) { return 1 }
  try { Start-Locked } finally { Remove-Item -Force -Recurse -LiteralPath $SLock -ErrorAction SilentlyContinue }
}

function Start-Locked {   # Start-Server's work, under the lock
  if (Test-ServerUp) { return 0 }                         # another caller started it meanwhile
  if (Test-PidAlive) {                                    # started, not answering yet (or hung)
    if (Wait-Up $StartTimeout) { return 0 }
    Write-ServerErr "lisp-mcp: pid $(Get-ServerPid) does not answer on port $Port; see $SLog, or lisp-mcp.ps1 server restart"
    return 1
  }
  # no live server of ours: a listener on the port would fail the new one (a stopped one may take a moment)
  for ($i = 0; $i -lt 12 -and ($holder = Get-PortHolder); $i++) { Start-Sleep -Milliseconds 250 }
  if ($holder) { Write-ServerErr "lisp-mcp: port $Port is held by $holder; nothing started"; return 1 }
  Remove-Item -Force -LiteralPath $SPid, $SStart -ErrorAction SilentlyContinue   # stale: the process is gone, or not ours
  if ($Source -cne 'checkout' -and -not $env:LISP_MCP_BIN) {
    $w = [IO.StreamWriter]::new($SLog, $true); $w.AutoFlush = $true
    $old = [Console]::Error; [Console]::SetError($w)
    try { $ok = Confirm-Bin } finally { [Console]::SetError($old); $w.Dispose() }
    if (-not $ok) { Write-ServerErr "lisp-mcp: the build failed; see $SLog"; return 1 }
  }
  Confirm-Token
  Move-BigLog
  Save-LastEnd
  Write-Note "starting $Bin on 127.0.0.1:$Port (roots $($ServerRoots -join ', '))"
  $argv = @('--transport', 'http', '--host', '127.0.0.1', '--port', $Port)
  foreach ($r in $ServerRoots) { $argv += '--root', $r }
  $argv += '--token-file', $SToken, '--log', $SLog
  if ($IndexCache) { $argv += '--index-cache', $IndexCache }
  if ($OrphanTimeout -cne 'off') { $argv += '--orphan-timeout', $OrphanTimeout }
  if ($SaveIdle -cne 'off') { $argv += '--save-idle', $SaveIdle, '--image-dir', (Join-Path $StateDir 'images') }
  $exe = $Bin
  if ($Source -ceq 'checkout') { $exe = (Get-Process -Id $PID).Path; $argv = @('-NoProfile', '-NonInteractive', '-File', $PSCommandPath) + $argv }   # loads the checkouts on each start
  # cmd /c keeps the server's stdout and stderr in server.out (a crash before it opens --log shows there;
  # not the log itself: Windows refuses the server a file that cmd holds open)
  # `call echo` reads the exit status after the server ended, not when cmd reads the line
  $line = "$(ConvertTo-ArgLine (@($exe) + $argv)) > `"$SOut`" 2>&1 & > `"$SExit`" call echo %^errorlevel%"
  try { $p = Start-Process -FilePath $env:ComSpec -ArgumentList "/d /s /c `"$line`"" -WindowStyle Hidden -PassThru -ErrorAction Stop }
  catch { Write-ServerErr "lisp-mcp: cannot start ${exe}: $($_.Exception.Message)"; return 1 }
  try { [IO.File]::WriteAllText($SStart, "$(Get-StartKey $p)`n") } catch { }   # before the pid; none when it has ended already
  [IO.File]::WriteAllText($SPid, "$($p.Id)`n"); [IO.File]::WriteAllText($SPort, "$Port`n"); [IO.File]::WriteAllText($SVer, "$Version`n")
  if (Wait-Up $StartTimeout) { return 0 }
  Write-ServerErr "lisp-mcp: the server did not answer within ${StartTimeout}s; see $SLog and $SOut"
  1
}

function Start-ServerInBackground {   # `server start` in a hidden pwsh that holds none of our handles
  $pwsh = (Get-Process -Id $PID).Path
  $null = Start-Process -FilePath $pwsh -WindowStyle Hidden -ArgumentList (ConvertTo-ArgLine @('-NoProfile', '-NonInteractive', '-File', $PSCommandPath, 'server', 'start', '--log-errors'))
}

function Get-ProcessTree([int]$Id) {   # $Id and what it started, as Process objects
  $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, CreationDate)
  $tree = @($all | Where-Object ProcessId -EQ $Id)
  for ($i = 0; $i -lt $tree.Count; $i++) {   # one older than its "parent" has a reused parent id
    $p = $tree[$i]; $tree += @($all | Where-Object { $_.ParentProcessId -eq $p.ProcessId -and $_.CreationDate -ge $p.CreationDate })
  }
  foreach ($p in $tree) { try { [Diagnostics.Process]::GetProcessById($p.ProcessId) } catch { } }
}

function Stop-Server {
  if (-not (Test-PidAlive)) { Remove-Item -Force -LiteralPath $SPid, $SStart -ErrorAction SilentlyContinue; 'lisp-mcp: not running'; return 0 }
  $id = Get-ServerPid
  # the tree is read first: Kill($true) goes from the top down, and an image's ros.exe ends by itself
  # once the one above it is gone, so its Lisp was not found and lived on for a minute
  foreach ($p in @(Get-ProcessTree $id)) { try { $p.Kill() } catch { } }
  for ($i = 0; $i -lt 40 -and (Test-PidAlive); $i++) { Start-Sleep -Milliseconds 250 }
  Remove-Item -Force -LiteralPath $SPid, $SStart, $SExit -ErrorAction SilentlyContinue   # asked for: no crash to tell of
  Write-Note "stopped pid $id"
  "lisp-mcp: stopped pid $id"
  0
}

function Show-ServerStatus {
  if (Test-ServerUp) {
    $id = if (Test-PidAlive) { Get-ServerPid }
    "lisp-mcp $(Get-RunningVersion): up on http://127.0.0.1:$Port/ (/mcp, /code, /image), pid $(if ($null -ne $id) { $id } else { '?' })"
    "  log $SLog; token $SToken; roots $($ServerRoots -join '; ')"
    Show-VersionNote
    return 0
  }
  if (Test-PidAlive) {   # busy (a long GC) or hung: ask once more, with patience
    if ((Get-Health 8).StartsWith('lisp-mcp ')) { "lisp-mcp: up on http://127.0.0.1:$Port/, slow to answer (pid $(Get-ServerPid))"; return 0 }
    "lisp-mcp: not answering on port $Port, but pid $(Get-ServerPid) is alive (starting, busy or hung); see $SLog"
    return 3
  }
  $holder = Get-PortHolder
  "lisp-mcp: down on port $Port$(if ($holder) { "; the port is held by $holder" })"
  Get-LastEnd
  1
}

function Write-Headers {   # never fails and prints only JSON: a failed start shows on the next connect
  try { Confirm-Token } catch { }
  if (-not (Test-ServerUp)) {
    # in the background: a first build outlasts the client's helper timeout
    try { Start-ServerInBackground } catch { }
    if (-not (Wait-Up 8)) {
      # the headers are printed all the same: a client that connects without them to a server that
      # comes up a moment later gets a 401 and may look for OAuth (lisp-mcp#190)
      Write-Err "lisp-mcp: the server did not come up on port $Port within 8 s; see lisp-mcp.ps1 server status and $SLog"
    }
  }
  $root = if ($env:LISP_MCP_ROOT) { $env:LISP_MCP_ROOT } elseif ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }
  $tok = try { @(Get-Content -LiteralPath $SToken -TotalCount 1 -ErrorAction Stop)[0] } catch { '' }
  [ordered]@{ Authorization = "Bearer $tok"; 'Lisp-Mcp-Root' = $root } | ConvertTo-Json -Compress
}

$a = @($args | ForEach-Object { [string]$_ })
if ($a.Count -and $a[0] -ceq 'server') {
  $LogErrors = $a -ccontains '--log-errors'
  switch -CaseSensitive ($(if ($a.Count -gt 1) { $a[1] } else { '' })) {
    'start' { $s = Start-Server; if ($s -eq 0 -and -not $LogErrors) { Show-VersionNote; "lisp-mcp: up on http://127.0.0.1:$Port/" }; exit $s }
    'stop' { @(Stop-Server) | Select-Object -SkipLast 1; exit 0 }
    'restart' { $null = Stop-Server; $s = Start-Server; if ($s -eq 0) { "lisp-mcp: up on http://127.0.0.1:$Port/" }; exit $s }
    'status' { $out = @(Show-ServerStatus); $out | Select-Object -SkipLast 1; exit $out[-1] }
    'headers' { Write-Headers; exit 0 }
    'url' { "http://127.0.0.1:$Port/mcp"; exit 0 }
    default {
      $lines = [IO.File]::ReadAllLines($PSCommandPath); $on = $false
      foreach ($l in $lines) { if ($l.StartsWith('# --- One server')) { $on = $true }; if ($on) { Write-Err $l }; if ($l.StartsWith('# LISP_MCP_LOG_MAX')) { break } }
      exit 2
    }
  }
}

switch -CaseSensitive ($(if ($a.Count) { $a[0] } else { '' })) {
  '--build' {
    if ($Source -cne 'oci') { Write-Err 'lisp-mcp.ps1 --build uses the published package (unset LISP_MCP_SOURCE)'; exit 2 }
    $ForceBuild = $true
    if ((Invoke-Build) -ne 0) { exit 1 }
    $ForceBuild = $false
    if (Confirm-Bin) { exit 0 } else { exit 1 }
  }
  '--which' {
    if ($Source -ceq 'checkout') { "checkouts under $Workspace" }
    elseif (Test-Path -LiteralPath $Bin -PathType Leaf) { $Bin }
    else { "ghcr.io/egao1980/cl-systems/lisp-mcp:$Version (loaded on each start; run --build)" }
    exit 0
  }
}

if ($a -cnotcontains '--root') { $a += '--root', $Root }

function Invoke-Serve {   # install (stderr), then serve from the OCI tree on this process's stdin / stdout
  Set-Joined $a
  $s = Invoke-LispQuiet 'install' $Bin
  if ($s -ne 0) { exit $s }
  $saved = Set-LispEnv 'serve' $Bin
  $global:LASTEXITCODE = 0
  & ros @RosArgs
  $code = $LASTEXITCODE
  Restore-Env $saved
  exit $code
}

if ($Source -cne 'checkout') {
  if (-not (Confirm-Bin)) { Write-Err 'lisp-mcp: build failed; serving from the OCI cache'; Invoke-Serve }
  $global:LASTEXITCODE = 0
  & $Bin @a
  exit $LASTEXITCODE
}
Invoke-Serve
