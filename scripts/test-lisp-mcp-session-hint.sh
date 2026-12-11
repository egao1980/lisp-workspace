#!/usr/bin/env bash
# Tests for lisp-mcp-session-hint.sh and its SessionStart callers.
set -u
here=$(cd "$(dirname "$0")" && pwd)
hint="$here/lisp-mcp-session-hint.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

with="$tmp/with"; without="$tmp/without"; vendored="$tmp/vendored"
mkdir -p "$with" "$without" "$vendored/.lisp-workspace"
printf '{"mcpServers":{"lisp-code":{"command":"x"}}}\n' > "$with/.mcp.json"
printf '{"mcpServers":{"other":{"command":"x"}}}\n' > "$without/.mcp.json"
cp "$with/.mcp.json" "$vendored/.mcp.json"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf 'FAIL %s\n%s\n' "$1" "$2"; }

run() { env -u CLAUDE_PLUGIN_ROOT -u LISP_MCP_HINT "$@" bash "$hint"; }

# expect_hint NAME OUTPUT
expect_hint() {
  local lines
  lines=$(printf '%s\n' "$2" | grep -c .)
  if [ "$lines" -eq 1 ] \
     && printf '%s' "$2" | grep -q 'select:mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__source-check,mcp__lisp-code__edit-replace,mcp__lisp-code__edit-insert,mcp__lisp-code__edit-delete,mcp__lisp-code__edit-structure,mcp__lisp-code__edit-new-file ' \
     && printf '%s' "$2" | grep -q 'select:mcp__lisp-image__repl-spawn,mcp__lisp-image__repl-load-system,mcp__lisp-image__repl-eval,mcp__lisp-image__repl-compile,mcp__lisp-image__repl-run-tests,mcp__lisp-image__debug-backtrace,mcp__lisp-image__debug-frame-locals,mcp__lisp-image__debug-eval-in-frame,mcp__lisp-image__debug-invoke-restart,mcp__lisp-image__job-wait,mcp__lisp-image__output-read '
  then ok "$1"; else bad "$1" "$2"; fi
}
expect_empty() { if [ -z "$2" ]; then ok "$1"; else bad "$1" "$2"; fi; }

expect_hint  "lisp-code in .mcp.json"  "$(run CLAUDE_PROJECT_DIR="$with")"
expect_hint  "plugin root set"         "$(run CLAUDE_PROJECT_DIR="$tmp" CLAUDE_PLUGIN_ROOT="$here/..")"
expect_empty "no lisp-code"            "$(run CLAUDE_PROJECT_DIR="$without")"
expect_empty "no .mcp.json"            "$(run CLAUDE_PROJECT_DIR="$tmp")"
expect_empty "LISP_MCP_HINT=off"       "$(run CLAUDE_PROJECT_DIR="$with" LISP_MCP_HINT=off)"
nojq="$tmp/nojq"; mkdir -p "$nojq"; ln -s "$(command -v grep)" "$nojq/grep"
expect_hint  "no jq (grep fallback)"   "$(env -i PATH="$nojq" CLAUDE_PROJECT_DIR="$with" "$BASH" "$hint")"

# Plugin SessionStart in a vendoring project: nothing (its own hook prints the hint).
out=$(env CLAUDE_PLUGIN_ROOT="$here/.." CLAUDE_PROJECT_DIR="$vendored" bash "$here/plugin-session-start.sh")
expect_empty "plugin-session-start, vendored project: silent" "$out"

# Plugin SessionStart in a plain project: context, then the hint.
# CL_REPOSITORY_DEST: client "missing", so no background lisp-mcp build starts.
out=$(env CLAUDE_PLUGIN_ROOT="$here/.." CLAUDE_PROJECT_DIR="$tmp" CL_REPOSITORY_DEST="$tmp/none" bash "$here/plugin-session-start.sh" 2>/dev/null)
if printf '%s' "$out" | grep -q 'select:mcp__lisp-code__source-outline' && [ "$(printf '%s\n' "$out" | grep -c '^lisp-mcp tools are deferred')" -eq 1 ]
then ok "plugin-session-start, plain project: hint once"; else bad "plugin-session-start, plain project" "$(printf '%s' "$out" | tail -5)"; fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
