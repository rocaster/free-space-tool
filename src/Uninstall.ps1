# Opens the uninstaller of the program itself. The tool never deletes program files.

# Splits the command that the program registered in Windows into file and arguments.
function Get-FstUninstallCommand {
    param([string]$Command)

    $text = [Environment]::ExpandEnvironmentVariables($Command.Trim())
    if ($text -match '(?i)msiexec(\.exe)?"?\s.*?(\{[0-9a-f-]{36}\})') {
        return [pscustomobject]@{ File = Join-Path $env:WINDIR 'System32\msiexec.exe'; Arguments = "/X$($Matches[2])" }
    }
    if ($text -match '^"([^"]+)"\s*(.*)$') { $file = $Matches[1]; $rest = $Matches[2] }
    elseif ($text -match '(?i)^(.+?\.exe)(\s+(.*))?$') { $file = $Matches[1]; $rest = [string]$Matches[3] }
    else { return $null }
    if (-not [IO.Path]::IsPathRooted($file)) { $file = Join-Path $env:WINDIR "System32\$file" }
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
    [pscustomobject]@{ File = $file; Arguments = $rest }
}

# Returns $true when the uninstaller was opened.
function Start-FstUninstall {
    [CmdletBinding(SupportsShouldProcess)]
    param([object]$Program)

    # Programs of a single user come from a place that user can change, so they never run with administrator permission here.
    $command = if ($Program.PerUser) { $null } else { Get-FstUninstallCommand $Program.Uninstall }
    if (-not $command) {
        if ($PSCmdlet.ShouldProcess('ms-settings:appsfeatures', 'Open')) { Start-Process 'ms-settings:appsfeatures' }
        return $false
    }
    if ($PSCmdlet.ShouldProcess("$($command.File) $($command.Arguments)", 'Run')) {
        $options = @{ FilePath = $command.File }
        if ($command.Arguments) { $options.ArgumentList = $command.Arguments }
        Start-Process @options
    }
    $true
}
