#!/usr/bin/env pwsh
#Requires -Version 7.5
# Create egao1980/<name> from an existing workspace tree and push main.
# First-party protocols / backends / parity MUST have an owning repo the same day
# the tree is created. Workspace-only trees never reach GHCR.
# PowerShell version of create-first-party-repo.sh, for Windows: same steps and output;
# change the two together.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$Org = if ($env:GITHUB_WORKSPACE_ORG) { $env:GITHUB_WORKSPACE_ORG } else { 'egao1980' }
$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$Workspace = if ($env:LISP_WORKSPACE) { $env:LISP_WORKSPACE } else { $WorkspaceRoot }

function Show-Usage {
  @'
Usage: create-first-party-repo.ps1 [--private] <name> [description]

Create github.com/<org>/<name> from the workspace tree <name>/ (or push if the
repo already exists). Inits git, commits if needed, registers ASDF.

<name> is the directory and GitHub repo (e.g. task-protocol).

Options:
  --private   create the GitHub repo as private (default: public). Ignored
              when the repo already exists; its visibility is left alone.

Environment:
  LISP_WORKSPACE, GITHUB_WORKSPACE_ORG (default: egao1980)
  FIRST_PARTY_REPO_HOOK  a command run at the end with ORG/NAME and the repo URL
                         (default: the workspace root's scripts/hooks/repo-created.ps1,
                         when it exists). Empty: no hook. A failing hook
                         prints a warning; this script still succeeds.
'@
}

function Die([string]$Message) { [Console]::Error.WriteLine("create-first-party-repo.ps1: $Message"); exit 1 }
function Require-Cmd([string]$Name) { if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) { Die "required command not found: $Name" } }
function Invoke-Quiet { $global:LASTEXITCODE = 0; $null = & $args[0] @($args | Select-Object -Skip 1) 2>&1; $LASTEXITCODE -eq 0 }
function Invoke-Git { & git @args; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE } }

$a = @($args | ForEach-Object { [string]$_ })
$Visibility = '--public'
if ($a.Count -ge 1 -and $a[0] -ceq '--private') { $Visibility = '--private'; $a = @($a | Select-Object -Skip 1) }

if ($a.Count -lt 1 -or $a[0] -in '-h', '--help') {
  Show-Usage
  if ($a.Count -lt 1) { exit 1 }
  exit 0
}

$Name = $a[0]
$Description = if ($a.Count -ge 2) { $a[1] } else { '' }
$Dir = Join-Path $Workspace $Name

if ($Name -cnotmatch '^[A-Za-z0-9_.-]+$') { Die "bad name: $Name" }
if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { Die "missing workspace tree: $Dir" }
Require-Cmd git
Require-Cmd gh
if (-not (Invoke-Quiet gh auth status)) { Die 'gh is not authenticated; run: gh auth login' }

$asd = Join-Path $Dir "$Name.asd"
if (-not (Test-Path -LiteralPath $asd -PathType Leaf)) {
  $asd = @(Get-ChildItem -File -Filter '*.asd' -LiteralPath $Dir | Sort-Object Name | Select-Object -First 1 | ForEach-Object FullName)[0]
}
if (-not $asd) { Die "no .asd in $Dir" }

if (-not $Description) {
  $m = [regex]::Match([IO.File]::ReadAllText($asd), ':description\s+"([^"]+)"')
  if ($m.Success) { $Description = $m.Groups[1].Value }
}
if (-not $Description) { $Description = "CLOS $Name for cl-stack" }

if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git'))) { Invoke-Git -C $Dir init -b main }

# Append each line to <file> unless it is already there (whole-line match).
function Add-Lines([string]$File, [string[]]$Lines) {
  $text = if (Test-Path -LiteralPath $File -PathType Leaf) { [IO.File]::ReadAllText($File) } else { '' }
  # A last line without a newline would swallow the first appended line.
  if ($text -and -not $text.EndsWith("`n")) { $text += "`n" }
  $have = @($text -split "`r?`n")
  foreach ($l in $Lines) { if ($have -cnotcontains $l) { $text += "$l`n"; $have += $l } }
  [IO.File]::WriteAllText($File, $text, [Text.UTF8Encoding]::new($false))
}

