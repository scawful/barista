local menu = {}
local json = require("json")
local menu_renderer = require("menu_renderer")
local locator = require("tool_locator")
local profile_module = require("profile")
local ui = require("ui_builder")

local unpack = table.unpack or _G.unpack

local function load_menu_section(ctx, name)
  if not ctx.paths or not ctx.paths.menu_data then return nil end
  local path = string.format("%s/%s.json", ctx.paths.menu_data, name)
  local file = io.open(path, "r")
  if not file then return nil end
  local contents = file:read("*a")
  file:close()
  local ok, data = pcall(json.decode, contents)
  return ok and type(data) == "table" and data or nil
end

local function apply_menu_template(value, ctx)
  if type(value) ~= "string" then
    return value
  end
  local config_dir = (ctx.paths and ctx.paths.config_dir) or (os.getenv("BARISTA_CONFIG_DIR") or (os.getenv("HOME") .. "/.config/sketchybar"))
  local code_dir = (ctx.paths and ctx.paths.code_dir) or (os.getenv("BARISTA_CODE_DIR") or (os.getenv("HOME") .. "/src"))
  local expanded = value:gsub("%%CONFIG%%", config_dir)
  expanded = expanded:gsub("%%CODE%%", code_dir)
  return expanded
end

local function path_exists(path, want_dir)
  return locator.path_exists(path, want_dir)
end

local function open_terminal(command)
  if not command or command == "" then
    return ""
  end
  return string.format("osascript -e 'tell application \"Terminal\" to do script %q'", command)
end

local function shell_quote(value)
  return string.format("%q", tostring(value))
end

local function resolve_code_dir(ctx)
  return locator.resolve_code_dir(ctx)
end

local function resolve_path(ctx, candidates, want_dir)
  return locator.resolve_path(candidates, want_dir)
end

local function resolve_afs_root(ctx)
  return select(1, locator.resolve_afs_root(ctx))
end

local function resolve_afs_studio_root(ctx, afs_root)
  return select(1, locator.resolve_afs_studio_root(ctx, afs_root))
end

local function resolve_afs_apps_launcher(ctx)
  return locator.resolve_afs_apps_launcher(ctx)
end

local function resolve_afs_studio_launcher(ctx)
  return locator.resolve_afs_studio_launcher(ctx)
end

local function resolve_stemforge_app(ctx)
  return select(1, locator.resolve_stemforge_app(ctx))
end

local function resolve_stem_sampler_app(ctx)
  return select(1, locator.resolve_stem_sampler_app(ctx))
end

local function resolve_yaze_app(ctx)
  return select(1, locator.resolve_yaze_app(ctx))
end

local function resolve_yaze_launcher()
  return select(1, locator.resolve_yaze_launcher())
end

local function append_items(target, items)
  for _, item in ipairs(items or {}) do
    table.insert(target, item)
  end
end

local function menu_entry_from_data(ctx, entry, prefix)
  if type(entry) ~= "table" then
    return nil
  end
  local id = entry.id or entry.name or entry.label or entry.title or "item"
  local name = string.format("%s.%s", prefix, tostring(id):gsub("%s+", "_"))
  local label = entry.label or entry.title or tostring(id)
  local icon = entry.icon or ""
  local action = nil

  if entry.action == "help_center" then
    action = ctx.open_path(ctx.helpers.help_center)
  elseif entry.path_key and ctx.paths and ctx.paths[entry.path_key] then
    action = ctx.open_path(ctx.paths[entry.path_key])
  elseif entry.command then
    action = apply_menu_template(entry.command, ctx)
  end

  if not action or action == "" then
    return nil
  end

  return { type = "item", name = name, icon = icon, label = label, action = action }
end

local function focus_emacs_action(ctx)
  local check_cmd = "pgrep -x Emacs > /dev/null"
  local ok = os.execute(check_cmd)
  local emacs_running = ok == true or ok == 0
  if emacs_running then
    return ctx.call_script(ctx.scripts.yabai_control, "space-focus-app", "Emacs")
  else
    return "osascript -e 'display notification \"Emacs is not running\" with title \"Focus Emacs\"'"
  end
