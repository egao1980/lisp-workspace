#!/usr/bin/env bash
# One self-hosted Mac for every egao1980 repo (cl-repository#242).
#
# A personal account cannot share a runner between repositories. Instead this
# daemon watches for queued jobs labelled cl-fallback (the macOS fallback jobs
# of cl-repository's test-system.yml and test.yml) and, for each, asks the
# job's repository for a just-in-time runner (generate-jitconfig). That runner
# takes one job and exits. One install, no per-repo services.
#
#   gha-jit-dispatcher.sh install   runner binary, launchd agent, repo variables
#   gha-jit-dispatcher.sh run       the loop (what launchd starts)
#   gha-jit-dispatcher.sh check     print active repos and queued fallback jobs
#   gha-jit-dispatcher.sh once      one pass of the loop, for testing
#   gha-jit-dispatcher.sh uninstall stop and remove the agent (variables stay)
#
# API budget: one request lists the owner's most recently pushed repositories;
# only those pushed in the last $ACTIVE_HOURS hours are asked for queued or
# running workflow runs (fallback jobs only follow a push). Requests carry
# ETags; a 304 costs no rate limit.
#
# Jobs run with HOME=$ROOT/home, apart from your own ~/.roswell.
# Env: GHA_OWNER (egao1980), GHA_JIT_ROOT (~/actions-runners/jit),
# RUNNER_VERSION, POLL_SECONDS (300), ACTIVE_HOURS (6).
set -euo pipefail

OWNER="${GHA_OWNER:-egao1980}"
ROOT="${GHA_JIT_ROOT:-$HOME/actions-runners/jit}"
RUNNER_VERSION="${RUNNER_VERSION:-2.338.2}"
POLL_SECONDS="${POLL_SECONDS:-300}"
ACTIVE_HOURS="${ACTIVE_HOURS:-6}"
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
  code="$(curl -sS -o "$body_file.new" -D "$body_file.hdr" -w '%{http_code}' "${hdr[@]}" \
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

# Queued cl-fallback jobs: "repo job-id" lines.
fallback_jobs() {
  local repo run
  for repo in $(active_repos); do
    for status in queued in_progress; do
      for run in $(api_get "repos/$repo/actions/runs?status=$status&per_page=20" | jq -r '.workflow_runs[].id'); do
        api_get "repos/$repo/actions/runs/$run/jobs?per_page=100" \
          | jq -r --arg repo "$repo" --arg label "$LABEL" \
              '.jobs[] | select(.status == "queued" and (.labels | index($label))) | "\($repo) \(.id)"'
      done
    done
  done | sort -u
}

runner_busy() {
  [[ -s "$ROOT/runner.pid" ]] && kill -0 "$(cat "$ROOT/runner.pid")" 2>/dev/null
}

start_jit_runner() {
  local repo="$1" job="$2" name cfg
  name="jit-$(hostname -s)-${repo##*/}-$job"
  name="${name:0:64}"
  cfg="$(curl -sS -X POST -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
           "https://api.github.com/repos/$repo/actions/runners/generate-jitconfig" \
           -d "{\"name\":\"$name\",\"runner_group_id\":1,\"labels\":$LABELS,\"work_folder\":\"_work\"}" \
         | jq -r '.encoded_jit_config // empty')"
  if [[ -z "$cfg" ]]; then log "$repo job $job: no JIT config"; return 1; fi
  log "$repo job $job: starting JIT runner $name"
  ( cd "$ROOT/runner" && exec ./run.sh --jitconfig "$cfg" ) >> "$ROOT/runner.log" 2>&1 &
  echo $! > "$ROOT/runner.pid"
  date +%s > "$ROOT/runner.started"
  echo "$repo $job" >> "$ROOT/handled"
}

pass() {
  TOKEN="$(token)"
  if runner_busy; then
    # A JIT runner that never got its job (taken elsewhere) would wait forever.
    if (( $(date +%s) - $(cat "$ROOT/runner.started") > 4 * 3600 )); then
      log "runner $(cat "$ROOT/runner.pid") ran 4 h; stopping it"
      kill "$(cat "$ROOT/runner.pid")" 2>/dev/null || true
    fi
    return 0
  fi
  local line
  while read -r line; do
    [[ -z "$line" ]] && continue
    grep -qxF "$line" "$ROOT/handled" 2>/dev/null && continue
    # shellcheck disable=SC2086
    start_jit_runner $line && return 0
  done < <(fallback_jobs)
}

install() {
  [[ "$(uname -s)/$(uname -m)" == "Darwin/arm64" ]] || die "macOS arm64 only"
  { command -v gh && command -v jq; } >/dev/null || die "needs gh and jq"
  mkdir -p "$ROOT/runner" "$ROOT/home" "$ROOT/etags"
  touch "$ROOT/handled"
  if ! grep -qx "$RUNNER_VERSION" "$ROOT/runner/.runner-version" 2>/dev/null; then
    local tarball="actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz"
    curl -fsSL -o "$ROOT/$tarball" \
      "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
    tar xzf "$ROOT/$tarball" -C "$ROOT/runner"
    rm -f "$ROOT/$tarball"
    echo "$RUNNER_VERSION" > "$ROOT/runner/.runner-version"
  fi
  {
    echo "HOME=$ROOT/home"
    echo "LANG=en_US.UTF-8"
    echo "PATH=$ROOT/home/.roswell/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  } > "$ROOT/runner/.env"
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
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$ROOT/launchd.out</string>
  <key>StandardErrorPath</key><string>$ROOT/launchd.err</string>
</dict></plist>
EOF
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "dispatcher running (log: $LOG)"
  # Turn the fallback on where the shared workflow or test.yml can use it.
  local repos
  repos="$(gh search code "test-system.yml" --owner "$OWNER" --filename test.yml --limit 300 \
             --json repository --jq '.[].repository.nameWithOwner' | sort -u)"
  repos="$(printf '%s\n%s\n' "$repos" "$OWNER/cl-repository" | sort -u)"
  local r n=0
  for r in $repos; do
    gh variable set SELF_HOSTED_MACOS -R "$r" --body true >/dev/null 2>&1 && n=$((n + 1))
  done
  echo "SELF_HOSTED_MACOS=true on $n repositories"
}

uninstall() {
  launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  runner_busy && kill "$(cat "$ROOT/runner.pid")" 2>/dev/null || true
  echo "dispatcher stopped; $ROOT kept"
}

case "${1:-}" in
  install) install ;;
  uninstall) uninstall ;;
  check) mkdir -p "$ROOT/etags"; TOKEN="$(token)"
         echo "active repositories:"; active_repos | sed 's/^/  /'
         echo "queued $LABEL jobs:"; fallback_jobs | sed 's/^/  /' ;;
  once) mkdir -p "$ROOT/etags"; touch "$ROOT/handled"; pass; tail -5 "$LOG" 2>/dev/null || true ;;
  run) mkdir -p "$ROOT/etags"; touch "$ROOT/handled"
       log "dispatcher started (owner $OWNER)"
       while true; do pass || log "pass failed"; sleep "$POLL_SECONDS"; done ;;
  *) die "usage: $0 install|run|check|once|uninstall" ;;
esac
