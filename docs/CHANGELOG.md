# SketchyBar Configuration Changelog

## November 23, 2026 - Barista Files App, Agent Hub, Float-First yabai

- yabai: every space starts unmanaged (`layout float`); tile one on demand
  with the yabai popup or `yabai_control.sh toggle-layout`. Tiling is columns:
  `split_type vertical` and `auto_balance y-axis` keep splits side by side at
  equal widths. `state.json` space modes were reset to float.
- Barista Files is its own app, `~/Applications/Barista Files.app`
  (`dev.barista.files`), with its own icon and a dock tile beside Finder; the
  Finder tile opens Finder again. ⌘⌥E and the bar menu's Barista Files and
  Agent Hub items open it. `barista-files://` URLs and
  `barista_agent.sh show PATH --note TEXT --from NAME` let agents put a file
  in front of you.
- Agent Hub page (⇧⌘J): AFS activity, handoffs, docs to review, agent
  sessions, tokens, and Shown to You.
- Files fixes: the sidebar button no longer slides under the window buttons
  when the window narrows (a compact toolbar below 720 points); tabs tear off
  into windows and merge into others; drag-select starts in the gaps between
  icons and selects only what it touches; drops and pastes land on pictures
  and other files (into the shown folder), and pictures, links, and text
  become files. Selecting a file no longer scrolls the list sideways.
- Files views: Gallery (⌥⌘4), thumbnail shapes, icons that follow the window
  width, and Window ▸ Tile Windows in Columns (⌥⌘T) and New Window Beside
  (⌥⌘N). A workspace's board moves from ⌥⌘4 to ⌥⌘0.
- Control Panel: the bar's Barista item opens the new SwiftUI panel
  (`native/BaristaControlPanel`): four surfaces (Style, Layout, Keys, System)
  instead of the fourteen Objective-C tabs, in a normal window that is never
  floating or on every Space. `BARISTA_LEGACY_PANEL=1` opens the old panel.

## October 29, 2026 - Bar Layout, Dock Sections, Files and Viewer Trash

- Left side order: yabai controls (`control_center`) first, then one
  `left_group` bracket (Triforce, music, agents), then the spaces. The Apple
  chip is off with `menus.apple.enabled=false`; `menu.prepare` still runs so
  the agents popup keeps its AFS and AI launchers. The yabai popup gains
  **Barista** and **Reload**; Prototype Lab moves to the Triforce popup through
  the new `triforce` interface-extension surface.
- `spaces.merge_front_app` (default on): the active space chip shows the front
  app, and clicking it opens the front app menu under that chip, on any
  display. `false` restores the separate front app chip.
- With the Barista SketchyBar fork: native hover fills, grouped widget
  brackets, hairline popup headers, and `appearance.bar_corners`
  (`all|top|bottom|none`). Stock SketchyBar gets the same bar table as before.
- Space chips use one overridable icon font (`SPACE_ICON_FONT`); Barista Files
  and Barista View windows show under their own names and icons.
- Dock: tiles for minimized windows (click restores, right-click closes), a
  system section for the shelf, controls, and Trash, drop-on-group to add a
  tile to a group, a reveal that waits for the pointer to rest, and a tile-face
  cache (a cached frame costs 0.004 ms instead of 0.26-0.46 ms for 17 tiles).
- Barista Files: Move to Trash with ⌘Z undo, Compress, folder preview,
  Home/End/Page keys, and a Settings window. Barista View: ⌘⌫ trashes the file
  and steps to the next one (⌘Z restores it), Show in Files, movie zoom, and
  arrow-key pan.
- Review fixes: the front app menu's window actions and saved defaults target
  `barista-agent` for Barista Files and Barista View windows; in merged mode a
  focus change only renames the menu header, and a right click on the active
  space no longer opens the app menu. Barista Files commits renames and sort
  changes after the table's delegate call returns, ⌘W closes a tab (⇧⌘W the
  window), and Float reads the window on the main thread. Barista View: ⌘←/⌘→
  step even while zoomed, a held ⌘⌫ trashes one file, and movie zoom stops at
  the screen's size. Free space is no longer asked of network mounts and
  read-only disk images (each read logged a CacheDelete error).

## September 24, 2026 - Music Studio → sp-xcx (SP-1 desk)

- Music Studio primary SP-1 launcher is now **sp-xcx**
  (`~/Applications/YamsSP1.app` / `SP-XCX.app`). Stock **SP-1 Utility** stays
  under More Apps when installed.
- Bundle may still be `YamsSP1.app` until product rename lands; see
  `hobby/yams-sp1/lab/NAMING.md`.

## September 22, 2026 - Music Studio SP-1 and Guides

- Music Studio now launches **SP-1 Utility** as a primary app when
  `/Applications/SP-1 Utility.app` is installed, and adds **Studio Guides**
  (`~/Music/Studio/Reference/guides`) next to the existing PDF Guides row.
