-- Oracle workflow integration for Barista.
-- The Triforce and Oracle dock group share their launcher bindings in
-- ~/.config/barista/oracle.json (BARISTA_ORACLE_BINDING overrides it).

local oracle = {}

local locator = require("tool_locator")
local ui = require("ui_builder")

local state = locator.load_state()
local state_paths = state and type(state.paths) == "table" and state.paths or {}
local CODE_DIR = locator.resolve_code_dir({ state = state })
local ORACLE_DIR = os.getenv("BARISTA_ORACLE_DIR")
  or state_paths.oracle
  or (CODE_DIR .. "/hobby/oracle-of-secrets")
local TRIFORCE_WIDGET = os.getenv("BARISTA_TRIFORCE_WIDGET")
  or state_paths.triforce_widget
  or locator.command_path("oos-triforce-widget")
  or ""

oracle.config = {
  repo_path = ORACLE_DIR,
  z3dk_repo = os.getenv("BARISTA_Z3DK_DIR") or state_paths.z3dk or (CODE_DIR .. "/hobby/z3dk"),
  triforce_widget = TRIFORCE_WIDGET,
  status_script = os.getenv("BARISTA_ORACLE_STATUS_SCRIPT")
    or state_paths.oracle_status_script
    or (ORACLE_DIR .. "/Scripts/Build/oos-triforce.sh"),
  handoff = ORACLE_DIR .. "/.context/scratchpad/agent_handoff.md",
  tracker = ORACLE_DIR .. "/oracle.org",
  workflow_plan = ORACLE_DIR .. "/Docs/Planning/Plans/development_workflow_alignment_2026-03-28.md",
  runbook = ORACLE_DIR .. "/RUNBOOK.md",
}

local section_defaults = {
  yaze = { label = "Edit", order = 2, color_key = "BLUE", enabled = true, limit = 5, icon = "󰯙", presentation = "direct" },
  play = { label = "Play", order = 4, color_key = "GREEN", enabled = true, limit = 4, icon = "󰐃", presentation = "direct" },
  tools = { label = "Tools", order = 10, color_key = "LAVENDER", enabled = true, limit = 4, icon = "󰆍", presentation = "direct" },
}

-- One read of oracle.json per model build; a missing or invalid file gives {}.
local function read_json_file(path)
  local ok_json, json = pcall(require, "json")
  local handle = ok_json and io.open(path, "r") or nil
  if not handle then
    return {}
  end
  local contents = handle:read("*a")
  handle:close()
  local ok_decode, data = pcall(json.decode, contents or "")
  if ok_decode and type(data) == "table" then
    return data
  end
  return {}
end

local function load_binding()
  return read_json_file(os.getenv("BARISTA_ORACLE_BINDING")
    or ((os.getenv("HOME") or "") .. "/.config/barista/oracle.json"))
end

local function binding_path(binding, key)
  local value = binding[key]
  if type(value) ~= "string" or value == "" then
    return nil
  end
  return locator.expand_path(value) or value
end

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

local function path_exists(path, want_dir)
  return locator.path_exists(path, want_dir)
end

local function path_is_executable(path)
  return locator.path_is_executable(path)
end

local function shell_quote(value)
  return string.format("%q", tostring(value or ""))
end

local function bash_literal(value)
  return "'" .. tostring(value or ""):gsub("'", "'\"'\"'") .. "'"
end

