# Installed programs, their size and an ESTIMATE of when each one was last used. Read-only.

$script:FstGenericExe = '^(unins|setup|install|update|crash|helper|launcher$|report|repair|vcredist|dotnet)'

# SIDs of the user profiles whose registry is loaded (users that are signed in).
function Get-FstLoadedUserHive {
    Get-ChildItem -Path Registry::HKEY_USERS -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' } |
        ForEach-Object { $_.PSChildName }
}

function ConvertFrom-FstRot13 {
    param([string]$Text)
    $chars = $Text.ToCharArray()
    for ($i = 0; $i -lt $chars.Length; $i++) {
        $c = [int]$chars[$i]
        if ($c -ge 65 -and $c -le 90) { $chars[$i] = [char](65 + ($c - 65 + 13) % 26) }
        elseif ($c -ge 97 -and $c -le 122) { $chars[$i] = [char](97 + ($c - 97 + 13) % 26) }
    }
    -join $chars
}

# UserAssist: programs opened from the Start menu, taskbar or Explorer, per signed-in user.
function Get-FstUserAssist {
    param([string]$Drive)

    $folders = @{
        '{6D809377-6AF0-444B-8957-A3773F02200E}' = "$Drive\Program Files"
        '{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}' = "$Drive\Program Files (x86)"
        '{F38BF404-1D43-42F2-9305-67DE0B28FC23}' = "$Drive\Windows"
        '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}' = "$Drive\Windows\System32"
    }
    foreach ($sid in Get-FstLoadedUserHive) {
        $root = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\UserAssist"
        foreach ($key in Get-ChildItem -Path $root -ErrorAction SilentlyContinue) {
            $count = Get-Item -LiteralPath "$($key.PSPath)\Count" -ErrorAction SilentlyContinue
            if (-not $count) { continue }
            foreach ($name in $count.GetValueNames()) {
                $data = $count.GetValue($name)
                if ($data -isnot [byte[]] -or $data.Length -lt 68) { continue }
                $ticks = [BitConverter]::ToInt64($data, 60)
                if ($ticks -le 0) { continue }
                $path = ConvertFrom-FstRot13 $name
                if ($path -match '^(\{[0-9A-Fa-f-]{36}\})(.*)$' -and $folders[$Matches[1]]) { $path = $folders[$Matches[1]] + $Matches[2] }
                try { [pscustomobject]@{ Path = $path; Date = [DateTime]::FromFileTime($ticks) } } catch { continue }
            }
        }
    }
}

# Prefetch: last time each .exe ran, for the whole computer. May be turned off or incomplete.
function Get-FstPrefetch {
    param([string]$Drive)

    $map = @{}
    foreach ($file in Get-ChildItem -LiteralPath "$Drive\Windows\Prefetch" -Filter *.pf -Force -ErrorAction SilentlyContinue) {
        if ($file.Name -notmatch '^(.+\.EXE)-[0-9A-F]+\.pf$') { continue }
        $exe = $Matches[1]
        if (-not $map[$exe] -or $map[$exe] -lt $file.LastWriteTime) { $map[$exe] = $file.LastWriteTime }
    }
    $map
}