- Kits + Folders includes **SP-1 Stems** (`~/Music/SP-1`) when that library
  exists. Secondary hardware apps stay under More Apps.

## August 6, 2026 - Batched Battery Popup Refresh

- Routine battery-anchor ownership remains unchanged: compiled setups continue
  to use `widget_manager`/the widget daemon, while Lua-only and restricted-work
  setups retain the portable shell path.
- A click still toggles immediately, then `plugins/battery.sh popup_refresh`
  captures `pmset` once and `ioreg` once, parses both snapshots in-process, and
  applies the anchor plus five detail rows as one ordered six-target/20-property
  SketchyBar batch. No widget, timer, popup row, helper, or daemon was added.
- A final-source preregistered read-only direct-query proxy A/B measured
  baseline median/p95 at `68.981 / 85.697 ms` and the batched path at
  `32.134 / 35.553 ms`, reductions of `53.42% / 58.51%` with 49/50 paired
  wins. This benchmark does not measure live popup first-paint or live
  SketchyBar `--set` latency. Artifact:
  `/tmp/barista_battery_final_repo_ab_20260806/final-repo-battery-popup-ab-cad10ba-20260806.json`
  (SHA-256
  `7366ba3482e67511963b24f970f7149495ec707d8b9084ac3f974ad0da8e1ed2`).

## July 26, 2026 - Cross-Display Space Focus and Shell Tail Reduction

- Focused space refreshes now persist one versioned `space + display`
  generation after a successful apply. A move within one display demotes the
  previous space to idle; a move to another display keeps the previous space
  visible-inactive. Missing, legacy, malformed, failed-apply, or
  failed-publication state falls back to the full visual path instead of
  publishing an incomplete authoritative refresh; the one-line context parser
  also rejects unterminated trailing bytes.
- Previous and current focused styles now travel in one SketchyBar request.
  Front-app refreshes wait outside the visual lock while topology owns its
  orchestration lock, then apply the latest event; a two-second bound fails
  open for stale locks. Ordinary visual-lock contention uses the framework-free
  `file_lock` helper's inherited-descriptor `flock(2)` bridge and keeps one
  waiter for up to six seconds. That waiter re-reads live focus context and
  releases its retry slot before sampling, so an event arriving after the
  sample can queue next while additional contenders coalesce. A normal source
  checkout can lazily compile the helper on macOS; Lua-only/restricted-work
  installs instead use the Python standard library on the inherited descriptor
  and never compile or execute the helper. Hosts without a safe lane-specific
  backend fail closed instead of leaving a stale directory lock. Clean CMake
  synchronization now depends on every binary producer before copying
  `build/bin/` into the deployed `bin/`.
  Reload also discards the prior selection generation, and hover restore
  consumes the same persisted visible-inactive state.
- Disabled phase accounting now assigns in the parent shell instead of opening
  command-substitution subshells. Style property construction, root
  resolution, and normal `space.*` state-file paths also stay in the parent
  shell. This removes 61 targeted subshells from the normal nine-space,
  two-visible full path while leaving opt-in phase metrics intact.
- A 100-pair isolated release A/B compared the correctness-only implementation
  with the same implementation plus the shell reductions. Median fell from
  `72.87 ms` to `49.18 ms`, p95 from `77.46 ms` to `52.66 ms`, and the
  optimized path won 100/100 pairs with identical SketchyBar arguments,
  selected context, and style-state hashes. Artifact:
  `/tmp/barista_space_visual_phase_style_release_ab_20260726.json`
  (SHA-256
  `9777c103c5bf76bf98da7c663cec1e7f86270f7c85e6ce011829fcc496f2ae07`).

## July 26, 2026 - Native Space Visual Capture and Startup Reaping

- `space_visual_helper` now captures scoped Yabai queries with exact-argument
  `posix_spawn` calls instead of Foundation task objects. It drains stdout
  while the child runs, caps output, enforces a monotonic timeout, and
  terminates surviving process-group members and reaps its direct child on
  completion.
- `space_visuals.sh` now loads its persisted space-icon cache once in the
  parent shell before the full visual loop, avoiding repeated cache reads lost
  through command-substitution subshells.
- The delayed `startup_sync` fallback now waits up to two seconds for an active
  topology refresh before checking its authoritative marker. Normal startup keeps
  one authoritative visual pass; if the lock remains after the bound, the
  fallback ignores any stale marker and proceeds.
- Authoritative cooldown markers now publish only after a successful
  SketchyBar apply. Failed discovery or apply leaves startup recovery enabled,
  failed applies invalidate staged style-state cache entries, and each reload
  discards the previous runtime's marker before scheduling topology.
- Startup custom events now register through SbarLua inside the config
  transaction. External post-config clients are queued until synchronous
  stats and runtime-daemon work completes, preventing completed asynchronous
  clients from becoming unreaped Lua children during startup.
