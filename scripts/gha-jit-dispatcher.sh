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
# ($ROOT/slots/N: a clone of the runner and its own HOME, so parallel jobs
# share nothing). The work folder is deleted before and after every job, and
# HOME is emptied before every job, keeping only content-addressed download
# caches ($HOME_KEEP): each job starts as clean as on a hosted runner. A JIT runner takes any queued job of its repository, not
# necessarily the one it was made for, so the daemon counts: per repository,
# queued jobs minus runners that are still waiting for a job.
#
# Discovery: each pass reads the owner's recently pushed repositories (one
# ETag-cached request). A repository's runs are read every pass while it has
# unfinished runs or right after a push; otherwise every $QUIET_SECONDS if it
# was pushed in the last $ACTIVE_HOURS hours, and every $COLD_SECONDS if it
# is only watched (its workflows can route to cl-fallback: code search over
# default branches, plus repositories of the owner's open pull requests that
# change .github/, refreshed hourly), so scheduled, dispatched and re-run jobs
# are found too. A repository with unfinished runs stays hot (read every
# pass) even after it leaves both lists. Each read costs one request for the
# latest runs, plus one per unfinished run; unchanged ones are 304s.
#
# API budget: the dispatcher shares the owner's 5000 core requests an hour
# with every other gh user. Requests carry ETags (a 304 is not charged). The
# wait between passes stretches so that charged requests stay under
# $TARGET_PER_HOUR; under $BUDGET_FLOOR remaining it is at least
# $SLOW_SECONDS; under $BUDGET_RESERVE, or on a 403/429, the dispatcher
# makes no requests until the reset or retry-after (one log line). Before
# throttling it reads GET /rate_limit (not charged) and re-reads it every
# $RECHECK_SECONDS while throttled. Every
# 10 minutes the log shows the dispatcher's own spend.
#
# Env: GHA_OWNER (egao1980), GHA_JIT_ROOT (~/actions-runners/jit),
# RUNNER_VERSION, MAX_RUNNERS (2), POLL_SECONDS (30), ACTIVE_HOURS (6),
# QUIET_SECONDS (180), COLD_SECONDS (900), TARGET_PER_HOUR (800),
# BUDGET_FLOOR (1500), BUDGET_RESERVE (300), SLOW_SECONDS (300),
# COLD_PER_PASS (10), RECHECK_SECONDS (150), HEARTBEAT_GIST, HEARTBEAT_SECONDS (120),
# HOME_KEEP (Library/Caches/Homebrew .cache/uv .npm/_cacache).
# Runs under macOS /bin/bash 3.2: no associative arrays.
set -euo pipefail

OWNER="${GHA_OWNER:-egao1980}"
ROOT="${GHA_JIT_ROOT:-$HOME/actions-runners/jit}"
RUNNER_VERSION="${RUNNER_VERSION:-2.338.2}"
# M4, 10 cores, 16 GB: two SBCL test images (4 GB heaps) or llama.cpp builds.
MAX_RUNNERS="${MAX_RUNNERS:-2}"
POLL_SECONDS="${POLL_SECONDS:-30}"
ACTIVE_HOURS="${ACTIVE_HOURS:-6}"
QUIET_SECONDS="${QUIET_SECONDS:-180}"
COLD_SECONDS="${COLD_SECONDS:-900}"
TARGET_PER_HOUR="${TARGET_PER_HOUR:-800}"
BUDGET_FLOOR="${BUDGET_FLOOR:-1500}"
BUDGET_RESERVE="${BUDGET_RESERVE:-300}"
SLOW_SECONDS="${SLOW_SECONDS:-300}"
COLD_PER_PASS="${COLD_PER_PASS:-10}"
RECHECK_SECONDS="${RECHECK_SECONDS:-150}"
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

# Repositories whose workflows can put a job on cl-fallback: callers of the
# shared test-system.yml, users of the macos-runner action, and any workflow
# naming the label, plus pr_repos. Refreshed hourly (code search allows 10
# requests a minute).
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
    if [[ -s "$f.new" ]]; then
      pr_repos "$f.new" > "$f.prs.new" && mv "$f.prs.new" "$f.prs"
      rm -f "$f.prs.new"
      sort -u "$f.new" "$f.prs" 2>/dev/null > "$f.all" && mv "$f.all" "$f.new"
      mv "$f.new" "$f"
    fi
  fi
  cat "$f" 2>/dev/null || true
}

