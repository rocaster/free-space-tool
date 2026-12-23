# The window: shows what Scan.ps1 measured. What happens after "Clean" and "Uninstall" is in WindowClean.ps1.

function Get-FstWindow {
    param([string]$Xaml, [hashtable]$Text)

    foreach ($key in $Text.Keys) { $xaml = $xaml.Replace("{{$key}}", [Security.SecurityElement]::Escape($Text[$key])) }
    $window = [Windows.Markup.XamlReader]::Parse($xaml)
    $ui = @{ Window = $window }
    foreach ($match in [regex]::Matches($xaml, 'x:Name="(\w+)"')) {
        $name = $match.Groups[1].Value
        $element = $window.FindName($name)
        if ($element) { $ui[$name] = $element }
    }
    $ui
}

# Runs a function of the measuring files in the background, so the window never freezes.
function Start-FstBackground {
    param([string]$Command, [hashtable]$Arguments)

    $runspace = [Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
    $runspace.Open()
    $shell = [Management.Automation.PowerShell]::Create()
    $shell.Runspace = $runspace
    foreach ($source in $script:FstSources) { $null = $shell.AddScript($source).AddStatement() }
    $null = $shell.AddCommand($Command)
    foreach ($name in $Arguments.Keys) { $null = $shell.AddParameter($name, $Arguments[$name]) }
    [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
}

# Closes a background task and returns the error that stopped it, if any.
function Stop-FstBackground {
    param([object]$Task)
    $failure = $null
    try { $null = $Task.Shell.EndInvoke($Task.Handle) } catch { $failure = $_.Exception.GetBaseException().Message }
    $Task.Shell.Runspace.Dispose()
    $Task.Shell.Dispose()
    $failure
}

function New-FstRow {
    param([hashtable]$Values)
    $row = New-Object FreeSpace.Row
    foreach ($name in $Values.Keys) { $row.$name = $Values[$name] }
    $row
}

function Show-FstScanView {
    param([hashtable]$App)
    $ui = $App.Ui
    $ui.ScanTitle.Text = $App.Text.ScanTitle -f $App.Drive
    $ui.ScanPhase.Text = $App.Text.PhaseDisk
    $ui.ScanFiles.Text = ''
    $ui.ScanFolder.Text = ''
    $ui.ScanBar.Value = 0
    $ui.ScanBar.Visibility = 'Visible'
    $ui.CancelButton.Content = $App.Text.Cancel
    $ui.CancelButton.IsEnabled = $true
    $ui.ScanView.Visibility = 'Visible'
}

function Start-FstWindowScan {
    param([hashtable]$App)
    if ($App.Task -or $App.CleanTask -or $App.Dialog) { return }
    $App.Ui.NoticeText.Text = $App.Text.PointNotice
    Show-FstScanView $App
    $App.State = [hashtable]::Synchronized(@{ Scanner = New-Object FreeSpace.Scanner; Phase = 'PhaseDisk'; Disk = $null; Result = $null })
    $App.Task = Start-FstBackground 'Invoke-FstScan' @{ State = $App.State; Drive = $App.Drive; Text = $App.Text }
}

# Called a few times per second while something is being measured.
function Update-FstWindow {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text; $state = $App.State

    if ($App.Task) {
        $scanner = $state.Scanner
        $ui.ScanPhase.Text = $text[$state.Phase]
        $ui.ScanFiles.Text = $text.ScanFiles -f $scanner.Files.ToString('N0', $App.Culture)
        $ui.ScanFolder.Text = $scanner.Current
        if ($state.Disk -and $state.Disk.Used -gt 0) { $ui.ScanBar.Value = [Math]::Min(0.98, $scanner.Bytes / $state.Disk.Used) }

        if ($App.Task.Handle.IsCompleted) {
            $failure = Stop-FstBackground $App.Task
            $App.Task = $null
            if ($state.Result -and -not $scanner.Cancel) {
                $App.Result = $state.Result
                Show-FstResult $App
                if (-not $App.LateStarted) {
                    $App.LateStarted = $true
                    $App.LateTask = Start-FstBackground 'Invoke-FstLateScan' @{ Late = $App.Late }
                }
            }
            elseif ($scanner.Cancel -and $App.Result) { $ui.ScanView.Visibility = 'Collapsed' }
            else {
                $ui.ScanTitle.Text = if ($scanner.Cancel) { $text.ScanCancelled } else { $text.ScanFailed }
                $ui.ScanPhase.Text = [string]$failure
                $ui.ScanFiles.Text = ''
                $ui.ScanFolder.Text = ''
                $ui.ScanBar.Visibility = 'Collapsed'
                $ui.CancelButton.Content = $text.Rescan
                $ui.CancelButton.IsEnabled = $true
            }
        }
    }

    if ($App.CleanTask) { Update-FstCleaning $App }

    if ($App.LateTask) {
        Update-FstLateRow $App
        if ($App.LateTask.Handle.IsCompleted) {
            $null = Stop-FstBackground $App.LateTask
            $App.LateTask = $null
            foreach ($id in 'OldDrivers', 'WinSxS') { if (-not $App.Late.ContainsKey($id)) { $App.Late[$id] = [long]-1 } }
            Update-FstLateRow $App
        }
    }
}

function Update-FstLateRow {
    param([hashtable]$App)
    foreach ($row in $App.Ask) {
        if ($row.Tag -ne 'late' -or -not $App.Late.ContainsKey($row.Id)) { continue }
        $size = $App.Late[$row.Id]
        $row.Tag = $null
        if ($size -lt 0) { $row.SizeText = $App.Text.NotAvailable; continue }
        $row.Size = $size
        $row.SizeText = Format-FstSize $size
        $row.CanCheck = $size -gt 0
        Update-FstTotal $App
    }
}

function Update-FstTotal {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text
    [long]$safe = ($App.Safe | Measure-Object Size -Sum).Sum
    [long]$ask = ($App.Ask | Measure-Object Size -Sum).Sum
    [long]$chosen = (@($App.Safe) + @($App.Ask) | Where-Object IsChecked | Measure-Object Size -Sum).Sum
    $ui.SafeTotal.Text = $text.UpTo -f (Format-FstSize $safe)
    $ui.AskTotal.Text = $text.UpTo -f (Format-FstSize $ask)
    $ui.CleanButton.IsEnabled = $chosen -gt 0 -and $App.Drive -eq $env:SystemDrive
    $ui.CleanButton.ToolTip = if ($App.Drive -ne $env:SystemDrive) { $text.OtherDrive } else { $null }
    $ui.CleanButton.Content = $text.CleanButton -f (Format-FstSize $chosen)
    $ui.AfterText.Text = $text.AfterFree -f (Format-FstSize ($App.Result.Disk.Free + $chosen) -Whole)
}

function Show-FstResult {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text; $result = $App.Result; $disk = $result.Disk

    $free = Format-FstSize $disk.Free -Whole
    $low = $disk.Free -lt [Math]::Max(15GB, $disk.Total * 0.1)
    $title = if ($low) { $text.LowSpace } else { $text.FreeSpace }
    $ui.SpaceText.Text = $title -f $free, $disk.Drive
    $ui.TotalText.Text = $text.OfTotal -f (Format-FstSize $disk.Total -Whole)
    $ui.UsedText.Text = $text.Used -f (Format-FstSize $disk.Used -Whole)
    $ui.FreeText.Text = $text.Free -f $free
    $ui.UsedColumn.Width = New-Object Windows.GridLength ([double]$disk.Used), 'Star'
    $ui.FreeColumn.Width = New-Object Windows.GridLength ([double]$disk.Free), 'Star'

    $App.Bars = [FreeSpace.Row[]]@(foreach ($c in $result.Categories) {
            New-FstRow @{ Id = $c.Id; Title = $c.Title; Hint = $c.Hint; Size = $c.Size; SizeText = Format-FstSize $c.Size; Path = $c.Node.FullPath; Tag = $c.Node; CanOpen = Test-FstNodeOpen $c.Node }
        })
    [long]$max = ($App.Bars | Measure-Object Size -Maximum).Maximum
    foreach ($row in $App.Bars) { $row.SetBar($max) }

    # The [Row[]] casts matter: they remove the PowerShell wrapper, without which WPF never sees later changes.
    # A new analysis keeps what the person had already ticked.
    $before = @{}
    foreach ($row in @($App.Safe) + @($App.Ask)) { if ($row) { $before[$row.Id] = $row.IsChecked } }
    $App.Safe = [FreeSpace.Row[]]@(foreach ($i in $result.Safe) {
            $checked = if ($before.ContainsKey($i.Id)) { $before[$i.Id] } else { $true }
            New-FstRow @{ Id = $i.Id; Title = $text[$i.Text]; Hint = $text[$i.Text + 'Hint']; Size = $i.Size; SizeText = Format-FstSize $i.Size; IsChecked = $checked -and $i.Size -gt 0; CanCheck = $i.Size -gt 0 }
        })
    $App.Ask = [FreeSpace.Row[]]@(foreach ($i in $result.Ask) {
            $row = New-FstRow @{ Id = $i.Id; Title = $text[$i.Text]; Hint = $text[$i.Text + 'Hint']; Size = $i.Size; SizeText = Format-FstSize $i.Size; IsChecked = [bool]$before[$i.Id] -and $i.Size -gt 0; CanCheck = $i.Size -gt 0 }
            if ($i.Late) { $row.Tag = 'late'; $row.SizeText = $text.Calculating; $row.CanCheck = $false }
            $row
        })
    $App.Look = [FreeSpace.Row[]]@(foreach ($i in $result.Look) {
            New-FstRow @{ Title = $i.Title; Hint = $i.Hint; Size = $i.Size; SizeText = Format-FstSize $i.Size; Path = $i.Path; Action = $text.OpenFolder; CanOpen = $true }
        })
    $App.Programs = [FreeSpace.Row[]]@(foreach ($p in $result.Programs) {
            New-FstRow @{ Title = $p.Name; Hint = Format-FstLastUse $p.LastUse $text; Size = $p.Size; SizeText = Format-FstSize $p.Size; Path = $p.Location; Action = $text.Uninstall; CanOpen = [bool]($p.PerUser -or (Get-FstUninstallCommand $p.Uninstall)); Tag = $p; Id = $p.Name }
        })

    $ui.BarList.ItemsSource = $App.Bars
    $ui.SafeList.ItemsSource = $App.Safe
    $ui.AskList.ItemsSource = $App.Ask
    $ui.LookList.ItemsSource = $App.Look
    $ui.ProgramList.ItemsSource = $App.Programs
    $ui.LookEmpty.Visibility = if ($App.Look.Count) { 'Collapsed' } else { 'Visible' }
    $ui.ProgramsEmpty.Visibility = if ($App.Programs.Count) { 'Collapsed' } else { 'Visible' }

    Update-FstLateRow $App
    Update-FstTotal $App
    $App.Path.Clear()
    Show-FstDetail $App
    $ui.ScanView.Visibility = 'Collapsed'
}

function Test-FstNodeOpen {
    param([FreeSpace.Node]$Node)
    -not $Node.IsFile -and $Node.Children.Count -gt 0
}

# Shows the folder at the end of $App.Path, or the main screen when the path is empty.
function Show-FstDetail {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text

    if ($App.Path.Count -eq 0) {
        $ui.DetailView.Visibility = 'Collapsed'
        $ui.MainView.Visibility = 'Visible'
        $ui.DetailList.ItemsSource = $null
        return
    }
    $node = $App.Path[$App.Path.Count - 1].Node
    $rows = @(foreach ($child in $node.Children | Select-Object -First 200) {
            if ($child.Size -lt 1MB) { continue }
            $hint = if ($child.IsFile) { $text.FileHint } elseif ($child.FullPath) { $text.FolderHint } else { $text.UnreadHint }
            New-FstRow @{ Title = $child.Name; Hint = $hint; Size = $child.Size; SizeText = Format-FstSize $child.Size; Path = $child.FullPath; Tag = $child; CanOpen = Test-FstNodeOpen $child }
        })
    if ($node.SmallFiles -ge 1MB) { $rows += New-FstRow @{ Title = $text.SmallFiles; Size = $node.SmallFiles; SizeText = Format-FstSize $node.SmallFiles } }
    $rows = [FreeSpace.Row[]]@($rows | Sort-Object Size -Descending)
    [long]$max = ($rows | Measure-Object Size -Maximum).Maximum
    foreach ($row in $rows) { $row.SetBar($max) }

    $ui.DetailTitle.Text = ($App.Path | ForEach-Object Title) -join '  ›  '
    $ui.DetailSize.Text = Format-FstSize $node.Size
    $ui.DetailOpen.Visibility = if ($node.FullPath) { 'Visible' } else { 'Collapsed' }
    $ui.DetailList.ItemsSource = $rows
    $ui.DetailScroll.ScrollToTop()
    $ui.MainView.Visibility = 'Collapsed'
    $ui.DetailView.Visibility = 'Visible'
}

function Open-FstRow {
    param([hashtable]$App, [object]$Row)
    if (-not $Row -or -not $Row.CanOpen) { return }
    $App.Path.Add([pscustomobject]@{ Title = $Row.Title; Node = $Row.Tag })
    Show-FstDetail $App
}

function Step-FstBack {
    param([hashtable]$App)
    if ($App.Path.Count -eq 0) { return }
    $App.Path.RemoveAt($App.Path.Count - 1)
    Show-FstDetail $App
}

# Shows a folder (or the folder of a file) in Windows Explorer. Changes nothing.
function Open-FstFolder {
    param([string]$Path)
    if (-not $Path) { return }
    $explorer = Join-Path $env:WINDIR 'explorer.exe'
    if (Test-Path -LiteralPath $Path -PathType Container) { Start-Process $explorer -ArgumentList "`"$Path`"" }
    elseif (Test-Path -LiteralPath $Path) { Start-Process $explorer -ArgumentList "/select,`"$Path`"" }
}

function New-FstApp {
    param([string]$Xaml, [hashtable]$Text, [string]$Drive, [string]$Base)

    $app = @{
        Ui = Get-FstWindow -Xaml $Xaml -Text $Text
        Text = $Text; Drive = $Drive; Culture = $script:FstCulture
        State = $null; Task = $null; LateTask = $null; LateStarted = $false; Late = [hashtable]::Synchronized(@{})
        Dialog = $null; CleanTask = $null; CleanState = $null; Point = $null; Closing = $false; Base = $Base
        Result = $null; Bars = @(); Safe = @(); Ask = @(); Look = @(); Programs = @()
        Path = New-Object Collections.Generic.List[object]
    }
    $script:FstApp = $app
    $ui = $app.Ui

    # Fit small screens.
    $area = [Windows.SystemParameters]::WorkArea
    $ui.Window.Width = [Math]::Min($ui.Window.Width, $area.Width)
    $ui.Window.Height = [Math]::Min($ui.Window.Height, $area.Height)

    $click = [Windows.Controls.Primitives.ButtonBase]::ClickEvent
    $ui.BarList.AddHandler($click, [Windows.RoutedEventHandler] { Open-FstRow $script:FstApp $args[1].OriginalSource.DataContext })
    $ui.DetailList.AddHandler($click, [Windows.RoutedEventHandler] { Open-FstRow $script:FstApp $args[1].OriginalSource.DataContext })
    $ui.LookList.AddHandler($click, [Windows.RoutedEventHandler] { Open-FstFolder $args[1].OriginalSource.DataContext.Path })
    $ui.SafeList.AddHandler($click, [Windows.RoutedEventHandler] { Update-FstTotal $script:FstApp })
    $ui.AskList.AddHandler($click, [Windows.RoutedEventHandler] { Update-FstTotal $script:FstApp })
    $ui.BackButton.Add_Click({ Step-FstBack $script:FstApp })
    $ui.DetailOpen.Add_Click({ $p = $script:FstApp.Path; if ($p.Count) { Open-FstFolder $p[$p.Count - 1].Node.FullPath } })
    $ui.RescanButton.Add_Click({ Start-FstWindowScan $script:FstApp })
    $ui.CancelButton.Add_Click({
            $a = $script:FstApp
            if ($a.CleanTask) { Stop-FstCleaning $a } elseif ($a.Task) { $a.State.Scanner.Cancel = $true; $a.Ui.CancelButton.IsEnabled = $false } else { Start-FstWindowScan $a }
        })
    $ui.ProgramList.AddHandler($click, [Windows.RoutedEventHandler] { Invoke-FstUninstallFlow $script:FstApp $args[1].OriginalSource.DataContext.Tag })
    $ui.Window.Add_KeyDown({ if ($args[1].Key -eq 'Escape' -and -not $script:FstApp.Dialog) { Step-FstBack $script:FstApp } })
    Register-FstCleanEvent $app

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(200)
    $timer.Add_Tick({ Update-FstWindow $script:FstApp })
    $app.Timer = $timer
    $ui.Window.Add_Loaded({ $null = $script:FstApp.Ui.Window.Activate(); $script:FstApp.Timer.Start(); Start-FstWindowScan $script:FstApp })
    $ui.Window.Add_Closing({
            $a = $script:FstApp
            # While something is being deleted, the window only closes after the current step ends.
            if ($a.CleanTask) { $args[1].Cancel = $true; $a.Closing = $true; Stop-FstCleaning $a; return }
            if ($a.Dialog) { Close-FstDialog $a 'No' }
            $a.Timer.Stop(); if ($a.State) { $a.State.Scanner.Cancel = $true }
        })
    $app
}
