# Measures the disk and prepares everything the window shows. Read-only.

function Get-FstDisk {
    param([string]$Drive)
    $info = New-Object IO.DriveInfo $Drive
    [pscustomobject]@{ Drive = $Drive; Total = $info.TotalSize; Free = $info.TotalFreeSpace; Used = $info.TotalSize - $info.TotalFreeSpace }
}

function Get-FstUser {
    param([string]$Drive)
    $root = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
    foreach ($key in Get-ChildItem -Path $root -ErrorAction SilentlyContinue) {
        if ($key.PSChildName -notmatch '^S-1-(5-21|12-1)-[\d-]+$') { continue }
        $path = [string]$key.GetValue('ProfileImagePath')
        if ($path -like "$Drive\*" -and (Test-Path -LiteralPath $path)) {
            [pscustomobject]@{ Sid = $key.PSChildName; Name = Split-Path $path -Leaf; Path = $path.TrimEnd('\') }
        }
    }
}

# Space reserved on this drive for restore points (shadow copies).
function Get-FstRestoreSpace {
    param([string]$Drive)
    try {
        $volume = Get-CimInstance Win32_Volume -Filter "DriveLetter='$Drive'" -ErrorAction Stop
        $storage = Get-CimInstance Win32_ShadowStorage -ErrorAction Stop | Where-Object { $_.DiffVolume.DeviceID -eq $volume.DeviceID }
        [long]($storage | Measure-Object AllocatedSpace -Sum).Sum
    }
    catch { [long]0 }
}

# OneDrive folders of the users that are signed in.
function Get-FstOneDriveFolder {
    foreach ($sid in Get-FstLoadedUserHive) {
        $root = "Registry::HKEY_USERS\$sid\Software\Microsoft\OneDrive\Accounts"
        foreach ($key in Get-ChildItem -Path $root -ErrorAction SilentlyContinue) {
            $folder = [string]$key.GetValue('UserFolder')
            if ($folder -and (Test-Path -LiteralPath $folder)) { $folder }
        }
    }
}

function New-FstNode {
    param([string]$Name, [object[]]$Children, [long]$Size = -1, [string]$Path)
    $node = New-Object FreeSpace.Node
    $node.Name = $Name
    if ($Path) { $node.FullPath = $Path }
    [long]$sum = 0
    foreach ($child in $Children) { if ($child) { $node.Children.Add($child); $sum += $child.Size } }
    $node.Size = if ($Size -ge 0) { $Size } else { $sum }
    $node
}

# Splits the drive into the bars of the main screen, biggest first and "Other" last.
function Get-FstCategory {
    param([object[]]$Nodes, [object[]]$RootFiles, [long]$Restore, [long]$Used, [string]$Drive, [hashtable]$Text)

    $byName = @{}
    foreach ($n in $Nodes) { $byName[$n.Name] = $n }
    $memoryNames = 'hiberfil.sys', 'pagefile.sys', 'swapfile.sys'
    $programs = @($byName['Program Files'], $byName['Program Files (x86)'] | Where-Object { $_ })

    # Both "Program Files" folders are one single bar, with their contents side by side.
    $programNode = New-FstNode $Text.CatPrograms @($programs | ForEach-Object Children | Sort-Object Size -Descending) ([long]($programs | Measure-Object Size -Sum).Sum)
    $programNode.SmallFiles = [long]($programs | Measure-Object SmallFiles -Sum).Sum

    $list = @()
    $add = {
        param($id, $title, $hint, $node)
        if ($node -and $node.Size -ge 10MB) { [pscustomobject]@{ Id = $id; Title = $title; Hint = $hint; Node = $node; Size = $node.Size } }
    }
    $list += & $add 'Programs' $Text.CatPrograms $Text.CatProgramsHint $programNode
    $list += & $add 'Users' $Text.CatUsers $Text.CatUsersHint $byName['Users']
    $list += & $add 'Windows' $Text.CatWindows $Text.CatWindowsHint $byName['Windows']
    $list += & $add 'WindowsOld' $Text.CatOld $Text.CatOldHint $byName['Windows.old']
    $list += & $add 'ProgramData' $Text.CatData $Text.CatDataHint $byName['ProgramData']
    $list += & $add 'RecycleBin' $Text.CatBin $Text.CatBinHint $byName['$Recycle.Bin']
    $list += & $add 'Memory' $Text.CatMemory $Text.CatMemoryHint (New-FstNode $Text.CatMemory @($RootFiles | Where-Object { $memoryNames -contains $_.Name }))
    $list += & $add 'Restore' $Text.CatRestore $Text.CatRestoreHint (New-FstNode $Text.CatRestore @() $Restore)

    $known = 'Program Files', 'Program Files (x86)', 'Users', 'Windows', 'Windows.old', 'ProgramData', '$Recycle.Bin'
    $rest = @()
    foreach ($n in $Nodes) {
        if ($known -contains $n.Name) { if ($n.Size -lt 10MB) { $rest += $n }; continue }
        if ($n.Size -ge 1GB) { $list += & $add 'Folder' $n.Name ($Text.CatFolderHint -f $Drive) $n } else { $rest += $n }
    }
    $rest += @($RootFiles | Where-Object { $memoryNames -notcontains $_.Name })

    [long]$sum = ($list | Measure-Object Size -Sum).Sum + ($rest | Measure-Object Size -Sum).Sum
    if ($Used - $sum -gt 10MB) { $rest += New-FstNode $Text.Unread @() ($Used - $sum) }

    $list | Sort-Object Size -Descending
    & $add 'Other' $Text.CatOther $Text.CatOtherHint (New-FstNode $Text.CatOther @($rest | Sort-Object Size -Descending))
}

# Big things that belong to the user: the tool shows them and never deletes them.
function Get-FstThingToLook {
    param([object[]]$Users, [scriptblock]$FindNode, [object[]]$LargeFiles, [string]$CurrentUser, [hashtable]$Text, [long]$Minimum = 200MB, [int]$First = 8)

    $found = @()
    $add = {
        param($title, $hint, $path, $size, $isFile)
        [pscustomobject]@{ Title = $title; Hint = $hint; Path = $path; Size = [long]$size; IsFile = [bool]$isFile }
    }
    foreach ($user in $Users) {
        # Someone else's profile is shown as a single line. The bars show what is inside it.
        if ($user.Name -ne $CurrentUser) {
            $node = & $FindNode $user.Path
            if ($node) { $found += & $add $Text.LookProfile $user.Name $user.Path $node.Size $false }
            continue
        }
        $cloud = @(Get-ChildItem -LiteralPath $user.Path -Directory -Filter 'OneDrive*' -Force -ErrorAction SilentlyContinue | ForEach-Object FullName)
        $bases = @($user.Path) + $cloud
        $places = @(
            @{ Title = $Text.LookDownloads; Paths = @("$($user.Path)\Downloads") }
            @{ Title = $Text.LookVideos; Paths = @(foreach ($b in $bases) { "$b\Videos"; "$b\Vídeos" }) }
            @{ Title = $Text.LookDesktop; Paths = @(foreach ($b in $bases) { "$b\Desktop"; "$b\Área de Trabalho" }) }
            @{ Title = $Text.LookPhone; Paths = @("$($user.Path)\AppData\Roaming\Apple Computer\MobileSync\Backup", "$($user.Path)\Apple\MobileSync\Backup") }
            @{ Title = $Text.LookWhatsApp; Paths = @("$($user.Path)\AppData\Local\Packages\5319275A.WhatsAppDesktop_cv1g1gvanyjgm") }
        )
        foreach ($place in $places) {
            foreach ($path in $place.Paths) {
                $node = & $FindNode $path
                if ($node) { $found += & $add $place.Title $user.Name $path $node.Size $false }
            }
        }
    }
    foreach ($file in $LargeFiles) {
        if ($file.FullPath -notmatch '^[A-Za-z]:\\Users\\([^\\]+)\\') { continue }
        $owner = $Matches[1]
        if ($file.FullPath -match '\\AppData\\Local\\Temp\\|\\[^\\]*Cache[^\\]*\\') { continue }
        # Files inside a place that is already listed would show up twice.
        $covered = $found | Where-Object { -not $_.IsFile -and $file.FullPath.StartsWith($_.Path + '\', [StringComparison]::OrdinalIgnoreCase) }
        $title = if ($file.Name -match '\.(pst|ost)$') { $Text.LookOutlook } else { $file.Name }
        if (-not $covered) { $found += & $add $title "$owner, $(Split-Path (Split-Path $file.FullPath -Parent) -Leaf)" $file.FullPath $file.Size $true }
    }
    $found | Where-Object Size -GE $Minimum | Sort-Object Size -Descending | Select-Object -First $First
}

# Name of the person using the computer, even when another account gave the administrator permission.
function Get-FstCurrentUser {
    try {
        $name = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).UserName
        if ($name) { return ($name -split '\\')[-1] }
    }
    catch { }
    $env:USERNAME
}

function Invoke-FstScan {
    param([hashtable]$State, [string]$Drive, [hashtable]$Text)

    $scanner = $State.Scanner
    $disk = Get-FstDisk -Drive $Drive
    $State.Disk = $disk
    $State.Phase = 'PhaseDisk'

    $root = $scanner.ListRoot("$Drive\")
    $folders = @($root.Children | Where-Object { -not $_.IsFile -and $_.Name -ne 'System Volume Information' } | ForEach-Object FullPath)
    $nodes = @($scanner.ScanMany([string[]]$folders))
    if ($scanner.Cancel) { return }
    $files = @($root.Children | Where-Object IsFile)
    $restore = Get-FstRestoreSpace -Drive $Drive

    $find = { param($path) foreach ($n in $nodes) { $hit = $n.Find($path); if ($hit) { return $hit } } }.GetNewClosure()

    $State.Phase = 'PhaseItems'
    $users = @(Get-FstUser -Drive $Drive)
    $safe = foreach ($item in $script:FstSafeItems) {
        if ($scanner.Cancel) { return }
        [pscustomobject]@{ Id = $item.Id; Text = $item.Text; Size = [long](Measure-FstSafeItem -Item $item -Drive $Drive -Users $users -Scanner $scanner) }
    }
    [long]$cloud = 0
    foreach ($folder in @(Get-FstOneDriveFolder | Sort-Object -Unique)) {
        $copies = New-Object FreeSpace.CloudCopies
        # Windows versions without "Files On-Demand" do not have what this needs.
        try { $copies.Run($folder, $false); $cloud += $copies.Bytes } catch { $cloud += 0 }
    }
    $sizes = @{
        WindowsOld  = [long](& $find "$Drive\Windows.old").Size
        RecycleBin  = [long](& $find "$Drive\`$Recycle.Bin").Size
        Hibernation = [long]($files | Where-Object Name -EQ 'hiberfil.sys' | Measure-Object Size -Sum).Sum
        OneDrive    = $cloud
    }
    $ask = foreach ($item in $script:FstAskItems) {
        [pscustomobject]@{ Id = $item.Id; Text = $item.Text; Late = [bool]$item.Late; Size = [long]$sizes[$item.Id] }
    }

    if ($scanner.Cancel) { return }
    $State.Phase = 'PhasePrograms'
    $programs = @(Get-FstBigProgram -Drive $Drive -FindNode $find)
    $look = @(Get-FstThingToLook -Users $users -FindNode $find -LargeFiles $scanner.LargeFiles.ToArray() -CurrentUser (Get-FstCurrentUser) -Text $Text)
    if ($scanner.Cancel) { return }

    $State.Result = [pscustomobject]@{
        Disk       = $disk
        Categories = @(Get-FstCategory -Nodes $nodes -RootFiles $files -Restore $restore -Used $disk.Used -Drive $Drive -Text $Text)
        Safe       = @($safe)
        Ask        = @($ask)
        Programs   = $programs
        Look       = $look
        Denied     = $scanner.Denied
    }
}

# Slow measures. They run once, after the window is already showing the results.
function Invoke-FstLateScan {
    param([hashtable]$Late)

    $measures = [ordered]@{
        OldDrivers = { Measure-FstOldDrivers -Scanner (New-Object FreeSpace.Scanner) }
        WinSxS     = { Measure-FstComponentStore }
    }
    foreach ($id in $measures.Keys) {
        try { $value = & $measures[$id] } catch { $value = $null }
        # -1 means "could not be measured".
        $Late[$id] = if ($null -eq $value) { [long]-1 } else { [long]$value }
    }
}

# ---- Text helpers ----

function Format-FstSize {
    param([long]$Bytes, [switch]$Whole)
    $culture = if ($script:FstCulture) { $script:FstCulture } else { [Globalization.CultureInfo]::InvariantCulture }
    if ($Bytes -ge 1GB) {
        $gb = $Bytes / 1GB
        $format = if ($Whole -and $gb -ge 10) { '0' } else { '0.0' }
        return $gb.ToString($format, $culture) + ' GB'
    }
    if ($Bytes -ge 1MB) { return ($Bytes / 1MB).ToString('0', $culture) + ' MB' }
    if ($Bytes -gt 0) { return '< 1 MB' }
    '0 MB'
}

function Format-FstLastUse {
    param([object]$Date, [hashtable]$Text, [datetime]$Now = (Get-Date))
    if (-not $Date) { return $Text.NoEstimate }
    $days = [int][Math]::Floor(($Now - [datetime]$Date).TotalDays)
    $when = if ($days -lt 1) { $Text.Today }
    elseif ($days -eq 1) { $Text.DayAgo }
    elseif ($days -lt 30) { $Text.DaysAgo -f $days }
    elseif ($days -lt 60) { $Text.MonthAgo }
    elseif ($days -lt 365) { $Text.MonthsAgo -f [int][Math]::Floor($days / 30.4) }
    elseif ($days -lt 730) { $Text.YearAgo }
    else { $Text.YearsAgo -f [int][Math]::Floor($days / 365) }
    $Text.LastUse -f $when
}
