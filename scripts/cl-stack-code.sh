#!/usr/bin/env bash
# cl-stack-code, the cl-stack coding agent (egao1980/cl-stack-code), as a fast-start executable.
#
#   cl-stack-code.sh [args]       run it: interactive, or -p "PROMPT" headless; args pass through
#   cl-stack-code.sh --acp [args] serve the Agent Client Protocol for editors (needs >= 0.11.0)
#   cl-stack-code.sh --build      install cl-stack-code from ghcr.io and write the executable
#   cl-stack-code.sh --which      print the executable path (building it when missing)
#   cl-stack-code.sh --prune      delete the executables of other versions and Lisps, and the
#                                 installed systems no executable needs; a build keeps them,
#                                 as an editor's configuration may name one
#
# Env: CL_STACK_CODE_VERSION (OCI tag, default below), CL_STACK_CODE_BIN (executable path),
# CL_STACK_CODE_PROVIDERS (in-process model providers to install with it: "llama-cpp",
# "vllm-cpp", or both; their own executable, named with a +llama-cpp suffix; >= 0.18.0),
# CL_STACK_CODE_COMPRESSION (the saved core: auto (default) = zstd when the SBCL has
# :sb-core-compression, a number = that zstd level, no = uncompressed).
# Sizes, cl-stack-code 0.19.0 on SBCL 2.6.11 arm64: 127 MB raw, 28 MB zstd; --version
# ~430 ms raw, ~490 ms zstd (lisp-workspace#234).
# The first run builds the executable (cl-stack-code and deps from ghcr.io through the
# cl-repository client) into ~/.cache/cl-stack-code/; bootstrap.sh does it ahead of time.
# The executable's name carries the version and the Lisp, so bumping VERSION or
# upgrading SBCL builds a new one. Needs Roswell (ros) and the cl-repository client
# (~/.cl-repository-client). Build output goes to stderr only.
# Runs started at once share one build: one builds under a lock into a temporary
# file and renames it; the others wait for it, or take over when it was killed
# (launcher-lock.sh). A copy of this script on its own (downloaded) fetches that file and the
# build driver, cl-stack-code-launch.lisp, from egao1980/lisp-workspace.
set -euo pipefail

