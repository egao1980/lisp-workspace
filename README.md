# Lisp workspace housekeeping

Scripts and docs for this **multi-repo Common Lisp** tree live under **`.lisp-workspace/`** so the visible root stays mostly project checkouts. It is used as a submodule of a workspace root: a private repository that tracks the owner's own config and runs the link script from its bootstrap.

**Agent config** is tool-neutral and lives here: [AGENTS.md](AGENTS.md) (all agents), [CLAUDE.md](CLAUDE.md) (imports AGENTS.md + Claude Code notes), [skills/](skills/), [rules/](rules/). Claude Code is the primary agent; Cursor works from the same files. At the **workspace root** (parent of `.lisp-workspace/`), bootstrap links them in:

```bash
./.lisp-workspace/scripts/link-agent-config.sh   # or the workspace root's own bootstrap script
```

**This directory is its own Git repository.** Work here with `git add` / `git commit` so housekeeping stays separate from sibling checkouts (`cl-repository/`, `grpc/`, …). Default branch is **`main`**. Remote: **[egao1980/lisp-workspace](https://github.com/egao1980/lisp-workspace)** (public).

Flat checkout of interdependent projects (e.g. `cl-repository/`, `grpc/`, sibling libs). Prefer **Roswell** (`ros`), **qlot** per repo, and **ASDF** for systems — not global Quicklisp as the only story.

**`features/`** — checkout of [egao1980/features](https://github.com/egao1980/features) (Dev Container **Features** for Common Lisp: Roswell, Lem). Not an ASDF library; safe to ignore Lisp system discovery under that tree for coding tasks.

**lisp-mcp** — first-party MCP server for Lisp ([egao1980/lisp-mcp](https://github.com/egao1980/lisp-mcp), skill **lisp-mcp-tooling**). **cl-mcp** — [cl-ai-project/cl-mcp](https://github.com/cl-ai-project/cl-mcp), the legacy alternative, is not part of the workspace by default. Bootstrap if needed: [docs/cl-mcp.md](docs/cl-mcp.md), skill **cl-mcp-tooling**.

## Add a project from GitHub

Use [`.lisp-workspace/scripts/add-cl-project.sh`](scripts/add-cl-project.sh):

- **Third-party upstream** (`qitab/cl-protobufs`): the script **runs `gh repo fork`**, verifies the fork, clones, sets **`upstream`**, writes ASDF config. You need **`gh auth`**.
  ```bash
  gh auth status
  ./.lisp-workspace/scripts/add-cl-project.sh qitab/cl-protobufs
  ```
  Clones `https://github.com/egao1980/<repo>.git` into the workspace root; snippet under `~/.config/common-lisp/source-registry.conf.d/`. Use **`--no-fork`** to skip the fork step if the repo already exists.
- **Already under `egao1980`**: `./.lisp-workspace/scripts/add-cl-project.sh egao1980/myproject` clones without forking.
- Options: `--qlot`, `--quicklisp`, `--no-fork`, `--upstream URL`, `--workspace PATH`. See `./.lisp-workspace/scripts/add-cl-project.sh --help`.

Remove wiring (optional delete tree with `--purge`):

```bash
./.lisp-workspace/scripts/remove-cl-project.sh [--quicklisp] [--purge] <project-name>
```

## What belongs here

This repository is public and shared. It holds what helps any Common Lisp or cl-stack project: agent instructions, skills, rules, launchers and the plugin.

What applies to one owner only stays out: branch and PR policy, CI runners, pins, memory notes, lessons, private project names. Keep those in your workspace root. The link script picks up a root's own `skills/` and `rules/` next to the shared ones (see [Agent integration](#agent-integration)).

## Docs (this folder)

| File | Role |
|------|------|
| [AGENTS.md](AGENTS.md) | Expectations for AI/human contributors (all agents) |
| [CLAUDE.md](CLAUDE.md) | Claude Code entry point: `@AGENTS.md` + Claude notes |
| [skills/](skills/) | Project skills ([Agent Skills](https://agentskills.io/) `SKILL.md` per folder) |
| [rules/](rules/) | Path-scoped rules (`paths:` for Claude Code, `globs:` for Cursor) |
| [skills/README.md](skills/README.md) | Skill index + **staging mechanism** for iterative improvement |
| [docs/cl-mcp.md](docs/cl-mcp.md) | cl-ai-project/cl-mcp bootstrap and MCP notes |

## Claude Code plugin

This repo is also a Claude Code plugin marketplace, `cl-stack`, with one plugin, `lisp-workspace`. Use it in any Common Lisp project, with no submodule:

```text
/plugin marketplace add egao1980/lisp-workspace
/plugin install lisp-workspace@cl-stack
```

Or pre-configure a project's `.claude/settings.json`, so collaborators are offered the plugin when they trust the folder:

```json
{
  "extraKnownMarketplaces": {
    "cl-stack": { "source": { "source": "github", "repo": "egao1980/lisp-workspace" } }
  },
  "enabledPlugins": { "lisp-workspace@cl-stack": true }
}
```

| Piece | From |
|---|---|
| Skills (`lisp-workspace:asdf`, `lisp-workspace:cl-unit-testing`, …) | [`skills/`](skills/) |
| MCP servers `lisp-code` (`--tools code`) and `lisp-image` (`--tools image`) | [`scripts/lisp-mcp.sh`](scripts/lisp-mcp.sh), rooted at the project (`$CLAUDE_PROJECT_DIR`) |
| Conventions and rules as session context | SessionStart hook [`scripts/plugin-session-start.sh`](scripts/plugin-session-start.sh): prints [`plugin/context.md`](plugin/context.md), [`rules/`](rules/) and the lisp-mcp ToolSearch hint ([`scripts/lisp-mcp-session-hint.sh`](scripts/lisp-mcp-session-hint.sh)) |

- **Why a hook.** Plugins load no `CLAUDE.md` and no path-scoped rules, so the hook prints them.
- **Toolchain checks.** It reports a missing Roswell or cl-repo client. When both are present, it starts the lisp-mcp executable build in the background, so the first MCP start is fast.
- **No double loading.** In a project that has `.lisp-workspace/` (cl-workspace), the hook prints nothing, because `CLAUDE.md` already loads `AGENTS.md`. Don't enable the plugin there as well, or the lisp-mcp servers run twice.

Prerequisites: [Roswell](https://roswell.github.io/) with SBCL, and the cl-repo client ([`install.sh`](https://github.com/egao1980/cl-repository#quick-start) from cl-repository). Check the plugin with `claude plugin validate .`. The manifest sets no `version`, so installs follow the latest commit on `main`.

Example project: [egao1980/cl-stack-sample](https://github.com/egao1980/cl-stack-sample).

## cl-stack-code harness

[`cl-stack-code`](https://github.com/egao1980/cl-stack-code) is the cl-stack coding agent: a terminal session, or headless `-p` runs. [`scripts/cl-stack-code.sh`](scripts/cl-stack-code.sh) installs the published package from GHCR and runs it as a fast-start executable. It works like `lisp-mcp.sh`.

### Install

You need [Roswell](https://roswell.github.io/) with SBCL and the cl-repo client ([`install.sh`](https://github.com/egao1980/cl-repository#quick-start)). Then get the launcher in one of three ways:

- **Submodule** (cl-workspace): `.lisp-workspace/scripts/cl-stack-code.sh`.
- **Plugin**: the `cl-stack` marketplace is a clone of this repo, so the launcher is at `~/.claude/plugins/marketplaces/cl-stack/scripts/cl-stack-code.sh`.
- **Direct download**: a copy of the script on its own fetches [`scripts/launcher-lock.sh`](scripts/launcher-lock.sh) and its build driver ([`scripts/cl-stack-code-launch.lisp`](scripts/cl-stack-code-launch.lisp)) on first build.

  ```bash
  mkdir -p ~/.local/bin
  curl -fsSL https://raw.githubusercontent.com/egao1980/lisp-workspace/main/scripts/cl-stack-code.sh \
    -o ~/.local/bin/cl-stack-code && chmod +x ~/.local/bin/cl-stack-code
  ```

A symlink to the launcher works as well (`ln -s …/scripts/cl-stack-code.sh ~/.local/bin/cl-stack-code`).

### Build

```bash
cl-stack-code.sh --build    # install from ghcr.io, dump ~/.cache/cl-stack-code/cl-stack-code-<version>-<lisp>
cl-stack-code.sh --which    # print the executable path; builds it first when missing
cl-stack-code.sh --prune    # delete the executables of other versions and Lisps, and systems nobody uses
```

- **When it builds.** The first run builds the executable, which takes about two minutes. `bootstrap.sh` builds it ahead of time. After that, a start takes well under a second.
- **Pinned version.** The launcher pins the cl-stack-code version in one place, `VERSION` in the script. Override it with `CL_STACK_CODE_VERSION`.
- **Rebuilds.** The executable's name carries the version and the Roswell Lisp, so a new pin or a new SBCL builds a new executable. The old ones stay, since an editor's configuration may name one; `--prune` deletes them (about 110 MB each). Each version installs its systems into its own `~/.cache/cl-stack-code/systems-<version>/` (about 200 MB), so nothing older is mixed in; `--prune` deletes the trees no executable was built from. An executable with other in-process providers is kept. It also rebuilds when a native library it reopens at startup is gone, for example libuv or libcrypto after a cl-repo client upgrade.
- **Self-heal.** A stamp beside the executable (`<executable>.stamp`) records the Lisp, OS release, arch and cl-repo client it last started under. When one of them changes, the launcher runs `--version` once (20 s timeout). An executable that no longer starts, such as an SBCL 2.4.11 build after the macOS 27.2 update, or a truncated file, is rebuilt once, with one line on stderr. `lisp-mcp.sh` does the same. `scripts/test-launcher-rebuild.sh` tests both launchers under a temporary HOME.
- **Output.** Build output goes to stderr. The executable prints no banner.

### CLI

```bash
cl-stack-code.sh                                   # interactive terminal session
cl-stack-code.sh -p "fix the failing test" --permission-mode acceptEdits \
  --allowed-tools 'bash(cl-repo test *) bash(program:cl-repo)'
cl-stack-code.sh --help
```

Arguments pass straight through. See the [cl-stack-code README](https://github.com/egao1980/cl-stack-code#readme) for output formats, sessions (`-c`, `-r`), permission rules and settings files (`.cl-stack-code/settings.json`).

**Shell rules.** A `bash` call is allowed only when every resource it touches is allowed. Each simple command has two resources: `bash:<words>` and `program:<argv0>`. So allowing `cl-repo test` takes two rules: `bash(cl-repo test *)` and `bash(program:cl-repo)`.

### Models

`--model provider` or `--model provider:model`. The default is `anthropic`.

| Provider | Key | Endpoint | Model |
|---|---|---|---|
| `anthropic` | `ANTHROPIC_API_KEY` (or `ANTHROPIC_AUTH_TOKEN`) | `ANTHROPIC_BASE_URL` (default api.anthropic.com) | `ANTHROPIC_MODEL` |
| `openai` (any OpenAI-compatible server) | `OPENAI_API_KEY` (or `LM_API_TOKEN`) | `OPENAI_BASE_URL` (default api.openai.com/v1) | `OPENAI_MODEL` |

```bash
# a local OpenAI-compatible server (LM Studio, llama.cpp, vLLM, Unsloth Studio, …)
export OPENAI_BASE_URL=http://localhost:1234/v1 OPENAI_API_KEY=… OPENAI_MODEL=qwen/qwen3-coder
cl-stack-code.sh --model openai -p "…"
```

`--model provider:model` splits at the first colon. For a model id that has a colon in it (`org/model:quant`), set `OPENAI_MODEL` and pass `--model openai`. Sampling parameters go in `--model-param KEY=VALUE` or in the `modelParams` settings object.

### Editors (ACP)

`cl-stack-code.sh --acp` serves the [Agent Client Protocol](https://agentclientprotocol.com) on stdin and stdout, the way editors start an agent. File reads and writes go through the editor's buffers, `bash` runs in the editor's terminal, and approvals are the editor's permission prompts. Build the executable first (`--build`): the editor waits for the `initialize` reply, which a built executable sends in about a second.

#### Zed

[`editors/zed/`](editors/zed/) has the `agent_servers` entry ([`agent_servers.json`](editors/zed/agent_servers.json)) and the setup steps ([README](editors/zed/README.md)). In short:

```json
"agent_servers": {
  "cl-stack-code": {
    "type": "custom",
    "command": "/ABSOLUTE/PATH/TO/lisp-workspace/scripts/cl-stack-code.sh",
    "args": ["--acp", "--model", "openai"],
    "env": {
      "OPENAI_BASE_URL": "http://localhost:8888/v1",
      "OPENAI_MODEL": "unsloth/Qwen3.8-Flash-Next-GGUF",
      "OPENAI_TIMEOUT": "600",
      "OPENAI_STREAM_IDLE_TIMEOUT": "300",
      "PATH": "/HOME/.local/bin:/HOME/.roswell/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    }
  }
}
```

- `PATH` must contain `cl-repo` and `ros`: with `lispImage: spawn` the session's Lisp image starts through `cl-repo run`.
- The key is not in the settings. Export `OPENAI_API_KEY` (or `ANTHROPIC_API_KEY`) and start Zed from that shell, so the agent inherits it.
- Open the project folder in Zed. cl-stack-code takes Zed's project root as its working directory, with that project's `AGENTS.md`, settings, skills and rules.

## Agent integration

Shared source here, generated adapters at the workspace root. [`scripts/link-agent-config.sh`](scripts/link-agent-config.sh) writes symlinks there (all gitignored there):

| Source | Claude Code | Cursor |
|---|---|---|
| `AGENTS.md` (here) | via `CLAUDE.md` → `@AGENTS.md` | root `AGENTS.md` symlink, unless the root tracks its own |
| `skills/<name>/` (here, and the root's own `skills/`) | `.claude/skills/<name>` (per skill) | `.cursor/skills/<name>` (per skill) |
| `rules/<name>.md` (here, and the root's own `rules/`) | `.claude/rules/<name>.md` | `.cursor/rules/<name>.mdc` |

**Root overlay.** A workspace root may track its own `AGENTS.md`, `skills/` and `rules/` for what applies only to its owner. The script leaves a real root `AGENTS.md` alone and links the root's skills and rules after the shared ones, so a root entry with the same name wins. A root `AGENTS.md` should point at `.lisp-workspace/AGENTS.md`, and the root `CLAUDE.md` should import both (`@.lisp-workspace/CLAUDE.md`, then `@AGENTS.md`). A root `mcp/<name>.mcp.json` with the name of a shared one (`claude.shared.mcp.json`, …) is linked instead of it, so a root can list its own MCP servers next to lisp-mcp (copy the lisp-mcp entries into it). A root `scripts/hooks/repo-created.sh` (`.ps1` on Windows), or the command in `FIRST_PARTY_REPO_HOOK`, runs after `create-first-party-repo` with `ORG/NAME URL`; a failure there is only a warning.

Tracked at the workspace root, not generated: `CLAUDE.md`, `.claude/settings.json`, `.cursor/environment.json`.

Re-run the script after adding a skill or rule.

**MCP.** The script also links `.mcp.json` (Claude Code) and `.cursor/mcp.json` (Cursor) to [`mcp/`](mcp/): both start the first-party [`lisp-mcp`](https://github.com/egao1980/lisp-mcp) through [`scripts/lisp-mcp.sh`](scripts/lisp-mcp.sh), rooted at the workspace, as two servers: `lisp-code` (`--tools code`: source, edit, output) and `lisp-image` (`--tools image`: repl, debug, inspect, ui, jobs, output). An agent that only reads and edits loads only the `lisp-code` tool definitions. The launcher installs the published `lisp-mcp` from GHCR into `~/.cache/lisp-mcp/` and runs a dumped executable (built on first start, or by `bootstrap.sh`). After an OS, SBCL or client update it checks once that the executable still starts and rebuilds it if not. `LISP_MCP_SOURCE=checkout` runs the workspace checkouts instead, for working on lisp-mcp itself. `LISP_MCP_HOST_LISP=<absolute path of a miser executable>`, or that path in `~/.config/lisp-mcp/host-lisp`, runs the server on [Miser](https://github.com/coalton-lang/miser) (macOS, Linux; lisp-mcp ≥ 0.36.0); `roswell` or nothing is Roswell's Lisp. Each host has its own executable, and `repl-spawn` starts the same Lisps under either (#306). **One shared server (lisp-mcp ≥ 0.22.0).** With `LISP_MCP_MODE=shared` (or a root file `.lisp-mcp-mode` saying `shared`) the script links `mcp/claude.shared.mcp.json` instead: both entries are URLs on one long-lived HTTP server on 127.0.0.1:7391 (`/code`, `/image`), shared by every session and subagent, so images outlive a client reconnect and a dropped client leaves no orphan process. Its `headersHelper`, `lisp-mcp.sh server headers`, starts the server when needed and sends the bearer token and the project root. `lisp-mcp.sh server start|status|stop|restart|url` manage it; state, token and log are in `~/.local/state/lisp-mcp/`. `status` exits 0 (up), 3 (alive, not answering) or 1 (down, with how the last server ended); `start` never replaces a live server, and names the process that holds the port when it is taken. A pid file left by a server that crashed is stale even when another program has that pid by now: `status` says down, `start` starts, `stop` and `restart` kill nothing (#326). `scripts/test-lisp-mcp-server.sh` tests the launcher with a fake server. Skill **lisp-mcp-tooling**.

## Dev Container

**`.devcontainer/`** provides an isolated CL environment so the host Quicklisp/Roswell stay clean.

```bash
devcontainer up --workspace-folder .
devcontainer exec --workspace-folder . ros run
```

- **Base:** `mcr.microsoft.com/devcontainers/base:ubuntu`
- **Feature:** `ghcr.io/egao1980/features/roswell:1` — Roswell + SBCL + **Ultralisp** dist + qlot
- **Post-create** (`post-create.sh`): runs bootstrap, writes ASDF snippets for all workspace projects
- **Claude Code:** `ghcr.io/anthropics/devcontainer-features/claude-code:1.0` (run `claude` inside the container)

## ASDF

Snippets are named `50-lisp-workspace-<name>.conf`. Override config root with `XDG_CONFIG_HOME` if needed.

## Windows

Every script in `scripts/` (and `skills/team-solve/check-feature.sh`) has a PowerShell twin, `*.ps1` beside it, with the same options, environment, output and exit codes. They need PowerShell 7.5 (`pwsh`), not bash, jq or awk. Change a script and its twin together; each has its tests (`scripts/test-*.ps1`, `skills/team-solve/test-checker.ps1`).

- `link-agent-config.ps1` makes the same links; Windows symlinks need Developer Mode (or an elevated shell). It links `.mcp.json` and `.cursor/mcp.json` to `mcp/*.windows.mcp.json`, which start `lisp-mcp.ps1` with `pwsh`. Shared mode links `mcp/claude.shared.windows.mcp.json`, whose `headersHelper` is `lisp-mcp.ps1 server headers`; `lisp-mcp.ps1 server start|status|stop|restart|url` work as on POSIX (the server runs hidden, `stop` ends its process tree, the token file is readable by its owner only). Projects often sit on another drive than `$HOME`, so the server gets several roots (lisp-mcp ≥ 0.23.0): `$HOME` and the project's drive, or `$HOME` and the `LISP_MCP_SERVER_ROOTS` list. Tests: `scripts/test-lisp-mcp-server.ps1`.
- The hooks (`hooks/hooks.json`, and a workspace root's `.claude/settings.json`) run the `.ps1` twin when Claude Code runs them through Git Bash and `pwsh` is on PATH, else the `.sh`.
- The launchers cache `lisp-mcp-<version>-heap32768.exe` (`LISP_MCP_HEAP_MB`, the server's heap: 32 GB on Windows, 4 GB elsewhere; running calls stop at half of it) and `cl-stack-code-<version>-<lisp>.exe`; a running executable is renamed aside, not overwritten, by a rebuild.
- ASDF on Windows reads `%LOCALAPPDATA%\config\common-lisp\source-registry.conf.d\` unless `XDG_CONFIG_HOME` is set; `add-cl-project.ps1` writes there.
- Not covered: the plugin manifest's MCP servers start `scripts/lisp-mcp.sh` directly, which Windows cannot run; use the workspace `.mcp.json` there.
