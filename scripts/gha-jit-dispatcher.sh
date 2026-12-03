#!/usr/bin/env bash
# One self-hosted Mac for every egao1980 repo (cl-repository#242, #253).
#
# egao1980 repositories run macOS jobs self-hosted first: a Linux route job
# (cl-repository .github/actions/macos-runner) sends the macOS legs to the
# label cl-fallback while this daemon's heartbeat is fresh, and to hosted
# macOS otherwise. A personal account cannot share a runner between
# repositories, so this daemon watches for queued cl-fallback jobs and, for
# each, asks the job's repository for a just-in-time runner
# (generate-jitconfig). That runner takes one job and exits.
#
#   gha-jit-dispatcher.sh install   toolchain check, runner, launchd agent
#   gha-jit-dispatcher.sh run       the loop (what launchd starts)
#   gha-jit-dispatcher.sh check     slots, watched repos, queued jobs
#   gha-jit-dispatcher.sh once      one pass of the loop, for testing
#   gha-jit-dispatcher.sh uninstall stop and remove the agent
#
# Heartbeat: every $HEARTBEAT_SECONDS, after a pass that could read GitHub,
# the daemon rewrites heartbeat.json in the public gist $HEARTBEAT_GIST with
# {"time": <epoch seconds>, ...}. Route jobs read it without a token; one
# older than 10 minutes, or "time": 0 (written when the daemon stops), sends
# macOS legs to hosted runners. A job queued on cl-fallback while the Mac is
# away waits for it (up to GitHub's 24 hours) and starts when it is back.
#
# Slots: up to $MAX_RUNNERS runners at once, each in its own directory
# ($ROOT/slots/N: a clone of the runner, its own HOME with its own Roswell,
# caches and ~/.gitconfig, so parallel jobs share nothing). The work folder
# is deleted before and after every job: each job starts from a clean
# checkout. A JIT runner takes any queued job of its repository, not
# necessarily the one it was made for, so the daemon counts: per repository,
# queued jobs minus runners that are still waiting for a job.
#
# Discovery and API budget: every pass ($POLL_SECONDS) looks at repositories
# pushed in the last $ACTIVE_HOURS hours; every $COLD_EVERY passes also at
# every repository whose workflows can route to cl-fallback (code search,
# refreshed hourly), so scheduled and dispatched runs of quiet repositories
# are found too. Each repository costs one request for its latest runs, plus
# one per unfinished run. Requests carry ETags; a 304 costs no rate limit.
#
# Env: GHA_OWNER (egao1980), GHA_JIT_ROOT (~/actions-runners/jit),
# RUNNER_VERSION, MAX_RUNNERS (2), POLL_SECONDS (30), ACTIVE_HOURS (6),
# COLD_EVERY (4), HEARTBEAT_GIST, HEARTBEAT_SECONDS (120).
# Runs under macOS /bin/bash 3.2: no associative arrays.
set -euo pipefail

OWNER="${GHA_OWNER:-egao1980}"
ROOT="${GHA_JIT_ROOT:-$HOME/actions-runners/jit}"
RUNNER_VERSION="${RUNNER_VERSION:-2.338.2}"
# M4, 10 cores, 16 GB: two SBCL test images (4 GB heaps) or llama.cpp builds.
MAX_RUNNERS="${MAX_RUNNERS:-2}"
POLL_SECONDS="${POLL_SECONDS:-30}"
ACTIVE_HOURS="${ACTIVE_HOURS:-6}"
COLD_EVERY="${COLD_EVERY:-4}"
HEARTBEAT_GIST="${HEARTBEAT_GIST:-ef9f21f0876e01546273d816012d48b7}"
HEARTBEAT_SECONDS="${HEARTBEAT_SECONDS:-120}"
# A runner that has not taken a job after this long, with nothing queued for
# its repository, is removed (its job was cancelled or taken elsewhere).
IDLE_SECONDS=1800
# A job longer than this is stuck (workflow timeouts are shorter).
BUSY_SECONDS=$((6 * 3600))
LABEL="cl-fallback"
LABELS='["self-hosted","macOS","ARM64","cl-fallback"]'
PLIST="$HOME/Library/LaunchAgents/dev.egao1980.gha-jit-dispatcher.plist"
LOG="$ROOT/dispatcher.log"

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >> "$LOG"; }
die() { printf 'gha-jit-dispatcher: %s\n' "$*" >&2; exit 1; }

