#!/usr/bin/env bash
# lisp-mcp, the workspace's Lisp MCP server: stdio, or `server …` for one shared HTTP server.
#
#   lisp-mcp.sh [server args]   serve; --root defaults to $LISP_MCP_ROOT, $CLAUDE_PROJECT_DIR or $PWD;
#                               other args pass through (e.g. --tools code | --tools image)
#   lisp-mcp.sh --build         install lisp-mcp from ghcr.io and write a fast-start executable
#   lisp-mcp.sh --which         print what would run
#
# Env: LISP_MCP_VERSION (OCI tag, default below), LISP_MCP_SOURCE=checkout (run the
# workspace checkouts: for developing lisp-mcp itself), LISP_MCP_BIN (executable path),
# LISP_MCP_COMPRESSION (the saved core: auto (default) = zstd when the SBCL has
# :sb-core-compression, a number = that zstd level, no = uncompressed),
# LISP_MCP_HEAP_MB (the server's heap, fixed when the executable is saved: 4096;
# running calls stop at half of it. Another size is another executable,
# -heap<MB>; a Miser host ignores it; #311).
# Sizes, lisp-mcp 0.16.0 on SBCL 2.6.11 arm64: 90 MB raw, 19 MB zstd; start
# (--version or MCP initialize) ~200 ms raw, ~250 ms zstd (lisp-workspace#234).
# The first start builds the executable (lisp-mcp and deps from ghcr.io over the
# cl-stack async HTTP backend) into ~/.cache/lisp-mcp/; bootstrap.sh does it ahead
# of time so the MCP client does not wait. Bump LISP_MCP_VERSION to upgrade.
# A build is two Lisp processes: one with the cl-repository client installs
# lisp-mcp and the optional backends into ~/.cache/lisp-mcp/systems/, the other
# (no client in it) loads lisp-mcp from there and is saved. So what the server
# loads later (a repl backend, the HTTP transport, native libraries) loads
# fresh from that tree, whatever client is installed.
# Several servers (lisp-code, lisp-image) may start at once: one builds under a
# lock into a temporary file and renames it; the others wait for it. The lock names
# its owner's pid: a build that was killed is taken over at once (issue #228).
# A sidecar stamp ($BIN.stamp) records the Lisp, OS release, arch and cl-repo
# client the executable last started under. When any of them changes (or the
# executable itself does), the launcher runs `$BIN --version` once with a
# timeout; an executable that no longer starts (an SBCL runtime after an OS
# update, a truncated file) is rebuilt once (issue #199).
#
# Host Lisp (issue #306): LISP_MCP_HOST_LISP, else the first line of
# ${XDG_CONFIG_HOME:-~/.config}/lisp-mcp/host-lisp, is the absolute path of a
# Miser executable that runs the server, or "roswell" (default: Roswell's
# default Lisp). A path that is no Miser gets a note and Roswell's Lisp. Each
# host has its own executable, so going back needs no build. Roswell's Lisp
# still installs the packages, and repl-spawn starts the same Lisps as before.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="$(cd "$HERE/../.." && pwd)"
# shellcheck source=scripts/launcher-lock.sh
. "$HERE/launcher-lock.sh"
# shellcheck source=scripts/launcher-host.sh
. "$HERE/launcher-host.sh"
VERSION="${LISP_MCP_VERSION:-0.38.2}"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/lisp-mcp"

MISER="" MISER_KEY=""   # MISER: the executable that hosts the server (empty: Roswell's Lisp)
[[ -n "${LISP_MCP_BIN:-}" ]] ||
  find_miser lisp-mcp "${LISP_MCP_HOST_LISP:-}" "${XDG_CONFIG_HOME:-$HOME/.config}/lisp-mcp/host-lisp"

