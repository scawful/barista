# Quick Rebuild Guide

Barista builds its C/C++ helpers with CMake and its SwiftUI control panel
with Swift Package Manager.

## Quick Commands

### Rebuild Everything
```bash
./scripts/rebuild.sh
```

### Clean Rebuild (Everything)
```bash
./scripts/rebuild.sh clean
```

### Rebuild Specific Components
```bash
./scripts/rebuild.sh gui      # SwiftUI control panel only
./scripts/rebuild.sh helpers  # Helper binaries only
```

## Control Panel

The control panel lives in `native/BaristaControlPanel` and builds outside the
repo:

```bash
scripts/barista_control_panel.sh bundle   # ~/.cache/barista-control-panel/Barista.app
scripts/barista_control_panel.sh open     # bundle + open
scripts/barista_control_panel.sh test     # swift test
```

`bin/open_control_panel.sh` opens the bundled app.

## Build Output

Helper binaries are built to `build/bin/` and synced to `bin/` by the
`sync_binaries` CMake target.

## Troubleshooting

If build fails:
1. Clean rebuild: `./scripts/rebuild.sh clean`
2. Check CMake: `cmake -B build -S .`
3. Check dependencies: `cmake --version`, `clang --version`, `swift --version`
