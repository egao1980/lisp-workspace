# shellcheck shell=bash
# One build of a launcher's executable at a time. Sourced by lisp-mcp.sh and cl-stack-code.sh;
# launcher-lock.ps1 is the PowerShell version: change the two together.
#
#   with_build_lock TOOL BIN WORK   run the function WORK with a temporary path beside BIN, under
#                                   the lock BIN.lock; returns WORK's status. WORK decides whether
#                                   a build is still needed, writes the temporary file and renames
#                                   it. TOOL is the prefix of the messages.
#   in_background CMD...            for WORK: run CMD so that a signal ends it at once
#
# The lock is a directory holding pid.N, its owner. A waiter takes it over when that process is
# gone, so a killed build blocks nobody (lisp-workspace#228, #304). TERM, INT and HUP end the
# build's Lisp and remove the lock and the temporary files.

drop_stale_lock() {  # drop_stale_lock TOOL BIN: remove the lock of a build that is gone; 1 when it still counts
  local lock="$2.lock" f pid="" old
  for f in "$lock"/pid.*; do [[ -e "$f" ]] && pid="${f##*.}"; done
  old="$(find "$lock" -maxdepth 0 -mmin +30 2>/dev/null)" || true
  if [[ -n "$pid" ]]; then
    [[ -z "$old" ]] && kill -0 "$pid" 2>/dev/null && return 1
    rm "$lock/pid.$pid" 2>/dev/null || return 1   # of several waiters one removes it, and only this owner's
    rm -f "$2.tmp.$pid" "$2.tmp.$pid".*
    echo "$1: the build that held $lock (pid $pid) is gone; starting over" >&2
  else                                            # no owner named (an older launcher, or just made): by age
    [[ -n "$old" ]] || return 1
  fi
  rmdir "$lock" 2>/dev/null
}

abort_build() {  # abort_build LOCK TMP OWNER CHILD: on a signal, leave nothing behind
  # shellcheck disable=SC2046 # one pid per word
  [[ -z "$4" ]] || kill -TERM $(pgrep -P "$4" 2>/dev/null) "$4" 2>/dev/null || true
  rm -f "$2" "$2".* "$1/pid.$3"; rmdir "$1" 2>/dev/null
  exit 143
}

in_background() {  # bash runs a trap only between commands, but at once during `wait`
  ( trap - TERM INT HUP; "$@" ) &
  build_child=$!
  wait "$build_child"
}

with_build_lock() {
  local tool="$1" bin="$2" work="$3" lock="$2.lock" owner tmp build_child="" status=0
  owner="$(exec sh -c 'echo "$PPID"')"            # this (sub)shell: $$ is the parent's in a background start
  tmp="$bin.tmp.$owner"
  mkdir -p "$(dirname "$bin")" 2>/dev/null || { echo "$tool: cannot create $(dirname "$bin")" >&2; return 1; }
  until mkdir "$lock" 2>/dev/null; do
    # no lock there: the directory is not writable, waiting would never end
    [[ -d "$lock" ]] || { echo "$tool: cannot write to $(dirname "$bin")" >&2; return 1; }
    drop_stale_lock "$tool" "$bin" && continue
    echo "$tool: waiting for another build of $bin" >&2
    sleep 3
  done
  : >"$lock/pid.$owner"
  trap 'abort_build "$lock" "$tmp" "$owner" "$build_child"' TERM INT HUP
  "$work" "$tmp" || status=$?
  rm -f "$tmp" "$tmp".* "$lock/pid.$owner"; rmdir "$lock" 2>/dev/null || true
  trap - TERM INT HUP
  return $status
}