- A 30-pair release-code A/B reduced the two-visible-space helper median from
  `177.13 ms` to `21.78 ms` (87.7%) and p95 from `183.83 ms` to `30.95 ms`;
  the feature won 30/30 pairs with identical output. A separate 45-round
  isolated visual-loop A/B reduced median from `183.83 ms` to `133.36 ms`
  after the parent cache preload, with 43/45 paired wins.
- A supported live restart produced one `424 ms` topology visual and no backup
  `startup_sync`, versus `158 ms + 616 ms` across two visual passes on the
  immediately preceding same-helper restart. The new Lua PID stayed at zero
  zombies, `skhd` stayed on PID `4319`, and state, errors, nine spaces, and two
  creators remained unchanged.

## July 26, 2026 - Single-Pass Spaces Topology Rebuild

- `simple_spaces.sh` now loads its state and bar snapshots in the parent shell
  before resolving derived values, so full rebuilds reuse one `state.json`
  parse and one `sketchybar --query bar` result instead of losing both caches
  through command-substitution subshells.
- Stale topology removal and complete space/creator reconstruction now travel
  in one ordered SketchyBar request. Incremental, Lua-only, helper-fallback,
  click-action, and per-display creator behavior are unchanged. A failed batch
  clears any partial additions before attempting reconstruction; persistent
  failure schedules exactly one marker-bound forced rebuild that bypasses
  topology caches and reapplies visuals without entering a retry loop.
- A 12-pair randomized same-daemon live A/B reduced cold full-rebuild wall
  median from `353.45 ms` to `284.80 ms` (19.4%) and topology median from
  `303.0 ms` to `234.5 ms` (22.6%). The feature won 12/12 pairs with a
  `-62.76 ms` paired median while preserving the SketchyBar PID, state hash,
  error-log identity, nine ordered spaces, and two display-scoped creators.

## July 25, 2026 - Native Spaces Performance Clock

- Space topology, orchestration, and visual-refresh timing now prefer the
  framework-free `perf_clock` helper instead of launching Perl at every phase
  boundary. Missing, nonnumeric, or failed helpers retain the existing
  Perl/Python/date fallback and preserve realtime epoch semantics for cooldown
  files shared across processes. Lua-only/restricted profiles propagate their
  runtime gate through startup, event, yabai-signal, persisted space-action,
  child-refresh, and state-aware reload-repair entrypoints and never execute
  the compiled clock or space manager. A concurrency-safe atomic ignored marker
  records the backend actually selected after component checks, covering
  dynamic `auto`-to-Lua fallback without changing the configured profile;
  failure to publish a resolved Lua marker invalidates any stale compiled
  result and aborts config construction. Missing or invalid markers therefore
  retain the portable path; Lua publishes before config construction, while a
  compiled runtime publishes only after `end_config` commits successfully.
- The helper is wired through CMake, the legacy helper makefile, install/sync,
  verification, and hosted script checks. Deterministic tests preserve the six
  full-rebuild timing boundaries and reject numeric output from a helper that
  exits nonzero.
- In a randomized 200-pair process benchmark, the deployed libSystem-only
  helper measured `1.482 ms` median / `1.679 ms` p95 versus
  `3.980 ms` / `4.251 ms` for the prior Perl probe: a `2.69x` median speedup
  and roughly `30 ms` saved across the normal 12-timestamp topology + visual
  chain. A separate 20-pair same-daemon visual-refresh A/B reduced median from
  `85.453 ms` to `82.239 ms` with stable PID, state, space ordering, and logs.

## July 24, 2026 - Exclusive Root and Child Popup Switching

- Opening a registered top-level menu now closes every other root and all child
  fly-outs before toggling the requested root. Child switches close sibling
  branches while preserving the requested child's complete ancestor chain, and
  second-click dismissal is unchanged.
- Root anchors with asynchronous detail refresh, nested Apple/menu children,
  the Control Center shortcut, and the display-focus compatibility entrypoint
  share the same switch contract. Enabled LM Studio now joins the authoritative
  root registry. Persisted skhd commands forward through the live item's click
  script instead of caching a per-reload topology token.
- The click path uses one target-last SketchyBar argument vector through the
  new protocol-checked `popup_switch` native alias; portable installs use the
  matching shell mode, while missing or incompatible helpers retain the prior
  direct/local-reset fallback. The one-time compatibility probe is capped at
  250 ms and kills the probe process group so a stale script cannot delay
  configuration by leaving a child attached to the capture stream.
- A versioned topology manifest atomically publishes roots, children, and
  ancestor relationships after enforcing the native helper's count, byte, and
  delimiter bounds. Each generated click carries the current publication token,
  so missing, malformed, or stale topology degrades to a target-only toggle
  even if a failed replacement cannot unlink the previous manifest. Native and
  portable readers both reject raw NUL and carriage-return corruption.
