#!/usr/bin/env pwsh
#Requires -Version 7.5
# cl-stack-code, the cl-stack coding agent (egao1980/cl-stack-code), as a fast-start executable.
# PowerShell version of cl-stack-code.sh, for Windows: same arguments, environment, cache and
# build steps; change the two together. Tests: scripts/test-launcher-rebuild.ps1.
#
#   cl-stack-code.ps1 [args]       run it: interactive, or -p "PROMPT" headless; args pass through
#   cl-stack-code.ps1 --acp [args] serve the Agent Client Protocol for editors (needs >= 0.11.0)
#   cl-stack-code.ps1 --build      install cl-stack-code from ghcr.io and write the executable
#   cl-stack-code.ps1 --which      print the executable path (building it when missing)
#   cl-stack-code.ps1 --prune      delete the executables of other versions and Lisps, and the
#                                  installed systems no executable needs; a build keeps them,
#                                  as an editor's configuration may name one
#
# Env: CL_STACK_CODE_VERSION (OCI tag, default below), CL_STACK_CODE_BIN (executable path),
# CL_STACK_CODE_PROVIDERS (in-process model providers to install with it: "llama-cpp",
# "vllm-cpp", or both; their own executable, named with a +llama-cpp suffix; >= 0.18.0),
# CL_STACK_CODE_COMPRESSION (the saved core: auto (default) = zstd when the SBCL has
# :sb-core-compression, a number = that zstd level, no = uncompressed).
# The first run builds the executable (cl-stack-code and deps from ghcr.io through the
# cl-repository client) into ~/.cache/cl-stack-code/ (XDG_CACHE_HOME); bootstrap does it ahead
# of time. The executable's name carries the version and the Lisp (and .exe on Windows), so
# bumping VERSION or upgrading SBCL builds a new one. Needs Roswell (ros) and the
# cl-repository client (~/.cl-repository-client). Build output goes to stderr only.
# Runs started at once share one build under a lock (launcher-lock.ps1). A copy of this script on
# its own (downloaded) fetches that file and the build driver, cl-stack-code-launch.lisp, from
# egao1980/lisp-workspace.

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$Self = Get-Item -LiteralPath $PSCommandPath
if ($Self.LinkType) { $Self = $Self.ResolveLinkTarget($true) }   # a symlink (e.g. on PATH): find the script
$Here = Split-Path -Parent $Self.FullName
$RawUrl = 'https://raw.githubusercontent.com/egao1980/lisp-workspace/main/scripts'
$UserHome = if ($env:HOME) { $env:HOME } else { $HOME }
$Version = if ($env:CL_STACK_CODE_VERSION) { $env:CL_STACK_CODE_VERSION } else { '0.22.0' }
$AcpMin = '0.11.0'
$Cache = Join-Path $(if ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME } else { Join-Path $UserHome '.cache' }) 'cl-stack-code'
$ExeSuffix = if ($IsWindows) { '.exe' } else { '' }
$ClientDir = if ($env:CL_REPOSITORY_DEST) { $env:CL_REPOSITORY_DEST } else { Join-Path $UserHome '.cl-repository-client' }
$env:PATH = (Join-Path $UserHome '.roswell/bin') + [IO.Path]::PathSeparator + $env:PATH
$ForceBuild = $false; $Rebuild = $false

function Write-Err([string]$Line) { [Console]::Error.WriteLine($Line) }
function Die([string]$Message) { Write-Err "cl-stack-code: $Message"; exit 2 }

function Get-RosConfig([string]$Key) {   # a Roswell setting, read from its config file
  # No Lisp starts on the way to an existing executable (`ros config show` runs an SBCL).
  $rh = if ($env:ROSWELL_HOME) { $env:ROSWELL_HOME } else { Join-Path $UserHome '.roswell' }
  $f = Join-Path $rh 'config'; $v = ''
  if (Test-Path -LiteralPath $f -PathType Leaf) {
    foreach ($l in [IO.File]::ReadAllLines($f)) { $p = $l.Split("`t"); if ($p[0] -ceq $Key -and $p.Count -ge 3) { $v = $p[2]; break } }
  }
  if (-not $v -and (Get-Command ros -ErrorAction SilentlyContinue)) { try { $v = ((& ros config show $Key 2>$null) -join '').Trim() } catch { } }
  $v
}

