#!/usr/bin/env pwsh
#Requires -Version 7.5
# Proves check-feature.ps1 accepts a passing test-op, rejects a failing one,
# and rejects a tampered tests/ tree. Needs Roswell (ros) or sbcl.
# PowerShell version of test-checker.sh: the same cases.

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$check = Join-Path $root 'check-feature.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) "team-solve-checker-$PID-$(Get-Random)"

function Copy-Fixture([string]$Dest) {
  $null = New-Item -ItemType Directory -Force -Path $Dest
  foreach ($e in @(Get-ChildItem -Force -LiteralPath (Join-Path $root 'fixture'))) {
    Copy-Item -Recurse -Force -LiteralPath $e.FullName -Destination (Join-Path $Dest $e.Name)
  }
}
function Invoke-Check([string]$Dir, [string]$Log = '', [string]$Mode = '') {   # exit status of check-feature.ps1 in DIR, in $status
  Push-Location -LiteralPath $Dir
  try {
    $modeArgs = @(if ($Mode) { $Mode })
    $out = @(& pwsh -NoProfile -NonInteractive -File $check @modeArgs 2>&1 | ForEach-Object { [string]$_ })
    if ($Log) { [IO.File]::WriteAllLines($Log, $out) } else { $out }
    $script:status = $LASTEXITCODE
  } finally { Pop-Location }
}
function Die([string]$Message, [string]$Log = '') {
  [Console]::Error.WriteLine("FAIL: $Message")
  if ($Log -and (Test-Path -LiteralPath $Log)) { Get-Content -LiteralPath $Log | ForEach-Object { [Console]::Error.WriteLine($_) } }
  exit 1
}

try {
  Copy-Fixture "$tmp/ok"
  Invoke-Check "$tmp/ok" '' '--seal'; if ($status -ne 0) { Die 'seal failed' }
  Invoke-Check "$tmp/ok" "$tmp/ok.log"; if ($status -ne 0) { Die 'passing feature was rejected' "$tmp/ok.log" }

  Copy-Fixture "$tmp/bad"
  [IO.File]::WriteAllText("$tmp/bad/src/feature.lisp", @'
(defpackage #:team-solve-fixture
  (:use #:cl)
  (:export #:*feature-ok*))
(in-package #:team-solve-fixture)

(defvar *feature-ok* nil)

'@)
  Invoke-Check "$tmp/bad" '' '--seal'
  Invoke-Check "$tmp/bad" "$tmp/bad.log"
  if ($status -eq 0) { Die 'broken feature was accepted' "$tmp/bad.log" }

  Copy-Fixture "$tmp/tamper"
  Invoke-Check "$tmp/tamper" '' '--seal'
  Add-Content -LiteralPath "$tmp/tamper/tests/tests.lisp" -Value ''
  Invoke-Check "$tmp/tamper" "$tmp/tamper.log"
  if ($status -eq 0) { Die 'tampered tests were accepted' "$tmp/tamper.log" }
  if (-not (Select-String -Quiet -SimpleMatch 'contract changed' -LiteralPath "$tmp/tamper.log")) { Die 'tamper did not report contract changed' "$tmp/tamper.log" }

  Copy-Fixture "$tmp/noseal"
  Invoke-Check "$tmp/noseal" "$tmp/noseal.log"
  if ($status -eq 0) { Die 'unsealed contract was accepted' }
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

'checker ok'
exit 0
