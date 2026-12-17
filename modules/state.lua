-- State Management Module
-- Centralized state persistence and live updates
-- v1.1.0 - Added state versioning for migrations

local state = {}
local json = require("json")

local HOME = os.getenv("HOME")
local CONFIG_DIR = os.getenv("BARISTA_CONFIG_DIR") or (HOME .. "/.config/sketchybar")
local STATE_FILE = CONFIG_DIR .. "/state.json"

-- State version for migrations
local STATE_VERSION = 2

local LEGACY_DEFAULT_TASK_SOURCES = {
  "~/src/folio/tasks/active.md",
  "~/src/hobby/oracle-of-secrets/Docs/oracle.org",
}

-- Save writes are immediate today; keep dirty tracking explicit.
local dirty_flag = false

-- Forward declaration for save_immediate (defined after sanitize_state/merge_defaults)
local save_immediate

-- Default state structure
local default_state = {
  _version = STATE_VERSION,  -- Track state schema version
  widgets = {
    system_info = true,
    network = true,
    clock = true,
    volume = true,
    battery = true,
    task_focus = false,
  },
  appearance = {
    theme = "default",
    bar_height = 28,
    corner_radius = 0,
    bar_color = "0xC021162F",
    blur_radius = 30,
    bar_padding_left = 14,
    bar_padding_right = 14,
    bar_margin = 0,
    bar_y_offset = 0,
    bar_border_width = 0,
    bar_border_color = "0x00000000",
    clock_font_style = "Semibold",
    widget_scale = 1.0,
    auto_more_space_scaling = true,
    auto_display_density = true,
    more_space_widget_scale_boost = 0.08,
    widget_corner_radius = 6,
    popup_padding = 6,
    popup_corner_radius = 10,
    popup_border_width = 1,
    popup_border_color = "0x30cdd6f4",
    popup_bg_color = "0xE021162F",
    popup_blur_radius = 20,
    popup_shadow = true,
    popup_item_height = 0,
    popup_item_corner_radius = 4,
    menu_padding = 6,
    menu_font_style = "Regular",
    menu_header_font_style = "Semibold",
    menu_font_size_offset = 0,
    menu_item_height = 23,
    menu_header_height = 25,
    menu_item_corner_radius = 6,
    menu_label_color = "0xffe8edf7",
    menu_popup_bg_color = "0xE021162F",
    hover_color = "0x40f5c2e7",
    hover_border_color = "0x60cdd6f4",
    hover_border_width = 1,
    hover_animation_curve = "sin",
    hover_animation_duration = 8,
    submenu_hover_color = "0x80cba6f7",
    submenu_idle_color = "0x00000000",
    submenu_close_delay = 0.25,
    submenu_hover_corner_radius = 6,
    submenu_hover_padding_left = 4,
    submenu_hover_padding_right = 4,
    group_bg_color = "0x30313244",
    group_border_color = "0x20585b70",
    group_border_width = 1,
    group_corner_radius = 6,
    font_icon = "Hack Nerd Font",
    font_text = "Source Code Pro",
    font_numbers = "SF Mono",
    font_popup = "SF Pro",
  },
  icons = {
    apple = "",       -- System menu icon (customizable)
    quest = "󰯙",       -- Material Design triforce (F0BD9)
    settings = "",    -- FontAwesome gear (F013)
    clock = "",       -- FontAwesome clock (F017)
    calendar = "",    -- FontAwesome calendar (F073)
    battery = "",    -- FontAwesome battery (F240)
    wifi = "󰖩",        -- Material Design wifi (F05A9)
    wifi_off = "",   -- Optional override for disconnected Wi-Fi
    volume = "",     -- FontAwesome volume (F028)
    cpu = "",
    memory = "",
    disk = "",
    swap = "",
    uptime = "",
  },
  widget_colors = {},
  space_icons = {},
  space_modes = {},
  space_modes_by_uuid = {},
  space_mode_uuids = {},
  window_defaults = {
    apps = {},
  },
  spaces = {
    creator_mode = "per_display",
    right_click_close = "confirm",
    reorder_mode = "menu",
    modifier_reorder_enabled = true,
    context_menu_on_right_click = true,
    swap_indicator = true,
    merge_front_app = true,
    experimental_diff_updates = true,
    max_spaces_per_display = 8,
    min_spaces_per_display = 1,
    destroy_non_empty_policy = "allow",
    new_space_layout = "default",
    window_move_policy = "preserve",
    locked_spaces = {},
  },
  system_info_items = {
    cpu = false,
    mem = true,
    disk = true,
    net = true,
    swap = true,
    uptime = true,
    procs = true,
    docs = true,
    actions = true,
  },
  modes = {
    window_manager = "auto",
    runtime_backend = "auto",
    widget_daemon = "auto",
  },
  toggles = {
    yabai_shortcuts = true,
    stack_indicator = true,
  },
  workflow = {
    scratchpad = {
      width_pct = 75,
      height_pct = 75,
      terminal_cmd = "",
      files_cmd = "yazi",
    },
    emacs = {
      client_bin = "emacsclient",
      app_name = "Emacs",
      capture_key = "",
    },
    files = {
      picker = "auto",
      default_root = "~/src",
    },
  },
  paths = {
    scripts_dir = "",
  },
  machine = {
    profile_variant = "",
    restricted = false,
    menu_packs = {},
    allowed_features = {},
  },
  menus = {
    apple = {
      enabled = true,   -- false hides the Apple chip; control_center leads
      show_missing = false,
      items = {},
      custom = {},
      sections = {},
      hover = {},
    },
    oracle = {
      sections = {},
      triforce = {
        label = "",
        icon = "",
        title = "",
        show_label = false,
      },
    },
    music = {
      item_name = "music_studio",
      title = "Music Studio",
      label = "",
      icon = "",
      show_label = false,
      update_freq = 300,
      app_paths = {},
      items = {},
    },
    calendar = {
      task_provider = "files",
      task_sources = {},
      meeting_cache_file = "",
      meeting_cache_max_age_seconds = 86400,
    },
    apps = {
      enabled = true,
      file = "data/project_shortcuts.json",
      default_action = "terminal",
      items = {},
    },
    work = {
      google_apps = {},
      apps_file = "data/work_apps.local.json",
      workspace_domain = "",
    },
    extensions = {
      enabled = true,
      file = "data/interface_extensions.local.json",
      files = {},
      packs = {},
      items = {},
    },
  },
  integrations = {
    control_center = {
      enabled = false,
      item_name = "control_center",
    },
  },
  debug = {
    verbose_logging = false,
    hotload_enabled = false,
    popup_debug = false,
    widget_refresh_ms = 500,
  },
}

