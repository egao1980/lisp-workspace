#!/usr/bin/env bash
# Tests for `lisp-mcp.sh server …` (one shared HTTP server, lisp-mcp#118).
# A fake server (perl, answers GET /health) stands in for lisp-mcp, under a
# temporary state directory and a free port, so no Lisp starts and the real
# ~/.local/state/lisp-mcp is never touched.
#
#   scripts/test-lisp-mcp-server.sh
#
# Checks: three starts at once start one server; status; headers JSON (token,
# root); a stale pid file, also one whose pid now belongs to another program
# (#326); a version newer than the running server is told,
# not acted on; stop; the token file is 0600; the reason of an exit is kept; a busy
# server and a taken port.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/lisp-mcp-server.XXXXXX")"
cleanup() {
  [[ -s "$T/state/server.pid" ]] && kill "$(cat "$T/state/server.pid")" 2>/dev/null || true
  [[ -z "${decoy:-}" ]] || kill "$decoy" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

PORT="$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1:0")->sockport')"
export LISP_MCP_STATE_DIR="$T/state" LISP_MCP_PORT="$PORT" LISP_MCP_BIN="$T/fake-lisp-mcp"
export LISP_MCP_VERSION=9.9.9 LISP_MCP_START_TIMEOUT=20 LISP_MCP_ROOT="$T/project"
export LISP_MCP_SERVER_ROOTS="$T/x1:$T/x2"
unset LISP_MCP_SOURCE LISP_MCP_INDEX_CACHE LISP_MCP_ORPHAN_TIMEOUT LISP_MCP_SAVE_IDLE
export XDG_CACHE_HOME="$T/cache"
mkdir -p "$T/project"

# The fake: records each start, then answers every request with its version.
cat >"$LISP_MCP_BIN" <<EOF
#!/usr/bin/env bash
echo "start \$*" >>"$T/starts"
sleep 0.5   # a real start takes a moment: the racers must wait, not start more
exec perl -MIO::Socket::INET -e '
  my \$s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1:$PORT", ReuseAddr => 1) or die;
  while (my \$c = \$s->accept) { exit 7 if -e "$T/crash"; select(undef, undef, undef, 0.1) while -e "$T/hang"; my \$r = <\$c>; print \$c "HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\nlisp-mcp \$ENV{FAKE_VERSION}\n"; close \$c }' -- "\$@"   # its command line, as the real one keeps it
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
check "the code index is kept in the cache directory" grep -q -- "--index-cache $T/cache/lisp-mcp/index" "$T/starts"
check "images of ended sessions are stopped after 4 h" grep -q -- "--orphan-timeout 14400" "$T/starts"
check "idle images go to the state directory after 1 h" grep -q -- "--save-idle 3600 --image-dir $T/state/images" "$T/starts"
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
export LISP_MCP_INDEX_CACHE=off LISP_MCP_ORPHAN_TIMEOUT=off LISP_MCP_SAVE_IDLE=off
check "a stale pid file is replaced on start" bash -c "'$L' server start >/dev/null && [[ \$(wc -l <'$T/starts' | tr -d ' ') == 2 ]]"
check "LISP_MCP_INDEX_CACHE=off: no index on disk" bash -c "! tail -1 '$T/starts' | grep -q -- --index-cache"
check "LISP_MCP_ORPHAN_TIMEOUT=off: images are kept" bash -c "! tail -1 '$T/starts' | grep -q -- --orphan-timeout"
check "LISP_MCP_SAVE_IDLE=off: images stay in memory" bash -c "! tail -1 '$T/starts' | grep -q -- --save-idle"
unset LISP_MCP_INDEX_CACHE LISP_MCP_ORPHAN_TIMEOUT LISP_MCP_SAVE_IDLE
check "headers while up print only JSON" bash -c "'$L' server headers | head -c1 | grep -q '{'"
"$L" server stop >/dev/null

