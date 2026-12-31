# One build of a launcher's executable at a time. Dot-sourced by lisp-mcp.ps1 and
# cl-stack-code.ps1; PowerShell version of launcher-lock.sh: change the two together.
#
#   Invoke-WithBuildLock TOOL BIN { param($tmp) ... }
#       run the block with a temporary path beside BIN, under the lock BIN.lock; returns the
#       status it returns. The block decides whether a build is still needed, writes the
#       temporary file and renames it. TOOL is the prefix of the messages.
#
# The lock is a directory holding pid.N, its owner. A waiter takes it over when that process is
# gone, so a killed build blocks nobody (lisp-workspace#228, #304).
#
#   New-LockDirectory PATH [OWNER]
#       make the directory; $true for exactly one of several callers. New-Item looks first and
#       creates then, so two callers at once both got the lock (#327); a rename is one step.
#       OWNER is a file name the directory arrives with: a lock that is never empty, since
#       outside Windows a rename may replace an empty directory.

function New-LockDirectory([string]$Path, [string]$Owner) {
  $mine = "$Path.new.$([Guid]::NewGuid().ToString('N'))"
  try {
    $null = [IO.Directory]::CreateDirectory($mine)
    if ($Owner) { [IO.File]::WriteAllText((Join-Path $mine $Owner), '') }
    [IO.Directory]::Move($mine, $Path); $true
  } catch { try { [IO.Directory]::Delete($mine, $true) } catch { }; $false }
}

function Remove-StaleLock([string]$Tool, [string]$Bin) {   # remove the lock of a build that is gone; $false when it still counts
  $lock = "$Bin.lock"
  $dir = Get-Item -LiteralPath $lock -ErrorAction SilentlyContinue
  if (-not $dir) { return $true }
  $old = $dir.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddMinutes(-30)
  $file = @(Get-ChildItem -LiteralPath $lock -Filter 'pid.*' -ErrorAction SilentlyContinue)[0]
  if ($file) {
    $id = [int]$file.Name.Substring(4)
    if (-not $old -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) { return $false }
    $taken = "$lock.taken.$PID"   # of several waiters one moves it, and only this owner's
    try { [IO.File]::Move($file.FullName, $taken) } catch { return $false }
    Remove-Item -Force -LiteralPath $taken -ErrorAction SilentlyContinue
    Remove-BuildFiles "$Bin.tmp.$id"
    [Console]::Error.WriteLine("${Tool}: the build that held $lock (pid $id) is gone; starting over")
  } elseif (-not $old) { return $false }   # no owner named (an older launcher, or just made): by age
  try { [IO.Directory]::Delete($lock); $true } catch { $false }
}

function Remove-BuildFiles([string]$Tmp) {   # the temporary executable and its sidecars
  Remove-Item -Force -LiteralPath $Tmp, "$Tmp.natives", "$Tmp.registry" -ErrorAction SilentlyContinue
}

function Invoke-WithBuildLock([string]$Tool, [string]$Bin, [scriptblock]$Work) {
  $lock = "$Bin.lock"; $tmp = "$Bin.tmp.$PID"; $owner = Join-Path $lock "pid.$PID"
  $dir = Split-Path -Parent $Bin
  try { $null = New-Item -ItemType Directory -Force -Path $dir -ErrorAction Stop } catch { [Console]::Error.WriteLine("${Tool}: cannot create $dir"); return 1 }
  while ($true) {
    if (New-LockDirectory $lock "pid.$PID") { break }
    # no lock there: the directory is not writable, waiting would never end
    if (-not (Test-Path -LiteralPath $lock -PathType Container)) { [Console]::Error.WriteLine("${Tool}: cannot write to $dir"); return 1 }
    if (Remove-StaleLock $Tool $Bin) { continue }
    [Console]::Error.WriteLine("${Tool}: waiting for another build of $Bin")
    Start-Sleep -Seconds 3
  }
  try {
    [IO.File]::WriteAllText($owner, '')
    & $Work $tmp
  } finally {   # also on Ctrl-C; a killed pwsh leaves the lock to Remove-StaleLock
    Remove-BuildFiles $tmp
    Remove-Item -Force -LiteralPath $owner -ErrorAction SilentlyContinue
    try { [IO.Directory]::Delete($lock) } catch { }
  }
}