HEAP_MB="${LISP_MCP_HEAP_MB:-4096}"
[[ "$HEAP_MB" =~ ^[1-9][0-9]*$ ]] || { echo "lisp-mcp: LISP_MCP_HEAP_MB must be a number of megabytes, not $HEAP_MB" >&2; exit 2; }
HEAP_KEY=""
[[ -n "$MISER_KEY" || "$HEAP_MB" == 4096 ]] || HEAP_KEY="-heap$HEAP_MB"
BIN="${LISP_MCP_BIN:-$CACHE/lisp-mcp-$VERSION${MISER_KEY:+-$MISER_KEY}$HEAP_KEY}"
STAMP="$BIN.stamp"
REGISTRY="$CACHE/registry-$VERSION.sexp"   # the private tree's ASDF source registry, written by the install step
SOURCE="${LISP_MCP_SOURCE:-oci}"
ROOT="${LISP_MCP_ROOT:-${CLAUDE_PROJECT_DIR:-$PWD}}"
PROBE_TIMEOUT="${LISP_MCP_PROBE_TIMEOUT:-20}"
export PATH="$HOME/.roswell/bin:$PATH"

ros_config() {  # ros_config KEY: a Roswell setting, read from its config file (no Lisp starts)
  local f="${ROSWELL_HOME:-$HOME/.roswell}/config" v=""
  [[ -f "$f" ]] && v="$(awk -F'\t' -v k="$1" '$1 == k { print $3; exit }' "$f")"
  echo "$v"
}

lisp_key() {  # the Roswell default Lisp and its version, e.g. sbcl-bin-2.6.11
  local impl ver
  [[ -z "$MISER" ]] || { echo "$MISER_KEY"; return 0; }
  impl="$(ros_config default.lisp)"; impl="${impl:-sbcl-bin}"
  ver="$(ros_config "$impl.version")"
  # "system" is whatever sbcl is on PATH; --version is answered by the runtime alone
  if [[ "$ver" == system && "$impl" == sbcl* ]]; then
    ver="$(sbcl --version 2>/dev/null | awk '{ print $2; exit }')" || true
  fi
  echo "${impl}-${ver:-unknown}"
}

stamp_key() {  # what $BIN was built and last started under
  local client="${CL_REPOSITORY_DEST:-$HOME/.cl-repository-client}" ck=none
  # shellcheck disable=SC2012 # the names only, for a checksum
  [[ -d "$client" ]] && ck="$(ls "$client" | cksum | awk '{ print $1 }')"
  printf 'version=%s lisp=%s os=%s-%s arch=%s client=%s size=%s\n' "$VERSION" "$(lisp_key)" \
    "$(uname -s)" "$(uname -r)" "$(uname -m)" "$ck" "$(wc -c <"$BIN" | tr -d ' ')"
}

stamp_ok() { [[ -f "$STAMP" && ! "$BIN" -nt "$STAMP" && "$(cat "$STAMP")" == "$(stamp_key)" ]]; }

write_stamp() { stamp_key >"$STAMP.tmp.$$" && mv -f "$STAMP.tmp.$$" "$STAMP"; }

with_timeout() {  # with_timeout SECONDS CMD...: 124 or 142 when it ran out of time
  local secs="$1"; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"
  elif command -v perl >/dev/null 2>&1; then perl -e 'alarm shift; exec @ARGV or exit 127' "$secs" "$@"
  else "$@"; fi
}

PROBE_LOG=""
probe() {  # does $BIN start? `--version`, stdin closed; its stderr goes to $PROBE_LOG
  [[ -x "$BIN" ]] || return 1
  PROBE_LOG="${TMPDIR:-/tmp}/lisp-mcp-probe.$$"
  with_timeout "$PROBE_TIMEOUT" "$BIN" --version </dev/null >/dev/null 2>"$PROBE_LOG"
}

lisp() {  # lisp ACTION: one Lisp process running lisp-mcp-launch.lisp
  LISP_MCP_ACTION="$1" LISP_MCP_SOURCE="$SOURCE" LISP_MCP_VERSION="$VERSION" LISP_MCP_REGISTRY="$REGISTRY" \
    LISP_MCP_OUTPUT="${OUTPUT:-$BIN}" LISP_MCP_WORKSPACE="$WORKSPACE" LISP_MCP_ARGS="${JOINED:-}" LISP_MCP_CACHE="$CACHE" \
    LISP_MCP_MISER="$MISER" ros +Q run -- --dynamic-space-size "$HEAP_MB" --non-interactive --load "$HERE/lisp-mcp-launch.lisp"
}

