#!/usr/bin/env pwsh
#Requires -Version 7.5
# Tests for the cached-executable self-heal of lisp-mcp.ps1 and cl-stack-code.ps1
# (lisp-workspace#199). PowerShell version of test-launcher-rebuild.sh: the same cases.
# Runs both launchers under a temporary HOME and XDG_CACHE_HOME with a fake `ros`
# (ros.ps1) on PATH, so nothing is downloaded and the real caches are never touched.
# The fake executables are two tiny console programs compiled with the .NET Framework
# csc.exe that ships with Windows.
#
#   pwsh scripts/test-launcher-rebuild.ps1

$Here = $PSScriptRoot
$T = Join-Path ([IO.Path]::GetTempPath()) "launcher-rebuild-$PID-$(Get-Random)"
$csc = Get-ChildItem "$env:WINDIR\Microsoft.NET\Framework64\v4*\csc.exe", "$env:WINDIR\Microsoft.NET\Framework\v4*\csc.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $IsWindows -or -not $csc) { 'skipped: needs Windows and the .NET Framework csc.exe (use test-launcher-rebuild.sh elsewhere)'; exit 0 }

$saved = @{}
foreach ($n in 'HOME', 'XDG_CACHE_HOME', 'FAKE_LOG', 'LISP_MCP_BIN', 'LISP_MCP_SOURCE', 'CL_STACK_CODE_BIN', 'CL_REPOSITORY_DEST', 'ROSWELL_HOME',
  'LISP_MCP_VERSION', 'CL_STACK_CODE_VERSION', 'FAKE_BAD_BUILD', 'LISP_MCP_COMPRESSION', 'CL_STACK_CODE_COMPRESSION', 'LISP_MCP_HEAP_MB', 'FAKE_EXES', 'CL_STACK_CODE_PROVIDERS') {
  $saved[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null)
}
$env:HOME = "$T/home"; $env:XDG_CACHE_HOME = "$T/cache"; $env:FAKE_LOG = "$T/log"; $env:FAKE_EXES = "$T/exes"
$env:LISP_MCP_VERSION = '9.9.9'; $env:CL_STACK_CODE_VERSION = '9.9.9'
$null = New-Item -ItemType Directory -Force -Path "$T/home/.roswell/bin", "$T/home/.cl-repository-client/alexandria-1.0.1", "$T/cache", "$T/exes"
[IO.File]::WriteAllText("$T/home/.roswell/config", "default.lisp`t0`tsbcl-bin`nsbcl-bin.version`t0`t2.4.11`n")