# Code search sees only default branches, so a repository whose routing is
# only on a pull request branch is not found (lisp-workspace#208). This adds
# the repositories of the owner's open pull requests that change .github/:
# one search request (search budget, not core), and for each pull request
# in a repository not in $1, its file list (ETag-cached: a 304 once seen).
pr_repos() {
  local known="$1" repo n
  api_req GET "search/issues?q=user:$OWNER+is:pr+is:open+archived:false&per_page=100" \
    | jq -r '.items[] | "\(.repository_url | sub(".*/repos/"; "")) \(.number)"' \
    | while read -r repo n; do
        [[ -n "$repo" ]] || continue
        grep -qx "$repo" "$known" && continue
        if api_get "repos/$repo/pulls/$n/files?per_page=100" \
             | jq -e 'any(.[]; .filename | startswith(".github/"))' > /dev/null; then
          echo "$repo"
        fi
      done | sort -u
}

# ---- GitHub API, on a budget ------------------------------------------------
#
# Every REST call goes through api_req, which records "epoch code charged" in
# $ROOT/requests and the latest x-ratelimit-remaining / -reset in
# $ROOT/ratelimit. GETs carry the URL's stored ETag (If-None-Match); a 304 is
# not charged to the primary rate limit. A 403/429 with retry-after, or with
# no core requests left, sets $ROOT/backoff (epoch until which the loop
# makes no requests).

# $1 = response header file, $2 = HTTP code. Updates the budget files.
api_note() {
  local hdr="$1" code="$2" now rem reset retry res
  now="$(date +%s)"
  rem="$(awk -F': *' 'tolower($1) == "x-ratelimit-remaining" { gsub(/\r/, "", $2); print $2 }' "$hdr" 2>/dev/null)"
  reset="$(awk -F': *' 'tolower($1) == "x-ratelimit-reset" { gsub(/\r/, "", $2); print $2 }' "$hdr" 2>/dev/null)"
  retry="$(awk -F': *' 'tolower($1) == "retry-after" { gsub(/\r/, "", $2); print $2 }' "$hdr" 2>/dev/null)"
  res="$(awk -F': *' 'tolower($1) == "x-ratelimit-resource" { gsub(/\r/, "", $2); print $2 }' "$hdr" 2>/dev/null)"
  printf '%s %s %s\n' "$now" "$code" "$([[ "$code" == 304 ]] && echo 0 || echo 1)" >> "$ROOT/requests"
  # Only the core budget counts: gist updates, for one, have their own.
  [[ "$res" == core ]] || { rem=''; reset=''; }
  [[ -n "$rem" && -n "$reset" ]] && echo "$rem $reset" > "$ROOT/ratelimit"
  if [[ "$code" == 403 || "$code" == 429 ]]; then
    if [[ -n "$retry" ]]; then echo "$((now + retry)) retry" > "$ROOT/backoff"
    elif [[ "$rem" == 0 && -n "$reset" ]]; then echo "$((reset + 5)) core" > "$ROOT/backoff"
    elif [[ "$code" == 429 ]]; then echo "$((now + 60)) retry" > "$ROOT/backoff"
    fi
  fi
}

# True while a 403/429 or an empty budget says to make no requests.
api_blocked() { (( $(api_backoff) > $(date +%s) )); }
api_backoff() { cut -d' ' -f1 "$ROOT/backoff" 2>/dev/null || echo 0; }

# The core budget from GET /rate_limit, which is not charged: writes
# $ROOT/ratelimit and, if the budget is back, drops a core backoff.
api_rate_check() {
  local core
  TOKEN="${TOKEN:-$(token)}"
  core="$(curl -sS --max-time 30 -H "Authorization: Bearer $TOKEN" https://api.github.com/rate_limit \
            | jq -r '.resources.core | "\(.remaining) \(.reset)"' 2>/dev/null)" || return 1
  [[ "$core" =~ ^[0-9]+\ [0-9]+$ ]] || return 1
  echo "$core" > "$ROOT/ratelimit"
  if (( ${core%% *} >= BUDGET_RESERVE )) && grep -q ' core$' "$ROOT/backoff" 2>/dev/null; then
    rm -f "$ROOT/backoff"
  fi
}

