# ============================================================
#  SilveryxdUI Launcher
#  One button: update the SilveryxdUI addon from GitHub,
#  then launch Azeroth Survivors Reborn.
#
#  Double-click "Play Azeroth Survivors.vbs" (not this file). launcher.json,
#  created on first use, remembers your game folder.
#  (Troubleshoot.cmd runs the same script with a visible console.)
#
#  No installs needed: Windows PowerShell + a bundled git
#  (Git for Windows or GitHub Desktop) + the game itself.
#
#  Troubleshooting: run from a terminal with
#      powershell -NoProfile -File Launcher.ps1 -SelfTest
#  to see what it found and what the update step did.
# ============================================================

param(
    # Run the update logic without opening the window.
    [switch]$SelfTest,
    # Internal: set on the relaunched instance after a self-update, so it
    # doesn't try to relaunch again (guarantees at most one relaunch per open).
    [switch]$JustUpdated
)

$ErrorActionPreference = "Stop"

$RepoUrl   = "https://github.com/silveryxd/SilveryxdUI.git"
$AddonDir  = "SilveryxdUI"
$GameExe   = "AzerothSurvivorsGame.exe"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$StateFile = Join-Path $ScriptDir "launcher.json"

# ---------------- state ----------------

function Get-JsonState {
    if (Test-Path $StateFile) {
        try { return (Get-Content $StateFile -Raw | ConvertFrom-Json) } catch { return $null }
    }
    return $null
}

function Save-JsonState([psobject]$state) {
    $state | ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8
}

# ---------------- discovery ----------------

function Find-Git {
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    # GitHub Desktop ships a usable git inside its app folder.
    $gd = Join-Path $env:LOCALAPPDATA "GitHubDesktop"
    if (Test-Path $gd) {
        $exe = Get-ChildItem -Path $gd -Recurse -Filter "git.exe" -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -like "*resources\app\git*" } |
            Sort-Object FullName -Descending |
            Select-Object -First 1
        if ($exe) { return $exe.FullName }
    }
    return $null
}

function Test-GameFolder([string]$folder) {
    if (-not $folder) { return $false }
    return (Test-Path (Join-Path $folder $GameExe))
}

function Resolve-GameFolder([string]$hint) {
    if (Test-GameFolder $hint) { return $hint }
    $roots = @()
    foreach ($r in @($env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:USERPROFILE)) {
        if ($r) { $roots += $r }
    }
    foreach ($r in $roots) {
        foreach ($sub in @("Programs\Azeroth Survivors", "Azeroth Survivors", "Games\Azeroth Survivors")) {
            $c = Join-Path $r $sub
            if (Test-GameFolder $c) { return $c }
        }
    }
    return $null
}

# ---------------- update ----------------
# Always refuses to destroy local work: a dirty or diverged addon
# folder is left exactly as found. Network problems never block
# the game launch (Play still works offline).

