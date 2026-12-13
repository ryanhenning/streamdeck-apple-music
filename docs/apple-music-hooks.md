# Apple Music app hooks: what the plugin depends on

Apple Music for Windows has no public API, so the plugin drives the app from the outside. Every place it does
that is a "hook" that an app update can move, rename or remove. This page lists them all, says which feature
needs each one, and shows how to check it still exists.

Nearly all of the hooks live in one file:
[`com.ryan-henning.streamdeck-apple-music.sdPlugin/scripts/apple-music-bridge.ps1`](../com.ryan-henning.streamdeck-apple-music.sdPlugin/scripts/apple-music-bridge.ps1).
The artwork hooks are in [`src/services/playlist-artwork.ts`](../src/services/playlist-artwork.ts).

**What the plugin does not use:** keyboard shortcuts, sent keys, mouse clicks at screen coordinates, MusicKit,
music.apple.com tokens, or any file in the app's install folder. Every button press is a UI Automation
`Invoke` / `Select` / `Expand` call on an element found by its properties.

> When you fix a hook, update this page in the same commit so it keeps matching the code.

---

## 1. After an update: triage

Start here. Find the symptom, then check the hooks it points to, in the order given.

| Symptom | Check first | Then |
| --- | --- | --- |
| Nothing works; every key shows an alert | [H1 Process and window](#h1-process-and-main-window) | [H9 App launch](#h9-app-launch-id) |
| Dial shows no playlists | [H2 Sidebar playlist items](#h2-sidebar-playlist-items) | H1 |
| Playlists list, but pressing the dial does nothing or plays the wrong thing | [H3 Play / Shuffle buttons](#h3-play-and-shuffle-buttons) | H2 (Select still opens the page?) |
| Playlist plays but the key alerts anyway, or plays then pauses | [H7 Media session](#h7-windows-media-session-smtc) | H3 |
| Station dial is empty, or "Play Station" key alerts | [H4 Stations for You shelf](#h4-home-page-and-stations-for-you-shelf) | [H5 Station titles](#h5-station-tile-titles) |
| Favorite key alerts | [H6 Favorite button](#h6-now-playing-bar-and-favorite-button) | H1 |
| Favorite key shows no track title | H7 | |
| Playlists show without covers | [H8 Artwork cache](#h8-library-folder-and-artwork-cache) | H2 (PID inside the AutomationId) |
| Apple Music pops to the front / taskbar flashes | [H10 Focus behaviour](#h10-focus-behaviour) | |

Hooks ranked from **most to least likely to break** in an app update:

| Rank | Hook | Why it's fragile | Features |
| --- | --- | --- | --- |
| 1 | H4 "Stations for You" shelf | Found by visible English text plus tree shape; Apple reshuffles Home often | Station dial, Play Station key |
| 2 | H5 Station tile titles | Matches display text ("Discovery Station", "…'s Station") | Play Station key |
| 3 | H6 Favorite button | No AutomationId; found by its Name inside `LCD` | Favorite key |
| 4 | H2 Sidebar AutomationId format | Internal id format (`IKIND:ePlaylist`, `PID:0x…`) | Playlist dial, covers |
| 5 | H3 `PlayButtonElement` / `ShuffleButtonElement` | Stable-looking developer ids, but could be renamed | Playlist dial |
| 6 | H8 `artwork.sqlite` schema and file names | Undocumented private database | Covers only |
| 7 | H1 Package name, window class | Changes only with a framework or packaging switch | Everything |
| 8 | H9 App launch id | Same as H1 | Cold start only |
| 9 | H7 SMTC session | Windows API; only the app id prefix could change | Confirm play, Favorite title |

---

## 2. Tools for checking

- **Accessibility Insights for Windows** (free, Microsoft Store / accessibilityinsights.io) or **Inspect.exe**
  (Windows SDK, `C:\Program Files (x86)\Windows Kits\10\bin\<version>\x64\inspect.exe`). Hover or select an
  element to read its `Name`, `AutomationId`, `ControlType`, `ClassName` and supported patterns. Use the
  **Control view** (Inspect: *Options > Control View*), since that's what the bridge's tree walker uses.
- **The bridge itself.** It reads JSON lines from stdin until EOF, so you can test one command from a
  PowerShell prompt in the plugin folder and read the exact error message:

  ```powershell
  cd "$env:APPDATA\Elgato\StreamDeck\Plugins\com.ryan-henning.streamdeck-apple-music.sdPlugin"
  '{"id":1,"cmd":"listPlaylists","args":{}}' | powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\apple-music-bridge.ps1
  ```

  Commands: `ping`, `listPlaylists`, `play {aid, shuffle}`, `listStations`, `playStation {kind|title}`,
  `favorite`, `nowPlaying`, `libraryInfo`. Stop the plugin (or quit Stream Deck) first if you don't want it
  acting at the same time.
- **The plugin log**: `…\com.ryan-henning.streamdeck-apple-music.sdPlugin\logs\`. Failures are logged as
  `Could not play …`, `Could not load …`, `Could not start … station`, `Could not favorite`, followed by the
  bridge's error text. The error-to-hook table is in [section 4](#4-bridge-error-messages).

---

## 3. The hooks

### H1. Process and main window

**Used by:** everything. Code: `Get-AppleMusicWindow`.

| What | Value |
| --- | --- |
| Process | any process whose `Path` matches `*\WindowsApps\AppleInc.AppleMusicWin_*` |
| Package family | `AppleInc.AppleMusicWin_nzyj5cx40ttqa` |
| Top-level window | child of the UIA desktop root, same process id, `ClassName` = `WinUIDesktopWin32WindowClass` |

**Breaks if:** Apple renames the package, moves off the Store/MSIX install, or drops WinUI 3 (the window
class name comes from WinUI 3).

**Check:**

```powershell
Get-Process | Where-Object { try { $_.Path -like '*\WindowsApps\AppleInc.AppleMusicWin_*' } catch { $false } } | Select-Object Id, Path
Get-AppxPackage AppleInc.AppleMusicWin | Select-Object Name, PackageFamilyName, Version
```

In Inspect, select the Apple Music window's title bar and walk up to the top-level window: its `ClassName`
should be `WinUIDesktopWin32WindowClass`.

### H2. Sidebar playlist items

**Used by:** playlist dial (list and play), playlist covers (H8), and as the "app is ready" signal after a
cold start. Code: `Get-SidebarPlaylists`, `Expand-SidebarFolders`, `Invoke-PlayPlaylistCore`,
`playlistItemId()` in `playlist-artwork.ts`.

| What | Value |
| --- | --- |
| Playlist item | `ControlType` = `ListItem`, `AutomationId` contains `IKIND:ePlaylist` |
| AutomationId shape | `DBID:0x…-PID:0x<16 hex>-PPID:0x…-PIPID:0x…-IKIND:ePlaylist` |
| Name | the playlist's display name (shown on the dial) |
| Patterns | `SelectionItem` (Select opens the playlist page); folders also have `ExpandCollapse` |
| Playlists header | `ListItem` with `AutomationId` = `Sidebar_Header_Playlists`, `ExpandCollapse` |

The plugin assumes:
- Folders are items that support `ExpandCollapse`; they're expanded (up to 4 passes) so nested playlists are
  realized, and are then left out of the dial.
- The `AutomationId` is stable across restarts. The dial stores it and later finds the item with an exact
  `AutomationId` match.
- `PID:0x…` is the playlist's persistent id, which H8 uses to find its cover.

**Breaks if:** the id format changes (no `IKIND:ePlaylist`, or no `PID:`), items stop being `ListItem`s,
Select stops opening the page, or the Playlists section stops being expandable.

**Check:** in Inspect, select a playlist in the sidebar. Confirm the `AutomationId` shape above, that
`IsSelectionItemPatternAvailable` is true, and for a folder that `IsExpandCollapsePatternAvailable` is true.
Then run the bridge's `listPlaylists`: it should return every playlist with `isFolder` false.

### H3. Play and Shuffle buttons

**Used by:** playlist dial (push = Play, touch tap = Shuffle). Code: `Invoke-PlayPlaylistCore`,
`Wait-ForElement`.

| What | Value |
| --- | --- |
| Play button | `AutomationId` = `PlayButtonElement`, `Invoke` pattern |
| Shuffle button | `AutomationId` = `ShuffleButtonElement`, `Invoke` pattern |

The plugin assumes:
- Both buttons are on the playlist page header after the sidebar Select, and appear within 3 s.
- The page is rebuilt on navigation: the bridge waits for a button with a *new* UIA RuntimeId so it doesn't
  press the previous page's button. (If the playlist is already selected it presses the existing button.)
- Only one element with each id exists in the window (the first match is pressed).

**Breaks if:** the ids are renamed, the buttons move into an overflow menu, or Apple starts reusing the page
(the 3 s wait would then time out, but the existing button is still pressed).

**Check:** open any playlist, select its Play and Shuffle buttons in Inspect, and confirm the ids and
`IsInvokePatternAvailable`. Then run `play` with an `aid` from `listPlaylists`.

### H4. Home page and "Stations for You" shelf

**Used by:** station mode of the playlist dial (`listStations`), Play Station key, and playing a station from
the dial (`playStation {title}`). Code: `Open-HomePage`, `Get-StationShelfTiles`, `Test-OneGrid`,
`Find-StationTile`.

| What | Value |
| --- | --- |
| Home in sidebar | `AutomationId` = `Sidebar_Home`, `SelectionItem` pattern |
| Shelf header | any element whose `Name` = `Stations for You` (exact, English) |
| Station tile | `ClassName` = `GridViewItem`, no AutomationId, `Invoke` pattern |
| Tile title | descendant with `AutomationId` = `TitleTextBlock`; its `Name` is the title |

How the shelf is found: for each element named `Stations for You`, walk up at most 6 ancestors (Control view)
until one holds `GridViewItem` descendants. Those tiles count only if they share one parent grid; tiles from
several grids mean the walk reached the whole page. If the shelf can't be found, the Play Station key falls
back to every `GridViewItem` on the page.

The plugin assumes:
- Home shows a shelf with that exact header, and the tiles are realized once Home is open (waits 5 s).
- Invoking a tile starts the station (it doesn't just open a detail page).

**Breaks if:** the shelf is renamed or removed, the app language isn't English, the shelf's tiles move more
than 6 levels away from the header, tiles stop being `GridViewItem`, the title element loses its
`TitleTextBlock` id, or Invoke on a tile opens a page instead of playing.

**Check:** open Home. In Inspect, find the `Stations for You` header and confirm its `Name`; select a station
tile and confirm `ClassName` = `GridViewItem`, the `TitleTextBlock` child, and `IsInvokePatternAvailable`.
Walk up from the header until you reach an ancestor that contains the tiles and count the levels (must be
under 6). Then run `listStations`.

### H5. Station tile titles

**Used by:** Play Station key (`playStation {kind}`). Code: `Test-StationTitle`.

| Kind | Title it matches |
| --- | --- |
| `personal` | ends with `'s Station` (straight or curly apostrophe), and isn't `Discovery Station` |
| `discovery` | exactly `Discovery Station` |

The dial's station mode plays a tile by its exact title, so it doesn't rely on these patterns.

**Breaks if:** Apple renames these stations or translates them. **Check:** read the titles that
`listStations` returns.

### H6. Now-playing bar and Favorite button

**Used by:** Favorite key. Code: `Invoke-FavoriteCurrent`.

| What | Value |
| --- | --- |
| Now-playing area | `AutomationId` = `LCD` (inside the TransportBar) |
| Favorite button | direct child of `LCD`, `ControlType` = `Button`, `Name` starts or ends with `Favorite`, no AutomationId, `Invoke` pattern |

The plugin assumes the button is a **direct child** of `LCD` and that it exists without hovering (it is
searched with `TreeScope.Children`). It reads the button's `Name` before and after to log the change; the
favorite *state* itself is not readable, so the key doesn't show it.

**Breaks if:** `LCD` is renamed, the button moves deeper or into a "…" menu, only appears on hover, or is
renamed (e.g. "Love").

**Check:** play a song, select the star/heart in the now-playing bar in Inspect, confirm its `Name`,
`ControlType` and that its parent is the `LCD` element. Then run `favorite`.

### H7. Windows media session (SMTC)

**Used by:** confirming playlists and stations actually started (and pressing Play a second time if not),
and the track title on the Favorite key (polled). Code: `Get-AppleMusicPlaybackStatus`, `Get-NowPlaying`.

| What | Value |
| --- | --- |
| API | `Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager` |
| Session | `SourceAppUserModelId` like `AppleInc.AppleMusicWin*` |
| Used fields | `PlaybackInfo.PlaybackStatus` (`Playing`), `MediaProperties.Title`, `.Artist` |

Apple Music puts "Artist — Album" into `Artist` and leaves `AlbumTitle` empty; the plugin shows `Artist` as-is.
A station start counts as confirmed only when the status is `Playing` **and** the title changed.

**Breaks if:** the app stops publishing a media session or changes its app id. This is a Windows API, so it's
the most stable hook. **Check:** play something and confirm Apple Music shows in the Windows volume flyout's
media controls, then run `nowPlaying`.

### H8. Library folder and artwork cache

**Used by:** playlist covers on the dial only. Playback works without it. Code: `Get-LibraryInfo` (bridge),
`readArtworkIndex()` and `playlistItemId()` in `playlist-artwork.ts`.

| What | Value |
| --- | --- |
| Library folder (default) | `<My Music>\Apple Music\Apple Music Library.musiclibrary` |
| Library folder (2nd guess) | `Location: …\.musiclibrary` line in the newest `*.txt` under `%LOCALAPPDATA%\Packages\AppleInc.AppleMusicWin_nzyj5cx40ttqa\LocalCache\Roaming\Apple\AMPLibraryAgent\com.apple.AMPLibraryAgent\iTunes Migration\` |
| Override | `libraryPath` global setting in the property inspector |
| Database | `<library>\artwork.sqlite` (plus `-wal` / `-shm`), copied to temp and opened read-only |
| Tables | `item_to_artwork(item_id, artwork_id)` → `cache_items(artwork_id, size_kind, extension)` |
| Key | `item_id` = the sidebar `PID:0x…` as a **signed** 64-bit integer |
| Cover file | `<library>\artwork\<artwork_id>_sk<size_kind>.<extension or jpeg>`, largest `size_kind` that exists |
| Plugin's own cache | `%LOCALAPPDATA%\streamdeck-apple-music\thumbs\<name>-144.png` |

Station covers are never read from the app; they're generated by the plugin (`station-art.ts`).

**Breaks if:** the library moves, the database is renamed, the tables or columns change, or the file naming
changes. Old thumbnails in the plugin's cache keep showing until deleted.

**Check:** run `libraryInfo` (the `existing` list should have the folder). Open a *copy* of `artwork.sqlite`
in any SQLite browser and run:

```sql
SELECT i.item_id, i.artwork_id, ci.size_kind, ci.extension
  FROM item_to_artwork i JOIN cache_items ci ON ci.artwork_id = i.artwork_id LIMIT 5;
```

Confirm a matching file exists in `<library>\artwork\`.

### H9. App launch id

**Used by:** starting Apple Music when it isn't running (any command that needs the window). Code:
`Get-OrStartAppleMusicWindow`.

| What | Value |
| --- | --- |
| AppUserModelID | `AppleInc.AppleMusicWin_nzyj5cx40ttqa!App` |
| Launch | `explorer.exe shell:AppsFolder\<AUMID>` |
| Ready when | a sidebar `IKIND:ePlaylist` item exists (H2), within 20 s |

**Check:** `Get-StartApps | Where-Object Name -like '*Apple Music*'` shows the AppID, and
`explorer.exe shell:AppsFolder\AppleInc.AppleMusicWin_nzyj5cx40ttqa!App` opens the app.

### H10. Focus behaviour

Not an element, but a behaviour the plugin works around (`Use-ForegroundGuard`, the `AmBridge.Win32` C#
block): invoking Apple Music's buttons makes it take the foreground, even when minimized, and can do so up to
about 2 s after the action. The bridge hooks `EVENT_SYSTEM_FOREGROUND` and hands the foreground straight back to the previous
window, then stops the taskbar flash Windows shows for the refused activation.

**Breaks if:** the app changes how or when it activates itself (e.g. later than 2 s after the action), or
uses a different process for its window. Symptom: Apple Music pops in front, or its taskbar button keeps
flashing. **Check:** press a key while a full-screen window has focus and watch the taskbar.

---

## 4. Bridge error messages

| Error text in the log | Hook |
| --- | --- |
| `Apple Music did not start.` | H9, then H1 |
| `Apple Music is not running.` | H1 |
| `Playlist not found in the Apple Music sidebar: …` | H2 (id changed, or playlist deleted/renamed — reload the dial with a touch hold) |
| `Sidebar item can't be selected: …` | H2 (SelectionItem pattern) |
| `The playlist page has no PlayButtonElement.` / `…ShuffleButtonElement.` | H3 |
| `The Home item was not found in the Apple Music sidebar.` | H4 (`Sidebar_Home`) |
| `No '<title>' on the Apple Music Home page.` / `No personal station on the Apple Music Home page.` / `No discovery station …` | H4, then H5 |
| `The now-playing bar was not found.` | H6 (`LCD`) |
| `No Favorite button in the now-playing bar.` | H6 |
| `Apple Music bridge timed out on …` | A UIA call hung; usually H1 or a slow cold start. The plugin restarts the bridge. |
| `Could not load stations, showing playlists only` | H4 (the dial carries on with playlists) |
| `Apple Music library folder not found; playlists will show without artwork` | H8 |
