# Cleans the chosen items. Every function that changes something supports -WhatIf (simulation).

# Every external program goes through here, so the simulation also covers them. Returns the exit code.
function Invoke-FstExternal {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$File, [string]$Arguments, [int]$TimeoutMinutes = 120)

    $path = Join-Path $env:WINDIR "System32\$File"
    if (-not $PSCmdlet.ShouldProcess("$File $Arguments", 'Run')) { return 0 }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $path
    $info.Arguments = $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($info)
    # It is never killed half way: stopping a Windows tool in the middle is worse than waiting.
    if (-not $process.WaitForExit($TimeoutMinutes * 60000)) { return -1 }
    $process.ExitCode
}

function Test-FstRebootPending {
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
}

# Apps from the cache list that are open now, in any user's session.
function Get-FstOpenApp {
    $names = @($script:FstSafeItems | ForEach-Object { $_.Paths } | ForEach-Object { $_.App } | Where-Object { $_ } | Sort-Object -Unique)
    @(Get-Process -Name $names -ErrorAction SilentlyContinue | ForEach-Object ProcessName | Sort-Object -Unique)
}

# Second lock: even with a mistake in the item list, these places are refused.
function Set-FstForbidden {
    param([FreeSpace.Cleaner]$Cleaner, [string]$Drive, [object[]]$Users)
    $inside = "$Drive\Windows\Installer", "$Drive\Windows\System32", "$Drive\Windows\SysWOW64", "$Drive\Windows\WinSxS", "$Drive\Windows\Fonts",
    "$Drive\Program Files", "$Drive\Program Files (x86)", "$Drive\ProgramData\Package Cache", "$Drive\System Volume Information", "$Drive\Boot", "$Drive\Recovery"
    $exact = @("$Drive\Windows", "$Drive\Users", "$Drive\ProgramData")
    foreach ($u in $Users) {
        $exact += $u.Path
        foreach ($name in 'Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music') { $inside += "$($u.Path)\$name" }
        $exact += "$($u.Path)\AppData\Local", "$($u.Path)\AppData\Roaming"
    }
    $Cleaner.Forbid([string[]]$inside, [string[]]$exact)
}

function Clear-FstFolder {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Path, [int]$Days, [string]$Filter = '*', [FreeSpace.Cleaner]$Cleaner)
    $real = $PSCmdlet.ShouldProcess($Path, 'Delete contents')
    $Cleaner.Delete($Path, $Days, $Filter, -not $real)
}

# Stops the update services while their downloads are deleted, and starts again the ones that were running.
function Clear-FstUpdate {
    [CmdletBinding(SupportsShouldProcess)]
    param([hashtable]$Item, [string]$Drive, [object[]]$Users, [FreeSpace.Cleaner]$Cleaner)

    $running = @(Get-Service -Name wuauserv, bits -ErrorAction SilentlyContinue | Where-Object Status -EQ 'Running')
    try {
        foreach ($service in $running) {
            if (-not $PSCmdlet.ShouldProcess($service.Name, 'Stop service')) { continue }
            $service.Stop()
            $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
        }
        Clear-FstPathList -Item $Item -Drive $Drive -Users $Users -Cleaner $Cleaner
    }
    finally {
        foreach ($service in $running) {
            if ($PSCmdlet.ShouldProcess($service.Name, 'Start service')) { try { $service.Start() } catch { Write-Verbose "$_" } }
        }
    }
    if ((Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) -and $PSCmdlet.ShouldProcess('Delivery Optimization cache', 'Delete')) {
        $null = Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue
    }
}