function Get-LispKey {   # the Roswell default Lisp and its version, e.g. sbcl-bin-2.4.11
  $impl = Get-RosConfig 'default.lisp'; if (-not $impl) { $impl = 'sbcl-bin' }
  $ver = Get-RosConfig "$impl.version"
  if ($ver -ceq 'system' -and $impl.StartsWith('sbcl')) {
    try { $ver = ((& sbcl --version 2>$null) -join ' ').Split(' ')[1] } catch { $ver = '' }
  }
  "$impl-$(if ($ver) { $ver } else { 'unknown' })"
}

function Get-ProvidersSuffix {   # CL_STACK_CODE_PROVIDERS="llama-cpp vllm-cpp" -> +llama-cpp+vllm-cpp (sorted)
  $list = @(([string]$env:CL_STACK_CODE_PROVIDERS) -split '[\s,]+' | Where-Object { $_ } | Sort-Object -Unique -Culture '')
  ($list | ForEach-Object { "+$_" }) -join ''
}

$LispKey = Get-LispKey
$Bin = if ($env:CL_STACK_CODE_BIN) { $env:CL_STACK_CODE_BIN } else { Join-Path $Cache "cl-stack-code-$Version-$LispKey$(Get-ProvidersSuffix)$ExeSuffix" }
$Natives = "$Bin.natives"
$Stamp = "$Bin.stamp"
$ProbeTimeout = if ($env:CL_STACK_CODE_PROBE_TIMEOUT) { [int]$env:CL_STACK_CODE_PROBE_TIMEOUT } else { 20 }

