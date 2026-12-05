@AGENTS.md

## Claude Code

- **Skills** load from `.claude/skills/` (per-skill symlinks into `skills/`, made by `scripts/link-agent-config.sh`). After adding a skill or rule, re-run `./.lisp-workspace/scripts/link-agent-config.sh` at the workspace root.
- **Rules** in `rules/*.md` load through `.claude/rules/` when a matching file is read or edited (`paths:` frontmatter).
- **Subagents:** where a skill says "fresh subagent" (e.g. **team-solve**), use the Agent tool with `general-purpose`, one new agent per step, never resumed.