# Local artifacts that `git add -A` below would otherwise commit (cl-repo.lock
# and the OCI cache are per-machine; fasls are per-implementation).
Add-Lines (Join-Path $Dir '.gitignore') @('cl-repo.lock', '.cl-repository/', '.qlot/', '*.fasl', '*.dx64fsl', '*.lx64fsl', '*.wx64fsl', '.DS_Store')

# LF in every clone. Windows git defaults to core.autocrlf=true, which turns a
# FORMAT tilde-newline into tilde-Return: SBCL then fails to compile the file.
# `* text=auto` only starts a new file; appended to an existing one it would
# override that file's earlier rules (`binary` and the like).
$gitattributes = Join-Path $Dir '.gitattributes'
if (-not (Test-Path -LiteralPath $gitattributes)) { [IO.File]::WriteAllText($gitattributes, "* text=auto`n", [Text.UTF8Encoding]::new($false)) }
Add-Lines $gitattributes @('*.lisp text eol=lf', '*.asd text eol=lf', '*.ros text eol=lf')

if (-not (Invoke-Quiet git -C $Dir rev-parse --verify HEAD)) {
  Invoke-Git -C $Dir add -A
  if (-not ((& git -C $Dir status --porcelain) -join '')) { Die "nothing to commit in $Dir" }
  Invoke-Git -C $Dir commit -m "Initial import of $Name."
} elseif ((& git -C $Dir status --porcelain) -join '') {
  Invoke-Git -C $Dir add -A
  Invoke-Git -C $Dir commit -m "Sync workspace tree for $Name."
}

$slug = "$Org/$Name"
if (Invoke-Quiet gh repo view $slug) {
  "Repo already present: https://github.com/$slug"
  if (Invoke-Quiet git -C $Dir remote get-url origin) { Invoke-Git -C $Dir remote set-url origin "git@github.com:$slug.git" }
  else { Invoke-Git -C $Dir remote add origin "git@github.com:$slug.git" }
  Invoke-Git -C $Dir push -u origin HEAD
} else {
  "Creating https://github.com/$slug ($($Visibility.TrimStart('-')))"
  & gh repo create $slug $Visibility --description $Description "--source=$Dir" --remote=origin --push
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
}

# Register ASDF even when the tree already existed (--skip-clone).
& (Join-Path $PSScriptRoot 'add-cl-project.ps1') --skip-clone --no-fork $Name
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

"Owning repo: https://github.com/$slug"

# The workspace root's own hook (announce the repo, notify other agents): optional, never fatal.
$defaultHook = Join-Path $WorkspaceRoot 'scripts/hooks/repo-created.ps1'
if (-not (Test-Path -LiteralPath $defaultHook -PathType Leaf)) { $defaultHook = '' }
$hook = if (Test-Path Env:FIRST_PARTY_REPO_HOOK) { $env:FIRST_PARTY_REPO_HOOK } else { $defaultHook }
if ($hook) {
  $global:LASTEXITCODE = 0; $hookOk = $true
  try {
    if ($hook.EndsWith('.ps1')) { & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $hook $slug "https://github.com/$slug" }
    else { & $hook $slug "https://github.com/$slug" }
    $hookOk = $LASTEXITCODE -eq 0
  } catch { $hookOk = $false }
  if (-not $hookOk) { [Console]::Error.WriteLine("create-first-party-repo.ps1: warning: hook $hook failed (exit $LASTEXITCODE); the repo is created") }
  $global:LASTEXITCODE = 0
}

"Next: gh workflow run publish-checkout.yml -R $slug"
exit 0