local function open_app_action(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  -- Main and Preview share a bundle identifier. Request this exact bundle.
  return "/usr/bin/open -n -a " .. bash_literal(path)
end

local function terminal_action(command, ctx)
  local function debounced_command(key, raw_command)
    if not raw_command or raw_command == "" then
      return ""
    end
    local raw_key = tostring(key or "action"):gsub("[^%w]+", "_")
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
    if command and command ~= "" then
      return debounced_command(
        "ghostty_terminal",
        string.format("open -na %s --args -e /bin/zsh -lc %s", shell_quote(ghostty_app), shell_quote(command))
      )
    end
    return debounced_command("ghostty_terminal", string.format("open -na %s", shell_quote(ghostty_app)))
  end
  if command and command ~= "" then
    return string.format("osascript -e 'tell application \"Terminal\" to do script %q'", command)
  end
  return "open -a Terminal"
end

local function binary_action(path)
  if type(path) ~= "string" or path == "" then
    return ""
  end
  return shell_quote(path)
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

local function repo_action(command)
  if not command or command == "" then
    return ""
  end
  return string.format(
    "bash -lc %q",
    string.format("cd %s && %s", shell_quote(oracle.config.repo_path), command)
  )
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

local function get_field(value, path)
  if type(path) == "string" then
    local parts = {}
    for part in path:gmatch("[^.]+") do
      table.insert(parts, part)
    end
    path = parts
  end
  for _, part in ipairs(path or {}) do
    if type(value) ~= "table" then
      return nil
    end
    value = value[part]
  end
  return value
end

local function finishline_color(level)
  local colors = {
    ok = "0xffa6e3a1",
    warn = "0xfff9e2af",
    error = "0xfff38ba8",
  }
  return colors[level] or "0xff89b4fa"
end

local function current_density(state)
  local appearance = state and state.appearance or {}
  local menu_item_height = normalize_number(appearance.menu_item_height) or 23
  if menu_item_height <= 21 then
    return "compact"
  end
  if menu_item_height >= 26 then
    return "comfortable"
  end
  return "default"
end

local function ui_config(ctx)
  local menus = ctx and ctx.state and ctx.state.menus or {}
  local oracle_menu = type(menus.oracle) == "table" and menus.oracle or {}
  local triforce = type(oracle_menu.triforce) == "table" and oracle_menu.triforce or {}
  local sections = type(oracle_menu.sections) == "table" and oracle_menu.sections or {}

  return {
    raw = oracle_menu,
    triforce = {
      label = type(triforce.label) == "string" and triforce.label or "",
      icon = type(triforce.icon) == "string" and triforce.icon or "",
      title = type(triforce.title) == "string" and triforce.title or "",
      show_label = normalize_bool(triforce.show_label) == true,
    },
    sections = sections,
  }
end

local function section_setting(ui, section_id)
  local sections = ui and ui.sections or {}
  local value = sections[section_id]
  if type(value) == "table" then
    return value
  end
  return {}
end

local function section_enabled(ui, section_id)
  local defaults = section_defaults[section_id] or {}
  local enabled = normalize_bool(section_setting(ui, section_id).enabled)
  if enabled == nil then
    return defaults.enabled ~= false
  end
  return enabled
end

local function section_label(ui, section_id)
  local defaults = section_defaults[section_id] or {}
  local label = section_setting(ui, section_id).label
  if type(label) == "string" and label ~= "" then
    return label
  end
  return defaults.label or section_id
end

local function section_order(ui, section_id)
  local defaults = section_defaults[section_id] or {}
  local order = normalize_number(section_setting(ui, section_id).order)
  return order or defaults.order or 100
end

local function section_limit(ui, section_id)
  local defaults = section_defaults[section_id] or {}
  local limit = normalize_number(section_setting(ui, section_id).limit)
  return limit or defaults.limit
end

local function build_state(ctx)
  local repo_ok = path_exists(oracle.config.repo_path, true)
  -- Live status belongs to the event/on-open controller. Keeping config-model
  -- construction in-process avoids blocking a reload on the Oracle Python/git
  -- snapshot; tests and callers may still inject one deterministic snapshot.
  local status = ctx and type(ctx.oracle_status_snapshot) == "table"
    and ctx.oracle_status_snapshot
    or {}
  local finish_line = get_field(status, "finish_line") or {}
  local focus = get_field(finish_line, "focus") or {}
  local ui = ui_config(ctx)

  local binding = (ctx and type(ctx.oracle_binding) == "table" and ctx.oracle_binding) or load_binding()
  local controller = (ctx and ctx.CONFIG_DIR or locator.resolve_config_dir()) .. "/plugins/oracle_triforce.sh"

  -- Mesen2 OOS: oracle.json mesen_app; mesen-run is the fallback because
  -- SketchyBar's PATH often lacks the dotfiles bin.
  local mesen_action = ""
  local mesen_app = (ctx and type(ctx.paths) == "table" and ctx.paths.mesen_app)
    or binding_path(binding, "mesen_app")
  if mesen_app and path_exists(mesen_app, true) then
    mesen_action = open_app_action(mesen_app)
  else
    local mesen_run_bin, mesen_run_ok = locator.resolve_mesen_run(ctx or {})
    if mesen_run_ok and mesen_run_bin then
      mesen_action = binary_action(mesen_run_bin)
    end
  end

  -- Z3Studio native harness & eval app
  local z3studio_action = ""
  local home_dir = os.getenv("HOME") or ""
  local z3studio_candidates = {
    (ctx and type(ctx.paths) == "table" and ctx.paths.z3studio_app) or "",
    binding_path(binding, "z3studio_app") or "",
    home_dir ~= "" and (home_dir .. "/Applications/Z3Studio.app") or "",
    CODE_DIR .. "/hobby/z3cli/macos/build/Build/Products/Release/Z3Studio.app",
  }
  for _, candidate in ipairs(z3studio_candidates) do
    if candidate ~= "" and path_exists(candidate, true) then
      z3studio_action = open_app_action(candidate)
      break
    end
  end

  -- z3ed opens in a terminal inside the Oracle source folder.
  local z3ed_action = ""
  local z3ed_bin = binding_path(binding, "z3ed")
  local source_dir = binding_path(binding, "source_dir")
  if z3ed_bin and path_exists(z3ed_bin) and source_dir and path_exists(source_dir, true) then
    local command = string.format(
      "cd %s && clear && printf 'z3ed\\n\\n' && %s --help; printf '\\n'; exec /bin/zsh -l",
      shell_quote(source_dir),
      shell_quote(z3ed_bin)
    )
    z3ed_action = terminal_action(command, ctx)
  end

  -- Main test ROM: oracle.json main_test_command, run by oracle_triforce.sh.
  -- The label belongs to the actual pinned play ROM.
  local main_test_action = ""
  local main_test_label = "Main test ROM"
  if type(binding.main_test_label) == "string" and binding.main_test_label ~= "" then
    main_test_label = binding.main_test_label
  elseif type(binding.main_test_devbuild) == "string" then
    local beta = binding.main_test_devbuild:match("oracle%-beta%-b(%d+[%d%.]*)%-")
    if beta then
      main_test_label = "OoS-b" .. beta
    end
  end
  if type(binding.main_test_command) == "string" and binding.main_test_command ~= "" then
    main_test_action = "bash -lc " .. bash_literal(string.format(
      "nohup %s launch_main_test >/tmp/oos-launch-main-test.log 2>&1 &",
      bash_literal(controller)
    ))
  end

  local function folder_action(key)
    local folder = binding_path(binding, key)
    if folder and path_exists(folder, true) then
      return "open " .. shell_quote(folder)
    end
    return ""
  end

  local density = current_density(ctx and ctx.state or {})
  local widget_icon = ui.triforce.icon
  if widget_icon == "" then
    widget_icon = ctx and ctx.icon_for and ctx.icon_for("triforce", "󰯙") or "󰯙"
  end
  local menu_title = ui.triforce.title
  if menu_title == "" then
    menu_title = "Oracle of Secrets"
  end
  local widget_label = ui.triforce.label
  if widget_label == "" then
    widget_label = finish_line.status_line or focus.label or "Oracle"
  end

  return {
    repo_ok = repo_ok,
    ui = ui,
    mesen_action = mesen_action,
    z3studio_action = z3studio_action,
    z3ed_action = z3ed_action,
    main_test_action = main_test_action,
    main_test_label = main_test_label,
    stable_app = binding_path(binding, "stable_yaze_app"),
    stable_version = binding.stable_yaze_version,
    dev_launcher = binding_path(binding, "dev_launcher"),
    atlas_url = binding.atlas_url or "http://127.0.0.1:55260/atlas",
    source_action = folder_action("source_dir"),
    notes_action = folder_action("notes_dir"),
    menu_title = menu_title,
    show_label = ui.triforce.show_label,
    widget_label = widget_label,
    widget_label_override = ui.triforce.label,
    widget_icon = widget_icon,
    alerts_level = finish_line.alerts_level or "warn",
    density = density,
    triforce_widget = oracle.config.triforce_widget,
    status_script = oracle.config.status_script,
  }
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
  }
