# Barista Files and Viewer design system

The sizes, styles, and row patterns that Barista Files, the gallery, and
the sidebar share, and how to add to them without breaking what's there.
The code is in `Sources/BaristaAgent`; [README.md](README.md) maps the files.
The dock has its own theme (`DockTheme.swift`) and isn't covered here.

## Rules

1. Each number has one home: a button style, a layout struct, or a
   `static let`. A view that needs the number reads it from there rather than
   typing it again.
2. A target is bigger than its symbol. Buttons fill their frame with
   `.contentShape(Rectangle())`, so the click lands anywhere in the lit area.
3. Spacing grows with what it holds, between a floor and a ceiling
   (`IconLayout`), instead of one fixed value that is too tight at one end
   and too loose at the other.
4. Everything explains itself without extra text on screen: a `.help`
   tooltip that says what it does and names the shortcut, and a context
   menu for the rest. No caption line explains a row, control, or setting.
   A second line is only for state someone must act on: an error, a volume
   that doesn't respond, what an agent is waiting for.
5. A pill, badge, or chip sizes to its text (`.fixedSize()`, padding from
   the zoom scale) and is never clipped to fit; options that don't fit go
   in a menu.
6. A choice the user makes is kept (`UserDefaults`, `@AppStorage`, or the
   collections file) and read back leniently: an unknown or missing value
   falls back to the default instead of failing.

## Window chrome & theme

| Part | Value | Where |
| --- | --- | --- |
| Title bar | 40 pt: an empty `NSToolbar` with `.unifiedCompact` | `BrowserController` (`window.toolbarStyle`) |
| Toolbar insets | 80 pt leading (clear of the window buttons), 10 pt trailing | `toolbar` in `FileBrowser.swift` |
| Toolbar spacing | 8 pt scaled between groups, 2–4 pt inside a group | `toolbar` |
| Picker and search field | scaled `ControlSize`; search 176 pt wide, 118 pt compact | `toolbar` |
| Compact width | under 860 pt (`compact`) / 720 pt (`tight`) folds right controls | `toolbar` |
| Tab strip | auto-shown when > 1 tab or `BaristaFilesAlwaysShowTabBar` (`⌥⌘T`); pinned tabs 42–86 pt left, regular tabs flex 108–230 pt | `tabStrip` (`FileBrowser.swift`) |
| Filter & Actions bar | hidden by default (`BaristaFilesShowFilterBar`, `⇧⌘V`); customizable sections (`viewBarShow*` in `SidebarPreferences`) | `viewBar` (`FileBrowser.swift`) |
| Status bar, scope bar | 26 pt scaled; `PathBar` with segment context menus; `110% ↺` UI zoom pill shown only when `uiScale != 1.0` | `statusBar`, `scopeBar` |
| App theme | `BaristaThemePreset`, `BaristaAccentChoice`, `BaristaAppearanceMode` resolved via `SidebarPreferences.shared.resolvedTheme` | `AppTheme.swift`, `SettingsView.swift` |

Tabs support virtual destinations (`TabDestination`: `.folder`, `.hub`, `.infra`, `.afs`, `.smart`), pinning, custom titles, middle-click close, double-click empty strip for new tab, trailing tab switcher + recently closed (`⇧⌘T` Reopen Closed Tab), and destination-preserving tear-out (`TabTearOut` in `TabDrag.swift`). Open and pinned tabs persist to SQLite (`FileMetadataStore.shared` in `FileMetadataDB.swift`).

`ChromeButtonStyle` (bottom of `FileBrowser.swift`) draws every toolbar and
status bar button:

| Style | Frame | Symbol | Use |
| --- | --- | --- | --- |
| `ChromeButtonStyle()` | 28 × 28 pt (scaled) | 14 pt regular | Toolbar buttons. Apply once to the toolbar `HStack`. |
| `ChromeButtonStyle.small` | 22 × 22 pt (scaled) | 10 pt bold | Filter bar & status bar steps, such as the icon size − and +. |

Both fill a 6 pt rounded rectangle with `Color.primary` at 0.08 while the
pointer is over an enabled button and 0.16 while it's pressed. Symbols are
`.secondary`, or `.tertiary` when disabled.

