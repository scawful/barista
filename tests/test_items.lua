-- Unit tests for items_left and items_right declarative layouts

local items_left = require("items_left")
local items_right = require("items_right")
local shell_utils = require("shell_utils")
local widgets_module = require("widgets")

local function test_items_left_layout()
  print("Testing items_left layout...")

  local mock_sbar = {
    add = function() end,
    set = function() end,
  }
  
  -- Mock context
  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = { WHITE = "0xffffffff", SAPPHIRE = "0xff74c7ec", SKY = "0xff89dceb", PEACH = "0xfffab387", RED = "0xfff38ba8", MAROON = "0xffeba0ac", TEAL = "0xff94e2d5", YELLOW = "0xfff9e2af", MAUVE = "0xffcba6f7", LAVENDER = "0xffb4befe", bar = { bg = "0xff1e1e2e" } },
    state = { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    PLUGIN_DIR = "/tmp/plugins",
    widget_corner_radius = 6,
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    popup_toggle_action = function(item_name) return "toggle:" .. tostring(item_name) end,
    POST_CONFIG_DELAY = 0.1,
    SPACE_POST_CONFIG_DELAY = 0.0,
    SKETCHYBAR_BIN = "/custom/sketchybar",
    env_prefix = function(values)
      return string.format(
        "BARISTA_SKETCHYBAR_BIN=%s BARISTA_ANCHOR_IDLE_BG=%s ",
        values.BARISTA_SKETCHYBAR_BIN,
        values.BARISTA_ANCHOR_IDLE_BG
      )
    end,
    associated_displays = "all",
    FRONT_APP_ACTION_SCRIPT = "front_app_action.sh",
    YABAI_CONTROL_SCRIPT = "yabai_control.sh",
    call_script = function(s, ...)
      local parts = { s }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, arg)
      end
      return table.concat(parts, " ")
    end,
    CONFIG_DIR = "/tmp/config",
    control_center_module = nil, -- Test without for now
    WINDOW_MANAGER_MODE = "optional",
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    init_spaces = function() end,
    refresh_spaces = function() end,
    watch_spaces = function() end,
    yabai_available = function() return true end,
  }
  mock_ctx.widget_factory = widgets_module.create_factory(
    mock_sbar,
    mock_ctx.theme,
    mock_ctx.settings,
    mock_ctx.state,
    {
      widget_height = mock_ctx.widget_height,
      widget_corner_radius = mock_ctx.widget_corner_radius,
    }
  )

  local layout, _, metadata = items_left.get_layout(mock_ctx)
  assert(type(layout) == "table", "layout should be a table")
  assert(#layout > 0, "layout should not be empty")
  assert_type(metadata, "table", "left layout should return runtime metadata")
  assert_equal(#metadata.popup_parents, 0, "disabled optional integrations should not enter the popup registry")
  assert_equal(table.concat(metadata.submenu_parents, "|"), "front_app.move|front_app.defaults|front_app.more",
    "front-app progressive disclosure should register its nested popup")

  -- Check for front_app
  local found_front_app = false
  local found_front_app_divider = false
  local found_shortcut_mode = false
  local found_front_app_state = false
  local found_front_app_location = false
  local front_app_hide = nil
  local front_app_force_quit = nil
  local front_app_sticky = nil
  local front_app_topmost = nil
  local front_app_center = nil
  local front_app_quit = nil
  local front_app_float = nil
  local front_app_fullscreen = nil
  local front_app_adopt_space_mode = nil
  local found_send_float_space = false
  local found_utility_preset = false
  local found_focus_preset = false
  local found_presentation_preset = false
  local found_tile_here_preset = false
  local found_front_app_default_row = false
  local front_app_move_prev = nil
  local front_app_move_next = nil
  local front_app_more = nil
  local front_app_root_rows = 0
  local front_app_more_rows = 0
  local front_app_root_names = {}
  local front_app_more_names = {}
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.props.position == "popup.front_app" then
      front_app_root_rows = front_app_root_rows + 1
      table.insert(front_app_root_names, entry.name)
    elseif entry.type == "item" and entry.props.position == "popup.front_app.more" then
      front_app_more_rows = front_app_more_rows + 1
      table.insert(front_app_more_names, entry.name)
    end
    if entry.type == "item" and entry.name == "front_app" then
      found_front_app = true
      assert(entry.props.position == "left", "front_app should be on the left")
      assert_equal(entry.props.label.drawing, false, "front_app should default to icon-only label state")
      -- spaces.merge_front_app defaults on: the active space chip stands in.
      assert_equal(entry.props.icon.drawing, false, "merged front_app should draw no icon")
      assert_equal(entry.props.background.drawing, false, "merged front_app should draw no chip")
      assert_equal(entry.props.padding_left, 0, "merged front_app should add no gap")
      assert_equal(entry.props.padding_right, 0, "merged front_app should add no gap")
      assert_true(entry.props.script:find("BARISTA_FRONT_APP_CHIP=0", 1, true) ~= nil,
        "merged front_app updates should keep the chip hidden")
      assert_true(entry.props.click_script:find("BARISTA_FRONT_APP_CHIP=0", 1, true) ~= nil,
        "merged front_app popup refresh should keep the chip hidden")
      assert_true(entry.props.click_script:find(
        "/custom/sketchybar -m --set front_app.more popup.drawing=off --set front_app.move popup.drawing=off --set front_app.defaults popup.drawing=off --set front_app popup.drawing=toggle",
        1,
        true
      ) ~= nil, "front_app should reset its child and toggle immediately")
      assert_true(entry.props.click_script:find("SENDER=popup_refresh NAME=front_app", 1, true) ~= nil,
        "front_app should refresh popup state asynchronously")
      assert_true(entry.props.click_script:find("/tmp/plugins/front_app.sh", 1, true) ~= nil,
        "front_app popup refresh should use the active plugin path")
      assert_true(entry.props.click_script:find("BARISTA_SKETCHYBAR_BIN=/custom/sketchybar", 1, true) ~= nil,
        "front_app popup refresh should preserve the resolved SketchyBar binary")
      assert_true(entry.props.click_script:find("BARISTA_ANCHOR_IDLE_BG=0x18313a46", 1, true) ~= nil,
        "front_app popup refresh should preserve anchor styling")
      assert_true(entry.props.click_script:find("BARISTA_FRONT_APP_ACTION_ROWS=1", 1, true) ~= nil,
        "front_app popup refresh should include mutable yabai action rows when present")
      assert_true(entry.props.click_script:find("BARISTA_LUA_ONLY=1", 1, true) == nil,
        "compiled front_app popup refresh should not force Lua-only mode")
    elseif entry.type == "item" and entry.name == "front_app_divider" then
      found_front_app_divider = true
      assert_equal(entry.props.label.drawing, false, "front_app divider should draw no dot")
      assert_equal(entry.props.padding_left, 0, "front_app divider should add no gap before the spaces")
      assert_equal(entry.props.padding_right, 0, "front_app divider should add no gap after the front app")
    elseif entry.type == "item" and entry.name == "shortcut_mode" then
      found_shortcut_mode = true
      assert_equal(entry.props.drawing, false, "shortcut mode should remain hidden outside a modal map")
      assert_equal(entry.props.label.string, "", "shortcut mode should start without stale modal text")
    elseif entry.type == "item" and entry.name == "front_app.state" then
      found_front_app_state = true
    elseif entry.type == "item" and entry.name == "front_app.location" then
      found_front_app_location = true
    elseif entry.type == "item" and entry.name == "front_app.hide" then
      front_app_hide = entry
    elseif entry.type == "item" and entry.name == "front_app.force_quit" then
      front_app_force_quit = entry
    elseif entry.type == "item" and entry.name == "front_app.quit" then
      front_app_quit = entry
    elseif entry.type == "item" and entry.name == "front_app.window.float" then
      front_app_float = entry
    elseif entry.type == "item" and entry.name == "front_app.window.fullscreen" then
      front_app_fullscreen = entry
    elseif entry.type == "item" and entry.name == "front_app.window.sticky" then
      front_app_sticky = entry
    elseif entry.type == "item" and entry.name == "front_app.window.topmost" then
      front_app_topmost = entry
    elseif entry.type == "item" and entry.name == "front_app.window.center" then
      front_app_center = entry
    elseif entry.type == "item" and entry.name == "front_app.window.adopt_space_mode" then
      front_app_adopt_space_mode = entry
    elseif entry.type == "item" and entry.name == "front_app.move.float_space" then
      found_send_float_space = true
    elseif entry.type == "item" and entry.name == "front_app.preset.utility" then
      found_utility_preset = true
      assert_equal(entry.props.click_script, "", "window action must wait for a pinned runtime target")
    elseif entry.type == "item" and entry.name == "front_app.preset.focus" then
      found_focus_preset = true
      assert_equal(entry.props.click_script, "", "window action must wait for a pinned runtime target")
    elseif entry.type == "item" and entry.name == "front_app.preset.presentation" then
      found_presentation_preset = true
      assert_equal(entry.props.click_script, "", "window action must wait for a pinned runtime target")
    elseif entry.type == "item" and entry.name == "front_app.preset.tile_here" then
      found_tile_here_preset = true
      assert_equal(entry.props.click_script, "", "window action must wait for a pinned runtime target")
    elseif entry.type == "item" and type(entry.name) == "string" and entry.name:match("^front_app%.default%.") then
      found_front_app_default_row = true
    elseif entry.type == "item" and entry.name == "front_app.move.display_prev" then
      front_app_move_prev = entry
    elseif entry.type == "item" and entry.name == "front_app.move.display_next" then
      front_app_move_next = entry
    elseif entry.type == "item" and entry.name == "front_app.more" then
      front_app_more = entry
    end
  end
  assert(found_front_app, "front_app item not found in layout")
  assert(found_front_app_divider, "front_app divider not found in layout")
  assert(found_shortcut_mode, "dedicated shortcut mode indicator not found in layout")
  assert(found_front_app_state, "front_app state row not found in popup layout")
  assert(found_front_app_location, "front_app location row not found in popup layout")
  assert(front_app_hide ~= nil, "front_app hide action not found in popup layout")
  assert(front_app_adopt_space_mode ~= nil, "front_app adopt-space-mode action not found in popup layout")
  assert(found_send_float_space, "front_app send-to-float-space action not found in popup layout")
  assert(found_utility_preset, "front_app utility preset not found in popup layout")
  assert(found_focus_preset, "front_app focus preset not found in popup layout")
  assert(found_presentation_preset, "front_app presentation preset not found in popup layout")
  assert(found_tile_here_preset, "front_app tile-here preset not found in popup layout")
  assert_true(found_front_app_default_row, "saved app defaults belong under the displayed app")
  assert(front_app_move_prev ~= nil, "front_app move-to-prev-display action not found in popup layout")
  assert(front_app_move_next ~= nil, "front_app move-to-next-display action not found in popup layout")
  assert_equal(front_app_root_rows, 12, "front_app should render only its context and frequent actions initially")
  assert_equal(front_app_more_rows, 11, "front_app nested popup should retain every secondary action")
  assert_equal(table.concat(front_app_root_names, "|"), table.concat({
    "front_app.header", "front_app.state", "front_app.location", "front_app.feedback",
    "front_app.new_window", "front_app.window.float",
    "front_app.window.fullscreen", "front_app.window.sticky", "front_app.window.topmost",
    "front_app.move", "front_app.defaults", "front_app.more",
  }, "|"), "window actions and named scope menus should be direct")
  assert_equal(table.concat(front_app_more_names, "|"), table.concat({
    "front_app.more_header", "front_app.window.adopt_space_mode",
    "front_app.window.center", "front_app.preset.utility", "front_app.preset.focus",
    "front_app.preset.presentation", "front_app.preset.tile_here", "front_app.app_header",
    "front_app.hide", "front_app.quit", "front_app.force_quit",
  }, "|"), "advanced window actions and app lifecycle should be grouped by scope")
  assert_equal(front_app_more.props.position, "popup.front_app", "advanced menu stays on root")
  assert_equal(front_app_more.props.popup.align, "right", "submenu opens to the right")
  assert_true(front_app_more.props.label:find("More Actions", 1, true) ~= nil,
    "advanced menu should name its contents")
  for _, action in ipairs({ front_app_float, front_app_fullscreen, front_app_sticky, front_app_topmost }) do
    assert_equal(action.props.position, "popup.front_app", "frequent window actions remain direct")
    assert_equal(action.props.click_script, "", "window actions wait for runtime identity")
  end
  for _, action in ipairs({ front_app_quit, front_app_hide, front_app_force_quit,
      front_app_adopt_space_mode, front_app_center }) do
    assert_equal(action.props.position, "popup.front_app.more", "secondary action scope")
    assert_equal(action.props.click_script, "", "secondary actions wait for runtime identity")
  end
  assert_equal(front_app_move_prev.props.position, "popup.front_app.move", "moves have a dedicated menu")
  assert_equal(front_app_move_next.props.click_script, "", "moves wait for pinned window identity")
  local defaults_count = 0
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.name:match("^front_app%.default%.") then
      defaults_count = defaults_count + 1
      assert_equal(entry.props.position, "popup.front_app.defaults", "defaults share one app-scoped menu")
      assert_equal(entry.props.click_script, "", "defaults wait for displayed app identity")
    elseif entry.type == "item" and entry.name == "front_app.feedback" then
      assert_equal(entry.props.drawing, false, "feedback appears only after an action needs attention")
    end
  end
  assert_equal(defaults_count, 3, "float, tile, and remove remain available")

  -- Check for effects
  local found_refresh_spaces = false
  local found_deferred_watch = false
  for _, entry in ipairs(layout) do
    if entry.action == "exec" and type(entry.cmd) == "string" and entry.cmd:find("refresh_spaces%.sh") then
      found_refresh_spaces = true
      assert_true(entry.cmd:find("sleep 0%.0;", 1) ~= nil, "refresh_spaces should use the dedicated spaces startup delay")
    elseif entry.action == "post_config_call" and entry.fn == mock_ctx.watch_spaces then
      found_deferred_watch = true
    end
  end
  assert(found_refresh_spaces, "refresh_spaces startup command not found in layout")
  assert(found_deferred_watch, "yabai signal registration should wait until after config commit")

  local merged_hover = false
  for _, entry in ipairs(layout) do
    if entry.action == "attach_hover" and entry.name == "front_app" then
      merged_hover = true
    end
  end
  assert_true(not merged_hover, "merged front_app is never under the pointer")

  mock_ctx.state.spaces = { merge_front_app = false }
  local chip_layout = items_left.get_layout(mock_ctx)
  mock_ctx.state.spaces = nil
  local chip_entry, chip_hover = nil, false
  for _, entry in ipairs(chip_layout) do
    if entry.type == "item" and entry.name == "front_app" then
      chip_entry = entry
    elseif entry.action == "attach_hover" and entry.name == "front_app" then
      chip_hover = true
    end
  end
  assert_true(chip_entry ~= nil, "front_app should exist with merge_front_app off")
  assert_equal(chip_entry.props.icon.drawing, true, "front_app chip should show the app icon")
  assert_equal(chip_entry.props.background.drawing, true, "front_app should render as a visible chip")
  assert_equal(chip_entry.props.background.color, "0x18313a46", "front_app should use the shared idle chip background")
  assert_true(chip_entry.props.padding_left == nil, "front_app chip should keep the default item padding")
  assert_true(chip_entry.props.script:find("BARISTA_FRONT_APP_CHIP=1", 1, true) ~= nil,
    "front_app chip updates should keep the chip drawn")
  assert_true(chip_hover, "front_app chip should attach hover")

  print("  items_left layout test passed!")
end

local function test_items_left_without_yabai()
  print("Testing items_left layout without yabai...")

  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = { WHITE = "0xffffffff", YELLOW = "0xfff9e2af", TEAL = "0xff94e2d5", SAPPHIRE = "0xff74c7ec", SKY = "0xff89dceb", PEACH = "0xfffab387", RED = "0xfff38ba8", MAROON = "0xffeba0ac", MAUVE = "0xffcba6f7", LAVENDER = "0xffb4befe", BLUE = "0xff89b4fa", bar = { bg = "0xff1e1e2e" } },
    state = { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    PLUGIN_DIR = "/tmp/plugins",
    widget_corner_radius = 6,
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    popup_toggle_action = function(item_name) return "toggle:" .. tostring(item_name) end,
    POST_CONFIG_DELAY = 0.1,
    SKETCHYBAR_BIN = "sketchybar",
    associated_displays = "all",
    FRONT_APP_ACTION_SCRIPT = "front_app_action.sh",
    YABAI_CONTROL_SCRIPT = "yabai_control.sh",
    call_script = function(s, ...)
      local parts = { s }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, arg)
      end
      return table.concat(parts, " ")
    end,
    CONFIG_DIR = "/tmp/config",
    control_center_module = nil,
    WINDOW_MANAGER_MODE = "optional",
    lua_only = true,
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    refresh_spaces = function() end,
    watch_spaces = function() end,
    yabai_available = function() return false end,
    init_spaces = function() end,
    widget_factory = widgets_module.create_factory(
      { add = function() end, set = function() end },
      { WHITE = "0xffffffff", YELLOW = "0xfff9e2af", bar = { bg = "0xff1e1e2e" } },
      {
        font = {
          text = "Inter",
          numbers = "Inter",
          icon = "Symbols Nerd Font",
          style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
          sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
        }
      },
      { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
      { widget_height = 22, widget_corner_radius = 6 }
    ),
  }

  local layout, _, metadata = items_left.get_layout(mock_ctx)
  local foundUnavailable = false
  local foundDeskHeader = false
  local foundExtensionGuide = false
  local foundMoveAction = false
  local foundLuaOnlyRefresh = false
  local foundLuaOnlySpacesRefresh = false
  local foundPortableActionRows = false
  local foundFrontAppMore = false
  local foundPortableHide = false
  local foundPortableForceQuit = false
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.name == "front_app.window.unavailable" then
      foundUnavailable = true
    end
    if entry.type == "item" and entry.name == "front_app.extensions.header" then
      foundDeskHeader = true
    end
    if entry.type == "item" and entry.name == "front_app.extension.extension_guide" then
      foundExtensionGuide = true
    end
    if entry.type == "item" and entry.name == "front_app.move.display_next" then
      foundMoveAction = true
    end
    if entry.type == "item" and entry.name == "front_app.more" then
      foundFrontAppMore = true
    end
    if entry.type == "item" and entry.name == "front_app.hide"
        and entry.props.position == "popup.front_app" then
      foundPortableHide = true
    end
    if entry.type == "item" and entry.name == "front_app.force_quit"
        and entry.props.position == "popup.front_app" then
      foundPortableForceQuit = true
    end
    if entry.type == "item" and entry.name == "front_app"
        and entry.props.click_script:find("/usr/bin/env BARISTA_LUA_ONLY=1", 1, true) ~= nil then
      foundLuaOnlyRefresh = true
    end
    if entry.type == "item" and entry.name == "front_app"
        and entry.props.click_script:find("BARISTA_FRONT_APP_ACTION_ROWS=0", 1, true) ~= nil then
      foundPortableActionRows = true
    end
    if entry.action == "exec"
        and entry.cmd
        and entry.cmd:find("refresh_spaces.sh", 1, true) ~= nil
        and entry.cmd:find("/usr/bin/env BARISTA_LUA_ONLY=1", 1, true) ~= nil then
      foundLuaOnlySpacesRefresh = true
    end
  end

  assert_true(foundUnavailable, "unavailable yabai row should exist")
  assert_true(foundDeskHeader, "disabled yabai path should expose Desk replacement rows")
  assert_true(foundExtensionGuide, "disabled yabai path should link the extension guide")
  assert_true(not foundMoveAction, "move-window yabai actions should be hidden when yabai is unavailable")
  assert_true(not foundFrontAppMore, "portable front_app should not expose an empty nested popup")
  assert_true(foundPortableHide, "portable front_app should keep Hide App on the root")
  assert_true(foundPortableForceQuit, "portable front_app should keep Force Quit on the root")
  assert_equal(#metadata.submenu_parents, 0, "portable front_app should not register a missing submenu")
  assert_true(foundLuaOnlyRefresh, "Lua-only front_app popup refresh should keep compiled helpers disabled")
  assert_true(foundLuaOnlySpacesRefresh, "Lua-only startup spaces refresh should keep compiled helpers disabled")
  assert_true(foundPortableActionRows, "portable front_app refresh should omit unavailable yabai action rows")
  print("  items_left no-yabai test passed!")
end

local function test_items_left_control_center_custom_name()
  print("Testing items_left layout with custom control_center name...")

  local received_popup_opts = nil
  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = {
      WHITE = "0xffffffff",
      SAPPHIRE = "0xff74c7ec",
      SKY = "0xff89dceb",
      PEACH = "0xfffab387",
      RED = "0xfff38ba8",
      MAROON = "0xffeba0ac",
      TEAL = "0xff94e2d5",
      YELLOW = "0xfff9e2af",
      MAUVE = "0xffcba6f7",
      LAVENDER = "0xffb4befe",
      bar = { bg = "0xff1e1e2e" }
    },
    state = { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    PLUGIN_DIR = "/tmp/plugins",
    widget_corner_radius = 6,
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    popup_toggle_action = function(item_name) return "toggle:" .. tostring(item_name) end,
    POST_CONFIG_DELAY = 0.1,
    SKETCHYBAR_BIN = "sketchybar",
    associated_displays = "all",
    FRONT_APP_ACTION_SCRIPT = "front_app_action.sh",
    YABAI_CONTROL_SCRIPT = "yabai_control.sh",
    call_script = function(s, ...)
      local parts = { s }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, arg)
      end
      return table.concat(parts, " ")
    end,
    CONFIG_DIR = "/tmp/config",
    SCRIPTS_DIR = "/tmp/scripts",
    control_center_item_name = "status_hub",
    control_center_module = {
      create_widget = function(opts)
        assert_equal(opts.item_name, "status_hub", "items_left should pass the resolved control_center item name")
        assert_equal(opts.popup_toggle_script, "toggle:status_hub", "control_center should receive the generic direct popup toggle")
        return {
          name = "status_hub",
          script = "/tmp/plugins/control_center.sh",
          click_script = opts.popup_toggle_script,
          popup = { align = "left", background = { drawing = true } },
        }
      end,
      create_popup_items = function(_, _, _, _, opts)
        received_popup_opts = opts
        return {
          { name = "status_hub.action", position = "popup.status_hub", label = { string = "Action" }, hover = true },
        }, { submenu_parents = { "cc.more" } }
      end,
    },
    WINDOW_MANAGER_MODE = "optional",
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    init_spaces = function() end,
    refresh_spaces = function() end,
    watch_spaces = function() end,
    yabai_available = function() return true end,
  }
  mock_ctx.widget_factory = widgets_module.create_factory(
    { add = function() end, set = function() end },
    mock_ctx.theme,
    mock_ctx.settings,
    mock_ctx.state,
    {
      widget_height = mock_ctx.widget_height,
      widget_corner_radius = mock_ctx.widget_corner_radius,
    }
  )

  local layout, _, metadata = items_left.get_layout(mock_ctx)
  local found_custom_item = false
  local found_custom_subscribe = false
  local found_custom_bracket = false
  local found_custom_popup_action = false
  local custom_anchor = nil

  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.name == "status_hub" then
      found_custom_item = true
      custom_anchor = entry
    end
    if entry.action == "subscribe_popup_autoclose" and entry.name == "status_hub" then
      found_custom_subscribe = true
    end
    if entry.type == "item" and entry.name == "status_hub.action" then
      found_custom_popup_action = true
      assert_nil(entry.props.hover, "control_center hover metadata should not reach SketchyBar properties")
      assert_equal(entry.props.script, "hover.sh", "control_center hover rows should receive the shared hover script")
      assert_equal(entry.attach_hover, true, "control_center hover rows should attach hover events")
    end
    if entry.type == "bracket" and entry.name == "left_group" then
      for _, child in ipairs(entry.children or {}) do
        assert_true(child ~= "status_hub" and child ~= "control_center",
          "control_center keeps its own chip outside left_group")
      end
    end
    if entry.action == "exec" and entry.cmd and entry.cmd:find('--move "status_hub" before', 1, true) then
      found_custom_bracket = true
    end
  end

  assert_true(found_custom_item, "custom control_center item should exist")
  assert_true(found_custom_subscribe, "custom control_center item should be subscribed by name")
  assert_true(found_custom_bracket, "left order should place the custom control_center item name")
  assert_true(found_custom_popup_action, "custom control_center popup action should exist")
  assert_true(custom_anchor.props.click_script:find(
    "sketchybar -m --set cc.more popup.drawing=off --set status_hub popup.drawing=toggle",
    1,
    true
  ) ~= nil, "custom control_center root should reset its child before toggling")
  assert_equal(metadata.popup_parents[1], "status_hub", "popup registry should use the created custom control_center name")
  assert_equal(table.concat(metadata.submenu_parents, "|"), "front_app.move|front_app.defaults|front_app.more|cc.more",
    "left popup registry should include the control_center child")
  assert_type(received_popup_opts, "table", "popup items should receive opts")
  assert_equal(received_popup_opts.item_name, "status_hub", "popup items should inherit the resolved item name")
  assert_equal(received_popup_opts.config_dir, "/tmp/config", "popup items should receive CONFIG_DIR")
  assert_equal(received_popup_opts.scripts_dir, "/tmp/scripts", "popup items should receive SCRIPTS_DIR")
  assert_equal(received_popup_opts.popup_background.drawing, true, "popup items should inherit the root popup background")
  print("  items_left custom control_center name test passed!")
end

local function test_items_left_integration_models_and_anchor_order()
  print("Testing items_left integration models and anchor order...")

  local oracle_model_calls = 0
  local received_oracle_extensions = nil
  local control_center_status_calls = 0
  local received_widget_model = nil
  local received_popup_model = nil
  local received_control_center_widget_status = nil
  local received_control_center_popup_flags = nil

  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = {
      WHITE = "0xffffffff",
      SAPPHIRE = "0xff74c7ec",
      SKY = "0xff89dceb",
      PEACH = "0xfffab387",
      RED = "0xfff38ba8",
      MAROON = "0xffeba0ac",
      TEAL = "0xff94e2d5",
      YELLOW = "0xfff9e2af",
      MAUVE = "0xffcba6f7",
      LAVENDER = "0xffb4befe",
      BLUE = "0xff89b4fa",
      GREEN = "0xffa6e3a1",
      bar = { bg = "0xff1e1e2e" }
    },
    state = { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    PLUGIN_DIR = "/tmp/plugins",
    SCRIPTS_DIR = "/tmp/scripts",
    widget_corner_radius = 6,
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    triforce_hover_script_cmd = "hover.sh",
    popup_toggle_action = function() return "toggle.sh" end,
    POST_CONFIG_DELAY = 0.1,
    SPACE_POST_CONFIG_DELAY = 0.0,
    SKETCHYBAR_BIN = "sketchybar",
    associated_displays = "all",
    FRONT_APP_ACTION_SCRIPT = "front_app_action.sh",
    YABAI_CONTROL_SCRIPT = "yabai_control.sh",
    call_script = function(s, ...)
      local parts = { s }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, arg)
      end
      return table.concat(parts, " ")
    end,
    CONFIG_DIR = "/tmp/config",
    WINDOW_MANAGER_MODE = "optional",
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    refresh_spaces = function() end,
    watch_spaces = function() end,
    yabai_available = function() return true end,
    sbar = { remove = function() end },
    integrations = {
      oracle = {
        build_menu_model = function(ctx, opts)
          oracle_model_calls = oracle_model_calls + 1
          received_oracle_extensions = opts and opts.extension_items
          return {
            title = "Oracle Hub",
            state = {
              repo_ok = true,
              widget_icon = "󰯙",
              widget_label = "Oracle",
              show_label = true,
              alerts_level = "ok",
              triforce_widget = "/tmp/oos-triforce-widget",
            },
            sections = {
              {
                id = "play",
                label = "Oracle Session",
                color = "0xffa6e3a1",
                presentation = "direct",
                entries = {
                  { id = "continue", icon = "󰐃", label = "Continue: Test", action = "continue.sh", prominent = true },
                },
              },
            },
          }
        end,
        create_triforce_widget = function(opts)
          received_widget_model = opts.model
          return {
            name = "triforce",
            popup = { align = "left", background = { drawing = true } },
          }
        end,
        create_triforce_popup_items = function(ctx)
          received_popup_model = ctx.oracle_menu_model
          return {
            { name = "oracle.triforce.header", position = "popup.triforce", label = { string = "Oracle Hub" } },
          }
        end,
      },
      music = {
        build_menu_model = function()
          return { ui = { item_name = "music_studio" } }
        end,
        create_widget = function()
          return {
            name = "music_studio",
            popup = { align = "left", background = { drawing = true } },
          }
        end,
        create_popup_items = function()
          return {}, { submenu_parents = { "music.studio.more_apps" } }
        end,
      },
    },
    control_center_item_name = "control_center",
    control_center_module = {
      get_status = function()
        control_center_status_calls = control_center_status_calls + 1
        return {
          layout = "bsp",
          window_manager = {
            mode = "required",
            enabled = true,
            required = true,
            has_yabai = true,
            has_skhd = true,
            yabai_running = true,
            skhd_running = true,
          },
        }
      end,
      create_widget = function(opts)
        received_control_center_widget_status = opts.status
        return {
          name = "control_center",
          popup = { align = "left", background = { drawing = true } },
        }
      end,
      create_popup_items = function(_, _, _, _, opts)
        received_control_center_popup_flags = opts.window_manager_flags
        return {
          { name = "control_center.header", position = "popup.control_center", label = { string = "Control Center" } },
        }, { submenu_parents = { "cc.more" } }
      end,
    },
  }
  mock_ctx.widget_factory = widgets_module.create_factory(
    { add = function() end, set = function() end },
    mock_ctx.theme,
    mock_ctx.settings,
    mock_ctx.state,
    {
      widget_height = mock_ctx.widget_height,
      widget_corner_radius = mock_ctx.widget_corner_radius,
    }
  )

  local layout, _, metadata = items_left.get_layout(mock_ctx)
  assert_type(layout, "table", "layout should be a table")
  assert_equal(oracle_model_calls, 1, "oracle model should be built once per layout pass")
  assert_type(received_oracle_extensions, "table", "oracle model should receive triforce-surface extension rows")
  assert_type(received_widget_model, "table", "oracle widget should receive the shared model")
  assert_equal(received_widget_model, received_popup_model, "oracle popup should reuse the shared model")
  assert_equal(control_center_status_calls, 1, "control_center status should be computed once per layout pass")
  assert_type(received_control_center_widget_status, "table", "control_center widget should receive shared status")
  assert_type(received_control_center_popup_flags, "table", "control_center popup should receive shared flags")
  assert_equal(received_control_center_popup_flags.mode, "required", "control_center popup should reuse window manager flags")
  assert_equal(table.concat(metadata.popup_parents, "|"), "triforce|music_studio|control_center",
    "popup registry should include created optional parents")
  assert_equal(table.concat(metadata.submenu_parents, "|"), "music.studio.more_apps|front_app.move|front_app.defaults|front_app.more|cc.more",
    "left layout metadata should expose Music, Front App, and Control Center nested popups")
  local found_triforce_subscription = false
  local found_control_center_subscription = false
  local anchor_order_command = nil
  local anchor_order_count = 0
  for _, entry in ipairs(layout) do
    if entry.action == "exec" and type(entry.cmd) == "string" then
      if entry.cmd:find("--subscribe triforce system_woke", 1, true) ~= nil then
        found_triforce_subscription = true
        assert_true(entry.cmd:find("space_change", 1, true) == nil, "triforce should not subscribe to the legacy active-space event")
        assert_true(entry.cmd:find("space_mode_refresh", 1, true) == nil, "triforce should not subscribe to space_mode_refresh")
      elseif entry.cmd:find("--subscribe control_center", 1, true) ~= nil then
        found_control_center_subscription = true
        assert_true(entry.cmd:find("space_active_refresh", 1, true) ~= nil, "control_center should subscribe to the dedicated active-space event")
        assert_true(entry.cmd:find(" space_change", 1, true) == nil, "control_center should not subscribe to the legacy space_change event")
      end
      if entry.cmd:find("--move", 1, true)
        and entry.cmd:find("music_studio", 1, true)
        and entry.cmd:find("control_center", 1, true)
        and entry.cmd:find("front_app", 1, true) then
        anchor_order_count = anchor_order_count + 1
        anchor_order_command = entry.cmd
      end
    end
  end
  assert_true(found_triforce_subscription, "triforce subscription should be present")
  assert_true(found_control_center_subscription, "control_center subscription should be present")
  assert_equal(anchor_order_count, 1, "left anchors should use one deterministic post-config reorder command")
  assert_true(anchor_order_command:find('--move "shortcut_mode" before "front_app"', 1, true) ~= nil,
    "shortcut mode should be placed directly before front_app")
  assert_true(anchor_order_command:find('--move "music_studio" before "shortcut_mode"', 1, true) ~= nil,
    "music should be placed before shortcut mode")
  assert_true(anchor_order_command:find('--move "triforce" before "music_studio"', 1, true) ~= nil,
    "triforce should be placed before music")
  assert_true(anchor_order_command:find('--move "control_center" before "triforce"', 1, true) ~= nil,
    "control_center should lead the left group as the anchor chip")
  assert_true(anchor_order_command:match("^sleep%s") == nil,
    "anchor ordering should dispatch immediately after the config commit")

  mock_ctx.integrations.oracle.create_triforce_widget = function()
    return nil
  end
  local _, _, missing_metadata = items_left.get_layout(mock_ctx)
  assert_equal(table.concat(missing_metadata.popup_parents, "|"), "music_studio|control_center",
    "popup registry should omit an enabled integration that did not create a widget")
  print("  items_left integration model/order test passed!")
end

local function test_items_right_layout()
  print("Testing items_right layout...")

  local added_items = {}
  local compiled_calls = {}
  local compiled_fallbacks = {}
  local system_info_env_values = nil
  local volume_env_values = nil
  local mock_sbar = {
    add = function(kind, name, props)
      added_items[name] = { kind = kind, props = props }
    end,
    set = function() end,
  }

  -- Mock context
  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = { WHITE = "0xffffffff", GREEN = "0xffa6e3a1", YELLOW = "0xfff9e2af", RED = "0xfff38ba8", BLUE = "0xff89b4fa", TEAL = "0xff94e2d5", LAVENDER = "0xffb4befe", bar = { bg = "0xff1e1e2e" } },
    state = { appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 }, widgets = {} },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    PLUGIN_DIR = "/tmp/plugins",
    SCRIPTS_DIR = "/tmp/scripts",
    CONFIG_DIR = "/tmp/config",
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    popup_toggle_action = function() return "toggle.sh" end,
    POST_CONFIG_DELAY = 0.1,
    SKETCHYBAR_BIN = "sketchybar",
    popup_manager_script = "/custom/popup_manager",
    popup_topology_token = "generation-1",
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    icon_for = function(k, d) return d end,
    state_module = { get_icon = function() return "icon" end },
    env_prefix = function(t)
      if t.SYSTEM_INFO_BIN ~= nil then
        system_info_env_values = t
        return shell_utils.env_prefix(t)
      end
      if t.BARISTA_VOLUME_OK ~= nil then
        volume_env_values = t
      end
      return ""
    end,
    call_script = function(path, ...)
      local parts = { path }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, tostring(arg))
      end
      return table.concat(parts, " ")
    end,
    compiled_script = function(n, p)
      table.insert(compiled_calls, n)
      compiled_fallbacks[n] = p
      return "/compiled/" .. n
    end,
    widget_daemon_enabled = true,
    hover_color = "0x44ffffff",
    hover_animation_curve = "ease_out",
    hover_animation_duration = 10,
  }
  mock_ctx.widget_factory = widgets_module.create_factory(
    mock_sbar,
    mock_ctx.theme,
    mock_ctx.settings,
    mock_ctx.state,
    {
      widget_height = mock_ctx.widget_height,
    }
  )

  local layout = items_right.get_layout(mock_ctx)
  assert(type(layout) == "table", "layout should be a table")
  assert(#layout > 0, "layout should not be empty")

  local system_info_procs = nil
  local system_info_activity = nil
  local system_info_settings = nil
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.name == "system_info.procs" then
      system_info_procs = entry
    elseif entry.type == "item" and entry.name == "system_info.activity" then
      system_info_activity = entry
    elseif entry.type == "item" and entry.name == "system_info.settings" then
      system_info_settings = entry
    end
  end
  assert_true(system_info_procs ~= nil, "default system_info popup should keep the actionable Top CPU row")
  local procs_action_at = system_info_procs.props.click_script:find("open %-a 'Activity Monitor'")
  local procs_close_at = system_info_procs.props.click_script:find("popup.drawing=off", 1, true)
  assert_true(procs_action_at ~= nil and procs_close_at ~= nil and procs_action_at < procs_close_at,
    "Top CPU should launch Activity Monitor before closing the popup")
  assert_true(system_info_activity == nil,
    "system_info should omit the duplicate Activity Monitor row when Top CPU is enabled")
  assert_true(system_info_settings ~= nil,
    "missing actions state should preserve the default System Settings action")

  do
    local locator = require("tool_locator")
    local previous, old_dir = locator.path_exists, mock_ctx.CODE_DIR
    mock_ctx.CODE_DIR = "/tmp/Code Base"
    local installed = true
    locator.path_exists = function(path, want_dir)
      if path == "/tmp/Code Base/scripts/nerv-report.py" then return installed end
      return previous(path, want_dir)
    end
    local function reports(flags)
      mock_ctx.state.system_info_items = flags
      local rows = {}
      for _, item in ipairs(items_right.get_layout(mock_ctx)) do
        if item.name and item.name:match("^system_info%.report%.") then
          rows[item.name:match("([^.]+)$")] = item.props
        end
      end
      return rows
    end
    local both = reports({})
    for _, section in ipairs({ "mac", "storage" }) do
      local action = both[section].click_script
      assert_true(action:find("'/tmp/Code Base/scripts/nerv-report.py' " .. section .. " --view", 1, true) ~= nil,
        "the on-demand report must quote a source path containing spaces")
      assert_true(action:find("popup.drawing=off", 1, true) ~= nil and not both[section].script,
        "the report closes the popup and never runs during refresh")
    end
    local mac_only = reports({ disk = false })
    assert_true(mac_only.mac ~= nil and mac_only.storage == nil, "the disk row setting also hides the disk report")
    assert_true(next(reports({ actions = false })) == nil, "disabled actions include the two reports")
    installed = false
    assert_true(next(reports({})) == nil, "optional reports stay hidden without their helper")
    locator.path_exists, mock_ctx.CODE_DIR = previous, old_dir
    mock_ctx.state.system_info_items = nil
  end

  -- Check for clock
  assert(added_items.clock ~= nil, "clock item not registered via widget factory")
  assert(added_items.clock.props.position == "right", "clock should be on the right")
  assert_true(added_items.clock.props.script:find("/compiled/clock_widget", 1, true) ~= nil,
    "clock should prefer compiled helper")
  assert_true(added_items.clock.props.update_freq == nil, "clock timer should be disabled when daemon-managed")
  assert_true(added_items.system_info.props.script:find("/tmp/plugins/system_info%.sh") ~= nil, "system_info should keep the shell event wrapper")
  assert_true(added_items.system_info.props.script:find("SYSTEM_INFO_BIN='/compiled/system_info_widget'", 1, true) ~= nil,
    "routine system_info events should keep the existing compiled helper")
  assert_true(added_items.system_info.props.script:find("system_info_popup_helper", 1, true) == nil,
    "routine system_info events should not invoke the click-only popup helper")
  assert_true(added_items.system_info.props.update_freq == nil, "system_info timer should be disabled when daemon-managed")
  local system_info_env = shell_utils.env_prefix(system_info_env_values)
  assert_equal(
    added_items.system_info.props.click_script,
    "if [ -x /custom/popup_manager ]; then BARISTA_SKETCHYBAR_BIN=sketchybar "
      .. "BARISTA_POPUP_TOPOLOGY_TOKEN=generation-1 "
      .. "/custom/popup_manager switch system_info; else sketchybar -m --set system_info "
      .. "popup.drawing=toggle; fi; (" .. system_info_env
      .. "'/compiled/system_info_popup_helper' popup_refresh || " .. system_info_env
      .. "'/tmp/plugins/system_info.sh' popup_refresh) >/dev/null 2>&1 &",
    "system_info click should switch roots first, then prefer the native popup helper with the shell fallback"
  )
  local system_info_toggle_at = added_items.system_info.props.click_script:find("popup.drawing=toggle", 1, true)
  local system_info_refresh_at = added_items.system_info.props.click_script:find("/compiled/system_info_popup_helper", 1, true)
  assert_true(system_info_toggle_at ~= nil and system_info_refresh_at ~= nil and system_info_toggle_at < system_info_refresh_at,
    "system_info click should toggle before starting popup refresh")
  assert_true(added_items.clock.props.click_script:find("/custom/popup_manager switch clock", 1, true) ~= nil,
    "clock should use the shared exclusive root switch")
  assert_true(added_items.volume.props.click_script:find("popup.drawing=toggle", 1, true) ~= nil, "volume click should toggle immediately")
  assert_true(added_items.volume.props.click_script:find("/custom/popup_manager switch volume", 1, true) ~= nil,
    "volume should use the shared exclusive root switch")
  assert_equal(added_items.volume.props.script, "/tmp/plugins/volume.sh", "routine volume events should keep the shell wrapper")
  assert_true(added_items.volume.props.update_freq == nil, "native click refresh should not add a polling timer")
  assert_true(added_items.volume.props.click_script:find("/compiled/volume_popup_helper", 1, true) ~= nil, "volume click should prefer the native popup helper")
  assert_true(added_items.volume.props.click_script:find("popup_refresh || /tmp/plugins/volume.sh popup_refresh", 1, true) ~= nil, "volume click should retain the shell fallback")
  assert_true(added_items.volume.props.click_script:find("volume_click%.sh") == nil, "volume click should not query before toggling through volume_click.sh")
  assert_equal(added_items.battery.props.script, "/tmp/plugins/battery.sh 0xffa6e3a1 0xfff9e2af 0xfff38ba8 0xff89b4fa", "battery should keep the shell event wrapper")
  assert_true(added_items.battery.props.update_freq == nil, "battery timer should be disabled when daemon-managed")
  assert_true(added_items.battery.props.click_script:find("popup.drawing=toggle", 1, true) ~= nil, "battery click should toggle immediately")
  assert_true(added_items.battery.props.click_script:find("/custom/popup_manager switch battery", 1, true) ~= nil,
    "battery should use the shared exclusive root switch")
  assert_true(added_items.battery.props.click_script:find("popup_refresh", 1, true) ~= nil, "battery click should refresh popup details asynchronously")
  local compiled_summary = table.concat(compiled_calls, ",")
  assert_true(compiled_summary:find("system_info_widget", 1, true) ~= nil, "items_right should resolve the compiled system_info helper")
  assert_true(compiled_summary:find("system_info_popup_helper", 1, true) ~= nil, "items_right should resolve the native system_info popup helper")
  assert_true(compiled_summary:find("widget_manager", 1, true) ~= nil, "items_right should resolve the compiled battery helper")
  assert_true(compiled_summary:find("volume_popup_helper", 1, true) ~= nil, "items_right should resolve the compiled volume popup helper")
  assert_equal(compiled_fallbacks.volume_popup_helper, "", "volume native lookup should use an empty resolver fallback")
  assert_equal(compiled_fallbacks.system_info_popup_helper, "", "system_info native popup lookup should use an empty resolver fallback")
  assert_type(system_info_env_values, "table", "system_info helpers should receive their runtime environment")
  assert_equal(system_info_env_values.SYSTEM_INFO_BIN, "/compiled/system_info_widget", "routine system_info events should retain the existing compiled helper")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_NATIVE_DISABLE, "0", "resolved routine helper should keep native system info enabled")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_ROWS, "cpu,mem,disk,net,swap,uptime,procs", "system_info helper should receive popup rows in topology order")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_RED, "0xfff38ba8", "system_info helper should receive the red theme color")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_YELLOW, "0xfff9e2af", "system_info helper should receive the yellow theme color")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_GREEN, "0xffa6e3a1", "system_info helper should receive the green theme color")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_BLUE, "0xff89b4fa", "system_info helper should receive the blue theme color")
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_TEAL, "0xff94e2d5", "system_info helper should receive the teal theme color")
  for _, key in ipairs({ "CPU", "MEM", "DISK", "WIFI", "WIFI_OFF", "SWAP", "UPTIME" }) do
    assert_equal(system_info_env_values["BARISTA_ICON_" .. key], "icon",
      "system_info helper should retain the configured " .. key:lower() .. " icon")
  end
  assert_type(volume_env_values, "table", "volume helper should receive its runtime environment")
  assert_equal(volume_env_values.BARISTA_CONFIG_DIR, "/tmp/config", "volume helper should receive the config root")
  assert_equal(volume_env_values.BARISTA_RUNTIME_CONTEXT_DIR, "/tmp/config/cache/runtime_context", "volume helper should receive the runtime cache root")
  assert_equal(volume_env_values.BARISTA_VOLUME_POPUP_HELPER, "/compiled/volume_popup_helper", "routine volume updates should share the resolved native helper")
  assert_equal(volume_env_values.BARISTA_VOLUME_OUTPUT_IDLE, "0xffffffff", "volume helper should receive the idle output color")
  assert_equal(volume_env_values.BARISTA_MEDIA_LABEL_MAX, "72", "volume helper should receive the media label cap")

  local volume_state = nil
  local volume_output = nil
  local volume_output_1 = nil
  local volume_media = nil
  local volume_toggle = nil
  local volume_mute = nil
  local volume_startup_refresh = nil
  local volume_popup_names = {}
  local battery_settings = nil
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.props.position == "popup.volume" then
      table.insert(volume_popup_names, entry.name)
    end
    if entry.type == "item" and entry.name == "volume.state" then
      volume_state = entry
    elseif entry.type == "item" and entry.name == "volume.output" then
      volume_output = entry
    elseif entry.type == "item" and entry.name == "volume.output.1" then
      volume_output_1 = entry
    elseif entry.type == "item" and entry.name == "volume.media" then
      volume_media = entry
    elseif entry.type == "item" and entry.name == "volume.transport.toggle" then
      volume_toggle = entry
    elseif entry.type == "item" and entry.name == "volume.mute" then
      volume_mute = entry
    elseif entry.action == "exec" and type(entry.cmd) == "string"
        and entry.cmd:find("--subscribe volume volume_change", 1, true) ~= nil then
      volume_startup_refresh = entry.cmd
    elseif entry.type == "item" and entry.name == "battery.settings" then
      battery_settings = entry
    end
  end
  assert_true(volume_state ~= nil, "volume popup should expose the current audio state row")
  assert_true(volume_output ~= nil, "volume popup should expose the output device row")
  assert_true(volume_output_1 ~= nil, "volume popup should expose switchable output rows")
  assert_true(volume_output_1.props.click_script:find("media_control%.sh set%-output 1") ~= nil, "volume output switch rows should target the media helper")
  assert_true(volume_media ~= nil, "volume popup should expose now-playing state")
  assert_true(volume_toggle ~= nil, "volume popup should expose play/pause control")
  assert_true(volume_toggle.props.click_script:find("media_control%.sh playpause") ~= nil, "volume transport toggle should use the media helper")
  assert_true(volume_mute ~= nil, "volume popup should keep a mute toggle")
  assert_true(volume_mute.props.click_script:find("popup.drawing=off", 1, true) ~= nil, "volume popup actions should close the popup after execution")
  assert_equal(table.concat(volume_popup_names, "|"), table.concat({
    "volume.state",
    "volume.output",
    "volume.output.1",
    "volume.output.2",
    "volume.output.3",
    "volume.output.4",
    "volume.media",
    "volume.transport.prev",
    "volume.transport.toggle",
    "volume.transport.next",
    "volume.mute",
    "volume.settings",
  }, "|"), "volume popup should keep the compact ordered 12-row topology")
  assert_true(volume_startup_refresh ~= nil, "volume should subscribe after configuration")
  assert_true(volume_startup_refresh:find("NAME=volume SENDER=routine", 1, true) ~= nil, "volume subscription should perform one ordered native-capable startup refresh")
  assert_true(volume_startup_refresh:find("--trigger volume_change", 1, true) == nil, "volume startup should not race a separate synthetic event")
  assert_true(battery_settings ~= nil, "battery popup should keep the settings shortcut")
  assert_true(battery_settings.props.click_script:find("popup.drawing=off", 1, true) ~= nil, "battery popup actions should close the popup after execution")

  local missing_helper_items = {}
  mock_sbar.add = function(kind, name, props)
    missing_helper_items[name] = { kind = kind, props = props }
  end
  mock_ctx.compiled_script = function(name, fallback)
    if name == "system_info_popup_helper" or name == "volume_popup_helper" then
      return fallback
    end
    return "/compiled/" .. name
  end
  items_right.get_layout(mock_ctx)
  local portable_system_info = missing_helper_items.system_info
  assert_true(portable_system_info ~= nil, "system_info should remain available without its native popup helper")
  assert_true(portable_system_info.props.click_script:find("'/tmp/plugins/system_info.sh' popup_refresh", 1, true) ~= nil,
    "helper-missing system_info click should refresh through the shell path")
  assert_true(portable_system_info.props.click_script:find("system_info_popup_helper", 1, true) == nil,
    "helper-missing system_info click should not include a broken native command")
  assert_true(portable_system_info.props.click_script:find("popup_refresh ||", 1, true) == nil,
    "helper-missing system_info click should not include an empty fallback chain")

  local lua_only_items = {}
  mock_sbar.add = function(kind, name, props)
    lua_only_items[name] = { kind = kind, props = props }
  end
  mock_ctx.compiled_script = function(name, fallback)
    if name == "system_info_widget" or name == "system_info_popup_helper" then
      return fallback
    end
    return "/compiled/" .. name
  end
  items_right.get_layout(mock_ctx)
  assert_true(lua_only_items.system_info.props.script:find("BARISTA_SYSTEM_INFO_NATIVE_DISABLE='1'", 1, true) ~= nil,
    "Lua-only system_info routine events should explicitly disable stale installed helpers")
  assert_true(lua_only_items.system_info.props.script:find("SYSTEM_INFO_BIN=", 1, true) == nil,
    "Lua-only system_info routine events should not advertise a compiled helper path")
  local portable_volume = missing_helper_items.volume
  assert_true(portable_volume ~= nil, "volume should remain available without compiled helpers")
  assert_equal(portable_volume.props.script, "/tmp/plugins/volume.sh", "helper-missing routine events should remain on the shell wrapper")
  assert_true(portable_volume.props.click_script:find("popup.drawing=toggle", 1, true) ~= nil, "helper-missing click should still toggle immediately")
  assert_true(portable_volume.props.click_script:find("/tmp/plugins/volume.sh popup_refresh", 1, true) ~= nil, "helper-missing click should refresh through the shell path")
  assert_true(portable_volume.props.click_script:find("volume_popup_helper", 1, true) == nil, "helper-missing click should not include a broken native command")
  assert_true(portable_volume.props.click_script:find("popup_refresh ||", 1, true) == nil,
    "helper-missing click should not include an empty fallback chain")

  mock_ctx.state.system_info_items = {
    cpu = false,
    mem = true,
    disk = false,
    net = true,
    swap = false,
    uptime = true,
    procs = false,
  }
  local filtered_layout = items_right.get_layout(mock_ctx)
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_ROWS, "mem,net,uptime",
    "system_info topology env should preserve canonical order while omitting disabled rows")
  local filtered_procs = nil
  local filtered_activity = nil
  for _, entry in ipairs(filtered_layout) do
    if entry.type == "item" and entry.name == "system_info.procs" then
      filtered_procs = entry
    elseif entry.type == "item" and entry.name == "system_info.activity" then
      filtered_activity = entry
    end
  end
  assert_true(filtered_procs == nil, "disabled Top CPU should stay out of the system_info popup")
  assert_true(filtered_activity ~= nil,
    "system_info should retain the Activity Monitor action when Top CPU is disabled")
  local activity_action_at = filtered_activity.props.click_script:find("open %-a 'Activity Monitor'")
  local activity_close_at = filtered_activity.props.click_script:find("popup.drawing=off", 1, true)
  assert_true(activity_action_at ~= nil and activity_close_at ~= nil and activity_action_at < activity_close_at,
    "fallback Activity Monitor row should launch before closing the popup")

  mock_ctx.state.system_info_items = {
    cpu = false,
    mem = true,
    disk = false,
    net = false,
    swap = false,
    uptime = false,
    procs = true,
    actions = false,
  }
  local actions_disabled_layout = items_right.get_layout(mock_ctx)
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_ROWS, "mem,procs",
    "disabling system_info actions should not remove dynamic helper targets")
  local informational_procs = nil
  local disabled_activity = nil
  local disabled_settings = nil
  for _, entry in ipairs(actions_disabled_layout) do
    if entry.type == "item" and entry.name == "system_info.procs" then
      informational_procs = entry
    elseif entry.type == "item" and entry.name == "system_info.activity" then
      disabled_activity = entry
    elseif entry.type == "item" and entry.name == "system_info.settings" then
      disabled_settings = entry
    end
  end
  assert_true(informational_procs ~= nil,
    "disabling actions should preserve Top CPU as a dynamic metric target")
  assert_true(informational_procs.props.click_script == nil,
    "disabling actions should make Top CPU informational")
  assert_true(disabled_activity == nil and disabled_settings == nil,
    "disabling actions should omit static system_info action rows")

  mock_ctx.state.system_info_items.procs = false
  local actions_and_procs_disabled_layout = items_right.get_layout(mock_ctx)
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_ROWS, "mem",
    "disabling Top CPU and actions should leave the remaining metric allowlist intact")
  for _, entry in ipairs(actions_and_procs_disabled_layout) do
    assert_true(entry.name ~= "system_info.procs"
        and entry.name ~= "system_info.activity"
        and entry.name ~= "system_info.settings"
        and entry.name ~= "system_info.report.mac"
        and entry.name ~= "system_info.report.storage",
      "actions=false and procs=false should omit all system_info action-capable rows")
  end

  mock_ctx.state.system_info_items = {
    cpu = false,
    mem = false,
    disk = false,
    net = false,
    swap = false,
    uptime = false,
    procs = false,
  }
  items_right.get_layout(mock_ctx)
  assert_equal(system_info_env_values.BARISTA_SYSTEM_INFO_ROWS, "none",
    "system_info topology env should explicitly represent an empty native popup")
  mock_ctx.state.system_info_items = nil

  -- Check for bracket
  local found_bracket = false
  for _, entry in ipairs(layout) do
    if entry.type == "bracket" and entry.name == "right_group" then
      found_bracket = true
      local members = table.concat(entry.children or {}, ",")
      assert(members:find("clock", 1, true) and members:find("volume", 1, true)
        and members:find("battery", 1, true), "right_group should hold every right-side widget: " .. members)
    end
  end
  assert(found_bracket, "bracket not found in layout")

  print("  items_right layout test passed!")
