#!/usr/bin/env bash
# Tests for lisp-edit-guard.sh: feeds hook JSON, asserts deny / allow.
set -u
here=$(cd "$(dirname "$0")" && pwd)
guard="$here/lisp-edit-guard.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

with="$tmp/with"; without="$tmp/without"; empty="$tmp/emptybin"
mkdir -p "$with" "$without" "$empty"
printf '{"mcpServers":{"lisp-code":{"command":"x"}}}\n' > "$with/.mcp.json"
printf '{"mcpServers":{"other":{"command":"x"}}}\n' > "$without/.mcp.json"
: > "$with/existing.lisp"

pass=0; fail=0
json() { printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2"; }

# check NAME EXPECT(deny|allow) TOOL PATH PROJECT [ENV...]
check() {
  local name=$1 expect=$2 tool=$3 path=$4 proj=$5; shift 5
  local out got
  out=$(json "$tool" "$path" | env -u CLAUDE_PLUGIN_ROOT -u LISP_EDIT_GUARD CLAUDE_PROJECT_DIR="$proj" "$@" bash "$guard")
  if printf '%s' "$out" | grep -q '"permissionDecision": "deny"'; then got=deny; else got=allow; fi
  if [ "$got" = "$expect" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$name"
  else fail=$((fail+1)); printf 'FAIL %s (want %s, got %s)\n%s\n' "$name" "$expect" "$got" "$out"; fi
}

check "Edit .lisp denied"            deny  Edit      "$with/existing.lisp" "$with"
check "Write new .lisp denied"       deny  Write     "$with/new.lisp"      "$with"
check "MultiEdit .asd denied"        deny  MultiEdit "$with/foo.asd"       "$with"
check "uppercase .LISP denied"       deny  Edit      "$with/FOO.LISP"      "$with"
check "Edit .md allowed"             allow Edit      "$with/README.md"     "$with"
check "Edit .lisp.bak allowed"       allow Edit      "$with/x.lisp.bak"    "$with"
check "no lisp-code in .mcp.json"    allow Edit      "$without/a.lisp"     "$without"
check "no .mcp.json"                 allow Edit      "$tmp/a.lisp"         "$tmp"
check "plugin root set"              deny  Edit      "$tmp/a.lisp"         "$tmp" CLAUDE_PLUGIN_ROOT="$here/.."
check "LISP_EDIT_GUARD=off"          allow Edit      "$with/existing.lisp" "$with" LISP_EDIT_GUARD=off
check "LISP_EDIT_GUARD=on"           deny  Edit      "$tmp/a.lisp"         "$tmp" LISP_EDIT_GUARD=on

# Deny message names the right tool.
msg=$(json Write "$with/new.lisp" | env -u CLAUDE_PLUGIN_ROOT CLAUDE_PROJECT_DIR="$with" bash "$guard")
if printf '%s' "$msg" | grep -q 'mcp__lisp-code__edit with op new-file' && ! printf '%s' "$msg" | grep -q 'edit-' \
   && printf '%s' "$msg" | jq -e '.hookSpecificOutput.hookEventName == "PreToolUse"' >/dev/null
then pass=$((pass+1)); echo "ok   deny JSON shape + edit op new-file hint"
else fail=$((fail+1)); echo "FAIL deny JSON shape"; fi

# Malformed input and missing jq fail open.
out=$(printf 'not json' | env CLAUDE_PROJECT_DIR="$with" bash "$guard")
if [ -z "$out" ]; then pass=$((pass+1)); echo "ok   malformed JSON allowed"; else fail=$((fail+1)); echo "FAIL malformed JSON"; fi
out=$(json Edit "$with/existing.lisp" | env -i PATH="$empty" CLAUDE_PROJECT_DIR="$with" "$BASH" "$guard")
if [ -z "$out" ]; then pass=$((pass+1)); echo "ok   no jq allowed"; else fail=$((fail+1)); echo "FAIL no jq"; fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