The gallery's bar is drawn over the pictures, so it uses its own white
styling (`GalleryBar` in `Gallery.swift`): 38 pt high, 78 pt leading inset,
24 × 24 pt buttons from its `icon(_:_:on:action:)` helper, a 5 pt rounded
fill at white 0.25 for the chosen layout, and a black gradient behind it
that also drags the window (`WindowDragArea`).

## Sidebar

Top rows above collapsible sections in `sidebar` (`FileBrowser.swift`):

- `hubRow`: **Agent Hub** (`⇧⌘J`, count badge for items needing attention).
- `agentChatRow`: **Agent Chat** (`⌥⌘J`).
- `InfraSidebarRowHost`: **Infra & Trainings** (`⇧⌘I`, active green pulse dot & count when runs are running in `InfraModel.shared`; renders `InfraDesktopView`).
- `AFSSidebarRowHost`: **AFS Explorer** (`⇧⌘E`, `barista-files://afs`, unacked count badge when `AFSExplorerModel.shared` is loaded; renders `AFSExplorerView` for Hivemind, Knowledge, Memory, Scratchpad, Tasks & Proposals, and Sessions).

Sections, top to bottom, in `sidebar` (`FileBrowser.swift`):

| Section | Rows | Shows when |
| --- | --- | --- |
| Smart | `smartRow` (`Starred`, `Recent`, `Notes`) | always (backed by `FileMetadataStore.shared`) |
| Favorites | `placeRow` (`⌘`-click opens in new tab) | always |
| iCloud | `placeRow` | iCloud Drive / synced folders present |
| Locations | `volumeRow`, then `remoteRow` | a volume is mounted or a known remote is offline |
| Media Groups | `collectionRow` (key `"Collections"`) | always (Favorites is listed before it's made) |
| Tags | `tagRow` | always |
| Repository | `repoRow`, worktree rows | the shown folder is in a git repo |

Repository is last on purpose: entering or leaving a repo never moves the
rows above it.

Each section header is `SidebarSectionHeader`: a generous full-width collapsible row (`28 pt` scaled height, hover pill, animated chevron, collapsed count badge). Each section uses `Section(isExpanded: expanded("Name"))`; `expanded` keeps the closed ones in `@AppStorage("BaristaFilesCollapsedSections")`, one name per line, so a section's name is also its key. The sidebar context menu provides **Collapse All Sections** and **Expand All Sections**.

### Row anatomy

Every row type follows the same five parts. Copy an existing row rather
than starting from a blank `Label`.

1. **Title.** `Label(name, systemImage:)` with `.lineLimit(1)`; semibold
   when it's the shown folder.
2. **Mark.** `.listRowBackground(currentMark(url))` for a folder, or
   `rowMark(bool)` for anything else (the Collections row uses it while a
   drag is over it). The mark is a 5 pt rounded rectangle, accent color at
   0.22, inset 8 pt.
3. **Inline action** (optional). A `.borderless` button at the trailing
   edge with a `.caption2` symbol, `.secondary`, and a `.help`. While the
   action runs, it's replaced by `ProgressView().controlSize(.mini)`.
4. **Detail** (optional). A second line in `.caption`, `.secondary`,
   `.lineLimit(1)`; orange for a problem, such as a volume that doesn't
   respond. The title and detail sit in a `VStack(alignment: .leading,
   spacing: 3)`.
5. **Behavior.** `.help`, `.contentShape(Rectangle())`, `.onTapGesture`,
   and a `.contextMenu` that ends with `Divider()` and `fontSizeMenu`.

Row types today:

| Row | Inline action | Detail | Tap |
| --- | --- | --- | --- |
| `placeRow` | none | none | opens the folder |
| `volumeRow` | Reconnect (dead remote), Eject | free space bar and text, or "Not responding" | opens, or reconnects a dead remote |
| `remoteRow` | Connect (`link`) | the `user@host:path` source | connects; the row is at 0.7 opacity until then |
| `collectionRow` | none (a count on the trailing edge) | none | opens the collection's gallery; takes dropped pictures and movies |
| `repoRow` | none | branch · changes · ↑ahead ↓behind | opens the repo root |

### Sidebar & per-element preferences

`SidebarPreferences.shared` (`SidebarPreferences.swift`) holds:

- `uiScale`: whole-UI zoom (`⌘+`, `⌘-`, `⌘0`), `[0.85, 0.92, 1.0, 1.1, 1.2, 1.35, 1.5]`.
- `fontSize`: sidebar text 9 to 22 pt, 12 by default (`BaristaFilesSidebarFontSize`).
- `listFontSize`: file list text 10 to 20 pt, 13 by default (`BaristaFilesListFontSize`).
- `markdownFontSize`: Markdown viewer text 10 to 28 pt, 14 by default (`BaristaFilesMarkdownFontSize`).
- `codeFontSize` / `codeWrapLines`: code preview text 9 to 26 pt, 12 by default (`BaristaFilesCodeFontSize`, `BaristaFilesCodeWrapLines`).
- `customIcons`: SF Symbol names keyed by full path, `~` path, or folder name (`BaristaFilesSidebarCustomIcons`).
- `viewBarShowKindFilters`, `viewBarShowGitActions`, `viewBarShowQuickToggles`, `viewBarShowIconSizing`: customizable Filter Bar sections.
- `themePreset`, `accentChoice`, `customAccentHex`, `appearanceMode`: theme settings applied to `BrowserView`, `BrowserWindow`, `AgentChatView`, and `SettingsView`.

`fontSizeMenu` and `iconCustomizationMenu(for:current:)` are the menus that change sidebar fonts and icons; **Barista Settings → Files / Viewer** exposes theme presets, accent swatches/hex, and per-element text sliders.

### Key Shortcuts (Barista Files)

- `⌘K` / `⇧⌘G`: Unified Folder Jumper & Command Palette (`>` for commands, SQLite frecency + `~/src/training/runs/*` + open tabs)
- `⌘B`: Star / Unstar selected items or current folder (`FileMetadataStore.shared`)
- `⇧⌘T`: Reopen Closed Tab · `⌥⌘T`: Always Show Tab Bar · `⇧⌘V`: Show / Hide Filter Bar
- `⇧⌘I`: Open / Toggle Infra & Trainings · `⇧⌘E`: Open / Toggle AFS Explorer · `⇧⌘J`: Open / Toggle Agent Hub · `⌥⌘J`: Open Agent Chat
- `⌃⌘I`: iCloud Drive · `⌘+` / `⌘-` / `⌘0`: UI Zoom · `⌥⌘+` / `⌥⌘-` / `⌥⌘0`: Icon Size / Board toggle

## Icon grid

`IconLayout` (`FileViews.swift`) turns the window width and icon size into
cells. Every spacing value scales with the icon, rounded, between a floor
and a ceiling:

| Value | Formula | Range |
| --- | --- | --- |
| `margin` (edges, above the first row) | fixed | 8 pt |
| `spacing` (between cells) | icon × 0.06 | 4–16 pt |
| `inset` (around the icon in its cell) | icon × 0.05 | 3–12 pt |
| `gap` (icon to name) | icon × 0.03 | 2–8 pt |
| `fontSize` | steps at 80, 160, 320 pt icons | 10, 11, 12, 13 pt |
| narrowest cell | max(72, icon + 2 × inset + 8) | — |

The columns that fit share the width; the leftover is split evenly as
`left`, so the block is centered. The selection background surrounds the
icon only, with a corner radius of `inset + 3`. Icon sizes step through
`FolderView.iconSizes` (32 to 512 pt).

## Gallery

`Gallery.swift` holds the types; a gallery window is a `ViewerModel` in
gallery mode with a `GalleryModel`.

| Type | Cases | Notes |
| --- | --- | --- |
| `ViewMode` | `gallery`, `tiles`, `one` | ⌘1, ⌘2, ⌘3 (`key`) |
| `GalleryLayout` | `grid`, `justified`, `columns`, `featured` | each has a `title` and `symbol`; L steps to the next |
| `FeatureShare` | `half`, `twoThirds` | how wide a featured picture is |

`GalleryGrid` places the thumbnails. It's pure, so clicks, arrow keys,
drops, and drawing all use the same frames:

- `gap` is 4 pt.
- `sizes` is `[80, 110, 150, 200, 260, 340, 440]`: a grid cell's side, a
  justified row's height, or a column's width. − and + step through it;
  `defaultSize` is index 3 (200 pt).
- `frames(aspects:width:layout:target:featured:share:)` clamps each aspect
  ratio to 0.2–5 and dispatches to one private function per layout.

`GalleryView` insets the grid by 44 pt top (under the bar), 6 pt leading
and trailing, and 12 pt bottom. `GalleryCell` draws the selection as a
3 pt accent border, focus as a 1.5 pt white (0.6) border inside it, a
removed item at 0.45 opacity, and a yellow star on a featured one.
Thumbnails come from `GalleryThumbnails` in 256, 512, 1024, and 2048 pixel
buckets.

A folder's gallery keeps its layout, size, and share in `UserDefaults`
(`Gallery.layout`, `Gallery.size`, `Gallery.share`). A collection keeps
its own in its entry in the collections file.

## Collections

`CollectionStore.shared` (`Collections.swift`) reads and writes
`data/barista_collections.local.json` under the Barista config folder.

- An entry needs only `name` and `items` (`~` paths). `mode`, `layout`,
  `tileLayout`, `size`, `featured`, and `share` are optional, and a value
  that doesn't decode falls back to its default.
- The first rewrite each day copies the file to `<file>.YYYY-MM-DD.bak`;
  the newest three copies stay.
- There's no file watcher. `refresh()` reloads when the file's
  modification date changed, so **call `refresh()` before any write that
  starts from the sidebar or a menu**, or a hand edit is lost.
- `Favorites` (`CollectionStore.favorites`) is listed first and made the
  first time something is added to it.

`CollectionPlace` (`Places.swift`) is a sidebar row's data: name, count,
whether it's made, and its symbol (`star` for Favorites, `photo.stack`
otherwise). `CollectionPlace.media(_:)` keeps only the dropped files the
viewer can show.

