# The part of the window that asks, creates the restore point, cleans and shows the result.

# Shows a question over the window and waits for the answer: 'Yes', 'Other' or 'No'.
function Show-FstDialog {
    param([hashtable]$App, [string]$Title, [string]$Message, [string]$More, [string]$Yes, [string]$Other, [string]$No)

    $ui = $App.Ui
    $ui.DialogTitle.Text = $Title
    $ui.DialogText.Text = $Message
    $ui.DialogMore.Text = $More
    $ui.DialogMore.Visibility = if ($More) { 'Visible' } else { 'Collapsed' }
    foreach ($pair in @('DialogYes', $Yes), @('DialogOther', $Other), @('DialogNo', $No)) {
        $ui[$pair[0]].Content = $pair[1]
        $ui[$pair[0]].Visibility = if ($pair[1]) { 'Visible' } else { 'Collapsed' }
    }
    $ui.DialogView.Visibility = 'Visible'
    # The safe answer has the focus, so an accidental Enter deletes nothing.
    $null = $(if ($No) { $ui.DialogNo } else { $ui.DialogYes }).Focus()

    $frame = New-Object Windows.Threading.DispatcherFrame
    $App.Dialog = @{ Frame = $frame; Answer = 'No' }
    [Windows.Threading.Dispatcher]::PushFrame($frame)
    $answer = $App.Dialog.Answer
    $App.Dialog = $null
    $ui.DialogView.Visibility = 'Collapsed'
    $answer
}

function Close-FstDialog {
    param([hashtable]$App, [string]$Answer)
    if (-not $App.Dialog) { return }
    $App.Dialog.Answer = $Answer
    $App.Dialog.Frame.Continue = $false
}

# Restore point questions. Returns $true when the point may be created.
function Confirm-FstPoint {
    param([hashtable]$App, [string]$Yes)
    $text = $App.Text

    if (Test-FstProtectionBlocked) {
        $null = Show-FstDialog $App -Title $text.BlockedTitle -Message $text.BlockedText -Yes $text.Close
        return $false
    }
    $others = if (@(Get-FstLoadedUserHive).Count -gt 1) { $text.PointOthers } else { '' }
    if ((Show-FstDialog $App -Title $text.PointTitle -Message $text.PointText -More $others -Yes $Yes -No $text.Cancel) -ne 'Yes') { return $false }

    if (-not (Test-FstProtection $App.Drive)) {
        if ((Show-FstDialog $App -Title $text.ProtectTitle -Message $text.ProtectText -Yes $text.ProtectYes -No $text.Cancel) -ne 'Yes') { return $false }
        try { Enable-FstProtection -Drive $App.Drive }
        catch {
            $null = Show-FstDialog $App -Title $text.BlockedTitle -Message $text.ProtectFailed -More $_.Exception.Message -Yes $text.Close
            return $false
        }
    }
    $true
}

function Invoke-FstCleanFlow {
    param([hashtable]$App)
    if ($App.Task -or $App.CleanTask -or $App.Dialog) { return }
    $text = $App.Text

    $items = @($App.Safe | Where-Object IsChecked | ForEach-Object Id)
    foreach ($row in @($App.Ask | Where-Object IsChecked)) {
        $key = ($script:FstAskItems | Where-Object { $_.Id -eq $row.Id }).Text
        $answer = Show-FstDialog $App -Title $text["${key}Title"] -Message $text["${key}Text"] -More ($text.AskSizeLine -f $row.SizeText) -Yes $text.AskDelete -No $text.AskKeep
        if (-not $App.Ui.Window.IsVisible) { return }
        if ($answer -eq 'Yes') { $items += $row.Id } else { $row.IsChecked = $false }
    }
    Update-FstTotal $App
    if ($items.Count -eq 0) { return }

    while ($items -contains 'Cache') {
        $open = @(Get-FstOpenApp)
        if ($open.Count -eq 0) { break }
        $names = @{ chrome = 'Google Chrome'; msedge = 'Microsoft Edge'; firefox = 'Firefox'; 'ms-teams' = 'Teams' }
        $list = ($open | ForEach-Object { if ($names[$_]) { $names[$_] } else { $_ } } | Sort-Object -Unique) -join ', '
        $answer = Show-FstDialog $App -Title $text.AppsTitle -Message ($text.AppsText -f $list) -Yes $text.AppsRetry -Other $text.AppsSkip -No $text.Cancel
        if ($answer -eq 'No') { return }
        if ($answer -eq 'Other') { break }
    }

    if (-not (Confirm-FstPoint $App $text.PointYes)) { return }
    $App.Expected = [long](@($App.Safe) + @($App.Ask) | Where-Object { $items -contains $_.Id } | Measure-Object Size -Sum).Sum
    Start-FstCleaning $App $items
}

