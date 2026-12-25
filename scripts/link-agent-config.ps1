#!/usr/bin/env pwsh
#Requires -Version 7.5
# Link agent config into a workspace root (PowerShell version of link-agent-config.sh, for
# Windows: same links and output; change the two together).
#
# Shared source (tool-neutral, in this repo):
#   AGENTS.md, CLAUDE.md, skills/<name>/SKILL.md, rules/<name>.md
# Root overlay (optional, tracked by the workspace root itself, for what
# applies only to its owner):
#   AGENTS.md, skills/<name>/SKILL.md, rules/<name>.md
#
# Generated at ROOT (gitignored there, re-run after adding a skill or rule):
#   AGENTS.md -> .lisp-workspace/AGENTS.md   (only when ROOT has no own file)
#   .claude/skills/<name>, .claude/rules/<name>.md   (Claude Code)
#   .cursor/skills/<name>, .cursor/rules/<name>.mdc  (Cursor)
#   .mcp.json, .cursor/mcp.json -> mcp/*.mcp.json    (lisp-mcp server; on Windows the
#                                                     *.windows.mcp.json ones, which run lisp-mcp.ps1;
#                                                     LISP_MCP_MODE=shared or a .lisp-mcp-mode file
#                                                     "shared": the one HTTP server)
# Shared entries are linked first, then the root's: a root skill or rule with
# the same name wins.
#
# ROOT keeps its own tracked CLAUDE.md, .claude/settings.json and
# .cursor/environment.json; this script never touches real files.
# Windows symlinks need Developer Mode (or an elevated shell).
#
# usage: link-agent-config.ps1 [ROOT]   (default: parent of .lisp-workspace)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

function Fail([string]$Message) { [Console]::Error.WriteLine($Message); exit 1 }

$LW = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath.TrimEnd('\', '/')
$rootArg = if ($args.Count -ge 1) { [string]$args[0] } else { Join-Path $LW '..' }
if (-not (Test-Path -LiteralPath $rootArg -PathType Container)) { Fail "error: no such directory: $rootArg" }
$Root = (Resolve-Path -LiteralPath $rootArg).ProviderPath.TrimEnd('\', '/')
$sep = [IO.Path]::DirectorySeparatorChar
if (-not $LW.StartsWith($Root + $sep, [StringComparison]::OrdinalIgnoreCase)) { Fail "error: $LW is not inside $Root" }
$Rel = $LW.Substring($Root.Length + 1) -replace '\\', '/'
$Windows = $IsWindows

Set-Location -LiteralPath $Root

function Get-Link([string]$Path) { Get-Item -Force -LiteralPath $Path -ErrorAction SilentlyContinue }
function Test-IsLink($Item) { $Item -and $Item.LinkType }
function Test-Dangling($Item) {   # a link whose target is gone
  if (-not (Test-IsLink $Item)) { return $false }
  $t = [string]$Item.LinkTarget
  if (-not [IO.Path]::IsPathRooted($t)) { $t = Join-Path (Split-Path -Parent $Item.FullName) $t }
  -not (Test-Path -LiteralPath $t)
}
function Remove-Link($Item) {   # the link itself, never what it points at
  if ($Item -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($Item.FullName, $false) } else { [IO.File]::Delete($Item.FullName) }
}

# link TARGET DEST: replace DEST only if it is a symlink (or absent). TARGET is relative to DEST's directory.
function New-AgentLink([string]$Target, [string]$Dest) {
  $item = Get-Link $Dest
  if ($item -and -not (Test-IsLink $item)) { Fail "error: $Dest exists and is not a symlink; move it aside" }
  $nativeTarget = $Target -replace '/', $sep
  if ($item) {
    if ([string]$item.LinkTarget -ceq $nativeTarget -and -not (Test-Dangling $item)) { return }
    Remove-Link $item
  }
  $destFull = [IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $Dest))
  $resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $destFull) $nativeTarget))
  try {
    if (Test-Path -LiteralPath $resolved -PathType Container) { $null = [IO.Directory]::CreateSymbolicLink($destFull, $nativeTarget) }
    else { $null = [IO.File]::CreateSymbolicLink($destFull, $nativeTarget) }
  } catch {
    Fail "error: cannot create the symlink $Dest -> ${Target}: $($_.Exception.Message)$(if ($Windows) { ' (turn on Developer Mode, or run elevated)' })"
  }
}

# prune DIR: drop dangling symlinks left by removed skills/rules.
function Remove-Dangling([string]$Dir) {
  if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return }
  foreach ($e in @(Get-ChildItem -Force -LiteralPath $Dir)) { if (Test-Dangling $e) { Remove-Link $e } }
}

function New-Dir([string]$Dir) { $null = New-Item -ItemType Directory -Force -Path $Dir }