# Any REST request: $1 = method, $2 = API path, rest = extra curl arguments.
# Prints the body; fails on a non-2xx answer.
api_req() {
  local method="$1" path="$2" hdr body code; shift 2
  api_blocked && return 1
  hdr="$(mktemp "$ROOT/tmp.XXXXXX")"; body="$(mktemp "$ROOT/tmp.XXXXXX")"
  code="$(curl -sS --max-time 30 -X "$method" -o "$body" -D "$hdr" -w '%{http_code}' \
            -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
            "$@" "https://api.github.com/$path")" || code=000
  api_note "$hdr" "$code"
  cat "$body"; rm -f "$hdr" "$body"
  [[ "$code" == 2* ]] || { log "$method $path: HTTP $code"; return 1; }
}

# GET with an ETag cache: prints the body (cached on 304). $1 = API path.
api_get() {
  local path="$1" key etag_file body_file code
  api_blocked && return 1
  key="$(printf '%s' "$path" | shasum | cut -c1-16)"
  etag_file="$ROOT/etags/$key.etag"
  body_file="$ROOT/etags/$key.json"
  local -a hdr=(-H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json")
  [[ -s "$etag_file" && -s "$body_file" ]] && hdr+=(-H "If-None-Match: $(head -1 "$etag_file")")
  code="$(curl -sS --max-time 30 -o "$body_file.new" -D "$body_file.hdr" -w '%{http_code}' "${hdr[@]}" \
            "https://api.github.com/$path")" || code=000
  api_note "$body_file.hdr" "$code"
  case "$code" in
    200) mv "$body_file.new" "$body_file"
         grep -i '^etag:' "$body_file.hdr" | sed 's/^[Ee][Tt][Aa][Gg]: *//; s/\r$//' | tail -1 > "$etag_file" || true ;;
    304) rm -f "$body_file.new" ;;
    *)   rm -f "$body_file.new"; log "GET $path: HTTP $code"; return 1 ;;
  esac
  cat "$body_file"
}

# Requests in the last $1 seconds: "total charged".
api_spent() {
  local since=$(( $(date +%s) - $1 ))
  awk -v s="$since" '$1 >= s { n++; c += $3 } END { printf "%d %d\n", n, c }' "$ROOT/requests" 2>/dev/null
}

# Seconds to wait before the next pass, from the budget; logs why when the
# wait is longer than usual. $1 = requests charged by the pass just made.
api_wait() {
  local charged="$1" now rem=5000 reset=0 until wait
  now="$(date +%s)"
  [[ -s "$ROOT/ratelimit" ]] && read -r rem reset < "$ROOT/ratelimit"
  until="$(api_backoff)"
  # Spread the pass's cost so the dispatcher spends at most TARGET_PER_HOUR.
  wait=$(( charged * 3600 / TARGET_PER_HOUR ))
  (( wait < POLL_SECONDS )) && wait=$POLL_SECONDS
  # Before slowing down, read the budget itself: headers may be another
  # resource's or an old window's.
  if (( (reset > now && rem < BUDGET_FLOOR) || until > now + wait )); then
    api_rate_check || true
    rem=5000 reset=0
    [[ -s "$ROOT/ratelimit" ]] && read -r rem reset < "$ROOT/ratelimit"
    until="$(api_backoff)"
  fi
  if (( reset > now && rem < BUDGET_FLOOR && wait < SLOW_SECONDS )); then wait=$SLOW_SECONDS; fi
  if (( reset > now && rem < BUDGET_RESERVE )) && (( until < reset + 5 )); then
    until=$((reset + 5)); echo "$until core" > "$ROOT/backoff"
  fi
  if (( until > now + wait )); then
    wait=$(( until - now ))
    if [[ "$(cat "$ROOT/backoff.logged" 2>/dev/null)" != "$until" ]]; then
      log "API budget: $rem core requests left; sleeping ${wait}s until $(date -u -r "$until" +%TZ)"
      echo "$until" > "$ROOT/backoff.logged"
    fi
    # Throttled: look again every $RECHECK_SECONDS (the loop skips passes
    # until the backoff ends or /rate_limit lifts it).
    (( wait > RECHECK_SECONDS )) && wait=$RECHECK_SECONDS
  fi
  echo "$wait"
}

