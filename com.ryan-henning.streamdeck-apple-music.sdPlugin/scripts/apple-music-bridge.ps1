# Apple Music bridge for the Stream Deck plugin.
#
# Long-running Windows PowerShell 5.1 process. Reads one JSON request per line on stdin and writes one
# JSON response per line on stdout:
#   request:  {"id":1,"cmd":"listPlaylists","args":{}}
#   response: {"id":1,"ok":true,"result":...}  or  {"id":1,"ok":false,"error":"..."}
#
# It drives the Apple Music for Windows app (a WinUI 3 app) through UI Automation, so it needs no
# Apple Music API key. Commands:
#   listPlaylists        -> names, AutomationIds and persistent IDs of the sidebar playlists
#   play {aid, shuffle}  -> open that playlist and press Play (in order) or Shuffle
#   libraryInfo          -> where the "Apple Music Library.musiclibrary" folder is likely to be
#   thumbnails {items:[{src,dst}], size} -> resize artwork JPEGs to small PNGs for the touch strip
#   nowPlaying           -> title / artist / status from Windows media controls
#   favorite             -> press the now-playing bar's Favorite button
#   playStation {kind, title} -> start "<Name>'s Station" (kind=personal), "Discovery Station" (kind=discovery),
#                        or, when title is given, the Home page station tile with that title
#   listStations         -> titles of the tiles on the Home page's "Stations for You" shelf
#   ping

$ErrorActionPreference = 'Stop'
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime

Add-Type -Namespace AmBridge -Name Win32 -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
public delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time);
[DllImport("user32.dll")] public static extern IntPtr SetWinEventHook(uint evMin, uint evMax, IntPtr mod, WinEventProc proc, uint pid, uint tid, uint flags);
[DllImport("user32.dll")] public static extern bool UnhookWinEvent(IntPtr hook);
[DllImport("user32.dll")] public static extern int GetMessage(out MSG msg, IntPtr hwnd, uint min, uint max);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
[StructLayout(LayoutKind.Sequential)] public struct FLASHWINFO { public uint cbSize; public IntPtr hwnd; public uint dwFlags; public uint uCount; public uint dwTimeout; }
[DllImport("user32.dll")] public static extern bool FlashWindowEx(ref FLASHWINFO fi);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);
[DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc proc, IntPtr lParam);
[StructLayout(LayoutKind.Sequential)] public struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

// Hand the foreground back to the window that had it, as soon as Apple Music takes it.
public static bool GiveForegroundTo(IntPtr target) {
	IntPtr now = GetForegroundWindow();
	if (now == target) return true;
	// Windows only lets the process that received the last input move the foreground, and the bridge runs
	// without a console, so it has no such right of its own. A zero-length relative mouse move gives it
	// that right without moving the pointer or pressing anything the game could see.
	mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
	uint pid;
	uint fgThread = GetWindowThreadProcessId(now, out pid);
	uint me = GetCurrentThreadId();
	bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
	try { return SetForegroundWindow(target); }
	finally { if (attached) AttachThreadInput(me, fgThread, false); }
}

// Pressing buttons through UI Automation makes Apple Music take the foreground (even when minimized), which
// pulls a game or browser out of focus. A WinEvent hook on its own thread sees each foreground change right
// away; while a guard is active, a change to Apple Music is undone within a few milliseconds.
static readonly object gate = new object();
static IntPtr restoreTo = IntPtr.Zero;
static uint guardPid;
static long guardUntil;
static uint hookThread;
static WinEventProc proc;

static void OnForeground(IntPtr hook, uint ev, IntPtr hwnd, int idObject, int idChild, uint thread, uint time) {
	IntPtr target;
	lock (gate) {
		if (restoreTo == IntPtr.Zero || DateTime.UtcNow.Ticks > guardUntil) return;
		uint pid;
		GetWindowThreadProcessId(hwnd, out pid);
		if (pid != guardPid) {
			// The user switched to some other window: stop guarding.
			if (hwnd != restoreTo) restoreTo = IntPtr.Zero;
			return;
		}
		target = restoreTo;
	}
	GiveForegroundTo(target);
}

