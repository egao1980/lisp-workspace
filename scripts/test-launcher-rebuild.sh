#!/usr/bin/env bash
# Tests for the cached-executable self-heal of lisp-mcp.sh and cl-stack-code.sh
# (lisp-workspace#199). Runs both launchers under a temporary HOME and
# XDG_CACHE_HOME with a fake `ros` on PATH, so nothing is downloaded and the
# real caches under ~/.cache are never touched.
#
#   scripts/test-launcher-rebuild.sh
#
# Checks, for each launcher:
#   - a planted executable that dies at start (the SBCL 2.4.11 / macOS 27.2
#     "failed to allocate" exit) is rebuilt once, with one line, then runs;
#   - a good cached executable with a matching stamp is not probed or rebuilt;
#   - a changed OS / Lisp / client stamp re-probes a good executable without a rebuild;
#   - a truncated executable is rebuilt;
#   - a rebuild that still does not start fails after one build (no loop);
#   - LISP_MCP_COMPRESSION / CL_STACK_CODE_COMPRESSION reach the dump (#234);
#   - a killed build leaves no lock, or one that the next start takes over
#     at once; the lock of a live build is waited for (#228, #304);
#   - lisp-mcp: LISP_MCP_HOST_LISP and its file name the Lisp that hosts it (#306);
#   - cl-stack-code: a build keeps other versions, --prune deletes them (#170).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/launcher-rebuild.XXXXXX")"
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" XDG_CACHE_HOME="$T/cache" FAKE_LOG="$T/log"
unset XDG_CONFIG_HOME LISP_MCP_HOST_LISP LISP_MCP_BIN LISP_MCP_SOURCE LISP_MCP_HEAP_MB CL_STACK_CODE_BIN CL_STACK_CODE_PROVIDERS CL_REPOSITORY_DEST ROSWELL_HOME
export LISP_MCP_VERSION=9.9.9 CL_STACK_CODE_VERSION=9.9.9
mkdir -p "$HOME/.roswell/bin" "$HOME/.cl-repository-client/alexandria-1.0.1" "$XDG_CACHE_HOME"
printf 'default.lisp\t0\tsbcl-bin\nsbcl-bin.version\t0\t2.4.11\n' >"$HOME/.roswell/config"

# Fake Roswell: a "build" writes a shell script standing in for the dumped
# executable (or, with FAKE_BAD_BUILD=1, one that still dies at start).
cat >"$HOME/.roswell/bin/ros" <<'EOF'
#!/usr/bin/env bash
out="${LISP_MCP_OUTPUT:-}"
[[ "${LISP_MCP_ACTION:-}" == build ]] || out=""
[[ "${CL_STACK_CODE_PHASE:-}" == dump ]] && out="$CL_STACK_CODE_OUTPUT"
[[ "${CL_STACK_CODE_PHASE:-}" == install ]] && exit 0
[[ "${LISP_MCP_ACTION:-}" == install ]] && exit 0   # lisp-mcp.sh step 1 (install with the client)
[[ -n "$out" ]] || { echo "fake ros: unexpected call" >&2; exit 3; }
if [[ -n "${FAKE_HANG:-}" ]]; then echo half >"$out"; echo $$ >"$FAKE_HANG"; exec sleep 60; fi
echo "build compression=${LISP_MCP_COMPRESSION:-}${CL_STACK_CODE_COMPRESSION:-} args=$*" >>"$FAKE_LOG"
if [[ "${FAKE_BAD_BUILD:-0}" == 1 ]]; then
  printf '#!/bin/sh\necho "failed to allocate 1048576 bytes at 0x300100000" >&2\nexit 1\n' >"$out"
else
  printf '#!/bin/sh\necho "run $*" >>"%s"\necho "fake ok $*"\n' "$FAKE_LOG" >"$out"
fi
chmod +x "$out"
EOF
chmod +x "$HOME/.roswell/bin/ros"

fails=0
check() {  # check DESCRIPTION COMMAND...
  if "${@:2}"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}
count() { grep -c -- "$1" "$FAKE_LOG" 2>/dev/null || true; }
plant_broken() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\necho "failed to allocate 1048576 bytes at 0x300100000" >&2\nexit 1\n' >"$1"
  chmod +x "$1"
}