end

local function take_entries(entries, limit)
  local result = {}
  local max_items = limit or #entries
  for index, entry in ipairs(entries or {}) do
    if index > max_items then
      break
    end
    table.insert(result, entry)
  end
  return result
end

-- opts.extension_items (the "triforce" surface) are accepted but not shown:
-- keep the project launcher list compact.
function oracle.build_menu_model(ctx, opts)
  opts = opts or {}
  local state = build_state(ctx)
  local ui = state.ui

  local function add_section(model_sections, section_id, entries)
    if not section_enabled(ui, section_id) then
      return
    end
    entries = take_entries(entries or {}, section_limit(ui, section_id))
    if #entries == 0 then
      return
    end
    table.insert(model_sections, {
      id = section_id,
      label = section_label(ui, section_id),
      order = section_order(ui, section_id),
      color = theme_color(ctx, section_defaults[section_id].color_key, "WHITE"),
      icon = section_defaults[section_id].icon or "",
      presentation = section_defaults[section_id].presentation or "submenu",
      entries = entries,
    })
  end

  local sections = {}

  local scripts = (ctx and ctx.CONFIG_DIR or locator.resolve_config_dir()) .. "/scripts/"
  local editors = {
    make_entry("open_project", "Yaze OoS", "󰯙",
      "/usr/bin/python3 " .. bash_literal(scripts .. "oracle_yaze_hub.py") .. " open-yaze",
      { prominent = true, icon_color = theme_color(ctx, "BLUE") }),
  }
  if state.dev_launcher and path_exists(state.dev_launcher) then
    table.insert(editors, make_entry("dev", "Yaze Dev", "󰯙",
      "/usr/bin/python3 " .. bash_literal(scripts .. "oracle_yaze_hub.py") .. " open-yaze-dev",
      { icon_color = theme_color(ctx, "MAUVE") }))
  end
  if state.stable_app and path_exists(state.stable_app, true) and type(state.stable_version) == "string"
      and state.stable_version:match("^%d+%.%d+%.%d+$") then
    table.insert(editors, make_entry("stable", "Yaze " .. state.stable_version, "󰯙",
      "/usr/bin/open " .. bash_literal(state.stable_app)))
  end
  table.insert(editors, make_entry("roms", "ROM Library", "󰋩",
    "/usr/bin/python3 " .. bash_literal(scripts .. "oracle_rom_library.py") .. " --open"))
  table.insert(editors, make_entry("atlas", "Oracle Atlas", "󰖟", "/usr/bin/open " .. bash_literal(state.atlas_url)))
  add_section(sections, "yaze", editors)

  local play_entries = {}
  if state.main_test_action ~= "" then
    table.insert(play_entries, make_entry(
      "launch_main_test",
      state.main_test_label or "Main test ROM",
      "󰙨",
      state.main_test_action,
      { prominent = true }
    ))
  end
  if state.mesen_action ~= "" then
    table.insert(play_entries, make_entry("mesen", "Mesen2-OOS", "󰊗", state.mesen_action))
  end
  add_section(sections, "play", play_entries)

  local tool_entries = {}
  if state.z3studio_action ~= "" then
    table.insert(tool_entries, make_entry("z3studio", "Z3Studio", "󰚩", state.z3studio_action))
  end
  if state.z3ed_action ~= "" then
    table.insert(tool_entries, make_entry("z3ed", "z3ed terminal", "󰆍", state.z3ed_action))
  end
  if state.source_action ~= "" then
    table.insert(tool_entries, make_entry("source", "Oracle source", "󰉋", state.source_action))
  end
  if state.notes_action ~= "" then
    table.insert(tool_entries, make_entry("notes", "Oracle notes", "󰠮", state.notes_action))
  end
  add_section(sections, "tools", tool_entries)

  table.sort(sections, function(a, b)
    if a.order == b.order then
      return a.id < b.id
    end
    return a.order < b.order
  end)

  return {
    title = state.menu_title,
    state = state,
    sections = sections,
  }