- The native helper now uses bounded dynamic registry storage and discrete
  `execvp` arguments instead of interpolating item names through `system()`;
  CLI switches tail-exec SketchyBar without an intermediate fork/wait.
- A 100-pair renderer-free dispatch A/B measured `1.356 ms` median for the
  process baseline and `3.238 ms` for the final native switch, a `1.875 ms`
  paired median cost for manifest parsing plus target selection/exec.

## July 24, 2026 - Compact Native Front-App Popup

- Compiled popup refreshes now call the existing
  `runtime_context_helper fresh-front-app` entrypoint directly instead of
  starting the shell wrapper only to delegate back to the same helper.
  Helper-missing, failed, and Lua-only paths keep the portable fallback.
- The Yabai-enabled root omits its duplicate App header and two decorative
  separators, reducing the initial surface from 13 rows to 10 without moving
  any context or frequent action into the 17-row `More Actions` child.
- In controlled live A/Bs, direct native refresh reduced renderer-complete
  median from 48.12 ms to 41.52 ms, while the 10-row root reduced direct
  layout median from 65.44 ms to 58.12 ms. Both runs kept the SketchyBar and
  runtime-daemon PIDs stable with zero log growth.

## July 16, 2026 - On-Demand Triforce Status

- Removed the Triforce anchor's 45-second timer. Popup clicks still toggle
  immediately, then collect Oracle status asynchronously; post-config and wake
  are the only other refresh owners.
- The controller reads the canonical Oracle status producer and batches the
  anchor, header accent, ROM, focus, and Continue fields into one SketchyBar
  call. Invalid status fails closed, and the old machine-local widget is only a
  missing-producer fallback.
- Refreshes coalesce to one worker and enforce a four-second default deadline
  with process-group termination/forced-kill cleanup. Explicit anchor labels
  remain fixed, while the retired polling key and runtime command are removed.
- Config construction no longer starts the Oracle Python/git snapshot, and the
  Continue row resolves the current focus when clicked instead of retaining a
  reload-time command.

## July 16, 2026 - Confirmation-Backed Task Completion

- Syshelp-backed Task Pulse popups now include one menu-only
  `Complete Focus…` action; file-backed task surfaces remain read-only.
- The action confirms the freshly selected focus, then takes a second snapshot
  and requires the same unique ID, title, and section immediately before asking
  syshelp to complete it. Cancellation, ambiguity, or focus drift fails closed
  without changing the board or emitting `task_state_changed`.
- No widget, daemon, polling timer, or global shortcut was added.

## July 16, 2026 - Adaptive Native Query Wait

- `runtime_context_helper` now checks newly launched yabai queries at 1 ms
  intervals for their first 20 ms, then returns to the previous 10 ms cadence
  for slower work.
- Query deadlines, termination plus forced-kill handling, cache schemas, daemon
  ownership, and portable fallbacks are unchanged. The source-compiled test
  covers the exact wait-policy boundary and stubborn-child cleanup.
- In a same-session randomized/interleaved 40-run live sample, the complete
  batched front-app popup refresh improved from 55.634 ms to 42.042 ms median
  (24.4%) and from 58.286 ms to 44.979 ms p95 (22.8%).

## July 16, 2026 - Batched Front-App Popup Rendering

- `front_app.sh` now applies the anchor, header, state, location, and four
  action labels through one animated SketchyBar request instead of eight
  separate CLI clients.
- An animated-request failure retries the same complete payload once without
  animation; custom SketchyBar binaries, quoted/Unicode labels, and portable
  context fallbacks keep their existing behavior.
- Disabled-yabai or unavailable-yabai layouts omit the four unavailable action
  targets, so their anchor/header/state/location update also remains one
  request.
- On the enabled-action topology, a same-session sequential live sample reduced
  median popup-detail refresh from 79.948 ms to
  54.832 ms (31.4%) and p95 from 86.069 ms to 58.181 ms (32.4%).

## July 16, 2026 - Event-Driven Front-App Context

- The existing native runtime helper now refreshes on application activation,
  active-space changes, and wake notifications, with a five-second safety
  refresh instead of querying yabai every base tick while idle.
- Related notifications debounce for 50 ms and cap scheduled deferral at
  250 ms when the helper's main thread is available; query work stays
  serialized there.
- The front-app popup still toggles immediately, then consumes one native
  refresh-and-return snapshot in the background so same-app window state does
  not wait for the safety interval or trigger a second validation query chain.
- Lua-only and helper-missing setups retain the one-second portable producer;
  no widget, cache schema, or daemon was added.

## July 16, 2026 - Single-Snapshot Front-App Discovery

- The native runtime helper now shares one focused-window yabai snapshot across
  app naming and window selection instead of launching the same query twice.
- Normal no-override refreshes drop from three yabai child processes to two;
  their mismatch/full-list fallback drops from four to three while retaining
  the same ranking and cache schema.
