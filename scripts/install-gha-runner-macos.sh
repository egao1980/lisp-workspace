#!/usr/bin/env bash
# Register this Mac as a GitHub Actions self-hosted runner for one repo, as
# the fallback for hosted macOS jobs that get no runner (cl-repository#242).
#
#   install-gha-runner-macos.sh OWNER/REPO          register + launchd service
#   install-gha-runner-macos.sh --remove OWNER/REPO stop, unregister, delete
#
# Personal accounts are repo-scoped: one runner directory and one launchd
# service per repo, under $GHA_RUNNER_ROOT (default ~/actions-runners).
# Labels: self-hosted, macOS, ARM64 (the defaults) plus "cl-fallback".
# The runner's jobs get HOME=<runner dir>/home, so setup-lisp's Roswell, SBCL
# and caches stay out of your own ~/.roswell and ~/.cache.
# After registering, the repo variable SELF_HOSTED_MACOS=true turns the
# fallback job of test-system.yml on for that repo (egao1980 repos have it on
# by default, cl-repository#247).
#
# Needs: gh authenticated with admin on the repo (registration token,
# variables). Env: RUNNER_VERSION (default below).
set -euo pipefail

RUNNER_VERSION="${RUNNER_VERSION:-2.338.2}"
ROOT="${GHA_RUNNER_ROOT:-$HOME/actions-runners}"

die() { printf 'install-gha-runner-macos: %s\n' "$*" >&2; exit 1; }

remove=0
if [[ "${1:-}" == "--remove" ]]; then remove=1; shift; fi
repo="${1:-}"
[[ "$repo" =~ ^[^/]+/[^/]+$ ]] || die "usage: $0 [--remove] OWNER/REPO"
[[ "$(uname -s)" == "Darwin" ]] || die "macOS only"
[[ "$(uname -m)" == "arm64" ]] || die "arm64 only (osx-arm64 runner)"
command -v gh >/dev/null || die "gh not found"

owner="${repo%%/*}"
name="${repo##*/}"
dir="$ROOT/$owner/$name"
runner_name="macos-arm64-$(hostname -s)-$name"
runner_name="${runner_name:0:64}"

if (( remove )); then
  [[ -d "$dir" ]] || die "no runner at $dir"
  cd "$dir"
  ./svc.sh stop || true
  ./svc.sh uninstall || true
  token="$(gh api -X POST "repos/$repo/actions/runners/remove-token" --jq .token)"
  ./config.sh remove --token "$token"
  gh variable delete SELF_HOSTED_MACOS -R "$repo" || true
  cd /
  rm -rf "$dir"
  echo "removed runner for $repo"
  exit 0
fi

mkdir -p "$dir"
cd "$dir"
if [[ ! -x ./config.sh ]] || ! grep -q "$RUNNER_VERSION" .runner-version 2>/dev/null; then
  tarball="actions-runner-osx-arm64-$RUNNER_VERSION.tar.gz"
  curl -fsSL -o "$tarball" \
    "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/$tarball"
  tar xzf "$tarball"
  rm -f "$tarball"
  echo "$RUNNER_VERSION" > .runner-version
fi

if [[ -f .runner ]]; then
  ./svc.sh stop >/dev/null 2>&1 || true
  ./svc.sh uninstall >/dev/null 2>&1 || true
fi

token="$(gh api -X POST "repos/$repo/actions/runners/registration-token" --jq .token)"
./config.sh --unattended --replace \
  --url "https://github.com/$repo" --token "$token" \
  --name "$runner_name" --labels "cl-fallback" \
  --work _work

# Job environment: a HOME of its own (read by the runner from .env).
mkdir -p "$dir/home"
{
  echo "HOME=$dir/home"
  echo "LANG=en_US.UTF-8"
  echo "PATH=$dir/home/.roswell/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
} > .env

./svc.sh install
./svc.sh start
gh variable set SELF_HOSTED_MACOS -R "$repo" --body true
echo "runner $runner_name registered for $repo ($dir)"
