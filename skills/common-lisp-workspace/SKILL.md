---
name: common-lisp-workspace
description: >-
  Multi-repo CL workspace conventions (ASDF registry, Roswell, Rove default).
  Use when navigating this tree or before large cross-repo edits.
---

# Lisp workspace context

Router — do not duplicate AGENTS or other skills here. A workspace root may add its own `AGENTS.md`, memory and private skills (owner policy, pins, lessons); read those too when present.

| Need | Open |
|------|------|
| Always-on policy | [AGENTS.md](../../AGENTS.md) |
| New `.asd` / system | [asdf](../asdf/SKILL.md) |
| New first-party repo | [add-cl-project](../add-cl-project/SKILL.md) (`create-first-party-repo.sh`) |
| CI / publish | [cl-repository-ci](../cl-repository-ci/SKILL.md) |
| Tests | [cl-unit-testing](../cl-unit-testing/SKILL.md) |
| Errors | [cl-stack-conditions](../cl-stack-conditions/SKILL.md) |
| MCP | [cl-mcp-tooling](../cl-mcp-tooling/SKILL.md) |
| Devcontainers | [egao1980-devcontainers](../egao1980-devcontainers/SKILL.md) · [docker-devcontainers](../docker-devcontainers/SKILL.md) |

- **ASDF:** `~/.config/common-lisp/source-registry.conf.d/50-lisp-workspace-*.conf` from add-cl-project.
- **Impl:** Roswell (`ros`). Qlot = legacy migrate-away.
- **Git:** rollback with git, not recall. Owner, fork and PR policy come from the workspace root.