token() { gh auth token; }

# GET with an ETag cache: prints the body (cached on 304). $1 = API path.
api_get() {
  local path="$1" key etag_file body_file code
  key="$(printf '%s' "$path" | shasum | cut -c1-16)"
  etag_file="$ROOT/etags/$key.etag"
  body_file="$ROOT/etags/$key.json"
  local -a hdr=(-H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json")
  [[ -s "$etag_file" && -s "$body_file" ]] && hdr+=(-H "If-None-Match: $(cat "$etag_file")")
  code="$(curl -sS --max-time 30 -o "$body_file.new" -D "$body_file.hdr" -w '%{http_code}' "${hdr[@]}" \
            "https://api.github.com/$path")" || return 1
  case "$code" in
    200) mv "$body_file.new" "$body_file"
         grep -i '^etag:' "$body_file.hdr" | sed 's/^[Ee][Tt][Aa][Gg]: *//; s/\r$//' > "$etag_file" || true ;;
    304) rm -f "$body_file.new" ;;
    *)   rm -f "$body_file.new"; log "GET $path: HTTP $code"; return 1 ;;
  esac
  cat "$body_file"
}

active_repos() {
  local since
  since="$(date -u -v-"${ACTIVE_HOURS}"H +%FT%TZ)"
  api_get "users/$OWNER/repos?sort=pushed&per_page=30" \
    | jq -r --arg since "$since" '.[] | select(.pushed_at >= $since) | .full_name'
}

# Repositories whose workflows can put a job on cl-fallback: callers of the
# shared test-system.yml, users of the macos-runner action, and any workflow
# naming the label. Refreshed hourly (code search allows 10 requests a minute).
watched_repos() {
  local f="$ROOT/watched" q
  if [[ ! -s "$f" ]] || (( $(date +%s) - $(stat -f %m "$f") > 3600 )); then
    {
      for q in test-system.yml macos-runner cl-fallback; do
        GH_TOKEN="$TOKEN" gh search code "$q" --owner "$OWNER" --limit 300 \
          --json repository,path --jq '.[] | select(.path | startswith(".github/")) | .repository.nameWithOwner'
      done
      echo "$OWNER/cl-repository"
    } | sort -u > "$f.new" || { log "watched repositories: search failed"; rm -f "$f.new"; }
    [[ -s "$f.new" ]] && mv "$f.new" "$f"
  fi
  cat "$f" 2>/dev/null || true
}

# Queued cl-fallback jobs, "repo job-id" lines, oldest first. $1 = 1 to scan
# the watched repositories as well as the active ones.
fallback_jobs() {
  local repos repo runs run cold="${1:-0}"
  # The owner's repository list must be readable; one repository may fail.
  repos="$(active_repos)" || return 1
  if (( cold )); then repos="$(printf '%s\n%s\n' "$repos" "$(watched_repos)")"; fi
  # shellcheck disable=SC2013 # repository names have no spaces
  for repo in $(sort -u <<< "$repos"); do
    runs="$(api_get "repos/$repo/actions/runs?per_page=20" \
              | jq -r '.workflow_runs[] | select(.status != "completed") | .id')" || continue
    for run in $runs; do
      api_get "repos/$repo/actions/runs/$run/jobs?per_page=100" \
        | jq -r --arg repo "$repo" --arg label "$LABEL" \
            '.jobs[] | select(.status == "queued" and (.labels | index($label))) | "\($repo) \(.id)"' \
        || true
    done
  done | sort -u | sort -k2,2n
}