- The source-compiled native test records exact query commands for both the
  focused match and full-window fallback paths.

## July 16, 2026 - Native Front-App Cache Publication

- `runtime_context_helper` now uses a bounded, no-follow byte comparison before
  atomically publishing `front_app.tsv`, preserving its inode and modification
  time across unchanged daemon ticks.
- Corrupt regular files, file/dangling symlinks, and FIFOs are repaired while
  directory targets (including symlinks to them) fail closed; the TSV schema
  and one-helper runtime stay unchanged.
- A Darwin-only test now compiles the real Objective-C helper and covers stable
  publication, atomic updates, corruption repair, special-file handling, and
  daemon shutdown. The helper-launch test also waits for the settled process
  tree instead of racing startup command substitutions.

## July 16, 2026 - Adaptive Runtime Context

- Collapsed Spotify/Music state and metadata discovery into one bounded,
  versioned AppleScript snapshot with a fail-closed legacy fallback.
- Media polling now runs every tick only while playing, then backs off to two
  ticks for a paused/running player and three while idle. Output topology stays
  on the base tick so the popup's displayed route indexes remain current.
- `media.tsv` and `outputs.tsv` now use byte-aware atomic publication, keeping
  stable inodes and mtimes when state is unchanged; audio probes, TSV fields,
  and the four visible output routes are bounded.
- Lua-only runtime-context launches now disable leftover compiled helpers,
  preserving restricted/work-machine behavior after a repo sync.

## July 15, 2026 - Popup Responsiveness

- `helpers/volume_popup_helper.m` now refreshes the ten mutable volume/popup
  items from CoreAudio plus bounded runtime caches in one acknowledged
  SketchyBar message, with the existing shell path retained as a portable and
  failure fallback. A 20-pair live sample improved median refresh latency from
  281.08 ms to 49.32 ms (82%, 5.70x) and p95 from 298.94 ms to 55.61 ms.
- `helpers/popup_hover.c` now calls SketchyBar with a bounded argument vector
  instead of invoking `sh -c`; the focused no-op benchmark improved median row
  hover latency from 6.39 ms to 2.87 ms.
- `main.lua` resolves the compiled `popup_anchor` for native-helper setups and
  keeps the shell anchor as the portable fallback; the enhanced Apple menu now
  forwards the resolved SketchyBar binary to either implementation.
- `plugins/volume.sh` skips output-route discovery when `SwitchAudioSource` is
  unavailable, while preserving cached media status and hiding unusable rows.

## March 1, 2026 - Performance Overhaul & Regression Testing

### 🏗️ Architecture: main.lua Decomposition (Phase 1)

Decomposed the monolithic `main.lua` (751 → 280 lines) into focused modules:

| Module | Responsibility |
|:---|:---|
| `modules/shell_utils.lua` | Shell quoting, exec, file_exists, env_prefix, command_available, check_service |
| `modules/paths.lua` | Path expansion, resolution, table builders |
| `modules/binary_resolver.lua` | Compiled script lookup, window manager mode normalization |
| `modules/submenu_registry.lua` | Dynamic popup/submenu list writing to TMPDIR |

- Unified `menu_context` + `item_ctx` into single `barista_context`
- Removed 3 deprecated GUI files (172KB): `config_menu.m.bak`, `config_menu_v2.m`, `config_menu_enhanced.m`

### ⚡ Performance Improvements (Phases 2 & 4)

#### Space Switching — Batched Fast Path
`plugins/simple_spaces.sh` diff-update fast path batched from N×7 individual `sketchybar --set` forks into a single call.

| Path | Before | After |
|:---|:---|:---|
| Diff-update (fast path) | 40 forks (5 spaces) | **1 fork** |
| Full-rebuild removes | 4 forks | **1 fork** |
| Full-rebuild triggers | 2 forks | **1 fork** |
| Reorder moves | N forks | **1 fork** |

#### Yabai Query Merge
`plugins/refresh_spaces.sh` merged 3 separate `yabai -m query` calls into 1, deriving display/space/active state via jq from the same payload.

#### Popup & Submenu Performance
- `helpers/popup_hover.c`: Replaced `system()` with `execlp()`; the remaining
  `sh -c` boundary was removed in the July follow-up above.
- `helpers/submenu_hover.c` and `helpers/popup_manager.c`: Now read item lists from `$TMPDIR/sketchybar_submenu_list` and `$TMPDIR/sketchybar_popup_list` at startup (written by `submenu_registry.lua`), with hardcoded fallback for backward compatibility
- Shell fallback scripts (`submenu_hover.sh`, `popup_manager.sh`) replaced with thin stubs

#### System Info Widget
`helpers/system_info_widget.c`: Merged 5 separate `system()` calls into a single batched sketchybar invocation, reducing 5 fork+exec cycles to 1 per update interval.