function Get-FstInstalledProgram {
    $roots = @('Registry::HKEY_LOCAL_MACHINE\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'Registry::HKEY_LOCAL_MACHINE\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall')
    foreach ($sid in Get-FstLoadedUserHive) { $roots += "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Uninstall" }

    $seen = @{}
    foreach ($root in $roots) {
        foreach ($key in Get-ChildItem -Path $root -ErrorAction SilentlyContinue) {
            $name = [string]$key.GetValue('DisplayName')
            $command = [string]$key.GetValue('UninstallString')
            if (-not $name -or -not $command -or $key.GetValue('SystemComponent') -eq 1 -or $key.GetValue('ParentKeyName')) { continue }
            if ($seen[$name]) { continue }
            $seen[$name] = $true
            $kb = $key.GetValue('EstimatedSize')
            [pscustomobject]@{
                Name      = $name
                Location  = ([string]$key.GetValue('InstallLocation')).Trim(' "').TrimEnd('\')
                Icon      = (([string]$key.GetValue('DisplayIcon')) -replace ',\s*-?\d+$', '').Trim(' "')
                Size      = if ($kb) { [long]$kb * 1KB } else { [long]0 }
                Uninstall = $command
                PerUser   = $root -like '*HKEY_USERS*'
                LastUse   = $null
            }
        }
    }
}

# A program folder is trusted only when it belongs to that program alone, not to a shared folder.
function Test-FstProgramFolder {
    param([string]$Path, [string]$Drive)

    if ($Path -notmatch '^[A-Za-z]:\\.+') { return $false }
    $shared = "$Drive\Program Files", "$Drive\Program Files (x86)", "$Drive\Windows", "$Drive\Windows\System32", "$Drive\ProgramData", "$Drive\Users",
    "$Drive\Program Files\Common Files", "$Drive\Program Files (x86)\Common Files"
    if ($shared -contains $Path -or $Path -like "$Drive\Windows\*" -or $Path -match '^[A-Za-z]:\\Users\\[^\\]+(\\AppData(\\[^\\]+)?)?$') { return $false }
    Test-Path -LiteralPath $Path -PathType Container
}

function Get-FstProgramExe {
    param([object]$Program, [bool]$HasFolder)

    $names = @()
    if ($Program.Icon -match '\\([^\\]+\.exe)$') { $names += $Matches[1] }
    if ($HasFolder) {
        $names += Get-ChildItem -LiteralPath $Program.Location -Filter *.exe -ErrorAction SilentlyContinue | Select-Object -First 40 | ForEach-Object Name
        $names += Get-ChildItem -LiteralPath $Program.Location -Directory -ErrorAction SilentlyContinue | Select-Object -First 40 |
            ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Filter *.exe -ErrorAction SilentlyContinue | Select-Object -First 20 } | ForEach-Object Name
    }
    $names | Where-Object { [IO.Path]::GetFileNameWithoutExtension($_) -notmatch $script:FstGenericExe } | Sort-Object -Unique
}

function Get-FstLastUse {
    param([object]$Program, [bool]$HasFolder, [object[]]$UserAssist, [hashtable]$Prefetch)

    $dates = @()
    foreach ($entry in $UserAssist) {
        $shortcut = $entry.Path -match '\\([^\\]+)\.lnk$' -and $Matches[1] -eq $Program.Name
        $inside = $HasFolder -and $entry.Path.StartsWith($Program.Location + '\', [StringComparison]::OrdinalIgnoreCase)
        if ($shortcut -or $inside -or ($Program.Icon -and $entry.Path -eq $Program.Icon)) { $dates += $entry.Date }
    }
    foreach ($exe in Get-FstProgramExe -Program $Program -HasFolder $HasFolder) {
        # Prefetch keeps only the first 29 characters of the name.
        $key = $exe.ToUpperInvariant()
        if ($Prefetch[$key]) { $dates += $Prefetch[$key] }
    }
    $dates | Sort-Object -Descending | Select-Object -First 1
}

function Get-FstBigProgram {
    param([string]$Drive, [scriptblock]$FindNode, [long]$Minimum = 500MB, [int]$First = 6)

    $programs = foreach ($program in Get-FstInstalledProgram) {
        $hasFolder = Test-FstProgramFolder -Path $program.Location -Drive $Drive
        if ($hasFolder) {
            $node = & $FindNode $program.Location
            if ($node -and $node.Size -gt 0) { $program.Size = $node.Size }
        }
        if ($program.Size -ge $Minimum) { $program | Add-Member HasFolder $hasFolder -PassThru }
    }
    $programs = @($programs | Sort-Object Size -Descending | Select-Object -First $First)
    if ($programs.Count -eq 0) { return }

    $assist = @(Get-FstUserAssist -Drive $Drive)
    $prefetch = Get-FstPrefetch -Drive $Drive
    foreach ($program in $programs) {
        $program.LastUse = Get-FstLastUse -Program $program -HasFolder $program.HasFolder -UserAssist $assist -Prefetch $prefetch
        $program
    }
}