## Remotes

`RemoteMount` (`Storage.swift`) is a remote that the `mounts` tool knows.
Barista only reads the tool's output and runs it; it never edits the
tool's config.

- The tool is `BARISTA_MOUNTS_TOOL` if that's an executable, else `mounts`
  on a tool path (`Tool.find`), else `~/src/tools/mounts/mounts`.
- `mounts status` must print one line per remote,
  `name state volname source`, with `state` one of `mounted`,
  `not-mounted`, or `stale`, and a final `Mount points: <folder>` line.
  Without that line, the output is ignored.
- `mounts <name>` mounts one remote. Barista waits up to 40 seconds and
  shows the last output line if it fails; `status` gets 20 seconds.
- `VolumeMonitor` asks for the status at most every 300 seconds. A
  remote is offline when no mounted volume has its folder, so after a
  connect the volume reload alone moves it from `remoteRow` to `volumeRow`.

## Agent Chat

Agent Chat (`AgentChat.swift`, `AgentChatView.swift`) is a Barista Files
window for every agent session. It uses the same chrome so the two feel like
one app:

| Part | Value | Where |
| --- | --- | --- |
| Window | empty `NSToolbar`, `.unifiedCompact`, transparent title bar, `controlBackgroundColor` | `AgentChatController.makeWindow` |
| Toolbar row | `BrowserView.toolbarHeight(uiScale:)`, 80 pt leading inset, `ChromeButtonStyle.toolbar`; drags the window | `AgentChatToolbar` |
| Views | Chat, Board, Review, Fleet as `ViewBarPillButton`s; ⌘1 to ⌘4 | `AgentChatMode` |
| Panes | sidebar and inspector beside `PaneHandle`s; widths in `BaristaAgentChat*Width` | `AgentChatView` |
| Status bar | 26 pt scaled: hub connection, the session folder (opens in Barista Files), counts or the last action, the zoom pill | `AgentChatStatusBar` |
| Sizes | every font, avatar, and padding from `ChatMetrics`, built from `uiScale` and the sidebar text size | `ChatMetrics` |