run_case() {  # run_case NAME LAUNCHER BIN [launcher args]
  local name="$1" launcher="$2" bin="$3"; shift 3
  local out err b0 p0 status
  : >"$FAKE_LOG"; rm -f "$bin" "$bin.stamp"

  # 1. a planted executable that dies at start: one line, one rebuild, then it runs
  plant_broken "$bin"
  out="$("$launcher" "$@" hello 2>"$T/err")" || true; err="$(cat "$T/err")"
  check "$name: broken cache rebuilt and run" [ "$out" = "fake ok ${*:+$* }hello" ]
  check "$name: one rebuild" [ "$(count build)" = 1 ]
  check "$name: one rebuild line" [ "$(grep -c 'does not start' <<<"$err")" = 1 ]
  check "$name: stamp written" [ -f "$bin.stamp" ]

  # 2. a good cache with a matching stamp: no probe, no rebuild, no message
  b0="$(count build)"; p0="$(count 'run --version')"
  out="$("$launcher" "$@" again 2>"$T/err")" || true
  check "$name: good cache runs" [ "$out" = "fake ok ${*:+$* }again" ]
  check "$name: good cache not rebuilt" [ "$(count build)" = "$b0" ]
  check "$name: good cache not probed" [ "$(count 'run --version')" = "$p0" ]
  check "$name: good cache is quiet" [ ! -s "$T/err" ]

  # 3. the client changed (as an OS update would): probed again, not rebuilt
  mkdir -p "$HOME/.cl-repository-client/babel-0.5.0"
  "$launcher" "$@" x >/dev/null 2>&1 || true
  check "$name: new stamp key re-probes" [ "$(count 'run --version')" = "$((p0 + 1))" ]
  check "$name: new stamp key, still no rebuild" [ "$(count build)" = "$b0" ]
  rmdir "$HOME/.cl-repository-client/babel-0.5.0"

  # 4. a truncated executable (the first bytes of a real binary)
  head -c 4096 /bin/ls >"$bin"; chmod +x "$bin"
  out="$("$launcher" "$@" trunc 2>/dev/null)" || true
  check "$name: truncated cache rebuilt and run" [ "$out" = "fake ok ${*:+$* }trunc" ]
  check "$name: truncated cache, one more build" [ "$(count build)" = "$((b0 + 1))" ]

  # 5. the rebuild does not start either: fail after one build, no loop
  b0="$(count build)"; plant_broken "$bin"
  status=0; FAKE_BAD_BUILD=1 "$launcher" "$@" nope >/dev/null 2>"$T/err" || status=$?
  check "$name: still broken after rebuild fails" [ "$status" != 0 ]
  check "$name: still broken, one build only" [ "$(count build)" = "$((b0 + 1))" ]
  check "$name: still broken, says so" grep -q 'does not start either' "$T/err"

  # 6. the compression switch reaches the dump step
  rm -f "$bin" "$bin.stamp"; : >"$FAKE_LOG"
  LISP_MCP_COMPRESSION=no CL_STACK_CODE_COMPRESSION=no "$launcher" "$@" z >/dev/null 2>&1 || true
  check "$name: compression switch passed to the build" grep -q 'build compression=no' "$FAKE_LOG"
}

# lisp-mcp passes --root; give one so its output is predictable
run_case lisp-mcp "$HERE/lisp-mcp.sh" "$XDG_CACHE_HOME/lisp-mcp/lisp-mcp-9.9.9" --root /r
run_case cl-stack-code "$HERE/cl-stack-code.sh" \
  "$XDG_CACHE_HOME/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11"

# a build that is killed (#228, #304)
wait_file() { local i; for ((i = 0; i < 100; i++)); do [[ -s "$1" ]] && return 0; sleep 0.1; done; return 1; }
gone() { local i; for ((i = 0; i < 50; i++)); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }

