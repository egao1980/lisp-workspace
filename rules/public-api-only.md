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
- **Protocols above all:** never call a protocol's internal functions (`%name`, anything unexported) from a backend, adapter, application or test of another system. A backend that lives in the protocol's repository is still another system.
- **Missing interface: design issue first.** File an issue on the owning protocol that says what the caller needs and proposes the exported function, generic function, condition or variable. Rank it. Do not copy the internal code into the caller.
- **Then extend the public interface.** In the owning protocol: export, docstring, test, release. The caller moves to the export and raises its dependency floor.
- **Owners: internals have users until you check.** Before renaming or removing a symbol, internal ones too, search every dependent repository for `pkg::name` (all of the owner's repos, not only local checkouts). If a published system uses it: export it or keep an alias for one release, and file the migration on each user.
- Inside a system, its own tests may use its internals.
- Seen in existing code: file an issue on the owning repo, then migrate.
