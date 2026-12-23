# <img src="docs/images/icon.png" width="36" alt=""> Free Space Tool

Shows what is filling up a Windows drive and safely cleans it, for every user of the computer.

One portable `.exe`, nothing to install. The window is WPF, the engine is the Windows PowerShell 5.1 that already comes with Windows 10 and 11. Available in English and Brazilian Portuguese.

**[Download](#download)** · [How to use](#how-to-use) · [What it does](#feature-map) · [How it was built](#how-it-was-built)

![Main window: bars with the largest folders on the left, items to clean and large programs on the right](docs/images/main-window.png)

<sub>The screenshots show the program's real window running in a test environment with sample data. The names, programs and sizes are made up. On Windows the font is Segoe UI.</sub>

## Download

| Language | File | SHA-256 of `FreeSpaceTool.exe` |
| --- | --- | --- |
| English | [FreeSpaceTool-1.0.0-en-US.zip](https://github.com/rocaster/free-space-tool/releases/download/v1.0.0/FreeSpaceTool-1.0.0-en-US.zip) | `02e450047db01d017fc261cba1bf9db39ef55e20d3444e95f425c3c71ba7f970` |
| Português (Brasil) | [FreeSpaceTool-1.0.0-pt-BR.zip](https://github.com/rocaster/free-space-tool/releases/download/v1.0.0/FreeSpaceTool-1.0.0-pt-BR.zip) | `24c7026cc8676590d00846128bc1d94acb10436801df4c60e8f867f5c97a6257` |

Each ZIP has the portable `.exe`, the instructions and a `script` folder with the PowerShell version.

All versions are in [Releases](https://github.com/rocaster/free-space-tool/releases).

## The idea

A 240 GB SSD shows up in Windows as about 223 GB, and it fills up fast. When that happens, the person sees a red bar and no explanation, and whoever helps them spends the visit opening folder after folder to find out where the space went.

The idea was a tool that does only two things: **look at what is taking up space, and delete what is not needed**. No registry cleaning, no "PC boost", no extra tabs. Three rules came from that:

1. **Show before deleting.** The first thing on the screen is where the space went, from largest to smallest.
2. **Be honest about risk.** What is safe comes selected. What has a consequence comes unselected, and says what you lose. Personal files are only shown, never deleted.
3. **Protect Windows first.** Without a restore point, nothing is deleted.

## How to use

1. [Download the ZIP](#download) and extract it to a folder on drive C:, for example `C:\FreeSpaceTool`. Do not run it from inside the ZIP or from a network or cloud folder.
2. Double-click `FreeSpaceTool.exe` and accept the administrator prompt. It is needed to measure the folders of all users.
3. Wait for the scan. Click any bar to see what is inside, folder by folder.

   ![Contents of Program Files, from largest to smallest](docs/images/inside-a-folder.png)

4. Check the selected items, close your browsers and click **Clean**. Each item in the confirmation group asks first.

   ![Question before emptying the Recycle Bin](docs/images/confirmation.png)

5. The tool creates a restore point. If System Protection is off, it asks to turn it on. If you refuse, nothing is deleted.

   ![Notice about the restore point](docs/images/restore-point.png)

6. At the end you see the real free space before and after, and a log of what was deleted and skipped.

   ![Result of the cleanup](docs/images/result.png)

> [!IMPORTANT]
> This tool really deletes files. If you are not sure, run the [simulation](#simulation-for-technicians) first. The restore point protects Windows. It does not bring back deleted files or programs.

### Windows may show a warning

This file is not digitally signed, so Windows may display "Windows protected your PC". This is expected. Download it only from this repository and compare its SHA-256 hash with the one in the [download table](#download):

```powershell
Get-FileHash .\FreeSpaceTool.exe
```

If they match, select **More info**, then **Run anyway**.

If Windows or your antivirus blocks the file, do not turn off your protection. Use the script version instead: it is in the `script` folder of the same ZIP, and opens with `Free Space Tool.bat`.

### Simulation, for technicians

Lists everything that would be deleted and saves the list in the `logs` folder. It deletes nothing and creates no restore point.

```
FreeSpaceTool.exe -Simulate
```

In the script version, from a PowerShell window opened as administrator, this only measures and prints the result as text:

```powershell
powershell -ExecutionPolicy Bypass -File .\FreeSpaceTool.ps1 -Console
```

## Feature map

```mermaid
flowchart TD
    A[Open as administrator] --> B[Measure the drive]
    B --> C[Main window]
    C --> D[Bars: what takes up the most space]
    D --> D1[Click to go folder by folder]
    C --> E[Worth a look: only shown]
    E --> E1[Open folder]
    C --> F[Large programs]
    C --> G[Items to clean]
    G --> H{Any item that needs confirmation?}
    H -- yes --> I[Ask about each one]
    H -- no --> J
    I --> J[Restore point]
    F -- Uninstall --> J
    J -- not created --> K[Stop: nothing is deleted*]
    J -- created --> L[Clean, with a Cancel button]
    J -- created --> M[Open the program's own uninstaller]
    L --> N[Free space before and after, and log]
```

<sub>* One exception: when the disk is too full even for the restore point, only temporary files older than 7 days are deleted, and the tool tries again. If it still fails, it stops.</sub>

### Safe to delete (selected)

| Item | What it covers |
| --- | --- |
| Temporary files | Windows and every user, only files older than 7 days |
| Windows Update leftovers | Downloaded updates and Delivery Optimization cache |
| Browser and app cache | Chrome, Edge, Firefox, Teams, Discord and Spotify. Passwords, cookies and downloaded music are not touched |
| Driver installer leftovers | Folders left by NVIDIA, AMD, Dell, HP and Lenovo installers. The driver in use is not changed |
| Error reports and old logs | Crash dumps, error reports and component logs |
| Thumbnails and graphics cache | Windows rebuilds them |

### Delete only if you confirm (not selected)

| Item | What you lose | How it is removed |
| --- | --- | --- |
| Windows.old | Going back to the previous version of Windows | Windows Disk Cleanup |
| Hibernation | Hibernation and Fast Startup | `powercfg /hibernate off` |
| Recycle Bin of all users | The files in it | File by file, with the checks below |
| Old Windows components | Versions already replaced by updates | DISM, without `/ResetBase` |
| Old unused drivers | Rolling back to the previous driver | `pnputil`, without `/force` |
| Local copies of OneDrive files | Opening them without internet | Marked as online-only; the files stay in the cloud |

### Only shown

- Downloads, Videos, Desktop, other users' folders, very large files, iPhone backups, WhatsApp and Outlook files, each with an **Open folder** button.
- Large programs, with size, an *estimated* last use (from UserAssist and Prefetch) and an **Uninstall** button that opens the program's own uninstaller.

### Never touched

`Windows\Installer`, `System32`, `ProgramData\Package Cache`, Program Files (programs only leave through their uninstaller), and browser passwords and cookies.

## How it stays safe

A cleaner runs as administrator inside folders where any user can write. A link planted in a Temp folder could lead the deletion to another place. So:

- **Links are never followed.** Junctions and symbolic links are skipped and written to the log.
- **The real path is checked at the moment of deletion.** Each file is opened, Windows is asked for the real path of the open file, and it is deleted through that same handle only if the path is the expected one.
- **Only a fixed list of folders is cleaned**, and a second list of forbidden places is refused even if the first one had a mistake.
- **Files in use are skipped**, and an open browser or app does not have its cache cleaned.
- **The restore point is verified.** Windows may answer "OK" without creating one, so the tool looks for it in the Windows list before going on.
- **Everything that deletes supports `-WhatIf`**, including the calls to DISM, `pnputil` and `powercfg`. That is what the simulation uses.

## How it was built

1. **Drawing the window first.** Before any code, an image of the window: bars, two groups of items and one button. It was approved because it was simple, and it became the rule for everything after.
2. **Writing the plan.** What to delete, what only to show, what never to touch, and what the person loses with each item.
3. **Reviewing the risks.** A review of the plan, before coding, brought the link protection, the simulation mode, the 7-day rule for temporary files and the closed list of driver folders. Deleting old restore points was left out on purpose: it is what ransomware does, and it could hit backup programs.
4. **Making the restore point mandatory.** Including the notice that explains what it does and does not do.
5. **Test 1: only measuring.** A version with the delete buttons turned off, to compare the numbers with Windows.
6. **Test 2: cleaning.** Exercised first on a simulated Windows with fake files, planted links and files in use, then used on a real computer, including a check after restarting.
7. **Test 3: the `.exe`.** A small launcher that carries the scripts inside it, so there is one file to copy.
8. **Two languages.** All texts moved to `lang/`, and version 1.0.0 was built in English and Portuguese from the same code.

Concept, requirements, safety rules and real-world testing by Rokay. Code written with Claude Code as an AI pair programmer.

## Project structure

| Path | Purpose |
| --- | --- |
| `FreeSpaceTool.ps1` | Entry point: permission, language, window, `-Console` and `-Simulate` |
| `src/Native.cs` | Reads folder sizes quickly. Read-only |
| `src/Scan.ps1`, `src/Programs.ps1` | Prepare the bars, the items to look at and the programs |
| `src/CleanupItems.ps1` | The cleanup items, described as data |
| `src/Delete.cs` | The only place that deletes files |
| `src/Clean.ps1`, `src/RestorePoint.ps1`, `src/Uninstall.ps1` | Cleaning, restore point and uninstalling |
| `src/Window.xaml`, `src/Window.ps1`, `src/WindowClean.ps1` | The window |
| `lang/` | Texts in each language |
| `package/` | Instructions and `.bat` files of each language |
| `build/` | The `.exe` launcher and the script that builds the ZIPs |

### Building

Needs the .NET SDK 8. Works on Windows and Linux.

```
dotnet build build/FreeSpaceTool.csproj -c Release
dotnet build build/FreeSpaceTool.csproj -c Release -p:Lang=pt-BR
```

`build/package.sh OUTPUT_FOLDER` builds the ZIP of each language.

To add a language, copy `lang/en-US.psd1`, translate the texts and build with `-p:Lang=` and its code.

## Limits

- Windows 10 and 11, 64-bit. It cleans only the Windows drive.
- Sizes say "up to" because files in use are skipped.
- The last use of a program is an estimate and may be wrong or missing.
- Programs installed only for a user who is not signed in are not listed.
- A program installed for a single user is removed through the Windows list of apps, which the tool opens.
- The space of OneDrive files is freed gradually, by OneDrive itself.

## License

[MIT](LICENSE). Use it at your own risk.