### 🧪 Regression Test Suite (94 Tests)

New lightweight Lua test runner (`tests/run_tests.lua`) with zero external dependencies.

| Test File | Tests | Coverage |
|:---|:---|:---|
| `test_shell_utils.lua` | 22 | Quoting, env_prefix, file_exists, command_available, check_service |
| `test_binary_resolver.lua` | 19 | WM mode normalization (11), enabled computation (6), compiled_script (2) |
| `test_profile.lua` | 15 | Merge precedence, profile selection, integration flags, menu sections |
| `test_paths.lua` | 10 | Path expansion, code_dir resolution, table builders |
| `test_control_center.lua` | 9 | Widget creation, position, popup config, label visibility |
| `test_theme.lua` | 7 | Override merging, nil safety, passthrough |
| `test_state.lua` | 6 | get, get_icon, get_integration with mock state |
| `test_submenu_registry.lua` | 6 | File creation, line format, nil handling |

Smoke test: `scripts/barista-verify.sh` validates tests, binaries, JSON config, modules, and optionally shellcheck.

```bash
lua tests/run_tests.lua              # Unit tests only
./scripts/barista-verify.sh          # Full smoke test
./scripts/barista-verify.sh --quick  # Skip shellcheck
```

### 🔧 Build & Deploy Modernization (Phase 3)

- **CMakePresets.json**: Added `dev` preset with AddressSanitizer for catching memory bugs
- **CMakeLists.txt**: Added post-build `sync_binaries` target — `build/bin/` automatically copies to `bin/` after each build
- **rebuild.sh**: Added `--verify` flag (runs barista-verify.sh after build) and `--preset <name>` flag
- **deploy.sh**: Replaced 33-line inline Python heredoc with 15 lines of `jq` — eliminates Python dependency

### 🧹 Code Quality (Phase 3)

- **control_center.lua**: Replaced 6 duplicated utility functions (`path_exists`, `shell_quote`, `expand_path`, `command_available`, `normalize_mode`, `resolve_scripts_dir`) with `require()` calls to Phase 1 modules (~100 lines removed)
- **shell_utils.lua**: Made testable outside SketchyBar runtime via lazy-loading `sketchybar` C module
- **state.json**: Pretty-printed for readability and git diffs

### 📝 Git History (8 Commits)

```
03ccbc2 perf: batch system_info_widget updates into single sketchybar call
bf57744 perf: batch full-rebuild removes, triggers, and reorder moves
a500ac2 build: add CMake presets, post-build sync, modernize deploy/rebuild
95d1ea3 refactor: dedup control_center.lua, slim shell fallback scripts
a386374 test: add Lua test suite with 94 tests and barista-verify.sh
ae35ff6 perf: batch space switching, merge yabai queries, dynamic submenu discovery
0f039bb chore: remove deprecated GUI code and clean build targets
1835768 refactor: decompose main.lua into shell_utils, paths, binary_resolver modules
```

---

## November 17, 2025 - Critical Fixes & Architecture Documentation

### 🔴 Critical Fixes Applied

#### 1. Apple Menu Icon Not Displaying
**Problem:** Icon showed as empty/blank regardless of configuration
**Root Cause:** Complex c_bridge icon resolution with timing issues + conflicting post-init override
**Solution:**
- Simplified to direct glyph assignment: `icon = "󰀵"`
- Removed c_bridge.icons.get() call (main.lua:335)
- Removed conflicting post-init override (main.lua:803-808)
**Result:** ✅ Icon now displays reliably on all reloads

#### 2. Spaces Tab Crashing Control Panel
**Problem:** Clicking Spaces tab in config_menu_v2 caused immediate crash
**Root Cause:** Missing null checks when accessing state.space_icons/space_modes
**Solution:**
- Added validation for config manager and state (gui/config_menu_v2.m:755-761)
- Auto-create missing dictionaries (lines 764-771)
- Graceful fallback to defaults
**Result:** ✅ Spaces tab loads without crashing

#### 3. Space Icons Flickering (Numbers ↔ Icons)
**Problem:** Space icons would switch between "1", "2", "3" and actual icons
**Root Cause:** Race condition - spaces_setup.sh cycled through icon array before state.json loaded
**Solution:**
- Prioritize state.json lookup first (plugins/spaces_setup.sh:86-92)
- Use space number as static fallback (not cycling array)
- Removed icon_idx cycling logic
**Result:** ✅ Consistent icons across all reloads

#### 4. Volume Widget Broken
**Problem:** Volume widget background color was 0x0 (black/invisible)
**Root Cause:** widget_colors was an array [] instead of object {} in state.json
**Solution:**
- Fixed data structure in state.json
- widget_colors now correctly resolves to theme.volume (0x8020b2aa)
**Result:** ✅ Volume widget displays with correct theme color

---

### 📚 Architecture Documentation (6 New Files)