# ---- slots ----------------------------------------------------------------

slot_dir() { echo "$ROOT/slots/$1"; }

slot_alive() {
  local d; d="$(slot_dir "$1")"
  [[ -s "$d/pid" ]] && kill -0 "$(cat "$d/pid")" 2>/dev/null
}

# Alive and not yet running a job.
slot_waiting() {
  slot_alive "$1" && ! grep -q 'Running job:' "$(slot_dir "$1")/runner.log" 2>/dev/null
}

# A fresh runner directory for slot $1: APFS clone of the runner template,
# its own HOME. Keeps HOME (Roswell, caches) across jobs.
slot_prepare() {
  local d; d="$(slot_dir "$1")"
  mkdir -p "$d/home"
  if ! grep -qx "$RUNNER_VERSION" "$d/runner/.runner-version" 2>/dev/null; then
    rm -rf "$d/runner"
    cp -cR "$ROOT/runner" "$d/runner"
    rm -rf "$d/runner/_work" "$d/runner/_diag"
  fi
  {
    echo "HOME=$d/home"
    echo "LANG=en_US.UTF-8"
    echo "PATH=$d/home/.roswell/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  } > "$d/runner/.env"
  rm -rf "$d/runner/_work" "$d/runner/.runner" "$d/runner/.credentials"
  find "$d/runner/_diag" -type f -mtime +2 -delete 2>/dev/null || true
}

# The slot's job is over: drop its workspace and registration files.
slot_reap() {
  local d; d="$(slot_dir "$1")"
  [[ -s "$d/pid" ]] || return 0
  slot_alive "$1" && return 0
  log "slot $1: runner $(cat "$d/name" 2>/dev/null) exited"
  rm -rf "$d/runner/_work" "$d/runner/.runner" "$d/runner/.credentials"
  rm -f "$d/pid"
}

# Stop slot $1's runner and delete its registration.
slot_stop() {
  local d id repo; d="$(slot_dir "$1")"
  slot_alive "$1" && kill "$(cat "$d/pid")" 2>/dev/null || true
  id="$(cat "$d/id" 2>/dev/null || true)"; repo="$(cat "$d/repo" 2>/dev/null || true)"
  if [[ -n "$id" && -n "$repo" ]]; then
    curl -sS -o /dev/null -X DELETE -H "Authorization: Bearer $TOKEN" \
      "https://api.github.com/repos/$repo/actions/runners/$id" || true
  fi
}

start_jit_runner() {
  local slot="$1" repo="$2" job="$3" d name resp cfg
  d="$(slot_dir "$slot")"
  slot_prepare "$slot"
  # Unique per start: the runner made for one job may be running another
  # job of the repository while this one is still queued.
  name="jit-$(hostname -s)-${repo##*/}"
  name="${name:0:40}-$job-$slot$RANDOM"
  resp="$(curl -sS -X POST -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
           "https://api.github.com/repos/$repo/actions/runners/generate-jitconfig" \
           -d "{\"name\":\"$name\",\"runner_group_id\":1,\"labels\":$LABELS,\"work_folder\":\"_work\"}")"
  cfg="$(jq -r '.encoded_jit_config // empty' <<< "$resp")"
  if [[ -z "$cfg" ]]; then log "$repo job $job: no JIT config: $(jq -c '.message // .' <<< "$resp" | cut -c1-200)"; return 1; fi
  log "$repo job $job: slot $slot starts JIT runner $name"
  echo "$repo" > "$d/repo"; echo "$name" > "$d/name"
  jq -r '.runner.id // empty' <<< "$resp" > "$d/id"
  date +%s > "$d/started"
  ( cd "$d/runner" && exec ./run.sh --jitconfig "$cfg" ) > "$d/runner.log" 2>&1 &
  echo $! > "$d/pid"
}

# ---- heartbeat --------------------------------------------------------------