# With an empty list it only creates the restore point (used before an uninstaller is opened).
function Start-FstCleaning {
    param([hashtable]$App, [string[]]$Items = @())
    $ui = $App.Ui
    $log = New-FstLogPath -Base $App.Base -Kind $App.Text.LogKindClean -Folder $App.Text.LogFolder
    if (-not $log) { throw 'The log file could not be created.' }
    $App.CleanState = [hashtable]::Synchronized(@{ Cleaner = New-Object FreeSpace.Cleaner; Phase = 'PhasePoint'; Item = ''; Point = $App.Point; Result = $null })
    Show-FstScanView $App
    $ui.ScanTitle.Text = if ($Items.Count) { $App.Text.CleanTitle -f $App.Drive } else { $App.Text.PointWorkTitle }
    $ui.ScanPhase.Text = $App.Text.PhasePoint
    $App.CleanTask = Start-FstBackground 'Invoke-FstCleanup' @{ State = $App.CleanState; Drive = $App.Drive; Items = $Items; LogPath = $log; Text = $App.Text }
}

function Stop-FstCleaning {
    param([hashtable]$App)
    $App.CleanState.Cleaner.Cancel = $true
    $App.Ui.CancelButton.IsEnabled = $false
}

function Get-FstItemTitle {
    param([hashtable]$App, [string]$Id)
    $App.Text[(@($script:FstSafeItems) + @($script:FstAskItems) | Where-Object { $_.Id -eq $Id }).Text]
}

function Update-FstCleaning {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text; $state = $App.CleanState; $cleaner = $state.Cleaner

    if (-not $App.CleanTask.Handle.IsCompleted) {
        $ui.ScanPhase.Text = if ($cleaner.Cancel) { $text.Stopping } elseif ($state.Phase -eq 'PhaseClean') { $text.PhaseClean -f (Get-FstItemTitle $App $state.Item) } else { $text[$state.Phase] }
        $ui.ScanFiles.Text = if ($cleaner.Bytes) { $text.CleanFreed -f (Format-FstSize $cleaner.Bytes) } else { '' }
        $ui.ScanFolder.Text = $cleaner.Current
        if ($App.Expected) { $ui.ScanBar.Value = [Math]::Min(0.98, $cleaner.Bytes / $App.Expected) }
        return
    }

    $failure = Stop-FstBackground $App.CleanTask
    $App.CleanTask = $null
    $App.Point = $state.Point
    if ($App.Closing) { $ui.Window.Close(); return }
    if (-not $state.Result) {
        $state.Result = [pscustomobject]@{ Before = $App.Result.Disk.Free; After = (Get-FstDisk -Drive $App.Drive).Free; Items = @(); PointFailure = $failure; Cancelled = $false; Log = $null }
    }

    $program = $App.Uninstalling
    $App.Uninstalling = $null
    if ($program -and $App.Point -and -not $cleaner.Cancel) {
        $ui.ScanView.Visibility = 'Collapsed'
        $opened = Start-FstUninstall -Program $program
        $ui.NoticeText.Text = if ($opened) { $text.RemoveOpened } else { $text.RemoveSettings }
        return
    }
    if ($program -and $cleaner.Cancel) { $ui.ScanView.Visibility = 'Collapsed'; return }
    Show-FstDone $App
}