end

local function test_items_right_agents_widget()
  print("Testing items_right agents widget...")

  local checked_hover_scripts = {}
  local function check_hover_settings(name, script)
    checked_hover_scripts[name] = true
    assert_true(script:find("BARISTA_HOVER_ANIMATION_DURATION='0'", 1, true) ~= nil,
      name .. " should forward zero hover duration to the shell handler")
    assert_true(script:find("BARISTA_HOVER_COLOR='0x44ffffff'", 1, true) ~= nil,
      name .. " should forward the configured hover color")
    assert_true(script:find("BARISTA_SKETCHYBAR_BIN='sketchybar'", 1, true) ~= nil,
      name .. " should preserve the resolved SketchyBar binary")
  end
  local mock_ctx = {
    settings = {
      font = {
        text = "Inter",
        numbers = "Inter",
        icon = "Symbols Nerd Font",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
      }
    },
    theme = { WHITE = "0xffffffff", GREEN = "0xffa6e3a1", YELLOW = "0xfff9e2af", RED = "0xfff38ba8", BLUE = "0xff89b4fa", LAVENDER = "0xffb4befe", TEAL = "0xff94e2d5", bar = { bg = "0xff1e1e2e" } },
    state = {
      appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 },
      widgets = { agents = true, afs_approvals = true },
      machine = { menu_packs = { "personal" } },
      menus = {
        extensions = {
          items = {
            {
              id = "local_model",
              label = "Local Model",
              command = "echo model",
              surface = "lmstudio",
              pack = "personal",
            },
          },
        },
      },
    },
    font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
    CONFIG_DIR = "/tmp/config",
    CODE_DIR = "/tmp/code",
    PLUGIN_DIR = "/tmp/plugins",
    SCRIPTS_DIR = "/tmp/scripts",
    widget_height = 22,
    popup_background = function() return { drawing = true } end,
    hover_script_cmd = "hover.sh",
    popup_toggle_action = function() return "toggle.sh" end,
    POST_CONFIG_DELAY = 0.1,
    SKETCHYBAR_BIN = "sketchybar",
    group_bg_color = "0x44000000",
    group_border_color = "0xffffffff",
    group_border_width = 1,
    group_corner_radius = 4,
    icon_for = function(_, d) return d end,
    state_module = { get_icon = function() return "" end },
    env_prefix = shell_utils.env_prefix,
    call_script = function(path, ...)
      local parts = { path }
      for _, arg in ipairs({ ... }) do table.insert(parts, tostring(arg)) end
      return table.concat(parts, " ")
    end,
    compiled_script = function(name, fallback)
      if name == "clock_widget" then check_hover_settings("clock", fallback) end
      return fallback
    end,
    widget_daemon_enabled = false,
    hover_color = "0x44ffffff",
    hover_animation_curve = "ease_out",
    hover_animation_duration = 0,
    prepared_menus = {
      apple_menu = {
        agent_entries = {
          tools = {
            { id = "chatgpt", label = "ChatGPT", display_label = "ChatGPT", icon = "󰚩", action = "open chatgpt" },
            { id = "claude", label = "Claude", action = "open claude-path" },
            { id = "lm_studio", label = "LM Studio", action = "open lmstudio" },
          },
          apps = {
            { id = "barista_files", label = "Barista Files", action = "open barista-files" },
            { id = "missing_tool", label = "Missing" },
          },
          workflows = {
            { id = "claude_code", label = "Claude Code", display_label = "Claude Code   ⌘⌥C", action = "launch claude-code" },
          },
        },
      },
    },
  }
  mock_ctx.widget_factory = widgets_module.create_factory(
    { add = function() end, set = function() end },
    mock_ctx.theme,
    mock_ctx.settings,
    mock_ctx.state,
    { widget_height = mock_ctx.widget_height }
  )

  local layout, _, metadata = items_right.get_layout(mock_ctx)
  local entries = {}
  local order = {}
  local found_scawfulbot_default = false
  for _, entry in ipairs(layout) do
    if entry.type == "item" then
      entries[entry.name] = entry
      table.insert(order, entry.name)
      if entry.name == "agents" or entry.name == "afs_approvals" then
        check_hover_settings(entry.name, entry.props.script)
      end
      if entry.props and entry.props.label == "scawfulbot MLX" then
        found_scawfulbot_default = true
      end
    end
  end
  local agents = entries.agents
  assert_true(agents ~= nil, "agents should render when explicitly enabled")
  assert_true(agents.props.script:find("/tmp/plugins/agents.sh", 1, true) ~= nil, "agents should run its plugin")
  assert_true(agents.props.click_script:find("agents.sh' popup", 1, true) ~= nil,
    "agents click should refresh sessions and local models")
  for _, tool in ipairs({ "codex", "claude", "cursor", "agy", "local" }) do
    assert_true(entries["agents.tool." .. tool] ~= nil, tool .. " row should render")
  end
  assert_true(entries["agents.session.4"] ~= nil and entries["agents.session.4"].props.drawing == false,
    "session slots should start hidden")
  assert_nil(entries["agents.session.5"], "reduced chat lanes should cap at 4 session slots")
  local local_models = entries.lmstudio
  assert_true(local_models ~= nil and local_models.props.position == "popup.agents",
    "local models should be a row inside the agents popup")
  assert_equal(local_models.props.label, "Local  󰅂", "local models row should stay short")
  assert_true(local_models.props.click_script:find("--set lmstudio popup.drawing=toggle", 1, true) ~= nil,
    "local models should toggle its own submenu")
  assert_equal(table.concat(metadata.submenu_parents, ","), "agents.workflows,lmstudio",
    "workflow and local model submenus should be registered")
  assert_true(local_models.props.click_script:find("--set agents.workflows popup.drawing=off", 1, true) ~= nil,
    "local models should close the sibling workflows submenu")

  -- Launchers handed over from the Apple menu.
  local chatgpt = entries["agents.tool.chatgpt"]
  assert_true(chatgpt ~= nil and chatgpt.props.position == "popup.agents", "ChatGPT should join the tool rows")
  assert_true(chatgpt.props.click_script:find("open chatgpt", 1, true) ~= nil, "ChatGPT row should launch the app")
  assert_equal(entries["agents.tool.claude"].props.click_script:find("claude-path", 1, true), nil,
    "an app that already has a tool row should not be added twice")
  assert_nil(entries["agents.tool.lm_studio"], "LM Studio stays under Local")
  assert_equal(entries["agents.app.barista_files"].props.position, "popup.agents", "Barista Files should move into the agents popup")
  assert_nil(entries["agents.app.missing_tool"], "entries without an action should be skipped")
  local workflow = entries["agents.workflow.claude_code"]
  assert_true(workflow ~= nil and workflow.props.position == "popup.agents.workflows",
    "Agentic AI launchers should live in the Workflows submenu")
  assert_equal(workflow.props.label, "Claude Code   ⌘⌥C", "workflow rows should keep their shortcut hint")
  assert_true(workflow.props.click_script:find("--set agents.workflows popup.drawing=off --set agents popup.drawing=off", 1, true) ~= nil,
    "workflow rows should close the submenu and the agents popup")
  local index = {}
  for i, name in ipairs(order) do index[name] = i end
  assert_true(index["agents.local.sep"] < index["agents.app.barista_files"]
    and index["agents.app.barista_files"] < index["agents.workflows"]
    and index["agents.workflows"] < index["lmstudio"],
    "launchers should sit between the sessions and Local")
  assert_equal(entries["lmstudio.extension.local_model"].props.position, "popup.lmstudio",
    "local model presets should live in the submenu")
  assert_true(entries["lmstudio.extension.local_model"].props.click_script:find("--set agents popup.drawing=off", 1, true) ~= nil,
    "preset rows should close the whole agents popup")
  assert_true(checked_hover_scripts.clock and checked_hover_scripts.afs_approvals,
    "clock fallback and enabled AFS approvals should receive hover settings")
  assert_true(not found_scawfulbot_default, "personal model rows should not be hardcoded by default")
  print("  items_right agents widget test passed!")
