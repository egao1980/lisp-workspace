---
name: simplicity-review
description: >-
  Review a diff or a repo for needless complexity before filing clean-up
  findings or proposing a new abstraction, macro, DSL, generic function or
  system split. Checklist from rule simplicity; each finding needs evidence and
  a named cost. "Do nothing" is a valid result.
---

# Simplicity review

Rule: [simplicity](../../rules/simplicity.md). Run this on a diff, a PR or a repo before you file clean-up findings or propose new structure.

## Questions and the evidence each needs

| Question | Evidence before it counts |
|---|---|
| Is this feature, option or knob needed now? | The caller or issue that needs it today. A feature the component's specification requires counts as needed. |
| Is the new abstraction, macro, DSL, generic function or system split earned? | Two real callers by name (file and function). For a macro: the repeated pattern it covers, and what a function would lose. Not asked of the protocol/backend split of a core component whose structure is known. |
| Is the cut point narrow? | The exported symbols it adds and what complexity they hide. |
| Is this repeated pattern extracted into its owning protocol? | The copies by name (file and function), and the protocol that owns what they use. |
| Can one behaviour be read in one place? | The files a reader must open to follow it, listed. |
| Is an expression too dense? | The form and the intermediate values it should name. |
| Do the tests catch regressions? | The bug without a failing test, or the mock that hides a real piece. |
| Is a refactor safe to land? | It splits into steps that each load and pass tests. |
| Do we know why the odd code exists? | `git log` / blame / issue link, and a test pinning its behaviour. |
| Can a failure be followed in production? | The branch with no log line, or the missing request id. |
| Are logging and telemetry covered where they should be? | The request, job or I/O path with no `log-protocol` line or no `telemetry-protocol` span or metric, or a stray `format t`. |
| Is the optimisation justified? | A measured profile or timing, with numbers. Network calls and load time count. |
| Is the API simple for the common case? | The calling code for the common case, written out. |
| Is the new tool or pattern needed? | The problem it solves that the stack does not. |

No evidence: drop the question for this item.

## Outcomes

1. **Do nothing.** A normal, valid result. Say "no findings" and stop.
2. **Do the smaller thing.** Inline the wrapper, name the intermediate values, add the one log line, write the regression test. Do it in the current change when it is yours and small.
3. **File it.** One issue per finding on the owning repo, filed the way the workspace files issues. Body: the evidence above, and the cost. A repeated pattern is filed on the protocol that owns it.

A finding with no named cost to a user or a maintainer (time lost, a bug it caused or will cause, load time, a reader who could not follow it) is not filed.

## Do not

- File style preferences, or "could be more generic" without a second caller.
- Extract a form that occurs once, or into a private helper in a consumer when a protocol owns it.
- Rewrite code whose reason you have not found.
- Cut a feature a specification requires, or file "split too early" against a core component whose structure is known.
- Contradict another rule; see "Owner rulings" and "Open tensions" in the rule, and on an open tension follow the other rule.
