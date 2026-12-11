---
description: Edit Common Lisp files only through the lisp-mcp structural edit tools
# Claude Code
paths:
  - "**/*.lisp"
  - "**/*.asd"
# Cursor
globs: "**/*.lisp,**/*.asd"
alwaysApply: false
---

# Lisp files: lisp-mcp edits only

`.lisp` / `.asd` are read and written through the `lisp-code` MCP server. Full skill: **lisp-mcp-tooling**.

- **Load first.** The tools are deferred in Claude Code: one ToolSearch call, `select:mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__edit-replace,mcp__lisp-code__edit-insert,mcp__lisp-code__edit-delete,mcp__lisp-code__edit-structure,mcp__lisp-code__edit-new-file`.
- **Read:** `source-outline` → `source-read` (locator) → form text + hash.
- **Write:** `edit-replace` / `edit-insert` / `edit-delete`, `edit-structure` (wrap, splice, move, repair …), `edit-rename-symbol`, `edit-add-export`, `edit-new-file` for new files.
- Pass `expected_hash` from `source-read`. `dry_run` for the diff. Check with `source-check`.
- **Never** Edit / Write / MultiEdit, `sed`, `awk`, heredocs or `cat >` on these files. A PreToolUse hook (`scripts/lisp-edit-guard.sh`) denies the built-in tools.
- Fallback to generic tools only when `lisp-code` is not connected. Say so in the reply.
- **Subagent briefs** that touch Lisp files repeat this rule: subagents do not see it otherwise.
