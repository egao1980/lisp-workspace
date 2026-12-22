---
description: Edit Common Lisp files only through the lisp-mcp structural edit tool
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

- **Discovery counts as a read.** Use `source-find-definitions` and `source-find-references` for symbols. File-name searches are fine. Exclude Lisp and ASDF files from generic content searches, including recursive grep over a mixed directory.
- **Load first.** Discover `lisp-code` through your client's tool catalog. In Claude Code use one ToolSearch call, `select:mcp__lisp-code__source-find-definitions,mcp__lisp-code__source-find-references,mcp__lisp-code__source-outline,mcp__lisp-code__source-read,mcp__lisp-code__edit`.
- **Edit directly.** Know the form? Call `edit` with an op and a pattern locator (`(defun foo ___)`, `(defmethod m ((c circle)) ___)`). No outline or read first.
- **Patterns** reach subforms: `_` one form, `__` one or more, `___` any. `(defun foo ___ (:deep (:target (let ___))))`, `(:in (defun foo ___) (:nth 2 (setf x _)))`, `(:near 120 (log _))`, `(defun f (:args) (:target (:body)))` with `where: last`; a definition inside a wrapper macro is found as is. Results print patterns: copy them (outline, misses, find-*, edit lines). `defun foo` and `path:`/`line:` still work as shorthand.
- **One call, several ops.** Several changes (in one file or several) go in one `edit` call: `edits` is a list of `{op, …}` run in order, each on the text the ones before left. One failure writes nothing; the error names the item (`edits[2]`).
- `expected_hash` is optional: pass it only when you already have one from an earlier read.
- **Retry from the error.** A missed locator lists close matches; a stale hash shows the current form and the new hash. Retry with those, no re-read.
- `source-outline` only when you don't know the form names. `dry_run` only when unsure. Check with `source-check`.
- **Ops:** `replace` / `insert` / `delete`; `wrap`, `splice`, `raise`, `slurp`, `barf`, `transpose`, `move`, `repair`; `rename-symbol`, `add-export`; `new-file` for new files. Example: `{"path": "src/a.lisp", "edits": [{"op": "replace", "locator": "(defun f ___)", "code": "(defun f () 2)"}, {"op": "insert", "locator": "(defun f ___)", "code": "(defun g () 3)"}]}`.
- **Never** Edit / Write / MultiEdit, `sed`, `awk`, heredocs or `cat >` on these files. A PreToolUse hook (`scripts/lisp-edit-guard.sh`) denies the built-in tools.
- Fallback to generic tools only when `lisp-code` is not connected. Say so in the reply.
- **Subagent briefs** that touch Lisp files repeat this rule: subagents do not see it otherwise.
