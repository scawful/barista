# barista-core

All native helpers build into one binary, `barista-core`. Each helper name
(`menu_action`, `popup_switch`, `file_lock`, ...) is a symlink to it, so
Lua, shell scripts and `sketchybarrc` keep calling `bin/<helper>` as before.

## How it picks a helper

- Through a symlink: the name it was started as (`argv[0]`) selects the
  helper, and the arguments pass through unchanged.
- Directly: `barista-core <helper> [args...]` runs the helper with `argv[0]`
  set to the helper name.
- `barista-core --list` prints every helper; `--version` prints the version.

## Building

- CMake: `cmake -S . -B build && cmake --build build`. The build writes
  `build/bin/barista-core` plus the symlinks, and `sync_binaries` copies
  them into `bin/`.
- Make: `make -C helpers` builds the same binary and links in `helpers/`.
- On macOS every helper is included. Elsewhere only the POSIX helpers
  build (`clock_widget`, `file_lock`, `menu_action`, `perf_clock`,
  `popup_anchor`, `popup_hover`, `space_manager`, `submenu_hover`).

## Adding a helper

1. Include `barista_core.h` and name the entry point
   `int BARISTA_CORE_ENTRY(<name>)(int argc, char **argv)`. Without
   `BARISTA_CORE_MULTICALL` it is still `main()`, so the file also builds
   on its own (the shell tests do this).
2. Declare `barista_core_<name>_main` in `helpers/barista_core.c` and add
   it to the helper table.
3. Add the source and helper name to the lists in `helpers/CMakeLists.txt`
   and `helpers/makefile`.

## Why one binary

A single binary means one file to sign, ship and approve on locked-down
machines, instead of one per helper. When no native binary is available,
set `runtime_backend` to `lua`; the bar then runs without any helper.