static void EnsureHook() {
	if (hookThread != 0) return;
	var ready = new System.Threading.ManualResetEvent(false);
	var t = new System.Threading.Thread(() => {
		proc = OnForeground;
		// EVENT_SYSTEM_FOREGROUND, WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS
		IntPtr h = SetWinEventHook(3, 3, IntPtr.Zero, proc, 0, 0, 2);
		hookThread = GetCurrentThreadId();
		ready.Set();
		MSG m;
		while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
		UnhookWinEvent(h);
	});
	t.IsBackground = true;
	t.Start();
	ready.WaitOne();
}

// Start guarding: keep 'previous' in front while Apple Music (process 'pid') tries to take it.
public static void Guard(IntPtr previous, uint pid) {
	EnsureHook();
	lock (gate) { restoreTo = previous; guardPid = pid; guardUntil = DateTime.UtcNow.AddMinutes(1).Ticks; }
}

// The action is done; Apple Music activates itself a little later, so keep guarding for a while.
public static void GuardFor(int ms) {
	uint pid;
	lock (gate) { guardUntil = DateTime.UtcNow.AddMilliseconds(ms).Ticks; pid = guardPid; }
	ClearFlashLater(pid, ms);
}

// When Apple Music asks for the foreground and Windows refuses (because the guard handed it back), Windows
// flashes its taskbar button instead, and keeps flashing until it's clicked; that also holds an auto-hidden
// taskbar open. Stop the flash a few times through the end of the guard, since the refused requests keep
// coming while it lasts.
static System.Threading.Timer flashTimer;
public static void ClearFlashLater(uint pid, int guardMs) {
	int ticks = 0, last = guardMs / 500 + 4;
	lock (gate) {
		if (flashTimer != null) flashTimer.Dispose();
		flashTimer = new System.Threading.Timer(_ => {
			StopFlashing(pid);
			if (++ticks >= last) lock (gate) { if (flashTimer != null) flashTimer.Dispose(); flashTimer = null; }
		}, null, 250, 500);
	}
}

public static void StopFlashing(uint pid) {
	EnumWindows((h, l) => {
		uint p;
		GetWindowThreadProcessId(h, out p);
		if (p == pid && IsWindowVisible(h)) {
			var fi = new FLASHWINFO();
			fi.cbSize = (uint)Marshal.SizeOf(fi);
			fi.hwnd = h;
			fi.dwFlags = 0; // FLASHW_STOP
			FlashWindowEx(ref fi);
		}
		return true;
	}, IntPtr.Zero);
}
'@

$AE = [System.Windows.Automation.AutomationElement]
$TreeScope = [System.Windows.Automation.TreeScope]
$AppUserModelId = 'AppleInc.AppleMusicWin_nzyj5cx40ttqa!App'

# ---------------------------------------------------------------------------------------------
# Windows media controls (SMTC), used to confirm playback actually started.
# ---------------------------------------------------------------------------------------------
$script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
	$_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
	$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]

function Await($op, [Type]$type) {
	$task = $script:asTask.MakeGenericMethod($type).Invoke($null, @($op))
	$null = $task.Wait(5000)
	return $task.Result
}

$script:smtc = $null
function Get-AppleMusicPlaybackStatus {
	try {
		if (-not $script:smtc) {
			$script:smtc = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
		}
		foreach ($s in $script:smtc.GetSessions()) {
			if ($s.SourceAppUserModelId -like 'AppleInc.AppleMusicWin*') {
				return [string]$s.GetPlaybackInfo().PlaybackStatus
			}
		}
	} catch { }
	return $null
}

# ---------------------------------------------------------------------------------------------
# UI Automation helpers
# ---------------------------------------------------------------------------------------------
function Get-AppleMusicWindow {
	$ids = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
		try { $_.Path -like '*\WindowsApps\AppleInc.AppleMusicWin_*' } catch { $false }
	} | ForEach-Object { $_.Id })
	if ($ids.Count -eq 0) { return $null }
	$windows = $AE::RootElement.FindAll($TreeScope::Children, [System.Windows.Automation.Condition]::TrueCondition)
	foreach ($w in $windows) {
		if ($ids -contains $w.Current.ProcessId -and $w.Current.ClassName -eq 'WinUIDesktopWin32WindowClass') { return $w }
	}
	return $null
}

function Get-OrStartAppleMusicWindow {
	$win = Get-AppleMusicWindow
	if ($win) { return $win }
	Start-Process explorer.exe "shell:AppsFolder\$AppUserModelId"
	$deadline = (Get-Date).AddSeconds(20)
	while ((Get-Date) -lt $deadline) {
		Start-Sleep -Milliseconds 500
		$win = Get-AppleMusicWindow
		if ($win -and (Find-ByAutomationIdLike $win 'IKIND:ePlaylist')) { return $win }
	}
	if ($win) { return $win }
	throw 'Apple Music did not start.'
}

