#!/usr/bin/env pwsh
#Requires -Version 7.5
# Remove workspace wiring for a CL project: ASDF snippet, optional Quicklisp local-projects symlink.
# Does not delete the clone unless --purge.
# PowerShell version of remove-cl-project.sh, for Windows: same options and output; change the two
# together. ASDF's user config on Windows is %LOCALAPPDATA%\config unless XDG_CONFIG_HOME is set.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

$WorkspaceRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$Workspace = if ($env:LISP_WORKSPACE) { $env:LISP_WORKSPACE } else { $WorkspaceRoot }
$UserHome = if ($env:HOME) { $env:HOME } else { $HOME }
$ConfigHome = if ($env:XDG_CONFIG_HOME) { $env:XDG_CONFIG_HOME } elseif ($IsWindows) { Join-Path $env:LOCALAPPDATA 'config' } else { Join-Path $UserHome '.config' }
$AsdfConfDir = Join-Path $ConfigHome 'common-lisp/source-registry.conf.d'
$AsdfSnippetPrefix = '50-lisp-workspace'

$DoQuicklisp = $false; $Purge = $false

function Show-Usage {
  @'
Usage: remove-cl-project.ps1 [options] <project-name>

Removes <ASDF config>/common-lisp/source-registry.conf.d/50-lisp-workspace-<project-name>.conf and
optionally the Quicklisp local-projects symlink. Does not remove the project directory unless --purge.

Options:
  --quicklisp       Also remove QUICKLISP_HOME/local-projects/<project-name> symlink
  --purge           Delete WORKSPACE/<project-name> and everything in it (destructive)
  --workspace PATH  Override LISP_WORKSPACE
  -h, --help        This help
'@
}

function Die([string]$Message) { [Console]::Error.WriteLine("remove-cl-project.ps1: $Message"); exit 1 }

$a = @($args | ForEach-Object { [string]$_ })
$i = 0
:opts while ($i -lt $a.Count) {
  switch -CaseSensitive ($a[$i]) {
    { $_ -in '-h', '--help' } { Show-Usage; exit 0 }
    '--quicklisp' { $DoQuicklisp = $true; $i++; continue opts }
    '--purge' { $Purge = $true; $i++; continue opts }
    '--workspace' {
      if ($i + 1 -ge $a.Count -or -not (Test-Path -LiteralPath $a[$i + 1] -PathType Container)) { Die '--workspace needs a directory' }
      $Workspace = (Resolve-Path -LiteralPath $a[$i + 1]).ProviderPath; $i += 2; continue opts
    }
    default { break opts }
  }
}

if (-not (Test-Path -LiteralPath (Join-Path $Workspace '.lisp-workspace') -PathType Container)) {
  Die "expected $Workspace/.lisp-workspace (Lisp repo root with housekeeping)"
}

$Name = if ($i -lt $a.Count) { $a[$i] } else { '' }
if (-not $Name) { Show-Usage; Die 'missing project name' }

$Conf = Join-Path $AsdfConfDir "$AsdfSnippetPrefix-$Name.conf"
if (Test-Path -LiteralPath $Conf -PathType Leaf) {
  Remove-Item -LiteralPath $Conf -Force
  "Removed $Conf"
} else {
  "No ASDF snippet at $Conf (skipped)"
}

if ($DoQuicklisp) {
  $qlhome = if ($env:QUICKLISP_HOME) { $env:QUICKLISP_HOME } else { Join-Path $UserHome 'quicklisp' }
  $link = Join-Path $qlhome "local-projects/$Name"
  $item = Get-Item -Force -LiteralPath $link -ErrorAction SilentlyContinue
  if ($item -and $item.LinkType) {
    if ($item -is [IO.DirectoryInfo]) { [IO.Directory]::Delete($item.FullName, $false) } else { [IO.File]::Delete($item.FullName) }
    "Removed symlink $link"
  } else {
    "No symlink at $link (skipped)"
  }
}

$Root = Join-Path $Workspace $Name
if ($Purge) {
  if (-not (Test-Path -LiteralPath $Root -PathType Container)) { Die "cannot --purge: not a directory: $Root" }
  Remove-Item -LiteralPath $Root -Recurse -Force
  "Removed directory $Root"
} else {
  "Clone left in place: $Root (use --purge to delete)"
}
exit 0