end

local function flatten_model(model, include_header)
  local items = {}

  if include_header then
    table.insert(items, {
      type = "header",
      name = "oracle.header",
      label = model.title or "Oracle",
    })
  end

  local first = true
  for _, section in ipairs(model.sections or {}) do
    if not first then
      table.insert(items, {
        type = "separator",
        name = "oracle.sep." .. section.id,
      })
    end
    first = false

    table.insert(items, {
      type = "header",
      name = "oracle." .. section.id .. ".header",
      label = section.label,
    })

    for _, entry in ipairs(section.entries or {}) do
      if entry.type == "header" then
        table.insert(items, {
          type = "header",
          name = "oracle." .. section.id .. "." .. entry.id,
          label = entry.label,
        })
      elseif entry.type == "separator" then
        table.insert(items, {
          type = "separator",
          name = "oracle." .. section.id .. "." .. entry.id,
        })
      else
        table.insert(items, {
          type = "item",
          name = "oracle." .. section.id .. "." .. entry.id,
          icon = entry.icon,
          icon_color = entry.icon_color,
          label_color = entry.label_color,
          label = entry.label,
          action = entry.action,
        })
      end
    end
  end

  return items
end

local function append_popup_entries(items, ctx, parent_popup, name_prefix, section, style)
  local title_font = style.font_header or popup_font(ctx, "Bold", ctx and ctx.settings and ctx.settings.font and ctx.settings.font.sizes and ctx.settings.font.sizes.small or 11)
  local row_font = style.font_small or popup_font(ctx, "Semibold", ctx and ctx.settings and ctx.settings.font and ctx.settings.font.sizes and ctx.settings.font.sizes.small or 11)

  for _, entry in ipairs(section.entries or {}) do
    local base_name = name_prefix .. "." .. entry.id
    if entry.type == "header" then
      ui.header(items, parent_popup, base_name, entry.label, {
        style = style,
        font = title_font,
        color = section.color,
      })
    elseif entry.type == "separator" then
      ui.separator(items, parent_popup, base_name, {
        style = style,
        font = row_font,
      })
    else
      ui.row(items, parent_popup, base_name, {
        style = style,
        icon = { string = entry.icon, color = entry.icon_color or section.color },
        label = truncate_label(entry.label, 40),
        font = row_font,
        label_color = entry.label_color or style.label_color,
        action = entry.action,
        prominent = entry.prominent,
      })
    end
  end