# The sidecar stamp records the Lisp, OS release, arch and cl-repo client the
# executable last started under. When one of them (or the executable) changes,
# `$Bin --version` runs once with a timeout; an executable that no longer
# starts is rebuilt once (lisp-workspace#199).
function Get-StampKey {
  $ck = 'none'
  if (Test-Path -LiteralPath $ClientDir -PathType Container) {
    $names = @(Get-ChildItem -Force -Name -LiteralPath $ClientDir); [Array]::Sort($names, [StringComparer]::Ordinal)
    $ck = (([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes(($names -join "`n")))[0..3] | ForEach-Object { $_.ToString('x2') }) -join '')
  }
  $os = [Environment]::OSVersion
  $arch = [Runtime.InteropServices.RuntimeInformation]::OSArchitecture
  "version=$Version lisp=$LispKey os=$($os.Platform)-$($os.Version) arch=$arch client=$ck size=$((Get-Item -LiteralPath $Bin).Length)"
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
  $script:ProbeLog = Join-Path $tmp "cl-stack-code-probe.$PID"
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

function Test-Stale([switch]$Quiet) {   # true when $Bin is missing or a foreign library it reopens is gone
  if (-not (Test-Path -LiteralPath $Bin -PathType Leaf)) { return $true }
  if (-not (Test-Path -LiteralPath $Natives -PathType Leaf)) { return $false }
  foreach ($lib in [IO.File]::ReadAllLines($Natives)) {
    if (-not $lib) { continue }
    if (Test-Path -LiteralPath $lib) { continue }
    if ((Get-Item -Force -LiteralPath $lib -ErrorAction SilentlyContinue).LinkType) { continue }
    if (-not $Quiet) { Write-Err "cl-stack-code: $lib is gone; rebuilding" }
    return $true
  }
  $false
}

function Get-Beside([string]$Name) {   # its path beside this script, else (a downloaded script) fetched once per version
  $f = Join-Path $Here $Name
  if (Test-Path -LiteralPath $f -PathType Leaf) { return $f }
  $dir = Join-Path $Cache "launcher-$Version"; $f = Join-Path $dir $Name
  if (-not (Test-Path -LiteralPath $f -PathType Leaf)) {
    $null = New-Item -ItemType Directory -Force -Path $dir
    try { Invoke-WebRequest -Uri "$RawUrl/$Name" -OutFile "$f.tmp.$PID" -ErrorAction Stop; Move-Item -Force -LiteralPath "$f.tmp.$PID" -Destination $f }
    catch { Remove-Item -Force -LiteralPath "$f.tmp.$PID" -ErrorAction SilentlyContinue; Die "cannot download $RawUrl/$Name" }
  }
  $f
}

function Invoke-LaunchBuild([string]$Out) {   # write $Out; its exit status
  if (-not (Get-Command ros -ErrorAction SilentlyContinue)) { Die 'needs Roswell (ros) on PATH: https://roswell.github.io' }
  $driver = Get-Beside 'cl-stack-code-launch.lisp'
  if (-not (Test-Path -LiteralPath $ClientDir -PathType Container)) {
    Die 'needs the cl-repository client: curl -fsSL https://raw.githubusercontent.com/egao1980/cl-repository/main/install.sh | bash'
  }
  # two images: install (with the cl-repository client), then dump (without
  # it, so cl-stack-code never runs on the client's older copies)
  foreach ($phase in 'install', 'dump') {
    $vars = [ordered]@{ CL_STACK_CODE_PHASE = $phase; CL_STACK_CODE_REGISTRY = "$Out.registry"; CL_STACK_CODE_VERSION = $Version
      CL_STACK_CODE_OUTPUT = $Out; CL_STACK_CODE_CACHE = $Cache; CL_STACK_CODE_NATIVES = "$Out.natives" }
    $saved = @{}
    foreach ($k in $vars.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $vars[$k]) }
    try {
      $global:LASTEXITCODE = 0
      $null | & ros +Q run -- --dynamic-space-size 4096 --non-interactive --no-userinit --load $driver 2>&1 | ForEach-Object { Write-Err ([string]$_) }
      $s = $LASTEXITCODE
    } finally { foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
    if ($s -ne 0) { Remove-Item -Force -LiteralPath "$Out.registry" -ErrorAction SilentlyContinue; return $s }
  }
  Remove-Item -Force -LiteralPath "$Out.registry" -ErrorAction SilentlyContinue
  0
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

function Remove-OtherExecutables {   # delete the executables (and their sidecars) of other versions and Lisps, same providers
  if ($env:CL_STACK_CODE_BIN) { Die "--prune is for the executables in $Cache; CL_STACK_CODE_BIN names one elsewhere" }
  if (-not (Test-Path -LiteralPath $Bin -PathType Leaf)) { Die "--prune keeps $Bin, which is not built yet: run --build first" }
  $name = Split-Path -Leaf $Bin
  $suffix = Get-ProvidersSuffix
  foreach ($f in @(Get-ChildItem -File -Force -LiteralPath $Cache -Filter 'cl-stack-code-*' -ErrorAction SilentlyContinue)) {
    $n = $f.Name
    $base = $n -creplace '\.(natives|stamp)$', ''
    # the build driver, and the files of a build under way
    if ($n -clike '*.lisp' -or $n -clike '*.tmp.*' -or $n -clike '*.registry' -or $base -ceq $name) { continue }
    # other provider sets are other executables
    $plus = $base.IndexOf('+')
    $has = if ($plus -ge 0) { $base.Substring($plus) } else { '' }
    if ($ExeSuffix -and $has.EndsWith($ExeSuffix)) { $has = $has.Substring(0, $has.Length - $ExeSuffix.Length) }
    if ($has -cne $suffix) { continue }
    Remove-Item -Force -LiteralPath $f.FullName -ErrorAction SilentlyContinue
    if ($n -ceq $base) {
      if (Test-Path -LiteralPath $f.FullName) { Write-Err "cl-stack-code: cannot remove $($f.FullName) (running?)" } else { "removed $($f.FullName)" }
    }
  }
  # the installed systems: systems-VERSION/, and systems/ of launchers before 0.22.0, which
  # every executable without a tree of its version may use
  $left = @(Get-ChildItem -File -Force -LiteralPath $Cache -Filter 'cl-stack-code-*' | Where-Object { $_.Name -cnotmatch '\.(lisp|registry|natives|stamp)$|\.tmp\.' } |
      ForEach-Object { ($_.Name -creplace '^cl-stack-code-', '').Split('-')[0] })
  $old = @($left | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Cache "systems-$_")) }).Count -gt 0
  foreach ($d in @(Get-ChildItem -Directory -Force -LiteralPath $Cache -Filter 'systems*' -ErrorAction SilentlyContinue)) {
    if ($d.Name -ceq 'systems') { if ($old) { continue } }
    elseif ($d.Name -cnotlike 'systems-*') { continue }
    else { $v = $d.Name.Substring(8); if ($v -ceq $Version -or $left -ccontains $v) { continue } }
    Remove-Item -Recurse -Force -LiteralPath $d.FullName -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $d.FullName) { Write-Err "cl-stack-code: cannot remove $($d.FullName) (in use?)" } else { "removed $($d.FullName)" }
  }
}

