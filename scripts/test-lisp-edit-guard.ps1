#!/usr/bin/env pwsh
#Requires -Version 7.5
# Tests for lisp-edit-guard.ps1: feeds hook JSON, asserts deny / allow.
# PowerShell version of test-lisp-edit-guard.sh: the same cases.
#   pwsh scripts/test-lisp-edit-guard.ps1

$guard = Join-Path $PSScriptRoot 'lisp-edit-guard.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) "lisp-guard-$PID-$(Get-Random)"
$with = Join-Path $tmp 'with'; $without = Join-Path $tmp 'without'
$null = New-Item -ItemType Directory -Force -Path $with, $without
Set-Content -LiteralPath (Join-Path $with '.mcp.json') -Value '{"mcpServers":{"lisp-code":{"command":"x"}}}'
Set-Content -LiteralPath (Join-Path $without '.mcp.json') -Value '{"mcpServers":{"other":{"command":"x"}}}'
$null = New-Item -ItemType File -Path (Join-Path $with 'existing.lisp')

$script:pass = 0; $script:fail = 0
function Json([string]$Tool, [string]$Path) { ConvertTo-Json -Compress -InputObject ([ordered]@{ tool_name = $Tool; tool_input = @{ file_path = $Path } }) }

# Run the guard in its own process (it reads stdin) with ENV (a hashtable) on top of a clean set.
function Invoke-Guard([string]$Stdin, [hashtable]$Env = @{}) {
  $keep = @{}
  foreach ($n in 'CLAUDE_PLUGIN_ROOT', 'LISP_EDIT_GUARD', 'CLAUDE_PROJECT_DIR') { $keep[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
  foreach ($k in $Env.Keys) { [Environment]::SetEnvironmentVariable($k, $Env[$k]) }
  try { (@($Stdin | pwsh -NoProfile -NonInteractive -File $guard) -join "`n") }
  finally { foreach ($k in @($Env.Keys) + @($keep.Keys)) { [Environment]::SetEnvironmentVariable($k, $keep[$k]) } }
}

function Check([string]$Name, [string]$Expect, [string]$Tool, [string]$Path, [string]$Proj, [hashtable]$Env = @{}) {
  $e = @{ CLAUDE_PROJECT_DIR = $Proj } + $Env
  $out = Invoke-Guard (Json $Tool $Path) $e
  $got = if ($out.Contains('"permissionDecision": "deny"')) { 'deny' } else { 'allow' }
  if ($got -eq $Expect) { $script:pass++; "ok   $Name" } else { $script:fail++; "FAIL $Name (want $Expect, got $got)"; $out }
}

try {
  Check 'Edit .lisp denied'         deny  Edit      "$with/existing.lisp" $with
  Check 'Write new .lisp denied'    deny  Write     "$with/new.lisp"      $with
  Check 'MultiEdit .asd denied'     deny  MultiEdit "$with/foo.asd"       $with
  Check 'uppercase .LISP denied'    deny  Edit      "$with/FOO.LISP"      $with
  Check 'Edit .md allowed'          allow Edit      "$with/README.md"     $with
  Check 'Edit .lisp.bak allowed'    allow Edit      "$with/x.lisp.bak"    $with
  Check 'no lisp-code in .mcp.json' allow Edit      "$without/a.lisp"     $without
  Check 'no .mcp.json'              allow Edit      "$tmp/a.lisp"         $tmp
  Check 'plugin root set'           deny  Edit      "$tmp/a.lisp"         $tmp @{ CLAUDE_PLUGIN_ROOT = (Join-Path $PSScriptRoot '..') }
  Check 'LISP_EDIT_GUARD=off'       allow Edit      "$with/existing.lisp" $with @{ LISP_EDIT_GUARD = 'off' }
  Check 'LISP_EDIT_GUARD=on'        deny  Edit      "$tmp/a.lisp"         $tmp @{ LISP_EDIT_GUARD = 'on' }
  Check 'Windows path with backslashes denied' deny Edit "$with\sub\b.lisp" $with

  # Deny message names the right tool.
  $msg = Invoke-Guard (Json Write "$with/new.lisp") @{ CLAUDE_PROJECT_DIR = $with }
  $shape = $false; try { $shape = ($msg | ConvertFrom-Json).hookSpecificOutput.hookEventName -ceq 'PreToolUse' } catch { }
  if ($msg.Contains('mcp__lisp-code__edit with op new-file') -and -not $msg.Contains('edit-') -and $shape) {
    $script:pass++; 'ok   deny JSON shape + edit op new-file hint'
  } else { $script:fail++; 'FAIL deny JSON shape'; $msg }

  # Malformed input fails open.
  $out = Invoke-Guard 'not json' @{ CLAUDE_PROJECT_DIR = $with }
  if (-not $out) { $script:pass++; 'ok   malformed JSON allowed' } else { $script:fail++; 'FAIL malformed JSON'; $out }
  $out = Invoke-Guard '' @{ CLAUDE_PROJECT_DIR = $with }
  if (-not $out) { $script:pass++; 'ok   empty input allowed' } else { $script:fail++; 'FAIL empty input'; $out }
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

"$($script:pass) passed, $($script:fail) failed"
exit ([int]($script:fail -gt 0))