-- Utility functions
local function merge_defaults(target, defaults)
  for key, value in pairs(defaults) do
    if type(value) == "table" then
      target[key] = merge_defaults(target[key] or {}, value)
    elseif target[key] == nil then
      target[key] = value
    end
  end
  return target
end

local function sanitize_state(data)
  if type(data.widgets) ~= "table" then data.widgets = {} end
  if type(data.widget_colors) ~= "table" then data.widget_colors = {} end
  if type(data.appearance) ~= "table" then data.appearance = {} end
  if type(data.toggles) ~= "table" then data.toggles = {} end
  if type(data.workflow) ~= "table" then data.workflow = {} end
  if type(data.workflow.scratchpad) ~= "table" then data.workflow.scratchpad = {} end
  if type(data.workflow.emacs) ~= "table" then data.workflow.emacs = {} end
  if type(data.workflow.files) ~= "table" then data.workflow.files = {} end
  if type(data.icons) ~= "table" then data.icons = {} end
  if type(data.modes) ~= "table" then data.modes = {} end
  if type(data.paths) ~= "table" then data.paths = {} end
  if type(data.machine) ~= "table" then data.machine = {} end
  if type(data.machine.menu_packs) ~= "table" then data.machine.menu_packs = {} end
  if type(data.machine.allowed_features) ~= "table" then data.machine.allowed_features = {} end
  if type(data.integrations) ~= "table" then data.integrations = {} end
  if type(data.debug) ~= "table" then data.debug = {} end
  if type(data.space_modes) ~= "table" then data.space_modes = {} end
  if type(data.space_modes_by_uuid) ~= "table" then data.space_modes_by_uuid = {} end
  if type(data.space_mode_uuids) ~= "table" then data.space_mode_uuids = {} end
  if type(data.window_defaults) ~= "table" then data.window_defaults = {} end
  if type(data.window_defaults.apps) ~= "table" then data.window_defaults.apps = {} end
  if type(data.spaces) ~= "table" then data.spaces = {} end
  if type(data.menus) ~= "table" then data.menus = {} end
  if type(data.menus.apple) ~= "table" then data.menus.apple = {} end
  if type(data.menus.oracle) ~= "table" then data.menus.oracle = {} end
  if type(data.menus.music) ~= "table" then data.menus.music = {} end
  if type(data.menus.calendar) ~= "table" then data.menus.calendar = {} end
  if type(data.menus.work) ~= "table" then data.menus.work = {} end
  if type(data.menus.extensions) ~= "table" then data.menus.extensions = {} end
  local apps_menu = type(data.menus.apps) == "table" and data.menus.apps or {}
  local legacy_projects_menu = type(data.menus.projects) == "table" and data.menus.projects or {}
  apps_menu = merge_defaults(apps_menu, legacy_projects_menu)
  data.menus.apps = apps_menu
  data.menus.projects = nil
  if type(data.menus.apple.items) ~= "table" then data.menus.apple.items = {} end
  if type(data.menus.apple.custom) ~= "table" then data.menus.apple.custom = {} end
  if type(data.menus.apple.sections) ~= "table" then data.menus.apple.sections = {} end
  if type(data.menus.apple.hover) ~= "table" then data.menus.apple.hover = {} end
  if type(data.menus.oracle.sections) ~= "table" then data.menus.oracle.sections = {} end
  if type(data.menus.oracle.triforce) ~= "table" then data.menus.oracle.triforce = {} end
  data.menus.oracle.triforce.update_freq = nil
  if type(data.menus.music.app_paths) ~= "table" then data.menus.music.app_paths = {} end
  if type(data.menus.music.items) ~= "table" then data.menus.music.items = {} end
  if type(data.menus.calendar.task_sources) ~= "table" and type(data.menus.calendar.task_sources) ~= "string" then
    data.menus.calendar.task_sources = {}
  end
  if type(data.menus.apps.items) ~= "table" then data.menus.apps.items = {} end
  if type(data.menus.work.google_apps) ~= "table" then data.menus.work.google_apps = {} end
  if type(data.menus.extensions.files) ~= "table" then data.menus.extensions.files = {} end
  if type(data.menus.extensions.packs) ~= "table" then data.menus.extensions.packs = {} end
  if type(data.menus.extensions.items) ~= "table" then data.menus.extensions.items = {} end

  -- Handle space_icons
  if type(data.space_icons) ~= "table" then
    data.space_icons = {}
  else
    local has_string_key = false
    for key, _ in pairs(data.space_icons) do
      if type(key) == "string" then
        has_string_key = true
        break
      end
    end
    if not has_string_key then
      data.space_icons = {}
    end
  end
  if type(data.space_icons) == "table" and next(data.space_icons) == nil then
    data.space_icons = nil
  end

  if type(data.system_info_items) ~= "table" then
    data.system_info_items = {}
  end

  -- Legacy migration: `widgets.yabai_status` was replaced by
  -- `integrations.control_center.enabled`.
  if data.widgets.yabai_status ~= nil then
    local legacy_enabled = data.widgets.yabai_status ~= false
    if type(data.integrations.control_center) ~= "table" then
      data.integrations.control_center = {}
    end
    if data.integrations.control_center.enabled == nil then
      data.integrations.control_center.enabled = legacy_enabled
    end
    data.widgets.yabai_status = nil
  end
