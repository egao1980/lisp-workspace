#!/usr/bin/env pwsh
#Requires -Version 7.5
# Add a Common Lisp project: fork third-party repos into GITHUB_WORKSPACE_ORG via gh (built-in),
# clone, upstream remote, ASDF source-registry snippet, optional qlot / Quicklisp local-projects.
# PowerShell version of add-cl-project.sh, for Windows: same options and output; change the two
# together. ASDF's user config on Windows is %LOCALAPPDATA%\config unless XDG_CONFIG_HOME is set.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$Org = if ($env:GITHUB_WORKSPACE_ORG) { $env:GITHUB_WORKSPACE_ORG } else { 'egao1980' }
$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$Workspace = if ($env:LISP_WORKSPACE) { $env:LISP_WORKSPACE } else { $WorkspaceRoot }
$UserHome = if ($env:HOME) { $env:HOME } else { $HOME }
$ConfigHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } elseif ($IsWindows) { Join-Path $env:LOCALAPPDATA 'config' } else { Join-Path $UserHome '.config' }
$AsdfConfDir = Join-Path $ConfigHome 'common-lisp/source-registry.conf.d'
$AsdfSnippetPrefix = '50-lisp-workspace'
$AsdfExclusionsFile = '00-lisp-workspace-exclusions.conf'

$NoFork = $false; $UpstreamUrl = ''; $DoQlot = $false; $DoQuicklisp = $false; $SkipClone = $false
$CloneUrl = ''; $ForkSlug = ''

function Show-Usage {
  @'
Usage: add-cl-project.ps1 [options] [<repo>] [target-dir]

Clone a GitHub repo into the Lisp workspace and register it with ASDF (and optionally
Quicklisp local-projects).

<repo> may be omitted when --fork OWNER/REPO is set (same as passing OWNER/REPO as <repo>).

<repo> may be:
  - short name "foo"  -> clone https://github.com/<org>/foo.git (no fork step)
  - full https or git@ URL
  - owner/repo (e.g. qitab/cl-protobufs) -> runs gh repo fork into <org>, then clones <org>/<basename>

Options:
  --org NAME          GitHub org/user for default short-name clones (default: egao1980)
  --fork OWNER/REPO   Same as passing OWNER/REPO as <repo>; fork then clone
  --no-fork           Skip gh repo fork (assume github.com/<org>/<name> already exists)
  --upstream URL      After clone: git remote add upstream <URL> (default when using upstream/repo: https://github.com/OWNER/REPO.git)
  --qlot              If qlfile or qlot.conf exists, run qlot install
  --quicklisp         Symlink into QUICKLISP_HOME/local-projects and ql:register-local-projects via ros
  --skip-clone        Only write ASDF (and optional ql/qlot steps); target-dir must exist under workspace
  --workspace PATH    Override LISP_WORKSPACE (default: repo root containing .lisp-workspace/)

Environment:
  LISP_WORKSPACE, GITHUB_WORKSPACE_ORG, QUICKLISP_HOME (default ~/quicklisp), XDG_CONFIG_HOME

Examples:
  add-cl-project.ps1 --fork qitab/cl-protobufs
  add-cl-project.ps1 qitab/cl-protobufs
  add-cl-project.ps1 https://github.com/egao1980/my-lib.git
  add-cl-project.ps1 my-lib
'@
}

function Die([string]$Message) { [Console]::Error.WriteLine("add-cl-project.ps1: $Message"); exit 1 }
function Require-Cmd([string]$Name) { if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) { Die "required command not found: $Name" } }
function Invoke-Quiet { $global:LASTEXITCODE = 0; $null = & $args[0] @($args | Select-Object -Skip 1) 2>&1; $LASTEXITCODE -eq 0 }

$a = @($args | ForEach-Object { [string]$_ })
$i = 0
function Take-Value { if ($script:i + 1 -ge $script:a.Count -or -not $script:a[$script:i + 1]) { Die "$($script:a[$script:i]) needs a value" }; $script:i += 2; $script:a[$script:i - 1] }
:opts while ($i -lt $a.Count) {
  switch -CaseSensitive ($a[$i]) {
    { $_ -in '-h', '--help' } { Show-Usage; exit 0 }
    '--org' { $Org = Take-Value; continue opts }
    '--fork' { $ForkSlug = Take-Value; continue opts }
    '--no-fork' { $NoFork = $true; $i++; continue opts }
    '--upstream' { $UpstreamUrl = Take-Value; continue opts }
    '--qlot' { $DoQlot = $true; $i++; continue opts }
    '--quicklisp' { $DoQuicklisp = $true; $i++; continue opts }
    '--skip-clone' { $SkipClone = $true; $i++; continue opts }
    '--workspace' {
      $w = Take-Value
      if (-not (Test-Path -LiteralPath $w -PathType Container)) { Die "no such directory: $w" }
      $Workspace = (Resolve-Path -LiteralPath $w).ProviderPath; continue opts
    }
    '--' { $i++; break opts }
    default { if ($_.StartsWith('-')) { Die "unknown option: $_" }; break opts }
  }
}
$rest = @(if ($i -lt $a.Count) { $a[$i..($a.Count - 1)] })

