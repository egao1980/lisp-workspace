#!/usr/bin/env bash
# lisp-mcp-session-hint.sh: SessionStart helper. Prints one line with the
# ToolSearch select: strings for the deferred lisp-code / lisp-image tools, so
# the model loads them in one call up front. stdout becomes session context.
#
# Prints only when lisp-code is configured (same heuristic as lisp-edit-guard.sh):
#   CLAUDE_PLUGIN_ROOT set, or mcpServers."lisp-code" in $CLAUDE_PROJECT_DIR/.mcp.json.
# LISP_MCP_HINT=off -> print nothing. Never fails.
set -u

[ "${LISP_MCP_HINT:-}" = "off" ] && exit 0

configured() {
  [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] && return 0
  local mcp="${CLAUDE_PROJECT_DIR:-$PWD}/.mcp.json"
  [ -f "$mcp" ] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e '.mcpServers["lisp-code"] // empty' "$mcp" >/dev/null 2>&1
  else
    grep -q '"lisp-code"' "$mcp"
  fi
}
configured || exit 0

sel() {
  local server=$1 out="" t
  shift
  for t in "$@"; do out="${out:+$out,}mcp__${server}__$t"; done
  printf 'select:%s' "$out"
}

code=$(sel lisp-code source-outline source-read source-check edit)
image=$(sel lisp-image repl-spawn repl-load-system repl-eval repl-compile repl-run-tests debug-backtrace debug-frame-locals debug-eval-in-frame debug-invoke-restart job-wait output-read)

shared=""
mcp="${CLAUDE_PROJECT_DIR:-$PWD}/.mcp.json"
if [ -f "$mcp" ] && grep -q '"headersHelper"' "$mcp" 2>/dev/null; then
  shared=" One shared server for every session: repl-list also shows other sessions' images; after a reconnect take yours back with repl-connect adopt=NAME. Jobs: job-wait."
fi

echo "lisp-mcp tools are deferred: load what the task needs up front in one ToolSearch call (join both lists with a comma for both). Editing: $code . Live image: $image . Edit forms by locator directly; no read first; several changes = one edit call with several ops.$shared"
exit 0
