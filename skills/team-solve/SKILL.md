---
name: team-solve
description: >-
  Use only when necessary: work complex enough that a sealed contract and
  independent agents pay for themselves (typically a new cl-stack protocol or
  backend), when planning complex work that weaker models will implement, or
  when the user runs /team-solve. Not for small features (an export, a reader,
  an option, one function). Contract first, then fresh agents, an on-disk
  ledger, and check-feature.sh is the verdict.
---

# team-solve

Ledger method from the [memdoor team-solve steps](https://github.com/guregodevo/memdoor/tree/main/examples/workflows/team-solve/steps) (Apache-2.0). The steps in `steps/` target a cl-stack feature: CLOS protocol or backend in the owning repo, graded by that repo's ASDF test-op.

Not for Python contest problems, refactors with no failing test-op, or reviews.

## When

- **Only when necessary**: work complex enough that a sealed contract and independent agents pay for themselves (typically a new protocol or backend, or a large feature whose API is still open); or planning complex work that weaker models will implement.
- Not needed: a feature of small scope (an export, a reader, an option, one function), even with an open API detail; the lane builds it directly, tests first, then code. Also bug fixes, version bumps, docs, and features with a settled API and existing tests.

A subagent that runs team-solve is the coordinator for it. This is the one case where a worker lane spawns agents.

## Contract first

The run needs a test system that already fails for the slice. When there is none, or it does not cover the slice, write the contract before the seal:

- One contract author: a fresh agent, or you before you seal. Never the solver.
- It adds the capability-brief section (API, conditions and restarts, locked decisions), the failing Rove tests under `tests/`, and `.team-solve/task.md`.
- Before sealing, run the new cases in the live image. Evaluate each expected value independently, confirm public symbol resolution and check the actual failure for each case. Follow **cl-unit-testing** for fixture checks. A suite-level failure alone is insufficient. Correct invalid fixtures before sealing.
- It may load a throwaway prototype into the live image, only to prove every expected value is reachable. The prototype never lands in `src/` or in a commit.
- Test-shape trap: SBCL may delete a call whose result is unused, so `(signals (prin1-to-string x))` can see no condition. Write the form so the call cannot be dropped, e.g. `(signals (setf *sink* (prin1-to-string x)))` with a special `*sink*`.
- It commits the tests, the brief and `.team-solve/task.md` with its frontmatter (`system`, `test-system`, `brief`; see Contract). The seal refuses without task.md. Then the run starts at seal.

## Contract

Repo checkout with the `.asd` at its root. `.team-solve/task.md` starts with frontmatter:

```yaml
---
system: cli-protocol
test-system: cli-protocol/tests
brief: ../cl-stack/docs/capabilities/cli.md
---
```

`system` is what `asdf:test-system` runs. `test-system` must already exist. `brief` is optional and read-only. The body is the slice to implement. Locked decisions in the brief stay locked.

`tests/` is the spec. Solver and repair do not edit `tests/`, `task.md`, or the brief. They do not delete or skip assertions. Ledger files stay in `.team-solve/` and are not committed; task.md is the one committed file there.

## Coordinator

Dispatch and run seal, test, and verify. Do not plan, ideate, implement, review, or repair. Do not edit Lisp, `tests/`, `task.md`, or the brief. One exception: a run proves a sealed test impossible to pass (it contradicts the brief, the published stack or another sealed test).

- Shape-only fix (wrong call shape or helper, a typo, an input that is itself invalid; what the test expects stays the same): the coordinator may approve it.
- A change to what a test expects (an expected value, a dropped or weakened assertion): the user decides.
- Either way: its own test-only commit, disclosed in the commit and the PR, re-seal, and run test, review, repair and verify again.

Refuse to start unless `.team-solve/task.md` has `system` and `test-system`, and the checkout root has the `.asd`. Refuse if any of these already exist: `.team-solve/plan.md`, `notes.md`, `review.md`, `contract.sha256`, `test-output.log`, `test-status.txt`, `final-test-output.log`.

Seal first, from the repo root. `$CHECK` is the absolute path of `check-feature.sh` next to this file.

```bash
bash "$CHECK" --seal
```

Run id: `team-solve-YYYYMMDDHHMMSS`. Replace `{{.partition}}` in the plan prompt with that id. Nowhere else.

Each agent step is one fresh subagent (Claude Code: Agent tool, `general-purpose`; Cursor: Task, `generalPurpose`). Do not `resume`. The task text is the step `prompt` plus these lines and nothing else:

```
Repo: <absolute path of the checkout>
Ledger: <absolute path>/.team-solve
Paths in the prompt are relative to the repo root.
Workspace skills, read before editing Lisp: <workspace>/.lisp-workspace/skills/asdf/SKILL.md, cl-unit-testing/SKILL.md, cl-stack-conditions/SKILL.md, cl-repository-ci/SKILL.md
```

No hints and no earlier replies. Workers must not spawn agents. Each agent step's prompt ends with two duties: a Repo path that does not exist gets the reply MISSING REPO and nothing else; before returning, the agent disconnects any lisp-image connection it opened and makes sure that process is gone. `ideate-a` and `ideate-b` go out together, in one message, after `plan`.

`max_retries: 1` is one re-dispatch of that step when its files are missing. It is not a second repair.

## Order

| step | kind | after | done when |
| --- | --- | --- | --- |
| seal | command | — | `.team-solve/contract.sha256` exists |
| `plan` | agent | seal | `plan.md` and `notes.md` exist; `<!-- proposal-a -->` and `<!-- proposal-b -->` each occur once |
| `ideate-a`, `ideate-b` | agents, parallel | plan | proposal text sits immediately before its own marker |
| `solve` | agent | both ideators | implementation is in the repo; the solver decision is in `notes.md`; `tests/` is untouched |
| `test` | command | solve | `test-status.txt` and `test-output.log` exist. A nonzero status does not stop the run |
| `review` | agent | test | `review.md` exists |
| `repair` | agent | review | exactly one pass, including when the status is 0 |
| `verify` | command | repair | this exit status is the workflow result |

## Commands

From the repo root.

Test, and keep going:

```bash
bash "$CHECK" > .team-solve/test-output.log 2>&1
result=$?
printf '%s\n' "$result" > .team-solve/test-status.txt
cat .team-solve/test-output.log
printf 'Initial test-op exit status: %s\n' "$result"
```

Verify. Do not repair again if this fails. Report the log.

```bash
bash "$CHECK" > .team-solve/final-test-output.log 2>&1
result=$?
cat .team-solve/final-test-output.log
exit "$result"
```

A model saying done is not success. `verify` exit 0 is success. A contract hash mismatch fails the run before Lisp starts.

Ship: before removing the run's worktree, kill any Lisp image still running in it (a process whose cwd is inside the worktree), then remove it.

```bash
for p in $(pgrep -x sbcl); do
  lsof -a -p "$p" -d cwd -Fn 2>/dev/null | grep -q "^n$WORKTREE" && kill "$p"
done
```

## Checker

`bash .lisp-workspace/skills/team-solve/test-checker.sh` from the workspace root. The fixture is a one-variable system, not a stack feature.

The verdict runs `cl-repo test --system <system>` in the repo root when `cl-repo` is on PATH, so dependencies come from GHCR. Without the client it falls back to `run-test.lisp` under `ros +Q` (no Quicklisp; `-Q` turns it on). `TEAM_SOLVE_RUNNER=lisp` forces the fallback; the self-test passes with either runner.

Verdict on another Lisp: `CL_REPOSITORY_LISP=<impl> bash "$CHECK"` (e.g. `ccl-bin/1.14`). `cl-repo test` reads that variable; the `ros +Q` fallback does not, so it needs the cl-repo runner.