# Every 10 minutes: one log line with the dispatcher's own API spend.
api_report() {
  local now last n c rem='?' reset
  now="$(date +%s)"; last="$(cat "$ROOT/requests.reported" 2>/dev/null || echo 0)"
  (( now - last >= 600 )) || return 0
  read -r n c <<< "$(api_spent 600)"
  [[ -s "$ROOT/ratelimit" ]] && read -r rem reset < "$ROOT/ratelimit"
  log "API: $n requests, $c charged in 10 min (~$((c * 6))/h charged); core remaining $rem"
  echo "$now" > "$ROOT/requests.reported"
  # Keep two hours of request records.
  awk -v s=$((now - 7200)) '$1 >= s' "$ROOT/requests" > "$ROOT/requests.new" 2>/dev/null \
    && mv "$ROOT/requests.new" "$ROOT/requests"
}

# ---- discovery ----------------------------------------------------------------
#
# Per repository, $ROOT/repos/<owner>_<name> holds "polled pushed hot": when
# its runs were last read, its pushed_at then, and 1 while it has unfinished
# runs. A repository is read this pass when it is hot, when its pushed_at
# moved (a push starts runs), when it is active (pushed in $ACTIVE_HOURS)
# and $QUIET_SECONDS have passed, or when it is only watched and
# $COLD_SECONDS have passed. Hot repositories are read even when neither
# list has them (hot_repos).

# "full_name pushed_at" of the owner's recently pushed repositories.
active_repos() {
  local since
  since="$(date -u -v-"${ACTIVE_HOURS}"H +%FT%TZ)"
  api_get "users/$OWNER/repos?sort=pushed&per_page=30" \
    | jq -r --arg since "$since" '.[] | select(.pushed_at >= $since) | "\(.full_name) \(.pushed_at)"'
}

repo_state() { echo "$ROOT/repos/${1//\//_}"; }

# Repositories marked hot (unfinished runs) and read in the last 24 hours.
hot_repos() {
  local f b polled seen hot now
  now="$(date +%s)"
  for f in "$ROOT/repos/${OWNER}"_*; do
    [[ -s "$f" ]] || continue
    read -r polled seen hot < "$f" || continue
    b="${f##*/}"
    (( hot && now - polled < 86400 )) && echo "$OWNER/${b#"${OWNER}"_}"
  done
  return 0
}

# Prints "repo" if it is due. $1 = repo, $2 = pushed_at (- if unknown),
# $3 = interval for a quiet repository.
repo_due() {
  local repo="$1" pushed="$2" every="$3" polled=0 seen=- hot=0
  [[ -s "$(repo_state "$repo")" ]] && read -r polled seen hot < "$(repo_state "$repo")"
  if (( hot )) || { [[ "$pushed" != - && "$pushed" != "$seen" ]]; } \
     || (( $(date +%s) - polled >= every )); then
    echo "$repo"
  fi
}

# Queued cl-fallback jobs, "repo job-id" lines, oldest first.
fallback_jobs() {
  local active repo pushed runs run due hot
  mkdir -p "$ROOT/repos"
  # The owner's repository list must be readable; one repository may fail.
  active="$(active_repos)" || return 1
  due="$(
    while read -r repo pushed; do
      [[ -n "$repo" ]] && repo_due "$repo" "$pushed" "$QUIET_SECONDS"
    done <<< "$active"
    # Hot repositories stay due every pass even after they leave both lists
    # (a job still queued after the active window, lisp-workspace#208);
    # after 24 hours without a successful read (the longest GitHub queues
    # a job) they drop.
    hot_repos | while read -r repo; do
      grep -q "^$repo " <<< "$active" || echo "$repo"
    done
    # At most $COLD_PER_PASS watched repositories a pass, longest unread first.
    hot="$(hot_repos)"
    watched_repos | while read -r repo; do
      grep -q "^$repo " <<< "$active" && continue
      grep -qx "$repo" <<< "$hot" && continue
      [[ -n "$(repo_due "$repo" - "$COLD_SECONDS")" ]] || continue
      echo "$(cut -d' ' -f1 "$(repo_state "$repo")" 2>/dev/null || echo 0) $repo"
    done | sort -n | head -n "$COLD_PER_PASS" | cut -d' ' -f2 || true
  )"
  # shellcheck disable=SC2013 # repository names have no spaces
  for repo in $(sort -u <<< "$due"); do
    pushed="$(awk -v r="$repo" '$1 == r { print $2 }' <<< "$active")"
    runs="$(api_get "repos/$repo/actions/runs?per_page=20" \
              | jq -r '.workflow_runs[] | select(.status != "completed") | .id')" || continue
    echo "$(date +%s) ${pushed:--} $([[ -n "$runs" ]] && echo 1 || echo 0)" > "$(repo_state "$repo")"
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