heartbeat() {
  local now="$1" busy="$2" queued="$3" content
  content="$(jq -cn --argjson t "$now" --argjson max "$MAX_RUNNERS" --argjson busy "$busy" \
               --argjson queued "$queued" '{time: $t, slots: $max, busy: $busy, queued: $queued}')"
  jq -n --arg c "$content" '{files: {"heartbeat.json": {content: $c}}}' \
    | curl -sS --max-time 30 -o /dev/null -w '%{http_code}' -X PATCH \
        -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
        "https://api.github.com/gists/$HEARTBEAT_GIST" --data-binary @- | grep -q '^200$' \
    || { log "heartbeat: gist update failed"; return 1; }
  echo "$now" > "$ROOT/heartbeat.sent"
}

PASS=0
pass() {
  TOKEN="$(token)"
  PASS=$((PASS + 1))
  local i now jobs line repo job queued busy=0 started
  now="$(date +%s)"
  for ((i = 1; i <= MAX_RUNNERS; i++)); do
    slot_reap "$i"
    if slot_alive "$i"; then
      started="$(cat "$(slot_dir "$i")/started")"
      if (( now - started > BUSY_SECONDS )); then
        log "slot $i: runner $(cat "$(slot_dir "$i")/name") ran $(( (now - started) / 3600 )) h; stopping it"
        slot_stop "$i"
      fi
    fi
  done
  # Without a job list nothing is known: no heartbeat, the next pass retries.
  jobs="$(fallback_jobs $(( PASS % COLD_EVERY == 1 || COLD_EVERY <= 1 )))" || return 1
  queued="$(grep -c . <<< "$jobs" || true)"
  # Runners still waiting for a job, per repository, cover that many jobs.
  for ((i = 1; i <= MAX_RUNNERS; i++)); do
    slot_waiting "$i" || continue
    repo="$(cat "$(slot_dir "$i")/repo")"
    if grep -q "^$repo " <<< "$jobs"; then
      jobs="$(awk -v r="$repo" '$1 == r && !done { done = 1; next } { print }' <<< "$jobs")"
    elif (( now - $(cat "$(slot_dir "$i")/started") > IDLE_SECONDS )); then
      log "slot $i: runner $(cat "$(slot_dir "$i")/name") found no job; removing it"
      slot_stop "$i"
    fi
  done
  for ((i = 1; i <= MAX_RUNNERS; i++)); do
    slot_reap "$i"
    if slot_alive "$i"; then busy=$((busy + 1)); continue; fi
    line="$(head -1 <<< "$jobs")"
    [[ -z "$line" ]] && continue
    jobs="$(sed 1d <<< "$jobs")"
    read -r repo job <<< "$line"
    if start_jit_runner "$i" "$repo" "$job"; then busy=$((busy + 1)); fi
  done
  if (( now - $(cat "$ROOT/heartbeat.sent" 2>/dev/null || echo 0) >= HEARTBEAT_SECONDS )); then
    heartbeat "$now" "$busy" "$queued" || true
  fi
}

# launchd stops the agent with SIGTERM: say so at once, so route jobs stop
# sending work here. Running jobs keep going (AbandonProcessGroup).
stopped() {
  TOKEN="$(token 2>/dev/null || true)"
  [[ -n "$TOKEN" ]] && heartbeat 0 0 0 || true
  rm -f "$ROOT/heartbeat.sent"
  log "dispatcher stopped"
  exit 0
}

# ---- install -----------------------------------------------------------------