#### ARCHITECTURE_ANALYSIS.md (983 lines)
**Purpose:** Complete technical deep-dive into system architecture

**Contents:**
- 14 major component sections
- Event flow analysis (13+ event sources)
- Data flow patterns (file-based synchronization)
- Race condition identification (6 critical timing issues)
- Performance analysis (4,900+ LOC analyzed)
- Code references with exact line numbers

**Key Findings:**
- Event-driven multi-tier architecture
- File-based state sync introduces race conditions
- Submenu hover background process cleanup bug
- Space mode async commands without synchronization
- Icon validation missing (silent data loss possible)

#### ARCHITECTURE_DIAGRAMS.md (456 lines)
**Purpose:** Visual maps of system flows

**Contents:**
- 9 ASCII diagrams
- Event flow: SketchyBar → Lua → Shell → C
- State flow: JSON file → Lua → SketchyBar
- Space creation flow with timing
- Icon resolution fallback chain
- Submenu hover state machine
- Front app update flow
- Control panel integration

#### ARCHITECTURE_README.md
**Purpose:** Master navigation guide

**Contents:**
- Quick lookup table by topic
- Documentation index (architecture/guides/troubleshooting/api)
- Critical issues summary with severity
- Recommendations prioritized by urgency

#### ARCHITECTURE_SUMMARY.txt (355 lines)
**Purpose:** Quick reference for developers

**Contents:**
- 8 key architectural patterns
- 6 critical issues with severity levels (CRITICAL/HIGH/MEDIUM)
- Component communication flows
- File system dependencies
- Actionable recommendations

#### docs/ICON_REFERENCE.md (Complete Icon Guide)
**Purpose:** Comprehensive icon system documentation

**Contents:**
- **214 icons** organized into 9 categories:
  - System (32): Apple, settings, power, notifications
  - Hardware (24): Battery, WiFi, volume, CPU, memory
  - Time & Calendar (12): Clock, calendar, timer, schedule
  - Window Management (18): BSP, stack, float, fullscreen
  - Development (32): Terminal, VSCode, Git, Docker
  - Applications (48): Finder, Safari, Chrome, Spotify
  - Files & Folders (16): Folder, document, save, download
  - Gaming (12): Gamepad, triforce, achievements
  - Arrows & Navigation (20): Chevrons, carets, angles

**Features:**
- Icon name → glyph → unicode reference table
- Usage examples for Lua, state.json, control panel
- Icon resolution flow diagram
- Troubleshooting guide (font issues, display problems)
- Best practices (semantic naming, fallbacks, performance)
- Adding new icons (3 methods documented)

#### docs/SYSTEM_FIXES.md
**Purpose:** Implementation guide for remaining issues

**Contents:**
- Root cause analysis for 6 issues
- 3-phase implementation plan:
  - Phase 1: Critical (DONE - Apple icon, spaces crash, icon flickering)
  - Phase 2: Performance (batch space creation, caching)
  - Phase 3: Quality of life (submenu hover, front app C widget)
- Testing procedures
- Rollback plan
- Code snippets for each fix

---

### 🔧 Code Changes Summary

#### main.lua
**Line 335:** Simplified apple menu icon
```lua
-- BEFORE:
icon = c_bridge.icons.get("apple", icon_for("apple", "")),

-- AFTER:
icon = "󰀵",  -- Simple menu icon that works
```

**Lines 803-808:** Removed conflicting override
```lua
-- DELETED:
local apple_icon_value = state_module.get_icon(state, "apple")
if apple_icon_value and apple_icon_value ~= "" then
  sbar.exec(string.format("sketchybar --set apple_menu icon='%s'", apple_icon_value))
end
```

#### gui/config_menu_v2.m
**Lines 751-790:** Added defensive checks in loadSpaceSettings
```objc
// Added validation
if (!config || !config.state) {
    NSLog(@"Config manager or state not initialized");
    // ... set defaults and return
}

// Auto-create missing dictionaries
if (!config.state[@"space_icons"]) {
    config.state[@"space_icons"] = [NSMutableDictionary dictionary];
}
```

#### plugins/spaces_setup.sh
**Lines 85-92:** Fixed icon assignment logic
```bash
# BEFORE: Cycled through icon array, caused flickering
icon="${space_icons[$icon_idx]}"
custom_icon=$(get_custom_icon "$space_index")
if [ -n "$custom_icon" ]; then icon="$custom_icon"; fi

# AFTER: Prioritize state.json, static fallback
custom_icon=$(get_custom_icon "$space_index")
if [ -n "$custom_icon" ]; then
    icon="$custom_icon"
else
    icon="$space_index"  # Use number, not cycling array
fi
```

---

### 📊 Impact Analysis

#### Before Fixes
- ❌ Apple menu icon: Empty/blank
- ❌ Spaces tab: Crash on click
- ❌ Space icons: Flickering (1→→2→→3→)
- ❌ Volume widget: Invisible (0x0 background)
- ❌ Documentation: Scattered across root directory