launch() {  # launch ACTION [args...]; ACTION build writes $OUTPUT (default $BIN)
  local action="$1"; shift
  local a
  JOINED=""
  for a in "$@"; do JOINED+="${JOINED:+$'\x1f'}$a"; done
  # Step 1, with the cl-repository client: install into the private tree and
  # write $REGISTRY. Step 2 below is another process without the client, so
  # the server (and a saved executable) never holds the client's code or its
  # native libraries. stdout may be the MCP channel: step 1 talks on stderr.
  # SOURCE=checkout installs too: the checkouts' dependencies load from the tree.
  lisp install </dev/null 1>&2 || return $?
  exec_lisp "$action"
}

exec_lisp() {  # the last process: it serves on this shell's stdin / stdout, or writes the executable
  local command=(ros +Q run -- --dynamic-space-size "$HEAP_MB" --non-interactive --load)
  [[ -z "$MISER" ]] || command=("$MISER" --)
  LISP_MCP_ACTION="$1" LISP_MCP_SOURCE="$SOURCE" LISP_MCP_VERSION="$VERSION" LISP_MCP_REGISTRY="$REGISTRY" \
    LISP_MCP_OUTPUT="${OUTPUT:-$BIN}" LISP_MCP_WORKSPACE="$WORKSPACE" LISP_MCP_ARGS="${JOINED:-}" LISP_MCP_CACHE="$CACHE" \
    exec "${command[@]}" "$HERE/lisp-mcp-launch.lisp"
}

build_locked() {  # build_locked TMP: under the lock, into TMP, then renamed
  # REBUILD=1 (the executable did not start): unless another start rebuilt it meanwhile
  if [[ ! -x "$BIN" || "${FORCE_BUILD:-0}" == 1 ]] || { [[ "${REBUILD:-0}" == 1 ]] && ! probe; }; then
    OUTPUT="$1"
    in_background launch build || return $?
    mv -f "$1" "$BIN"
  fi
}

build() { with_build_lock lisp-mcp "$BIN" build_locked; }  # build $BIN once

ensure_bin() {  # make $BIN an executable that starts: build it when missing, rebuild once when it does not start
  local status=0 why
  if [[ ! -x "$BIN" ]]; then
    # First start: install from ghcr.io and dump the executable. stdout is the
    # MCP channel, so the build talks on stderr only.
    echo "lisp-mcp: building $BIN (first start; later starts are instant)" >&2
    build 1>&2 || return 1
  fi
  stamp_ok && return 0
  probe || status=$?
  case $status in
    0) rm -f "$PROBE_LOG"; write_stamp; return 0 ;;
    124|142) rm -f "$PROBE_LOG"
             echo "lisp-mcp: $BIN did not answer --version in ${PROBE_TIMEOUT}s; starting it anyway" >&2
             return 0 ;;
  esac
  why="$(head -1 "$PROBE_LOG" 2>/dev/null || true)"
  echo "lisp-mcp: $BIN does not start (exit $status${why:+: $why}); rebuilding it" >&2
  REBUILD=1 build 1>&2 || { rm -f "$PROBE_LOG"; return 1; }
  status=0; probe || status=$?
  if [[ $status != 0 ]]; then
    echo "lisp-mcp: the rebuilt $BIN does not start either (exit $status):" >&2
    cat "$PROBE_LOG" >&2 2>/dev/null || true
    rm -f "$PROBE_LOG"; return 1
  fi
  rm -f "$PROBE_LOG"; write_stamp
}