end

local function rom_hacking_items(ctx)
  if ctx.integration_flags and ctx.integration_flags.yaze == false then
    return {{ type = "item", name = "menu.rom.customize", icon = "󰈙", label = "Customize Workflow", action = ctx.open_path(ctx.paths.whichkey_plan) }}
  end
  if ctx.integrations and ctx.integrations.yaze then
    return ctx.integrations.yaze.create_menu_items(ctx)
  end
  local yaze_repo = select(1, locator.resolve_yaze_dir(ctx))
    or (resolve_code_dir(ctx) .. "/hobby/yaze")
  local repo_ok = path_exists(yaze_repo, true)
  local yaze_app = resolve_yaze_app(ctx)
  local yaze_launcher = resolve_yaze_launcher()
  local yaze_action = yaze_app and string.format("open %s", shell_quote(yaze_app))
    or (yaze_launcher and shell_quote(yaze_launcher) or nil)

  if not repo_ok and not yaze_action then
    return {{ type = "item", name = "menu.rom.missing", icon = "⚠️", label = "Yaze Repo Missing", action = ctx.open_path(ctx.paths.whichkey_plan) }}
  end

  local items = {}
  if yaze_action then
    table.insert(items, { type = "item", name = "menu.rom.launch", icon = "󰯙", label = "Launch Yaze", action = yaze_action })
  end
  if repo_ok then
    table.insert(items, { type = "item", name = "menu.rom.repo", icon = "󰋜", label = "Open Yaze Repo", action = ctx.open_path(yaze_repo) })
    table.insert(items, { type = "item", name = "menu.rom.doc", icon = "󰊕", label = "ROM Workflow Doc", action = ctx.open_path(ctx.paths.rom_doc) })
    table.insert(items, { type = "item", name = "menu.rom.focus_emacs", icon = "󰘔", label = "Focus Emacs Space", action = focus_emacs_action(ctx) })
  else
    table.insert(items, { type = "item", name = "menu.rom.repo_missing", icon = "⚠️", label = "Yaze Repo Missing", action = ctx.open_path(ctx.paths.whichkey_plan) })
  end
  return items
end

local function emacs_items(ctx)
  if ctx.integration_flags and ctx.integration_flags.emacs == false then
    return {{ type = "item", name = "menu.emacs.customize", icon = "󰈙", label = "Bring your own workflow", action = ctx.open_path(ctx.paths.whichkey_plan) }}
  end
  if ctx.integrations and ctx.integrations.emacs then return ctx.integrations.emacs.create_menu_items(ctx) end
  local code_dir = (ctx.paths and ctx.paths.code_dir) or (os.getenv("BARISTA_CODE_DIR") or (os.getenv("HOME") .. "/src"))
  return {
    { type = "item", name = "menu.emacs.launch", icon = "", label = "Launch Emacs", action = "open -a Emacs" },
    { type = "item", name = "menu.emacs.tasks", icon = "󰩹", label = "Task Board", action = ctx.open_path(code_dir .. "/folio/tasks/active.md") },
    { type = "item", name = "menu.emacs.focus", icon = "󰘔", label = "Focus Emacs Space", action = focus_emacs_action(ctx) },
  }
end

local function oracle_items(ctx)
  if ctx.integrations and ctx.integrations.oracle then return ctx.integrations.oracle.create_menu_items(ctx) end
  return {{ type = "item", name = "menu.oracle.missing", icon = "⚠️", label = "Integration Disabled" }}
end

