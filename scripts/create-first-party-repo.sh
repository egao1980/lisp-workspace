#!/usr/bin/env bash
# Create egao1980/<name> from an existing workspace tree and push main.
# First-party protocols / backends / parity MUST have an owning repo the same day
# the tree is created. Workspace-only trees never reach GHCR.
set -euo pipefail

ORG="${GITHUB_WORKSPACE_ORG:-egao1980}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
WORKSPACE="${LISP_WORKSPACE:-$WORKSPACE_ROOT}"

usage() {
  cat <<'EOF'
Usage: create-first-party-repo.sh [--private] <name> [description]

Create github.com/<org>/<name> from the workspace tree <name>/ (or push if the
repo already exists). Inits git, commits if needed, registers ASDF.

<name> is the directory and GitHub repo (e.g. task-protocol).

Options:
  --private   create the GitHub repo as private (default: public). Ignored
              when the repo already exists; its visibility is left alone.

Environment:
  LISP_WORKSPACE, GITHUB_WORKSPACE_ORG (default: egao1980)
  FIRST_PARTY_REPO_HOOK  a command run at the end with ORG/NAME and the repo URL
                         (default: the workspace root's scripts/hooks/repo-created.sh,
                         when it is executable). Empty: no hook. A failing hook
                         prints a warning; this script still succeeds.
EOF
}

die() { echo "create-first-party-repo.sh: $*" >&2; exit 1; }

require_cmd() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

VISIBILITY="--public"
if [[ "${1:-}" == "--private" ]]; then
  VISIBILITY="--private"
  shift
fi

if [[ $# -lt 1 || "$1" == "-h" || "$1" == "--help" ]]; then
  usage
  [[ $# -ge 1 ]] || exit 1
  exit 0
fi

NAME="$1"
DESCRIPTION="${2:-}"
DIR="${WORKSPACE}/${NAME}"

[[ "$NAME" =~ ^[A-Za-z0-9_.-]+$ ]] || die "bad name: $NAME"
[[ -d "$DIR" ]] || die "missing workspace tree: $DIR"
require_cmd git
require_cmd gh
gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run: gh auth login"

asd=""
for candidate in "${DIR}/${NAME}.asd" "${DIR}"/*.asd; do
  if [[ -f "$candidate" ]]; then
    asd="$candidate"
    break
  fi
done
[[ -n "$asd" ]] || die "no .asd in $DIR"

if [[ -z "$DESCRIPTION" ]]; then
  DESCRIPTION="$(python3 -c "
import re, pathlib, sys
text = pathlib.Path(sys.argv[1]).read_text()
m = re.search(r':description\\s+\"([^\"]+)\"', text)
print(m.group(1) if m else '')
" "$asd")"
fi
if [[ -z "$DESCRIPTION" ]]; then
  DESCRIPTION="CLOS ${NAME} for cl-stack"
fi

if [[ ! -d "${DIR}/.git" ]]; then
  git -C "$DIR" init -b main
fi

# Append each line to <file> unless it is already there (whole-line match).
ensure_lines() {
  local file="$1" line
  shift
  # A last line without a newline would swallow the first appended line.
  if [[ -s "$file" && -n "$(tail -c 1 "$file")" ]]; then
    echo >> "$file"
  fi
  for line in "$@"; do
    if ! grep -qxF -- "$line" "$file" 2>/dev/null; then
      echo "$line" >> "$file"
    fi
  done
}

# Local artifacts that `git add -A` below would otherwise commit (cl-repo.lock
# and the OCI cache are per-machine; fasls are per-implementation).
ensure_lines "${DIR}/.gitignore" \
  "cl-repo.lock" ".cl-repository/" ".qlot/" "*.fasl" "*.dx64fsl" "*.lx64fsl" "*.wx64fsl" ".DS_Store"

# LF in every clone. Windows git defaults to core.autocrlf=true, which turns a
# FORMAT tilde-newline into tilde-Return: SBCL then fails to compile the file.
# `* text=auto` only starts a new file; appended to an existing one it would
# override that file's earlier rules (`binary` and the like).
gitattributes="${DIR}/.gitattributes"
[[ -e "$gitattributes" ]] || echo "* text=auto" > "$gitattributes"
ensure_lines "$gitattributes" "*.lisp text eol=lf" "*.asd text eol=lf" "*.ros text eol=lf"

if ! git -C "$DIR" rev-parse --verify HEAD >/dev/null 2>&1; then
  git -C "$DIR" add -A
  git -C "$DIR" status --porcelain | grep -q . || die "nothing to commit in $DIR"
  git -C "$DIR" commit -m "Initial import of ${NAME}."
elif [[ -n "$(git -C "$DIR" status --porcelain)" ]]; then
  git -C "$DIR" add -A
  git -C "$DIR" commit -m "Sync workspace tree for ${NAME}."
fi

slug="${ORG}/${NAME}"
if gh repo view "$slug" >/dev/null 2>&1; then
  echo "Repo already present: https://github.com/${slug}"
  if git -C "$DIR" remote get-url origin >/dev/null 2>&1; then
    git -C "$DIR" remote set-url origin "git@github.com:${slug}.git"
  else
    git -C "$DIR" remote add origin "git@github.com:${slug}.git"
  fi
  git -C "$DIR" push -u origin HEAD
else
  echo "Creating https://github.com/${slug} (${VISIBILITY#--})"
  gh repo create "$slug" "$VISIBILITY" --description "$DESCRIPTION" --source="$DIR" --remote=origin --push
fi

# Register ASDF even when the tree already existed (--skip-clone).
"${SCRIPT_DIR}/add-cl-project.sh" --skip-clone --no-fork "$NAME"

echo "Owning repo: https://github.com/${slug}"

# The workspace root's own hook (announce the repo, notify other agents): optional, never fatal.
default_hook="${WORKSPACE_ROOT}/scripts/hooks/repo-created.sh"
[[ -x "$default_hook" ]] || default_hook=""
hook="${FIRST_PARTY_REPO_HOOK-$default_hook}"
if [[ -n "$hook" ]]; then
  "$hook" "$slug" "https://github.com/${slug}" </dev/null ||
    echo "create-first-party-repo.sh: warning: hook $hook failed (exit $?); the repo is created" >&2
fi

echo "Next: gh workflow run publish-checkout.yml -R ${slug}"