# --- One server for every session (lisp-mcp >= 0.22.0, lisp-mcp#118) ---------
# `lisp-mcp.sh server CMD` runs one long-lived lisp-mcp over HTTP on loopback
# for every client session; clients connect by URL (/mcp all tools, /code,
# /image). State: $STATE_DIR (pid, its start time, port, version, token 0600, log, lock).
# A pid counts as the server only with the start time recorded for it: the system gives the
# number of a process that ended to another program (#326). Any other pid file is stale: status
# says down, start starts, stop and restart kill nothing.
#   start     start it unless it answers; safe when several callers race (lock).
#             A live server that does not answer is waited for, never replaced;
#             a port that another process holds is an error that names it
#   status    up (exit 0), alive but not answering (3) or down (1), pid, port,
#             version, log, how the last server ended; says when the launcher's
#             version is newer than the running one (it never kills it)
#   stop      stop it (its images stop with it)
#   restart   stop, then start
#   headers   start it if needed (in the background), then print the request
#             headers as JSON: the token and Lisp-Mcp-Root (the project).
#             Claude Code `headersHelper`; it runs on every connect. A server
#             that did not come up is reported on stderr.
#   url       the /mcp URL
# Env: LISP_MCP_PORT (7391), LISP_MCP_SERVER_ROOT ($HOME: the bound; sessions
# narrow it with Lisp-Mcp-Root), LISP_MCP_SERVER_ROOTS (more bounds, ':'-separated), LISP_MCP_STATE_DIR, LISP_MCP_START_TIMEOUT (60 s),
# LISP_MCP_LOG_MAX (10 MB: the log moves to server.log.1 at start past that),
# LISP_MCP_SAVE_IDLE (3600: seconds without a call until an image goes to disk, into images/
# in the state directory, and comes back with the next call, lisp-mcp#220; off: it stays in
# memory, as on Windows),
# LISP_MCP_ORPHAN_TIMEOUT (14400: seconds after a session's last call until the images
# of an ended session are stopped, lisp-mcp#219; off: kept),
# LISP_MCP_INDEX_CACHE (index/ in the cache directory: the code index on disk,
# lisp-mcp#217; off: none).
STATE_DIR="${LISP_MCP_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/lisp-mcp}"
PORT="${LISP_MCP_PORT:-7391}"
SERVER_ROOT="${LISP_MCP_SERVER_ROOT:-$HOME}"
# every bound, one --root each (lisp-mcp >= 0.23.0, lisp-mcp#127): SERVER_ROOT, then LISP_MCP_SERVER_ROOTS
ROOT_ARGS=(--root "$SERVER_ROOT")
IFS=: read -r -a _more <<<"${LISP_MCP_SERVER_ROOTS:-}"
for r in "${_more[@]+"${_more[@]}"}"; do if [[ -n "$r" ]]; then ROOT_ARGS+=(--root "$r"); fi; done
START_TIMEOUT="${LISP_MCP_START_TIMEOUT:-60}"
LOG_MAX="${LISP_MCP_LOG_MAX:-10485760}"
ORPHAN_TIMEOUT="${LISP_MCP_ORPHAN_TIMEOUT:-14400}"
SAVE_IDLE="${LISP_MCP_SAVE_IDLE:-3600}"
INDEX_CACHE="${LISP_MCP_INDEX_CACHE:-$CACHE/index}"
if [[ "$INDEX_CACHE" == off ]]; then INDEX_CACHE=""; unset LISP_MCP_INDEX_CACHE; fi   # the server reads it too
S_LOG="$STATE_DIR/server.log" S_PID="$STATE_DIR/server.pid" S_PORT="$STATE_DIR/server.port"
S_VER="$STATE_DIR/server.version" S_TOKEN="$STATE_DIR/token" S_LOCK="$STATE_DIR/server.lock"
S_START="$STATE_DIR/server.start"   # "PID START": which process of that number it is
S_EXIT="$STATE_DIR/server.exit"   # when and how a server ended by itself: "TIME STATUS" (lisp-mcp#192)