function Find-ById($root, [string]$automationId) {
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::AutomationIdProperty, $automationId)
	return $root.FindFirst($TreeScope::Descendants, $cond)
}

function Find-ByAutomationIdLike($root, [string]$fragment) {
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
	foreach ($el in $root.FindAll($TreeScope::Descendants, $cond)) {
		if ($el.Current.AutomationId -like "*$fragment*") { return $el }
	}
	return $null
}

function Get-Pattern($el, $pattern) {
	$p = $null
	if ($el.TryGetCurrentPattern($pattern, [ref]$p)) { return $p }
	return $null
}

function Expand-SidebarFolders($win) {
	# Playlists inside sidebar folders only exist once the folder is expanded. Expanding a folder can
	# reveal nested folders, so repeat a few times.
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
	for ($pass = 0; $pass -lt 4; $pass++) {
		$expanded = $false
		foreach ($el in $win.FindAll($TreeScope::Descendants, $cond)) {
			$aid = $el.Current.AutomationId
			if ($aid -ne 'Sidebar_Header_Playlists' -and $aid -notlike '*IKIND:ePlaylist*') { continue }
			$ec = Get-Pattern $el ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
			if ($ec -and $ec.Current.ExpandCollapseState -eq [System.Windows.Automation.ExpandCollapseState]::Collapsed) {
				$ec.Expand(); $expanded = $true
			}
		}
		if (-not $expanded) { break }
		Start-Sleep -Milliseconds 250
	}
}

function Get-SidebarPlaylists {
	$win = Get-OrStartAppleMusicWindow
	Expand-SidebarFolders $win
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
	$list = New-Object System.Collections.ArrayList
	foreach ($el in $win.FindAll($TreeScope::Descendants, $cond)) {
		$aid = $el.Current.AutomationId
		if ($aid -notlike '*IKIND:ePlaylist*') { continue }
		$isFolder = $null -ne (Get-Pattern $el ([System.Windows.Automation.ExpandCollapsePattern]::Pattern))
		$null = $list.Add([ordered]@{ name = $el.Current.Name; aid = $aid; isFolder = $isFolder })
	}
	return , $list.ToArray()
}

function Wait-ForElement($win, [string]$automationId, $previousRuntimeId, [int]$timeoutMs) {
	# After navigating, wait for the page's button to be (re)created so we don't press the Play button
	# of the page that was showing before.
	$deadline = (Get-Date).AddMilliseconds($timeoutMs)
	$el = $null
	while ((Get-Date) -lt $deadline) {
		$el = Find-ById $win $automationId
		if ($el) {
			$rid = ($el.GetRuntimeId() -join '.')
			if (-not $previousRuntimeId -or $rid -ne $previousRuntimeId) { return $el }
		}
		Start-Sleep -Milliseconds 100
	}
	return $el
}

function Use-ForegroundGuard($win, [scriptblock]$action) {
	# Keep whatever window had focus (a game, a browser...) in front while we press Apple Music's buttons.
	$previous = [AmBridge.Win32]::GetForegroundWindow()
	$amPid = [uint32]$win.Current.ProcessId
	$fgPid = [uint32]0
	$null = [AmBridge.Win32]::GetWindowThreadProcessId($previous, [ref]$fgPid)
	if ($previous -eq [IntPtr]::Zero -or $fgPid -eq $amPid) { return & $action }
	[AmBridge.Win32]::Guard($previous, $amPid)
	try { return & $action }
	finally {
		[AmBridge.Win32]::GuardFor(2000)
		$now = [AmBridge.Win32]::GetForegroundWindow()
		$nowPid = [uint32]0
		$null = [AmBridge.Win32]::GetWindowThreadProcessId($now, [ref]$nowPid)
		if ($nowPid -eq $amPid) { $null = [AmBridge.Win32]::GiveForegroundTo($previous) }
	}
}

function Invoke-PlayPlaylist([string]$aid, [bool]$shuffle) {
	$win = Get-OrStartAppleMusicWindow
	return Use-ForegroundGuard $win { Invoke-PlayPlaylistCore $aid $shuffle }
}