if (-not (Test-Path -LiteralPath (Join-Path $Workspace '.lisp-workspace') -PathType Container)) {
  Die "expected $Workspace/.lisp-workspace (Lisp repo root with housekeeping)"
}

$RepoSpec = if ($rest.Count -ge 1) { $rest[0] } else { '' }
$TargetDir = if ($rest.Count -ge 2) { $rest[1] } else { '' }

if ($ForkSlug -and $RepoSpec -and $ForkSlug -cne $RepoSpec) {
  Die "use either --fork $ForkSlug alone or pass the same owner/repo as <repo>, not both differing"
}
if ($ForkSlug -and -not $RepoSpec) { $RepoSpec = $ForkSlug }
if (-not $RepoSpec) { Show-Usage; Die 'missing <repo> (or use --fork OWNER/REPO without repeating it)' }

$Name = ''
# Derive clone URL and directory name from RepoSpec
if ($RepoSpec -match '^(https?://|git@)') {
  $CloneUrl = $RepoSpec
  $Name = ($RepoSpec -replace '\.git$', '').TrimEnd('/') -replace '^.*[/:]', ''
} elseif ($RepoSpec -cmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
  $localOwner, $Name = $RepoSpec.Split('/', 2)
  $CloneUrl = "https://github.com/$Org/$Name.git"
  if ($localOwner -ceq $Org) {
    # already canonical under this org (e.g. egao1980/myproject) — no fork
    $ForkSlug = ''
  } else {
    $ForkSlug = $RepoSpec
    if (-not $UpstreamUrl) { $UpstreamUrl = "https://github.com/$RepoSpec.git" }
  }
} elseif ($RepoSpec -cmatch '^[A-Za-z0-9_.-]+$') {
  $Name = $RepoSpec
  $CloneUrl = "https://github.com/$Org/$Name.git"
} else {
  Die "unrecognized repo spec: $RepoSpec"
}

$DestName = if ($TargetDir) { $TargetDir } else { $Name }
$ClonePath = Join-Path $Workspace $DestName

function Test-ForkOnGitHub { Invoke-Quiet gh repo view "$Org/$Name" }

# Core fork step for third-party owner/repo: create github.com/<org>/<name> from upstream.
function Invoke-Fork {
  if (-not $ForkSlug) { return }
  if ($NoFork) { "Skipping gh repo fork (--no-fork); ensure $Org/$Name exists on GitHub."; return }
  Require-Cmd gh
  if (-not (Invoke-Quiet gh auth status)) { Die 'gh is not authenticated; run: gh auth login' }
  if (Test-ForkOnGitHub) { "Fork already present: https://github.com/$Org/$Name"; return }

  "Forking $ForkSlug -> $Org/$Name (gh repo fork)..."
  # --org is only for GitHub organizations. If ORG is your user login, fork without --org (fork lands under that user).
  $login = ''
  try { $login = (& gh api user --jq .login 2>$null) -join '' } catch { }
  $global:LASTEXITCODE = 0
  if ($login -and $Org -ceq $login) { & gh repo fork $ForkSlug } else { & gh repo fork $ForkSlug --org $Org }
  if ($LASTEXITCODE -eq 0) { 'gh repo fork finished.'; return }

  # Fork may have raced or been created earlier; accept if the repo is visible now.
  if (Test-ForkOnGitHub) { "Fork is available at https://github.com/$Org/$Name (created earlier or by another process)."; return }
  Die "gh repo fork failed and $Org/$Name is still missing. If $Org is a user, log in as that user (gh auth login) or set GITHUB_WORKSPACE_ORG to match gh api user --jq .login. For a real GitHub org, use --org with org admin rights."
}