function Invoke-AddonUpdate([string]$gameFolder, [string]$git) {
    # git writes progress text to stderr; under $ErrorActionPreference = "Stop"
    # PowerShell 5.1 turns that into a NativeCommandError, so keep the git calls
    # on Continue and judge success by $LASTEXITCODE only.
    $eap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
    $target = Join-Path $gameFolder ("Interface\AddOns\" + $AddonDir)
    $result = New-Object psobject -Property @{ status = "ok"; detail = "" }

    if (-not $git) {
        if (Test-Path $target) {
            $result.status = "nogit"
            $result.detail = "Git not found - using the addon already in your game folder (no auto-update)."
        } else {
            $result.status = "error"
            $result.detail = "Git not found, and the addon is not in your game folder yet. Install Git for Windows or GitHub Desktop, then try again."
        }
        return $result
    }

    # 1) Not there yet: clone a fresh copy.
    if (-not (Test-Path $target)) {
        $addonsDir = Join-Path $gameFolder "Interface\AddOns"
        if (-not (Test-Path $addonsDir)) {
            New-Item -ItemType Directory -Path $addonsDir -Force | Out-Null
        }
        & $git clone --depth 1 $RepoUrl $target 2>$null
        if ($LASTEXITCODE -ne 0) {
            $result.status = "error"
            $result.detail = "Could not download the addon (network problem?)."
            return $result
        }
        $result.detail = "Downloaded the latest addon."
        return $result
    }

    # 2) There, but not a git copy (manually copied in): leave it, still playable.
    & $git -C $target rev-parse --git-dir 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        $result.status = "nogit"
        $result.detail = "Addon found, but it is not a git copy - it will not auto-update. (Delete the folder and press Play to get a fresh one.)"
        return $result
    }

    # 3) A git copy: fetch, then only fast-forward a clean tree.
    & $git -C $target fetch origin main 2>$null
    if ($LASTEXITCODE -ne 0) {
        $result.status = "offline"
        $result.detail = "Could not reach GitHub - starting the game with the addon you already have."
        return $result
    }

    $dirty = & $git -C $target status --porcelain 2>$null
    if ($dirty) {
        $result.status = "local"
        $result.detail = "Your addon folder has local changes - left it alone."
        return $result
    }

    $before = & $git -C $target rev-parse HEAD 2>$null
    & $git -C $target merge --ff-only origin/main 2>$null
    if ($LASTEXITCODE -ne 0) {
        $result.status = "local"
        $result.detail = "Your addon copy has diverged from the repo - left it alone."
        return $result
    }
    $after = & $git -C $target rev-parse HEAD 2>$null
    if ($before -eq $after) {
        $result.detail = "Addon is up to date."
    } else {
        $result.detail = "Addon updated to the latest version."
    }
    return $result
    } finally {
        $ErrorActionPreference = $eap
    }
}

# ---------------- changelog ----------------
# Latest release first. Source of truth: the addon repo's CHANGELOG.md.
# Fetched anonymously from GitHub (public repo - no account, no git);
# falls back to the copy in the installed addon when offline.
function Get-Changelog([string]$gameFolder) {
    $url = "https://raw.githubusercontent.com/silveryxd/SilveryxdUI/main/CHANGELOG.md"
    try {
        $tmp = Join-Path $env:TEMP "sui-launcher-changelog.md"
        Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing -TimeoutSec 8
        if (Test-Path $tmp) { return (Get-Content $tmp -Raw) }
    } catch { }
    if ($gameFolder) {
        $local = Join-Path $gameFolder "Interface\AddOns\SilveryxdUI\CHANGELOG.md"
        if (Test-Path $local) { return (Get-Content $local -Raw) }
    }
    return $null
}

# ---------------- launcher self-update ----------------
# The launcher updates ITSELF from its own repo (SilveryxdUI-Launcher).
# Called on open (main path) and again on Play (safety net).
# Stages the full file set in temp first, and only swaps it in if a file
# actually differs - so a partial download never leaves a broken mix.
# Offline-safe: returns $false (and changes nothing) if GitHub is unreachable.
function Invoke-LauncherUpdate {
    $base  = "https://raw.githubusercontent.com/silveryxd/SilveryxdUI-Launcher/main/"
    $files = @("Launcher.ps1", "Play Azeroth Survivors.vbs", "Troubleshoot.cmd", "README.md", "LICENSE")

    # 1) Stage the full set from GitHub. Any failure = offline / error: bail.
    $stage = Join-Path $env:TEMP "sui-launcher-selfupdate"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    $complete = $true
    foreach ($f in $files) {
        try {
            Invoke-WebRequest -Uri ($base + [uri]::EscapeDataString($f)) -OutFile (Join-Path $stage $f) -UseBasicParsing -TimeoutSec 8
        } catch { $complete = $false; break }
        if (-not (Test-Path (Join-Path $stage $f))) { $complete = $false; break }
    }
    if (-not $complete) { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }; return $false }

    # 2) Compare against the local copy (line endings normalized: GitHub serves
    #    LF, the local files are CRLF). If nothing differs, we're current.
    $norm = { param($s) if ($null -eq $s) { "" } else { ($s -replace "`r`n", "`n").Trim() } }
    $changed = $false
    foreach ($f in $files) {
        $local = Join-Path $ScriptDir $f
        $localText = if (Test-Path $local) { Get-Content $local -Raw } else { $null }
        if ((& $norm $localText) -ne (& $norm (Get-Content (Join-Path $stage $f) -Raw))) { $changed = $true; break }
    }
    if (-not $changed) { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }; return $false }

    # 3) A newer launcher exists - swap the full set into place.
    foreach ($f in $files) {
        Copy-Item -Path (Join-Path $stage $f) -Destination (Join-Path $ScriptDir $f) -Force
    }
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    return $true
}

