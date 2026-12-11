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
- **Edit directly.** Know the form? Call `edit-*` with its locator (`defun foo`, `defmethod m (c t)`). No outline or read first.
- `expected_hash` is optional: pass it only when you already have one from an earlier read.
- **Retry from the error.** A missed locator lists close matches; a stale hash shows the current form and the new hash. Retry with those, no re-read.
- `source-outline` only when you don't know the form names. `dry_run` only when unsure. Check with `source-check`.
- **Write:** `edit-replace` / `edit-insert` / `edit-delete`, `edit-structure` (wrap, splice, move, repair …), `edit-rename-symbol`, `edit-add-export`, `edit-new-file` for new files.
- **Never** Edit / Write / MultiEdit, `sed`, `awk`, heredocs or `cat >` on these files. A PreToolUse hook (`scripts/lisp-edit-guard.sh`) denies the built-in tools.
- Fallback to generic tools only when `lisp-code` is not connected. Say so in the reply.
- **Subagent briefs** that touch Lisp files repeat this rule: subagents do not see it otherwise.
