#!/usr/bin/env pwsh
# lisp-mcp-session-hint.ps1: SessionStart helper (Windows). Prints one line with the
# ToolSearch select: strings for the deferred lisp-code / lisp-image tools, so
# the model loads them in one call up front. stdout becomes session context.
# PowerShell version of lisp-mcp-session-hint.sh: same output; change the two together.
#
# Prints only when lisp-code is configured (same heuristic as lisp-edit-guard.ps1):
#   CLAUDE_PLUGIN_ROOT set, or mcpServers."lisp-code" in $CLAUDE_PROJECT_DIR/.mcp.json.
# LISP_MCP_HINT=off -> print nothing. Never fails.

try {
  if ($env:LISP_MCP_HINT -ceq 'off') { exit 0 }
  [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

  $configured = [bool]$env:CLAUDE_PLUGIN_ROOT
  if (-not $configured) {
    $project = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }
    $mcp = Join-Path $project '.mcp.json'
    if (Test-Path -LiteralPath $mcp -PathType Leaf) {
      $text = Get-Content -LiteralPath $mcp -Raw
      try {
        $servers = ($text | ConvertFrom-Json -AsHashtable -ErrorAction Stop)['mcpServers']
        $configured = $servers -is [Collections.IDictionary] -and $null -ne $servers['lisp-code']
      } catch { $configured = $text.Contains('"lisp-code"') }
    }
  }
  if (-not $configured) { exit 0 }

  function Sel([string]$Server, [string[]]$Tools) { 'select:' + (($Tools | ForEach-Object { "mcp__${Server}__$_" }) -join ',') }
  $code = Sel 'lisp-code' 'source-outline', 'source-read', 'source-check', 'edit'
  $image = Sel 'lisp-image' 'repl-spawn', 'repl-load-system', 'repl-eval', 'repl-compile', 'repl-run-tests', 'debug-backtrace', 'debug-frame-locals', 'debug-eval-in-frame', 'debug-invoke-restart', 'job-wait', 'output-read'

  $shared = ''
  $project = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }
  $mcp = Join-Path $project '.mcp.json'
  if ((Test-Path -LiteralPath $mcp -PathType Leaf) -and (Get-Content -LiteralPath $mcp -Raw).Contains('"headersHelper"')) {
    $shared = " One shared server for every session: repl-list also shows other sessions' images; after a reconnect take yours back with repl-connect adopt=NAME. Jobs: job-wait."
  }

  "lisp-mcp tools are deferred: load what the task needs up front in one ToolSearch call (join both lists with a comma for both). Editing: $code . Live image: $image . Edit forms by locator directly; no read first; several changes = one edit call with several ops.$shared"
} catch { }
exit 0