function Confirm-GitHubRepo {
  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { return }
  if (-not (Invoke-Quiet gh auth status)) { return }
  if ($CloneUrl -cne "https://github.com/$Org/$Name.git" -and $CloneUrl -cne "https://github.com/$Org/$Name") { return }
  if (Invoke-Quiet gh repo view "$Org/$Name") { return }
  Die "GitHub repo $Org/$Name not found after fork step. Check gh auth and org $Org."
}

function Write-Utf8([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false)) }

function Write-AsdfExclusions {
  # Per-checkout dependency caches (cl-repo install --local, qlot) must not leak
  # stale third-party versions into the global registry via the :tree scans.
  # conf.d files are processed in name order, so 00- applies to every 50- tree.
  $null = New-Item -ItemType Directory -Force -Path $AsdfConfDir
  Write-Utf8 (Join-Path $AsdfConfDir $AsdfExclusionsFile) ";; Added by add-cl-project.sh — skip per-checkout dependency caches in :tree scans`n(:also-exclude `".cl-repository`" `".qlot`")`n"
}

function Write-AsdfSnippet([string]$TreePath) {
  $conf = Join-Path $AsdfConfDir "$AsdfSnippetPrefix-$DestName.conf"
  $null = New-Item -ItemType Directory -Force -Path $AsdfConfDir
  Write-AsdfExclusions
  # Files in conf.d/ contain bare directives (ASDF wraps them automatically). Forward slashes: ASDF reads them on Windows.
  $tree = ($TreePath -replace '\\', '/').TrimEnd('/')
  Write-Utf8 $conf ";; Added by add-cl-project.sh — tree for $DestName`n(:tree `"$tree/`")`n"
  "Wrote ASDF config: $conf"
}

function Add-UpstreamRemote {
  if (-not $UpstreamUrl) { return }
  if (Invoke-Quiet git -C $ClonePath remote get-url upstream) { "Remote 'upstream' already set"; return }
  & git -C $ClonePath remote add upstream $UpstreamUrl
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  "Added git remote upstream -> $UpstreamUrl"
  $null = Invoke-Quiet git -C $ClonePath fetch upstream
}

function Invoke-Qlot {
  if (-not $DoQlot) { return }
  if (-not (Test-Path -LiteralPath (Join-Path $ClonePath 'qlfile')) -and -not (Test-Path -LiteralPath (Join-Path $ClonePath 'qlot.conf'))) {
    "No qlfile or qlot.conf in $ClonePath; skipping qlot"; return
  }
  if (-not (Get-Command qlot -ErrorAction SilentlyContinue)) { Die 'qlot not on PATH (install or drop --qlot)' }
  Push-Location -LiteralPath $ClonePath
  try { & qlot install; if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE } } finally { Pop-Location }
}

function Invoke-Quicklisp {
  if (-not $DoQuicklisp) { return }
  $qlhome = if ($env:QUICKLISP_HOME) { $env:QUICKLISP_HOME } else { Join-Path $UserHome 'quicklisp' }
  $lp = Join-Path $qlhome 'local-projects'
  $null = New-Item -ItemType Directory -Force -Path $lp
  $abs = (Resolve-Path -LiteralPath $ClonePath).ProviderPath
  $link = Join-Path $lp $DestName
  $old = Get-Item -Force -LiteralPath $link -ErrorAction SilentlyContinue
  if ($old -and $old.LinkType) { [IO.Directory]::Delete($link, $false) }
  elseif ($old) { Die "$link exists and is not a symlink" }
  $null = [IO.Directory]::CreateSymbolicLink($link, $abs)
  "Symlinked $link -> $abs"
  Require-Cmd ros
  & ros -q -e '(ql:register-local-projects)'
  if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
  'Ran ql:register-local-projects'
}

if ($SkipClone) {
  if (-not (Test-Path -LiteralPath $ClonePath -PathType Container)) { Die "--skip-clone but directory missing: $ClonePath" }
} else {
  Invoke-Fork
  Confirm-GitHubRepo
  if (Test-Path -LiteralPath $ClonePath -PathType Container) { Die "target already exists: $ClonePath (remove it or use --skip-clone)" }
  "Cloning $CloneUrl -> $ClonePath"
  & git clone $CloneUrl $ClonePath
  if ($LASTEXITCODE -ne 0) { Die "git clone failed. If the repo is missing under $Org, create it (e.g. gh repo fork … --org $Org) or use --no-fork if the clone URL is elsewhere." }
}

$TreePath = (Resolve-Path -LiteralPath $ClonePath).ProviderPath
Write-AsdfSnippet $TreePath
Add-UpstreamRemote
Invoke-Qlot
Invoke-Quicklisp

"Done. Project root: $ClonePath"
exit 0
