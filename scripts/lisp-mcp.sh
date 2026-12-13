#!/usr/bin/env bash
# lisp-mcp, the workspace's Lisp MCP server (stdio by default).
#
#   lisp-mcp.sh [server args]   serve; --root defaults to $LISP_MCP_ROOT, $CLAUDE_PROJECT_DIR or $PWD;
#                               other args pass through (e.g. --tools code | --tools image)
#   lisp-mcp.sh --build         install lisp-mcp from ghcr.io and write a fast-start executable
#   lisp-mcp.sh --which         print what would run
#
# Env: LISP_MCP_VERSION (OCI tag, default below), LISP_MCP_SOURCE=checkout (run the
# workspace checkouts: for developing lisp-mcp itself), LISP_MCP_BIN (executable path),
# LISP_MCP_COMPRESSION (the saved core: auto (default) = zstd when the SBCL has
# :sb-core-compression, a number = that zstd level, no = uncompressed).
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
# lock into a temporary file and renames it; the others wait for it.
# A sidecar stamp ($BIN.stamp) records the Lisp, OS release, arch and cl-repo
# client the executable last started under. When any of them changes (or the
# executable itself does), the launcher runs `$BIN --version` once with a
# timeout; an executable that no longer starts (an SBCL runtime after an OS
# update, a truncated file) is rebuilt once (issue #199).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="$(cd "$HERE/../.." && pwd)"
VERSION="${LISP_MCP_VERSION:-0.20.0}"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/lisp-mcp"
BIN="${LISP_MCP_BIN:-$CACHE/lisp-mcp-$VERSION}"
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
    ros +Q run -- --dynamic-space-size 4096 --non-interactive --load "$HERE/lisp-mcp-launch.lisp"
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
  LISP_MCP_ACTION="$1" LISP_MCP_SOURCE="$SOURCE" LISP_MCP_VERSION="$VERSION" LISP_MCP_REGISTRY="$REGISTRY" \
    LISP_MCP_OUTPUT="${OUTPUT:-$BIN}" LISP_MCP_WORKSPACE="$WORKSPACE" LISP_MCP_ARGS="${JOINED:-}" LISP_MCP_CACHE="$CACHE" \
    exec ros +Q run -- --dynamic-space-size 4096 --non-interactive --load "$HERE/lisp-mcp-launch.lisp"
}

build() {  # build $BIN once: under a lock, into a temporary file, then renamed
  local lock="$BIN.lock" tmp="$BIN.tmp.$$"
  mkdir -p "$(dirname "$BIN")" 2>/dev/null || { echo "lisp-mcp: cannot create $(dirname "$BIN")" >&2; return 1; }
  until mkdir "$lock" 2>/dev/null; do
    # no lock there: the directory is not writable, waiting would never end
    [[ -d "$lock" ]] || { echo "lisp-mcp: cannot write to $(dirname "$BIN")" >&2; return 1; }
    # a stale lock (a build killed mid-way) is older than half an hour
    if [[ -n "$(find "$lock" -maxdepth 0 -mmin +30 2>/dev/null)" ]]; then rmdir "$lock" 2>/dev/null || true; continue; fi
    echo "lisp-mcp: waiting for another build of $BIN" >&2
    sleep 3
  done
  local status=0
  # REBUILD=1 (the executable did not start): unless another start rebuilt it meanwhile
  if [[ ! -x "$BIN" || "${FORCE_BUILD:-0}" == 1 ]] || { [[ "${REBUILD:-0}" == 1 ]] && ! probe; }; then
    ( OUTPUT="$tmp" launch build ) && mv -f "$tmp" "$BIN" || status=$?
    rm -f "$tmp"
  fi
  rmdir "$lock" 2>/dev/null || true
  return $status
}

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