SELF="${BASH_SOURCE[0]}"
while [[ -L "$SELF" ]]; do  # a symlink (e.g. ~/.local/bin/cl-stack-code): find the script
  link="$(readlink "$SELF")"; [[ "$link" == /* ]] || link="$(dirname "$SELF")/$link"; SELF="$link"
done
HERE="$(cd "$(dirname "$SELF")" && pwd)"
RAW_URL="https://raw.githubusercontent.com/egao1980/lisp-workspace/main/scripts"
VERSION="${CL_STACK_CODE_VERSION:-0.22.0}"
ACP_MIN="0.11.0"
CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/cl-stack-code"
export PATH="$HOME/.roswell/bin:$PATH"

die() { echo "cl-stack-code: $*" >&2; exit 2; }

ros_config() {  # ros_config KEY: a Roswell setting, read from its config file.
  # No Lisp starts on the way to an existing executable: `ros config show` runs
  # an SBCL, and one an editor starts can inherit a Mach exception port that
  # takes its traps, so it spins (Zed on macOS, cl-stack-code#43).
  local f="${ROSWELL_HOME:-$HOME/.roswell}/config" v=""
  [[ -f "$f" ]] && v="$(awk -F'\t' -v k="$1" '$1 == k { print $3; exit }' "$f")"
  if [[ -z "$v" ]] && command -v ros >/dev/null 2>&1; then
    v="$(ros config show "$1" 2>/dev/null || true)"
  fi
  echo "$v"
}

lisp_key() {  # the Roswell default Lisp and its version, e.g. sbcl-bin-2.4.11
  local impl ver
  impl="$(ros_config default.lisp)"
  impl="${impl:-sbcl-bin}"
  ver="$(ros_config "$impl.version")"
  # "system" is whatever sbcl is on PATH; --version is answered by the runtime
  # alone, before any Lisp starts
  if [[ "$ver" == system && "$impl" == sbcl* ]]; then
    ver="$(sbcl --version 2>/dev/null | awk '{ print $2; exit }')" || true
  fi
  echo "${impl}-${ver:-unknown}"
}

providers_suffix() {  # CL_STACK_CODE_PROVIDERS="llama-cpp vllm-cpp" -> +llama-cpp+vllm-cpp (sorted)
  local list="${CL_STACK_CODE_PROVIDERS:-}" p out=""
  # shellcheck disable=SC2086 # split the list on spaces and commas
  for p in $(printf '%s\n' ${list//,/ } | sort -u); do out="$out+$p"; done
  echo "$out"
}

LISP_KEY="$(lisp_key)"
if [[ -n "${CL_STACK_CODE_BIN:-}" ]]; then BIN="$CL_STACK_CODE_BIN"
else BIN="$CACHE/cl-stack-code-$VERSION-$LISP_KEY$(providers_suffix)"; fi
NATIVES="$BIN.natives"
STAMP="$BIN.stamp"
PROBE_TIMEOUT="${CL_STACK_CODE_PROBE_TIMEOUT:-20}"

# The sidecar stamp records the Lisp, OS release, arch and cl-repo client the
# executable last started under. When one of them (or the executable) changes,
# `$BIN --version` runs once with a timeout; an executable that no longer
# starts (an SBCL runtime after an OS update, a truncated file) is rebuilt
# once (lisp-workspace#199).
stamp_key() {
  local client="${CL_REPOSITORY_DEST:-$HOME/.cl-repository-client}" ck=none
  # shellcheck disable=SC2012 # the names only, for a checksum
  [[ -d "$client" ]] && ck="$(ls "$client" | cksum | awk '{ print $1 }')"
  printf 'version=%s lisp=%s os=%s-%s arch=%s client=%s size=%s\n' "$VERSION" "$LISP_KEY" \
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
  PROBE_LOG="${TMPDIR:-/tmp}/cl-stack-code-probe.$$"
  with_timeout "$PROBE_TIMEOUT" "$BIN" --version </dev/null >/dev/null 2>"$PROBE_LOG"
}

stale() {  # true when $BIN is missing or a foreign library it reopens is gone; $1 = quiet
  [[ -x "$BIN" ]] || return 0
  [[ -f "$NATIVES" ]] || return 1
  local lib
  while IFS= read -r lib; do
    # -L: macOS system frameworks are symlinks into the dyld cache
    [[ -z "$lib" || -e "$lib" || -L "$lib" ]] || { [[ -n "${1:-}" ]] || echo "cl-stack-code: $lib is gone; rebuilding" >&2; return 0; }
  done <"$NATIVES"
  return 1
}

beside() {  # beside FILE: its path beside this script, else (a downloaded script) fetched once per version
  local f="$HERE/$1"
  if [[ ! -f "$f" ]]; then
    f="$CACHE/launcher-$VERSION/$1"
    if [[ ! -f "$f" ]]; then
      mkdir -p "$(dirname "$f")"
      curl -fsSL "$RAW_URL/$1" -o "$f.tmp.$$" && mv -f "$f.tmp.$$" "$f" \
        || { rm -f "$f.tmp.$$"; die "cannot download $RAW_URL/$1"; }
    fi
  fi
  echo "$f"
}

launch_build() {  # write $1
  command -v ros >/dev/null 2>&1 || die "needs Roswell (ros) on PATH: https://roswell.github.io"
  local driver
  driver="$(beside cl-stack-code-launch.lisp)" || return 2
  [[ -d "${CL_REPOSITORY_DEST:-$HOME/.cl-repository-client}" ]] \
    || die "needs the cl-repository client: curl -fsSL https://raw.githubusercontent.com/egao1980/cl-repository/main/install.sh | bash"
  # two images: install (with the cl-repository client), then dump (without
  # it, so cl-stack-code never runs on the client's older copies)
  local phase
  for phase in install dump; do
    CL_STACK_CODE_PHASE="$phase" CL_STACK_CODE_REGISTRY="$1.registry" \
      CL_STACK_CODE_VERSION="$VERSION" CL_STACK_CODE_OUTPUT="$1" CL_STACK_CODE_CACHE="$CACHE" \
      CL_STACK_CODE_NATIVES="$1.natives" \
      ros +Q run -- --dynamic-space-size 4096 --non-interactive --no-userinit \
        --load "$driver" 1>&2 || { rm -f "$1.registry"; return 1; }
  done
  rm -f "$1.registry"
}

build_locked() {  # build_locked TMP: under the lock, into TMP, then renamed
  # REBUILD=1 (the executable did not start): unless another run rebuilt it meanwhile
  stale quiet || [[ "${FORCE_BUILD:-0}" == 1 ]] || { [[ "${REBUILD:-0}" == 1 ]] && ! probe; } || return 0
  [[ "${REBUILD:-0}" == 1 ]] || echo "cl-stack-code: building $BIN (cl-stack-code $VERSION from ghcr.io; later starts are instant)" >&2
  local status=0
  in_background launch_build "$1" || status=$?
  if [[ $status != 0 ]]; then echo "cl-stack-code: build failed (exit $status)" >&2; return $status; fi
  mv -f "$1" "$BIN"
  if [[ -f "$1.natives" ]]; then mv -f "$1.natives" "$NATIVES"; else rm -f "$NATIVES"; fi
}

build() {  # build $BIN once
  local lib; lib="$(beside launcher-lock.sh)" || return 1
  # shellcheck source=scripts/launcher-lock.sh
  . "$lib"
  with_build_lock cl-stack-code "$BIN" build_locked
}

prune() {  # delete the executables (and their sidecars) of other versions and Lisps, same providers
  [[ -z "${CL_STACK_CODE_BIN:-}" ]] || die "--prune is for the executables in $CACHE; CL_STACK_CODE_BIN names one elsewhere"
  [[ -x "$BIN" ]] || die "--prune keeps $BIN, which is not built yet: run --build first"
  local f name has suffix; suffix="$(providers_suffix)"
  for f in "$CACHE"/cl-stack-code-*; do
    # the build driver, and the files of a build under way
    case "$f" in *.lisp|*.tmp.*|*.registry) continue ;; esac
    name="$(basename "$f")"; name="${name%.natives}"; name="${name%.stamp}"
    [[ -f "$f" && "$name" != "$(basename "$BIN")" ]] || continue
    # other provider sets are other executables
    has=""; [[ "$name" != *+* ]] || has="+${name#*+}"
    [[ "$has" == "$suffix" ]] || continue
    rm -f "$f"
    if [[ "$f" == */"$name" ]]; then echo "removed $f"; fi
  done
  # the installed systems: systems-VERSION/, and systems/ of launchers before 0.22.0, which
  # every executable without a tree of its version may use
  local v tree old=""
  for f in "$CACHE"/cl-stack-code-*; do
    case "$f" in *.lisp|*.tmp.*|*.registry|*.natives|*.stamp|*.lock) continue ;; esac
    [[ -f "$f" ]] || continue
    v="${f##*/cl-stack-code-}"; [[ -d "$CACHE/systems-${v%%-*}" ]] || old=1
  done
  for tree in "$CACHE"/systems "$CACHE"/systems-*; do
    [[ -d "$tree" ]] || continue
    if [[ "$tree" == */systems ]]; then
      [[ -z "$old" ]] || continue
    else
      v="${tree##*/systems-}"
      [[ "$v" != "$VERSION" ]] && ! compgen -G "$CACHE/cl-stack-code-$v-*" >/dev/null || continue
    fi
    rm -rf "$tree"; echo "removed $tree"
  done
}