health() { curl -s -m "${1:-2}" "http://127.0.0.1:$PORT/health" 2>/dev/null || true; }
server_up() { [[ "$(health)" == "lisp-mcp "* ]]; }
running_version() { health | awk '{ print $2 }'; }
start_key() {  # start_key PID: "PID START", the same through an exec; empty when there is no such process
  local s="" t=""
  if [[ -r /proc/self/stat ]]; then          # Linux: clock ticks since boot (the time ps prints moves with the clock)
    s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0
    s="${s##*) }"                            # after the name, which may hold spaces
    t="$(awk '{ print $20 }' <<<"$s")-$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)"
  else t="$(LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | awk '{ $1 = $1; print }')" || return 0; fi
  [[ -z "$t" ]] || echo "$1 $t"
}
pid_alive() {  # does the pid file name our server, and does it run? Not when another program has that pid now
  local pid key recorded="" args
  pid="$(cat "$S_PID" 2>/dev/null)" || return 1
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  key="$(start_key "$pid")"
  [[ -n "$key" ]] || return 1
  [[ ! -f "$S_START" ]] || recorded="$(cat "$S_START")"
  if [[ "$recorded" == "$pid "* ]]; then [[ "$recorded" == "$key" ]]; return; fi
  # no start time for this pid (a launcher before #326 wrote it): our server has this token file on its
  # command line, or loads the checkouts
  args="$(ps -ww -o args= -p "$pid" 2>/dev/null)" || return 1
  [[ "$args" == *"--token-file $S_TOKEN "* || "$args" == *"$HERE/lisp-mcp-launch.lisp"* ]]
}
note() { mkdir -p "$STATE_DIR" && printf '%s lisp-mcp.sh: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$S_LOG"; }

port_holder() {  # who listens on $PORT, for a message; empty when nobody does (or neither lsof nor ss is there)
  local pid=""
  if command -v lsof >/dev/null 2>&1; then pid="$(lsof -nP "-iTCP:$PORT" -sTCP:LISTEN -t 2>/dev/null | head -1)" || true
  elif command -v ss >/dev/null 2>&1; then pid="$(ss -Hltnp "sport = :$PORT" 2>/dev/null | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -1)" || true; fi
  [[ -z "$pid" ]] || echo "pid $pid ($(ps -o comm= -p "$pid" 2>/dev/null || echo '?'))"
}

last_end() {  # how the last server ended; nothing after a stop or while one runs
  [[ -s "$S_EXIT" ]] || return 0
  local at code; read -r at code <"$S_EXIT" || true
  echo "the server started before ended at $at, exit status $code"
}

ensure_token() {  # a 0600 file with 64 hex digits, made once
  [[ -s "$S_TOKEN" ]] && { chmod 600 "$S_TOKEN"; return 0; }
  local tok
  tok="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
  [[ ${#tok} == 64 ]] || { echo "lisp-mcp: cannot read /dev/urandom" >&2; return 1; }
  (umask 077 && printf '%s\n' "$tok" >"$S_TOKEN.tmp.$$" && mv -f "$S_TOKEN.tmp.$$" "$S_TOKEN")
}

rotate_log() {
  [[ -f "$S_LOG" ]] || return 0
  local size; size="$(wc -c <"$S_LOG" | tr -d ' ')"
  (( size > LOG_MAX )) && mv -f "$S_LOG" "$S_LOG.1"
  return 0
}

wait_up() {  # wait_up SECONDS: 0 once /health answers
  local i
  for ((i = 0; i < $1 * 4; i++)); do server_up && return 0; sleep 0.25; done
  return 1
}

version_note() {  # the launcher has a newer lisp-mcp than the running server: tell, never kill
  local running; running="$(running_version)"
  if [[ -n "$running" && "$running" != "$VERSION" ]]; then
    echo "lisp-mcp: the server runs $running; this launcher has $VERSION. \`lisp-mcp.sh server restart\` switches (its images stop)."
  fi
}

lock_server() {  # mkdir lock; a lock older than START_TIMEOUT + 30 s is stale
  local waited=0
  until mkdir "$S_LOCK" 2>/dev/null; do
    if [[ -n "$(find "$S_LOCK" -maxdepth 0 -mmin +$(( (START_TIMEOUT + 89) / 60 )) 2>/dev/null)" ]]; then
      rmdir "$S_LOCK" 2>/dev/null || true; continue
    fi
    sleep 0.25; waited=$((waited + 1))
    if (( waited > (START_TIMEOUT + 30) * 4 )); then echo "lisp-mcp: $S_LOCK is held" >&2; return 1; fi
  done
  return 0
}

server_start() {
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
  server_up && return 0
  lock_server || return 1
  local status=0
  start_locked || status=$?
  rmdir "$S_LOCK" 2>/dev/null || true
  return $status
}

start_locked() {  # server_start's work, under the lock
  server_up && return 0                      # another caller started it meanwhile
  if pid_alive; then                         # started, not answering yet (or hung)
    wait_up "$START_TIMEOUT" && return 0
    echo "lisp-mcp: pid $(cat "$S_PID") does not answer on port $PORT; see $S_LOG, or lisp-mcp.sh server restart" >&2
    return 1
  fi
  # no live server of ours: a listener on the port would fail the new one (a stopped one may take a moment)
  local i holder=""
  for ((i = 0; i < 12; i++)); do holder="$(port_holder)"; [[ -n "$holder" ]] || break; sleep 0.25; done
  if [[ -n "$holder" ]]; then echo "lisp-mcp: port $PORT is held by $holder; nothing started" >&2; return 1; fi
  rm -f "$S_PID" "$S_START"                  # stale: the process is gone, or not ours
  if [[ "$SOURCE" != checkout && -z "${LISP_MCP_BIN_OVERRIDE:-}" ]]; then
    ensure_bin >>"$S_LOG" 2>&1 || { echo "lisp-mcp: the build failed; see $S_LOG" >&2; return 1; }
  fi
  ensure_token || return 1
  rotate_log
  # what that server printed last is in the log already: its stderr goes there
  [[ ! -s "$S_EXIT" ]] || note "$(last_end)"
  rm -f "$S_EXIT"
  note "starting $BIN on 127.0.0.1:$PORT (root $SERVER_ROOT${LISP_MCP_SERVER_ROOTS:+:$LISP_MCP_SERVER_ROOTS})"
  local orphan=() index=() idle=()
  [[ "$SAVE_IDLE" != off ]] && idle=(--save-idle "$SAVE_IDLE" --image-dir "$STATE_DIR/images")
  [[ -n "$INDEX_CACHE" ]] && index=(--index-cache "$INDEX_CACHE")
  [[ "$ORPHAN_TIMEOUT" != off ]] && orphan=(--orphan-timeout "$ORPHAN_TIMEOUT")
  local cmd=("$BIN")
  [[ "$SOURCE" == checkout ]] && cmd=("$HERE/lisp-mcp.sh")   # loads the checkouts on each start
  # a shell waits for the server and writes its exit status, unless `stop` took the pid file first
  ( trap '' HUP
    nohup "${cmd[@]}" --transport http --host 127.0.0.1 --port "$PORT" "${ROOT_ARGS[@]}" \
          --token-file "$S_TOKEN" --log "$S_LOG" "${index[@]+"${index[@]}"}" "${orphan[@]+"${orphan[@]}"}" "${idle[@]+"${idle[@]}"}" &
    pid=$! code=0; start_key "$pid" >"$S_START"; echo "$pid" >"$S_PID"
    wait "$pid" || code=$?
    [[ "$(cat "$S_PID" 2>/dev/null)" != "$pid" ]] || echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $code" >"$S_EXIT"
  ) </dev/null >>"$S_LOG" 2>&1 &
  echo "$PORT" >"$S_PORT"; echo "$VERSION" >"$S_VER"
  wait_up "$START_TIMEOUT" && return 0
  echo "lisp-mcp: the server did not answer within ${START_TIMEOUT}s; see $S_LOG" >&2
  return 1
}

server_stop() {
  pid_alive || { rm -f "$S_PID" "$S_START"; echo "lisp-mcp: not running"; return 0; }
  local pid key i; pid="$(cat "$S_PID")"; key="$(start_key "$pid")"
  rm -f "$S_PID" "$S_START"                  # first: an end that was asked for is no crash to tell of
  if [[ -n "$key" ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    for ((i = 0; i < 40; i++)); do [[ "$(start_key "$pid")" == "$key" ]] || break; sleep 0.25; done
    [[ "$(start_key "$pid")" != "$key" ]] || kill -KILL "$pid" 2>/dev/null || true
  fi
  note "stopped pid $pid"; echo "lisp-mcp: stopped pid $pid"
}

server_status() {
  if server_up; then
    local pid='?'; if pid_alive; then pid="$(cat "$S_PID")"; fi
    echo "lisp-mcp $(running_version): up on http://127.0.0.1:$PORT/ (/mcp, /code, /image), pid $pid"
    echo "  log $S_LOG; token $S_TOKEN; root $SERVER_ROOT${LISP_MCP_SERVER_ROOTS:+:$LISP_MCP_SERVER_ROOTS}"
    version_note
  elif pid_alive; then                       # busy (a long GC) or hung: ask once more, with patience
    if [[ "$(health 8)" == "lisp-mcp "* ]]; then
      echo "lisp-mcp: up on http://127.0.0.1:$PORT/, slow to answer (pid $(cat "$S_PID"))"; return 0
    fi
    echo "lisp-mcp: not answering on port $PORT, but pid $(cat "$S_PID") is alive (starting, busy or hung); see $S_LOG"
    return 3
  else
    local holder; holder="$(port_holder)"
    echo "lisp-mcp: down on port $PORT${holder:+; the port is held by $holder}"
    last_end
    return 1
  fi
}

json_string() { local s="${1//\\/\\\\}"; s="${s//\"/\\\"}"; printf '"%s"' "$s"; }

server_headers() {  # never fails and prints only JSON: a failed start shows on the next connect
  mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
  ensure_token >/dev/null 2>&1 || true
  if ! server_up; then
    # in the background: a first build outlasts the client's helper timeout
    ( server_start >>"$S_LOG" 2>&1 & )
    # the headers are printed all the same: a client that connects without them to a server that
    # comes up a moment later gets a 401 and may look for OAuth (lisp-mcp#190)
    wait_up 8 || echo "lisp-mcp: the server did not come up on port $PORT within 8 s; see lisp-mcp.sh server status and $S_LOG" >&2
  fi
  local root="${LISP_MCP_ROOT:-${CLAUDE_PROJECT_DIR:-$PWD}}"
  printf '{"Authorization": %s, "Lisp-Mcp-Root": %s}\n' \
    "$(json_string "Bearer $(head -1 "$S_TOKEN" 2>/dev/null)")" "$(json_string "$root")"
}

if [[ "${1:-}" == server ]]; then
  [[ -n "${LISP_MCP_BIN:-}" ]] && LISP_MCP_BIN_OVERRIDE=1
  case "${2:-}" in
    start) server_start && { version_note; echo "lisp-mcp: up on http://127.0.0.1:$PORT/"; } ;;
    stop) server_stop ;;
    restart) server_stop >/dev/null; server_start && echo "lisp-mcp: up on http://127.0.0.1:$PORT/" ;;
    status) server_status ;;
    headers) server_headers; exit 0 ;;
    url) echo "http://127.0.0.1:$PORT/mcp" ;;
    *) sed -n '/^# --- One server/,/^# LISP_MCP_LOG_MAX/p' "$0" >&2; exit 2 ;;
  esac
  exit $?
fi

case "${1:-}" in
  --build)
    [[ "$SOURCE" == oci ]] || { echo "lisp-mcp.sh --build uses the published package (unset LISP_MCP_SOURCE)" >&2; exit 2; }
    FORCE_BUILD=1 build && ensure_bin; exit $? ;;
  --which)
    if [[ "$SOURCE" == checkout ]]; then echo "checkouts under $WORKSPACE"
    elif [[ -x "$BIN" ]]; then echo "$BIN"
    else echo "ghcr.io/egao1980/cl-systems/lisp-mcp:$VERSION (loaded on each start; run --build)"; fi
    exit 0 ;;
esac

args=("$@")
has_root=0
for a in "${args[@]+"${args[@]}"}"; do [[ "$a" == --root ]] && has_root=1; done
[[ $has_root == 1 ]] || args+=(--root "$ROOT")

if [[ "$SOURCE" != checkout ]]; then
  ensure_bin || { echo "lisp-mcp: build failed; serving from the OCI cache" >&2; launch serve "${args[@]}"; }
  exec "$BIN" "${args[@]}"
fi
launch serve "${args[@]}"
