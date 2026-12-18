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
# :sb-core-compression, a number = that zstd level, no = uncompressed).
# The first start builds the executable (lisp-mcp and deps from ghcr.io) into
# ~/.cache/lisp-mcp/ (XDG_CACHE_HOME); bootstrap does it ahead of time so the MCP client
# does not wait. A build is two Lisp processes (install with the cl-repository client, then
# load and save without it); several servers starting at once share one build under a lock.
# A sidecar stamp ($BIN.stamp) records the Lisp, OS release, arch and cl-repo client the
# executable last started under; when one changes, `$BIN --version` runs once with a timeout
# and an executable that no longer starts is rebuilt once (lisp-workspace#199).
# On Windows the executable is lisp-mcp-<version>.exe; a running one is renamed aside, not
# overwritten, when a build replaces it.

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$Here = $PSScriptRoot
$Workspace = (Resolve-Path (Join-Path $Here '../..')).ProviderPath
$UserHome = if ($env:HOME) { $env:HOME } else { $HOME }
$Version = if ($env:LISP_MCP_VERSION) { $env:LISP_MCP_VERSION } else { '0.21.0' }
$Cache = Join-Path $(if ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME } else { Join-Path $UserHome '.cache' }) 'lisp-mcp'
$ExeSuffix = if ($IsWindows) { '.exe' } else { '' }
$Bin = if ($env:LISP_MCP_BIN) { $env:LISP_MCP_BIN } else { Join-Path $Cache "lisp-mcp-$Version$ExeSuffix" }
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
$RosArgs = @('+Q', 'run', '--', '--dynamic-space-size', '4096', '--non-interactive', '--load', (Join-Path $Here 'lisp-mcp-launch.lisp'))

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
  $lock = "$Bin.lock"; $tmp = "$Bin.tmp.$PID"
  $dir = Split-Path -Parent $Bin
  try { $null = New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop } catch { Write-Err "lisp-mcp: cannot create $dir"; return 1 }
  while ($true) {
    try { $null = New-Item -ItemType Directory -Path $lock -ErrorAction Stop; break } catch { }
    # no lock there: the directory is not writable, waiting would never end
    if (-not (Test-Path -LiteralPath $lock -PathType Container)) { Write-Err "lisp-mcp: cannot write to $dir"; return 1 }
    # a stale lock (a build killed mid-way) is older than half an hour
    if ((Get-Item -LiteralPath $lock).LastWriteTimeUtc -lt [DateTime]::UtcNow.AddMinutes(-30)) { Remove-Item -Force -LiteralPath $lock -ErrorAction SilentlyContinue; continue }
    Write-Err "lisp-mcp: waiting for another build of $Bin"
    Start-Sleep -Seconds 3
  }
  $status = 0
  try {
    # Rebuild (the executable did not start): unless another start rebuilt it meanwhile
    if (-not (Test-Path -LiteralPath $Bin -PathType Leaf) -or $script:ForceBuild -or ($script:Rebuild -and (Invoke-Probe) -ne 0)) {
      $status = Invoke-BuildSteps $tmp
      if ($status -eq 0) {
        if (Test-Path -LiteralPath $tmp -PathType Leaf) { Set-Executable $tmp } else { Write-Err "lisp-mcp: the build wrote no $tmp"; $status = 1 }
      }
      Remove-Item -Force -LiteralPath $tmp -ErrorAction SilentlyContinue
    }
  } finally { Remove-Item -Force -LiteralPath $lock -ErrorAction SilentlyContinue }
  $status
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

$a = @($args | ForEach-Object { [string]$_ })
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