end

local function test_items_right_calendar_surface()
  print("Testing items_right calendar surface...")

  local function build_layout(widgets, task_sources, task_provider, meeting_cache_file, capture_section, capture_state, meeting_cache_max_age_seconds)
    local state = {
      appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 },
      widgets = widgets or {},
      menus = {
        calendar = {
          task_sources = task_sources,
          task_provider = task_provider,
          meeting_cache_file = meeting_cache_file,
          meeting_cache_max_age_seconds = meeting_cache_max_age_seconds,
          capture_section = capture_section,
          capture_state = capture_state,
        },
      },
    }
    local mock_ctx = {
      settings = {
        font = {
          text = "Inter",
          numbers = "JetBrains Mono",
          icon = "Symbols Nerd Font",
          style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
          sizes = { small = 12, text = 14, icon = 16, numbers = 14 },
        },
      },
      theme = {
        WHITE = "0xffffffff",
        DARK_WHITE = "0xffbac2de",
        GREEN = "0xffa6e3a1",
        YELLOW = "0xfff9e2af",
        RED = "0xfff38ba8",
        BLUE = "0xff89b4fa",
        SKY = "0xff89dceb",
        LAVENDER = "0xffb4befe",
        BG_SEC_COLR = "0x18313a46",
        bar = { bg = "0xff1e1e2e" },
      },
      state = state,
      font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
      CONFIG_DIR = "/tmp/config",
      CODE_DIR = "/tmp/code",
      PLUGIN_DIR = "/tmp/plugins",
      SCRIPTS_DIR = "/tmp/scripts",
      widget_corner_radius = 6,
      widget_height = 22,
      popup_background = function() return { drawing = true } end,
      hover_script_cmd = "hover.sh",
      POST_CONFIG_DELAY = 0.1,
      SKETCHYBAR_BIN = "sketchybar",
      group_bg_color = "0x44000000",
      group_border_color = "0xffffffff",
      group_border_width = 1,
      group_corner_radius = 4,
      icon_for = function(_, fallback) return fallback end,
      state_module = { get_icon = function() return "" end },
      env_prefix = shell_utils.env_prefix,
      call_script = shell_utils.call_script,
      compiled_script = function(_, fallback) return fallback end,
      widget_daemon_enabled = false,
      hover_color = "0x44ffffff",
      hover_border_color = "0xffffffff",
      hover_border_width = 1,
      hover_animation_curve = "ease_out",
      hover_animation_duration = 10,
    }
    mock_ctx.widget_factory = widgets_module.create_factory(
      { add = function() end, set = function() end },
      mock_ctx.theme,
      mock_ctx.settings,
      state,
      {
        widget_height = mock_ctx.widget_height,
        widget_corner_radius = mock_ctx.widget_corner_radius,
      }
    )
    return items_right.get_layout(mock_ctx)
  end

  local function find_entry(layout, name)
    for _, entry in ipairs(layout) do
      if entry.name == name then
        return entry
      end
    end
    return nil
  end

  local layout = build_layout(
    { task_focus = true },
    { "/tmp/tasks board.md" },
    "files",
    "/tmp/events cache.tsv",
    nil,
    nil,
    7200
  )
  assert_true(find_entry(layout, "task_focus") == nil, "the retired Task Pulse anchor should not render")

  local calendar_header = find_entry(layout, "clock.calendar.header")
  assert_true(calendar_header ~= nil, "calendar header should remain present")
  assert_true(calendar_header.props.update_freq == nil, "calendar popup should not poll while closed")
  assert_true(calendar_header.props.script:find("BARISTA_CALENDAR_MEETING_CACHE=", 1, true) ~= nil, "calendar should pass the opt-in meeting cache path")
  assert_true(calendar_header.props.script:find("BARISTA_CALENDAR_MEETING_MAX_AGE_SECONDS='7200'", 1, true) ~= nil,
    "calendar should pass the configured meeting cache freshness limit")
  local meeting = find_entry(layout, "clock.calendar.meeting.next")
  assert_true(meeting ~= nil, "calendar should own one cached meeting row")
  assert_equal(meeting.props.icon, "󰃰", "cached meeting should keep its calendar glyph in the icon field")
  assert_equal(meeting.props["icon.drawing"], true, "cached meeting icon should draw with the row")
  assert_true(meeting.props["icon.font"]:find("Symbols Nerd Font:", 1, true) == 1,
    "cached meeting icon should use the configured icon font")
  assert_true(meeting.props["label.font"]:find("Inter:", 1, true) == 1,
    "cached meeting label should use the text font rather than the numbers font")
  assert_true(find_entry(layout, "clock.calendar.tasks.waiting") ~= nil, "calendar should expose a distinct waiting row")
  local calendar_names = {}
  for _, entry in ipairs(layout) do
    if entry.type == "item" and entry.props.position == "popup.clock"
        and entry.name:match("^clock%.calendar%.") ~= nil then
      table.insert(calendar_names, entry.name)
    end
  end
  assert_equal(table.concat(calendar_names, "|"), table.concat({
    "clock.calendar.header",
    "clock.calendar.weekdays",
    "clock.calendar.week1",
    "clock.calendar.week2",
    "clock.calendar.week3",
    "clock.calendar.week4",
    "clock.calendar.week5",
    "clock.calendar.week6",
    "clock.calendar.summary",
    "clock.calendar.meeting.next",
    "clock.calendar.tasks.today",
    "clock.calendar.tasks.next",
    "clock.calendar.tasks.waiting",
    "clock.calendar.tasks.blocked",
  }, "|"), "calendar popup should keep the compact ordered 14-row topology")
  for _, removed_name in ipairs({
    "clock.calendar.weekend",
    "clock.calendar.progress",
    "clock.calendar.footer",
  }) do
    assert_true(find_entry(layout, removed_name) == nil, removed_name .. " should not be materialized")
  end

  print("  items_right calendar surface test passed!")