function Clear-FstPathList {
    [CmdletBinding(SupportsShouldProcess)]
    param([hashtable]$Item, [string]$Drive, [object[]]$Users, [FreeSpace.Cleaner]$Cleaner)

    $open = @()
    foreach ($spec in $Item.Paths) {
        if ($spec.MeasureOnly) { continue }
        foreach ($path in Resolve-FstPath -Path $spec.Path -Drive $Drive -Users $Users) {
            if ($Cleaner.Cancel) { return }
            # Checked right before deleting: the app may have been opened again.
            if ($spec.App -and (Get-Process -Name $spec.App -ErrorAction SilentlyContinue)) { $open += $spec.App; continue }
            $days = if ($spec.Days) { $spec.Days } else { 0 }
            $filter = if ($spec.Filter) { $spec.Filter } else { '*' }
            Clear-FstFolder -Path $path -Days $days -Filter $filter -Cleaner $Cleaner
        }
    }
    if ($open) { 'OpenApp' }
}

function Clear-FstRecycleBin {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Drive, [FreeSpace.Cleaner]$Cleaner)
    foreach ($folder in Get-ChildItem -LiteralPath "$Drive\`$Recycle.Bin" -Directory -Force -ErrorAction SilentlyContinue) {
        if ($folder.Name -notmatch '^S-1-[\d-]+$' -or $folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        Clear-FstFolder -Path $folder.FullName -Days 0 -Cleaner $Cleaner
    }
}

# Uses the Windows Disk Cleanup with ONLY its "Previous Installations" option turned on.
function Clear-FstWindowsOld {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Drive)

    # Disk Cleanup looks at every drive: do not touch another Windows installed in this computer.
    foreach ($other in [IO.DriveInfo]::GetDrives()) {
        if ($other.DriveType -eq 'Fixed' -and $other.Name -ne "$Drive\" -and (Test-Path -LiteralPath "$($other.Name)Windows.old")) { return 'OtherWindowsOld' }
    }
    $flag = 'StateFlags7319'
    $caches = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
    $key = "$caches\Previous Installations"
    if (-not (Test-Path $key)) { return 'Failed' }
    foreach ($entry in Get-ChildItem $caches) {
        if ($null -ne $entry.GetValue($flag)) { return 'Failed' }
    }
    try {
        if ($PSCmdlet.ShouldProcess($key, "Set $flag")) { $null = New-ItemProperty -Path $key -Name $flag -Value 2 -PropertyType DWord -Force -ErrorAction Stop }
        $null = Invoke-FstExternal -File 'cleanmgr.exe' -Arguments '/sagerun:7319' -TimeoutMinutes 60
    }
    finally {
        if ($PSCmdlet.ShouldProcess($key, "Remove $flag")) { Remove-ItemProperty -Path $key -Name $flag -ErrorAction SilentlyContinue }
    }
    if (-not $WhatIfPreference -and (Test-Path -LiteralPath "$Drive\Windows.old")) { 'Partial' }
}

function Disable-FstHibernation {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if ((Invoke-FstExternal -File 'powercfg.exe' -Arguments '/hibernate off') -ne 0) { 'Failed' }
}

# Without /ResetBase, so the updates installed today can still be uninstalled.
function Clear-FstComponentStore {
    [CmdletBinding(SupportsShouldProcess)]
    param()
    $code = Invoke-FstExternal -File 'Dism.exe' -Arguments '/Online /Cleanup-Image /StartComponentCleanup /Quiet /NoRestart'
    if ($code -ne 0 -and $code -ne 3010) { 'Failed' }
}

# Without /force and /uninstall: Windows itself refuses to remove a driver that is in use.
function Remove-FstOldDriver {
    [CmdletBinding(SupportsShouldProcess)]
    param([FreeSpace.Cleaner]$Cleaner)
    $failed = $false
    foreach ($driver in Get-FstOldDriver) {
        if ($Cleaner.Cancel) { return }
        if ($driver.Driver -notmatch '^oem\d+\.inf$') { continue }
        $code = Invoke-FstExternal -File 'pnputil.exe' -Arguments "/delete-driver $($driver.Driver)" -TimeoutMinutes 10
        if ($Cleaner.Log) { $Cleaner.Log.WriteLine("DRIVER`t$(if ($WhatIfPreference) { $Cleaner.Words.LogSimulated } else { $Cleaner.Words.LogCode -f $code })`t$($driver.Driver) $($driver.ProviderName) $($driver.Version)") }
        if ($code -ne 0) { $failed = $true }
    }
    if ($failed) { 'Partial' }
}