# ---------------- self test ----------------

if ($SelfTest) {
    Write-Output "== SilveryxdUI launcher self-test =="
    $git  = Find-Git
    Write-Output ("git:         " + $(if ($git) { $git } else { "NOT FOUND" }))
    $state = Get-JsonState
    $hint  = $null
    if ($state) { $hint = $state.gameFolder }
    $game = Resolve-GameFolder $hint
    Write-Output ("game folder: " + $(if ($game) { $game } else { "NOT FOUND (pick one in the launcher)" }))
    if ($game) {
        $upd = Invoke-AddonUpdate $game $git
        Write-Output ("update:      " + $upd.status + " - " + $upd.detail)
    }
    exit 0
}

# ---------------- self-update (before the window) ----------------
# If a newer launcher is on GitHub, apply it and relaunch into the new
# version, so the player immediately gets the latest look/logic. Skipped in
# the relaunched instance (-JustUpdated) - and in self-test, which already
# exited above. At most one relaunch per open.
if (-not $JustUpdated) {
    if (Invoke-LauncherUpdate) {
        $main = Join-Path $ScriptDir "Launcher.ps1"
        $arg  = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$main`" -JustUpdated"
        Start-Process -FilePath "powershell.exe" -ArgumentList $arg
        exit 0
    }
}

# ---------------- window ----------------

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.Text = "SilveryxdUI Launcher"
# ClientSize (not Width/Height) so the caption fits: the old outer-height
# sizing included the title bar, which clipped the bottom line.
$form.ClientSize = New-Object System.Drawing.Size(520, 328)
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.MaximizeBox = $false

$status = New-Object System.Windows.Forms.Label
$status.Location = New-Object System.Drawing.Point(16, 12)
$status.Size = New-Object System.Drawing.Size(488, 28)
$status.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$status.Text = "Loading recent changes..."
$form.Controls.Add($status)

# Changelog panel: latest release first, scrollable. Loaded at startup
# from GitHub (raw file, no git needed), with a fallback to the copy in
# the installed addon when offline.
$changes = New-Object System.Windows.Forms.TextBox
$changes.Location = New-Object System.Drawing.Point(16, 46)
$changes.Size = New-Object System.Drawing.Size(488, 188)
$changes.Multiline = $true
$changes.ReadOnly = $true
$changes.ScrollBars = [System.Windows.Forms.ScrollBars]::Vertical
$changes.WordWrap = $false
$changes.Font = New-Object System.Drawing.Font("Consolas", 9)
$changes.Text = "..."
$form.Controls.Add($changes)

$play = New-Object System.Windows.Forms.Button
$play.Text = "Play"
$play.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
$play.Location = New-Object System.Drawing.Point(16, 248)
$play.Size = New-Object System.Drawing.Size(140, 46)
$form.Controls.Add($play)

$pick = New-Object System.Windows.Forms.Button
$pick.Text = "Choose game folder..."
$pick.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$pick.Location = New-Object System.Drawing.Point(172, 248)
$pick.Size = New-Object System.Drawing.Size(160, 46)
$form.Controls.Add($pick)

$version = New-Object System.Windows.Forms.Label
$version.Location = New-Object System.Drawing.Point(16, 302)
$version.AutoSize = $true
$version.Font = New-Object System.Drawing.Font("Segoe UI", 8)
$version.ForeColor = [System.Drawing.Color]::Gray
$version.Text = "SilveryxdUI Launcher - updates the addon from GitHub, then starts the game."
$form.Controls.Add($version)

# If we can already find the game, the Choose button stays hidden -
# it re-appears on demand (in the Play handler) only when resolution fails.
$state0 = Get-JsonState
$hint0 = $null
if ($state0) { $hint0 = $state0.gameFolder }
$game0 = Resolve-GameFolder $hint0
if ($game0) {
    if ($hint0 -ne $game0) {
        Save-JsonState ([pscustomobject]@{ gameFolder = $game0 })
    }
    $pick.Visible = $false
} else {
    $status.Text = "Where is your game? Click ""Choose game folder..."" and pick the Azeroth Survivors folder (the one with AzerothSurvivorsGame.exe)."
}

# Show what's new (fresh from GitHub, or the installed copy if offline).
# NOTE: the Win32 edit control only breaks lines on CRLF - a bare LF renders
# as nothing - so normalize every line ending to CRLF before displaying.
[void][System.Windows.Forms.Application]::DoEvents()
$text = Get-Changelog $game0
if ($text) {
    $changes.Text = (($text -replace "`r`n", "`n").Replace("`n", "`r`n")).Trim()
} else {
    $changes.Text = "Could not load the changelog right now (offline?).`r`nPlay still works - it will update if it can reach GitHub."
}
if ($game0) {
    $status.Text = "Ready. Game found: " + $game0
}

# --- Play ---
$play.Add_Click({
    $play.Enabled = $false
    $status.Text = "Checking for updates..."
    [void][System.Windows.Forms.Application]::DoEvents()

    # Safety net: make sure the launcher itself is the latest (in case the
    # check on open couldn't reach GitHub). No relaunch - we're about to start
    # the game, so a newer version simply waits for the next open.
    [void](Invoke-LauncherUpdate)

    try {
        $state = Get-JsonState
        $hint = $null
        if ($state) { $hint = $state.gameFolder }
        $game = Resolve-GameFolder $hint

        if (-not $game) {
            $pick.Visible = $true
            $status.Text = "Where is your game? Click ""Choose game folder..."" and pick the Azeroth Survivors folder (the one with AzerothSurvivorsGame.exe)."
            $play.Enabled = $true
            return
        }
        # Remember a folder we found on our own.
        if ($hint -ne $game) {
            Save-JsonState ([pscustomobject]@{ gameFolder = $game })
        }

        $status.Text = "Updating addon..."
        [void][System.Windows.Forms.Application]::DoEvents()
        $git = Find-Git
        $upd = Invoke-AddonUpdate $game $git
        $status.Text = $upd.detail
        [void][System.Windows.Forms.Application]::DoEvents()

        $exe = Join-Path $game $GameExe
        if (Get-Process AzerothSurvivorsGame -ErrorAction SilentlyContinue) {
            $status.Text = $upd.detail + "  The game is already running."
            $play.Enabled = $true
            return
        }
        Start-Process $exe
        $status.Text = $upd.detail + "  Starting the game..."
        $play.Enabled = $true
        Start-Sleep -Milliseconds 700
        $form.Close()
    } catch {
        $status.Text = "Error: " + $_.Exception.Message
        $play.Enabled = $true
    }
})

# --- Choose folder ---
$pick.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Pick your Azeroth Survivors folder (the one containing AzerothSurvivorsGame.exe)"
    $state = Get-JsonState
    if ($state -and $state.gameFolder) { $dlg.SelectedPath = $state.gameFolder }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $picked = $dlg.SelectedPath
        if (-not (Test-GameFolder $picked)) {
            [void][System.Windows.Forms.MessageBox]::Show(
                "That folder does not contain AzerothSurvivorsGame.exe.",
                "Wrong folder", [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        Save-JsonState ([pscustomobject]@{ gameFolder = $picked })
        $pick.Visible = $false
        $status.Text = "Game folder saved: " + $picked
    }
})

# ---------------- run (with a crash net; Troubleshoot.cmd shows it) ----------------

try {
    [void]$form.ShowDialog()
} catch {
    $msg = "SilveryxdUI Launcher error:`n`n" + $_.Exception.Message
    try { [void][System.Windows.Forms.MessageBox]::Show($msg, "SilveryxdUI Launcher") } catch { }
    try { Set-Content -Path (Join-Path $ScriptDir "last-error.txt") -Value $msg -Encoding UTF8 } catch { }
    exit 1
}
