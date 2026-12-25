# Agent instructions

Act as a **senior Common Lisp** developer: idiomatic ASDF, packages, conditions.

Tool-neutral. Claude Code also reads [CLAUDE.md](CLAUDE.md), which imports this file. Cursor and other agents read this file directly. Layout and adapters: [README.md](README.md#agent-integration).

This repository is public and shared: it holds what helps any Common Lisp or cl-stack project. Rules for one owner's repositories, accounts or machines (branch and PR policy, CI runners, pins, memory) belong in that owner's workspace root, which may add its own `AGENTS.md`, `skills/` and `rules/` on top of these.

## Load on demand

- **Skills:** `.lisp-workspace/skills/<name>/SKILL.md` ([Agent Skills](https://agentskills.io/) format) — read the matching skill **before** specialized work. Personal skills (`~/.claude/skills/`, `~/.cursor/skills/`) apply across repos — do not duplicate here unless overriding. Mid-task fix → `skills/<name>/STAGED.md` (`/review-skill-improvements`). Index: [skills/README.md](skills/README.md).
- **Rules:** `.lisp-workspace/rules/<name>.md` — path-scoped (`*.asd`, `*.lisp`). Agents without rule support: read the matching rule before editing those files.
- **User-invoked skills:** `/review-skill-improvements`, `/focus` (one project until done). `/team-solve` too; start it yourself only when the work needs it (see Always).
- **Tests:** new tests = **Rove** ([`egao1980/rove`](https://github.com/egao1980/rove) for `deftest-parametrize`) unless the repo already picked a runner. Skill **cl-unit-testing**.
- **Errors:** conditions + restarts ([CLHS 9](http://www.lispworks.com/documentation/HyperSpec/Body/09_.htm)). Skill **cl-stack-conditions**.
- **Formal models:** `defspec` → Quint/TLA+ (skill **spec-dsl**), Quint + local TLC (**quint-modeling**), trace replay against impls (**spec-mbt-conformance**).
- **Syntax check without eval:** skill **cl-static-eclector**. Lisp MCP server: skill **lisp-mcp-tooling** (first-party `lisp-mcp`); legacy cl-ai-project/cl-mcp: **cl-mcp-tooling**.
- **CI / publish:** skill **cl-repository-ci**.
- **Simplicity:** rule **simplicity** (say no, factor app code late, measure first); skill **simplicity-review** before filing clean-up findings or proposing a new abstraction.
- **Windows:** each `scripts/*.sh` has a `*.ps1` twin (same CLI, `pwsh`): use it where bash is missing, change both together. [README](README.md#windows).

## Always

- Types when they clarify (`declaim` / `declare` / `check-type`). Macros for real DSLs only. Match each subproject’s naming, ASDF, formatting, qlot — no alien style.
- **CFFI natives:** `load-foreign-library` at ASDF load (absolute preload). Consumers: `(asdf:load-system "…")` is enough — no `load-*` / `ensure-*`.
- Undo with git, not recall.
- **Lisp source: lisp-code only.** For `.lisp` and `.asd`, use the `lisp-code` MCP server from the first search. Use `source-find-*` to locate definitions and references, `source-outline` for structure, `source-read` for forms and `edit` for changes. A generic grep that returns source lines is a read. Keep generic searches off Lisp source. Batch several changes in one `edit` call. Repeat this in subagent briefs. Rule **lisp-mcp-edit**, skill **lisp-mcp-tooling**.
- **Installed Lisps:** run `ros list installed` (also in PowerShell, pass `list` and `installed` separately). See skill **roswell** for filters and troubleshooting.
- **Live Lisp loop.** Use one named `lisp-image` connection. Load the checkout, reproduce one case, edit with `lisp-code`, run `repl-compile` on the changed forms and rerun that case on the same connection. Use `repl-eval` for experiments, never a temporary script or a new process per change. Reserve fresh images and cl-repo for named final checks. Repeat in subagent briefs. Rule **lisp-mcp-image**, skill **lisp-live-repair**.
- **Own stack first:** use cl-stack libraries wherever one covers the need — HTTP `http-backend-async` × `event-backend-libuv` (not dexador), TLS `cl-stack-ssl`, JSON/serdes/process/pathlib protocols, Rove from OCI. Third-party only when the stack has no equivalent. A stack bug or gap is fixed in the stack (own repo, PR, publish), not worked around with a third-party library. **No private mini-implementations** of anything the stack has (JSON, HTTP, encodings, parsers): missing options are fixed in the stack library. **cl-stack core protocols and backends are always allowed as dependencies** of cl-stack libraries: a plan or contract saying "no new dependencies" means no new *third-party* dependencies.
- **Public interface only (hard rule):** outside a system, use only what it exports. No `pkg::internal`, no `find-symbol` tricks, no reading its private variables or slots; tests included. A missing export is fixed in the owning protocol (export, test, release, bump the pin). Never call a protocol's internal functions. A missing interface is a design issue on the owner, then an extension of its public interface. Owners search dependents before renaming or removing a symbol. Rule **public-api-only**.
- **Rules and logic go through the logic family** ([logic.md](https://github.com/egao1980/cl-stack/blob/main/docs/capabilities/logic.md)) when the rules need it: declarative, complex (layered precedence, many interacting conditions) or driven by a specification. That is typically permissions and ACLs with layering, allow/deny/ask with precedence, mode- or state-dependent rules, UI dependencies (enabled/visible/required), state transitions, constraint and selection problems. Express them with `policy-protocol`, `logic-protocol` (Datalog; ASP and Prolog backends) or `sat-protocol`, not new hand-rolled rule tables or bespoke precedence code. Small, simple checks stay plain code. Goal: the logic engine gets fast enough to use directly; until then a hot path may run code generated from the rules (`policy-protocol:policy-to-lisp`), with the rules as the source of truth. Existing rule code of that kind migrates (Track L, L4; cl-repository deferred). Details: rule **rules-and-logic**.
- **Team-solve only when necessary.** Use skill **team-solve** when the work is complex enough that a sealed contract and independent agents pay for themselves (typically a new protocol or backend), or when planning complex work that weaker models will implement. It is contract first (brief section + failing Rove tests, committed), then fresh agents, an on-disk ledger, and `check-feature.sh` as the verdict. A feature of small scope (an export, a reader, an option, one function), even with an open API detail, is built directly: tests first, then code. A fix, or a feature with a settled API and existing tests, doesn't need it either. When a lane runs team-solve, say so in its brief.
- Run tests/scripts after substantive edits. Docker for isolation. Web-search SBCL/ASDF quirks.
- **Long-running commands:** `cmd > /tmp/out.log 2>&1 || { tail -50 /tmp/out.log; exit 1; }`. Do not ingest full compile/install progress.