local function halext_items(ctx)
  if ctx.integration_flags and ctx.integration_flags.halext == false then
    return {{ type = "item", name = "menu.halext.configure", icon = "", label = "Configure halext-org", action = ctx.call_script(ctx.scripts.halext_menu, "configure") }}
  end
  if ctx.integrations and ctx.integrations.halext then return ctx.integrations.halext.create_menu_items(ctx) end
  local halext_script = ctx.scripts.halext_menu or ""
  return {
    { type = "header", name = "menu.halext.header", label = "halext-org" },
    { type = "item", name = "menu.halext.tasks", icon = "", label = "View Tasks", action = ctx.call_script(halext_script, "open_tasks") },
    { type = "item", name = "menu.halext.suggestions", icon = "󰚩", label = "LLM Suggestions", action = ctx.call_script(halext_script, "open_suggestions") },
  }
end

local function help_items(ctx)
  local custom = load_menu_section(ctx, "menu_help")
  if custom then
    local items = {}
    for _, entry in ipairs(custom) do
      local item = menu_entry_from_data(ctx, entry, "menu.help")
      if item then
        table.insert(items, item)
      end
    end
    if #items > 0 then
      return items
    end
  end

  return {
    { type = "item", name = "menu.help.center", icon = "󰘥", label = "Open Help Center", action = ctx.open_path(ctx.helpers.help_center) },
    { type = "item", name = "menu.help.handoff", icon = "󰣖", label = "Open HANDOFF Notes", action = ctx.open_path(ctx.paths.handoff) },
  }
end

function menu.prepare(ctx)
  local ok, apple_menu_enhanced = pcall(require, "apple_menu_enhanced")
  if not ok or type(apple_menu_enhanced.prepare) ~= "function" then
    return nil
  end
  return {
    apple_menu = apple_menu_enhanced.prepare(ctx),
  }
end

-- === MAIN RENDER FUNCTION === --

