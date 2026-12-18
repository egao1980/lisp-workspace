#!/usr/bin/env pwsh
#Requires -Version 7.5
# SessionStart hook of the lisp-workspace Claude Code plugin (Windows).
# PowerShell version of plugin-session-start.sh: same output; change the two together.
#
# Plugins load no CLAUDE.md and no rules, so this prints the cl-stack
# conventions (plugin/context.md) and the path-scoped rules (rules/*.md, front
# matter stripped) as session context. It also reports what the toolchain is
# missing, and starts the lisp-mcp executable build in the background when
# Roswell and the cl-repo client are present but the executable is not built.
#
# A project that vendors this repo as .lisp-workspace already loads AGENTS.md
# and the rules through CLAUDE.md: then this prints nothing (its own SessionStart
# hook runs scripts/lisp-mcp-session-hint.ps1).

[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$root = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else { (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath }
$project = if ($env:CLAUDE_PROJECT_DIR) { $env:CLAUDE_PROJECT_DIR } else { (Get-Location).ProviderPath }

if (Test-Path -LiteralPath (Join-Path $project '.lisp-workspace') -PathType Container) { exit 0 }

Get-Content -LiteralPath (Join-Path $root 'plugin/context.md')

foreach ($rule in @(Get-ChildItem -File -Filter '*.md' -LiteralPath (Join-Path $root 'rules') -ErrorAction SilentlyContinue | Sort-Object Name)) {
  ''
  $front = $false; $n = 0
  foreach ($l in [IO.File]::ReadAllLines($rule.FullName)) {
    $n++
    if ($n -eq 1 -and $l -ceq '---') { $front = $true; continue }
    if ($front -and $l -ceq '---') { $front = $false; continue }
    if (-not $front) { $l }
  }
}

# One-line ToolSearch select: strings for the deferred lisp-mcp tools.
''
& (Join-Path $root 'scripts/lisp-mcp-session-hint.ps1')

$userHome = if ($env:HOME) { $env:HOME } else { $HOME }
$env:PATH = (Join-Path $userHome '.roswell/bin') + [IO.Path]::PathSeparator + (Join-Path $userHome '.local/bin') + [IO.Path]::PathSeparator + $env:PATH
$missing = @()
if (-not (Get-Command ros -ErrorAction SilentlyContinue)) { $missing += 'Roswell (`ros`): https://roswell.github.io/ then `ros install sbcl-bin`' }
$clientDir = if ($env:CL_REPOSITORY_DEST) { $env:CL_REPOSITORY_DEST } else { Join-Path $userHome '.cl-repository-client' }
if (-not @(Get-ChildItem -Directory -Filter 'cl-oci-*' -LiteralPath $clientDir -ErrorAction SilentlyContinue).Count) {
  $missing += 'the cl-repo client: `curl -fsSL https://raw.githubusercontent.com/egao1980/cl-repository/main/install.sh | bash` (needs oras and python3)'
}

if ($missing.Count -gt 0) {
  ''
  '## Toolchain not ready'
  ''
  'lisp-mcp and `cl-repo` need these; tell the user before running Lisp commands:'
  foreach ($item in $missing) { "- $item" }
  exit 0
}

# Build the fast-start lisp-mcp executable ahead of the first MCP start.
$launcher = Join-Path $root 'scripts/lisp-mcp.ps1'
$which = ''
try { $which = (& $launcher --which 2>$null) -join "`n" } catch { }
if ($which -like '*run --build*') {
  $tmp = if ($env:TMPDIR) { $env:TMPDIR } else { [IO.Path]::GetTempPath() }
  $log = Join-Path $tmp 'lisp-mcp-build.log'
  $pwsh = (Get-Process -Id $PID).Path
  $cmd = "& '$($launcher -replace "'", "''")' --build *> '$($log -replace "'", "''")'"
  $null = Start-Process -FilePath $pwsh -ArgumentList '-NoProfile', '-NonInteractive', '-Command', $cmd -WindowStyle Hidden
  ''
  "lisp-mcp is being built in the background (log: $log); its tools appear once it is ready (run ``/mcp`` to reconnect)."
}
exit 0