function Clear-FstCloudCopy {
    [CmdletBinding(SupportsShouldProcess)]
    param([FreeSpace.Cleaner]$Cleaner)
    # Without OneDrive running nobody would free the space or download the files again.
    if (-not (Get-Process -Name OneDrive -ErrorAction SilentlyContinue)) { return 'CloudClosed' }
    foreach ($folder in @(Get-FstOneDriveFolder | Sort-Object -Unique)) {
        $cloud = New-Object FreeSpace.CloudCopies
        $cloud.Log = $Cleaner.Log
        $cloud.Words = $Cleaner.Words
        $cloud.Run($folder, $PSCmdlet.ShouldProcess($folder, 'Keep only in the cloud'))
        $Cleaner.Bytes += $cloud.Bytes
        $Cleaner.Files += $cloud.Files
    }
    'CloudLater'
}

# Cleans one item and tells how it went.
function Invoke-FstCleanItem {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Id, [string]$Drive, [object[]]$Users, [FreeSpace.Cleaner]$Cleaner)

    $bytes = $Cleaner.Bytes; $files = $Cleaner.Files; $skipped = $Cleaner.Skipped
    $free = (Get-FstDisk -Drive $Drive).Free
    $note = $null; $message = $null
    $Cleaner.Log.WriteLine("`r`n== $Id")
    try {
        $item = $script:FstSafeItems | Where-Object { $_.Id -eq $Id }
        $note = if ('Update', 'WinSxS' -contains $Id -and (Test-FstRebootPending)) { 'RebootFirst' }
        elseif ($Id -eq 'Update') { Clear-FstUpdate -Item $item -Drive $Drive -Users $Users -Cleaner $Cleaner }
        elseif ($item) { Clear-FstPathList -Item $item -Drive $Drive -Users $Users -Cleaner $Cleaner }
        elseif ($Id -eq 'RecycleBin') { Clear-FstRecycleBin -Drive $Drive -Cleaner $Cleaner }
        elseif ($Id -eq 'WindowsOld') { Clear-FstWindowsOld -Drive $Drive }
        elseif ($Id -eq 'Hibernation') { Disable-FstHibernation }
        elseif ($Id -eq 'WinSxS') { Clear-FstComponentStore }
        elseif ($Id -eq 'OldDrivers') { Remove-FstOldDriver -Cleaner $Cleaner }
        elseif ($Id -eq 'OneDrive') { Clear-FstCloudCopy -Cleaner $Cleaner }
        else { throw "Unknown item: $Id" }
    }
    catch { $note = 'Failed'; $message = $_.Exception.Message }
    $note = @($note)[-1]

    # Items cleaned by Windows tools are measured by the free space of the disk.
    [long]$size = $Cleaner.Bytes - $bytes
    if ('WindowsOld', 'Hibernation', 'WinSxS', 'OldDrivers' -contains $Id) { $size = [Math]::Max(0, (Get-FstDisk -Drive $Drive).Free - $free) }
    $result = [pscustomobject]@{ Id = $Id; Size = $size; Files = $Cleaner.Files - $files; Skipped = $Cleaner.Skipped - $skipped; Note = $note; Message = $message }
    $Cleaner.Log.WriteLine(('-- ' + ($Cleaner.Words.LogItem -f $Id, [Math]::Round($size / 1MB), $result.Files, $result.Skipped) + " $note $message"))
    $result
}