end

function state.normalize(data)
  if type(data) ~= "table" then
    data = {}
  end
  sanitize_state(data)
  merge_defaults(data, default_state)
  sanitize_state(data)
  return data
end

-- Migrate state from old version to new version
local function migrate_state(data, from_version, to_version)
  -- Migration 0 -> 1: Add _version field
  if (from_version or 0) < 1 and to_version >= 1 then
    data._version = 1
  end
  -- Migration 1 -> 2: remove the former shared personal task defaults only
  -- when they are still unmodified on a non-Personal profile. Version 1 did
  -- not record provenance, so custom lists and explicit v2 opt-ins must win.
  if (from_version or 0) < 2 and to_version >= 2 then
    local menus = type(data.menus) == "table" and data.menus or nil
    local calendar = menus and type(menus.calendar) == "table" and menus.calendar or nil
    local widgets = type(data.widgets) == "table" and data.widgets or nil
    local sources = calendar and calendar.task_sources or nil
    local legacy_sources = type(sources) == "table" and #sources == #LEGACY_DEFAULT_TASK_SOURCES
    if legacy_sources then
      for index, value in ipairs(LEGACY_DEFAULT_TASK_SOURCES) do
        if sources[index] ~= value then
          legacy_sources = false
          break
        end
      end
    end
    local explicit_task_opt_in = calendar and (
      calendar.task_provider ~= nil
      or calendar.meeting_cache_file ~= nil
      or calendar.meeting_cache_max_age_seconds ~= nil
      or (widgets and widgets.task_focus ~= nil)
    )
    local profile_name = type(data.profile) == "string" and data.profile or "minimal"
    if profile_name ~= "personal" and legacy_sources and not explicit_task_opt_in then
      calendar.task_provider = "files"
      calendar.task_sources = {}
      calendar.meeting_cache_file = ""
      data.widgets = widgets or {}
      data.widgets.task_focus = false
    end
    data._version = 2
  end
  return data
