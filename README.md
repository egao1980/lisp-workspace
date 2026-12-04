# Lisp workspace housekeeping

Scripts and docs for this **multi-repo Common Lisp** tree live under **`.lisp-workspace/`** so the visible root stays mostly project checkouts. Prefer private **[egao1980/cl-workspace](https://github.com/egao1980/cl-workspace)** as that root (submodule + `scripts/bootstrap.sh`).

**Agent config** is tool-neutral and lives here: [AGENTS.md](AGENTS.md) (all agents), [CLAUDE.md](CLAUDE.md) (imports AGENTS.md + Claude Code notes), [skills/](skills/), [rules/](rules/). Claude Code is the primary agent; Cursor works from the same files. At the **workspace root** (parent of `.lisp-workspace/`), bootstrap links them in:

```bash
./.lisp-workspace/scripts/link-agent-config.sh   # or ./scripts/bootstrap.sh in cl-workspace
```

**This directory is its own Git repository.** Work here with `git add` / `git commit` so housekeeping stays separate from sibling checkouts (`cl-repository/`, `grpc/`, …). Default branch is **`main`**. Remote: **[egao1980/lisp-workspace](https://github.com/egao1980/lisp-workspace)** (private).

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

### Windows: GitHub Actions self-hosted runner

Personal accounts are **repo-scoped** — run once per `owner/repo` (separate dir + service). Elevated PowerShell:

```powershell
.\.lisp-workspace\scripts\Install-GhaRunner.ps1 -Repo egao1980/cl-stack
.\.lisp-workspace\scripts\Install-GhaRunner.ps1 -Repo egao1980/grpc
```

Requires `gh auth` with repo admin (or pass `-Token`). Installs under `C:\actions-runners\<owner>\<repo-name>\` (one dir + service per `owner/repo`). Re-run replaces an existing registration (`config.cmd --replace`); bump `-RunnerVer` to stage that release then overlay binaries (stamped in `.gha-runner-ver`). Optional `-RunnerName` (≤64 chars). Workflow target: `runs-on: [self-hosted, windows, x64, overlay]`.

### macOS: this Mac runs macOS CI first

macOS jobs of egao1980 repositories run on this Mac first, and on hosted macOS only when it is away (cl-repository#253; before that, hosted `macos-latest` legs were sometimes cancelled without ever getting a runner, #242). A small Linux `route` job (cl-repository [`.github/actions/macos-runner`](https://github.com/egao1980/cl-repository/blob/main/.github/actions/macos-runner/action.yml)) maps `macos-latest` to `[self-hosted, macOS, ARM64, cl-fallback]` when all of these hold, and leaves it alone otherwise:

- the repository is owned by egao1980 (elsewhere the repo variable `SELF_HOSTED_MACOS=true` opts in);
- `SELF_HOSTED_MACOS` is not `false` (the escape hatch: hosted only);
- the event runs no fork code: a fork's pull request, any `pull_request_target`, and a fork's `workflow_run` go hosted, so fork code never runs on this Mac;
- the dispatcher's heartbeat is under 10 minutes old.

cl-repository's `test-system.yml` and `test.yml` and llama-cpp's `test.yml`, `native-check.yml` and `publish-oci.yml` use it. A job queued on the Mac just before it went away (asleep) waits for it and starts when it is back. If that is too slow, re-run with `SELF_HOSTED_MACOS=false`.

A personal account cannot share one runner between repositories, so a daemon does it: [`scripts/gha-jit-dispatcher.sh`](scripts/gha-jit-dispatcher.sh) (launchd agent `dev.egao1980.gha-jit-dispatcher`). Every 30 seconds it looks for queued `cl-fallback` jobs in the repos pushed in the last 6 hours. Every 2 minutes it also checks every repo whose workflows can route there (found by code search, refreshed hourly), so scheduled and dispatched runs of quiet repos are found too. For each job it creates a just-in-time runner for that repo, which runs one job and exits. The requests carry ETags, so a 304 costs no rate limit.

- **Heartbeat:** every 2 minutes, after a pass that could read GitHub, it rewrites `heartbeat.json` in the public gist [egao1980/ef9f21f0…](https://gist.github.com/egao1980/ef9f21f0876e01546273d816012d48b7) (`{"time", "slots", "busy", "queued"}`). On stop (SIGTERM) it writes `"time": 0`, so routing switches to hosted at once. Route jobs read the raw file without a token.
- **Capacity:** 2 runners at once (`MAX_RUNNERS`; M4, 10 cores, 16 GB: two 4 GB SBCL images or two llama.cpp builds). Each slot, `~/actions-runners/jit/slots/N`, has its own runner copy and its own `HOME`, apart from your own `~/.roswell`. The work folder is deleted before and after each job, and `HOME` is emptied before each job, so a job starts as clean as on a hosted runner (#206): the cl-repository store, fasls, `~/.roswell` and `.gitconfig` go, and `actions/cache` restores what the job asks for. Only content-addressed download caches stay (`HOME_KEEP`: Homebrew, uv, npm). The Lisp itself is Homebrew's SBCL, outside `HOME`.
- **Toolchain:** `install` checks the Xcode Command Line Tools, `gh`, `jq`, `git`, `cmake` and `ninja`, and installs the missing brew tools. Native builds pin arm64 and `MACOSX_DEPLOYMENT_TARGET` (llama-cpp: 26.0, what hosted `macos-latest` builds) and check each dylib, so the Mac and hosted runners publish the same overlay.

```bash
./.lisp-workspace/scripts/gha-jit-dispatcher.sh install    # toolchain, runner, slots, agent
./.lisp-workspace/scripts/gha-jit-dispatcher.sh check      # slots, heartbeat, queued cl-fallback jobs
./.lisp-workspace/scripts/gha-jit-dispatcher.sh uninstall
launchctl kickstart -k gui/$(id -u)/dev.egao1980.gha-jit-dispatcher   # restart; running jobs keep going
```

Log: `~/actions-runners/jit/dispatcher.log`; a slot's runner log: `~/actions-runners/jit/slots/N/runner.log`. For a permanent runner on one repo instead, use [`scripts/install-gha-runner-macos.sh`](scripts/install-gha-runner-macos.sh).

## Docs (this folder)

| File | Role |
|------|------|
| [AGENTS.md](AGENTS.md) | Expectations for AI/human contributors (all agents) |
| [CLAUDE.md](CLAUDE.md) | Claude Code entry point: `@AGENTS.md` + Claude notes |
| [MEMORY.md](MEMORY.md) | Durable prefs + index |
| [memory/](memory/) | On-demand stack notes (http, agent-wire, data, runtime, CI pins) |
| [skills/](skills/) | Project skills ([Agent Skills](https://agentskills.io/) `SKILL.md` per folder) |
| [rules/](rules/) | Path-scoped rules (`paths:` for Claude Code, `globs:` for Cursor) |
| [skills/README.md](skills/README.md) | Skill index + **staging mechanism** for iterative improvement |
| [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) | Workspace requirements and Git policy |
| [docs/cl-mcp.md](docs/cl-mcp.md) | cl-ai-project/cl-mcp bootstrap and MCP notes |
| [LESSONS_LEARNED.md](LESSONS_LEARNED.md) | Issues and fixes in practice |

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
| Conventions and rules as session context | SessionStart hook [`scripts/plugin-session-start.sh`](scripts/plugin-session-start.sh): prints [`plugin/context.md`](plugin/context.md) and [`rules/`](rules/) |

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
- **Direct download**: a copy of the script on its own fetches its build driver ([`scripts/cl-stack-code-launch.lisp`](scripts/cl-stack-code-launch.lisp)) on first build.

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
```

- **When it builds.** The first run builds the executable, which takes about two minutes. `bootstrap.sh` builds it ahead of time. After that, a start takes well under a second.
- **Pinned version.** The launcher pins the cl-stack-code version in one place, `VERSION` in the script. Override it with `CL_STACK_CODE_VERSION`.
- **Rebuilds.** The executable's name carries the version and the Roswell Lisp, so a new pin or a new SBCL builds a new executable and removes the old one. It also rebuilds when a native library it reopens at startup is gone, for example libuv or libcrypto after a cl-repo client upgrade.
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

One source, generated adapters. [`scripts/link-agent-config.sh`](scripts/link-agent-config.sh) writes symlinks at the workspace root (all gitignored there):

| Source (here) | Claude Code | Cursor |
|---|---|---|
| `AGENTS.md` | via `CLAUDE.md` → `@AGENTS.md` | root `AGENTS.md` symlink |
| `skills/<name>/` | `.claude/skills/<name>` (per skill) | `.cursor/skills` → `skills/` |
| `rules/<name>.md` | `.claude/rules/<name>.md` | `.cursor/rules/<name>.mdc` |

Tracked at the workspace root (cl-workspace), not generated: `CLAUDE.md` (`@.lisp-workspace/CLAUDE.md`), `.claude/settings.json` (cloud SessionStart hook), `.cursor/environment.json` + `Dockerfile` (Cursor Cloud).

Re-run the script after adding a skill or rule.

**MCP.** The script also links `.mcp.json` (Claude Code) and `.cursor/mcp.json` (Cursor) to [`mcp/`](mcp/): both start the first-party [`lisp-mcp`](https://github.com/egao1980/lisp-mcp) through [`scripts/lisp-mcp.sh`](scripts/lisp-mcp.sh), rooted at the workspace, as two servers: `lisp-code` (`--tools code`: source, edit, output) and `lisp-image` (`--tools image`: repl, debug, inspect, jobs, output). An agent that only reads and edits loads only the `lisp-code` tool definitions. The launcher installs the published `lisp-mcp` from GHCR into `~/.cache/lisp-mcp/` and runs a dumped executable (built on first start, or by `bootstrap.sh`). After an OS, SBCL or client update it checks once that the executable still starts and rebuilds it if not. `LISP_MCP_SOURCE=checkout` runs the workspace checkouts instead, for working on lisp-mcp itself. Skill **lisp-mcp-tooling**.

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
