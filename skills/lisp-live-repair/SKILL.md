---
name: lisp-live-repair
description: Diagnose a failing Common Lisp call or Rove case in a live image, carry the failing value or frame to its source, and verify the repair from a fresh image.
---

# Repair a failure in its running image

Use this when the input, dynamic bindings, or cost of reconstructing the failure matters. For tool setup and backend capabilities, see [lisp-mcp-tooling](../lisp-mcp-tooling/SKILL.md).

Keep one named connection through the loop. Use `repl-eval` for scratch expressions. Never write a throwaway script to run them. For a new system component, reload the definition on this connection so ASDF sees it, then compile individual changed forms. A passed baseline followed by a failed suite proves only that something changed. Inspect the failing assertion before blaming the implementation.

1. **Identify the execution.** Use `repl-list` to identify the Lisp connection and its capabilities. Pass that connection on subsequent image calls. If the original call returned a job, follow it with `job-status` or `job-wait`. An `oN` reference retrieves printed output through `output-read` on the server that produced it.
2. **Keep the evidence.** For a returned value with a result ID, pass that ID and the multiple-value index to `inspect`. At a debugger stop, read `debug-state`, choose a frame from `debug-backtrace`, then use `debug-frame-locals` and `inspect-frame-var` on the selected local. Use `inspect-condition` for the signaled condition. A Rove assertion can finish with a failure report and no suspended frame. In that case, use its test name and fixture to run the failing expression in the development image.
3. **Locate and edit the definition.** Start from `debug-frame-source` when available. Resolve the path against the checkout, then use `source-outline` and `source-read` for the precise definition and current file hash. An image may have loaded a different checkout, an older definition, or a macro-generated method. If so, identify the defining source before editing. Pass the file hash as `expected_hash` to the structural edit. If it changed, reassess the current form.
4. **Exercise the repair.** In the split-server setup, compile the saved form with `repl-compile` using its path and locator on the original connection. For a macro change also recompile affected expansions. Check compiler notes. At a live stop, read the current restart choices again and choose a restart whose effects fit this failure. Retrying a frame can repeat effects performed before the stop. When replay would duplicate a write, exercise the fix with an isolated fixture instead.
5. **Prove what will ship.** With the tests loaded, rerun the selected Rove case in its test package, e.g. `(rove:run-test 'empty-record)` for a registered test of that name. Check the primary pass/fail value. For another runner, use its case selector. Record the connection, failing case, recompiled forms and retest result. Then run the repository's ASDF test operation in a fresh process loading the edited checkout. Report that final check separately.

Frame, local, and restart indices belong to the current debugger state. After resumption, reconnection, or another stop, obtain a fresh selection. A printed object representation is useful to read and can be impossible to reconstruct.