check_toolchain() {
  local missing=()
  xcode-select -p >/dev/null 2>&1 || missing+=("Xcode Command Line Tools (xcode-select --install)")
  local t
  for t in gh jq git cmake ninja; do
    command -v "$t" >/dev/null 2>&1 || missing+=("$t")
  done
  if ((${#missing[@]})); then
    if command -v brew >/dev/null 2>&1; then
      for t in jq cmake ninja; do
        command -v "$t" >/dev/null 2>&1 || brew install "$t"
      done
    fi
    for t in "${missing[@]}"; do
      case "$t" in jq|cmake|ninja) command -v "$t" >/dev/null 2>&1 && continue ;; esac
      die "missing $t"
    done
  fi
  echo "toolchain: $(xcode-select -p), SDK $(xcrun --show-sdk-version), $(cmake --version | head -1), ninja $(ninja --version)"
}

install() {
  [[ "$(uname -s)/$(uname -m)" == "Darwin/arm64" ]] || die "macOS arm64 only"
  check_toolchain
  mkdir -p "$ROOT/runner" "$ROOT/slots" "$ROOT/etags"
  if ! grep -qx "$RUNNER_VERSION" "$ROOT/runner/.runner-version" 2>/dev/null; then
    local tarball="actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz"
    curl -fsSL -o "$ROOT/$tarball" \
      "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
    tar xzf "$ROOT/$tarball" -C "$ROOT/runner"
    rm -f "$ROOT/$tarball"
    echo "$RUNNER_VERSION" > "$ROOT/runner/.runner-version"
  fi
  # Single-runner layout (before slots): its HOME becomes slot 1's.
  if [[ -d "$ROOT/home" && ! -e "$ROOT/slots/1/home" ]]; then
    mkdir -p "$ROOT/slots/1"; mv "$ROOT/home" "$ROOT/slots/1/home"
  fi
  rm -rf "$ROOT/runner/_work" "$ROOT/runner/_diag" "$ROOT/runner/.env" \
         "$ROOT/handled" "$ROOT/runner.pid" "$ROOT/runner.started"
  local i
  for ((i = 1; i <= MAX_RUNNERS; i++)); do
    slot_alive "$i" || slot_prepare "$i"
  done
  local self
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>dev.egao1980.gha-jit-dispatcher</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$self</string><string>run</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>GHA_OWNER</key><string>$OWNER</string>
    <key>GHA_JIT_ROOT</key><string>$ROOT</string>
    <key>MAX_RUNNERS</key><string>$MAX_RUNNERS</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>AbandonProcessGroup</key><true/>
  <key>StandardOutPath</key><string>$ROOT/launchd.out</string>
  <key>StandardErrorPath</key><string>$ROOT/launchd.err</string>
</dict></plist>
EOF
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "dispatcher running, $MAX_RUNNERS slots (log: $LOG)"
  echo "heartbeat: https://gist.github.com/$OWNER/$HEARTBEAT_GIST"
}

uninstall() {
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  TOKEN="$(token)"
  local i
  for ((i = 1; i <= MAX_RUNNERS; i++)); do slot_alive "$i" && slot_stop "$i"; done
  echo "dispatcher stopped; $ROOT kept"
}

case "${1:-}" in
  install) install ;;
  uninstall) uninstall ;;
  check) mkdir -p "$ROOT/etags"; TOKEN="$(token)"
         for ((i = 1; i <= MAX_RUNNERS; i++)); do
           if slot_alive "$i"; then
             echo "slot $i: $(cat "$(slot_dir "$i")/name") ($(slot_waiting "$i" && echo waiting || echo running))"
           else echo "slot $i: free"; fi
         done
         echo "last heartbeat: $(cat "$ROOT/heartbeat.sent" 2>/dev/null || echo never)"
         echo "active repositories:"; active_repos | sed 's/^/  /'
         echo "watched repositories: $(watched_repos | wc -l | tr -d ' ')"
         echo "queued $LABEL jobs:"; fallback_jobs 1 | sed 's/^/  /' ;;
  once) mkdir -p "$ROOT/etags"; PASS=0; pass; tail -5 "$LOG" 2>/dev/null || true ;;
  run) mkdir -p "$ROOT/etags"
       trap stopped TERM INT
       log "dispatcher started (owner $OWNER, $MAX_RUNNERS slots)"
       while true; do
         pass || log "pass failed"
         sleep "$POLL_SECONDS" & wait $! || true
       done ;;
  *) die "usage: $0 install|run|check|once|uninstall" ;;
esac