# The whole cleanup: restore point first, then each item. Without the point nothing is deleted.
function Invoke-FstCleanup {
    [CmdletBinding(SupportsShouldProcess)]
    param([hashtable]$State, [string]$Drive, [string[]]$Items, [string]$LogPath, [hashtable]$Text)

    $cleaner = $State.Cleaner
    $cleaner.Words = $Text
    $results = @()
    $before = (Get-FstDisk -Drive $Drive).Free
    $users = @(Get-FstUser -Drive $Drive)
    Set-FstForbidden -Cleaner $cleaner -Drive $Drive -Users $users
    # Quick items first, the long Windows tools at the end.
    $order = @($script:FstSafeItems | ForEach-Object { $_.Id }) + 'RecycleBin', 'Hibernation', 'OneDrive', 'OldDrivers', 'WindowsOld', 'WinSxS'
    $list = @($order | Where-Object { $Items -contains $_ })

    $cleaner.Log = New-Object IO.StreamWriter $LogPath, $false, (New-Object Text.UTF8Encoding $true)
    try {
        $mode = if ($WhatIfPreference) { $Text.LogSimulation } else { $Text.LogCleanup }
        $cleaner.Log.WriteLine("Free Space Tool - $mode - $(Get-Date -Format $Text.LogDate)")
        $cleaner.Log.WriteLine($Text.LogItems -f ($list -join ', '))

        $State.Phase = 'PhasePoint'
        $failure = $null
        if (-not ($State.Point -and (Test-FstPoint $State.Point))) {
            $State.Point = $null
            try { $State.Point = New-FstRestorePoint -Drive $Drive } catch { $failure = $_.Exception.Message }

            # The only exception: a disk too full for the point. Only temporary files older than 7 days, then try again.
            if ($failure -and $before -lt 3GB -and $list -contains 'Temp' -and -not $cleaner.Cancel) {
                $cleaner.Log.WriteLine($Text.LogNoSpace -f $failure)
                $State.Item = 'Temp'; $State.Phase = 'PhaseClean'
                $results += Invoke-FstCleanItem -Id 'Temp' -Drive $Drive -Users $users -Cleaner $cleaner
                $list = @($list | Where-Object { $_ -ne 'Temp' })
                $State.Phase = 'PhasePoint'
                $failure = $null
                try { $State.Point = New-FstRestorePoint -Drive $Drive } catch { $failure = $_.Exception.Message }
            }
        }
        if ($failure) { $cleaner.Log.WriteLine($Text.LogNoPoint -f $failure) }
        elseif (-not $WhatIfPreference) { $cleaner.Log.WriteLine($Text.LogPoint -f $State.Point) }

        if (-not $failure) {
            foreach ($id in $list) {
                if ($cleaner.Cancel) { break }
                $State.Item = $id
                $State.Phase = 'PhaseClean'
                $results += Invoke-FstCleanItem -Id $id -Drive $Drive -Users $users -Cleaner $cleaner
            }
        }
        $after = (Get-FstDisk -Drive $Drive).Free
        $cleaner.Log.WriteLine("`r`n" + ($Text.LogFree -f [Math]::Round($before / 1GB, 2), [Math]::Round($after / 1GB, 2)))
        if ($cleaner.Cancel) { $cleaner.Log.WriteLine($Text.LogCancelled) }
        $State.Result = [pscustomobject]@{ Before = $before; After = $after; Items = $results; PointFailure = $failure; Cancelled = $cleaner.Cancel; Log = $LogPath }
    }
    finally { $cleaner.Log.Dispose(); $cleaner.Log = $null }
}

function New-FstLogPath {
    param([string]$Base, [string]$Kind, [string]$Folder)
    $name = "$Kind-{0:yyyyMMdd-HHmmss}.txt" -f (Get-Date)
    foreach ($folder in "$Base\$Folder", $env:TEMP) {
        try {
            if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -ErrorAction Stop }
            [IO.File]::WriteAllText("$folder\$name", '')
            return "$folder\$name"
        }
        catch { continue }
    }
}
