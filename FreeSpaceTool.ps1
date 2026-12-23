<#
.SYNOPSIS
    Free Space Tool - shows what is using the disk and what can be cleaned.
.DESCRIPTION
    Opens a window. Nothing is deleted before a restore point exists.
    -Console prints the same numbers as text. -Simulate lists what a cleanup would delete, without deleting.
.PARAMETER Console
    Prints the result in the console instead of opening the window.
.PARAMETER Simulate
    For the technician: writes a list of everything that would be deleted. Deletes nothing and creates no restore point.
.PARAMETER Items
    Items for -Simulate. The default is all of them.
.PARAMETER Language
    File of the lang folder to use. When it is not there, the first one that exists is used.
.PARAMETER Drive
    Drive to measure. The default is the Windows drive.
#>
[CmdletBinding()]
param(
    [switch]$Console,
    [switch]$Simulate,
    [ValidateSet('Temp', 'Update', 'Cache', 'Drivers', 'Logs', 'Thumbs', 'WindowsOld', 'Hibernation', 'RecycleBin', 'WinSxS', 'OldDrivers', 'OneDrive')]
    [string[]]$Items = @('Temp', 'Update', 'Cache', 'Drivers', 'Logs', 'Thumbs', 'WindowsOld', 'Hibernation', 'RecycleBin', 'WinSxS', 'OldDrivers', 'OneDrive'),
    [ValidatePattern('^[a-z]{2}-[A-Z]{2}$')][string]$Language = 'en-US',
    [ValidatePattern('^[A-Za-z]:$')][string]$Drive = $env:SystemDrive
)

$ErrorActionPreference = 'Stop'

# The .exe carries every file inside it and fills these two variables. The script version reads the files next to it.
$embedded = Get-Variable -Name FstEmbedded -ValueOnly -ErrorAction SilentlyContinue
$base = if ($embedded) { Get-Variable -Name FstExeFolder -ValueOnly } else { $PSScriptRoot }

function Read-FstFile {
    param([string]$Name)
    if ($embedded) { return $embedded[$Name] }
    [IO.File]::ReadAllText((Join-Path $base $Name), [Text.Encoding]::UTF8)
}

$Drive = $Drive.ToUpperInvariant()

function Show-FstMessage {
    param([string]$Message)
    if (($Console -or $Simulate) -and -not $embedded) { Write-Warning $Message; return }
    Add-Type -AssemblyName PresentationFramework
    $null = [Windows.MessageBox]::Show($Message, 'Free Space Tool')
}

# Each package brings only its own language.
$languages = @(if ($embedded) { $embedded.Keys | Where-Object { $_ -like 'lang\*' } } else { Get-ChildItem -LiteralPath "$base\lang" -Filter *.psd1 | ForEach-Object { "lang\$($_.Name)" } })
$languageFile = if ($languages -contains "lang\$Language.psd1") { "lang\$Language.psd1" } else { $languages[0] }
$text = & ([scriptblock]::Create((Read-FstFile $languageFile)))
$script:FstCulture = [Globalization.CultureInfo]::GetCultureInfo($text.Culture)

# Administrator permission is needed to measure the folders of every user.
$identity = New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
# The .exe always starts with it: Windows asks before opening.
if (-not $identity.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($Console) { Show-FstMessage $text.NeedAdmin; exit 1 }
    if ($Simulate) {
        $arguments = "-NoProfile -ExecutionPolicy Bypass -NoExit -Command `"& '$($PSCommandPath.Replace("'", "''"))' -Simulate -Language $Language -Items $($Items -join ',')`""
        try { Start-Process (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -Verb RunAs } catch { Show-FstMessage $text.NeedAdmin }
        exit
    }
    $arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$PSCommandPath`" -Drive $Drive -Language $Language"
    try { Start-Process (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -Verb RunAs }
    catch { Show-FstMessage $text.NeedAdmin }
    exit
}

try {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    if (-not ('FreeSpace.Scanner' -as [type])) { Add-Type -LiteralPath "$base\src\Native.cs", "$base\src\Delete.cs" }
    # These also run in the background, so their text is kept for the other runspaces.
    $script:FstSources = @(foreach ($name in 'Programs', 'CleanupItems', 'Scan', 'RestorePoint', 'Clean') { Read-FstFile "src\$name.ps1" })
    $windowSources = @(foreach ($name in 'Uninstall', 'Window', 'WindowClean') { Read-FstFile "src\$name.ps1" })
    foreach ($source in $script:FstSources + $windowSources) { . ([scriptblock]::Create($source)) }

    if ($Simulate) {
        $log = New-FstLogPath -Base $base -Kind $text.LogKindSimulation -Folder $text.LogFolder
        $state = @{ Cleaner = New-Object FreeSpace.Cleaner; Phase = ''; Item = ''; Point = $null; Result = $null }
        Invoke-FstCleanup -State $state -Drive $Drive -Items $Items -LogPath $log -Text $text -WhatIf
        "`n$($text.LogSimulation)."
        foreach ($i in $state.Result.Items) {
            $title = $text[(@($script:FstSafeItems) + @($script:FstAskItems) | Where-Object { $_.Id -eq $i.Id }).Text]
            '{0,10}  {1,7} {4}  {2} {3}' -f (Format-FstSize $i.Size), $i.Files, $title, $(if ($i.Note) { '(' + $text["Note$($i.Note)"] + ')' }), $text.Files
        }
        "`n$($text.SimulationNote)"
        $text.SimulationList -f $log
        return
    }

    if ($Console) {
        $state = @{ Scanner = New-Object FreeSpace.Scanner; Phase = ''; Result = $null }
        Invoke-FstScan -State $state -Drive $Drive -Text $text
        $late = @{}
        Invoke-FstLateScan -Late $late
        $result = $state.Result
        $size = @{ Name = $text.ColumnSize; Expression = { if ($_.Late) { $_.Size = $late[$_.Id] }; if ($_.Size -lt 0) { $text.NotAvailable } else { Format-FstSize $_.Size } } }
        $name = @{ Name = $text.ColumnItem; Expression = { if ($_.Text) { $text[$_.Text] } elseif ($_.Title) { $_.Title } else { $_.Name } } }
        $hint = @{ Name = $text.ColumnDetail; Expression = { if ($_.PSObject.Properties['LastUse']) { Format-FstLastUse $_.LastUse $text } else { $_.Hint } } }
        $text.FreeSpace -f (Format-FstSize $result.Disk.Free), $Drive
        foreach ($part in 'Categories', 'Look', 'Safe', 'Ask', 'Programs') {
            "`n== " + $text[@{ Categories = 'BarsTitle'; Look = 'LookTitle'; Safe = 'SafeTitle'; Ask = 'AskTitle'; Programs = 'ProgramsTitle' }[$part]]
            $result.$part | Format-Table $size, $name, $hint -AutoSize | Out-String -Width 160 | ForEach-Object Trim
        }
        return
    }

    $app = New-FstApp -Xaml (Read-FstFile 'src\Window.xaml') -Text $text -Drive $Drive -Base $base
    $null = $app.Ui.Window.ShowDialog()
}
catch {
    $log = Join-Path $env:TEMP ('FreeSpaceTool-error-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
    ($_ | Out-String) + $_.ScriptStackTrace | Set-Content -LiteralPath $log -Encoding UTF8
    Show-FstMessage ($text.Failed + "`n`n" + $_.Exception.Message + "`n`n" + ($text.LogSaved -f $log))
    exit 1
}