ensure_bin() {  # make $BIN an executable that starts: build it when missing or stale, rebuild once when it does not start
  local status=0 why
  if stale; then build || return 1; fi
  stamp_ok && return 0
  probe || status=$?
  case $status in
    0) rm -f "$PROBE_LOG"; write_stamp; return 0 ;;
    124|142) rm -f "$PROBE_LOG"
             echo "cl-stack-code: $BIN did not answer --version in ${PROBE_TIMEOUT}s; starting it anyway" >&2
             return 0 ;;
  esac
  why="$(head -1 "$PROBE_LOG" 2>/dev/null || true)"
  echo "cl-stack-code: $BIN does not start (exit $status${why:+: $why}); rebuilding it" >&2
  REBUILD=1 build || { rm -f "$PROBE_LOG"; return 1; }
  status=0; probe || status=$?
  if [[ $status != 0 ]]; then
    echo "cl-stack-code: the rebuilt $BIN does not start either (exit $status):" >&2
    cat "$PROBE_LOG" >&2 2>/dev/null || true
    rm -f "$PROBE_LOG"; return 1
  fi
  rm -f "$PROBE_LOG"; write_stamp
}

version_ge() {  # version_ge A B: A >= B (dotted numbers)
  [[ "$(printf '%s\n%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" == "$2" ]]
}

case "${1:-}" in
  --build)
    FORCE_BUILD=1 build && ensure_bin; exit $? ;;
  --which)
    ensure_bin || exit 1
    echo "$BIN"; exit 0 ;;
  --prune)
    prune; exit 0 ;;
  --acp)
    version_ge "$VERSION" "$ACP_MIN" \
      || die "--acp (editors over the Agent Client Protocol) needs cl-stack-code >= $ACP_MIN; this launcher pins $VERSION (set CL_STACK_CODE_VERSION when $ACP_MIN is published)" ;;
esac

ensure_bin || exit 1
exec "$BIN" "$@"