killed_case() {  # killed_case NAME LAUNCHER BIN [launcher args]
  local name="$1" launcher="$2" bin="$3" status hung; shift 3
  left() { (cd "$(dirname "$bin")" && find . -name "$(basename "$bin").*" ! -name '*.stamp' | sort | tr "\n" " "); }
  clear_lock() { rm -rf "$bin.lock" "$bin".tmp.*; }
  hang_build() { rm -f "$bin" "$bin.stamp" "$T/hang"; FAKE_HANG="$T/hang" "$launcher" --build >/dev/null 2>&1 & hung=$!; wait_file "$T/hang"; }
  run_soon() { local p i; rm -f "$T/out"; "$launcher" "$@" >"$T/out" 2>"$T/err" & p=$!   # its status; 124 after 10 s
    for ((i = 0; i < 100; i++)); do kill -0 "$p" 2>/dev/null || { wait "$p"; return; }; sleep 0.1; done
    kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; }

  hang_build; kill -TERM "$hung"; wait "$hung" 2>/dev/null || true
  check "$name: a terminated build leaves no lock and no temporary file" [ "$(left)" = "" ]
  check "$name: a terminated build ends its Lisp" gone "$(cat "$T/hang")"
  kill -KILL "$(cat "$T/hang")" 2>/dev/null || true; clear_lock

  hang_build; kill -KILL "$hung"; wait "$hung" 2>/dev/null || true
  kill -KILL "$(cat "$T/hang")" 2>/dev/null || true
  status=0; run_soon "$@" after || status=$?
  check "$name: the next start takes over a killed build's lock" [ "$status:$(cat "$T/out")" = "0:fake ok ${*:+$* }after" ]
  check "$name: and leaves nothing of it" [ "$(left)" = "" ]
  clear_lock

  hang_build; status=0; run_soon "$@" wait || status=$?
  check "$name: a live build's lock is waited for" [ "$status" = 124 ]
  check "$name: and says so" grep -q "waiting for another build" "$T/err"
  kill -TERM "$hung" 2>/dev/null; wait "$hung" 2>/dev/null || true
  kill -KILL "$(cat "$T/hang")" 2>/dev/null || true; clear_lock
}
killed_case cl-stack-code "$HERE/cl-stack-code.sh" "$XDG_CACHE_HOME/cl-stack-code/cl-stack-code-9.9.9-sbcl-bin-2.4.11"
M="$XDG_CACHE_HOME/lisp-mcp/lisp-mcp-9.9.9"
killed_case lisp-mcp "$HERE/lisp-mcp.sh" "$M" --root /r

# the owner of a build in a background subshell (server headers) is that subshell, not its parent
rm -f "$M" "$M.stamp" "$T/hang"
FAKE_HANG="$T/hang" LISP_MCP_STATE_DIR="$T/state" LISP_MCP_PORT=1 "$HERE/lisp-mcp.sh" server headers >/dev/null 2>&1 || true
wait_file "$T/hang" || true
owner="$(cd "$M.lock" 2>/dev/null && echo pid.*)"; owner="${owner#pid.}"
check "lisp-mcp: a background build's lock names a live process" kill -0 "${owner:-0x}"
kill -TERM "$owner" 2>/dev/null || true; kill -KILL "$(cat "$T/hang")" 2>/dev/null || true
gone "$owner" || true; rm -rf "$M.lock" "$M".tmp.*

# the heap size: in the build's command line and in the executable's name (#311)
for heap in 4096 8000; do
  exe="$M"; [[ "$heap" == 4096 ]] || exe="$M-heap$heap"
  rm -f "$exe" "$exe.stamp"; : >"$FAKE_LOG"
  LISP_MCP_HEAP_MB="$heap" "$HERE/lisp-mcp.sh" --build >/dev/null 2>&1 || true
  check "lisp-mcp: a heap of $heap MB is built, in its own executable" [ -x "$exe" ]
  check "lisp-mcp: a heap of $heap MB reaches the build" [ "$(count "--dynamic-space-size $heap ")" = 1 ]
done
status=0; LISP_MCP_HEAP_MB=8g "$HERE/lisp-mcp.sh" --which >/dev/null 2>&1 || status=$?
check "lisp-mcp: a heap that is no number is refused" [ "$status" = 2 ]

# the Lisp that hosts lisp-mcp (#306): a fake Miser that builds as the fake ros does
F="$T/miser"; { echo '#!/usr/bin/env bash'
  echo '[[ "$1" == --version ]] && { echo "miser dev+abc1234"; exit 0; }'
  echo 'echo "miser $1 $(basename "$2") $LISP_MCP_ACTION" >>"$FAKE_LOG"'
  tail -n +2 "$HOME/.roswell/bin/ros"; } >"$F"; chmod +x "$F"