# The stand-ins for a dumped executable: one that runs, one that dies at start.
[IO.File]::WriteAllText("$T/exes/good.cs", @'
class P { static int Main(string[] a) {
  string args = string.Join(" ", a);
  System.IO.File.AppendAllText(System.Environment.GetEnvironmentVariable("FAKE_LOG"), "run " + args + "\n");
  System.Console.WriteLine("fake ok " + args);
  return 0; } }
'@)
[IO.File]::WriteAllText("$T/exes/bad.cs", @'
class P { static int Main(string[] a) {
  System.Console.Error.WriteLine("failed to allocate 1048576 bytes at 0x300100000");
  return 1; } }
'@)
foreach ($n in 'good', 'bad') {
  $null = & $csc.FullName /nologo ("/out:" + ("$T\exes\$n.exe" -replace '/', '\')) ("$T\exes\$n.cs" -replace '/', '\')   # csc reads / as a switch
  if ($LASTEXITCODE -ne 0) { "cannot compile the fake executables with $($csc.FullName)"; exit 1 }
}

# Fake Roswell: a "build" copies the good executable (or, with FAKE_BAD_BUILD=1, the bad one) to the output.
[IO.File]::WriteAllText("$T/home/.roswell/bin/ros.ps1", @'
$out = if ($env:LISP_MCP_ACTION -ceq 'build') { $env:LISP_MCP_OUTPUT } else { '' }
if ($env:CL_STACK_CODE_PHASE -ceq 'dump') { $out = $env:CL_STACK_CODE_OUTPUT }
if ($env:CL_STACK_CODE_PHASE -ceq 'install') { exit 0 }
if ($env:LISP_MCP_ACTION -ceq 'install') { exit 0 }   # lisp-mcp step 1 (install with the client)
if (-not $out) { [Console]::Error.WriteLine('fake ros: unexpected call'); exit 3 }
Add-Content -LiteralPath $env:FAKE_LOG -Value "build compression=$($env:LISP_MCP_COMPRESSION)$($env:CL_STACK_CODE_COMPRESSION) args=$args"
$exe = if ($env:FAKE_BAD_BUILD -ceq '1') { 'bad.exe' } else { 'good.exe' }
Copy-Item -Force -LiteralPath (Join-Path $env:FAKE_EXES $exe) -Destination $out
exit 0
'@)

$script:Fails = 0
function Check([string]$Name, [bool]$Ok) { if ($Ok) { "ok   $Name" } else { "FAIL $Name"; $script:Fails++ } }
function Count([string]$Text) { if (-not (Test-Path -LiteralPath $env:FAKE_LOG)) { return 0 }; @(Get-Content -LiteralPath $env:FAKE_LOG | Where-Object { $_.Contains($Text) }).Count }
function Plant-Broken([string]$Bin) { $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Bin); Copy-Item -Force -LiteralPath "$T/exes/bad.exe" -Destination $Bin }
function Invoke-Launcher([string]$Launcher, [string[]]$LArgs) {   # stdout in $script:Out, stderr in $script:Err, status in $script:Status
  $errFile = "$T/err"
  $script:Out = (@(& pwsh -NoProfile -NonInteractive -File $Launcher @LArgs 2>$errFile) -join "`n")
  $script:Status = $LASTEXITCODE
  $script:Err = if (Test-Path -LiteralPath $errFile) { ([IO.File]::ReadAllText($errFile)).Trim() } else { '' }
}

function Run-Case([string]$Name, [string]$Launcher, [string]$Bin, [string[]]$Extra) {
  $pre = if ($Extra.Count) { ($Extra -join ' ') + ' ' } else { '' }
  [IO.File]::WriteAllText($env:FAKE_LOG, ''); Remove-Item -Force -LiteralPath $Bin, "$Bin.stamp" -ErrorAction SilentlyContinue

  # 1. a planted executable that dies at start: one line, one rebuild, then it runs
  Plant-Broken $Bin
  Invoke-Launcher $Launcher (@($Extra) + 'hello')
  Check "${Name}: broken cache rebuilt and run" ($Out -ceq "fake ok ${pre}hello")
  Check "${Name}: one rebuild" ((Count 'build') -eq 1)
  Check "${Name}: one rebuild line" (@($Err -split "`n" | Where-Object { $_.Contains('does not start') }).Count -eq 1)
  Check "${Name}: stamp written" (Test-Path -LiteralPath "$Bin.stamp")

  # 2. a good cache with a matching stamp: no probe, no rebuild, no message
  $b0 = Count 'build'; $p0 = Count 'run --version'
  Invoke-Launcher $Launcher (@($Extra) + 'again')
  Check "${Name}: good cache runs" ($Out -ceq "fake ok ${pre}again")
  Check "${Name}: good cache not rebuilt" ((Count 'build') -eq $b0)
  Check "${Name}: good cache not probed" ((Count 'run --version') -eq $p0)
  Check "${Name}: good cache is quiet" (-not $Err)

  # 3. the client changed (as an OS update would): probed again, not rebuilt
  $null = New-Item -ItemType Directory -Force -Path "$T/home/.cl-repository-client/babel-0.5.0"
  Invoke-Launcher $Launcher (@($Extra) + 'x')
  Check "${Name}: new stamp key re-probes" ((Count 'run --version') -eq $p0 + 1)
  Check "${Name}: new stamp key, still no rebuild" ((Count 'build') -eq $b0)
  Remove-Item -Force -LiteralPath "$T/home/.cl-repository-client/babel-0.5.0"

  # 4. a truncated executable (the first bytes of a real binary)
  $bytes = [IO.File]::ReadAllBytes("$env:WINDIR\System32\cmd.exe")[0..4095]
  [IO.File]::WriteAllBytes($Bin, [byte[]]$bytes)
  Invoke-Launcher $Launcher (@($Extra) + 'trunc')
  Check "${Name}: truncated cache rebuilt and run" ($Out -ceq "fake ok ${pre}trunc")
  Check "${Name}: truncated cache, one more build" ((Count 'build') -eq $b0 + 1)

  # 5. the rebuild does not start either: fail after one build, no loop
  $b0 = Count 'build'; Plant-Broken $Bin
  $env:FAKE_BAD_BUILD = '1'
  Invoke-Launcher $Launcher (@($Extra) + 'nope')
  Remove-Item Env:FAKE_BAD_BUILD
  Check "${Name}: still broken after rebuild fails" ($Status -ne 0)
  Check "${Name}: still broken, one build only" ((Count 'build') -eq $b0 + 1)
  Check "${Name}: still broken, says so" ($Err.Contains('does not start either'))

  # 6. the compression switch reaches the dump step
  Remove-Item -Force -LiteralPath $Bin, "$Bin.stamp" -ErrorAction SilentlyContinue; [IO.File]::WriteAllText($env:FAKE_LOG, '')
  $env:LISP_MCP_COMPRESSION = 'no'; $env:CL_STACK_CODE_COMPRESSION = 'no'
  Invoke-Launcher $Launcher (@($Extra) + 'z')
  Remove-Item Env:LISP_MCP_COMPRESSION, Env:CL_STACK_CODE_COMPRESSION
  Check "${Name}: compression switch passed to the build" ((Count 'build compression=no') -ge 1)
}

try {
  # lisp-mcp passes --root; give one so its output is predictable
  Run-Case 'lisp-mcp' (Join-Path $Here 'lisp-mcp.ps1') "$T/cache/lisp-mcp/lisp-mcp-9.9.9-heap32768.exe" @('--root', '/r')
  Run-Case 'cl-stack-code' (Join-Path $Here 'cl-stack-code.ps1') "$T/cache/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11.exe" @()

  # the lock of a build that was killed is taken over at once; a live owner's is waited for (#228, #304)
  function Killed-Case([string]$Name, [string]$Launcher, [string]$Bin, [string[]]$Extra) {
    $pre = if ($Extra.Count) { ($Extra -join ' ') + ' ' } else { '' }
    $dead = Start-Process -FilePath $env:ComSpec -ArgumentList '/c exit' -WindowStyle Hidden -PassThru; $dead.WaitForExit()
    Remove-Item -Force -LiteralPath $Bin, "$Bin.stamp" -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Force -Path "$Bin.lock"
    foreach ($f in "$Bin.lock/pid.$($dead.Id)", "$Bin.tmp.$($dead.Id)") { [IO.File]::WriteAllText($f, '') }
    Invoke-Launcher $Launcher (@($Extra) + 'after')
    Check "${Name}: the next start takes over a killed build's lock" ($Out -ceq "fake ok ${pre}after" -and $Err.Contains('is gone'))
    Check "${Name}: and leaves nothing of it" (-not (Test-Path -LiteralPath "$Bin.lock") -and -not (Test-Path -LiteralPath "$Bin.tmp.$($dead.Id)"))
    Remove-Item -Force -LiteralPath $Bin, "$Bin.stamp" -ErrorAction SilentlyContinue
    $null = New-Item -ItemType Directory -Force -Path "$Bin.lock"; [IO.File]::WriteAllText("$Bin.lock/pid.$PID", '')
    $p = Start-Process -FilePath 'pwsh' -ArgumentList (@('-NoProfile', '-NonInteractive', '-File', "`"$Launcher`"") + $Extra + 'wait') -WindowStyle Hidden -PassThru -RedirectStandardError "$T/wait.err"
    Check "${Name}: a live build's lock is waited for" (-not $p.WaitForExit(8000))
    $p.Kill($true); $p.WaitForExit()
    Check "${Name}: and says so" ([IO.File]::ReadAllText("$T/wait.err").Contains('waiting for another build'))
    Remove-Item -Recurse -Force -LiteralPath "$Bin.lock"
  }
  Killed-Case 'lisp-mcp' (Join-Path $Here 'lisp-mcp.ps1') "$T/cache/lisp-mcp/lisp-mcp-9.9.9-heap32768.exe" @('--root', '/r')
  Killed-Case 'cl-stack-code' (Join-Path $Here 'cl-stack-code.ps1') "$T/cache/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11.exe" @()

  # --which; other versions' executables survive a build, --prune deletes them (#170)
  $old = "$T/cache/cl-stack-code/cl-stack-code-9.8.0-sbcl-bin-2.4.11.exe"
  Copy-Item -Force -LiteralPath "$T/exes/good.exe" -Destination $old
  Invoke-Launcher (Join-Path $Here 'cl-stack-code.ps1') @('--build')
  Check 'cl-stack-code: --build keeps another version' ($Status -eq 0 -and (Test-Path -LiteralPath $old))
  $other = "$T/cache/cl-stack-code/cl-stack-code-9.8.0-sbcl-bin-2.4.11+llama-cpp.exe"
  $driver = "$T/cache/cl-stack-code/cl-stack-code-launch.lisp"
  Copy-Item -Force -LiteralPath $old -Destination $other
  foreach ($f in "$old.stamp", $driver) { [IO.File]::WriteAllText($f, '') }
  $trees = 'systems', 'systems-9.7.0', 'systems-9.8.0', 'systems-9.9.9' | ForEach-Object { "$T/cache/cl-stack-code/$_" }
  $null = New-Item -ItemType Directory -Force -Path $trees
  Invoke-Launcher (Join-Path $Here 'cl-stack-code.ps1') @('--prune')
  Check 'cl-stack-code: --prune deletes the systems no executable was built from' ((@($trees | Where-Object { Test-Path -LiteralPath $_ }) -join ' ') -ceq "$($trees[2]) $($trees[3])")
  Check 'cl-stack-code: --prune deletes it, and says so' ($Status -eq 0 -and $Out.Contains('cl-stack-code-9.8.0-sbcl-bin-2.4.11.exe') -and -not (Test-Path -LiteralPath $old) -and -not (Test-Path -LiteralPath "$old.stamp"))
  Check 'cl-stack-code: --prune keeps this version, other providers and the driver' ((Test-Path -LiteralPath "$T/cache/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11.exe") -and (Test-Path -LiteralPath $other) -and (Test-Path -LiteralPath $driver))
  Invoke-Launcher (Join-Path $Here 'cl-stack-code.ps1') @('--which')
  Check 'cl-stack-code: --which prints the executable' ($Out -ceq [IO.Path]::GetFullPath("$T/cache/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11.exe") -or $Out.EndsWith('cl-stack-code-9.9.9-sbcl-bin-2.4.11.exe'))
  # the heap size: in the build's command line and in the executable's name (#311)
  foreach ($c in @('32768', $null), @('4096', '4096'), @('8000', '8000')) {
    $env:LISP_MCP_HEAP_MB = $c[1]
    $exe = "$T/cache/lisp-mcp/lisp-mcp-9.9.9$(if ($c[0] -ne '4096') { "-heap$($c[0])" }).exe"
    Remove-Item -Force -LiteralPath $exe, "$exe.stamp" -ErrorAction SilentlyContinue; [IO.File]::WriteAllText($env:FAKE_LOG, '')
    Invoke-Launcher (Join-Path $Here 'lisp-mcp.ps1') @('--build')
    Check "lisp-mcp: a heap of $($c[0]) MB is built, in its own executable" ((Test-Path -LiteralPath $exe) -and (Count "--dynamic-space-size $($c[0]) ") -eq 1)
  }
  $env:LISP_MCP_HEAP_MB = '8g'
  Invoke-Launcher (Join-Path $Here 'lisp-mcp.ps1') @('--which')
  Check 'lisp-mcp: a heap that is no number is refused' ($Status -eq 2 -and $Err.Contains('LISP_MCP_HEAP_MB'))
  Remove-Item Env:LISP_MCP_HEAP_MB
  Invoke-Launcher (Join-Path $Here 'lisp-mcp.ps1') @('--which')
  Check 'lisp-mcp: --which prints the executable' ($Out.EndsWith('lisp-mcp-9.9.9-heap32768.exe'))
} finally {
  foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
  Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
}

if ($script:Fails -gt 0) { "$($script:Fails) failed"; exit 1 }
'all passed'
exit 0
