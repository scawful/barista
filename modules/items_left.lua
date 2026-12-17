-- Left-side bar items: front_app (and popup), control_center (optional), spaces refresh.

local interface_extensions = require("interface_extensions")
local ui = require("ui_builder")
local shell_quote = require("shell_utils").shell_quote

local function get_layout(ctx)
  local current_time_ms = ctx.current_time_ms or function()
    return math.floor(os.clock() * 1000)
  end
  local factory = ctx.widget_factory
  local settings = ctx.settings
  local theme = ctx.theme
  local font_string = ctx.font_string
  local PLUGIN_DIR = ctx.PLUGIN_DIR
  local widget_corner_radius = ctx.widget_corner_radius
  local widget_height = ctx.widget_height
  local popup_background = ctx.popup_background
  local hover_script_cmd = ctx.hover_script_cmd
  local popup_toggle_action = ctx.popup_toggle_action
  local POST_CONFIG_DELAY = ctx.POST_CONFIG_DELAY
  local SPACE_POST_CONFIG_DELAY = ctx.SPACE_POST_CONFIG_DELAY or POST_CONFIG_DELAY
  local SKETCHYBAR_BIN = ctx.SKETCHYBAR_BIN
  local associated_displays = ctx.associated_displays
  local associated_spaces = type(ctx.associated_spaces) == "string" and ctx.associated_spaces:match("%S")
    and ctx.associated_spaces
    or "1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16"
  local optional_wide_only = ctx.optional_wide_only == true
  local wide_displays = type(ctx.wide_displays) == "string" and ctx.wide_displays or ""
  local hide_anchor_labels = ctx.hide_anchor_labels == true
  local FRONT_APP_ACTION_SCRIPT = ctx.FRONT_APP_ACTION_SCRIPT

  local function optional_display_target()
    if optional_wide_only and wide_displays:match("%S") then
      return wide_displays, false, associated_spaces
    end
    return associated_displays, nil, "all"
  end

  local function suppress_label(props)
    if type(props) ~= "table" then
      return props
    end
    if type(props.label) == "table" then
      props.label.drawing = false
      props.label.string = ""
    else
      props["label.drawing"] = false
    end
    return props
  end
  local YABAI_CONTROL_SCRIPT = ctx.YABAI_CONTROL_SCRIPT
  local call_script = ctx.call_script
  local CONFIG_DIR = ctx.CONFIG_DIR
  local control_center_module = ctx.control_center_module
  local oracle_module = ctx.integrations and ctx.integrations.oracle or nil
  local music_module = ctx.integrations and ctx.integrations.music or nil
  local state = ctx.state
  local WINDOW_MANAGER_MODE = ctx.WINDOW_MANAGER_MODE
  local function tc(k, d) return theme[k] or theme[d or "WHITE"] or theme.WHITE end

  local layout = {}
  local metrics = {
    front_app_ms = 0,
    triforce_ms = 0,
    music_ms = 0,
    spaces_ms = 0,
    control_center_ms = 0,
    group_ms = 0,
  }
  local triforce_present = false
  local triforce_name = "triforce"
  local music_present = false
  local music_name = "music_studio"
  local control_center_item_name = nil
  local yabai_ready = type(ctx.yabai_available) == "function" and ctx.yabai_available()
  local window_manager_enabled = WINDOW_MANAGER_MODE ~= "disabled"
  local yabai_controls_enabled = window_manager_enabled and yabai_ready
    and YABAI_CONTROL_SCRIPT and YABAI_CONTROL_SCRIPT ~= ""
  local oracle_menu_model = nil
  local music_menu_model = nil
  local submenu_parents = {}
  local control_center_status = nil
  local font_small = font_string(settings.font.text, settings.font.style_map["Semibold"], settings.font.sizes.small)
  local font_bold = font_string(settings.font.text, settings.font.style_map["Bold"], settings.font.sizes.small)
  local code_dir = ctx.CODE_DIR or (ctx.paths and ctx.paths.code_dir) or (os.getenv("BARISTA_CODE_DIR") or ((os.getenv("HOME") or "") .. "/src"))

  local function anchor_chip(overrides)
    overrides = overrides or {}
    overrides.height = overrides.height or widget_height
    return ui.anchor_chip_style(ctx, overrides)
  end
  -- Widgets inside left_group; control_center, front_app and shortcut_mode
  -- keep their own chip.
  local function grouped_chip()
    return anchor_chip({ grouped = true })
  end

  local function anchor_script(script, overrides)
    return ui.anchor_script(script, ctx, overrides)
  end

  local function path_exists(path)
    if not path or path == "" then
      return false
    end
    local file = io.open(path, "r")
    if not file then
      return false
    end
    file:close()
    return true
  end

  local function desk_replacement_items(surface)
    local rows = {
      {
        id = "mission_control",
        label = "Mission Control",
        icon = "󰍹",
        icon_color = tc("SKY"),
        action = "open -a " .. string.format("%q", "Mission Control"),
        order = 10,
      },
      {
        id = "extension_guide",
        label = "Extension Guide",
        icon = "󰘥",
        icon_color = tc("TEAL"),
        action = "open " .. string.format("%q", CONFIG_DIR .. "/docs/guides/INTERFACE_EXTENSIONS.md"),
        order = 30,
      },
    }
    -- control_center always carries its own Barista row.
    if surface ~= "control_center" then
      table.insert(rows, {
        id = "barista_settings",
        label = "Barista Settings",
        icon = "󰒓",
        icon_color = tc("SAPPHIRE"),
        action = ctx.call_script and ctx.call_script(CONFIG_DIR .. "/bin/open_control_panel.sh", "--tab", "home") or "",
        order = 20,
      })
    end
    if surface == "front_app" and path_exists(CONFIG_DIR .. "/scripts/open_keyboard_overlay.sh") then
      table.insert(rows, {
        id = "keyboard_overlay",
        label = "Keyboard Overlay",
        icon = "󰌌",
        icon_color = tc("MAUVE", "LAVENDER"),
        action = ctx.call_script and ctx.call_script(CONFIG_DIR .. "/scripts/open_keyboard_overlay.sh") or "",
        order = 25,
      })
    end
    return rows
  end

  local function extension_rows(surface)
    local rows = desk_replacement_items(surface)
    for _, item in ipairs(interface_extensions.for_surface(CONFIG_DIR, code_dir, state, surface)) do
      table.insert(rows, item)
    end
    table.sort(rows, function(a, b)
      if (a.order or 0) == (b.order or 0) then
        return tostring(a.label or a.id) < tostring(b.label or b.id)
      end
      return (a.order or 0) < (b.order or 0)
    end)
    return rows
  end

  local front_app_extension_items = extension_rows("front_app")
  local control_center_extension_items = extension_rows("control_center")

  -- Front App indicator
  local front_app_start_ms = current_time_ms()
  -- Merged: the focused space chip already shows the front app's icon, so
  -- front_app draws nothing and only owns the popup. scripts/space_action.sh
  -- opens it under the active space chip when that chip is clicked.
  local front_app_merged = not (state and state.spaces and state.spaces.merge_front_app == false)
  local front_app_script = string.format(
    "BARISTA_FRONT_APP_ACTION_ROWS=%s BARISTA_FRONT_APP_CHIP=%s %s",
    yabai_controls_enabled and "1" or "0",
    front_app_merged and "0" or "1",
    anchor_script(PLUGIN_DIR .. "/front_app.sh")
  )
  local front_app_refresh_prefix = ctx.lua_only and "/usr/bin/env BARISTA_LUA_ONLY=1 " or ""
  local front_app_more_name = "front_app.more"
  local front_app_children = { front_app_more_name, "front_app.move", "front_app.defaults" }
  local front_app_popup_refresh = string.format(
    "%sSENDER=popup_refresh NAME=front_app CONFIG_DIR=%q %s",
    front_app_refresh_prefix,
    CONFIG_DIR,
    front_app_script
  )
  local front_app_icon = { drawing = true, string = "󰣆", padding_left = 8, padding_right = 8, color = theme.TEXT or theme.WHITE }
  local front_app_background = anchor_chip()
  if front_app_merged then
    front_app_icon = { drawing = false, padding_left = 0, padding_right = 0 }
    front_app_background = { drawing = false }
  end
  ui.anchor(layout, {
    ctx = ctx,
    name = "front_app",
    hover = not front_app_merged,
    props = {
    position = "left",
    padding_left = front_app_merged and 0 or nil,
    padding_right = front_app_merged and 0 or nil,
    icon = front_app_icon,
    label = { drawing = false },
    script = front_app_script,
    click_script = ui.toggle_then_refresh_async("front_app", front_app_popup_refresh, {
      sketchybar_bin = SKETCHYBAR_BIN,
      popup_manager_script = ctx.popup_manager_script,
      popup_topology_token = ctx.popup_topology_token,
      close_popups = yabai_controls_enabled and front_app_children or nil,
    }),
    background = front_app_background,
    popup = {
      align = "left",
      background = popup_background()
    }
    },
    events = { "front_app_switched" },
    associated_display = associated_displays,
    associated_space = "all",
  })
  table.insert(layout, factory.create_item("front_app_divider", {
    position = "left",
    -- Draws nothing: plugins/simple_spaces.sh places the spaces after this
    -- item, and the gap to them matches the gaps between widget chips.
    icon = { drawing = false },
    label = { drawing = false },
    padding_left = 0,
    padding_right = 0,
    associated_display = associated_displays,
    associated_space = "all",
    background = { drawing = false },
    updates = false,
  }))
  table.insert(layout, factory.create_item("shortcut_mode", {
    position = "left",
    drawing = false,
    icon = { drawing = false },
    label = {
      drawing = true,
      string = "",
      color = tc("RED"),
      padding_left = 8,
      padding_right = 8,
    },
    ["label.font"] = font_bold,
    associated_display = associated_displays,
    associated_space = "all",
    background = anchor_chip(),
    updates = false,
  }))

  if oracle_module and type(oracle_module.create_triforce_widget) == "function" then
    local triforce_start_ms = current_time_ms()
    if type(oracle_module.build_menu_model) == "function" then
      oracle_menu_model = oracle_module.build_menu_model(ctx, {
        extension_items = interface_extensions.for_surface(CONFIG_DIR, code_dir, state, "triforce"),
      })
    end
    local triforce_widget = oracle_module.create_triforce_widget({
      ctx = ctx,
      model = oracle_menu_model,
      position = "left",
      popup_toggle_script = popup_toggle_action("triforce"),
      popup_background = popup_background(),
      background = grouped_chip(),
      icon_font = { family = settings.font.icon, size = settings.font.sizes.icon },
    })

    if triforce_widget then
      triforce_name = triforce_widget.name or "triforce"
      triforce_widget.name = nil
      triforce_widget.script = anchor_script(triforce_widget.script)
      if hide_anchor_labels then
        suppress_label(triforce_widget)
      end
      ui.anchor(layout, {
        ctx = ctx,
        name = triforce_name,
        props = triforce_widget,
        hover = false,
        events = { "system_woke" },
        associated_display = associated_displays,
        associated_space = "all",
      })
      if triforce_widget.script and triforce_widget.script ~= "" then
        table.insert(layout, {
          action = "exec",
          cmd = string.format("sleep %.1f; NAME=%s %s", POST_CONFIG_DELAY, triforce_name, triforce_widget.script),
        })
      end
      if type(oracle_module.create_triforce_popup_items) == "function" then
        local popup_ctx = ctx
        if oracle_menu_model then
          popup_ctx = setmetatable({ oracle_menu_model = oracle_menu_model }, { __index = ctx })
        end
        local triforce_popup_items = oracle_module.create_triforce_popup_items(popup_ctx)
        local triforce_popup_names = {}
        for _, popup_item in ipairs(triforce_popup_items or {}) do
          if popup_item.name and popup_item.name ~= "" then
            table.insert(triforce_popup_names, popup_item.name)
          end
        end
        table.insert(layout, {
          action = "call",
          fn = function()
            if not ctx.sbar or type(ctx.sbar.remove) ~= "function" then
              return
            end
            for _, popup_name in ipairs(triforce_popup_names) do
              pcall(function()
                ctx.sbar.remove(popup_name)
              end)
            end
          end,
        })
        for _, popup_item in ipairs(triforce_popup_items or {}) do
          local item_name = popup_item.name
          popup_item.name = nil
          local should_hover = popup_item.hover == true
          popup_item.hover = nil
          if should_hover and not popup_item.script then
            popup_item.script = hover_script_cmd
          end
          table.insert(layout, { type = "item", name = item_name, props = popup_item, attach_hover = should_hover })
        end
      end

      triforce_present = true
    end
    metrics.triforce_ms = current_time_ms() - triforce_start_ms
  end

  if music_module and type(music_module.create_widget) == "function" then
    local music_start_ms = current_time_ms()
    if type(music_module.build_menu_model) == "function" then
      music_menu_model = music_module.build_menu_model(ctx)
      if music_menu_model and music_menu_model.ui and music_menu_model.ui.item_name then
        music_name = music_menu_model.ui.item_name
      end
    end
    local music_popup_items = {}
    local music_popup_metadata = {}
    if type(music_module.create_popup_items) == "function" then
      local popup_ctx = ctx
      if music_menu_model then
        popup_ctx = setmetatable({ music_menu_model = music_menu_model }, { __index = ctx })
      end
      music_popup_items, music_popup_metadata = music_module.create_popup_items(popup_ctx)
      for _, submenu_name in ipairs((music_popup_metadata and music_popup_metadata.submenu_parents) or {}) do
        table.insert(submenu_parents, submenu_name)
      end
    end
    local music_toggle_script = popup_toggle_action(music_name)
    if music_popup_metadata and #(music_popup_metadata.submenu_parents or {}) > 0 then
      music_toggle_script = ui.toggle_after_closing(music_name, music_popup_metadata.submenu_parents, {
        sketchybar_bin = SKETCHYBAR_BIN,
        popup_manager_script = ctx.popup_manager_script,
        popup_topology_token = ctx.popup_topology_token,
      })
    end
    local music_widget = music_module.create_widget({
      ctx = ctx,
      model = music_menu_model,
      position = "left",
      popup_toggle_script = music_toggle_script,
      popup_background = popup_background(),
      background = grouped_chip(),
      icon_font = { family = settings.font.icon, size = settings.font.sizes.icon },
    })

    if music_widget then
      music_name = music_widget.name or music_name
      music_widget.name = nil
      music_widget.script = anchor_script(music_widget.script)
      local music_display, music_ignore, music_spaces = optional_display_target()
      if music_ignore == false then
        music_widget.ignore_association = false
        music_widget.associated_display = music_display
        music_widget.associated_space = music_spaces
      end
      ui.anchor(layout, {
        ctx = ctx,
        name = music_name,
        props = music_widget,
        events = {},
        associated_display = music_display,
        associated_space = music_spaces or "all",
        ignore_association = music_ignore,
      })
      if #music_popup_items > 0 then
        local music_popup_names = {}
        for _, popup_item in ipairs(music_popup_items) do
          if popup_item.name and popup_item.name ~= "" then
            table.insert(music_popup_names, popup_item.name)
          end
        end
        table.insert(layout, {
          action = "call",
          fn = function()
            if not ctx.sbar or type(ctx.sbar.remove) ~= "function" then
              return
            end
            for _, popup_name in ipairs(music_popup_names) do
              pcall(function()
                ctx.sbar.remove(popup_name)
              end)
            end
          end,
        })
        for _, popup_item in ipairs(music_popup_items) do
          local item_name = popup_item.name
          popup_item.name = nil
          local should_hover = popup_item.hover == true
          popup_item.hover = nil
          if should_hover and not popup_item.script then
            popup_item.script = hover_script_cmd
          end
          table.insert(layout, { type = "item", name = item_name, props = popup_item, attach_hover = should_hover })
        end
      end

      music_present = true
    end
    metrics.music_ms = current_time_ms() - music_start_ms
  end

  -- Front App Popup Items
  local front_app_style = ui.popup_style(ctx)

  local function add_front_popup_item(item)
    if type(item) ~= "table" then
      return
    end
    local item_name = item.name
    if not item_name or item_name == "" then
      return
    end
    item.name = nil
    local should_hover = item.hover == true
    item.hover = nil
    if should_hover and not item.script then
      item.script = hover_script_cmd
    end
    table.insert(layout, { type = "item", name = item_name, props = item, attach_hover = should_hover })
  end

  local function close_front_app_after(command, child_popup)
    if child_popup and child_popup ~= "" then
      return ui.close_after_all({ child_popup, "front_app" }, command, {
        sketchybar_bin = SKETCHYBAR_BIN,
      })
    end
    return ui.close_after("front_app", command, { sketchybar_bin = SKETCHYBAR_BIN })
  end

  local function add_front_header(name, label, color, parent)
    local items = {}
    ui.header(items, parent or "front_app", name, label, {
      style = front_app_style,
      color = color,
      font = font_bold,
    })
    add_front_popup_item(items[1])
  end

  local function add_front_separator(name, parent)
    local items = {}
    ui.separator(items, parent or "front_app", name, {
      style = front_app_style,
      font = font_small,
      color = "0x40cdd6f4",
    })
    add_front_popup_item(items[1])
  end

  local function add_front_row(name, entry, parent)
    entry = entry or {}
    parent = parent or "front_app"
    local action = entry.action
    local click_script = entry.click_script
    -- Window and app actions become actionable only when the renderer binds a
    -- fresh app/window snapshot. Never ship a focus-relative first-paint action.
    if yabai_controls_enabled and action and action ~= "" then
      click_script = ""
      action = nil
    end
    if parent ~= "front_app" and not click_script and action and action ~= "" then
      click_script = close_front_app_after(action, parent)
      action = nil
    end
    local items = {}
    ui.row(items, parent, name, {
      style = front_app_style,
      icon = { string = entry.icon or "", color = entry.icon_color },
      label = entry.label or "",
      action = action,
      click_script = click_script,
      font = font_small,
      label_color = entry.label_color,
      hover = entry.hover,
      sketchybar_bin = SKETCHYBAR_BIN,
      props = entry.props,
    })
    add_front_popup_item(items[1])
  end

  local function add_front_submenu(name, label, icon, color)
    local items = {}
    ui.submenu(items, "front_app", name, {
      style = front_app_style,
      icon = { string = icon, color = color },
      label = label,
      font = font_small,
      label_color = front_app_style.label_color,
      sketchybar_bin = SKETCHYBAR_BIN,
      popup_manager_script = ctx.popup_manager_script,
      popup_topology_token = ctx.popup_topology_token,
    })
    add_front_popup_item(items[1])
    table.insert(submenu_parents, name)
  end

  local function add_front_app_extension_rows(rows)
    if type(rows) ~= "table" or #rows == 0 then
      return
    end
    add_front_separator("front_app.extensions.sep")
    add_front_header("front_app.extensions.header", "Desk", tc("TEAL"))
    for _, row in ipairs(rows) do
      if row.action and row.action ~= "" then
        add_front_row("front_app.extension." .. row.id, {
          icon = row.icon or "󰐕",
          icon_color = row.icon_color or tc("TEAL"),
          label = row.label or row.id,
          click_script = close_front_app_after(row.action),
          label_color = row.label_color,
        })
      end
    end
  end

  add_front_header("front_app.header", "App Controls", tc("SAPPHIRE"))
  add_front_row("front_app.state", {
    icon = "󰆾",
    icon_color = tc("TEAL"),
    label = "Reading window state…",
    label_color = tc("SUBTEXT1", "WHITE"),
    hover = false,
  })
  add_front_row("front_app.location", {
    icon = "󰍹",
    icon_color = tc("SKY"),
    label = "Space ? · Display ?",
    label_color = tc("SUBTEXT1", "WHITE"),
    hover = false,
  })
  if yabai_controls_enabled then
    add_front_row("front_app.feedback", {
      label = "", hover = false, label_color = tc("RED"),
      props = { drawing = false },
    })
  end
  local front_app_more_actions = {}
  local app_actions = {
    { name = "front_app.new_window", icon = "󰏌", icon_color = tc("GREEN"), label = "New Window", action = call_script(FRONT_APP_ACTION_SCRIPT, "new-window") },
    { name = "front_app.hide", icon = "󰘔", icon_color = tc("PEACH"), label = "Hide App", action = call_script(FRONT_APP_ACTION_SCRIPT, "hide"), shortcut = "⌘H", more = true },
    { name = "front_app.quit", icon = "󰅘", icon_color = tc("RED"), label = "Quit App", action = call_script(FRONT_APP_ACTION_SCRIPT, "quit"), shortcut = "⌘Q", more = true },
    { name = "front_app.force_quit", icon = "󰜏", icon_color = tc("MAROON", "RED"), label = "Force Quit", action = call_script(FRONT_APP_ACTION_SCRIPT, "force-quit"), more = true },
  }
  for _, entry in ipairs(app_actions) do
    if entry.more and yabai_controls_enabled then
      table.insert(front_app_more_actions, entry)
    else
      add_front_row(entry.name, entry)
    end
  end

  if yabai_controls_enabled then
    local window_actions = {
      { name = "front_app.window.float", icon = "󰒄", icon_color = tc("SAPPHIRE"), label = "Float Window", action = call_script(YABAI_CONTROL_SCRIPT, "window-toggle-float") },
      { name = "front_app.window.adopt_space_mode", icon = "󰆾", icon_color = tc("TEAL"), label = "Match This Space", action = call_script(YABAI_CONTROL_SCRIPT, "window-adopt-space-mode"), more = true },
      { name = "front_app.window.fullscreen", icon = "󰊓", icon_color = tc("GREEN"), label = "Enter Fullscreen", action = call_script(YABAI_CONTROL_SCRIPT, "window-toggle-fullscreen") },
      { name = "front_app.window.sticky", icon = "󰐊", icon_color = tc("YELLOW"), label = "All spaces: Off", action = call_script(YABAI_CONTROL_SCRIPT, "window-toggle-sticky") },
      { name = "front_app.window.topmost", icon = "󰁜", icon_color = tc("MAUVE", "LAVENDER"), label = "Always on top: Off", action = call_script(YABAI_CONTROL_SCRIPT, "window-toggle-topmost") },
      { name = "front_app.window.center", icon = "󰘞", icon_color = tc("BLUE"), label = "Center Window", action = call_script(YABAI_CONTROL_SCRIPT, "window-center"), more = true },
    }
    for _, entry in ipairs(window_actions) do
      if entry.more then
        table.insert(front_app_more_actions, entry)
      else
        add_front_row(entry.name, entry)
      end
    end

    add_front_submenu("front_app.move", "Move This Window", "󰍹", tc("SKY"))
    add_front_submenu("front_app.defaults", "App Defaults", "󰒓", tc("PEACH"))
    add_front_header("front_app.defaults.header", "App Defaults", tc("PEACH"), "front_app.defaults")
    add_front_row("front_app.defaults.scope", {
      label = "New windows · This window stays as it is", hover = false,
      label_color = tc("SUBTEXT1", "WHITE"),
    }, "front_app.defaults")
    add_front_row("front_app.defaults.status", {
      label = "Reading saved default…", hover = false,
      label_color = tc("SUBTEXT1", "WHITE"),
    }, "front_app.defaults")
    for _, row in ipairs({
      { id = "float", label = "Float New Windows" },
      { id = "tile", label = "Tile in Managed Spaces" },
      { id = "unset", label = "Remove Barista Default" },
    }) do
      add_front_row("front_app.default." .. row.id, {
        label = row.label, icon = "○", icon_color = tc("PEACH"), click_script = "",
      }, "front_app.defaults")
    end
    -- Where every window of the app stacks; front_app.sh marks the saved level.
    add_front_header("front_app.levels.header", "Window Level", tc("MAUVE", "LAVENDER"), "front_app.defaults")
    for _, row in ipairs({
      { id = "normal", label = "Normal · Focus Decides" },
      { id = "raised", label = "Raised · Above Normal Windows" },
      { id = "top", label = "Always on Top" },
      { id = "unset", label = "Use Yabai Rules" },
    }) do
      add_front_row("front_app.level." .. row.id, {
        label = row.label, icon = "○", icon_color = tc("MAUVE", "LAVENDER"), click_script = "",
      }, "front_app.defaults")
    end

    add_front_submenu(front_app_more_name, "More Actions", "󰘞", tc("YELLOW"))
    add_front_header("front_app.more_header", "This Window", tc("YELLOW"), front_app_more_name)

    for _, entry in ipairs(front_app_more_actions) do
      if entry.name:match("^front_app%.window%.") then
        add_front_row(entry.name, entry, front_app_more_name)
      end
    end

    local preset_actions = {
      { name = "front_app.preset.utility", icon = "󰉼", icon_color = tc("SAPPHIRE"), label = "Float + Center", action = call_script(YABAI_CONTROL_SCRIPT, "window-preset-utility") },
      { name = "front_app.preset.focus", icon = "󰓅", icon_color = tc("GREEN"), label = "Match Space + Balance", action = call_script(YABAI_CONTROL_SCRIPT, "window-preset-focus") },
      { name = "front_app.preset.presentation", icon = "󰊓", icon_color = tc("PEACH"), label = "Fill Screen", action = call_script(YABAI_CONTROL_SCRIPT, "window-preset-presentation") },
      { name = "front_app.preset.tile_here", icon = "󰆾", icon_color = tc("TEAL"), label = "Exit Fullscreen + Match Space", action = call_script(YABAI_CONTROL_SCRIPT, "window-preset-tile-here") },
    }
    for _, entry in ipairs(preset_actions) do
      add_front_row(entry.name, entry, front_app_more_name)
    end

    add_front_header("front_app.app_header", "This App", tc("PEACH"), front_app_more_name)
    for _, entry in ipairs(front_app_more_actions) do
      if not entry.name:match("^front_app%.window%.") then
        add_front_row(entry.name, entry, front_app_more_name)
      end
    end

    add_front_header("front_app.move_header", "Move This Window", tc("MAUVE", "LAVENDER"), "front_app.move")

    local move_actions = {
      { name = "front_app.move.float_space", icon = "󰒄", icon_color = tc("TEAL"), label = "Send to Float Space", action = call_script(YABAI_CONTROL_SCRIPT, "window-space-float") },
      { name = "front_app.move.display_prev", icon = "󰍺", icon_color = tc("SKY"), label = "Move to Prev Display", action = call_script(YABAI_CONTROL_SCRIPT, "window-display-prev") },
      { name = "front_app.move.display_next", icon = "󰍹", icon_color = tc("SKY"), label = "Move to Next Display", action = call_script(YABAI_CONTROL_SCRIPT, "window-display-next") },
      { name = "front_app.move.space_prev", icon = "󱂬", icon_color = tc("PEACH"), label = "Move to Prev Space", action = call_script(YABAI_CONTROL_SCRIPT, "window-space-prev-wrap") },
      { name = "front_app.move.space_next", icon = "󱂬", icon_color = tc("PEACH"), label = "Move to Next Space", action = call_script(YABAI_CONTROL_SCRIPT, "window-space-next-wrap") },
    }
    for _, entry in ipairs(move_actions) do
      add_front_row(entry.name, entry, "front_app.move")
    end
  else
    local unavailable_label = WINDOW_MANAGER_MODE == "disabled"
      and "Window manager disabled for this profile"
      or "Yabai unavailable - run doctor"
    local unavailable_action = (WINDOW_MANAGER_MODE ~= "disabled" and call_script(YABAI_CONTROL_SCRIPT, "doctor", "--fix")) or ""
    add_front_row("front_app.window.unavailable", {
      icon = "󰚌",
      icon_color = tc("YELLOW"),
      label = unavailable_label,
      click_script = close_front_app_after(unavailable_action),
      label_color = tc("SUBTEXT1", "WHITE"),
    })
    add_front_app_extension_rows(front_app_extension_items)
  end
  metrics.front_app_ms = current_time_ms() - front_app_start_ms

  -- Spaces: refresh and watch
  local spaces_start_ms = current_time_ms()
  local spaces_refresh_prefix = ctx.lua_only and "/usr/bin/env BARISTA_LUA_ONLY=1 " or ""
  table.insert(layout, {
    action = "exec",
    cmd = string.format(
      "sleep %.1f; %sCONFIG_DIR=%q %q",
      SPACE_POST_CONFIG_DELAY,
      spaces_refresh_prefix,
      CONFIG_DIR,
      PLUGIN_DIR .. "/refresh_spaces.sh"
    ),
  })
  if ctx.yabai_available() then
    table.insert(layout, { action = "post_config_call", fn = ctx.watch_spaces })
  end
  metrics.spaces_ms = current_time_ms() - spaces_start_ms

  -- Control Center (when enabled)
  if control_center_module then
    local control_center_start_ms = current_time_ms()
    local cc_config = {
      item_name = ctx.control_center_item_name,
      position = "left",
      icon_font = { family = settings.font.icon, size = settings.font.sizes.icon },
      label_font = font_string(settings.font.text, settings.font.style_map["Bold"], 11),
      label_color = "0xffcdd6f4",
      -- Each layout has its own glyph, so the word is opt-in.
      show_label = not hide_anchor_labels
        and type(state.integrations) == "table"
        and type(state.integrations.control_center) == "table"
        and state.integrations.control_center.show_label == true,
      update_freq = 30,
      config_dir = CONFIG_DIR,
      scripts_dir = ctx.SCRIPTS_DIR,
      script_path = PLUGIN_DIR .. "/control_center.sh",
      height = widget_height,
      popup_background = popup_background(),
      state = state,
      window_manager_mode = WINDOW_MANAGER_MODE,
      popup_toggle_script = popup_toggle_action(ctx.control_center_item_name or "control_center"),
    }
    if type(control_center_module.get_status) == "function" then
      control_center_status = control_center_module.get_status(cc_config)
      cc_config.status = control_center_status
      cc_config.window_manager_flags = control_center_status.window_manager
      cc_config.layout = control_center_status.layout
    end
    
    -- In declarative mode, control_center_module.create_widget should return a table
    local cc_widget = control_center_module.create_widget(cc_config)
    control_center_item_name = cc_widget.name or "control_center"

    local cc_popup_items, cc_popup_metadata = control_center_module.create_popup_items(nil, theme, font_string, settings, {
      item_name = control_center_item_name,
      config_dir = CONFIG_DIR,
      scripts_dir = ctx.SCRIPTS_DIR,
      state = state,
      window_manager_mode = WINDOW_MANAGER_MODE,
      window_manager_flags = control_center_status and control_center_status.window_manager or nil,
      extension_items = control_center_extension_items,
      popup_background = cc_config.popup_background,
      popup_manager_script = ctx.popup_manager_script,
      popup_topology_token = ctx.popup_topology_token,
      popup_lines = ctx.popup_stretch == true,
    })
    local cc_submenu_parents = (cc_popup_metadata and cc_popup_metadata.submenu_parents) or {}
    for _, submenu_name in ipairs(cc_submenu_parents) do
      table.insert(submenu_parents, submenu_name)
    end
    cc_widget.click_script = ui.toggle_then_refresh_async(control_center_item_name,
      string.format("SENDER=popup_refresh BARISTA_CONTROL_CENTER_LAYOUT_ROWS=%s NAME=%s BARISTA_CONFIG_DIR=%s %s",
        control_center_status and control_center_status.window_manager.enabled and "1" or "0",
        shell_quote(control_center_item_name), shell_quote(CONFIG_DIR),
        anchor_script(PLUGIN_DIR .. "/control_center.sh")), {
        sketchybar_bin = SKETCHYBAR_BIN,
        popup_manager_script = ctx.popup_manager_script,
        popup_topology_token = ctx.popup_topology_token,
        close_popups = cc_submenu_parents,
      })

    cc_widget.name = nil
    cc_widget.background = anchor_chip()
    local cc_layout_rows = control_center_status and control_center_status.window_manager.enabled and "1" or "0"
    cc_widget.script = "BARISTA_CONTROL_CENTER_LAYOUT_ROWS=" .. cc_layout_rows .. " " .. anchor_script(cc_widget.script or (PLUGIN_DIR .. "/control_center.sh"))
    ui.anchor(layout, {
      ctx = ctx,
      name = control_center_item_name,
      props = cc_widget,
      -- Native hover draws the chip highlight, so only stock SketchyBar needs
      -- the enter/exit events.
      events = ctx.native_hover
        and { "space_active_refresh", "space_mode_refresh", "system_woke" }
        or { "mouse.entered", "mouse.exited", "space_active_refresh", "space_mode_refresh", "system_woke" },
      associated_display = associated_displays,
      associated_space = "all",
    })

    for _, popup_item in ipairs(cc_popup_items) do
      local item_name = popup_item.name
      popup_item.name = nil
      local should_hover = popup_item.hover == true
      popup_item.hover = nil
      if should_hover and not popup_item.script then
        popup_item.script = hover_script_cmd
      end
      table.insert(layout, { type = "item", name = item_name, props = popup_item, attach_hover = should_hover })
    end

    if cc_widget.script and cc_widget.script ~= "" then
      table.insert(layout, {
        action = "exec",
        cmd = string.format("sleep %.1f; NAME=%s %s", POST_CONFIG_DELAY, control_center_item_name, cc_widget.script),
      })
    end

    metrics.control_center_ms = current_time_ms() - control_center_start_ms

  end

  local group_start_ms = current_time_ms()
  local left_group_children = {}
  local popup_parents = {}
  if triforce_present then
    table.insert(left_group_children, triforce_name)
    table.insert(popup_parents, triforce_name)
  end
  if music_present then
    table.insert(left_group_children, music_name)
    table.insert(popup_parents, music_name)
  end
  -- items_right builds the agents widget; the post-config move puts it here.
  if type(state.widgets) == "table" and state.widgets.agents == true then
    table.insert(left_group_children, "agents")
  end
  -- control_center (yabai controls) leads as its own chip, the anchor in the
  -- Apple menu's old slot; shortcut_mode and front_app follow the group.
  local left_order = {}
  if control_center_item_name then
    table.insert(left_order, control_center_item_name)
    table.insert(popup_parents, control_center_item_name)
  end
  for _, child in ipairs(left_group_children) do
    table.insert(left_order, child)
  end
  table.insert(left_order, "shortcut_mode")
  table.insert(left_order, "front_app")

  if #left_order > 1 then
    local anchor_moves = {}
    local next_anchor = left_order[#left_order]
    for index = #left_order - 1, 1, -1 do
      local item_name = left_order[index]
      table.insert(anchor_moves, string.format("--move %q before %q", item_name, next_anchor))
      next_anchor = item_name
    end
    table.insert(layout, {
      action = "exec",
      cmd = string.format("%q %s >/dev/null 2>&1 || true", SKETCHYBAR_BIN, table.concat(anchor_moves, " ")),
    })
  end

  if #left_group_children > 0 then
    table.insert(layout, factory.create_bracket("left_group", left_group_children, {
      background = ui.group_background(ctx),
    }))
  end
  metrics.group_ms = current_time_ms() - group_start_ms

  return layout, metrics, {
    popup_parents = popup_parents,
    submenu_parents = submenu_parents,
  }
end

return { get_layout = get_layout }