function Invoke-PlayPlaylistCore([string]$aid, [bool]$shuffle) {
	$win = Get-OrStartAppleMusicWindow
	$item = Find-ById $win $aid
	if (-not $item) {
		Expand-SidebarFolders $win
		$item = Find-ById $win $aid
	}
	if (-not $item) { throw "Playlist not found in the Apple Music sidebar: $aid" }

	$buttonId = if ($shuffle) { 'ShuffleButtonElement' } else { 'PlayButtonElement' }
	$before = Find-ById $win $buttonId
	$beforeId = if ($before) { $before.GetRuntimeId() -join '.' } else { $null }

	$sel = Get-Pattern $item ([System.Windows.Automation.SelectionItemPattern]::Pattern)
	if (-not $sel) { throw "Sidebar item can't be selected: $aid" }
	if ($sel.Current.IsSelected -and $before) {
		# The playlist's page is already showing, so selecting it again won't rebuild the page. Waiting for a
		# new button would just run into the timeout; press the one that's there.
		$button = $before
	} else {
		$sel.Select()
		$button = Wait-ForElement $win $buttonId $beforeId 3000
	}
	if (-not $button) { throw "The playlist page has no $buttonId." }
	$invoke = Get-Pattern $button ([System.Windows.Automation.InvokePattern]::Pattern)
	$invoke.Invoke()

	# Seen once: Play loaded track 1 but stayed paused. Press again if it isn't playing.
	$status = $null
	for ($i = 0; $i -lt 15; $i++) {
		Start-Sleep -Milliseconds 200
		$status = Get-AppleMusicPlaybackStatus
		if ($status -eq 'Playing') { break }
	}
	if ($status -ne 'Playing') {
		$invoke.Invoke()
		Start-Sleep -Milliseconds 800
		$status = Get-AppleMusicPlaybackStatus
	}
	return [ordered]@{ status = $status }
}

function Get-NowPlaying {
	try {
		if (-not $script:smtc) {
			$script:smtc = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
		}
		foreach ($s in $script:smtc.GetSessions()) {
			if ($s.SourceAppUserModelId -notlike 'AppleInc.AppleMusicWin*') { continue }
			$p = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
			# Apple Music puts "Artist - Album" into the artist field and leaves the album empty.
			return [ordered]@{ title = $p.Title; artist = $p.Artist; status = [string]$s.GetPlaybackInfo().PlaybackStatus }
		}
	} catch { }
	return $null
}

function Invoke-FavoriteCurrent {
	# The now-playing bar (TransportBar > LCD) has a Button named 'Favorite' with no AutomationId.
	$win = Get-AppleMusicWindow
	if (-not $win) { throw 'Apple Music is not running.' }
	$lcd = Find-ById $win 'LCD'
	if (-not $lcd) { throw 'The now-playing bar was not found.' }
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
	$button = $null
	foreach ($b in $lcd.FindAll($TreeScope::Children, $cond)) {
		if ($b.Current.Name -like 'Favorite*' -or $b.Current.Name -like '*Favorite') { $button = $b; break }
	}
	if (-not $button) { throw 'No Favorite button in the now-playing bar.' }
	$before = $button.Current.Name
	Use-ForegroundGuard $win { (Get-Pattern $button ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke() }
	Start-Sleep -Milliseconds 300
	return [ordered]@{ before = $before; after = $button.Current.Name }
}

function Get-TileTitle($tile) {
	$titleEl = Find-ById $tile 'TitleTextBlock'
	if ($titleEl) { return $titleEl.Current.Name }
	return ''
}

function Get-StationShelfTiles($win) {
	# Home page > "Stations for You" shelf. Tiles are GridViewItems without an AutomationId; their title is a
	# Text element with AutomationId 'TitleTextBlock' ("Ryan's Station", "Discovery Station", ...). Each Home
	# shelf is a ListViewItem of the page's ListView, named after its header and holding one GridView of tiles.
	# Several elements carry the header's name (the shelf item, a named group, the header text), so try each:
	# from it, then its ancestors, take the first tiles found, but only if they all sit in one grid. Tiles from
	# several grids mean the walk reached the page and is seeing other shelves (or this shelf's grid isn't
	# realized yet), so that candidate gives nothing and the caller waits or gives up.
	$tileCond = New-Object System.Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'GridViewItem')
	$headerCond = New-Object System.Windows.Automation.PropertyCondition($AE::NameProperty, 'Stations for You')
	$walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
	foreach ($header in $win.FindAll($TreeScope::Descendants, $headerCond)) {
		$node = $header
		for ($depth = 0; $depth -lt 6 -and $node; $depth++) {
			$tiles = @($node.FindAll($TreeScope::Descendants, $tileCond))
			if ($tiles.Count -gt 0) {
				if (Test-OneGrid $walker $tiles) { return $tiles }
				break
			}
			$node = $walker.GetParent($node)
		}
	}
	return @()
}