function menu.render_all_menus(ctx)
  -- menus.apple.enabled=false drops the Apple chip. menu.prepare still runs:
  -- the agents widget reads its launchers from the prepared Apple menu.
  local apple_state = ctx.state and ctx.state.menus and ctx.state.menus.apple
  if type(apple_state) == "table" and apple_state.enabled == false then
    return { popup_parents = {}, submenu_parents = {}, submenu_ancestors = {} }
  end

  local function list_from_set(set)
    local items = {}
    for name, enabled in pairs(set or {}) do
      if enabled then
        table.insert(items, name)
      end
    end
    table.sort(items)
    return items
  end

  local metadata = {
    popup_parents = {},
    submenu_parents = {},
    submenu_ancestors = {},
  }

  local function remember(list_name, value)
    if type(value) ~= "string" or value == "" then
      return
    end
    metadata[list_name][value] = true
  end

  local function merge_metadata(extra)
    if type(extra) ~= "table" then
      return
    end
    for _, name in ipairs(extra.popup_parents or {}) do
      remember("popup_parents", name)
    end
    for _, name in ipairs(extra.submenu_parents or {}) do
      remember("submenu_parents", name)
    end
    for target, ancestors in pairs(extra.submenu_ancestors or {}) do
      if type(target) == "string" and target ~= "" and type(ancestors) == "table" then
        metadata.submenu_ancestors[target] = metadata.submenu_ancestors[target] or {}
        for _, ancestor in ipairs(ancestors) do
          if type(ancestor) == "string" and ancestor ~= "" and ancestor ~= target then
            metadata.submenu_ancestors[target][ancestor] = true
          end
        end
      end
    end
  end

  local function submenu_ancestor_lists()
    local result = {}
    for target, ancestors in pairs(metadata.submenu_ancestors) do
      result[target] = list_from_set(ancestors)
    end
    return result
  end

  local appearance = ctx.appearance or {}
  local popup_border_width = appearance.popup_border_width or 2
  local popup_corner_radius = appearance.popup_corner_radius or 4
  local popup_border_color = appearance.popup_border_color or ctx.theme.WHITE
  local popup_bg_color = appearance.popup_bg_color or ctx.theme.bar.bg
  local popup_padding = appearance.popup_padding or 8
  local HOME = os.getenv("HOME")
  local CONFIG_DIR = os.getenv("BARISTA_CONFIG_DIR") or (HOME .. "/.config/sketchybar")

  -- Use enhanced apple menu if available
  local ok, apple_menu_enhanced = pcall(require, "apple_menu_enhanced")
  if ok then
    -- Enhanced apple menu handles its own rendering
    local scripts_dir = (ctx.scripts and ctx.scripts.yabai_control and ctx.scripts.yabai_control:match("^(.+)/[^/]+$")) or (CONFIG_DIR .. "/scripts")

    local enhanced_meta = apple_menu_enhanced.setup({
      sbar = ctx.sbar,
      theme = ctx.theme,
      settings = ctx.settings,
      state = ctx.state,
      appearance = ctx.appearance,
      widget_height = ctx.widget_height,
      font_string = ctx.font_string,
      style_popup_row = ctx.style_popup_row,
      popup_stretch = ctx.popup_stretch,
      attach_hover = ctx.attach_hover,
      subscribe_mouse_exit = ctx.subscribe_popup_autoclose,
      icon_for = ctx.icon_for,
      call_script = ctx.call_script,
      open_path = ctx.open_path,
      env_prefix = ctx.env_prefix,
      hover_color = ctx.hover_color,
      hover_border_color = ctx.hover_border_color,
      hover_border_width = ctx.hover_border_width,
      hover_animation_curve = ctx.hover_animation_curve,
      hover_animation_duration = ctx.hover_animation_duration,
      widget_corner_radius = ctx.widget_corner_radius,
      paths = ctx.paths,
      helpers = ctx.helpers,
      integrations = ctx.integrations,
      integration_flags = ctx.integration_flags,
      menu_action = ctx.scripts and ctx.scripts.menu_action or nil,
      scripts_dir = scripts_dir,
      config_dir = CONFIG_DIR,
      associated_displays = ctx.associated_displays,
      yabai_control_script = ctx.scripts.yabai_control,
      popup_toggle_action = ctx.popup_toggle_action,
      popup_toggle_script = ctx.popup_toggle_script,
      popup_anchor_script = ctx.popup_anchor_script,
      SKETCHYBAR_BIN = ctx.SKETCHYBAR_BIN,
      sketchybar_bin = ctx.sketchybar_bin,
      apple_menu_prepared = ctx.prepared_menus and ctx.prepared_menus.apple_menu or nil,
    })
    merge_metadata(enhanced_meta)
    return {
      popup_parents = list_from_set(metadata.popup_parents),
      submenu_parents = list_from_set(metadata.submenu_parents),
      submenu_ancestors = submenu_ancestor_lists(),
    }
  end

  -- Fallback to standard menu rendering
  local renderer = menu_renderer.create(ctx)
  local render_menu_items = renderer.render
  local sbar = ctx.sbar
  local theme = ctx.theme
  local widget_height = ctx.widget_height
  local associated_displays = ctx.associated_displays or "all"
  
  -- 1. System Menu (Apple Icon)
  local apple_menu_click = "sketchybar -m --set $NAME popup.drawing=toggle"
  if type(ctx.popup_toggle_action) == "function" then
    apple_menu_click = ctx.popup_toggle_action()
  end
  local apple_menu_script = ui.anchor_script(ctx.popup_anchor_script, ctx, {
    height = widget_height,
    padding_left = 4,
    padding_right = 4,
  })
  local apple_menu_background = ui.anchor_chip_style(ctx, {
    height = widget_height,
    padding_left = 4,
    padding_right = 4,
  })

  sbar.add("item", "apple_menu", {
    position = "left",
    icon = ctx.icon_for and ctx.icon_for("apple", "") or "",
    label = { drawing = false },
    associated_display = associated_displays,
    associated_space = "all",
    background = apple_menu_background,
    click_script = apple_menu_click,
    script = apple_menu_script,
    updates = "on",
    popup = {
      background = {
        border_width = popup_border_width,
        corner_radius = popup_corner_radius,
        border_color = popup_border_color,
        color = popup_bg_color,
        padding_left = popup_padding,
        padding_right = popup_padding,
      }
    }
  })
  ctx.subscribe_popup_autoclose("apple_menu")
  remember("popup_parents", "apple_menu")
  
  local apple_menu_items = {}

  local afs_root = resolve_afs_root(ctx)
  local studio_root = resolve_afs_studio_root(ctx, afs_root)
  local afs_apps_launcher, afs_apps_launcher_ok = resolve_afs_apps_launcher(ctx)
  local afs_studio_launcher, afs_studio_launcher_ok = resolve_afs_studio_launcher(ctx)
  local stemforge_app = resolve_stemforge_app(ctx)
  local stem_sampler_app = resolve_stem_sampler_app(ctx)
  local yaze_app = resolve_yaze_app(ctx)
  local yaze_launcher = resolve_yaze_launcher()

  if afs_root then
    local afs_tui = string.format("cd %s && python3 -m tui.app", shell_quote(afs_root))
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.afs.browser",
      icon = "󰈙",
      label = "AFS Browser",
      action = open_terminal(afs_tui),
    })
  end

  if studio_root or afs_apps_launcher_ok or afs_studio_launcher_ok then
    local studio_bin, studio_bin_ok = locator.resolve_afs_studio_binary(studio_root)
    local studio_action
    if afs_apps_launcher_ok and afs_apps_launcher then
      studio_action = string.format("%s launch afs_studio", shell_quote(afs_apps_launcher))
    elseif studio_bin_ok and studio_bin then
      if studio_bin:match("%.app/?$") then
        studio_action = string.format("open %s", shell_quote(studio_bin))
      else
        studio_action = shell_quote(studio_bin)
      end
    elseif afs_studio_launcher_ok and afs_studio_launcher then
      studio_action = shell_quote(afs_studio_launcher)
    end
    if studio_action and studio_action ~= "" then
      table.insert(apple_menu_items, {
        type = "item",
        name = "menu.tools.afs.studio",
        icon = "󰆍",
        label = "AFS Studio",
        action = studio_action,
      })
    end

    local labeler_bin, labeler_bin_ok = locator.resolve_afs_labeler_binary(studio_root, ctx)
    local labeler_csv = os.getenv("AFS_LABELER_CSV")
    if labeler_bin_ok and labeler_bin then
      local labeler_cmd
      if labeler_bin:match("%.app/?$") then
        labeler_cmd = string.format("open %s", shell_quote(labeler_bin))
      else
        labeler_cmd = shell_quote(labeler_bin)
      end
      if labeler_csv and labeler_csv ~= "" then
        labeler_cmd = labeler_cmd .. " --csv " .. shell_quote(labeler_csv)
      end
      table.insert(apple_menu_items, {
        type = "item",
        name = "menu.tools.afs.labeler",
        icon = "󰓹",
        label = "AFS Labeler",
        action = labeler_cmd,
      })
    end
  end

  if stemforge_app then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.stemforge",
      icon = "󰎈",
      label = "StemForge",
      action = string.format("open %s", shell_quote(stemforge_app)),
    })
  end

  if stem_sampler_app then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.stem_sampler",
      icon = "󰎈",
      label = "StemSampler",
      action = string.format("open %s", shell_quote(stem_sampler_app)),
    })
  end

  if yaze_launcher or yaze_app then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.yaze",
      icon = "󰯙",
      label = "Yaze",
      action = yaze_app and string.format("open %s", shell_quote(yaze_app))
        or shell_quote(yaze_launcher),
    })
  end

  local help_center = ctx.helpers and ctx.helpers.help_center or nil
  if help_center and path_exists(help_center, false) then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.help_center",
      icon = "󰘥",
      label = "Help Center",
      action = ctx.open_path(help_center),
    })
  end

  local icon_browser = (ctx.paths and ctx.paths.config_dir) and (ctx.paths.config_dir .. "/docs/features/ICON_REFERENCE.md") or nil
  if icon_browser and path_exists(icon_browser, false) then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.icon_browser",
      icon = "󰈙",
      label = "Icon Browser",
      action = ctx.open_path(icon_browser),
    })
  end

  if profile_module.personal_apple_item_enabled(ctx.state, "crate") then
    local crate_app = (type(ctx.paths) == "table" and ctx.paths.crate_app)
      or ((os.getenv("HOME") or "") .. "/Applications/Crate.app")
    if path_exists(crate_app, true) then
      table.insert(apple_menu_items, {
        type = "item",
        name = "menu.tools.crate",
        icon = "󰉋",
        label = "Crate",
        action = string.format("open -a %q", crate_app),
      })
    end
  end
  if profile_module.personal_apple_item_enabled(ctx.state, "prism") then
    local prism_app = (type(ctx.paths) == "table" and ctx.paths.prism_app)
      or ((os.getenv("HOME") or "") .. "/Applications/Prism.app")
    if path_exists(prism_app, true) then
      table.insert(apple_menu_items, {
        type = "item",
        name = "menu.tools.prism",
        icon = "󰋩",
        label = "Prism",
        action = string.format("open -a %q", prism_app),
      })
    end
  end
  if profile_module.personal_apple_item_enabled(ctx.state, "barista_files") then
    table.insert(apple_menu_items, {
      type = "item",
      name = "menu.tools.barista.files",
      icon = "󰉋",
      label = "Barista Files",
      action = ctx.call_script(CONFIG_DIR .. "/scripts/barista_agent.sh", "files"),
      shortcut = "⌘⌥E",
    })
  end
  if profile_module.personal_apple_item_enabled(ctx.state, "kino") then
    local kino_app = (type(ctx.paths) == "table" and ctx.paths.kino_app)
      or ((os.getenv("HOME") or "") .. "/Applications/Kino.app")
    if path_exists(kino_app, true) then
      table.insert(apple_menu_items, {
        type = "item",
        name = "menu.tools.kino",
        icon = "󰿎",
        label = "Kino",
        action = string.format("open -a %q", kino_app),
      })
    end
  end
  table.insert(apple_menu_items, {
    type = "item",
    name = "menu.tools.barista.hub",
    icon = "󰚩",
    label = "Agent Hub",
    action = ctx.call_script(CONFIG_DIR .. "/scripts/barista_agent.sh", "hub"),
  })
  table.insert(apple_menu_items, {
    type = "item",
    name = "menu.tools.barista.chat",
    icon = "󰭹",
    label = "Agent Chat",
    action = ctx.call_script(CONFIG_DIR .. "/scripts/barista_agent.sh", "chat"),
  })
  table.insert(apple_menu_items, {
    type = "item",
    name = "menu.tools.barista.config",
    icon = "󰒓",
    label = "Barista",
    action = ctx.call_script(ctx.paths.apple_launcher, "--tab", "home"),
    shortcut = "⌘⌥P",
  })
  table.insert(apple_menu_items, {
    type = "item",
    name = "menu.tools.barista.reload",
    icon = "󰑐",
    label = "Reload",
    action = ctx.call_script(CONFIG_DIR .. "/plugins/reload_sketchybar.sh"),
    shortcut = "⌘⌥R",
  })

  render_menu_items("apple_menu", apple_menu_items)
  merge_metadata(renderer.get_metadata and renderer.get_metadata() or nil)
  return {
    popup_parents = list_from_set(metadata.popup_parents),
    submenu_parents = list_from_set(metadata.submenu_parents),
    submenu_ancestors = submenu_ancestor_lists(),
  }
end

menu.rom_hacking_items = rom_hacking_items
menu.emacs_items = emacs_items
menu.oracle_items = oracle_items
menu.halext_items = halext_items
menu.help_items = help_items
menu.app_tool_items = function() return {} end
menu.dev_tool_items = function() return {} end
menu.launch_agent_items = function() return {} end
menu.debug_tool_items = function() return {} end

return menu
