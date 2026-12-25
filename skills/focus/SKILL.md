---
name: focus
description: >-
  Use when the user asks to focus on one workspace project until done,
  plan work by repository for one lane, or fix blocking dependencies
  and return. Examples include "$focus plan <repo>", "$focus <repo>",
  "$focus resume" and "$focus plan all". Applies to a multi-repo cl-stack
  workspace with a shared issue queue. Ordinary queue picks still use the
  workspace's normal workflow.
---

# Focus on one project

Keep one lane on one project until its scoped work is shipped or only verified blockers remain. Choose the next issue by reading the project, even when another repo has a higher-scoring item. The user's explicit focus request selects the work. Keep the shared project as the only source of queue state.

## Invocation

- `$focus plan <repo>` gives a read-only plan for that repository. Resolve aliases (a short name for a repo) against the workspace and GitHub. A project defaults to one repository. Include multiple repos as a project only when the user groups them.
- `$focus plan all` groups open issues by owner repo across tracks. Show the suggested order of projects, total and eligible counts, exclusions, and dependencies. Expand the first project into ordered groups of issue links with a testable result per group. Show a compact map of the remaining projects. Count each issue once, including cross-project blockers in their own repo.
- `$focus <repo>` executes that project's plan. A named list runs serially in the user's order. `$focus all` runs the agreed project order, one project to completion at a time. Never expand a single-project request into an all-project run.
- `$focus resume` reconstructs the last authorized focus, mode and return path from the conversation and live GitHub state. If only a plan was requested, stay read-only. With no identifiable target or execution request, give a read-only project recommendation.
- Focus is one lane: one project, one claim at a time, no parallel lanes. A team-solve run (fresh agents per step), when the work needs one, is allowed inside it; it works the claimed item and returns to the same project.

## Read the issues

1. Work from the workspace root. Read the current workspace instructions and the relevant project instructions. Use the workspace's command wrapper for every shell command, when it has one. Read the workspace's queue skill (issue-triage, when the workspace has one) before using queue commands. Use it for bookkeeping. Focus supplies the selection order.
2. For planning, use read-only listings and queries. No sweep, claims, comments, edits or score changes. For execution, perform the workspace's required session-start checks. Preserve other agents' claims and existing worktrees.
3. Get all open issues and PRs for the selected repository, including unranked issues, using paginated GitHub reads. For portfolio planning, enumerate project items across tracks and reconcile the selected repo against its open issues. Inspect issue bodies, comments, dependencies, parent and child issues, linked PRs and recent releases directly. Check any open PR’s current diff and whether its linked issue is still open. Read the full discussion before acting. A title, score or old blocker comment alone is insufficient. Confirm pagination, deduplicate by URL and flag any coverage gaps.
4. Keep the deferrals the workspace owner has recorded until the user changes them. Use the queue rationale and issue evidence. Other low-priority issues remain eligible. Separate claimed work, external contributions, tracking epics and pending decisions from executable issues. Check whether a PR already covers an issue. Avoid duplicate fixes.
5. Freeze the initial scope in the conversation. Include blockers, regressions introduced by this work and newly discovered prerequisites. File and triage unrelated findings under the workspace rules and leave them for a later pass. Do not maintain a second queue, commit a work list or change global priorities for focus.

## Build the order

Start with the user's named repo. For an unspecified portfolio order, prefer projects that restore reliable testing, prevent incorrect results or unblock several other projects. Explain concrete reasons. Use priority as a tie-breaker among otherwise comparable groups.

Inside a project, group issues by the behavior to verify, shared failing fixtures, and code that must change together. Put prerequisites first. Restore the ability to run trustworthy tests early. Separate similar symptoms when evidence points to different causes. Include lower-priority fixes, features and follow-ups in scope. For each group give issue links, the smallest useful reproduction, the expected result, and any specific dependency to check. Keep a plan in the conversation and refresh it after each landed change.

## Work and return

1. Re-read the next issue and verify its current status. Claim and confirm that specific item before implementation. Work one claim at a time. Follow the workspace's live Lisp, test, branch, PR, CI, release, demo and upstream rules. Reproduce a bug, add a failing regression, fix it and rerun the focused and relevant broader tests. Bundle fixes for the same repo in one PR with one version bump and one publish: claim, fix and test the issues one at a time locally, one commit per issue on the same branch, then push and land once, with one "Fixes #N." sentence per issue. Open a second PR only when a change must be released before the next can be tested (a dependency release, a new feature, a demo on the demos repo).
2. A hard blocker is a missing capability or broken behavior without which the current acceptance test cannot pass. Check the installed and pinned versions, current releases, public API, open PRs and a minimal reproducer. A shared topic, convenience refactor, stale workaround or unverified comment is insufficient. If the needed release exists, consume it in the current repo and stay there.
3. For a confirmed owned dependency, remember the parent issue URL, failing check, needed behavior and exact return step in the conversation. Record the verified reason on the blocked item and release it per workspace rules. Reuse the dependency issue or file and triage a minimal one. Claim it, ship only the required fix and verify the released version. Leave unrelated work in the dependency repo alone.
4. For nested blockers, return in reverse order. Reclaim the parent, update its pin if needed and rerun the original failing check immediately. Finish the parent before taking another issue. If the same issue appears twice on the return path, identify the cycle and isolate a minimal independently testable prerequisite. If none exists, explain the specific decision needed.
5. For an external dependency, unavailable evidence, another owner's claim or a genuine approval requirement, follow the applicable rules. Record what was verified and the condition for resuming. Release blocked work and continue the next independent group in the original project when permitted. Do not turn an external wait into an unrelated project switch.
6. After each fix, verify related issues independently before treating them as resolved. Stay with the project through all eligible groups. Honor the user's scope and explicit stop requests.

## Completion and handoff

Reconcile the initial issues against current GitHub issues, PRs, CI, releases and claims. Check for missed or newly unblocked items. Report shipped and verified work, remaining blockers with evidence and resume conditions, deferred work, and queue claims, releases, filings and closures. Distinguish a finished project from one with only blocked work left. If interrupted, leave a short chat checkpoint with the active project, current issue, parent chain, next test, and any open PR. Resume at that test.

## Examples of decisions

- If a bundle test needs a public SSL library path, verify the provider's released exports first. If missing, fix only that export in the owning project and immediately return to the bundle test.
- If a package pin depends on an upstream parser, test the exact syntax with the supported parser. Keep a verified external block separate from other resolver work.
- A first-run version conflict and an incompatible cached build need distinct regressions even when both surface during compilation.
