#!/usr/bin/env bash
# Link agent config into a workspace root.
#
# Shared source (tool-neutral, in this repo):
#   AGENTS.md, CLAUDE.md, skills/<name>/SKILL.md, rules/<name>.md
# Root overlay (optional, tracked by the workspace root itself, for what
# applies only to its owner):
#   AGENTS.md, skills/<name>/SKILL.md, rules/<name>.md
#
# Generated at ROOT (gitignored there, re-run after adding a skill or rule):
#   AGENTS.md -> .lisp-workspace/AGENTS.md   (only when ROOT has no own file)
#   .claude/skills/<name>, .claude/rules/<name>.md   (Claude Code)
#   .cursor/skills/<name>, .cursor/rules/<name>.mdc  (Cursor)
#   .mcp.json, .cursor/mcp.json -> mcp/*.mcp.json    (lisp-mcp server; LISP_MCP_MODE=shared or a
#                                                     .lisp-mcp-mode file "shared": the one HTTP server;
#                                                     a root mcp/<same name> wins)
# Shared entries are linked first, then the root's: a root skill or rule with
# the same name wins.
#
# ROOT keeps its own tracked CLAUDE.md, .claude/settings.json and
# .cursor/environment.json; this script never touches real files.
#
# usage: link-agent-config.sh [ROOT]   (default: parent of .lisp-workspace)
set -euo pipefail

LW="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "${1:-${LW}/..}" && pwd)"
REL="${LW#"${ROOT}"/}"
if [[ "$REL" == "$LW" ]]; then
  echo "error: ${LW} is not inside ${ROOT}" >&2
  exit 1
fi

# link TARGET DEST: replace DEST only if it is a symlink (or absent).
link() {
  local target="$1" dest="$2"
  if [[ -e "$dest" && ! -L "$dest" ]]; then
    echo "error: ${dest} exists and is not a symlink; move it aside" >&2
    exit 1
  fi
  ln -sfn "$target" "$dest"
}

# prune DIR: drop dangling symlinks left by removed skills/rules.
prune() {
  local dir="$1" entry
  [[ -d "$dir" ]] || return 0
  for entry in "$dir"/* "$dir"/.[!.]*; do
    [[ -L "$entry" && ! -e "$entry" ]] && rm -f "$entry"
  done
  return 0
}

cd "$ROOT"

# link_skills DEST_DIR PREFIX: per-skill links for the shared skills, then the
# root's own. PREFIX is the path from DEST_DIR back to ROOT.
link_skills() {
  local dest="$1" up="$2" d
  mkdir -p "$dest"
  for d in "${LW}"/skills/*/; do
    d="${d%/}"
    [[ -f "${d}/SKILL.md" ]] || continue
    link "${up}/${REL}/skills/$(basename "$d")" "${dest}/$(basename "$d")"
  done
  for d in "${ROOT}"/skills/*/; do
    d="${d%/}"
    [[ -f "${d}/SKILL.md" ]] || continue
    link "${up}/skills/$(basename "$d")" "${dest}/$(basename "$d")"
  done
  prune "$dest"
}

# link_rules DEST_DIR PREFIX EXT: same for rules; EXT is the linked file's
# extension (md for Claude Code, mdc for Cursor).
link_rules() {
  local dest="$1" up="$2" ext="$3" f
  mkdir -p "$dest"
  for f in "${LW}"/rules/*.md; do
    [[ -f "$f" ]] || continue
    link "${up}/${REL}/rules/$(basename "$f")" "${dest}/$(basename "$f" .md).${ext}"
  done
  for f in "${ROOT}"/rules/*.md; do
    [[ -f "$f" ]] || continue
    link "${up}/rules/$(basename "$f")" "${dest}/$(basename "$f" .md).${ext}"
  done
  prune "$dest"
}

echo "==> Root docs"
if [[ -e AGENTS.md && ! -L AGENTS.md ]]; then
  echo "    AGENTS.md is the root's own file; left alone (it should point at ${REL}/AGENTS.md)"
else
  link "${REL}/AGENTS.md" AGENTS.md
fi
# Older versions linked LESSONS_LEARNED.md from here; drop that link once dangling.
[[ -L LESSONS_LEARNED.md && ! -e LESSONS_LEARNED.md ]] && rm -f LESSONS_LEARNED.md

echo "==> Claude Code (.claude/skills, .claude/rules)"
# Per-entry symlinks: Claude Code documents symlinked skill dirs, not a
# symlinked .claude/skills itself.
link_skills .claude/skills ../..
link_rules .claude/rules ../.. md

echo "==> Cursor (.cursor/skills, .cursor/rules)"
mkdir -p .cursor
# Old layouts linked whole dirs and commands; drop those symlinks.
for old in commands rules skills; do
  [[ -L ".cursor/${old}" ]] && rm -f ".cursor/${old}"
done
link_skills .cursor/skills ../..
link_rules .cursor/rules ../.. mdc

# Claude Code: two stdio servers per session (default), or the one shared HTTP
# server (lisp-mcp >= 0.22.0; `lisp-mcp.sh server`) when LISP_MCP_MODE=shared
# or the root has a file .lisp-mcp-mode that says shared.
MCP_MODE="${LISP_MCP_MODE:-$(head -1 .lisp-mcp-mode 2>/dev/null || true)}"
CLAUDE_MCP=claude.mcp.json
[[ "$MCP_MODE" == shared ]] && CLAUDE_MCP=claude.shared.mcp.json
# A root mcp/<same name> wins (it may list more servers next to lisp-mcp), as for skills and rules.
mcp_target() { # mcp_target FILE PREFIX: the root's mcp/FILE when it has one, else the shared one
  if [[ -f "mcp/$1" ]]; then echo "$2mcp/$1"; else echo "$2${REL}/mcp/$1"; fi
}
echo "==> MCP (.mcp.json -> $(mcp_target "${CLAUDE_MCP}" ""), .cursor/mcp.json -> $(mcp_target cursor.mcp.json ""))"
link "$(mcp_target "${CLAUDE_MCP}" "")" .mcp.json
link "$(mcp_target cursor.mcp.json ../)" .cursor/mcp.json

echo "==> Agent config linked into ${ROOT}"