function Test-OneGrid($walker, $tiles) {
	$grid = $walker.GetParent($tiles[0])
	if (-not $grid) { return $false }
	foreach ($tile in $tiles) {
		$parent = $walker.GetParent($tile)
		if (-not $parent -or -not [System.Windows.Automation.Automation]::Compare($grid, $parent)) { return $false }
	}
	return $true
}

function Test-StationTitle([string]$title, [string]$kind, [string]$wanted) {
	if ($wanted) { return $title -eq $wanted }
	if ($kind -eq 'discovery') { return $title -eq 'Discovery Station' }
	return ($title -match "[\u2019']s Station$") -and $title -ne 'Discovery Station'
}

function Find-StationTile($win, [string]$kind, [string]$title) {
	# Look on the shelf first; fall back to every tile on the page in case the shelf header isn't found.
	foreach ($tile in (Get-StationShelfTiles $win)) {
		if (Test-StationTitle (Get-TileTitle $tile) $kind $title) { return $tile }
	}
	$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ClassNameProperty, 'GridViewItem')
	foreach ($tile in $win.FindAll($TreeScope::Descendants, $cond)) {
		if (Test-StationTitle (Get-TileTitle $tile) $kind $title) { return $tile }
	}
	return $null
}

function Open-HomePage($win, [scriptblock]$ready) {
	# Selects Home in the sidebar (unless $ready already finds what we need) and waits up to 5 s for $ready.
	$found = & $ready
	if ($found) { return $found }
	$homeItem = Find-ById $win 'Sidebar_Home'
	if (-not $homeItem) { throw 'The Home item was not found in the Apple Music sidebar.' }
	(Get-Pattern $homeItem ([System.Windows.Automation.SelectionItemPattern]::Pattern)).Select()
	$deadline = (Get-Date).AddSeconds(5)
	while (-not $found -and (Get-Date) -lt $deadline) {
		Start-Sleep -Milliseconds 200
		$found = & $ready
	}
	return $found
}

function Get-HomeStations {
	# Titles of the tiles on the Home page's "Stations for You" shelf, in the order the app shows them.
	$win = Get-OrStartAppleMusicWindow
	$tiles = Open-HomePage $win { $t = @(Get-StationShelfTiles $win); if ($t.Count -gt 0) { , $t } else { $null } }
	$names = New-Object System.Collections.ArrayList
	foreach ($tile in @($tiles)) {
		if (-not $tile) { continue }
		$title = Get-TileTitle $tile
		if ($title -and -not $names.Contains($title)) { $null = $names.Add($title) }
	}
	return , $names.ToArray()
}

function Invoke-PlayStation([string]$kind, [string]$title) {
	$win = Get-OrStartAppleMusicWindow
	return Use-ForegroundGuard $win { Invoke-PlayStationCore $win $kind $title }
}

