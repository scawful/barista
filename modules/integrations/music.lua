-- Music/studio launcher integration for Barista.
-- Adds a shallow "studio" popup next to the Triforce menu for the apps and
-- folders that are useful while making songs.

local music = {}

local locator = require("tool_locator")
local ui = require("ui_builder")

local HOME = os.getenv("HOME") or ""
local DEFAULT_ITEM_NAME = "music_studio"
local MUSIC_ROOT = HOME .. "/Music"
local STUDIO_ROOT = MUSIC_ROOT .. "/Studio"

local function normalize_bool(value)
  if type(value) == "boolean" then
    return value
  end
  if type(value) == "number" then
    return value ~= 0
  end
  if type(value) == "string" then
    local lowered = value:lower()
    if lowered == "1" or lowered == "true" or lowered == "yes" or lowered == "on" then
      return true
    end
    if lowered == "0" or lowered == "false" or lowered == "no" or lowered == "off" then
      return false
    end
  end
  return nil
end

local function normalize_number(value)
  if type(value) == "number" then
    return value
  end
  if type(value) == "string" then
    return tonumber(value)
  end
  return nil
end

local function shell_quote(value)
  return string.format("%q", tostring(value or ""))
end

local function bash_literal(value)
  return "'" .. tostring(value or ""):gsub("'", "'\"'\"'") .. "'"
end

local function path_exists(path, want_dir)
  return locator.path_exists(path, want_dir)
end

