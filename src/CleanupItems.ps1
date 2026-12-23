# Cleanup items described as DATA: to add one, add an entry here (and its text in lang\).
# This file only describes and MEASURES them. Clean.ps1 is what deletes.
#
# Paths may use %WINDIR%, %PROGRAMDATA%, %DRIVE% and %USER% (one path per user profile) and wildcards.
# Days: only files created and changed more than this many days ago. Filter: file name pattern.
# App: process that must be closed. MeasureOnly: cleaned by a Windows command instead of file by file.

$browserCaches = 'Cache', 'Code Cache', 'GPUCache'

$script:FstSafeItems = @(
    @{ Id = 'Temp'; Text = 'ItemTemp'; Paths = @(
            @{ Path = '%WINDIR%\Temp'; Days = 7 }
            @{ Path = '%USER%\AppData\Local\Temp'; Days = 7 }
        ) }
    @{ Id = 'Update'; Text = 'ItemUpdate'; Paths = @(
            @{ Path = '%WINDIR%\SoftwareDistribution\Download' }
            @{ Path = '%WINDIR%\SoftwareDistribution\DeliveryOptimization'; MeasureOnly = $true }
            @{ Path = '%WINDIR%\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache'; MeasureOnly = $true }
        ) }
    @{ Id = 'Cache'; Text = 'ItemCache'; Paths = @(
            foreach ($c in $browserCaches) {
                @{ Path = "%USER%\AppData\Local\Google\Chrome\User Data\*\$c"; App = 'chrome' }
                @{ Path = "%USER%\AppData\Local\Microsoft\Edge\User Data\*\$c"; App = 'msedge' }
                @{ Path = "%USER%\AppData\Roaming\Microsoft\Teams\$c"; App = 'Teams' }
                @{ Path = "%USER%\AppData\Local\Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\*\$c"; App = 'ms-teams' }
                @{ Path = "%USER%\AppData\Roaming\discord\$c"; App = 'Discord' }
            }
            @{ Path = '%USER%\AppData\Local\Mozilla\Firefox\Profiles\*\cache2'; App = 'firefox' }
            # Spotify: only the cache of its built-in browser. Its "Data" and "Storage" folders may hold downloaded music.
            @{ Path = '%USER%\AppData\Local\Spotify\Browser\Cache'; App = 'Spotify' }
        ) }
    # 7 days, so an installation that is still going on is left alone. C:\DRIVERS stays out: technicians keep their own files there.
    # Closed list of folders where driver installers unpack their files. Never add ProgramData\Package Cache.
    @{ Id = 'Drivers'; Text = 'ItemDrivers'; Paths = @(
            @{ Path = '%DRIVE%\NVIDIA\DisplayDriver'; Days = 7 }
            @{ Path = '%PROGRAMDATA%\NVIDIA Corporation\Downloader'; Days = 7 }
            @{ Path = '%DRIVE%\AMD'; Days = 7 }
            @{ Path = '%DRIVE%\SWSetup'; Days = 7 }
            @{ Path = '%DRIVE%\Dell\Drivers'; Days = 7 }
            @{ Path = '%DRIVE%\SWTOOLS\DRIVERS'; Days = 7 }
        ) }
    @{ Id = 'Logs'; Text = 'ItemLogs'; Paths = @(
            @{ Path = '%PROGRAMDATA%\Microsoft\Windows\WER\ReportArchive' }
            @{ Path = '%PROGRAMDATA%\Microsoft\Windows\WER\ReportQueue' }
            @{ Path = '%USER%\AppData\Local\Microsoft\Windows\WER\ReportArchive' }
            @{ Path = '%USER%\AppData\Local\Microsoft\Windows\WER\ReportQueue' }
            @{ Path = '%USER%\AppData\Local\CrashDumps' }
            @{ Path = '%WINDIR%\MEMORY.DMP' }
            @{ Path = '%WINDIR%\Minidump' }
            @{ Path = '%WINDIR%\LiveKernelReports' }
            @{ Path = '%WINDIR%\Logs\CBS'; Days = 7 }
        ) }
    @{ Id = 'Thumbs'; Text = 'ItemThumbs'; Paths = @(
            @{ Path = '%USER%\AppData\Local\Microsoft\Windows\Explorer'; Filter = 'thumbcache_*.db' }
            @{ Path = '%USER%\AppData\Local\Microsoft\Windows\Explorer'; Filter = 'iconcache_*.db' }
            @{ Path = '%USER%\AppData\Local\D3DSCache' }
            @{ Path = '%USER%\AppData\Local\NVIDIA\DXCache' }
            @{ Path = '%USER%\AppData\Local\AMD\DxCache' }
        ) }
)