# the pid in server.pid now belongs to another program (#326): the decoy
sleep 600 & decoy=$!
reuse() {  # reuse RECORD: server.pid names the decoy, server.start says RECORD (nothing: no file)
  echo "$decoy" >"$T/state/server.pid"
  if [[ -n "$1" ]]; then echo "$1" >"$T/state/server.start"; else rm -f "$T/state/server.start"; fi
}
count() { wc -l <"$T/starts" | tr -d ' '; }
export LISP_MCP_START_TIMEOUT=5
for record in "" "$decoy 1"; do
  name="reused pid, no start time recorded"; [[ -z "$record" ]] || name="reused pid, another start time recorded"
  reuse "$record"
  rc=0; out="$("$L" server status)" || rc=$?
  check "$name: status says down" bash -c "[[ $rc == 1 && '$out' == *'down on port'* ]]"
  check "$name: stop says not running" bash -c "'$L' server stop | grep -q 'not running'"
  check "$name: stop drops the pid file" test ! -e "$T/state/server.pid"
  check "$name: stop kills nothing" kill -0 "$decoy"
  reuse "$record"; n="$(count)"
  check "$name: start starts" bash -c "'$L' server start >/dev/null && [[ \$(wc -l <'$T/starts') -eq $((n + 1)) ]]"
  "$L" server stop >/dev/null; reuse "$record"; n="$(count)"
  check "$name: restart starts" bash -c "'$L' server restart >/dev/null && [[ \$(wc -l <'$T/starts') -eq $((n + 1)) ]]"
  check "$name: start and restart kill nothing" kill -0 "$decoy"
  server="$(cat "$T/state/server.pid")"
  reuse "$record"
  check "$name: status of a server that is up does not claim it" bash -c "'$L' server status | grep -q 'pid ?'"
  [[ "$server" == "$decoy" ]] || kill "$server" 2>/dev/null || true
  sleep 0.5
done
# a server started by an older launcher has no server.start: still known by its command line
"$L" server start >/dev/null || true
rm -f "$T/state/server.start"; touch "$T/hang"
rc=0; "$L" server status >/dev/null || rc=$?
check "a server of an older launcher that does not answer is not down (exit 3)" test "$rc" = 3
rm -f "$T/hang"
check "and stop ends it" bash -c "'$L' server stop | grep -q stopped && ! '$L' server status >/dev/null"
check "the other program is still there at the end" kill -0 "$decoy"
export LISP_MCP_START_TIMEOUT=20

# headers when down: start in the background, JSON at once
check "headers when down start it" bash -c "'$L' server headers >/dev/null && sleep 1 && '$L' server status >/dev/null"
"$L" server stop >/dev/null

# the reason a server ended survives the next start (lisp-mcp#192)
starts() { wc -l <"$T/starts" | tr -d ' '; }
check "after stop, status does not tell of a crash" bash -c "! '$L' server status | grep -q 'exit status'"
"$L" server start >/dev/null
touch "$T/crash"; "$L" server status >/dev/null || true; sleep 0.5; rm -f "$T/crash"
check "status when down says how the last server ended" bash -c "'$L' server status | grep -q 'exit status 7'"
check "start after a crash" bash -c "'$L' server start >/dev/null"
check "the log has the time and exit status of the server before" \
  grep -Eq 'Z lisp-mcp\.sh: the server started before ended at [^ ]+Z, exit status 7' "$T/state/server.log"

# a live server that does not answer is not "down", and is not replaced
n="$(starts)"; touch "$T/hang"
rc=0; out="$("$L" server status)" || rc=$?
check "status: a server that does not answer is not down (exit 3)" bash -c "[[ $rc == 3 && '$out' == *'not answering'* ]]"
check "start leaves a server that does not answer alone" bash -c "! LISP_MCP_START_TIMEOUT=2 '$L' server start 2>/dev/null"
check "and starts nothing" bash -c "[[ $(starts) == $n ]]"
rm -f "$T/hang"; "$L" server stop >/dev/null

# another process holds the port: say so at once, start nothing
if command -v lsof >/dev/null 2>&1 || command -v ss >/dev/null 2>&1; then
  perl -MIO::Socket::INET -e '$s = IO::Socket::INET->new(Listen => 5, LocalAddr => "127.0.0.1:'"$PORT"'", ReuseAddr => 1) or die; sleep 60' &
  held=$!; sleep 0.5; n="$(starts)"
  check "start refuses a taken port and names its holder" bash -c "'$L' server start 2>&1 | grep -q 'port $PORT is held by pid $held'"
  check "and starts nothing" bash -c "[[ $(starts) == $n ]]"
  check "status names the holder" bash -c "'$L' server status | grep -q 'held by pid $held'"
  check "headers with no server: JSON on stdout, the failure on stderr" \
    bash -c "'$L' server headers 2>'$T/err' | head -c1 | grep -q '{' && grep -q 'did not come up' '$T/err'"
  kill "$held" 2>/dev/null || true
else echo "skip the taken port: neither lsof nor ss"; fi

echo
if [[ $fails == 0 ]]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