# Slot $1's HOME starts empty for every job, as on a hosted runner
# (lisp-workspace#206: a cl-repository store kept from an earlier job mixed
# package lines). Only called while the slot has no runner. The Lisp is
# Homebrew's (outside HOME); what jobs need in HOME (~/.roswell, the
# installed systems, fasls, oras) comes back from actions/cache, which
# downloads it on every job anyway. Kept: $HOME_KEEP, download caches whose
# entries are named by content, so a stale entry cannot be picked up.
# The old HOME is renamed at once and deleted in the background.
HOME_KEEP="${HOME_KEEP:-Library/Caches/Homebrew .cache/uv .npm/_cacache}"
slot_home_reset() {
  local d old k; d="$(slot_dir "$1")"
  [[ -n "$1" && "$d" == "$ROOT/slots/"* ]] || return 1
  if [[ -d "$d/home" ]]; then
    old="$d/home.old.$(date +%s)$RANDOM"
    mv "$d/home" "$old"
  fi
  mkdir -p "$d/home"
  [[ -n "${old:-}" ]] || return 0
  for k in $HOME_KEEP; do
    [[ -d "$old/$k" ]] || continue
    mkdir -p "$(dirname "$d/home/$k")"
    mv "$old/$k" "$d/home/$k"
  done
  ( slot_home_sweep "$1" ) > /dev/null 2>&1 &
}

# Delete slot $1's old HOMEs (Go's module cache is read-only: chmod first).
slot_home_sweep() {
  local d o; d="$(slot_dir "$1")"
  for o in "$d"/home.old.*; do
    [[ -d "$o" ]] || continue
    chmod -R u+w "$o" 2>/dev/null || true
    rm -rf "$o" 2>/dev/null || true
  done
}

# A fresh runner directory for slot $1: APFS clone of the runner template,
# an empty HOME (slot_home_reset).
slot_prepare() {
  local d; d="$(slot_dir "$1")"
  slot_home_reset "$1"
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
    api_req DELETE "repos/$repo/actions/runners/$id" > /dev/null || true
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
  resp="$(api_req POST "repos/$repo/actions/runners/generate-jitconfig" -d "{\"name\":\"$name\",\"runner_group_id\":1,\"labels\":$LABELS,\"work_folder\":\"_work\"}" || true)"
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
    | api_req PATCH "gists/$HEARTBEAT_GIST" --data-binary @- > /dev/null \
    || { log "heartbeat: gist update failed"; return 1; }
  echo "$now" > "$ROOT/heartbeat.sent"
}

pass() {
  TOKEN="$(token)"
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
  jobs="$(fallback_jobs)" || return 1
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
         echo "  from open pull requests: $(tr '\n' ' ' 2>/dev/null < "$ROOT/watched.prs")"
         echo "queued $LABEL jobs:"; fallback_jobs | sed 's/^/  /' ;;
  once) mkdir -p "$ROOT/etags"; pass; tail -5 "$LOG" 2>/dev/null || true ;;
  run) mkdir -p "$ROOT/etags"
       trap stopped TERM INT
       log "dispatcher started (owner $OWNER, $MAX_RUNNERS slots)"
       while true; do
         start="$(date +%s)"
         if (( $(api_backoff) <= start )); then
           pass || log "pass failed"
         fi
         api_report
         wait_s="$(api_wait "$(api_spent $(( $(date +%s) - start + 1 )) | cut -d' ' -f2)")"
         sleep "$wait_s" & wait $! || true
       done ;;
  *) die "usage: $0 install|run|check|once|uninstall" ;;
esac
