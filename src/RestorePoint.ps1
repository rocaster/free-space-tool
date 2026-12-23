# The restore point that is mandatory before anything is deleted.

$script:FstRestoreKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
$script:FstPointName = 'Free Space Tool'

# Is System Protection on for this drive?
function Test-FstProtection {
    param([string]$Drive)
    $clients = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SPP\Clients' -ErrorAction SilentlyContinue
    if (-not $clients) { return $false }
    $volumes = @($clients.'{09F7EDC5-294E-4180-AF6A-FB0E6A0E9513}')
    [bool]($volumes | Where-Object { $_ -and $_.Contains("($($Drive.Substring(0, 1))%3A)") })
}

# A company policy can forbid System Restore. Then the tool cannot clean this computer.
function Test-FstProtectionBlocked {
    $policy = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore' -ErrorAction SilentlyContinue
    [bool]($policy -and $policy.DisableSR -eq 1)
}

function Enable-FstProtection {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Drive)
    if ($PSCmdlet.ShouldProcess($Drive, 'Enable System Protection')) { Enable-ComputerRestore -Drive "$Drive\" -ErrorAction Stop }
}

function Get-FstPoint {
    @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue | Where-Object { $_ })
}

function Test-FstPoint {
    param([int]$Number)
    [bool](Get-FstPoint | Where-Object SequenceNumber -EQ $Number)
}

# Creates the point and looks for it in the Windows list. Returns its number, or stops with an error.
function New-FstRestorePoint {
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$Drive, [int]$WaitSeconds = 60)

    if (-not $PSCmdlet.ShouldProcess($Drive, 'Create a restore point')) { return 0 }

    # Windows ignores the request when another point is less than 24 hours old, and may still answer "OK".
    $name = 'SystemRestorePointCreationFrequency'
    $old = (Get-ItemProperty -Path $script:FstRestoreKey -Name $name -ErrorAction SilentlyContinue).$name
    $last = (Get-FstPoint | Measure-Object SequenceNumber -Maximum).Maximum
    if ($null -eq $last) { $last = 0 }
    try {
        $null = New-ItemProperty -Path $script:FstRestoreKey -Name $name -Value 0 -PropertyType DWord -Force -ErrorAction Stop
        Checkpoint-Computer -Description $script:FstPointName -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction SilentlyContinue
    }
    finally {
        if ($null -eq $old) { Remove-ItemProperty -Path $script:FstRestoreKey -Name $name -ErrorAction SilentlyContinue }
        else { Set-ItemProperty -Path $script:FstRestoreKey -Name $name -Value $old -ErrorAction SilentlyContinue }
    }

    $until = (Get-Date).AddSeconds($WaitSeconds)
    do {
        $new = Get-FstPoint | Where-Object { $_.SequenceNumber -gt $last -and $_.Description -eq $script:FstPointName } | Select-Object -First 1
        if ($new) { return [int]$new.SequenceNumber }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $until)
    throw 'The restore point is not in the Windows list.'
}
