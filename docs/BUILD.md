# Building Barista

Barista uses CMake for building all components. This document describes the build process.

## Prerequisites

- CMake 3.20 or later
- Clang/LLVM (comes with Xcode Command Line Tools)
- macOS 13.0 or later

The System Info helpers link Apple's built-in SystemConfiguration framework for
native Wi-Fi-interface discovery; no extra package is required.

## Quick Start

```bash
# Configure and build
cmake -B build -S .
cmake --build build

# Or use CMake presets
cmake --preset default
cmake --build --preset default
```

## Build Configurations

### Debug Build

```bash
cmake --preset debug
cmake --build --preset debug
```

### Release Build

```bash
cmake --preset release
cmake --build --preset release
```

### Dev Build (AddressSanitizer)

```bash
cmake --preset dev
cmake --build build
```

The dev preset enables AddressSanitizer for catching memory bugs during development.

## Project Structure

```
barista/
├── CMakeLists.txt              # Root CMake configuration
├── helpers/
│   ├── CMakeLists.txt          # C/C++ helper binaries
│   ├── event_providers/
│   │   └── CMakeLists.txt      # Event provider binaries
│   └── menus/
│       └── CMakeLists.txt      # Menu binaries
└── native/
    └── BaristaControlPanel/    # SwiftUI control panel (Swift package, not CMake)
```

## Components Built

### Helper Binaries (C/C++)

- `clock_widget` - Clock widget
- `system_info_widget` - System information widget
- `system_info_popup_helper` - On-demand system-detail entrypoint built from the same source as `system_info_widget`
- `perf_clock` - Framework-free realtime millisecond clock for spaces performance instrumentation
- `file_lock` - Framework-free inherited-descriptor `flock(2)` bridge for race-free visual coalescing on macOS 13+
- `space_manager` - Space management
- `submenu_hover` - Submenu hover handling
- `popup_anchor` - Popup anchoring
- `popup_hover` - Popup hover effects
- `popup_manager` - Popup management
- `popup_switch` - Click-time exclusive root/child switching, built from the popup manager source under a compatibility-safe name
- `popup_guard` - Popup guard
- `icon_manager` - Icon management
- `state_manager` - State management
- `widget_manager` - Widget management
- `menu_renderer` - Menu rendering
- `menu_action` - Menu actions (C++)
- `volume_popup_helper` - Objective-C CoreAudio/cache popup refresh with one bounded SketchyBar request

### Event Providers

- `cpu_load` - CPU load monitoring
- `network_load` - Network load monitoring

### Menu Binaries

- `menus` - Menu system

### Control Panel (SwiftUI)

The control panel is a Swift package in `native/BaristaControlPanel`, built
outside CMake and outside the repo:

```bash
scripts/barista_control_panel.sh bundle   # builds ~/.cache/barista-control-panel/Barista.app
scripts/barista_control_panel.sh open     # bundle + open
```

## Installation

After building, binaries are automatically synced from `build/bin/` to `bin/` via the `sync_binaries` CMake target.

Or use the provided install script:

```bash
./install.sh
```

## Development

### Using CMake Presets

CMake presets are defined in `CMakePresets.json`:

```bash
# List available presets
cmake --list-presets

# Configure with preset
cmake --preset debug

# Build with preset
cmake --build --preset debug
```

### Using rebuild.sh

The `scripts/rebuild.sh` script provides a convenient build wrapper:

```bash
./scripts/rebuild.sh                  # Quick rebuild all
./scripts/rebuild.sh clean            # Clean rebuild
./scripts/rebuild.sh --verify         # Build + run test suite
./scripts/rebuild.sh --preset dev     # Build with CMake preset
./scripts/rebuild.sh helpers          # Rebuild only C/C++ helpers
./scripts/rebuild.sh gui              # Rebuild only the SwiftUI control panel
```

### Running Tests

Barista includes more than 250 Lua tests and a smoke test script:

```bash
# Lua unit tests
lua tests/run_tests.lua

# Full smoke test (tests + binary validation + config check)
./scripts/barista-verify.sh

# Quick smoke test (skip shellcheck)
./scripts/barista-verify.sh --quick
```

### IDE Integration

#### Emacs

The project includes `.dir-locals.el` for Emacs configuration. It sets up:
- Compile command using CMake
- Flycheck include paths
- Company-clang arguments

#### VS Code / Cursor

The project includes `.clangd` for clangd language server support.

#### Xcode

Generate Xcode project:

```bash
cmake -B build -G Xcode
open build/Barista.xcodeproj
```

## Troubleshooting

### CMake not found

Install via Homebrew:

```bash
brew install cmake
```

### Build errors

1. Clean build directory:
   ```bash
   rm -rf build
   cmake -B build -S .
   cmake --build build
   ```

2. Check compiler:
   ```bash
   clang --version
   ```

3. Check CMake version:
   ```bash
   cmake --version
   ```

## Migration from Makefiles

The project previously used Makefiles. The CMake build system replaces:
- `helpers/makefile` → `helpers/CMakeLists.txt`
- `helpers/event_providers/makefile` → `helpers/event_providers/CMakeLists.txt`
- `helpers/menus/makefile` → `helpers/menus/CMakeLists.txt`

Old Makefiles are kept for reference but are no longer used by the build system.
