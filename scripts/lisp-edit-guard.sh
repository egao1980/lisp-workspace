#!/usr/bin/env bash
# lisp-edit-guard.sh: Claude Code PreToolUse hook for Edit|Write|MultiEdit.
# Denies generic file edits of .lisp / .asd files and points the model at the
# lisp-mcp structural edit tools (mcp__lisp-code__edit-*). Rule: rules/lisp-mcp-edit.md.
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
# No jq -> allow (fail open; never block edits on a broken guard).
set -u

[ "${LISP_EDIT_GUARD:-}" = "off" ] && exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat) || exit 0
file_path=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null) || exit 0
[ -n "$file_path" ] || exit 0

lower=$(printf '%s' "$file_path" | tr '[:upper:]' '[:lower:]')
case "$lower" in
  *.lisp|*.asd) ;;
  *) exit 0 ;;
esac

lisp_code_configured() {
  [ "${LISP_EDIT_GUARD:-}" = "on" ] && return 0
  [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && return 0
  local mcp="${CLAUDE_PROJECT_DIR:-$PWD}/.mcp.json"
  [ -f "$mcp" ] || return 1
  jq -e '.mcpServers["lisp-code"] // empty' "$mcp" >/dev/null 2>&1
}
lisp_code_configured || exit 0

tool_name=$(printf '%s' "$input" | jq -r '.tool_name // "Edit"' 2>/dev/null)
if [ "$tool_name" = "Write" ] && [ ! -e "$file_path" ]; then
  hint="new file -> mcp__lisp-code__edit-new-file"
else
  hint="change forms -> mcp__lisp-code__edit-replace / edit-insert / edit-delete / edit-structure (edit by locator directly, e.g. \"defun foo\"; no read needed, expected_hash optional)"
fi

reason="Lisp files are edited only with lisp-mcp structural tools (rule lisp-mcp-edit). ${tool_name} on ${file_path} is blocked: ${hint}. Load the deferred tools first with one ToolSearch call: select:mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__edit-replace,mcp__lisp-code__edit-insert,mcp__lisp-code__edit-delete,mcp__lisp-code__edit-structure,mcp__lisp-code__edit-new-file . No sed/heredoc workaround. If lisp-code is really not connected, say so (user may set LISP_EDIT_GUARD=off)."

jq -n --arg r "$reason" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