end

local function popup_items_from_model(model, ctx)
  local items = {}
  local style = popup_style(ctx)
  local title_font = style.font_header or popup_font(ctx, "Bold", ctx and ctx.settings and ctx.settings.font and ctx.settings.font.sizes and ctx.settings.font.sizes.small or 11)
  local accent = finishline_color(model.state.alerts_level)

  ui.header(items, "triforce", "oracle.triforce.header", model.title or "Oracle Workflow", {
    style = style,
    icon = { string = model.state.widget_icon, color = accent },
    font = title_font,
    color = theme_color(ctx, "WHITE"),
  })

  local visible_sections = {}
  for _, section in ipairs(model.sections or {}) do
    if section.presentation == "direct" then
      table.insert(visible_sections, section)
    end
  end

  if #visible_sections > 0 then
    ui.separator(items, "triforce", "oracle.triforce.meta.sep", {
      style = style,
      font = style.font_small,
    })
  end

  for index, section in ipairs(visible_sections) do
    if index > 1 then
      ui.separator(items, "triforce", "oracle.triforce.sep." .. section.id, {
        style = style,
        font = style.font_small,
      })
    end
    ui.header(items, "triforce", "oracle.triforce." .. section.id .. ".header", section.label, {
      style = style,
      font = title_font,
      color = section.color,
    })
    append_popup_entries(items, ctx, "triforce", "oracle.triforce." .. section.id, section, style)
  end

  return items