UI zoom (⌘+, ⌘-, ⌘0) and the sidebar text size are `SidebarPreferences`,
shared with Barista Files: zooming either window zooms both. The View menu's
zoom items reach Agent Chat through `AgentChatController.owns(_:)`.

Sidebar rows follow the row anatomy above: one line (avatar, title, time,
a green dot while working), a second line only for what the session needs,
`ChatRowMark` behind the shown row, and a context menu (`ChatSessionMenu`)
that ends with the zoom and text size menus. Section headers are
`ChatSectionHeader`; closed sections are kept in
`BaristaAgentChatToggledSections` (Idle starts closed).

Its settings are the Agents tab of Barista Settings (`AgentChatKeys`): idle
cutoff, shown providers, direct agy messages, system notes.

## Extending

Each recipe names the files to change and their tests. Use the disposable
login described in [Build, run, test](README.md#build-run-test):

```sh
python3 -ISB scripts/check_barista_agent.py --all
```

Restarting the running agent is a separate deployment step, not a test.

### Add a toolbar button

1. Add a `Button` with an `Image(systemName:)` label to the right group in
   `toolbar` (`FileBrowser.swift`). It inherits `ChromeButtonStyle`.
2. Give it `.help("Name (shortcut)")` and `.disabled(...)` when it can't act.
3. If it has its own key, wrap it in `if !compact` so a narrow window drops
   it first.
4. Add the key to the Go or View menu (`installMenus` in
   `BrowserController`), not only the button, so it works when the toolbar
   hides it.

### Add a sidebar section

1. Add a `Section(isExpanded: expanded("Name"))` in `sidebar`, at the place
   it belongs in the order. Keep Repository last.
2. Use `SidebarSectionHeader(title:symbol:count:isExpanded:uiScale:accent:)` as its header and add `"Name"` to `BrowserSidebarSections.allKeys`.
3. Hide the section when it would be empty, unless an empty state is useful
   (Collections shows Favorites before it's made).
4. Put the rows' data in a small pure type, as `CollectionPlace` is, and test
   that type rather than the view.

### Add a sidebar row type

1. Copy the closest row in `FileBrowser.swift` and keep the five parts in
   [Row anatomy](#row-anatomy).
2. Put an inline action's long-running work off the main thread, and show
   `ProgressView().controlSize(.mini)` in its place while it runs.
3. End the context menu with `Divider()` and `fontSizeMenu`.
4. Test the data the row shows (for example `CollectionPlaceTests`,
   `StorageTests`).

### Add a gallery layout

1. Add a case to `GalleryLayout` with a `title` and a `symbol`. The bar's
   buttons and the L key read `allCases`, so they pick it up.
2. Add its branch to `GalleryGrid.frames` and a private static function
   that returns `(frames, height)` in top-left coordinates, using `gap`.
3. Interpret `target` (one of `sizes`) the way the size steps should feel
   for that layout, and say how in a comment.
4. Add tests to `GalleryTests`: frames don't overlap, they fit `width`, and
   `height` covers the last frame.
5. Add new cases at the end and don't rename old ones: saved settings store
   the raw value, and an unknown value falls back to `justified`.

### Add a remote

1. Add the remote to the `mounts` tool, so `mounts status` lists it and
   `mounts <name>` mounts it. Barista needs no change.
2. Check the output with `~/src/tools/mounts/mounts status`.
3. Wait up to 5 minutes, or run `scripts/barista_agent.sh restart`; the
   row shows under Locations while the remote is offline.

### Add a customization preference

1. Add a `@Published` property to `SidebarPreferences`, saved in
   `UserDefaults` in its `didSet`, read with a range check in `init`.
2. Add the menu that changes it next to `fontSizeMenu`, and put it in the
   context menus of the rows it affects.
3. For a per-folder or per-collection choice, store it with the folder
   (`FolderViews.swift`) or in `MediaCollection` with a default in its
   decoder, not in `SidebarPreferences`.
4. Test the stored value and its fallback (`SettingsViewTests`,
   `FolderViewTests`).

### Change a size or spacing value

1. Change it in its one home: `ChromeButtonStyle`, `IconLayout`,
   `GalleryGrid`, or the view's `static let`.
2. Update this file's tables.
3. `FolderViewTests` checks the icon grid's cells and columns, and
   `GalleryTests` checks gallery frames; update their expected values.
