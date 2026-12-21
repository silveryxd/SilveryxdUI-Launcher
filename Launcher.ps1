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
    [switch]$JustUpdated,
    # Dev: skip the self-update step entirely (belt-and-braces next to the
    # version gate - useful when testing with a version lower than remote).
    [switch]$SkipSelfUpdate
)

$ErrorActionPreference = "Stop"

$RepoUrl   = "https://github.com/silveryxd/SilveryxdUI.git"
$AddonDir  = "SilveryxdUI"
$GameExe   = "AzerothSurvivorsGame.exe"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$StateFile = Join-Path $ScriptDir "launcher.json"
# Bump by 1 with every released launcher change. Self-update applies a remote
# version only when it is HIGHER than this one (full refresh), or EQUAL (fill
# in any missing files, and replace art whose hash differs; text is never
# overwritten) - so unpushed local edits at the same version are never
# clobbered by a normal open.
$LauncherVersion = 6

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
    # Artwork + icon ship in the set too: without them, players updating from
    # an earlier launcher would get the new layout but missing art (gray
    # background, default buttons, fallback gold scrollbar thumb, default icon).
    $files = @("Launcher.ps1", "Play Azeroth Survivors.vbs", "Troubleshoot.cmd", "README.md", "LICENSE", "background.jpg", "button.jpg", "scrollbar.jpg", "launcher.ico")

    # 0) Version gate. Fetch just the remote Launcher.ps1 and read its
    #    $LauncherVersion, then pick the kind of pass:
    #      remote >  local -> full refresh: compare + swap anything that differs.
    #      remote = local -> fill-in only: copy any file in $files that is
    #                         MISSING locally, and REPLACE any ART file (jpg/ico)
    #                         whose MD5 differs from the remote - so a changed
    #                         background can still be delivered at an equal
    #                         version. Local TEXT files are NEVER overwritten
    #                         (that is what protects unpushed dev work).
    #                         This also recovers players whose OLDER update
    #                         swapped in this very Launcher.ps1 BEFORE the art
    #                         joined $files - their one-shot update brought the
    #                         new code but not the graphics, and a "strictly
    #                         higher" gate refuses to run (3 is not > 3), so
    #                         the art could never arrive on its own.
    #      remote <  local -> never downgrade; do nothing.
    try {
        $remote = (Invoke-WebRequest -Uri ($base + "Launcher.ps1") -UseBasicParsing -TimeoutSec 8).Content
    } catch { return $false }
    if (-not [bool]($remote -match '\$LauncherVersion\s*=\s*(\d+)')) { return $false }
    $remoteVersion = [int]$Matches[1]
    if ($remoteVersion -lt $LauncherVersion) { return $false }
    $fillMissingOnly = ($remoteVersion -eq $LauncherVersion)

    # 1) Stage the full set from GitHub. Any failure = offline / error: bail.
    $stage = Join-Path $env:TEMP "sui-launcher-selfupdate"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    $complete = $true
    foreach ($f in $files) {
        # Fill-in mode: skip existing TEXT files (they are never overwritten),
        # but still fetch existing ART files so their hashes can be compared
        # (a changed background must be replaceable at an equal version).
        if ($fillMissingOnly -and (Test-Path (Join-Path $ScriptDir $f)) -and ($f -notlike "*.jpg" -and $f -notlike "*.ico")) { continue }
        try {
            Invoke-WebRequest -Uri ($base + [uri]::EscapeDataString($f)) -OutFile (Join-Path $stage $f) -UseBasicParsing -TimeoutSec 8
        } catch {
            if ($fillMissingOnly -and (Test-Path (Join-Path $ScriptDir $f))) { continue } # flaky: keep the local art
            $complete = $false; break
        }
        if (-not (Test-Path (Join-Path $stage $f))) {
            if ($fillMissingOnly -and (Test-Path (Join-Path $ScriptDir $f))) { continue }
            $complete = $false; break
        }
    }
    if (-not $complete) { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }; return $false }

    # 2) Compare against the local copy. Text files: line endings normalized
    #    (GitHub serves LF, the local files are CRLF). Binary art (jpg, ico):
    #    MD5 hash of the raw bytes (byte-exact, and PS 5.1 can't call
    #    SequenceEquals generic). If nothing differs, we're current.
    $norm = { param($s) if ($null -eq $s) { "" } else { ($s -replace "`r`n", "`n").Trim() } }
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $changed = $false
    foreach ($f in $files) {
        $local = Join-Path $ScriptDir $f
        if ($fillMissingOnly) {
            # Equal-version pass: a change is "a file we should have is absent
            # locally", OR "an ART file whose MD5 differs from the remote".
            # Existing text files never count as changed (see the swap).
            if (-not (Test-Path $local)) { $changed = $true; break }
            if ($f -like "*.jpg" -or $f -like "*.ico") {
                $stagedF = Join-Path $stage $f
                if (Test-Path $stagedF) {
                    $lb = [System.IO.File]::ReadAllBytes($local)
                    $sb = [System.IO.File]::ReadAllBytes($stagedF)
                    if (([BitConverter]::ToString($md5.ComputeHash($lb))) -ne ([BitConverter]::ToString($md5.ComputeHash($sb)))) { $changed = $true; break }
                }
            }
        }
        elseif ($f -like "*.jpg" -or $f -like "*.ico") {
            $lb = $null
            if (Test-Path $local) { $lb = [System.IO.File]::ReadAllBytes($local) }
            $sb = [System.IO.File]::ReadAllBytes((Join-Path $stage $f))
            if (($null -eq $lb) -or (([BitConverter]::ToString($md5.ComputeHash($lb))) -ne ([BitConverter]::ToString($md5.ComputeHash($sb))))) { $changed = $true; break }
        } else {
            $localText = if (Test-Path $local) { Get-Content $local -Raw } else { $null }
            if ((& $norm $localText) -ne (& $norm (Get-Content (Join-Path $stage $f) -Raw))) { $changed = $true; break }
        }
    }
    if (-not $changed) { if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }; return $false }

    # 3) Put the staged files into place. A full refresh overwrites everything.
    #    A fill-in pass copies a file only if it is MISSING locally, or if it
    #    is ART whose MD5 differs from the remote - existing text files are
    #    never clobbered (so local edits at an equal version stay safe).
    foreach ($f in $files) {
        if ($fillMissingOnly) {
            $localF = Join-Path $ScriptDir $f
            if (Test-Path $localF) {
                if ($f -notlike "*.jpg" -and $f -notlike "*.ico") { continue } # text: never overwrite
                $stagedF = Join-Path $stage $f
                if (-not (Test-Path $stagedF)) { continue }                   # fetch failed: keep local
                $lb = [System.IO.File]::ReadAllBytes($localF)
                $sb = [System.IO.File]::ReadAllBytes($stagedF)
                if (([BitConverter]::ToString($md5.ComputeHash($lb))) -eq ([BitConverter]::ToString($md5.ComputeHash($sb)))) { continue } # identical art: keep
            }
        }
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
# exited above. At most one relaunch per open. -SkipSelfUpdate is the dev
# escape hatch (it skips this whole step); the version gate inside
# Invoke-LauncherUpdate is the belt-and-braces second line of defence.
if (-not $JustUpdated -and -not $SkipSelfUpdate) {
    if (Invoke-LauncherUpdate) {
        $main = Join-Path $ScriptDir "Launcher.ps1"
        $arg  = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$main`" -JustUpdated"
        Start-Process -FilePath "powershell.exe" -ArgumentList $arg
        exit 0
    }
}

# ---------------- folder shortcut ----------------
# Keep a local "Play Azeroth Survivors.lnk" next to the launcher so players
# can double-click a real icon: wscript.exe -> the .vbs -> hidden PowerShell
# -> this window. Recreated/updated on every launch. It is path-specific, so
# *.lnk is gitignored and never committed.
try {
    $sh    = New-Object -ComObject WScript.Shell
    $vbs   = Join-Path $PSScriptRoot "Play Azeroth Survivors.vbs"
    $lnk   = Join-Path $PSScriptRoot "Play Azeroth Survivors.lnk"
    $sc    = $sh.CreateShortcut($lnk)
    $sc.TargetPath       = Join-Path $env:SystemRoot "wscript.exe"
    $sc.Arguments        = '"' + $vbs + '"'
    $sc.WorkingDirectory = $PSScriptRoot
    $sc.IconLocation     = Join-Path $PSScriptRoot "launcher.ico"
    [void]$sc.Save()
} catch { }

# ---------------- window ----------------

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Theme the whole app (flat/themed controls). Must run once, before any
# control is created, so it applies to the form and every child.
[void][System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = "SilveryxdUI Launcher"
# ClientSize (not Width/Height) so the caption fits: the old outer-height
# sizing included the title bar, which clipped the bottom line.
# 960x400 matches the artwork's own proportions (1493x640).
$form.ClientSize = New-Object System.Drawing.Size(960, 540)
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedSingle
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.MaximizeBox = $false
# DoubleBuffered is a protected Control member (PowerShell can't set it
# directly) - look the property up and set it via reflection; reduces
# flicker while the artwork background stretches in.
$doubleBuf = $form.GetType().GetProperties([System.Reflection.BindingFlags]::Instance -bor [System.Reflection.BindingFlags]::NonPublic) | Where-Object { $_.Name -eq "DoubleBuffered" } | Select-Object -First 1
[void]$doubleBuf.SetValue($form, $true)
# Base window colour: dark, so that if the background artwork is ever missing
# or fails to load, the window still reads dark instead of flashing bright
# white. When the artwork does load it covers this, so it is invisible then.
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml("#14171D")

# Artwork background. The bytes are copied into memory before GDI+ sees
# them: Image.FromFile would keep background.jpg locked, which would
# block the self-updater from overwriting it on the next release.
$bgPath = Join-Path $PSScriptRoot "background.jpg"
if (Test-Path $bgPath) {
    $bgBytes = [System.IO.File]::ReadAllBytes($bgPath)
    $bgStream = New-Object System.IO.MemoryStream(, $bgBytes)
    $form.BackgroundImage = [System.Drawing.Image]::FromStream($bgStream)
    $form.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch
}

# Labels sit directly on the artwork: transparent back, light gray text
# (#D0D6E0) so they read against the dark frame.
$status = New-Object System.Windows.Forms.Label
$status.Location = New-Object System.Drawing.Point(16, 12)
$status.Size = New-Object System.Drawing.Size(488, 28)
$status.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$status.BackColor = [System.Drawing.Color]::Transparent
$status.ForeColor = [System.Drawing.Color]::FromArgb(0xD0, 0xD6, 0xE0)
$status.Text = "Loading recent changes..."
$form.Controls.Add($status)

# Changelog box: latest release first, loaded at startup from GitHub (raw
# file, no git needed), with a fallback to the copy in the installed addon
# when offline.
#
# A RichTextBox with ScrollBars=None cannot be scrolled from PowerShell -
# the Win32 scroll APIs are no-ops on it. So it is placed inside a clipping
# Panel ("the view"): the text box is sized to its FULL content height and
# scrolled by shifting Location.Y to -offset; the Panel (a parent window)
# clips the overflow. A custom art scrollbar beside it drives the offset.
# RichTextBox (not TextBox): BorderStyle None gives a true borderless box
# that can sit inside the artwork's frame.
Add-Type -ReferencedAssemblies "System.Drawing" @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public class SuiSbCrop {
    private static byte[] Mask(Bitmap bmp, int tol, out int w, out int h) {
        w = bmp.Width; h = bmp.Height;
        var data = bmp.LockBits(new Rectangle(0,0,w,h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] raw = new byte[Math.Abs(data.Stride)*h];
        Marshal.Copy(data.Scan0, raw, 0, raw.Length);
        bmp.UnlockBits(data);
        int bgB=raw[0],bgG=raw[1],bgR=raw[2];
        byte[] fg=new byte[w*h];
        for(int i=0;i<w*h;i++){int o=i*4;fg[i]=(byte)((Math.Abs(raw[o]-bgB)>tol||Math.Abs(raw[o+1]-bgG)>tol||Math.Abs(raw[o+2]-bgR)>tol)?1:0);}
        return fg;
    }
    private static Bitmap CropBox(Image img,int[] bx){
        int cw=bx[2]-bx[0]+1,ch=bx[3]-bx[1]+1;
        var ob=new Bitmap(cw,ch);
        using(var g=Graphics.FromImage(ob)) g.DrawImage(img,new Rectangle(0,0,cw,ch),new Rectangle(bx[0],bx[1],cw,ch),GraphicsUnit.Pixel);
        return ob;
    }
    // Find the non-background clusters, merge nearby ones, and return the 4
    // pieces ordered [track, thumb, up, down]. Two tallest = track + thumb;
    // the other two, left-to-right = up then down.
    public static Bitmap[] Pieces(string path,int tol,int mergePx){
        using(Image img=Image.FromFile(path)){
            using(Bitmap bmp=new Bitmap(img)){
                int w,h; byte[] fg=Mask(bmp,tol,out w,out h);
                var q=new Queue<int>(); var boxes=new List<int[]>(); byte[] vis=new byte[w*h];
                for(int i=0;i<w*h;i++){
                    if(fg[i]==0||vis[i]==1)continue;
                    int minx=w,miny=h,maxx=0,maxy=0; q.Enqueue(i);vis[i]=1;
                    while(q.Count>0){
                        int c=q.Dequeue(); int x=c%w,y=c/w;
                        if(x<minx)minx=x; if(y<miny)miny=y; if(x>maxx)maxx=x; if(y>maxy)maxy=y;
                        if(x>0&&fg[c-1]==1&&vis[c-1]==0){vis[c-1]=1;q.Enqueue(c-1);}
                        if(x<w-1&&fg[c+1]==1&&vis[c+1]==0){vis[c+1]=1;q.Enqueue(c+1);}
                        if(y>0&&fg[c-w]==1&&vis[c-w]==0){vis[c-w]=1;q.Enqueue(c-w);}
                        if(y<h-1&&fg[c+w]==1&&vis[c+w]==0){vis[c+w]=1;q.Enqueue(c+w);}
                    }
                    boxes.Add(new int[]{minx,miny,maxx,maxy});
                }
                bool changed=true;
                while(changed){changed=false;outer:
                    for(int i=0;i<boxes.Count;i++){for(int j=i+1;j<boxes.Count;j++){
                        int[]a=boxes[i],b=boxes[j];
                        int dx=Math.Max(a[0]-b[2],b[0]-a[2]); int dy=Math.Max(a[1]-b[3],b[1]-a[3]);
                        if(dx<=mergePx&&dy<=mergePx){
                            boxes[i]=new int[]{Math.Min(a[0],b[0]),Math.Min(a[1],b[1]),Math.Max(a[2],b[2]),Math.Max(a[3],b[3])};
                            boxes.RemoveAt(j);changed=true;goto outer;
                        }}}
                }
                if(boxes.Count<4)return null;
                int b1=-1,b2=-1;
                for(int i=0;i<boxes.Count;i++){int hi=boxes[i][3]-boxes[i][1];
                    if(b1<0||hi>(boxes[b1][3]-boxes[b1][1])){b2=b1;b1=i;}
                    else if(b2<0||hi>(boxes[b2][3]-boxes[b2][1])){b2=i;}}
                int[] track=boxes[b1],thumb=boxes[b2],up=null,down=null;
                for(int i=0;i<boxes.Count;i++){
                    if(ReferenceEquals(boxes[i],track)||ReferenceEquals(boxes[i],thumb))continue;
                    if(up==null)up=boxes[i];else down=boxes[i];
                }
                if(up==null||down==null)return null;
                if(up[0]>down[0]){int[]t=up;up=down;down=t;}
                return new Bitmap[]{CropBox(img,track),CropBox(img,thumb),CropBox(img,up),CropBox(img,down)};
            }
        }
    }
}
'@

# Scrollbar layout: host is 14 wide x 220 tall at X=606, Y=202. Arrows are
# 14px bands top and bottom; the track (where the thumb travels) is between.
$SbViewW    = 260
$SbViewH    = 220
$SbArrowH   = 14
$SbTrackTop = 14
$SbTrackBot = 206
$SbTrackH   = $SbTrackBot - $SbTrackTop   # 192

$SbDark = [System.Drawing.Color]::FromArgb(0x16, 0x18, 0x1D)

# Viewport: a plain Panel that clips the full-height text box inside it.
$sbView = New-Object System.Windows.Forms.Panel
$sbView.Location = New-Object System.Drawing.Point(346, 202)
$sbView.Size = New-Object System.Drawing.Size($SbViewW, $SbViewH)
$sbView.BackColor = $SbDark

# The text box: borderless, sized to full content height (set in
# Initialize-Sb) so it can be shifted up to scroll.
$changes = New-Object System.Windows.Forms.RichTextBox
$changes.Location = New-Object System.Drawing.Point(0, 0)
$changes.Size = New-Object System.Drawing.Size($SbViewW, $SbViewH)
# Keep it editable while we fill it: calling AppendText / SelectionFont /
# SelectionColor / SelectedText on a ReadOnly RichTextBox makes the native
# RichEdit emit MessageBeep (the startup ding). Locked read-only again below,
# after every text/format call has finished.
$changes.ReadOnly = $false
$changes.TabStop = $false
$changes.BackColor = $SbDark
$changes.ForeColor = [System.Drawing.Color]::FromArgb(0xE6, 0xED, 0xF3)
$changes.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$changes.ScrollBars = [System.Windows.Forms.RichTextBoxScrollBars]::None
$changes.Font = New-Object System.Drawing.Font("Segoe UI", 9.5)
$changes.Text = "..."
$sbView.Controls.Add($changes)
$form.Controls.Add($sbView)

# Auto-crop the four art pieces from scrollbar.jpg (track, thumb, up, down).
# The art is on a #16181D field, so everything that differs from the corner
# pixel clusters into the four pieces. Runs once at startup; the returned
# bitmaps are owned by us, so scrollbar.jpg stays free for self-update.
$pieces = $null
$sbArtPath = Join-Path $PSScriptRoot "scrollbar.jpg"
if (Test-Path $sbArtPath) { $pieces = [SuiSbCrop]::Pieces($sbArtPath, 32, 16) }

# Thumb geometry. With art, the thumb fills the whole 14px track. If the art
# is missing, fall back to a styled gold thumb (10px wide, centered).
$sbThumbX = 0
$sbThumbW = 14
if (-not $pieces) {
    $sbThumbX = 2
    $sbThumbW = 10
}

# Scrollbar host + track + thumb + arrows. If the art is missing, the host
# still works (plain dark panels) so the changelog remains scrollable.
$sbHost = New-Object System.Windows.Forms.Panel
$sbHost.Location = New-Object System.Drawing.Point(606, 202)
$sbHost.Size = New-Object System.Drawing.Size(14, $SbViewH)
$sbHost.BackColor = $SbDark

$sbTrack = New-Object System.Windows.Forms.Panel
$sbTrack.Location = New-Object System.Drawing.Point(0, $SbTrackTop)
$sbTrack.Size = New-Object System.Drawing.Size(14, $SbTrackH)
$sbTrack.BackColor = $SbDark
if ($pieces) { $sbTrack.BackgroundImage = $pieces[0]; $sbTrack.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch }

$sbThumb = New-Object System.Windows.Forms.Panel
$sbThumb.Location = New-Object System.Drawing.Point($sbThumbX, $SbTrackTop)
$sbThumb.Size = New-Object System.Drawing.Size($sbThumbW, $SbTrackH)
$sbThumb.BackColor = $SbDark
if ($pieces) {
    $sbThumb.BackgroundImage = $pieces[1]
    $sbThumb.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch
} else {
    # No art: gold/bronze thumb, 10px wide and centered in the 14px track,
    # so it is always visible and draggable. The thin highlight border is
    # painted (BorderColor does not resolve in every PowerShell session).
    $sbThumb.BackColor = [System.Drawing.Color]::FromArgb(0xC8, 0x9B, 0x3C)
    $sbThumb.Add_Paint({
        param($s, $e)
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(0xF5, 0xB9, 0x42))
        [void]$e.Graphics.DrawRectangle($pen, 0, 0, $sbThumb.Width - 1, $sbThumb.Height - 1)
        [void]$pen.Dispose()
    })
}
$sbThumb.Cursor = [System.Windows.Forms.Cursors]::Hand

$sbUp = New-Object System.Windows.Forms.Panel
$sbUp.Location = New-Object System.Drawing.Point(0, 0)
$sbUp.Size = New-Object System.Drawing.Size(14, $SbArrowH)
$sbUp.BackColor = $SbDark
if ($pieces) { $sbUp.BackgroundImage = $pieces[2]; $sbUp.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch }
$sbUp.Cursor = [System.Windows.Forms.Cursors]::Hand

$sbDown = New-Object System.Windows.Forms.Panel
$sbDown.Location = New-Object System.Drawing.Point(0, $SbTrackBot)
$sbDown.Size = New-Object System.Drawing.Size(14, $SbArrowH)
$sbDown.BackColor = $SbDark
if ($pieces) { $sbDown.BackgroundImage = $pieces[3]; $sbDown.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch }
$sbDown.Cursor = [System.Windows.Forms.Cursors]::Hand

$sbHost.Controls.Add($sbTrack)
$sbHost.Controls.Add($sbThumb)
$sbHost.Controls.Add($sbUp)
$sbHost.Controls.Add($sbDown)
# Controls added first sit at the front of the z-order, so the track (added
# before the thumb) would paint over it. Bring the thumb to the front so it
# renders visibly over the rail.
$sbThumb.BringToFront()
$form.Controls.Add($sbHost)

# Shared scroll state (read and mutated by the event handlers).
$sbState = New-Object psobject -Property @{
    maxScroll  = 0
    travel     = 0
    thumbH     = 0
    pos        = 0
    dragging   = $false
    grabOffset = 0
    step       = [int]$changes.Font.Height
    trackTop   = $SbTrackTop
    trackBot   = $SbTrackBot
}

# Move the text box and the thumb together, clamped to [0, maxScroll].
function Set-SbPos([double]$pos) {
    if ($sbState.maxScroll -le 0) { return }
    if ($pos -lt 0) { $pos = 0 }
    if ($pos -gt $sbState.maxScroll) { $pos = $sbState.maxScroll }
    $sbState.pos = $pos
    $changes.Location = New-Object System.Drawing.Point(0, -[int]$pos)
    if ($sbState.travel -le 0) { $top = $sbState.trackTop }
    else { $top = $sbState.trackTop + [int](($pos / $sbState.maxScroll) * $sbState.travel) }
    $sbThumb.Location = New-Object System.Drawing.Point($sbThumbX, $top)
}

# Measure the loaded text, size the inner text box to its full height,
# size the thumb, and hide the whole scrollbar if the content already fits.
function Initialize-Sb {
    [void][System.Windows.Forms.Application]::DoEvents()
    $lastY = [int]$changes.GetPositionFromCharIndex($changes.TextLength).Y
    $contentH = $lastY + [int]$changes.Font.Height
    if ($contentH -lt $SbViewH) { $contentH = $SbViewH }
    $changes.Size = New-Object System.Drawing.Size($SbViewW, $contentH)
    $changes.Location = New-Object System.Drawing.Point(0, 0)
    [void][System.Windows.Forms.Application]::DoEvents()
    $sbState.maxScroll = [Math]::Max(0, $contentH - $SbViewH)
    if ($sbState.maxScroll -gt 0) {
        $sbState.thumbH = [int]($SbTrackH * $SbViewH / $contentH)
        if ($sbState.thumbH -lt 20) { $sbState.thumbH = 20 }
        if ($sbState.thumbH -gt $SbTrackH) { $sbState.thumbH = $SbTrackH }
    } else {
        $sbState.thumbH = $SbTrackH
    }
    $sbState.travel = $SbTrackBot - $SbTrackTop - $sbState.thumbH
    $sbThumb.Size = New-Object System.Drawing.Size($sbThumbW, $sbState.thumbH)
    $sbHost.Visible = ($sbState.maxScroll -gt 0)
    Set-SbPos 0
}

# Thumb drag: press on the thumb, move, release. The host captures the mouse
# so dragging continues past the thumb.
$sbThumb.Add_MouseDown({
    param($s, $e)
    if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    $sbState.dragging = $true
    $sbState.grabOffset = $e.Y
    $sbHost.Capture = $true
})
$sbHost.Add_MouseMove({
    param($s, $e)
    if (-not $sbState.dragging) { return }
    $top = $e.Y - $sbState.grabOffset
    if ($top -lt $sbState.trackTop) { $top = $sbState.trackTop }
    if ($top -gt ($sbState.trackBot - $sbState.thumbH)) { $top = $sbState.trackBot - $sbState.thumbH }
    if ($sbState.travel -gt 0) { $pos = ($top - $sbState.trackTop) / $sbState.travel * $sbState.maxScroll } else { $pos = 0 }
    Set-SbPos $pos
})
$sbHost.Add_MouseUp({
    param($s, $e)
    if ($sbState.dragging) { $sbState.dragging = $false; $sbHost.Capture = $false }
})

# Arrows: one line of text per click.
$sbUp.Add_Click({ param($s, $e); Set-SbPos ($sbState.pos - $sbState.step) })
$sbDown.Add_Click({ param($s, $e); Set-SbPos ($sbState.pos + $sbState.step) })

# Mouse wheel over the text: three lines per notch. A native RichTextBox
# with ScrollBars=None does not wheel-scroll on its own, and WM_MOUSEWHEEL
# is delivered to the control under the cursor (the text box, not its
# parent panel - it does not bubble), so the handler must live on the
# RichTextBox itself.
$changes.Add_MouseWheel({
    param($s, $e)
    Set-SbPos ($sbState.pos - ($e.Delta / 120) * $sbState.step * 3)
})

# Button plate: auto-crop the dark outer border of button.jpg. The art has
# a #14171D margin around the metallic plate, so keep the union bounding box
# of every pixel that differs from the corner colour (tolerance 32). Runs
# once at startup; the resulting Bitmap is owned by us, so button.jpg stays
# free for the self-updater to overwrite.
Add-Type -ReferencedAssemblies "System.Drawing" @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public class SuiPlate {
    public static Bitmap Crop(string path, int tol) {
        using (Image img = Image.FromFile(path)) {
            using (Bitmap bmp = new Bitmap(img)) {
                int w = bmp.Width, h = bmp.Height;
                var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                byte[] raw = new byte[Math.Abs(data.Stride) * h];
                Marshal.Copy(data.Scan0, raw, 0, raw.Length);
                bmp.UnlockBits(data);
                int bgB = raw[0], bgG = raw[1], bgR = raw[2];
                int minx = w, miny = h, maxx = 0, maxy = 0, found = 0;
                for (int i = 0; i < w * h; i++) {
                    int o = i * 4;
                    if (Math.Abs(raw[o] - bgB) > tol || Math.Abs(raw[o + 1] - bgG) > tol || Math.Abs(raw[o + 2] - bgR) > tol) {
                        int x = i % w, y = i / w;
                        if (x < minx) minx = x; if (y < miny) miny = y;
                        if (x > maxx) maxx = x; if (y > maxy) maxy = y;
                        found = 1;
                    }
                }
                if (found == 0) return new Bitmap(img);
                int cw = maxx - minx + 1, ch = maxy - miny + 1;
                var cropped = new Bitmap(cw, ch);
                using (var g = Graphics.FromImage(cropped))
                    g.DrawImage(img, new Rectangle(0, 0, cw, ch), new Rectangle(minx, miny, cw, ch), GraphicsUnit.Pixel);
                return cropped;
            }
        }
    }
}
'@

$plate = $null
$platePath = Join-Path $PSScriptRoot "button.jpg"
if (Test-Path $platePath) { $plate = [SuiPlate]::Crop($platePath, 32) }

# Both buttons sit on the plate art: flat chromeless WinForms, the plate
# stretched to fill, bold #F5B942 text. Location and Size are set by
# Set-ButtonLayout so the row stays centred on X=480.
$play = New-Object System.Windows.Forms.Button
$play.Text = "Play"
$play.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
$play.ForeColor = [System.Drawing.Color]::FromArgb(0xF5, 0xB9, 0x42)
$play.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$play.FlatAppearance.BorderSize = 0
$play.BackColor = [System.Drawing.Color]::Transparent
if ($plate) {
    $play.BackgroundImage = $plate
    $play.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch
}
$form.Controls.Add($play)

$pick = New-Object System.Windows.Forms.Button
$pick.Text = "Locate Game"
$pick.Font = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
$pick.ForeColor = [System.Drawing.Color]::FromArgb(0xF5, 0xB9, 0x42)
$pick.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$pick.FlatAppearance.BorderSize = 0
$pick.BackColor = [System.Drawing.Color]::Transparent
if ($plate) {
    $pick.BackgroundImage = $plate
    $pick.BackgroundImageLayout = [System.Windows.Forms.ImageLayout]::Stretch
}
# Default geometry matches the side-by-side row, so the button can never sit
# at the WinForms default (0, 0) even before Set-ButtonLayout first runs.
$pick.Location = New-Object System.Drawing.Point(488, 458)
$pick.Size     = New-Object System.Drawing.Size(175, 52)
$form.Controls.Add($pick)

# Centre the button row on X=480: Play alone takes the wide plate; when
# Locate Game appears beside it, both share the row (still centred).
# Explicit -ShowLocate: .Visible is not reliable before the form is shown,
# so callers pass the intended state.
function Set-ButtonLayout([bool]$ShowLocate) {
    if ($ShowLocate) {
        $play.Location = New-Object System.Drawing.Point(297, 458)
        $play.Size     = New-Object System.Drawing.Size(175, 52)
        $pick.Location = New-Object System.Drawing.Point(488, 458)
        $pick.Size     = New-Object System.Drawing.Size(175, 52)
    } else {
        $play.Location = New-Object System.Drawing.Point(380, 458)
        $play.Size     = New-Object System.Drawing.Size(200, 52)
    }
}

# Footer sits over busy character artwork in the piece (verified against a
# crop of background.jpg) - created but hidden, so it can be re-shown
# anywhere later without touching the layout.
$version = New-Object System.Windows.Forms.Label
$version.Location = New-Object System.Drawing.Point(16, 302)
$version.AutoSize = $true
$version.Font = New-Object System.Drawing.Font("Segoe UI", 8)
$version.BackColor = [System.Drawing.Color]::Transparent
$version.ForeColor = [System.Drawing.Color]::FromArgb(0xD0, 0xD6, 0xE0)
$version.Visible = $false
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
    $pick.Visible = $false   # hidden by default - re-appears on demand if detection fails
} else {
    $status.Text = "Where is your game? Click ""Locate Game"" and pick the Azeroth Survivors folder (the one with AzerothSurvivorsGame.exe)."
}
Set-ButtonLayout -ShowLocate (-not $game0)   # visible only when the game could not be auto-detected

# Show what's new (fresh from GitHub, or the installed copy if offline).
# The Markdown is rendered as styled lines while it is appended - no raw
# symbols:
#   "# "   -> gold bold 11pt
#   "## "  -> ice-blue bold 10pt
#   "- "   -> bullet, 9.5pt
#   body   -> soft gray 9.5pt
# NOTE: the Win32 edit control only breaks lines on CRLF - a bare LF renders
# as nothing - so normalize every line ending to CRLF before appending.
function Set-ChangelogRich([string]$md) {
    $norm = (($md -replace "`r`n", "`n").Replace("`n", "`r`n")).Trim()
    # Bullet built from its code point: this .ps1 has no UTF-8 BOM, so a
    # literal bullet character would be mis-decoded as ANSI.
    $bullet = [string][char]0x2022
    $fBase = New-Object System.Drawing.Font("Segoe UI", 9.5)
    $fH1   = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $fH2   = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
    $cH1   = [System.Drawing.Color]::FromArgb(0xF5, 0xB9, 0x42)
    $cH2   = [System.Drawing.Color]::FromArgb(0x79, 0xC0, 0xFF)
    $cLi   = [System.Drawing.Color]::FromArgb(0xE6, 0xED, 0xF3)
    $cBd   = [System.Drawing.Color]::FromArgb(0xD0, 0xD6, 0xE0)
    $linesArr = @($norm -split "`r`n")
    $changes.Clear()
    for ($i = 0; $i -lt $linesArr.Count; $i++) {
        $t = $linesArr[$i].TrimStart()
        if ($t.StartsWith("## "))    { $txt = $t.Substring(3); $f = $fH2; $c = $cH2 }
        elseif ($t.StartsWith("# ")) { $txt = $t.Substring(2); $f = $fH1; $c = $cH1 }
        elseif ($t.StartsWith("- ")) { $txt = $bullet + " " + $t.Substring(2); $f = $fBase; $c = $cLi }
        else                         { $txt = $t; $f = $fBase; $c = $cBd }
        $changes.SelectionStart = $changes.TextLength
        $changes.SelectionLength = 0
        $changes.SelectionFont = $f
        $changes.SelectionColor = $c
        $changes.SelectedText = $txt
        if ($i -lt $linesArr.Count - 1) {
            # CRLF at base size, so blank lines stay the same height as body
            # lines (a 11pt paragraph mark would inflate them).
            $changes.SelectionFont = $fBase
            $changes.SelectionColor = $cBd
            $changes.SelectedText = "`r`n"
        }
    }
}

[void][System.Windows.Forms.Application]::DoEvents()
$text = Get-Changelog $game0
if ($text) {
    Set-ChangelogRich $text
} else {
    $changes.Text = "Could not load the changelog right now (offline?).`r`nPlay still works - it will update if it can reach GitHub."
}
# All text and per-line formatting is done - lock the box read-only now.
# (Set here, not at creation: flipping ReadOnly *after* the fill is what
# keeps the fill itself from emitting the native RichEdit MessageBeep.)
$changes.ReadOnly = $true
# (Zero-length Select moved to the Shown event, with the form's KeyPress
# handler, to keep startup side effects off the build path.)
# Now that the real text is in, size the text box to its full content height,
# size the thumb, and show the scrollbar only if the content overflows.
Initialize-Sb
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
            Set-ButtonLayout -ShowLocate $true
            $status.Text = "Where is your game? Click ""Locate Game"" and pick the Azeroth Survivors folder (the one with AzerothSurvivorsGame.exe)."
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

# --- Locate Game ---
$pick.Add_Click({
    # Modern file picker: the user selects the game's .exe directly; the
    # parent directory is the game folder.
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = "Select AzerothSurvivorsGame.exe"
    $dlg.Filter = "Azeroth Survivors (AzerothSurvivorsGame.exe)|AzerothSurvivorsGame.exe|Executables (*.exe)|*.exe"
    $dlg.CheckFileExists = $true
    $state = Get-JsonState
    if ($state -and $state.gameFolder) { $dlg.InitialDirectory = $state.gameFolder }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        # The exe lives at the root of the game folder.
        $picked = [System.IO.Path]::GetDirectoryName($dlg.FileName)
        if (-not (Test-GameFolder $picked)) {
            [void][System.Windows.Forms.MessageBox]::Show(
                "That folder does not contain AzerothSurvivorsGame.exe.",
                "Wrong folder", [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning)
            return
        }
        Save-JsonState ([pscustomobject]@{ gameFolder = $picked })
        $pick.Visible = $false
        Set-ButtonLayout -ShowLocate $false
        $status.Text = "Game folder saved: " + $picked
    }
})

# Form finishing touches, applied once everything above has run and the game
# folder (if any) is known.
#
# Native dark title bar: DWM attribute 20 (DWMWA_USE_IMMERSIVE_DARK_MODE).
# Best-effort - DWM returns an error on older builds / some sessions, which we
# swallow so the launcher still opens with a normal (light) caption.
Add-Type @'
using System;
using System.Runtime.InteropServices;
public class SuiDwm {
    [DllImport("dwmapi.dll", PreserveSig = true)]
    public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);
}
'@
try {
    [void]$form.Handle
    $dwmDark = 1
    [void][SuiDwm]::DwmSetWindowAttribute($form.Handle, 20, [ref]$dwmDark, 4)
} catch { }

# Title-bar / taskbar icon: our own launcher.ico first; if it is missing or
# unreadable, fall back to the game's exe icon (when the game is known); if
# not even that, the default form icon remains.
$iconSet = $false
$icoPath = Join-Path $PSScriptRoot "launcher.ico"
if (Test-Path $icoPath) {
    # This .NET profile has no Icon::FromFile, but the Icon(String) ctor works.
    try { $form.Icon = New-Object System.Drawing.Icon($icoPath); $iconSet = $true } catch { }
}
if (-not $iconSet -and $game0) {
    $gameExePath = Join-Path $game0 $GameExe
    if (Test-Path $gameExePath) {
        try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($gameExePath) } catch { }
    }
}

# Startup dings / stray selection: with no control accepting the keystroke,
# Windows plays the system beep and the text box paints a white selection.
# Swallow Enter and Escape (the keys the form never accepts) everywhere
# except when a button actually has focus - then Enter must still press that
# button. Marking KeyDown/KeyPress Handled stops the keystroke from ever
# reaching the native RichEdit, which is what actually emits the beep.
# (Only .Handled is used: this .NET profile's event objects do not expose
# SuppressKey/SuppressKeyPress, so touching them would crash the handler.)
$form.KeyPreview = $true
$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Escape -or
        ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter -and $s.ActiveControl -isnot [System.Windows.Forms.Button])) {
        $e.Handled = $true
    }
})
$form.Add_KeyPress({
    param($s, $e)
    if ($e.KeyChar -eq [char]13 -and $s.ActiveControl -isnot [System.Windows.Forms.Button]) {
        $e.Handled = $true
    }
})

# Parentless ShowDialog can fire the activation beep in some sessions;
# explicitly activating the form on load keeps the focus handoff clean.
$form.Add_Load({
    param($s, $e)
    [void]$form.Activate()
})

# Zero-length selection at the top: without this, the control's default
# selection paints the first line with a white highlight. Done in Shown
# (after the form is up) instead of during build.
$form.Add_Shown({
    param($s, $e)
    $changes.Select(0, 0)
    # .Visible IS reliable here (the form is live), so mirror it into the
    # button row one last time before the user sees it.
    Set-ButtonLayout -ShowLocate $pick.Visible
    # Clean initial focus: the native RichEdit beeps while it holds stray
    # focus, so the Play button owns it from the first frame.
    [void]$play.Focus()
})

# ---------------- run (with a crash net; Troubleshoot.cmd shows it) ----------------

# Re-assert the button row right before the form opens, so the on-screen
# layout always matches Set-ButtonLayout (also keeps the preview accurate).
Set-ButtonLayout -ShowLocate (-not $game0)   # visible only when the game could not be auto-detected

# Run the form through the application message loop instead of a parentless
# ShowDialog(): a modal dialog with no parent window triggers a Windows modal
# activation beep on some sessions. Run() starts the loop and returns cleanly
# when the window is closed, so the try/catch crash net below still works.
try {
    [System.Windows.Forms.Application]::Run($form)
} catch {
    $msg = "SilveryxdUI Launcher error:`n`n" + $_.Exception.Message
    try { [void][System.Windows.Forms.MessageBox]::Show($msg, "SilveryxdUI Launcher") } catch { }
    try { Set-Content -Path (Join-Path $ScriptDir "last-error.txt") -Value $msg -Encoding UTF8 } catch { }
    exit 1
}
