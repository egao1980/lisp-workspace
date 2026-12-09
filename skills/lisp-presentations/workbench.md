# Proposed work for lisp-mcp and cl-stack-code

The smallest useful slice is **inspect this earlier evaluation result**. The two underlying operations already exist. The change is carrying the identity between them through the harness. The following describes proposed behavior.

## lisp-image owns live references

Start in `lisp-mcp/src/tools-repl.lisp` and `render.lisp`. Where the backend supplies a result ID, keep the bounded text and attach a structured reference for each available value. Include its kind, producing session/connection instance, result ID and multiple-value index. For example, the second value dispatches to the existing `inspect` tool with `result`, `index: 1`, and the original connection. A connection name can be reused after disconnect. Validate the instance and retention of the value at dispatch. An expired result can still display its saved text.

Extend this to a frame only once references can identify the thread and debugger stop and the backend can validate that identity when acting. A restart index can be reused even on the same thread. Comparing the displayed backtrace and then calling an unguarded numeric restart leaves a race. Keep exact-stop validation in the backend that invokes the restart. Expose the capabilities the backend can guarantee.

## lisp-mcp owns checkout references

For the source group (called `lisp-mcp` or `lisp-code` by clients), enrich a definition result with the existing root-relative path, locator and file hash, plus the checkout identity. A compiler note or frame location can offer a source lookup when its path maps to that checkout. Resolve it with `source-read` before offering an edit. If the file changed, present the current definition and require a fresh hash for the edit. Label source references and runtime xrefs by origin. Where the loaded definition's provenance is unknown, display that explicitly.

Use the same result data for the external MCP adapter and the in-process `lisp-mcp/agent` source. Keep the current text useful to clients that ignore the extra fields. Extend results and existing tool inputs as needed. A separate MCP tool per object class would spend catalog space on operations the server already offers.

## cl-stack-code presents and dispatches

Carry the reference from the tool result into a transcript item. Start with one TUI action, **Inspect value**, accessible from the selected result and from a keyboard command accepting an earlier value. Show its argument and help from the same command description. The SDK/headless event should carry enough information for a client to make the same selection. The ACP bridge can retain readable text for editors that only display it.

Reuse the in-process image tool source and the harness's normal tool invocation and permission path. Use capability and debugger facts with `logic-protocol` for UI availability, and the existing `policy-protocol` decision at execution, including observe mode. A prefilled command supplies arguments. Selecting or replaying a transcript item alone performs no operation. Save the bounded label and provenance in session history. On resume, enable the action only if the producing instance can still resolve the reference.

This fits the existing H4 image workbench and source/image drift work. Relevant entry points are [image integration](https://github.com/egao1980/cl-stack-code/blob/main/src/lisp-image.lisp), [transcripts](https://github.com/egao1980/cl-stack-code/blob/main/src/transcript.lisp), and the [H4 roadmap](https://github.com/egao1980/cl-workspace/blob/main/docs/HARNESS-PLAN.md).

## Acceptance

1. Return two objects with identical printed labels in different evaluations. Select the first from the transcript and inspect a distinguishing slot. Verify that the expression ran exactly once and that keyboard and agent selection submit the same arguments.
2. Disconnect and reconnect under the same name. The old item remains readable and reports that its value expired. Verify that selecting it cannot inspect a new object with a reused numeric ID. A legacy text-only result remains readable too.
3. Extend the workflow to a seeded Rove failure. Visit its defining form, inspect the actual input when retained, compile a hash-checked edit in the original image, rerun the registered case, then run the system's test operation in a fresh image. Change the file between selection and edit to exercise stale-source handling. For a suspended failure, change the debugger stop between selection and dispatch and verify that a stale restart cannot run.
