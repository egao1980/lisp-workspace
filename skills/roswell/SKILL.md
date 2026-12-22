---
name: roswell
description: >-
  Roswell (`ros`): install SBCL/CCL, `ros run` / `ros install`, .ros scripts.
  List installed Lisps with ros list installed on Windows, macOS and Linux.
  Use when debugging PATH / ~/.roswell or non-interactive debugger hangs.
---

# Roswell

Official docs: [roswell.github.io](https://roswell.github.io/), repo [roswell/roswell](https://github.com/roswell/roswell).

## Which Lisps are installed?

Run `ros list installed` in PowerShell or a Unix shell. A process tool takes executable `ros` and arguments `["list", "installed"]`. With a path in a PowerShell variable use `& $rosPath list installed`. Keep the two arguments separate.

- For one implementation, use its exact name, e.g. `ros list installed sbcl-bin`.
- Bare `ros list` can print a subcommand menu. `ros list versions` lists installable versions. `ros config` shows configuration. None is an inventory of installed implementations.
- If the command fails, check `Get-Command ros` in PowerShell or `command -v ros` in a Unix shell, then `ros version` and `ros help list`. Report the error if it persists. Do not install or switch Lisps to answer an inventory question.

## Commands (essentials)

- **`ros run`** — start REPL with default implementation (`ros use` selects default).
- **`ros install sbcl-bin`** / **`ros install sbcl/1.2.0`** — install Lisp implementations.
- **`ros use sbcl/…`** — switch default implementation.
- **`ros install qlot`** or **`ros install fukamachi/qlot`** — install CLI tools from Quicklisp/GitHub.
- **`ros help options`** — includes **`-Q` / `--no-quicklisp`** when you need ASDF without loading Quicklisp.
- **`ros init`** — scaffold a `.ros` script ([scripting tutorial](https://roswell.github.io/Roswell-as-a-Scripting-Environment.html)).

## Integration

- Roswell typically wires **Quicklisp** for library installs; this workspace often prefers **qlot** per project (`qlot exec ros …`).

## Interactive debugger (CRITICAL for agents)

- SBCL (and most CL implementations) drop into an **interactive debugger** on unhandled conditions by default. When running CL code from shell scripts or agent tool calls, this causes the process to **appear hung** — it's waiting for debugger input on stdin.
- **Always** use `--disable-debugger` (SBCL) or `--non-interactive` (Roswell) when running Lisp non-interactively. `ros -e` does **not** — set `*debugger-hook*` in the first `-e` (skill **sbcl**).
- For SBCL directly: `sbcl --disable-debugger --load script.lisp` or `sbcl --non-interactive --load script.lisp`.
- In Lisp code you can also set `(sb-ext:disable-debugger)` or wrap with `handler-case` / `handler-bind` to avoid the debugger on errors.

## Devcontainer / non-interactive shell pitfalls

- **`containerEnv`** entries in `devcontainer-feature.json` apply at **runtime**, not during the **build phase** (`install.sh`). Downstream features that need `ros` must explicitly `export PATH="/usr/local/roswell/current/bin:${PATH}"`.
- **`updaterc`** writes PATH additions to `/etc/bash.bashrc`, which guards with `return` for non-interactive shells. Build-phase scripts and `su -c` commands do not source it.
- When running Roswell commands as a non-root user via `su -`, explicitly inject both the Roswell install path and the user's `~/.roswell/bin` into PATH:
  ```bash
  su - "$USERNAME" -c "PATH=\"/usr/local/roswell/current/bin:\$PATH:${user_home}/.roswell/bin\" $(printf '%q ' "$@")"
  ```
- **`ros follow-dependency=t install <repo>`** resolves ASDF deps after loading the `.asd`. It does **not** help if the `.asd` itself fails to parse (e.g. due to `:defsystem-depends-on` on an unavailable system).

## Policy

- Read [Policy on how Roswell affects your system](https://roswell.github.io/Policy-on-how-Roswell-affects-or-manipulates-your-system.html) when advising install scope.