end

-- Load state from disk
function state.load()
  local data
  local file = io.open(STATE_FILE, "r")
  if file then
    local contents = file:read("*a")
    file:close()
    local ok, decoded = pcall(json.decode, contents)
    if ok and type(decoded) == "table" then
      data = decoded
    elseif contents and contents ~= "" then
      local backup_path = STATE_FILE .. ".bak"
      local renamed = os.rename(STATE_FILE, backup_path)
      if renamed then
        print("Barista: corrupt state.json backed up to " .. backup_path)
      else
        print("Barista: corrupt state.json could not be backed up to " .. backup_path)
      end
    end
  end

  if not data then
    data = {}
  end

  -- Check version and migrate if needed
  local loaded_version = data._version or 0
  if loaded_version < STATE_VERSION then
    data = migrate_state(data, loaded_version, STATE_VERSION)
    data._version = STATE_VERSION
    -- Save migrated state immediately after normalizing legacy keys/defaults.
    state.normalize(data)
    save_immediate(data)
  else
    state.normalize(data)
  end

  return data
end

-- Get current state version
function state.get_version()
  return STATE_VERSION
end

-- Save state to disk (internal, immediate write)
save_immediate = function(data)
  sanitize_state(data)
  local ok, encoded = pcall(json.encode, data)
  if ok then
    local tmp_file = STATE_FILE .. ".tmp"
    local wf = io.open(tmp_file, "w")
    if wf then
      wf:write(encoded)
      wf:close()
      os.rename(tmp_file, STATE_FILE)
      dirty_flag = false
      return true
    end
  end
  return false
end

-- Save state to disk (with debouncing)
function state.save(data, immediate)
  if immediate then
    return save_immediate(data)
  end
  
  dirty_flag = true
  return save_immediate(data)
end

-- Force immediate save (for critical updates)
function state.save_immediate(data)
  return save_immediate(data)
end

-- Check if state is dirty
function state.is_dirty()
  return dirty_flag
end

-- Mark state as clean
function state.mark_clean()
  dirty_flag = false
end