host() { rm -f "$T/err"; "$HERE/lisp-mcp.sh" --root /r host 2>"$T/err"; }
rm -f "$M" "$M.stamp"; : >"$FAKE_LOG"
out="$(LISP_MCP_HOST_LISP="$F" host)" || true
check "lisp-mcp: a host Lisp builds and runs the server" [ "$out:$(count '^miser -- lisp-mcp-launch.lisp build')" = "fake ok --root /r host:1" ]
check "lisp-mcp: in an executable of its own" [ -x "$M-miser-dev+abc1234" ]
check "lisp-mcp: Roswell's one is not touched" [ ! -e "$M" ]
mkdir -p "$HOME/.config/lisp-mcp"; echo "$F" >"$HOME/.config/lisp-mcp/host-lisp"
check "lisp-mcp: the setting's file" [ "$("$HERE/lisp-mcp.sh" --which 2>/dev/null)" = "$M-miser-dev+abc1234" ]
out="$(LISP_MCP_HOST_LISP=roswell host)" || true
check "lisp-mcp: roswell goes back to Roswell's Lisp" [ "$out:$(count '^miser')" = "fake ok --root /r host:1" ]
rm "$HOME/.config/lisp-mcp/host-lisp"
for bad in /nonexistent/miser miser "$HOME/.roswell/bin/ros"; do
  out="$(LISP_MCP_HOST_LISP="$bad" host)" || true
  check "lisp-mcp: host $(basename "$(dirname "$bad")")/$(basename "$bad") falls back, with a note" \
    [ "$out:$(grep -c "using Roswell's Lisp" "$T/err")" = "fake ok --root /r host:1" ]
done

# other versions' executables survive a build; --prune deletes them (#170)
code() { "$HERE/cl-stack-code.sh" "$@" 2>"$T/err"; }
C="$XDG_CACHE_HOME/cl-stack-code"
touch "$C/cl-stack-code-9.8.0-sbcl-bin-2.4.11"{,.natives,.stamp} \
  "$C/cl-stack-code-9.8.0-sbcl-bin-2.4.11+llama-cpp"{,.stamp} "$C/cl-stack-code-launch.lisp" \
  "$C/cl-stack-code-9.8.0-sbcl-bin-2.4.11.tmp.1"
mkdir -p "$C"/systems{,-9.7.0,-9.8.0,-9.9.9}/x
code --build >/dev/null || true
check "cl-stack-code: --build keeps another version" [ -f "$C/cl-stack-code-9.8.0-sbcl-bin-2.4.11.natives" ]
out="$(code --prune)" || true
check "cl-stack-code: --prune names what it deletes" [ "$out" = "removed $C/cl-stack-code-9.8.0-sbcl-bin-2.4.11
removed $C/systems
removed $C/systems-9.7.0" ]
check "cl-stack-code: --prune keeps this version, other providers, the driver and a build under way" \
  [ "$(cd "$C" && printf "%s\n" cl-stack-code-* | LC_ALL=C sort | tr "\n" " ")" = "cl-stack-code-9.8.0-sbcl-bin-2.4.11+llama-cpp cl-stack-code-9.8.0-sbcl-bin-2.4.11+llama-cpp.stamp cl-stack-code-9.8.0-sbcl-bin-2.4.11.tmp.1 cl-stack-code-9.9.9-sbcl-bin-2.4.11 cl-stack-code-9.9.9-sbcl-bin-2.4.11.stamp cl-stack-code-launch.lisp " ]
check "cl-stack-code: --prune keeps the systems an executable was built from" [ "$(cd "$C" && echo systems*)" = "systems-9.8.0 systems-9.9.9" ]
rm -rf "$C/systems-9.8.0"; mkdir "$C/systems"; code --prune >/dev/null || true
check "cl-stack-code: --prune keeps the old shared tree while an executable may use it" [ -d "$C/systems" ]
status=0; CL_STACK_CODE_PROVIDERS=llama-cpp code --prune >/dev/null || status=$?
check "cl-stack-code: --prune with nothing built deletes nothing" \
  [ "$status:$(cd "$C" && echo *+llama-cpp)" = "2:cl-stack-code-9.8.0-sbcl-bin-2.4.11+llama-cpp" ]

if [[ $fails -gt 0 ]]; then echo "$fails failed"; exit 1; fi
echo "all passed"