function Show-FstDone {
    param([hashtable]$App)
    $ui = $App.Ui; $text = $App.Text; $result = $App.CleanState.Result

    $rows = [FreeSpace.Row[]]@(foreach ($i in $result.Items) {
            $note = if ($i.Note) { $text["Note$($i.Note)"] } elseif ($i.Skipped) { $text.NoteSkipped -f $i.Skipped } else { $text.NoteOk }
            $size = if ($i.Note -and $i.Size -eq 0) { '' } else { Format-FstSize $i.Size }
            New-FstRow @{ Title = Get-FstItemTitle $App $i.Id; Hint = $note; SizeText = $size }
        })
    $free = $text.DoneFree -f (Format-FstSize $result.Before), (Format-FstSize $result.After)
    if ($result.PointFailure) {
        $ui.DoneTitle.Text = if ($rows.Count) { $text.DoneNoPointTemp } else { $text.DoneNoPoint }
        $ui.DoneFree.Text = $text.DoneNoPointText -f $result.PointFailure
        $ui.DoneInfo.Text = if ($rows.Count) { $text.DoneTempOnly + ' ' + $free } else { '' }
    }
    else {
        $ui.DoneTitle.Text = if ($result.Cancelled) { $text.DoneCancelled } else { $text.DoneTitle }
        $ui.DoneFree.Text = $free
        $ui.DoneInfo.Text = $text.DonePointInfo
    }
    $ui.DoneList.ItemsSource = $rows
    $ui.DoneCard.Visibility = if ($rows.Count) { 'Visible' } else { 'Collapsed' }
    $ui.SenseCard.Visibility = if ($rows.Count -and -not $result.PointFailure) { 'Visible' } else { 'Collapsed' }
    $ui.DoneLog.Visibility = if ($result.Log) { 'Visible' } else { 'Collapsed' }
    $ui.ScanView.Visibility = 'Collapsed'
    $ui.DoneView.Visibility = 'Visible'
}

# Back to the main screen, measuring again because the numbers changed.
function Close-FstDone {
    param([hashtable]$App)
    $App.Ui.DoneView.Visibility = 'Collapsed'
    $done = @($App.CleanState.Result.Items | ForEach-Object Id)
    if ($done.Count -eq 0) { return }
    foreach ($row in $App.Ask) { $row.IsChecked = $false }
    if (-not $App.LateTask -and ($done -contains 'WinSxS' -or $done -contains 'OldDrivers')) { $App.Late.Clear(); $App.LateStarted = $false }
    Start-FstWindowScan $App
}

function Invoke-FstUninstallFlow {
    param([hashtable]$App, [object]$Program)
    if (-not $Program -or $App.Task -or $App.CleanTask -or $App.Dialog) { return }
    $text = $App.Text
    if ((Show-FstDialog $App -Title ($text.RemoveTitle -f $Program.Name) -Message $text.RemoveText -Yes $text.RemoveYes -No $text.Cancel) -ne 'Yes') { return }
    if (-not ($App.Point -and (Test-FstPoint $App.Point)) -and -not (Confirm-FstPoint $App $text.PointYesRemove)) { return }
    $App.Uninstalling = $Program
    $App.Expected = 0
    Start-FstCleaning $App
}

function Register-FstCleanEvent {
    param([hashtable]$App)
    $ui = $App.Ui
    $ui.CleanButton.Add_Click({ Invoke-FstCleanFlow $script:FstApp })
    $ui.DialogYes.Add_Click({ Close-FstDialog $script:FstApp 'Yes' })
    $ui.DialogOther.Add_Click({ Close-FstDialog $script:FstApp 'Other' })
    $ui.DialogNo.Add_Click({ Close-FstDialog $script:FstApp 'No' })
    $ui.DoneClose.Add_Click({ Close-FstDone $script:FstApp })
    $ui.DoneLog.Add_Click({ Open-FstFolder $script:FstApp.CleanState.Result.Log })
    # Only opens the Windows page: turning it on is the person's choice.
    $ui.SenseButton.Add_Click({ Start-Process 'ms-settings:storagepolicies' })
}