end

function oracle.create_triforce_widget(opts)
  opts = opts or {}
  local ctx = opts.ctx or {}
  local model = opts.model or oracle.build_menu_model(ctx)
  local state = model.state
  if not state.repo_ok then
    return nil
  end

  local color = finishline_color(state.alerts_level)
  local popup_background = opts.popup_background or {
    drawing = true,
    color = "0xf01e1e2e",
    corner_radius = 8,
    border_width = 2,
    border_color = "0xffcdd6f4",
    padding_left = 8,
    padding_right = 8,
  }
  popup_background.drawing = popup_background.drawing ~= false

  local item = {
    name = "triforce",
    position = opts.position or "left",
    icon = {
      string = state.widget_icon,
      font = opts.icon_font or { family = "Symbols Nerd Font", size = 14 },
      color = color,
      padding_left = 6,
      padding_right = 4,
    },
    label = {
      string = state.show_label and truncate_label(state.widget_label, 24) or "",
      drawing = state.show_label == true,
      font = popup_font(ctx, "Bold", 11) or { style = "Bold", size = 11 },
      color = color,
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
      background = popup_background,
    },
  }

  if ctx.CONFIG_DIR then
    local controller_script = shell_quote(ctx.CONFIG_DIR .. "/plugins/oracle_triforce.sh")
    local controller_env = {}
    if path_is_executable(state.status_script) then
      table.insert(controller_env, "BARISTA_ORACLE_REPO_PATH=" .. shell_quote(oracle.config.repo_path))
      table.insert(controller_env, "BARISTA_ORACLE_STATUS_BIN=" .. shell_quote(state.status_script))
    end
    if path_is_executable(state.triforce_widget) then
      table.insert(controller_env, "BARISTA_TRIFORCE_WIDGET_BIN=" .. shell_quote(state.triforce_widget))
    end
    if state.widget_label_override ~= "" then
      table.insert(controller_env, "BARISTA_TRIFORCE_LABEL_OVERRIDE=" .. bash_literal(state.widget_label_override))
    end
    if ctx.SKETCHYBAR_BIN then
      table.insert(controller_env, "BARISTA_SKETCHYBAR_BIN=" .. shell_quote(ctx.SKETCHYBAR_BIN))
    end
    table.insert(controller_env, controller_script)
    item.script = table.concat(controller_env, " ")
  elseif path_is_executable(state.triforce_widget) then
    item.script = state.triforce_widget
  end

  if item.script and item.script ~= "" then
    local refresh_script = string.format(
      "SENDER=popup_refresh NAME=%s %s",
      shell_quote(item.name),
      item.script
    )
    local toggle_script = opts.popup_toggle_script
      or ui.toggle(item.name, {
        sketchybar_bin = ctx.SKETCHYBAR_BIN,
        popup_manager_script = ctx.popup_manager_script,
        popup_topology_token = ctx.popup_topology_token,
      })
    item.click_script = string.format(
      "%s; (%s) >/dev/null 2>&1 &",
      toggle_script,
      refresh_script
    )
  end

  return item
end

function oracle.create_triforce_popup_items(ctx)
  local model = ctx and ctx.oracle_menu_model or nil
  if not model then
    model = oracle.build_menu_model(ctx)
  end
  if not model.state.repo_ok then
    return {}
  end
  return popup_items_from_model(model, ctx)
end

function oracle.create_popup_items(ctx)
  return flatten_model(oracle.build_menu_model(ctx), true)
end

function oracle.create_menu_items(ctx)
  return flatten_model(oracle.build_menu_model(ctx), true)
end

function oracle.create_apple_menu_entry(ctx, opts)
  return nil
end

return oracle
