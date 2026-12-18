#!/usr/bin/env pwsh
#Requires -Version 7.5
# Grade a cl-stack feature: sealed tests/ + brief, then asdf:test-system.
# A nonzero exit is preserved by the verify step.
# PowerShell version of check-feature.sh, for Windows: same modes, output and exit codes;
# change the two together. A seal records file paths, so seal and check with the same script.
#   check-feature.ps1 [--seal | run]      (in the feature's repo)

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$root = $PSScriptRoot
$repo = (Get-Location).ProviderPath
$task = if ($env:TEAM_SOLVE_TASK) { $env:TEAM_SOLVE_TASK } else { "$repo/.team-solve/task.md" }
$mode = if ($args.Count -ge 1) { [string]$args[0] } else { 'run' }

function Fail([string]$Message) { [Console]::Error.WriteLine("FAIL: $Message"); exit 1 }

if (-not (Test-Path -LiteralPath $task -PathType Leaf)) { Fail "no $task" }

function Get-Frontmatter([string]$Key) {   # the value of KEY: in task.md's front matter, or ''
  $lines = [IO.File]::ReadAllLines($task)
  if ($lines.Count -eq 0 -or $lines[0] -cne '---') { return '' }
  for ($n = 1; $n -lt $lines.Count; $n++) {
    if ($lines[$n] -ceq '---') { return '' }
    if ($lines[$n].StartsWith("${Key}:", [StringComparison]::Ordinal)) { return ($lines[$n].Substring($Key.Length + 1) -replace '^\s+', '') }
  }
  ''
}

$system = Get-Frontmatter 'system'
$testSystem = Get-Frontmatter 'test-system'
$brief = Get-Frontmatter 'brief'
if (-not $system) { Fail 'task.md frontmatter needs system' }
if (-not $testSystem) { Fail 'task.md frontmatter needs test-system' }

if ($brief -and -not [IO.Path]::IsPathRooted($brief)) { $brief = "$repo/$brief" }
if ($brief -and -not (Test-Path -LiteralPath $brief -PathType Leaf)) { Fail "brief not found: $brief" }

function Get-Sha256([byte[]]$Bytes) { ([Security.Cryptography.SHA256]::HashData($Bytes) | ForEach-Object { $_.ToString('x2') }) -join '' }
function Get-HashLine([string]$Path) { "$(Get-Sha256 ([IO.File]::ReadAllBytes($Path)))  $Path`n" }

function Get-Digest {
  $sb = [Text.StringBuilder]::new()
  $null = $sb.Append((Get-HashLine $task))
  if ($brief) { $null = $sb.Append((Get-HashLine $brief)) }
  $tests = Join-Path $repo 'tests'
  if (Test-Path -LiteralPath $tests -PathType Container) {
    $files = @(Get-ChildItem -File -Recurse -Force -LiteralPath $tests | ForEach-Object { "$repo/tests/" + [IO.Path]::GetRelativePath($tests, $_.FullName).Replace('\', '/') })
    [Array]::Sort($files, [StringComparer]::Ordinal)
    foreach ($f in $files) { $null = $sb.Append((Get-HashLine $f)) }
  }
  Get-Sha256 ([Text.Encoding]::UTF8.GetBytes($sb.ToString()))
}

$seal = "$repo/.team-solve/contract.sha256"
$current = Get-Digest

if ($mode -ceq '--seal') {
  [IO.File]::WriteAllText($seal, "$current`n")
  "SEAL $current"
  exit 0
}

if ($mode -cne 'run') { Fail "unknown mode $mode" }
if (-not (Test-Path -LiteralPath $seal -PathType Leaf)) { Fail 'contract not sealed' }
$sealed = ([IO.File]::ReadAllText($seal)) -replace '\s', ''
if ($current -cne $sealed) { Fail 'contract changed (tests/, task.md, or brief)' }

$env:TEAM_SOLVE_REPO = $repo
$env:TEAM_SOLVE_SYSTEM = $system
$env:TEAM_SOLVE_TEST_SYSTEM = $testSystem

# Dependencies come from cl-repo (GHCR), never Quicklisp/qlot. The plain-Lisp
# fallback is for machines without the client; `ros +Q` keeps Quicklisp out
# (roswell's -Q turns it on).
# TEAM_SOLVE_RUNNER=lisp forces the fallback.
$runner = if ($env:TEAM_SOLVE_RUNNER) { $env:TEAM_SOLVE_RUNNER } else { 'auto' }
function Get-ClRepo {   # how to run cl-repo: @(program, args…), or $null
  # On Windows the client's install.sh leaves ~/.local/bin/cl-repo, a sh script with no extension:
  # `& cl-repo` runs nothing and leaves $LASTEXITCODE as it was. Run that script with Git Bash.
  $c = Get-Command cl-repo -ErrorAction SilentlyContinue | Select-Object -First 1   # what `& cl-repo` resolves to
  if (-not $c) { return $null }
  if ($c.CommandType -notin 'Application', 'ExternalScript') { return $null }
  if (-not $IsWindows -or $c.CommandType -eq 'ExternalScript') { return , @($c.Source) }   # a cl-repo.ps1 runs as it is
  $ext = [IO.Path]::GetExtension($c.Source)
  if ($ext -and ($env:PATHEXT -split ';') -contains $ext) { return , @($c.Source) }
  $git = Get-Command git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  $bash = if ($git) { Join-Path (Split-Path (Split-Path $git.Source)) 'bin\bash.exe' }
  if ($bash -and (Test-Path -LiteralPath $bash -PathType Leaf)) { return , @($bash, $c.Source) }
  $null
}
$clRepo = Get-ClRepo
if ($runner -ceq 'auto') { $runner = if ($clRepo) { 'cl-repo' } else { 'lisp' } }

$global:LASTEXITCODE = 1   # a command that runs nothing must not pass
switch -CaseSensitive ($runner) {
  'cl-repo' {
    if (-not $clRepo) { [Console]::Error.WriteLine('FAIL: TEAM_SOLVE_RUNNER=cl-repo, but no runnable cl-repo (on Windows its sh launcher needs Git Bash)'); exit 1 }
    Push-Location -LiteralPath $repo
    $rest = @($clRepo | Select-Object -Skip 1)
    try { & $clRepo[0] @rest test --system $system } finally { Pop-Location }
  }
  'lisp' {
    $runTest = Join-Path $root 'run-test.lisp'
    if (Get-Command ros -ErrorAction SilentlyContinue) {
      & ros +Q -e '(require :asdf)' -e '(setf *debugger-hook* (lambda (c h) (declare (ignore h)) (format *error-output* "UNHANDLED: ~A~%" c) (uiop:quit 1)))' -l $runTest
    } else {
      & sbcl --noinform --disable-debugger --non-interactive --load $runTest
    }
  }
  default { [Console]::Error.WriteLine("FAIL: unknown TEAM_SOLVE_RUNNER $runner"); exit 1 }
}
$status = $LASTEXITCODE
if ($status -eq 0) { "PASS $system" } else { "FAIL ${system}: test-op exit $status" }
exit $status
