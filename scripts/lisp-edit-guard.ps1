#!/usr/bin/env pwsh
# lisp-edit-guard.ps1: Claude Code PreToolUse hook for Edit|Write|MultiEdit (Windows).
# PowerShell version of lisp-edit-guard.sh (no jq needed): same decisions and output;
# change the two together.
# Denies generic file edits of .lisp / .asd files and points the model at the
# lisp-mcp structural edit tool (mcp__lisp-code__edit). Rule: rules/lisp-mcp-edit.md.
#
# Input: hook JSON on stdin (tool_name, tool_input.file_path).
# Output: deny = JSON hookSpecificOutput.permissionDecision "deny" on stdout, exit 0.
#         allow = no output, exit 0 (normal permission flow continues).
#
# Enforce only when lisp-code is configured (heuristic):
#   - LISP_EDIT_GUARD=off      -> always allow.
#   - LISP_EDIT_GUARD=on       -> always enforce.
#   - CLAUDE_PLUGIN_ROOT set   -> running as the lisp-workspace plugin hook; the
#                                 plugin manifest ships lisp-code -> enforce.
#   - $CLAUDE_PROJECT_DIR/.mcp.json has mcpServers."lisp-code" -> enforce.
#   - otherwise                -> allow (no structural tools to send the model to).
# Anything unexpected -> allow (fail open; never block edits on a broken guard).

try {
  if ($env:LISP_EDIT_GUARD -ceq 'off') { exit 0 }
  [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
  $raw = [Console]::In.ReadToEnd()
  $in = $raw | ConvertFrom-Json -AsHashtable -ErrorAction Stop
  if ($in -isnot [Collections.IDictionary]) { exit 0 }
  $ti = $in['tool_input']
  $filePath = if ($ti -is [Collections.IDictionary]) { [string]$ti['file_path'] } else { '' }
  if (-not $filePath) { exit 0 }
  $lower = $filePath.ToLowerInvariant()
  if (-not ($lower.EndsWith('.lisp') -or $lower.EndsWith('.asd'))) { exit 0 }

  $configured = $false
  if ($env:LISP_EDIT_GUARD -ceq 'on' -or $env:CLAUDE_PLUGIN_ROOT) { $configured = $true }
  else {
    $project = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }
    $mcp = Join-Path $project '.mcp.json'
    if (Test-Path -LiteralPath $mcp -PathType Leaf) {
      try {
        $conf = Get-Content -LiteralPath $mcp -Raw | ConvertFrom-Json -AsHashtable -ErrorAction Stop
        $servers = $conf['mcpServers']
        $configured = $servers -is [Collections.IDictionary] -and $null -ne $servers['lisp-code']
      } catch { $configured = $false }
    }
  }
  if (-not $configured) { exit 0 }

  $toolName = if ($in['tool_name']) { [string]$in['tool_name'] } else { 'Edit' }
  if ($toolName -ceq 'Write' -and -not (Test-Path -LiteralPath $filePath)) {
    $hint = 'new file -> mcp__lisp-code__edit with op new-file'
  } else {
    $hint = 'change forms -> mcp__lisp-code__edit with ops (replace, insert, delete, wrap, move, ...; several changes in one call; edit by locator directly, e.g. "defun foo"; no read needed, expected_hash optional)'
  }
  $reason = "Lisp files are edited only with lisp-mcp structural tools (rule lisp-mcp-edit). $toolName on $filePath is blocked: $hint. Load the deferred tools first with one ToolSearch call: select:mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__edit . No sed/heredoc workaround. If lisp-code is really not connected, say so (user may set LISP_EDIT_GUARD=off)."

  ConvertTo-Json -Depth 5 -InputObject ([ordered]@{
      hookSpecificOutput = [ordered]@{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = $reason } })
} catch { }
exit 0