-- Update a specific key path in state
-- Example: state.update(data, "appearance.bar_height", 30)
function state.update(data, key_path, value)
  local keys = {}
  for key in key_path:gmatch("[^.]+") do
    table.insert(keys, key)
  end

  local current = data
  for i = 1, #keys - 1 do
    if type(current[keys[i]]) ~= "table" then
      current[keys[i]] = {}
    end
    current = current[keys[i]]
  end

  local old_value = current[keys[#keys]]
  current[keys[#keys]] = value
  -- Only save if value actually changed
  if old_value ~= value then
    return state.save(data, false)
  end
  return true
end

-- Get a specific value from state
function state.get(data, key_path, default)
  local keys = {}
  for key in key_path:gmatch("[^.]+") do
    table.insert(keys, key)
  end

  local current = data
  for _, key in ipairs(keys) do
    if type(current) ~= "table" or current[key] == nil then
      return default
    end
    current = current[key]
  end

  return current
end

-- Toggle a boolean value
function state.toggle(data, key_path)
  local current = state.get(data, key_path, false)
  return state.update(data, key_path, not current)
end

-- Widget helpers
function state.widget_enabled(data, name)
  if data.widgets[name] == nil then
    return true
  end
  return data.widgets[name]
end

function state.toggle_widget(data, name)
  local current = state.widget_enabled(data, name)
  data.widgets[name] = not current
  -- Widget toggles don't need immediate save
  return state.save(data, false)
end

-- Appearance helpers
function state.set_appearance(data, key, value)
  if not data.appearance then
    data.appearance = {}
  end
  -- Only save if value actually changed
  if data.appearance[key] ~= value then
    data.appearance[key] = value
    return state.save(data, false)
  end
  return true
end

function state.get_appearance(data, key, default)
  if not data.appearance then
    return default
  end
  return data.appearance[key] or default
end

-- Icon helpers
function state.set_icon(data, name, glyph)
  if not data.icons then
    data.icons = {}
  end
  -- Only save if value actually changed
  if data.icons[name] ~= glyph then
    data.icons[name] = glyph
    return state.save(data, false)
  end
  return true
end

function state.get_icon(data, name, default)
  if not data.icons then
    return default
  end
  return data.icons[name] or default
end

-- Space icon helpers
function state.set_space_icon(data, space_num, glyph)
  if not data.space_icons then
    data.space_icons = {}
  end
  local key = tostring(space_num)
  -- Only save if value actually changed
  if data.space_icons[key] ~= glyph then
    data.space_icons[key] = glyph
    return state.save(data, false)
  end
  return true
end

function state.set_space_mode(data, space_num, mode)
  if not data.space_modes then
    data.space_modes = {}
  end
  local key = tostring(space_num)
  local new_value = mode
  if mode == "" then
    new_value = nil
  end
  local bindings = data.space_mode_uuids
  local bound_uuid = type(bindings) == "table" and bindings[key] or nil
  -- Only save if value actually changed
  if data.space_modes[key] ~= new_value or (new_value == nil and bound_uuid) then
    data.space_modes[key] = new_value
    -- An explicit legacy edit replaces this index's former UUID preference.
    -- Unchanged values keep their UUID so opening older editors is harmless.
    if bound_uuid then
      bindings[key] = nil
      if type(data.space_modes_by_uuid) == "table" then
        data.space_modes_by_uuid[bound_uuid] = nil
      end
    end
    return state.save(data, false)
  end
  return true
end

function state.get_space_mode(data, space_num, default)
  if not data.space_modes then
    return default
  end
  return data.space_modes[tostring(space_num)] or default
end

function state.list_space_modes(data)
  if type(data.space_modes) ~= "table" then
    return {}
  end
  return data.space_modes
end

function state.get_space_icon(data, space_num, default)
  if not data.space_icons then
    return default
  end
  return data.space_icons[tostring(space_num)] or default
end

-- Widget color helpers
function state.set_widget_color(data, widget_name, color)
  if not data.widget_colors then
    data.widget_colors = {}
  end
  -- Only save if value actually changed
  if data.widget_colors[widget_name] ~= color then
    data.widget_colors[widget_name] = color
    return state.save(data, false)
  end
  return true
end

function state.get_widget_color(data, widget_name, default)
  if not data.widget_colors then
    return default
  end
  return data.widget_colors[widget_name] or default
end

-- Integration helpers
function state.get_integration(data, integration_name)
  if not data.integrations or not data.integrations[integration_name] then
    return default_state.integrations[integration_name] or {}
  end
  return data.integrations[integration_name]
end

function state.update_integration(data, integration_name, key, value)
  if not data.integrations then
    data.integrations = {}
  end
  if not data.integrations[integration_name] then
    data.integrations[integration_name] = {}
  end
  -- Only save if value actually changed
  if data.integrations[integration_name][key] ~= value then
    data.integrations[integration_name][key] = value
    return state.save(data, false)
  end
  return true
end

return state
