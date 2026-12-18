#!/usr/bin/env pwsh
#Requires -Version 7.5
# Tests for lisp-mcp-session-hint.ps1 and plugin-session-start.ps1.
# PowerShell version of test-lisp-mcp-session-hint.sh: the same cases.
#   pwsh scripts/test-lisp-mcp-session-hint.ps1

$here = $PSScriptRoot
$hint = Join-Path $here 'lisp-mcp-session-hint.ps1'
$plugin = Join-Path $here 'plugin-session-start.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) "session-hint-$PID-$(Get-Random)"
$with = Join-Path $tmp 'with'; $without = Join-Path $tmp 'without'; $vendored = Join-Path $tmp 'vendored'
$broken = Join-Path $tmp 'broken'
$null = New-Item -ItemType Directory -Force -Path $with, $without, (Join-Path $vendored '.lisp-workspace'), $broken
Set-Content -LiteralPath (Join-Path $with '.mcp.json') -Value '{"mcpServers":{"lisp-code":{"command":"x"}}}'
Set-Content -LiteralPath (Join-Path $without '.mcp.json') -Value '{"mcpServers":{"other":{"command":"x"}}}'
Copy-Item (Join-Path $with '.mcp.json') (Join-Path $vendored '.mcp.json')
Set-Content -LiteralPath (Join-Path $broken '.mcp.json') -Value '{"mcpServers":{"lisp-code": ,,}'   # not JSON: the text fallback

$script:pass = 0; $script:fail = 0
function Ok([string]$Name) { $script:pass++; "ok   $Name" }
function Bad([string]$Name, [string]$Out) { $script:fail++; "FAIL $Name"; $Out }

# Run SCRIPT in its own process with ENV (a hashtable) on top of a clean set.
function Invoke-Clean([string]$Script, [hashtable]$Env) {
  $names = 'CLAUDE_PLUGIN_ROOT', 'LISP_MCP_HINT', 'CLAUDE_PROJECT_DIR', 'CL_REPOSITORY_DEST'
  $keep = @{}
  foreach ($n in $names) { $keep[$n] = [Environment]::GetEnvironmentVariable($n); [Environment]::SetEnvironmentVariable($n, $null) }
  foreach ($k in $Env.Keys) { [Environment]::SetEnvironmentVariable($k, $Env[$k]) }
  try { (@(pwsh -NoProfile -NonInteractive -File $Script 2>$null) -join "`n") }
  finally { foreach ($k in @($Env.Keys) + @($keep.Keys)) { [Environment]::SetEnvironmentVariable($k, $keep[$k]) } }
}

$codeSel = 'select:mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__source-check,mcp__lisp-code__edit '
$imageSel = 'select:mcp__lisp-image__repl-spawn,mcp__lisp-image__repl-load-system,mcp__lisp-image__repl-eval,mcp__lisp-image__repl-compile,mcp__lisp-image__repl-run-tests,mcp__lisp-image__debug-backtrace,mcp__lisp-image__debug-frame-locals,mcp__lisp-image__debug-eval-in-frame,mcp__lisp-image__debug-invoke-restart,mcp__lisp-image__job-wait,mcp__lisp-image__output-read '
function Expect-Hint([string]$Name, [string]$Out) {
  $lines = @($Out -split "`n" | Where-Object { $_ }).Count
  if ($lines -eq 1 -and $Out.Contains($codeSel) -and -not $Out.Contains('edit-') -and $Out.Contains($imageSel)) { Ok $Name } else { Bad $Name $Out }
}
function Expect-Empty([string]$Name, [string]$Out) { if (-not $Out) { Ok $Name } else { Bad $Name $Out } }

try {
  Expect-Hint  'lisp-code in .mcp.json'    (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $with })
  Expect-Hint  'plugin root set'           (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $tmp; CLAUDE_PLUGIN_ROOT = (Join-Path $here '..') })
  Expect-Empty 'no lisp-code'              (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $without })
  Expect-Empty 'no .mcp.json'              (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $tmp })
  Expect-Empty 'LISP_MCP_HINT=off'         (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $with; LISP_MCP_HINT = 'off' })
  Expect-Hint  'unparsable .mcp.json (text fallback)' (Invoke-Clean $hint @{ CLAUDE_PROJECT_DIR = $broken })

  # Plugin SessionStart in a vendoring project: nothing (its own hook prints the hint).
  Expect-Empty 'plugin-session-start, vendored project: silent' (Invoke-Clean $plugin @{ CLAUDE_PLUGIN_ROOT = (Join-Path $here '..'); CLAUDE_PROJECT_DIR = $vendored })

  # Plugin SessionStart in a plain project: context, then the hint.
  # CL_REPOSITORY_DEST: client "missing", so no background lisp-mcp build starts.
  $out = Invoke-Clean $plugin @{ CLAUDE_PLUGIN_ROOT = (Join-Path $here '..'); CLAUDE_PROJECT_DIR = $tmp; CL_REPOSITORY_DEST = (Join-Path $tmp 'none') }
  if ($out.Contains('select:mcp__lisp-code__source-outline') -and @($out -split "`n" | Where-Object { $_.StartsWith('lisp-mcp tools are deferred') }).Count -eq 1 -and
    $out.Contains('## Toolchain not ready') -and -not ($out -split "`n" | Where-Object { $_ -ceq 'paths:' })) {
    Ok 'plugin-session-start, plain project: context, rules without front matter, hint once'
  } else { Bad 'plugin-session-start, plain project' (($out -split "`n" | Select-Object -Last 5) -join "`n") }
} finally { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }

"$($script:pass) passed, $($script:fail) failed"
exit ([int]($script:fail -gt 0))