# link_skills DEST_DIR PREFIX: per-skill links for the shared skills, then the
# root's own. PREFIX is the path from DEST_DIR back to ROOT.
function Add-SkillLinks([string]$Dest, [string]$Up) {
  New-Dir $Dest
  foreach ($d in @(Get-ChildItem -Directory -LiteralPath (Join-Path $LW 'skills') -ErrorAction SilentlyContinue | Sort-Object Name)) {
    if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md') -PathType Leaf)) { continue }
    New-AgentLink "$Up/$Rel/skills/$($d.Name)" "$Dest/$($d.Name)"
  }
  foreach ($d in @(Get-ChildItem -Directory -LiteralPath (Join-Path $Root 'skills') -ErrorAction SilentlyContinue | Sort-Object Name)) {
    if (-not (Test-Path -LiteralPath (Join-Path $d.FullName 'SKILL.md') -PathType Leaf)) { continue }
    New-AgentLink "$Up/skills/$($d.Name)" "$Dest/$($d.Name)"
  }
  Remove-Dangling $Dest
}

# link_rules DEST_DIR PREFIX EXT: same for rules; EXT is the linked file's
# extension (md for Claude Code, mdc for Cursor).
function Add-RuleLinks([string]$Dest, [string]$Up, [string]$Ext) {
  New-Dir $Dest
  foreach ($f in @(Get-ChildItem -File -Filter '*.md' -LiteralPath (Join-Path $LW 'rules') -ErrorAction SilentlyContinue | Sort-Object Name)) {
    New-AgentLink "$Up/$Rel/rules/$($f.Name)" "$Dest/$($f.BaseName).$Ext"
  }
  foreach ($f in @(Get-ChildItem -File -Filter '*.md' -LiteralPath (Join-Path $Root 'rules') -ErrorAction SilentlyContinue | Sort-Object Name)) {
    New-AgentLink "$Up/rules/$($f.Name)" "$Dest/$($f.BaseName).$Ext"
  }
  Remove-Dangling $Dest
}

'==> Root docs'
$agents = Get-Link 'AGENTS.md'
if ($agents -and -not (Test-IsLink $agents)) {
  "    AGENTS.md is the root's own file; left alone (it should point at $Rel/AGENTS.md)"
} else {
  New-AgentLink "$Rel/AGENTS.md" 'AGENTS.md'
}
# Older versions linked LESSONS_LEARNED.md from here; drop that link once dangling.
$lessons = Get-Link 'LESSONS_LEARNED.md'
if (Test-Dangling $lessons) { Remove-Link $lessons }

'==> Claude Code (.claude/skills, .claude/rules)'
# Per-entry symlinks: Claude Code documents symlinked skill dirs, not a
# symlinked .claude/skills itself.
Add-SkillLinks '.claude/skills' '../..'
Add-RuleLinks '.claude/rules' '../..' 'md'

'==> Cursor (.cursor/skills, .cursor/rules)'
New-Dir '.cursor'
# Old layouts linked whole dirs and commands; drop those symlinks.
foreach ($old in 'commands', 'rules', 'skills') {
  $o = Get-Link ".cursor/$old"
  if (Test-IsLink $o) { Remove-Link $o }
}
Add-SkillLinks '.cursor/skills' '../..'
Add-RuleLinks '.cursor/rules' '../..' 'mdc'

$flavour = if ($Windows) { '.windows' } else { '' }
# Claude Code: two stdio servers per session (default), or the one shared HTTP
# server (lisp-mcp >= 0.22.0; `lisp-mcp.ps1 server`) when LISP_MCP_MODE=shared
# or the root has a file .lisp-mcp-mode that says shared.
$mode = if ($env:LISP_MCP_MODE) { $env:LISP_MCP_MODE } elseif (Test-Path -LiteralPath '.lisp-mcp-mode' -PathType Leaf) { "$(@(Get-Content -LiteralPath '.lisp-mcp-mode' -TotalCount 1)[0])".Trim() } else { '' }
$claudeMcp = if ($mode -ceq 'shared') { "claude.shared$flavour.mcp.json" } else { "claude$flavour.mcp.json" }
# A root mcp/<same name> wins (it may list more servers next to lisp-mcp), as for skills and rules.
function Get-McpTarget([string]$File, [string]$Prefix) {
  if (Test-Path -LiteralPath (Join-Path 'mcp' $File) -PathType Leaf) { "${Prefix}mcp/$File" } else { "$Prefix$Rel/mcp/$File" }
}
$claudeTarget = Get-McpTarget $claudeMcp ''
$cursorTarget = Get-McpTarget "cursor$flavour.mcp.json" '../'
"==> MCP (.mcp.json -> $claudeTarget, .cursor/mcp.json -> lisp-mcp$(if ($Windows) { ', Windows: lisp-mcp.ps1' }))"
New-AgentLink $claudeTarget '.mcp.json'
New-AgentLink $cursorTarget '.cursor/mcp.json'

"==> Agent config linked into $Root"
exit 0