function Invoke-Build {   # build $Bin once: under a lock, into a temporary file, then renamed; its exit status
  . (Get-Beside 'launcher-lock.ps1')
  Invoke-WithBuildLock 'cl-stack-code' $Bin {
    param($tmp)
    # Rebuild (the executable did not start): unless another run rebuilt it meanwhile
    if (-not (Test-Stale -Quiet) -and -not $script:ForceBuild -and -not ($script:Rebuild -and (Invoke-Probe) -ne 0)) { return 0 }
    if (-not $script:Rebuild) { Write-Err "cl-stack-code: building $Bin (cl-stack-code $Version from ghcr.io; later starts are instant)" }
    $status = Invoke-LaunchBuild $tmp
    if ($status -eq 0 -and -not (Test-Path -LiteralPath $tmp -PathType Leaf)) { $status = 1 }
    if ($status -ne 0) { Write-Err "cl-stack-code: build failed (exit $status)"; return $status }
    Set-Executable $tmp
    if (Test-Path -LiteralPath "$tmp.natives") { Move-Item -Force -LiteralPath "$tmp.natives" -Destination $Natives } else { Remove-Item -Force -LiteralPath $Natives -ErrorAction SilentlyContinue }
    0
  }
}

function Confirm-Bin {   # make $Bin an executable that starts: build it when missing or stale, rebuild once when it does not start
  if (Test-Stale) { if ((Invoke-Build) -ne 0) { return $false } }
  if (Test-StampOk) { return $true }
  $status = Invoke-Probe
  if ($status -eq 0) { Remove-ProbeLog; Write-Stamp; return $true }
  if ($status -eq 124) {
    Remove-ProbeLog
    Write-Err "cl-stack-code: $Bin did not answer --version in ${ProbeTimeout}s; starting it anyway"
    return $true
  }
  $why = if ($ProbeLog -and (Test-Path -LiteralPath $ProbeLog)) { @(Get-Content -LiteralPath $ProbeLog -TotalCount 1)[0] } else { '' }
  Write-Err "cl-stack-code: $Bin does not start (exit $status$(if ($why) { ": $why" })); rebuilding it"
  $script:Rebuild = $true
  if ((Invoke-Build) -ne 0) { Remove-ProbeLog; return $false }
  $status = Invoke-Probe
  if ($status -ne 0) {
    Write-Err "cl-stack-code: the rebuilt $Bin does not start either (exit ${status}):"
    if ($ProbeLog -and (Test-Path -LiteralPath $ProbeLog)) { Get-Content -LiteralPath $ProbeLog | ForEach-Object { Write-Err $_ } }
    Remove-ProbeLog; return $false
  }
  Remove-ProbeLog; Write-Stamp
  $true
}

function Test-VersionGe([string]$A, [string]$B) {   # A >= B (dotted numbers)
  try { [version]$A -ge [version]$B } catch { $false }
}

$a = @($args | ForEach-Object { [string]$_ })
switch -CaseSensitive ($(if ($a.Count) { $a[0] } else { '' })) {
  '--build' {
    $ForceBuild = $true
    if ((Invoke-Build) -ne 0) { exit 1 }
    $ForceBuild = $false
    if (Confirm-Bin) { exit 0 } else { exit 1 }
  }
  '--which' {
    if (-not (Confirm-Bin)) { exit 1 }
    $Bin; exit 0
  }
  '--prune' {
    Remove-OtherExecutables; exit 0
  }
  '--acp' {
    if (-not (Test-VersionGe $Version $AcpMin)) {
      Die "--acp (editors over the Agent Client Protocol) needs cl-stack-code >= $AcpMin; this launcher pins $Version (set CL_STACK_CODE_VERSION when $AcpMin is published)"
    }
  }
}

if (-not (Confirm-Bin)) { exit 1 }
$global:LASTEXITCODE = 0
& $Bin @a
exit $LASTEXITCODE
