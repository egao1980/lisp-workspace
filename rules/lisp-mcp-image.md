---
description: Explore and debug Common Lisp in a live lisp-mcp image instead of re-running from scratch
# Claude Code
paths:
  - "**/*.lisp"
  - "**/*.asd"
# Cursor
globs: "**/*.lisp,**/*.asd"
alwaysApply: false
---

# Lisp: work in a live image

Explore and debug through the `lisp-image` MCP server. Workflow: skill **lisp-live-repair**. Tools: skill **lisp-mcp-tooling**.

- **Load first.** Find `lisp-image` in the client tool catalog. In Claude Code use one ToolSearch call: `select:mcp__lisp-image__repl-spawn,mcp__lisp-image__repl-load-system,mcp__lisp-image__repl-eval,mcp__lisp-image__repl-compile,mcp__lisp-image__repl-run-tests,mcp__lisp-image__debug-backtrace,mcp__lisp-image__debug-frame-locals,mcp__lisp-image__debug-eval-in-frame,mcp__lisp-image__debug-invoke-restart,mcp__lisp-image__job-wait,mcp__lisp-image__output-read`.
- **One image.** `repl-spawn` (or `repl-connect`) once, `repl-load-system`, then `repl-eval` / `repl-compile` / `repl-run-tests` against it. Pass the connection name on each call. Use `repl-list` to check ownership and capabilities. Never take another session's default image.
- **Small experiments stay in the REPL.** Run the smallest failing expression before editing. Preserve its inputs and rerun it after recompilation. Save durable regression cases in the project's tests. No temporary Lisp scripts, shell heredocs, or repeated process launches to explore or debug.
- **Explore** with `repl-describe`, `repl-apropos`, `repl-arglist`, `repl-documentation`, `repl-xref`, `repl-find-definitions`, `repl-macroexpand`, `inspect`.
- **After an edit** recompile only the changed forms: `repl-compile` with `path` + `locator` (or the edit's `compile: true` where the server has both groups). No sbcl restart, no `sbcl --eval` / `cl-repo test` / ros script per change.
- **On an error** use the debugger state that comes back: `debug-backtrace`, `debug-frame-locals`, `debug-eval-in-frame`, `debug-invoke-restart`. No re-runs with print statements.
- **Long calls** become job `jN`: `job-wait` / `job-status`. Never start the same call again. Cut-short result `oN`: `output-read`, no re-run.
- **Idle images go to disk** after an hour without a call (SBCL and CCL, not on Windows). The next call on the connection starts the image again and says so: definitions and variables are there, threads, open files, sockets, channels and inspectors are gone. An image with a running job, an open debugger or threads of its own stays in memory. `LISP_MCP_SAVE_IDLE` changes the time.
- **Images do not last.** The shared server stops the images of an ended session 4 hours after its last call (a session ends when the client closes it or after an hour without a call). A running job is let finish, for a day at most. One on disk is kept for 7 days. Keep what matters in files: code in the sources, data and results on disk, not only in the image. `LISP_MCP_ORPHAN_TIMEOUT` changes the time.
- **Final check only:** a fresh image or the cl-repo CLI (clean load, test-op, CI parity). Name it as the final check.
- **Subagent briefs** that touch Lisp repeat this rule.
