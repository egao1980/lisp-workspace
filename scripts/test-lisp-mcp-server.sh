#!/usr/bin/env bash
# Tests for `lisp-mcp.sh server …` (one shared HTTP server, lisp-mcp#118).
# A fake server (perl, answers GET /health) stands in for lisp-mcp, under a
# temporary state directory and a free port, so no Lisp starts and the real
# ~/.local/state/lisp-mcp is never touched.
#
#   scripts/test-lisp-mcp-server.sh
#
# Checks: three starts at once start one server; status; headers JSON (token,
# root); a stale pid file; a version newer than the running server is told,
# not acted on; stop; the token file is 0600.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/lisp-mcp-server.XXXXXX")"
cleanup() {
  [[ -s "$T/state/server.pid" ]] && kill "$(cat "$T/state/server.pid")" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

PORT="$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1:0")->sockport')"
export LISP_MCP_STATE_DIR="$T/state" LISP_MCP_PORT="$PORT" LISP_MCP_BIN="$T/fake-lisp-mcp"
export LISP_MCP_VERSION=9.9.9 LISP_MCP_START_TIMEOUT=20 LISP_MCP_ROOT="$T/project"
export LISP_MCP_SERVER_ROOTS="$T/x1:$T/x2"
unset LISP_MCP_SOURCE
mkdir -p "$T/project"

# The fake: records each start, then answers every request with its version.
cat >"$LISP_MCP_BIN" <<EOF
#!/usr/bin/env bash
echo "start \$*" >>"$T/starts"
sleep 0.5   # a real start takes a moment: the racers must wait, not start more
exec perl -MIO::Socket::INET -e '
  my \$s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1:$PORT", ReuseAddr => 1) or die;
  while (my \$c = \$s->accept) { my \$r = <\$c>; print \$c "HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nlisp-mcp \$ENV{FAKE_VERSION}\n"; close \$c }'
EOF
chmod +x "$LISP_MCP_BIN"
export FAKE_VERSION=9.9.9

fails=0
check() {  # check DESCRIPTION COMMAND...
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
L="$HERE/lisp-mcp.sh"

# three at once
for i in 1 2 3; do ("$L" server start >"$T/out.$i" 2>&1; echo $? >"$T/rc.$i") & done
wait
check "three starts at once all succeed" bash -c "[[ \$(cat '$T'/rc.* | grep -cx 0) == 3 ]]"
check "three starts at once start one server" bash -c "[[ \$(wc -l <'$T/starts' | tr -d ' ') == 1 ]]"
check "the server gets --transport http, the port and the token file" \
  grep -q -- "--transport http --host 127.0.0.1 --port $PORT .*--token-file $T/state/token --log $T/state/server.log" "$T/starts"
check "LISP_MCP_SERVER_ROOTS: one --root each, after the first" grep -q -- "--root $T/x1 --root $T/x2 --token-file" "$T/starts"
check "token file is 0600" bash -c "[[ \$(ls -l '$T/state/token' | cut -c1-10) == -rw------- ]]"
check "token is 64 hex digits" grep -Eq '^[0-9a-f]{64}$' "$T/state/token"
check "status says up" bash -c "'$L' server status | grep -q 'lisp-mcp 9.9.9: up'"
check "start again: no second server" bash -c "'$L' server start >/dev/null && [[ \$(wc -l <'$T/starts' | tr -d ' ') == 1 ]]"

headers="$("$L" server headers)"
check "headers: bearer token" bash -c "grep -q '\"Authorization\": \"Bearer $(cat "$T/state/token")\"' <<<'$headers'"
check "headers: the project root" bash -c "grep -q '\"Lisp-Mcp-Root\": \"$T/project\"' <<<'$headers'"
check "url" bash -c "[[ \$('$L' server url) == http://127.0.0.1:$PORT/mcp ]]"

# a newer launcher is told, the server is left alone
check "a newer launcher version is reported" bash -c "LISP_MCP_VERSION=10.0.0 '$L' server status | grep -q 'the server runs 9.9.9; this launcher has 10.0.0'"
check "and nothing was started or stopped" bash -c "[[ \$(wc -l <'$T/starts' | tr -d ' ') == 1 ]] && '$L' server status >/dev/null"

# stop, then a stale pid file
check "stop" bash -c "'$L' server stop | grep -q stopped"
check "status after stop says down" bash -c "! '$L' server status >/dev/null"
sleep 0.5
echo 999999 >"$T/state/server.pid"
check "a stale pid file is replaced on start" bash -c "'$L' server start >/dev/null && [[ \$(wc -l <'$T/starts' | tr -d ' ') == 2 ]]"
check "headers while up print only JSON" bash -c "'$L' server headers | head -c1 | grep -q '{'"
"$L" server stop >/dev/null

# headers when down: start in the background, JSON at once
check "headers when down start it" bash -c "'$L' server headers >/dev/null && sleep 1 && '$L' server status >/dev/null"
"$L" server stop >/dev/null

echo
if [[ $fails == 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