function Invoke-PlayStationCore($win, [string]$kind, [string]$title) {
	$tile = Open-HomePage $win { Find-StationTile $win $kind $title }
	$label = if ($title) { "'$title'" } else { "$kind station" }
	if (-not $tile) { throw "No $label on the Apple Music Home page." }
	$before = Get-NowPlaying
	$beforeTitle = if ($before) { $before.title } else { $null }
	(Get-Pattern $tile ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
	# "Playing" alone doesn't prove the station started (something may already be playing), so also wait
	# for the track to change.
	$now = $null
	for ($i = 0; $i -lt 25; $i++) {
		Start-Sleep -Milliseconds 200
		$now = Get-NowPlaying
		if ($now -and $now.status -eq 'Playing' -and $now.title -ne $beforeTitle) { break }
	}
	$changed = [bool]($now -and $now.title -ne $beforeTitle)
	return [ordered]@{ status = $(if ($now) { $now.status } else { $null }); changed = $changed; title = $(if ($now) { $now.title } else { $null }) }
}

# ---------------------------------------------------------------------------------------------
# Library location and artwork thumbnails
# ---------------------------------------------------------------------------------------------
function Get-LibraryInfo {
	# The app keeps its library at <My Music>\Apple Music\Apple Music Library.musiclibrary and has no
	# readable setting for it. As a second guess, the one-time iTunes migration log records it.
	$music = [Environment]::GetFolderPath('MyMusic')
	$candidates = New-Object System.Collections.ArrayList
	$null = $candidates.Add((Join-Path $music 'Apple Music\Apple Music Library.musiclibrary'))
	$logDir = Join-Path $env:LOCALAPPDATA 'Packages\AppleInc.AppleMusicWin_nzyj5cx40ttqa\LocalCache\Roaming\Apple\AMPLibraryAgent\com.apple.AMPLibraryAgent\iTunes Migration'
	if (Test-Path -LiteralPath $logDir) {
		$logs = Get-ChildItem -LiteralPath $logDir -Filter '*.txt' | Sort-Object LastWriteTime -Descending
		foreach ($log in $logs) {
			$m = Select-String -LiteralPath $log.FullName -Pattern 'Location:\s*(.+\.musiclibrary)' | Select-Object -First 1
			if ($m) { $null = $candidates.Add($m.Matches[0].Groups[1].Value.Trim()); break }
		}
	}
	$existing = @($candidates | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'artwork.sqlite') } | Select-Object -Unique)
	return [ordered]@{ myMusic = $music; candidates = $candidates.ToArray(); existing = $existing }
}

function New-Thumbnails($items, [int]$size) {
	$done = 0
	foreach ($it in $items) {
		try {
			if (Test-Path -LiteralPath $it.dst) { $done++; continue }
			$dir = Split-Path -Parent $it.dst
			if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force -Path $dir }
			$src = [System.Drawing.Image]::FromFile($it.src)
			try {
				$bmp = New-Object System.Drawing.Bitmap($size, $size)
				$g = [System.Drawing.Graphics]::FromImage($bmp)
				$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
				$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
				$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
				$g.DrawImage($src, 0, 0, $size, $size)
				$g.Dispose()
				$bmp.Save($it.dst, [System.Drawing.Imaging.ImageFormat]::Png)
				$bmp.Dispose()
				$done++
			} finally { $src.Dispose() }
		} catch { }
	}
	return [ordered]@{ written = $done }
}

# ---------------------------------------------------------------------------------------------
# Request loop
# ---------------------------------------------------------------------------------------------
function Send($obj) {
	[Console]::Out.WriteLine((ConvertTo-Json -InputObject $obj -Compress -Depth 6))
	[Console]::Out.Flush()
}

Send ([ordered]@{ id = 0; ok = $true; result = 'ready' })

while ($true) {
	$line = [Console]::In.ReadLine()
	if ($null -eq $line) { break }
	if ($line.Trim() -eq '') { continue }
	$id = $null
	try {
		$req = ConvertFrom-Json $line
		$id = $req.id
		$a = $req.args
		$result = switch ($req.cmd) {
			'ping' { 'pong' }
			'listPlaylists' {
				# Expanding sidebar folders can bring a visible Apple Music window to the front, like Select does.
				$amWin = Get-OrStartAppleMusicWindow
				Use-ForegroundGuard $amWin { , (Get-SidebarPlaylists) }
			}
			'play' { Invoke-PlayPlaylist ([string]$a.aid) ([bool]$a.shuffle) }
			'libraryInfo' { Get-LibraryInfo }
			'thumbnails' { New-Thumbnails $a.items ([int]$a.size) }
			'nowPlaying' { Get-NowPlaying }
			'favorite' { Invoke-FavoriteCurrent }
			'playStation' { Invoke-PlayStation ([string]$a.kind) ([string]$a.title) }
			'listStations' {
				# Opening the Home page can bring a visible Apple Music window to the front.
				$amWin = Get-OrStartAppleMusicWindow
				Use-ForegroundGuard $amWin { , (Get-HomeStations) }
			}
			default { throw "Unknown command: $($req.cmd)" }
		}
		Send ([ordered]@{ id = $id; ok = $true; result = $result })
	} catch {
		Send ([ordered]@{ id = $id; ok = $false; error = $_.Exception.Message })
	}
}