end

local function test_items_right_afs_approvals_widget()
  print("Testing items_right AFS approvals widget...")

  local function build_layout(widgets)
    local mock_ctx = {
      settings = {
        font = {
          text = "Inter",
          numbers = "Inter",
          icon = "Symbols Nerd Font",
          style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
          sizes = { small = 12, text = 14, icon = 16, numbers = 14 }
        }
      },
      theme = { WHITE = "0xffffffff", GREEN = "0xffa6e3a1", YELLOW = "0xfff9e2af", RED = "0xfff38ba8", BLUE = "0xff89b4fa", LAVENDER = "0xffb4befe", TEAL = "0xff94e2d5", bar = { bg = "0xff1e1e2e" } },
      state = {
        appearance = { widget_scale = 1.0, bar_height = 28, corner_radius = 6 },
        widgets = widgets,
      },
      font_string = function(f, s, sz) return string.format("%s:%s:%0.1f", f, s, sz) end,
      CONFIG_DIR = "/tmp/config",
      CODE_DIR = "/tmp/code",
      PLUGIN_DIR = "/tmp/plugins",
      SCRIPTS_DIR = "/tmp/scripts",
      widget_height = 22,
      popup_background = function() return { drawing = true } end,
      hover_script_cmd = "hover.sh",
      popup_toggle_action = function() return "toggle.sh" end,
      POST_CONFIG_DELAY = 0.1,
      SKETCHYBAR_BIN = "sketchybar",
      group_bg_color = "0x44000000",
      group_border_color = "0xffffffff",
      group_border_width = 1,
      group_corner_radius = 4,
      icon_for = function(_, d) return d end,
      state_module = { get_icon = function() return "" end },
      env_prefix = function() return "" end,
      call_script = function(path, ...)
        local parts = { path }
        for _, arg in ipairs({ ... }) do table.insert(parts, tostring(arg)) end
        return table.concat(parts, " ")
      end,
      compiled_script = function(_, fallback) return fallback end,
      widget_daemon_enabled = false,
      hover_color = "0x44ffffff",
      hover_animation_curve = "ease_out",
      hover_animation_duration = 10,
    }
    mock_ctx.widget_factory = widgets_module.create_factory(
      { add = function() end, set = function() end },
      mock_ctx.theme,
      mock_ctx.settings,
      mock_ctx.state,
      { widget_height = mock_ctx.widget_height }
    )
    return items_right.get_layout(mock_ctx)
  end

  local function entries_by_name(layout)
    local map = {}
    for _, entry in ipairs(layout) do
      if entry.type == "item" and entry.name then map[entry.name] = entry end
    end
    return map
  end

  -- Off by default: nothing about approvals reaches the bar.
  local off = entries_by_name(build_layout({}))
  assert_true(off["afs_approvals"] == nil, "afs_approvals must stay out of the layout unless enabled")
  assert_true(off["afs_approvals.review"] == nil, "afs_approvals popup rows must stay out when disabled")

  -- Enabled: hidden badge driven by the plugin, plus a fixed popup topology.
  local layout = build_layout({ afs_approvals = true })
  local on = entries_by_name(layout)
  local badge = on["afs_approvals"]
  assert_true(badge ~= nil, "afs_approvals badge should render when enabled")
  assert_true(badge.props.drawing == false, "badge starts hidden; the plugin shows it when something is pending")
  assert_equal(badge.props.script, "'/tmp/plugins/afs_approvals.sh'", "badge should be driven by the quoted approvals plugin path")
  assert_true(badge.props.update_freq == 60, "badge should poll the approvals queue every 60s")
  assert_true(on["afs_approvals.header"] ~= nil, "popup header row should exist")
  assert_true(on["afs_approvals.summary"] ~= nil, "popup summary row should exist")
  for row = 1, 5 do
    local entry = on["afs_approvals.row." .. row]
    assert_true(entry ~= nil, "popup row " .. row .. " should exist for the plugin to fill")
    assert_true(entry.props.drawing == false, "popup row " .. row .. " starts hidden")
  end
  local review = on["afs_approvals.review"]
  assert_true(review ~= nil, "review row should exist")
  assert_true(
    review.props.click_script:find("/tmp/plugins/afs_approvals.sh review", 1, true) ~= nil,
    "review row should call the plugin's review action"
  )

  local subscribed_woke = false
  for _, entry in ipairs(layout) do
    if entry.action == "exec" and type(entry.cmd) == "string"
      and entry.cmd:find("--subscribe afs_approvals system_woke", 1, true) then
      subscribed_woke = true
    end
  end
  assert_true(subscribed_woke, "badge should refresh after wake")
  print("  items_right AFS approvals widget test passed!")
end

run_test("items_left: layout", test_items_left_layout)
run_test("items_left: layout without yabai", test_items_left_without_yabai)
run_test("items_left: custom control center name", test_items_left_control_center_custom_name)
run_test("items_left: integration models and anchor order", test_items_left_integration_models_and_anchor_order)
run_test("items_right: layout", test_items_right_layout)
run_test("items_right: agents widget", test_items_right_agents_widget)
run_test("items_right: AFS approvals widget", test_items_right_afs_approvals_widget)
run_test("items_right: calendar surface", test_items_right_calendar_surface)
