# Staged improvements for lisp-mcp-tooling

## Pending

- [2026-12-06] Sessions that are not Lisp (lisp-mcp 0.8.0, lisp-mcp#44) → SKILL wording. To add once 0.8.0 is published and the launcher default is 0.8.0:
  - Description / intro: the image tools drive Swank and Slynk images and also Python, Node.js (or a browser page), a shell and PowerShell sessions.
  - `repl-spawn` `backend`: `swank`, `slynk`, `python`, `node`, `shell` (+ `program`: bash, zsh, sh, a path), `powershell`; `command` picks the interpreter. `repl-connect`: `port` (+ `token` for python / powershell) or `url` (node, page).
  - The four backend systems are optional install roots (`repl-backend-python`, `-shell`, `-cdp`, `-powershell`). A missing one is a tool error that names the system.
  - `repl-list` shows language, version, context and capabilities. Check it before using debug / inspect / xref tools on such a session.
  - A tool the runtime cannot do answers `<tool> needs the capability <cap>, which <connection> (<language>) does not have. It offers: …`. Do not retry it.
  - `context` next to `package`: package (Lisp), module (Python), directory (shell), module or directory (PowerShell).
  - `repl-trace` (`function`, `on`): entries come back under `Trace:` with the next result. In a Lisp image the entries are in the evaluation's output.
  - Lisp only: `repl-run-tests`, `repl-compile` with a locator, `live: true`, `compile: true`.
  - A shell has no debugger: the value of `repl-eval` is the exit status. `repl-eval` on a shell session runs any command, outside the sandbox of the caller's own shell tool.

## Applied

- [2026-11-24] Comments and layout of `edit-insert` / `edit-replace` code (lisp-source-protocol#11, #14, #15; lisp-mcp#28) → fixed upstream, SKILL invariants. lisp-source-protocol 0.2.6 (#16) writes the code's comments where they were, indents it in the context of the enclosing forms (`cond` clauses 2 in, a replaced `labels` binding as a local function) and gives a form inserted first or last next to siblings on their own lines its own line. lisp-mcp 0.7.3 requires it; the launcher default is 0.7.3, so comments no longer have to go inside the form.
- [2026-11-24] Reader conditionals in `edit-insert` / `edit-replace` code (from 2026-11-24) → fixed upstream, SKILL invariants. lisp-source-protocol 0.2.5 (#10, fixing #9) reads every `#+`/`#-` as a form with a CST of its branch, whatever the server's features. lisp-mcp 0.7.2 (#29) requires it and shows the `#-sbcl` prefix in the outline. The launcher default is now 0.7.2, so the `(progn #+sbcl … #-sbcl …)` workaround is no longer needed. Comments in inserted code are still dropped (lisp-source-protocol#11).

## Rejected