#### After Fixes
- ✅ Apple menu icon: Displays reliably (󰀵)
- ✅ Spaces tab: Loads without crash
- ✅ Space icons: Consistent across reloads
- ✅ Volume widget: Proper theme color (0x8020b2aa)
- ✅ Documentation: Organized in docs/ and root architecture files

---

### 🚀 Performance & Reliability

#### Eliminated Race Conditions
1. Icon resolution timing (apple menu)
2. State initialization (spaces tab)
3. Icon cycling vs state loading (space icons)
4. Widget color data structure (volume widget)

#### Improved Code Quality
- Added null safety checks (config panel)
- Simplified icon assignment (removed unnecessary abstraction)
- Fixed data structure inconsistencies (state.json)
- Better error handling (graceful fallbacks)

---

### 📖 Documentation Organization

#### Root Directory
- `ARCHITECTURE_ANALYSIS.md` - Technical deep-dive
- `ARCHITECTURE_DIAGRAMS.md` - Visual system maps
- `ARCHITECTURE_README.md` - Master index
- `ARCHITECTURE_SUMMARY.txt` - Quick reference

#### docs/ Directory
```
docs/
├── INDEX.md                    # Main docs index (existing)
├── ICON_REFERENCE.md          # Complete icon guide (NEW)
├── SYSTEM_FIXES.md            # Fix implementation guide (NEW)
├── CHANGELOG.md               # This file (NEW)
├── architecture/              # Existing architecture docs
├── guides/                    # Existing user guides
└── troubleshooting/           # Existing troubleshooting
```

---

### 🔮 Remaining Issues (Phase 2 & 3)

#### Phase 2: Performance Improvements (Not Critical)
1. **Space loading lag** - Batch space creation instead of individual commands
2. **Front app widget refresh** - Create C widget to eliminate shell overhead
3. **Space data caching** - Cache yabai queries (5-second TTL)

#### Phase 3: Quality of Life (Low Priority)
1. **Submenu hover behavior** - Fix background process cleanup timing
2. **Icon gallery in control panel** - Visual icon browser (partially exists)
3. **Front app polling** - Increase update frequency from event-only to 1 second

**Documentation:** See `docs/SYSTEM_FIXES.md` for implementation details

---

### ✅ Testing Performed

#### Manual Testing
1. ✅ Reload SketchyBar multiple times
2. ✅ Verify apple menu icon displays
3. ✅ Open config panel, navigate to Spaces tab
4. ✅ Switch between spaces (1→2→3→1)
5. ✅ Check volume widget background color
6. ✅ Verify space icons don't flicker

#### Automated Validation
```bash
# Icon verification
sketchybar --query apple_menu | grep "value.*udb80"  # ✅ Pass

# Volume widget color
sketchybar --query volume | grep "0x8020b2aa"  # ✅ Pass

# Config panel (no crash test)
~/.config/sketchybar/gui/bin/config_menu_v2  # ✅ Pass
```

---

### 📝 Git Commits

#### Commit: e265be1
**Title:** fix: Critical system fixes and comprehensive architecture documentation

**Files Changed:** 9 files, +3079 lines, -15 lines
- `main.lua` - Apple icon fix, removed override
- `gui/config_menu_v2.m` - Spaces tab crash fix
- `plugins/spaces_setup.sh` - Icon flickering fix
- `ARCHITECTURE_ANALYSIS.md` - NEW
- `ARCHITECTURE_DIAGRAMS.md` - NEW
- `ARCHITECTURE_README.md` - NEW
- `ARCHITECTURE_SUMMARY.txt` - NEW
- `docs/ICON_REFERENCE.md` - NEW
- `docs/SYSTEM_FIXES.md` - NEW

---

### 🎯 Success Metrics

| Metric | Before | After | Status |
|--------|--------|-------|--------|
| Apple icon displays | ❌ No | ✅ Yes | **Fixed** |
| Spaces tab usable | ❌ Crash | ✅ Works | **Fixed** |
| Space icons consistent | ❌ Flicker | ✅ Stable | **Fixed** |
| Volume widget visible | ❌ Invisible | ✅ Visible | **Fixed** |
| Documentation organized | ❌ Scattered | ✅ Structured | **Improved** |
| Architecture documented | ❌ None | ✅ Complete | **Added** |
| Icon reference available | ❌ None | ✅ 214 icons | **Added** |

---

### 🔄 Future Work

See `docs/SYSTEM_FIXES.md` for:
- Phase 2 performance improvements
- Phase 3 quality of life enhancements
- Testing procedures for each fix
- Rollback plans if issues arise

---

**Date:** November 17, 2025
**Version:** 2.0
**Status:** ✅ Critical fixes complete, system stable
**Next:** Phase 2 performance improvements (optional)
