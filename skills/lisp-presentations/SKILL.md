---
name: lisp-presentations
description: Design or review a Lisp tool result, transcript, inspector, or command UI whose displayed objects can supply arguments to later commands across MCP and cl-stack-code.
---

# Make displayed objects usable as command arguments

Start with a handoff a user actually performs, such as inspecting a value returned by a previous evaluation or visiting the source of a selected stack frame.

- **Name the object and its lifetime.** Decide who owns its identity and when it expires. A source definition can be looked up again in a checkout. A frame belongs to one debugger stop. A display label can be identical for two distinct objects.
- **Describe the receiving command.** Specify its argument type and the operation it performs. A frame can supply a function for a definition lookup. That conversion belongs alongside the command or its presentation translator so keyboard input, pointer selection, and an agent tool call can share it.
- **Help at the point of choice.** When the user chooses a command first, show which previous results can fill its next argument and how to complete it by keyboard. When the user chooses an object first, show applicable commands, their arguments, and concise help. Derive availability from backend capabilities and current state through the stack's logic family. Route execution through the existing permission policy.
- **Preserve meaning in the transcript.** Keep a readable rendering and the source of each answer (checkout, image, or test execution). On replay, a saved label still explains what happened. Revalidate live references before offering an action on them.
- **Try the ambiguous case.** Produce two visually identical objects, select the earlier one, and show that the receiving command acts on it. Repeat after its owner expires and verify the user can see why the action is unavailable.

For the proposed MCP result fields, harness consumers, and an end-to-end acceptance case, read [Workbench proposal](workbench.md). Historical examples are the [Zmacs buffer list](https://github.com/li-yiyang/genera-docker/blob/master/symbolics/sys.sct/zwei/buffer-editor.lisp.~12~#L339-L344) and the [debugger's frame translator](https://github.com/li-yiyang/genera-docker/blob/master/symbolics/sys.sct/debugger/presentation-defs.lisp.~67~#L107-L143).
