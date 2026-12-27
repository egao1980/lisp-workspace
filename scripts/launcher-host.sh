# shellcheck shell=bash
# The Lisp that hosts a launcher's tool: Roswell's default Lisp, or a Miser executable (#306).
# Sourced by lisp-mcp.sh and by launchers outside this repository.
#
#   find_miser TOOL SETTING FILE   SETTING, else the first line of FILE, is the absolute path of a
#                                  Miser executable, or "roswell" / nothing (Roswell's Lisp). Sets
#                                  MISER (empty: Roswell's Lisp) and MISER_KEY, its name and version
#                                  for a file name. A path that is no Miser gets a note on stderr,
#                                  prefixed with TOOL, and Roswell's Lisp.
#
# launcher-miser.lisp saves the executable. Windows has no Miser host, so there is no .ps1 twin.

# shellcheck disable=SC2034 # the caller reads MISER and MISER_KEY
find_miser() {
  local tool="$1" host="$2" file="$3" why="" said=""
  MISER="" MISER_KEY=""
  if [[ -z "$host" && -f "$file" ]]; then IFS= read -r host <"$file" || true; fi
  [[ -n "$host" && "$host" != roswell ]] || return 0
  if [[ "$host" != /* ]]; then why="not an absolute path"
  elif [[ ! -f "$host" || ! -x "$host" ]]; then why="no such executable"
  else
    said="$("$host" --version 2>/dev/null </dev/null | head -n 1)" || said=""
    [[ "$said" == "miser "?* ]] || why="not a Miser executable"
  fi
  if [[ -n "$why" ]]; then echo "$tool: host Lisp $host: $why; using Roswell's Lisp" >&2; return 0; fi
  MISER="$host" MISER_KEY="$(printf '%s' "$said" | tr -c 'A-Za-z0-9.+_-' -)"
}