local function open_path_action(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  return "open " .. shell_quote(path)
end

local function terminal_action(command, ctx)
  if type(command) ~= "string" or command == "" then
    return ""
  end

  local function debounced_command(key, raw_command)
    local raw_key = tostring(key or "music"):gsub("[^%w]+", "_")
    local lock_dir = string.format("/tmp/barista_popup_%s.lock", raw_key)
    local wrapped = string.format(
      "lock_dir=%s; if ! mkdir \"$lock_dir\" 2>/dev/null; then exit 0; fi; trap 'rmdir \"$lock_dir\"' EXIT; %s; sleep 0.75",
      shell_quote(lock_dir),
      raw_command
    )
    return "bash -lc " .. bash_literal(wrapped)
  end

  local ghostty_app = select(1, locator.resolve_ghostty_app(ctx or {}))
  if ghostty_app and ghostty_app ~= "" then
    return debounced_command(
      "music_terminal",
      string.format("open -na %s --args -e /bin/zsh -lc %s", shell_quote(ghostty_app), shell_quote(command))
    )
  end

  return string.format("osascript -e 'tell application \"Terminal\" to do script %q'", command)
end

local function theme_color(ctx, key, fallback)
  local theme = ctx and ctx.theme or {}
  return theme[key] or theme[fallback or "WHITE"] or "0xffcdd6f4"
end

local function popup_font(ctx, style, size)
  local settings = ctx and ctx.settings or nil
  if ctx and ctx.font_string and settings and settings.font and settings.font.style_map then
    return ctx.font_string(settings.font.text, settings.font.style_map[style], size)
  end
  return nil
end

local function popup_style(ctx)
  return ui.popup_style(ctx)
end

local function truncate_label(value, max_len)
  value = tostring(value or "")
  if #value <= max_len then
    return value
  end
  return value:sub(1, math.max(0, max_len - 1)) .. "…"
end

local function sanitize_id(value, fallback)
  local raw = tostring(value or fallback or "item")
  raw = raw:lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  if raw == "" then
    return tostring(fallback or "item")
  end
  return raw
end

local function ui_config(ctx)
  local menus = ctx and ctx.state and ctx.state.menus or {}
  local menu = type(menus.music) == "table" and menus.music or {}
  return {
    raw = menu,
    item_name = type(menu.item_name) == "string" and menu.item_name ~= "" and menu.item_name or DEFAULT_ITEM_NAME,
    title = type(menu.title) == "string" and menu.title ~= "" and menu.title or "Music Studio",
    label = type(menu.label) == "string" and menu.label or "",
    icon = type(menu.icon) == "string" and menu.icon ~= "" and menu.icon or "",
    show_label = normalize_bool(menu.show_label) == true,
    update_freq = normalize_number(menu.update_freq) or 300,
    app_paths = type(menu.app_paths) == "table" and menu.app_paths or {},
    items = type(menu.items) == "table" and menu.items or {},
  }
end

local function app_path_override(ctx, ui, id)
  if type(ui.app_paths[id]) == "string" and ui.app_paths[id] ~= "" then
    return ui.app_paths[id]
  end
  if ctx and type(ctx.paths) == "table" then
    local key = id .. "_app"
    if type(ctx.paths[key]) == "string" and ctx.paths[key] ~= "" then
      return ctx.paths[key]
    end
  end
  return nil
end

local function resolve_app(ctx, ui, spec)
  local override = app_path_override(ctx, ui, spec.id)
  if override then
    local path, ok = locator.resolve_path({ override }, true)
    if ok and path and path ~= "" then
      return path
    end
    -- Configured override that misses means "not installed" (no candidate fallthrough).
    return nil
  end
  local candidates = {}
  for _, candidate in ipairs(spec.candidates or {}) do
    table.insert(candidates, candidate)
  end
  local path, ok = locator.resolve_path(candidates, true)
  if ok and path and path ~= "" then
    return path
  end
  return nil
end

local function make_entry(id, label, icon, action, opts)
  opts = opts or {}
  return {
    id = sanitize_id(id or label, label or "entry"),
    label = label or "Item",
    icon = icon or "",
    icon_color = opts.icon_color,
    label_color = opts.label_color,
    action = action or "",
    prominent = opts.prominent == true,
    primary = opts.primary == true,
  }
end

local app_specs = {
  {
    id = "yams",
    label = "YAMS Studio Hub",
    icon = "󰆼",
    color_key = "MAUVE",
    primary = true,
    candidates = {
      HOME .. "/Applications/yams.app",
      "/Applications/yams.app",
    },
  },
  {
    id = "logic_pro",
    label = "Logic Pro",
    icon = "󰎈",
    color_key = "PEACH",
    primary = true,
    candidates = {
      "/Applications/Logic Pro.app",
      HOME .. "/Applications/Logic Pro.app",
      "/Applications/Logic Pro X.app",
      HOME .. "/Applications/Logic Pro X.app",
    },
  },
  {
    id = "yams_sp1",
    label = "sp-xcx",
    icon = "󰟠",
    color_key = "LAVENDER",
    primary = true,
    candidates = {
      HOME .. "/Applications/YamsSP1.app",
      HOME .. "/Applications/SP-XCX.app",
      HOME .. "/Applications/sp-xcx.app",
      "/Applications/YamsSP1.app",
      "/Applications/SP-XCX.app",
      HOME .. "/src/hobby/yams-sp1/mac/dist/YamsSP1.app",
    },
  },
  {
    id = "sp1_utility",
    label = "SP-1 Utility",
    icon = "󰐊",
    color_key = "LAVENDER",
    candidates = {
      "/Applications/SP-1 Utility.app",
      HOME .. "/Applications/SP-1 Utility.app",
    },
  },
  {
    id = "roland_cloud_manager",
    label = "Roland Cloud Manager",
    icon = "󰀻",
    color_key = "SAPPHIRE",
    candidates = {
      "/Applications/Roland Cloud Manager.app",
      HOME .. "/Applications/Roland Cloud Manager.app",
    },
  },
  {
    id = "sp404_mkii",
    label = "SP-404MKII App",
    icon = "󰟴",
    color_key = "RED",
    candidates = {
      "/Applications/Roland/SP-404MKII.app",
      "/Applications/SP-404MKII.app",
      HOME .. "/Applications/SP-404MKII.app",
    },
  },
  {
    id = "ableton_live",
    label = "Ableton Live",
    icon = "󰓃",
    color_key = "GREEN",
    candidates = {
      "/Applications/Ableton Live 12 Lite.app",
      "/Applications/Ableton Live 12 Suite.app",
      "/Applications/Ableton Live 12 Standard.app",
      "/Applications/Ableton Live 11 Lite.app",
      HOME .. "/Applications/Ableton Live 12 Lite.app",
    },
  },
  {
    id = "garageband",
    label = "GarageBand",
    icon = "󰋋",
    color_key = "YELLOW",
    candidates = {
      "/Applications/GarageBand.app",
      HOME .. "/Applications/GarageBand.app",
    },
  },
  {
    id = "serato_dj_pro",
    label = "Serato DJ Pro",
    icon = "󰲸",
    color_key = "MAUVE",
    candidates = {
      "/Applications/Serato DJ Pro.app",
      HOME .. "/Applications/Serato DJ Pro.app",
    },
  },
  {
    id = "mpc_beats",
    label = "MPC Beats",
    icon = "󰑊",
    color_key = "TEAL",
    candidates = {
      "/Applications/MPC Beats.app",
      HOME .. "/Applications/MPC Beats.app",
    },
  },
  {
    id = "audio_midi_setup",
    label = "Audio MIDI Setup",
    icon = "󰋋",
    color_key = "SKY",
    candidates = {
      "/System/Applications/Utilities/Audio MIDI Setup.app",
      "/Applications/Utilities/Audio MIDI Setup.app",
    },
  },
}

local function custom_entries(ctx, ui)
  local entries = {}
  for _, item in ipairs(ui.items or {}) do
    if type(item) == "table" and normalize_bool(item.enabled) ~= false then
      local action = item.action
      if (not action or action == "") and type(item.path) == "string" and item.path ~= "" then
        local expanded = locator.expand_path(item.path) or item.path
        if path_exists(expanded, item.want_dir ~= false) then
          action = open_path_action(expanded)
        end
      end
      if action and action ~= "" then
        table.insert(entries, make_entry(
          item.id or item.label,
          item.label or item.id,
          item.icon or "󰐕",
          action,
          { icon_color = item.icon_color or theme_color(ctx, "TEAL") }
        ))
      end
    end
  end
  return entries
end

function music.build_menu_model(ctx)
  local ui = ui_config(ctx)
  local sections = {}
  local app_entries = {}
  local app_paths = {}
  local config_dir = ctx and ctx.CONFIG_DIR or HOME .. "/.config/sketchybar"
  local workbench = config_dir .. "/scripts/emacs_workbench.sh"
  local has_workbench = locator.path_is_executable(workbench)
  local tr1000_web_helper = config_dir .. "/scripts/tr1000_web_open.sh"
  local has_tr1000_web_helper = locator.path_is_executable(tr1000_web_helper)

  for _, spec in ipairs(app_specs) do
    local path = resolve_app(ctx, ui, spec)
    if path then
      app_paths[spec.id] = path
      if spec.id ~= "audio_midi_setup" then
        table.insert(app_entries, make_entry(spec.id, spec.label, spec.icon, open_path_action(path), {
          icon_color = theme_color(ctx, spec.color_key, "WHITE"),
          primary = spec.primary,
        }))
      end
    end
  end

  -- If sp-xcx (StemDesk/YamsSP1) is missing, keep stock SP-1 Utility on the Music root.
  if not app_paths.yams_sp1 then
    for _, entry in ipairs(app_entries) do
      if entry.id == "sp1_utility" then
        entry.primary = true
      end
    end
  end

  if #app_entries > 0 then
    table.insert(sections, {
      id = "apps",
      label = "Apps",
      color = theme_color(ctx, "SAPPHIRE", "WHITE"),
      entries = app_entries,
    })
  end

  if app_paths.yams then
    local helper = bash_literal(app_paths.yams .. "/Contents/Resources/yams-jam")
    local function jam_action(verb)
      return "if [ -x " .. helper .. " ]; then " .. helper .. " " .. verb
        .. [[; else /usr/bin/osascript -e 'display notification "Install the YAMS build with yams-jam." with title "Quick Record"'; fi]]
    end
    table.insert(sections, {
      id = "takes",
      label = "YAMS Takes",
      color = theme_color(ctx, "PEACH", "WHITE"),
      entries = {
        make_entry("show", "YAMS Quick Record", "󰎆", jam_action("show")),
        make_entry("start", "Start take", "󰑋", jam_action("start"), { icon_color = theme_color(ctx, "RED") }),
        make_entry("stop", "Stop & save", "󰓛", jam_action("stop")),
        make_entry("mark", "Mark favorite", "󰓎", jam_action("mark"), { icon_color = theme_color(ctx, "YELLOW") }),
        make_entry("reveal", "Reveal takes", "󰉋", jam_action("reveal")),
        make_entry("arm", "Arm rolling capture", "󰑋", jam_action("arm"), { icon_color = theme_color(ctx, "RED") }),
        make_entry("last30", "Save last 30 seconds", "󰋚", jam_action("last30")),
        make_entry("last120", "Save last 2 minutes", "󰋚", jam_action("last120")),
        make_entry("last300", "Save last 5 minutes", "󰋚", jam_action("last300")),
        make_entry("disarm", "Disarm rolling capture", "󰓛", jam_action("disarm")),
      },
    })
  end

  local workflow_entries = {}
  if has_workbench then
    table.insert(workflow_entries, make_entry("emacs_workspaces", "Emacs Workspaces",
      "󰕰", shell_quote(workbench) .. " workspaces", { icon_color = theme_color(ctx, "MAUVE") }))
  end
  local studio_cli = STUDIO_ROOT .. "/Tools/studio/bin/studio"
  if locator.path_is_executable(studio_cli) then
    local studio_start = "cd ~/Music && { Studio/Tools/studio/bin/studio doctor; "
      .. "Studio/Tools/studio/bin/studio devices; Studio/Tools/studio/bin/studio song next; }"
    table.insert(workflow_entries, make_entry(
      "studio_start",
      "Studio Start",
      "󰐊",
      terminal_action(studio_start, ctx),
      { icon_color = theme_color(ctx, "GREEN"), prominent = true }
    ))
    table.insert(workflow_entries, make_entry(
      "studio_devices",
      "Plugged In",
      "󰒋",
      terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio devices", ctx),
      { icon_color = theme_color(ctx, "SAPPHIRE") }
    ))
    table.insert(workflow_entries, make_entry(
      "studio_triage",
      "Studio Jam Triage",
      "󰎆",
      terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio triage", ctx),
      { icon_color = theme_color(ctx, "PEACH") }
    ))
  end

  local songforge = STUDIO_ROOT .. "/Songs/songforge/bin/songforge"
  if locator.path_is_executable(songforge) then
    table.insert(workflow_entries, make_entry(
      "songforge_tui",
      "SongForge Board",
      "󰓎",
      terminal_action("cd ~/Music && Studio/Songs/songforge/bin/songforge tui", ctx),
      { icon_color = theme_color(ctx, "TEAL") }
    ))
  end

  local studio_guides = STUDIO_ROOT .. "/Reference/guides"
  if path_exists(studio_guides, true) then
    table.insert(workflow_entries, make_entry(
      "studio_guides",
      "Studio Guides",
      "󰂺",
      open_path_action(studio_guides),
      { icon_color = theme_color(ctx, "YELLOW") }
    ))
  end

  local guides = HOME .. "/Documents/Music/Guides"
  if path_exists(guides, true) then
    table.insert(workflow_entries, make_entry(
      "music_guides",
      "PDF Guides",
      "󰈙",
      open_path_action(guides),
      { icon_color = theme_color(ctx, "PEACH") }
    ))
  end

  local muzak = HOME .. "/Documents/Music/Projects/Muzak"
  if path_exists(muzak, true) then
    table.insert(workflow_entries, make_entry(
      "muzak_bounces",
      "Muzak Bounces",
      "󰝚",
      open_path_action(muzak),
      { icon_color = theme_color(ctx, "MAUVE", "LAVENDER") }
    ))
  end

  for _, entry in ipairs(custom_entries(ctx, ui)) do
    table.insert(workflow_entries, entry)
  end

  if #workflow_entries > 0 then
    table.insert(sections, {
      id = "workflow",
      label = "Workflow",
      color = theme_color(ctx, "GREEN", "WHITE"),
      entries = workflow_entries,
    })
  end

  local kit_entries = {}
  local kit_paths = {
    { id = "samples", label = "Samples", icon = "󰉋", path = MUSIC_ROOT .. "/Samples", color = "SAPPHIRE" },
    { id = "sp1_library", label = "SP-1 Stems", icon = "󰐑", path = MUSIC_ROOT .. "/SP-1", color = "LAVENDER" },
    { id = "opxy_wavetables", label = "OP-XY Wavetables", icon = "󰝚", path = MUSIC_ROOT .. "/Samples/OP-XY/Wavetables Starter 01", color = "MAUVE" },
    { id = "sp404_wavetables", label = "SP-404 Wavetables", icon = "󰟴", path = MUSIC_ROOT .. "/Samples/SP-404/Wavetables Starter 01", color = "RED" },
    { id = "song_pdfs", label = "Song PDFs", icon = "󰈙", path = MUSIC_ROOT .. "/PDFs/Song PDFs", color = "YELLOW" },
  }
  for _, spec in ipairs(kit_paths) do
    if path_exists(spec.path, true) then
      table.insert(kit_entries, make_entry(spec.id, spec.label, spec.icon, open_path_action(spec.path), {
        icon_color = theme_color(ctx, spec.color, "WHITE"),
      }))
    end
  end
  if #kit_entries > 0 then
    table.insert(sections, {
      id = "kits",
      label = "Kits + Folders",
      color = theme_color(ctx, "MAUVE", "WHITE"),
      entries = kit_entries,
    })
  end

  local tr1000_entries = {}
  if locator.path_is_executable(studio_cli) then
    table.insert(tr1000_entries, make_entry(
      "web",
      "TR-1000 Remote Web UI",
      "󰖟",
      has_tr1000_web_helper and shell_quote(tr1000_web_helper)
        or terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio tr1000 web --port 55280 --open", ctx),
      { icon_color = theme_color(ctx, "TEAL"), prominent = true }
    ))
    table.insert(tr1000_entries, make_entry(
      "web_lan",
      "TR-1000 Portable Web UI (LAN + QR)",
      "󰖩",
      has_tr1000_web_helper and (shell_quote(tr1000_web_helper) .. " --lan")
        or terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio tr1000 web --lan --qr --port 55280 --open", ctx),
      { icon_color = theme_color(ctx, "SKY") }
    ))
    table.insert(tr1000_entries, make_entry(
      "tui",
      "TR-1000 Terminal Controller",
      "󰆍",
      terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio tr1000 ui", ctx),
      { icon_color = theme_color(ctx, "MAUVE") }
    ))
    table.insert(tr1000_entries, make_entry(
      "audit",
      "TR-1000 Project Audit / Status",
      "󰓅",
      terminal_action(
        "cd ~/Music && { Studio/Tools/studio/bin/studio tr1000 status || true; echo; Studio/Tools/studio/bin/studio tr1000 organize; }",
        ctx
      ),
      { icon_color = theme_color(ctx, "PEACH") }
    ))
  end
  local tr1000_app_bridge = STUDIO_ROOT .. "/Hardware/tr-1000/tools/tr1000_app_bridge.py"
  if path_exists(tr1000_app_bridge, false) then
    table.insert(tr1000_entries, make_entry(
      "app_bridge",
      "TR-1000 App Bridge Doctor",
      "󰒋",
      terminal_action("cd ~/Music && python3 Studio/Hardware/tr-1000/tools/tr1000_app_bridge.py doctor", ctx),
      { icon_color = theme_color(ctx, "GREEN") }
    ))
  end
  if app_paths.yams then
    table.insert(tr1000_entries, make_entry(
      "yams_surface",
      "YAMS TR-1000 Surface",
      "󰆼",
      string.format("open -a %s --args --panel tr1000", shell_quote(app_paths.yams)),
      { icon_color = theme_color(ctx, "LAVENDER") }
    ))
  end
  local roland_tr1000_app = "/Applications/Roland/TR-1000 App.app"
  if path_exists(roland_tr1000_app, true) then
    table.insert(tr1000_entries, make_entry(
      "roland_app",
      "Roland TR-1000 App",
      "󰟴",
      open_path_action(roland_tr1000_app),
      { icon_color = theme_color(ctx, "RED") }
    ))
  end
  if #tr1000_entries > 0 then
    table.insert(sections, {
      id = "tr1000",
      label = "TR-1000",
      color = theme_color(ctx, "RED", "WHITE"),
      entries = tr1000_entries,
    })
  end

  local device_entries = {}
  local studio_doc = STUDIO_ROOT .. "/Reference/docs/DESKTOP-STUDIO.md"
  local cuemix = "/Applications/CueMix 5.app"
  if path_exists(cuemix, true) then
    table.insert(device_entries, make_entry("motu_cuemix", "MOTU 828 · CueMix 5",
      "󰕾", open_path_action(cuemix), { icon_color = theme_color(ctx, "SAPPHIRE") }))
  end
  if has_workbench and locator.path_is_executable(studio_cli) then
    table.insert(device_entries, make_entry("motu_status", "MOTU 828 Status",
      "󰓃", shell_quote(workbench) .. " motu-status", { icon_color = theme_color(ctx, "TEAL") }))
  end
  if app_paths.audio_midi_setup then
    table.insert(device_entries, make_entry("audio_midi_setup", "Audio MIDI Setup",
      "󰒋", open_path_action(app_paths.audio_midi_setup), { icon_color = theme_color(ctx, "SKY") }))
  end
  local patch_codec = MUSIC_ROOT .. "/Gear/Patches/hydrasynth-reorg/hydra_syx.py"
  local has_patch_codec = path_exists(patch_codec, false)
  if has_workbench and has_patch_codec then
    table.insert(device_entries, make_entry("hydrasynth_patches", "Hydrasynth Patch Browser",
      "󰌌", shell_quote(workbench) .. " hydrasynth", { icon_color = theme_color(ctx, "MAUVE") }))
  end
  local user_asm_manager = HOME .. "/Applications/ASM Manager.app"
  local asm_manager = path_exists(user_asm_manager, true)
    and user_asm_manager or "/Applications/ASM Manager.app"
  local manager_installed = path_exists(asm_manager, true)
  if has_patch_codec then
    table.insert(device_entries, make_entry("asm_manager",
      manager_installed and "ASM Manager" or "ASM Manager Download", "󰇚",
      open_path_action(manager_installed and asm_manager or "https://www.ashunsoundmachines.com/downloads"),
      { icon_color = theme_color(ctx, "LAVENDER") }))
  end
  if has_workbench and path_exists(studio_doc, false) then
    table.insert(device_entries, make_entry("studio_desktop", "Studio Workspace in Emacs",
      "󰘔", shell_quote(workbench) .. " Studio", { icon_color = theme_color(ctx, "GREEN") }))
  end
  -- TP-7 opens the real YAMS library panel (not a Finder shortcut).
  local yams_for_tp7 = app_paths.yams
  if yams_for_tp7 then
    table.insert(device_entries, make_entry(
      "tp7",
      "TP-7 Library",
      "󰝚",
      string.format("open -na %s --args --panel tp7", shell_quote(yams_for_tp7)),
      { icon_color = theme_color(ctx, "PEACH", "WHITE"), prominent = true }
    ))
  elseif path_exists(STUDIO_ROOT .. "/Hardware/tp-7", true) then
    table.insert(device_entries, make_entry(
      "tp7",
      "TP-7 (install yams)",
      "󰝚",
      open_path_action(STUDIO_ROOT .. "/Hardware/tp-7"),
      { icon_color = theme_color(ctx, "PEACH", "WHITE") }
    ))
  end
  if locator.path_is_executable(studio_cli) then
    table.insert(device_entries, make_entry(
      "tp7_companion",
      "TP-7 Companion",
      "󰒋",
      terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio tp7 ports", ctx),
      { icon_color = theme_color(ctx, "YELLOW", "WHITE") }
    ))
  end

  local device_folder_specs = {
    { id = "opz", label = "OP-Z", icon = "󰓃", path = STUDIO_ROOT .. "/Hardware/op-z", color = "YELLOW" },
    { id = "opz_backups", label = "OP-Z Backups", icon = "󰁯", path = STUDIO_ROOT .. "/Hardware/op-z/backups", color = "YELLOW" },
    { id = "opxy", label = "OP-XY", icon = "󰎈", path = STUDIO_ROOT .. "/Hardware/op-xy", color = "MAUVE" },
    { id = "opxy_samples", label = "OP-XY Samples", icon = "󰐑", path = MUSIC_ROOT .. "/Samples/OP-XY", color = "MAUVE" },
  }
  for _, spec in ipairs(device_folder_specs) do
    if path_exists(spec.path, true) then
      table.insert(device_entries, make_entry(spec.id, spec.label, spec.icon, open_path_action(spec.path), {
        icon_color = theme_color(ctx, spec.color, "WHITE"),
      }))
    end
  end

  local openxy_machines = HOME .. "/.codex/worktrees/opxy-maestro-recovery/halext-audio/instruments/op-xy"
  if not path_exists(openxy_machines, true) then
    openxy_machines = HOME .. "/src/hobby/halext-audio-worktrees/openxy-sdk-20261112/instruments/op-xy"
  end
  if not path_exists(openxy_machines, true) then
    openxy_machines = HOME .. "/src/hobby/halext-audio-worktrees/opxy-midi-desk-20261209/instruments/op-xy"
  end
  if path_exists(openxy_machines, true) then
    table.insert(device_entries, make_entry(
      "openxy_machines",
      "Open-XY Machines",
      "󰘳",
      has_workbench and shell_quote(workbench) .. " Workstation"
        or open_path_action(openxy_machines),
      { icon_color = theme_color(ctx, "LAVENDER", "WHITE") }
    ))
  end

  local atlas_serve = HOME .. "/src/hobby/halext-audio-worktrees/browser-dsp/atlas/tools/serve_atlas.py"
  if path_exists(atlas_serve, false) then
    local python = "/opt/homebrew/opt/python@3.15/bin/python3.15"
    if not locator.path_is_executable(python) then
      python = "python3"
    end
    table.insert(device_entries, make_entry(
      "openxy_atlas",
      "Open-XY Atlas",
      "󰖟",
      string.format("%s -B %s --open", shell_quote(python), shell_quote(atlas_serve)),
      { icon_color = theme_color(ctx, "TEAL", "WHITE") }
    ))
  end

  local yams_app = app_paths.yams
  if yams_app then
    table.insert(device_entries, make_entry(
      "yams_te_desk",
      "YAMS TE Desk",
      "󰆼",
      open_path_action(yams_app),
      { icon_color = theme_color(ctx, "MAUVE", "WHITE"), prominent = true }
    ))
    table.insert(device_entries, make_entry(
      "yams_triage",
      "YAMS Audio Triage",
      "󰎆",
      string.format("open -a %s --args --panel triage", shell_quote(yams_app)),
      { icon_color = theme_color(ctx, "PEACH", "WHITE") }
    ))
  end

  local te_studio_cli = STUDIO_ROOT .. "/Tools/studio/bin/studio"
  if locator.path_is_executable(te_studio_cli) then
    table.insert(device_entries, make_entry(
      "studio_devices_te",
      "Plugged In",
      "󰒋",
      terminal_action("cd ~/Music && Studio/Tools/studio/bin/studio devices", ctx),
      { icon_color = theme_color(ctx, "SAPPHIRE") }
    ))
  end

  if #device_entries > 0 then
    table.insert(sections, {
      id = "devices",
      label = "Instruments + Audio",
      color = theme_color(ctx, "PEACH", "WHITE"),
      entries = device_entries,
    })
  end

  return {
    title = ui.title,
    ui = ui,
    sections = sections,
  }
end

function music.get_item_name(ctx)
  return ui_config(ctx).item_name
end

function music.create_widget(opts)
  opts = opts or {}
  local ctx = opts.ctx or {}
  local model = opts.model or music.build_menu_model(ctx)
  local ui = model.ui or ui_config(ctx)
  local icon = ui.icon
  if icon == "" then
    icon = ctx and ctx.icon_for and ctx.icon_for("music", "󰝚") or "󰝚"
  end
  local accent = theme_color(ctx, "MAUVE", "WHITE")

  local item = {
    name = ui.item_name or DEFAULT_ITEM_NAME,
    position = opts.position or "left",
    icon = {
      string = icon,
      font = opts.icon_font or { family = "Symbols Nerd Font", size = 14 },
      color = accent,
      padding_left = 6,
      padding_right = 4,
    },
    label = {
      string = ui.show_label and truncate_label(ui.label ~= "" and ui.label or ui.title, 24) or "",
      drawing = ui.show_label == true,
      font = popup_font(ctx, "Bold", 11) or { style = "Bold", size = 11 },
      color = accent,
      padding_left = 2,
      padding_right = 6,
    },
    background = opts.background or {
      drawing = false,
      color = "0x00000000",
      corner_radius = 4,
      height = 22,
    },
    click_script = opts.popup_toggle_script or [[sketchybar -m --set $NAME popup.drawing=toggle]],
    popup = {
      align = "left",
      background = opts.popup_background or {
        drawing = true,
        color = "0xf01e1e2e",
        corner_radius = 8,
        border_width = 2,
        border_color = "0xffcdd6f4",
        padding_left = 8,
        padding_right = 8,
      },
    },
    update_freq = false,
    updates = false,
  }

  if ctx.CONFIG_DIR then
    local controller_script = shell_quote(ctx.CONFIG_DIR .. "/plugins/music_studio.sh")
    item.script = controller_script
  end

  return item
end

function music.create_popup_items(ctx)
  local model = ctx and ctx.music_menu_model or nil
  if not model then
    model = music.build_menu_model(ctx)
  end

  local items = {}
  local style = popup_style(ctx)
  local title_font = style.font_header or popup_font(ctx, "Bold", ctx and ctx.settings and ctx.settings.font and ctx.settings.font.sizes and ctx.settings.font.sizes.small or 11)
  local row_font = style.font_small or popup_font(ctx, "Semibold", ctx and ctx.settings and ctx.settings.font and ctx.settings.font.sizes and ctx.settings.font.sizes.small or 11)
  local parent_popup = (model.ui and model.ui.item_name) or DEFAULT_ITEM_NAME
  local submenu_parents = {}

  local sections = {}
  for _, section in ipairs(model.sections or {}) do
    sections[section.id] = section
  end

  local function add_entry(parent, section, entry)
    local click_script = nil
    local action = entry.action
    if parent ~= parent_popup then
      click_script = ui.close_after_all({ parent, parent_popup }, action, {
        sketchybar_bin = ctx and (ctx.SKETCHYBAR_BIN or ctx.sketchybar_bin) or nil,
      })
      action = nil
    end
    ui.row(items, parent, "music.studio." .. section.id .. "." .. entry.id, {
      style = style,
      icon = { string = entry.icon, color = entry.icon_color or section.color },
      label = truncate_label(entry.label, 42),
      font = row_font,
      label_color = entry.label_color or style.label_color,
      action = action,
      click_script = click_script,
      prominent = entry.prominent,
    })
  end

  local function add_submenu(name, label, icon, section, entries, header_name, close_popups)
    if type(entries) ~= "table" or #entries == 0 then
      return
    end
    local anchor = ui.submenu(items, parent_popup, name, {
      style = style,
      icon = { string = icon, color = section.color },
      label = label,
      font = row_font,
      label_color = style.label_color,
      sketchybar_bin = ctx and (ctx.SKETCHYBAR_BIN or ctx.sketchybar_bin) or nil,
      popup_manager_script = ctx and ctx.popup_manager_script or nil,
      popup_topology_token = ctx and ctx.popup_topology_token or nil,
      close_popups = close_popups,
    })
    if section.id == "takes" then
      -- Refresh on disclosure only. Reading this cache never launches YAMS.
      local bin = bash_literal(ctx.SKETCHYBAR_BIN or ctx.sketchybar_bin or "sketchybar")
      anchor.click_script = anchor.click_script
        .. [[; state=; cache="$HOME/Library/Caches/yams/jam-status"; ]]
        .. [[if [ -f "$cache" ]; then IFS= read -r state < "$cache" || :; fi; ]]
        .. [[case "$state" in recording) title="Recording" ;; armed) title="Armed" ;; idle) title="Idle" ;; *) title="YAMS Takes" ;; esac; ]]
        .. bin .. [[ --set music.studio.takes.header label="$title"]]
    end
    table.insert(submenu_parents, name)
    ui.header(items, name, header_name, label, {
      style = style,
      font = title_font,
      color = section.color,
    })
    for _, entry in ipairs(entries) do
      if section.id == "takes" and entry.id == "arm" then
        ui.separator(items, name, "music.studio.takes.sep", { style = style, font = row_font })
      end
      add_entry(name, section, entry)
    end
  end

  ui.header(items, parent_popup, "music.studio.header", model.title or "Music Studio", {
    style = style,
    icon = { string = (model.ui and model.ui.icon ~= "" and model.ui.icon) or "󰝚", color = theme_color(ctx, "MAUVE", "WHITE") },
    font = title_font,
    color = theme_color(ctx, "WHITE"),
  })

  local apps = sections.apps
  local kits = sections.kits
  local tr1000 = sections.tr1000
  local devices = sections.devices
  local takes = sections.takes
  local primary_apps = {}
  local secondary_apps = {}
  if apps and #(apps.entries or {}) > 0 then
    for _, entry in ipairs(apps.entries or {}) do
      table.insert(entry.primary and primary_apps or secondary_apps, entry)
    end
  end

  local nested_names = {}
  if takes then table.insert(nested_names, "music.studio.takes") end
  if #secondary_apps > 0 then
    table.insert(nested_names, "music.studio.more_apps")
  end
  if tr1000 and #(tr1000.entries or {}) > 0 then
    table.insert(nested_names, "music.studio.tr1000")
  end
  if devices and #(devices.entries or {}) > 0 then
    table.insert(nested_names, "music.studio.devices")
  end
  if kits and #(kits.entries or {}) > 0 then
    table.insert(nested_names, "music.studio.kits")
  end

  local function siblings_of(name)
    local siblings = {}
    for _, nested in ipairs(nested_names) do
      if nested ~= name then
        table.insert(siblings, nested)
      end
    end
    if #siblings == 0 then
      return nil
    end
    return siblings
  end

  local has_root_section = false
  if apps and #(apps.entries or {}) > 0 then
    ui.header(items, parent_popup, "music.studio.apps.header", apps.label, {
      style = style,
      font = title_font,
      color = apps.color,
    })
    for _, entry in ipairs(primary_apps) do
      add_entry(parent_popup, apps, entry)
    end
    if takes then
      add_submenu("music.studio.takes", takes.label, "󰑋", takes, takes.entries,
        "music.studio.takes.header", siblings_of("music.studio.takes"))
    end
    add_submenu(
      "music.studio.more_apps",
      "More Apps",
      "󰀻",
      apps,
      secondary_apps,
      "music.studio.more_apps.header",
      siblings_of("music.studio.more_apps")
    )
    has_root_section = true
  end

  local workflow = sections.workflow
  if workflow and #(workflow.entries or {}) > 0 then
    if has_root_section then
      ui.separator(items, parent_popup, "music.studio.sep.workflow", {
        style = style,
        font = row_font,
      })
    end
    ui.header(items, parent_popup, "music.studio.workflow.header", workflow.label, {
      style = style,
      font = title_font,
      color = workflow.color,
    })
    for _, entry in ipairs(workflow.entries or {}) do
      add_entry(parent_popup, workflow, entry)
    end
    has_root_section = true
  end

  if tr1000 then
    add_submenu(
      "music.studio.tr1000",
      tr1000.label,
      "󰟴",
      tr1000,
      tr1000.entries or {},
      "music.studio.tr1000.header",
      siblings_of("music.studio.tr1000")
    )
  end

  if devices then
    add_submenu(
      "music.studio.devices",
      devices.label,
      "󰎈",
      devices,
      devices.entries or {},
      "music.studio.devices.header",
      siblings_of("music.studio.devices")
    )
  end

  if kits then
    add_submenu(
      "music.studio.kits",
      kits.label,
      "󰉋",
      kits,
      kits.entries or {},
      "music.studio.kits.header",
      siblings_of("music.studio.kits")
    )
  end

  return items, { submenu_parents = submenu_parents }
end

return music
