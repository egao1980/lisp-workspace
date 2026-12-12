---
description: Use only the exported interface of protocols and libraries; never pkg::internal
# Claude Code
paths:
  - "**/*.lisp"
  - "**/*.asd"
# Cursor
globs: "**/*.{lisp,asd}"
alwaysApply: false
---

# Public interface only

Hard rule. Code outside a system uses only what that system exports.

- No `pkg::symbol` and no `(find-symbol "X" :pkg)` to reach an unexported function, variable, class, slot or accessor of another system. Tests included.
- No dependence on a system's private data layout (internal hash tables, registry variables, struct slots).
- Something you need is not exported: fix the owning protocol. Add the exported function or GF, document it, test it, release it, then bump the pin. Until it ships, the dependent change waits or is marked pending.
- Inside a system, its own tests may use its internals.
- Seen in existing code: file an issue on the owning repo, then migrate.
