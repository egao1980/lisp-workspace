---
description: Keep complexity out - say no, factor app code late, name intermediate values, test real pieces, measure before optimising
# Claude Code
paths:
  - "**/*.lisp"
  - "**/*.asd"
# Cursor
globs: "**/*.{lisp,asd}"
alwaysApply: false
---

# Simplicity

Complexity is the main cost in a multi-repo stack: each extra layer is read, loaded and kept working by everyone after you. Source: [The Grug Brained Developer](https://grugbrain.dev/). Review checklist: skill **simplicity-review**.

## Saying no, 80/20

- A feature, option, abstraction or dependency nobody asked for is not added.
- End-product apps: when the full request is costly, ship the part that covers most real uses first and write the rest down as an issue.
- A core component with a well-known specification (a protocol, a format, a standard) is implemented to the specification, not to 80/20.
- An extra keyword argument, special variable or configuration knob has a named caller who needs it today.

## Factoring and abstraction

- Core components whose structure is known (a protocol and its backends, a spec'd format) are split up front: a late split across repos is expensive.
- Application code, and structure that is still unknown: split code (new package, ASDF system, generic function, protocol) only at a cut point, a narrow interface that hides real complexity behind it.
- Outside that known structure, a new abstraction, macro, DSL or system split has a second real user. Name both callers; one caller plus "later" is not enough.
- Macros are cheap in Lisp: one is fine for a real repeated pattern or binding form, not for a one-off. Prefer a function when it does the same job with no loss.
- A generic function has more than one method in sight, or a documented extension point a caller will specialise.
- Wrappers that only rename or forward another call are not added.
- When the structure is unknown, keep the code where it is and leave the cut for later; a late split is cheaper than a wrong one.

## Repetition and DRY

- A repeated usage pattern is extracted (function or macro) into the protocol that owns the thing being used, exported and tested there, not into a private helper in each consumer. Own stack first and "no private mini-implementations" stand.
- The extracted form is simpler to read at the call site than the copies. One that needs flags or keyword switches to cover the differences is not.
- Name the copies (files and functions) when you extract; forms that only look alike are not a pattern.

## Locality of behaviour

- What a unit does is readable in one place: the definition, its methods and its conditions sit in the same file where practical.
- No action at a distance through special variables, `:around` methods or hooks when a plain argument or call would do.
- A reader should not need to open more than one or two files to follow one behaviour.

## Expression complexity

- A condition or computation with more than two or three parts gets named intermediate values (`let` / `let*` bindings) instead of one nested expression.
- Deep nesting of `let*`, `cond`, `loop` or `destructuring-bind` is split into named steps or small named functions.
- Each binding name says what the value means, so it is useful in the debugger and the inspector.

## Closures and higher-order code

- Use lambdas for mapping, filtering, sorting keys and small callbacks.
- No chains of callbacks or closures returning closures when a named function or a straight sequence of calls would do.
- A closure that captures mutable state is named and documented, or turned into a small object.

## Tests

- A bug fix starts with a Rove test that fails on the bug, then the fix.
- Most tests exercise real pieces together (the real backend, the real file, the real socket on localhost) through the public interface.
- Mocks and stub methods are rare and need a reason (slow, paid or hardware-bound dependency).
- Keep a small curated set of end-to-end tests over the main user paths; do not let it grow into a slow suite nobody runs.
- Unit tests that only pin internal structure are trimmed once integration tests cover the behaviour.

## Refactoring

- Refactor in small steps; the system loads and its tests pass after each commit.
- A large refactor is split into a series of PRs, each one shippable alone.
- A refactor that adds abstraction to "clean up" passes the second-user test above first.

## Chesterton's fence

- Before deleting or rewriting code, find out why it exists: `git log -L` / `git blame`, the linked issue, callers via `source-find-references`.
- Pin its current behaviour with a test before changing it, unless a test already covers it.
- Odd code with a reason gets a one-line comment naming the reason.

## Logging

- Log the major branches of a request or job: start, choice taken, failure with its condition.
- Carry one request or job id through every process and log line that handles it.
- Log levels change at run time without a rebuild or restart.
- Library code logs through the system's logging interface; no stray `format t` or `print`.
- Log wherever it helps follow a run, through `log-protocol` (`stack-log:info` … `stack-log:with-context`; brief: cl-stack `docs/capabilities/logging.md`).
- Emit telemetry through `telemetry-protocol` (`stack-telemetry:with-span`, `record`; brief: cl-stack `docs/capabilities/telemetry.md`). Put `current-trace-id` and `current-span-id` into `stack-log:with-context` to tie logs to traces.

## Concurrency

- Start with the simplest model: no shared state, one thread per independent job, a queue between stages.
- Shared mutable state goes through tested stack primitives (locks, atomics, queues), never ad hoc flags.
- Handlers and restarts are per thread: each worker sets up its own, and the code says where a worker's conditions end up.

## Optimising

- No optimisation without a measured profile (`sb-sprof`, timing on real input) that shows the hot spot. Quote the numbers in the PR.
- Count network round trips, process starts, system load time and allocation, not only CPU.
- `(declare (optimize speed))` and type declarations for speed go only where the profile points.

## API design

- Design the interface from the calling code: write the caller first.
- The common case is one call with few required arguments and sensible defaults.
- Complex cases get a lower layer (more keywords, a generic function to specialise, restarts) under the simple one, not more switches on it.
- Errors are conditions with restarts the caller can use; do not make the simple case handle a status value.

## Fads

- A new tool, pattern or dependency needs a named problem it solves here that the current stack does not.
- An idea "from another language" is adopted only when it fits Lisp's own means (conditions, CLOS, macros, the live image).
- Say so when something is too complicated to follow; that is a finding, not a weakness.

## Owner rulings

Settled by the owner (2026-12-25):

- Early factoring: right for core components with known structure; "wait for a cut point" is for application code and unknown structure (Factoring above).
- 80/20: applies to end-product apps; a core component with a well-known specification follows the specification (Saying no above).
- Rules as code: the logic family is for rules that need it (declarative, complex, spec-driven); small checks stay plain code. Goal: a logic engine fast enough to use directly (`rules/rules-and-logic.md`).
- Tests before code: sealed contract tests in team-solve stay as they are. Team-solve itself runs only when necessary (`skills/team-solve/SKILL.md`).
- Logging and telemetry: wherever appropriate, through the stack protocols (Logging above).
- Reuse vs repetition: macros are cheap in Lisp; a repeated usage pattern is extracted into its owning protocol, not repeated or kept as a private helper (Repetition above, `AGENTS.md` Own stack first).
- Parsers: the workspace has no preferred parsing technique; each backend chooses (hand-written recursive descent, a generator, a library) as fits it. Own stack first still means a consumer uses the stack's parser for a format the stack already covers; that is about reuse, not technique.
