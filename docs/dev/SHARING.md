# Sharing This Sketchybar Setup

## Goals
- Keep the core layout and customization tooling you use every day.
- Support another Mac without ROM-hacking/Emacs specific workflows.
- Provide clear onboarding steps plus a switch to re-enable heavy integrations when you need them.

## Installation Flow (New Mac)
1. **Clone the repo** somewhere convenient (e.g. `/path/to/barista`).
2. **Install prerequisites** if missing: Homebrew, `sketchybar`, `jq`, and your preferred font (`Hack Nerd Font`).
3. **Link/copy the config** into place:
   ```sh
   mkdir -p ~/.config
   ln -s /path/to/barista ~/.config/sketchybar
   ```
   (Or copy instead of symlink if you prefer.)
4. **Build the control panel** (optional but recommended):
   ```sh
   cd /path/to/barista
   scripts/barista_control_panel.sh bundle
   ```
5. **Apply the minimal machine variant** (disables Triforce/Oracle, Music,
   ROM-hacking, and Emacs integrations while keeping window management optional):
   ```sh
   cd /path/to/barista
   ./scripts/setup_machine.sh --profile-variant minimal --skip-fonts --skip-panel --yes
   ```
6. Launch Sketchybar (or `sketchybar --reload`). The control panel exposes the
   same customization options without personal Zelda or Music menu items.

## Toggling Integrations Later
- To re-enable everything on your own machine, run `./scripts/setup_machine.sh --profile-variant personal --skip-fonts --skip-panel --yes`.
- Inside the GUI control panel, the *Integration Status* box now has switches for **Enable Yaze** and **Enable Emacs** so you can flip them on/off without editing config files.
- The helper script behind the scenes (`plugins/set_integration_enabled.sh`) updates `state.json` and tells Sketchybar to refresh immediately.

## Customization Notes for New Users
- **Docs + Actions**: copy `data/workflow_shortcuts.local.example.json` to the
  gitignored `data/workflow_shortcuts.local.json`, add this Mac's editor keymaps,
  docs, quick actions, and repo links, then run:
  ```sh
  BARISTA_WORKFLOW_EXTRAS=data/workflow_shortcuts.local.json \
    lua helpers/generate_shortcuts.lua
  ```
  Barista writes an ignored `data/workflow_shortcuts.local.generated.json` and
  prefers it in the control panel and Help Center. Plain generation refreshes
  the portable tracked `data/workflow_shortcuts.json` instead.
- **Help Center**: the Help menu entry opens `docs/features/ICONS_AND_SHORTCUTS.md`, which lists shortcuts and quick actions. Nothing opens Parallels/VSCode automatically anymore.
- **Space Behavior**: spaces default to floating windows unless you explicitly pick BSP/Stack from the Yabai widget popup or via `set_space_mode.sh`. That keeps macOS feeling native for users who don’t want tiling.

## Sharing Tips
- Keep personal scripts (Yaze build helpers, Emacs workflow notes, etc.) out of shared/minimal variants by default. Use integration toggles when that machine needs more.
- Customize the *Workflow Shortcuts* box and Apple Menu tools so the target Mac's apps and repos appear first.
- If a new profile is needed, add `profiles/<name>.lua` and apply it with `scripts/set_mode.sh <name>`.