$script:FstAskItems = @(
    @{ Id = 'WindowsOld'; Text = 'AskOld' }
    @{ Id = 'Hibernation'; Text = 'AskHiber' }
    @{ Id = 'RecycleBin'; Text = 'AskBin' }
    @{ Id = 'WinSxS'; Text = 'AskSxs'; Late = $true }
    @{ Id = 'OldDrivers'; Text = 'AskOldDrivers'; Late = $true }
    @{ Id = 'OneDrive'; Text = 'AskCloud' }
)

# Turns a path from the lists above into the real folders that exist on this computer.
function Resolve-FstPath {
    param([string]$Path, [string]$Drive, [object[]]$Users)

    $base = $Path.Replace('%WINDIR%', "$Drive\Windows").Replace('%PROGRAMDATA%', "$Drive\ProgramData").Replace('%DRIVE%', $Drive)
    $list = if ($base.Contains('%USER%')) { foreach ($u in $Users) { $base.Replace('%USER%', $u.Path) } } else { $base }

    foreach ($p in $list) {
        if ($p -notmatch '\*') {
            if (Test-Path -LiteralPath $p) { $p }
            continue
        }
        $head, $tail = $p -split '\\\*\\', 2
        if (-not (Test-Path -LiteralPath $head)) { continue }
        foreach ($dir in Get-ChildItem -LiteralPath $head -Directory -Force -ErrorAction SilentlyContinue) {
            if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            $full = Join-Path $dir.FullName $tail
            if (Test-Path -LiteralPath $full) { $full }
        }
    }
}

function Measure-FstSafeItem {
    param([hashtable]$Item, [string]$Drive, [object[]]$Users, [FreeSpace.Scanner]$Scanner)

    [long]$total = 0
    foreach ($spec in $Item.Paths) {
        $days = if ($spec.Days) { $spec.Days } else { 0 }
        $filter = if ($spec.Filter) { $spec.Filter } else { '*' }
        foreach ($path in Resolve-FstPath -Path $spec.Path -Drive $Drive -Users $Users) {
            $total += $Scanner.MeasurePath($path, $days, $filter).Size
        }
    }
    $total
}

# Estimates what "DISM /StartComponentCleanup" could free. The analysis does not change anything.
function Measure-FstComponentStore {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = Join-Path $env:WINDIR 'System32\Dism.exe'
    $info.Arguments = '/Online /Cleanup-Image /AnalyzeComponentStore /English'
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)
    $text = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { return $null }
    ConvertFrom-FstDismReport $text
}

function ConvertFrom-FstDismReport {
    param([string]$Text)

    $units = @{ 'bytes' = 1; 'KB' = 1KB; 'MB' = 1MB; 'GB' = 1GB }
    [double]$total = 0
    $found = $false
    foreach ($name in 'Backups and Disabled Features', 'Cache and Temporary Data') {
        if ($Text -match "$name\s*:\s*([\d.,]+)\s*(bytes|KB|MB|GB)") {
            $number = [double]::Parse($Matches[1].Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
            $total += $number * $units[$Matches[2]]
            $found = $true
        }
    }
    if ($found) { [long]$total } else { $null }
}

# Third-party driver packages that have a newer version installed and that no device uses.
function Select-FstOldDriver {
    param([object[]]$Packages, [string[]]$InUse)

    $groups = $Packages | Group-Object { '{0}|{1}|{2}' -f $_.ProviderName, $_.ClassName, (Split-Path $_.OriginalFileName -Leaf) }
    foreach ($group in $groups) {
        if ($group.Count -lt 2) { continue }
        $sorted = $group.Group | Sort-Object Date, { try { [version]$_.Version } catch { [version]'0.0' } } -Descending
        $sorted | Select-Object -Skip 1 | Where-Object { $InUse -notcontains $_.Driver }
    }
}

function Get-FstOldDriver {
    $packages = @(Get-WindowsDriver -Online -ErrorAction Stop)
    $inUse = @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop | ForEach-Object InfName | Where-Object { $_ })
    # An empty list means that Windows did not answer, not that every driver is unused.
    if ($inUse.Count -eq 0) { throw 'Drivers in use could not be read.' }
    Select-FstOldDriver -Packages $packages -InUse $inUse
}

function Measure-FstOldDrivers {
    param([FreeSpace.Scanner]$Scanner)

    [long]$total = 0
    foreach ($driver in Get-FstOldDriver) {
        $total += $Scanner.MeasurePath((Split-Path $driver.OriginalFileName -Parent), 0, '*').Size
    }
    $total
}
