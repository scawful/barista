local music = require("music")

local function command_ok(result)
  return result == true or result == 0
end

local function make_fixture_root()
  local tmpdir = (os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")
  local template = string.format("%s/barista_music_integration.XXXXXX", tmpdir)
  local handle = io.popen("mktemp -d " .. string.format("%q", template))
  assert_true(handle ~= nil, "run mktemp")
  local root = handle:read("*l")
  local ok = handle:close()
  assert_true(command_ok(ok) and root and root ~= "", "fixture root should be created")
  return root
end

local function mkdir(path)
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", path))), "mkdir " .. path)
end

local function build_ctx(root, overrides)
  overrides = overrides or {}
  local ctx = {
    CONFIG_DIR = "/tmp/config",
    state = {
      appearance = {
        menu_item_height = 23,
      },
      menus = {
        music = {
          title = "Studio",
          item_name = "music_studio",
          show_label = false,
          app_paths = {
            logic_pro = root .. "/Logic Pro.app",
            sp1_utility = root .. "/SP-1 Utility.app",
            roland_cloud_manager = root .. "/Roland Cloud Manager.app",
            sp404_mkii = root .. "/SP-404MKII.app",
          },
          items = {
            {
              id = "crate",
              label = "Sample Crate",
              path = root .. "/Crate",
            },
          },
        },
      },
    },
    appearance = {
      menu_item_height = 23,
    },
    settings = {
      font = {
        text = "Source Code Pro",
        icon = "Symbols Nerd Font",
        style_map = { Semibold = "Semibold", Bold = "Bold" },
        sizes = { small = 12, icon = 16 },
      },
    },
    theme = {
      WHITE = "0xffffffff",
      GREEN = "0xffa6e3a1",
      TEAL = "0xff94e2d5",
      LAVENDER = "0xffb4befe",
      RED = "0xfff38ba8",
      YELLOW = "0xfff9e2af",
      SKY = "0xff89dceb",
      PEACH = "0xfffab387",
      MAUVE = "0xffcba6f7",
      SAPPHIRE = "0xff74c7ec",
      DARK_WHITE = "0xffbac2de",
      BG_SEC_COLR = "0xff1e1e2e",
      bar = { bg = "0xff11111b" },
    },
    font_string = function(family, style, size)
      return string.format("%s:%s:%s", family, style, tostring(size))
    end,
    icon_for = function(_, fallback)
      return fallback
    end,
    paths = {
      ghostty_app = root .. "/Ghostty.app",
    },
  }

  for key, value in pairs(overrides) do
    ctx[key] = value
  end

  return ctx
end

run_test("music integration: model discovers studio app launchers", function()
  local root = make_fixture_root()
  mkdir(root .. "/Logic Pro.app")
  mkdir(root .. "/SP-1 Utility.app")
  mkdir(root .. "/Roland Cloud Manager.app")
  mkdir(root .. "/SP-404MKII.app")
  mkdir(root .. "/Crate")

  local ctx = build_ctx(root)
  -- Explicit miss: do not fall through to a real ~/Applications/YamsSP1.app.
  ctx.state.menus.music.app_paths.yams_sp1 = root .. "/__no_stemdesk__.app"
  local model = music.build_menu_model(ctx)
  assert_equal(model.title, "Studio", "menu title should follow music menu config")

  local apps = nil
  local workflow = nil
  for _, section in ipairs(model.sections) do
    if section.id == "apps" then apps = section end
    if section.id == "workflow" then workflow = section end
  end
  assert_true(apps ~= nil, "apps section should exist")
  assert_true(workflow ~= nil, "workflow section should exist")

  local app_ids = {}
  for _, entry in ipairs(apps.entries) do
    app_ids[entry.id] = entry
  end
  assert_true(app_ids.logic_pro ~= nil, "Logic Pro launcher should exist")
  assert_true(app_ids.sp1_utility ~= nil, "SP-1 Utility launcher should exist")
  assert_true(app_ids.roland_cloud_manager ~= nil, "Roland Cloud Manager launcher should exist")
  assert_true(app_ids.sp404_mkii ~= nil, "SP-404MKII launcher should exist")
  assert_true(app_ids.logic_pro.action:find("Logic Pro%.app", 1, false) ~= nil, "Logic Pro row should open the app bundle")
  -- When sp-xcx is absent, Utility remains primary (this fixture has no YamsSP1.app).
  assert_equal(app_ids.sp1_utility.primary, true, "SP-1 Utility stays primary without sp-xcx")

  local workflow_ids = {}
  for _, entry in ipairs(workflow.entries) do
    workflow_ids[entry.id] = entry
  end
  assert_true(workflow_ids.crate ~= nil, "custom workflow item should be included")
end)

run_test("music integration: widget and popup mirror Triforce-style behavior", function()
  local root = make_fixture_root()
  mkdir(root .. "/Logic Pro.app")
  mkdir(root .. "/YamsSP1.app")
  mkdir(root .. "/SP-1 Utility.app")
  mkdir(root .. "/Roland Cloud Manager.app")
  mkdir(root .. "/SP-404MKII.app")
  mkdir(root .. "/Crate")
  mkdir(root .. "/Ghostty.app")

  local ctx = build_ctx(root)
  ctx.state.menus.music.app_paths.yams_sp1 = root .. "/YamsSP1.app"
  local widget = music.create_widget({ ctx = ctx })
  assert_equal(widget.name, "music_studio", "widget should use the configured stable item name")
  assert_equal(widget.icon.string, "󰝚", "widget should default to a music glyph")
  assert_true(widget.script:match("/tmp/config/plugins/music_studio%.sh") ~= nil, "widget should route anchor behavior through music_studio.sh")
  assert_true(widget.click_script:match("popup%.drawing=toggle") ~= nil, "clicks should use a direct popup toggle")
  assert_true(widget.click_script:match("BARISTA_MUSIC_ACTION=click") == nil, "clicks should not route through the status/hover controller")
  assert_equal(widget.updates, false, "music menu should not wake on forced routine updates")

  local popup_items, popup_metadata = music.create_popup_items(ctx)
  local by_name = {}
  for _, item in ipairs(popup_items) do
    by_name[item.name] = item
  end

  assert_true(by_name["music.studio.header"] ~= nil, "popup header should exist")
  assert_true(by_name["music.studio.apps.header"] ~= nil, "apps section header should exist")
  assert_true(by_name["music.studio.apps.logic_pro"] ~= nil, "Logic Pro row should exist")
  assert_true(by_name["music.studio.apps.yams_sp1"] ~= nil, "sp-xcx row should exist")
  assert_true(by_name["music.studio.apps.sp1_utility"] ~= nil, "SP-1 Utility row should exist")
  assert_true(by_name["music.studio.apps.roland_cloud_manager"] ~= nil, "Roland Cloud Manager row should exist")
  assert_true(by_name["music.studio.apps.sp404_mkii"] ~= nil, "SP-404MKII row should exist")
  assert_true(by_name["music.studio.workflow.crate"] ~= nil, "custom workflow row should exist")
  assert_equal(by_name["music.studio.apps.logic_pro"].position, "popup.music_studio",
    "primary app rows should remain immediately available")
  assert_equal(by_name["music.studio.apps.yams_sp1"].position, "popup.music_studio",
    "sp-xcx should stay on the Music root with the other primary apps")
  assert_equal(by_name["music.studio.apps.sp1_utility"].position, "popup.music.studio.more_apps",
    "SP-1 Utility should move under More Apps when sp-xcx is primary")
  assert_equal(by_name["music.studio.apps.roland_cloud_manager"].position, "popup.music.studio.more_apps",
    "secondary app rows should move under More Apps")
  assert_true(by_name["music.studio.apps.logic_pro"].hover == true, "popup actions should opt into hover treatment")
  assert_true(by_name["music.studio.apps.logic_pro"].click_script:find("popup.drawing=off", 1, true) ~= nil, "launcher rows should close the popup after firing")
  assert_true(by_name["music.studio.apps.roland_cloud_manager"].click_script:find(
    "--set music.studio.more_apps popup.drawing=off --set music_studio popup.drawing=off",
    1,
    true
  ) ~= nil, "nested app launchers should close both popup levels")
  assert_true(#popup_metadata.submenu_parents >= 1, "secondary apps should register a nested popup")
end)

run_test("music integration: progressive disclosure preserves every launcher", function()
  local root = make_fixture_root()
  local ctx = build_ctx(root, { SKETCHYBAR_BIN = "/custom/sketchybar" })
  local function entry(id, primary)
    return {
      id = id,
      label = id,
      icon = "󰐕",
      icon_color = "0xffffffff",
      action = "open-" .. id,
      primary = primary == true,
    }
  end
  local model = {
    title = "Studio",
    ui = { item_name = "music_studio", icon = "󰝚" },
    sections = {
      {
        id = "apps",
        label = "Apps",
        color = "0xff74c7ec",
        entries = {
          entry("yams", true), entry("logic_pro", true), entry("roland_cloud_manager"),
          entry("sp404_mkii"), entry("ableton_live"), entry("garageband"),
          entry("serato_dj_pro"), entry("mpc_beats"), entry("audio_midi_setup"),
        },
      },
      {
        id = "workflow",
        label = "Workflow",
        color = "0xffa6e3a1",
        entries = {
          entry("studio_start"), entry("studio_devices"), entry("songforge_tui"),
          entry("music_guides"), entry("muzak_bounces"),
        },
      },
      {
        id = "devices",
        label = "TE Devices",
        color = "0xfffab387",
        entries = {
          entry("tp7"), entry("opz"), entry("opxy"), entry("openxy_machines"),
        },
      },
      {
        id = "kits",
        label = "Kits + Folders",
        color = "0xffcba6f7",
        entries = {
          entry("samples"), entry("opxy_wavetables"), entry("sp404_wavetables"), entry("song_pdfs"),
        },
      },
    },
  }

  local items, metadata = music.create_popup_items(setmetatable({ music_menu_model = model }, { __index = ctx }))
  local by_name = {}
  local root_rows = 0
  local more_apps_rows = 0
  local devices_rows = 0
  local kits_rows = 0
  local action_rows = 0
  for _, item in ipairs(items) do
    by_name[item.name] = item
    if item.position == "popup.music_studio" then root_rows = root_rows + 1 end
    if item.position == "popup.music.studio.more_apps" then more_apps_rows = more_apps_rows + 1 end
    if item.position == "popup.music.studio.devices" then devices_rows = devices_rows + 1 end
    if item.position == "popup.music.studio.kits" then kits_rows = kits_rows + 1 end
    if type(item.click_script) == "string" and item.click_script:find("open%-", 1, false) then
      action_rows = action_rows + 1
    end
  end

  assert_equal(root_rows, 14, "Music should render only primary actions and nested entry points initially")
  assert_equal(more_apps_rows, 8, "More Apps should contain one header and seven launchers")
  assert_equal(devices_rows, 5, "TE Devices should contain one header and four launchers")
  assert_equal(kits_rows, 5, "Kits should contain one header and four launchers")
  assert_equal(action_rows, 22, "progressive disclosure should preserve all launcher actions")
  assert_equal(table.concat(metadata.submenu_parents, "|"),
    "music.studio.more_apps|music.studio.devices|music.studio.kits",
    "Music should register More Apps, TE Devices, and Kits nested popups")
  assert_equal(by_name["music.studio.more_apps"].position, "popup.music_studio",
    "More Apps entry point should remain on the root popup")
  assert_equal(by_name["music.studio.devices"].position, "popup.music_studio",
    "TE Devices entry point should remain on the root popup")
  assert_equal(by_name["music.studio.kits"].position, "popup.music_studio",
    "Kits entry point should remain on the root popup")
  assert_equal(by_name["music.studio.more_apps"].click_script,
    "/custom/sketchybar -m --set music.studio.devices popup.drawing=off --set music.studio.kits popup.drawing=off --set music.studio.more_apps popup.drawing=toggle",
    "More Apps should close its siblings and toggle directly")
  assert_equal(by_name["music.studio.devices"].click_script,
    "/custom/sketchybar -m --set music.studio.more_apps popup.drawing=off --set music.studio.kits popup.drawing=off --set music.studio.devices popup.drawing=toggle",
    "TE Devices should close its siblings and toggle directly")
  assert_equal(by_name["music.studio.kits"].click_script,
    "/custom/sketchybar -m --set music.studio.more_apps popup.drawing=off --set music.studio.devices popup.drawing=off --set music.studio.kits popup.drawing=toggle",
    "Kits should close its siblings and toggle directly")
  assert_true(by_name["music.studio.apps.roland_cloud_manager"].click_script:find(
    "open%-roland_cloud_manager; /custom/sketchybar %-m %-%-set music%.studio%.more_apps popup%.drawing=off %-%-set music_studio popup%.drawing=off"
  ) ~= nil, "nested launcher should retain its action and close both popup levels")
  assert_true(by_name["music.studio.devices.tp7"].click_script:find(
    "open%-tp7; /custom/sketchybar %-m %-%-set music%.studio%.devices popup%.drawing=off %-%-set music_studio popup%.drawing=off"
  ) ~= nil, "TE device launchers should close Devices and Music together")

  local sparse_model = {
    title = "Studio",
    ui = { item_name = "music_studio", icon = "󰝚" },
    sections = {
      { id = "apps", label = "Apps", color = "0xff74c7ec", entries = { entry("logic_pro", true) } },
    },
  }
  local sparse_items, sparse_metadata = music.create_popup_items(
    setmetatable({ music_menu_model = sparse_model }, { __index = ctx })
  )
  local sparse_by_name = {}
  for _, item in ipairs(sparse_items) do sparse_by_name[item.name] = item end
  assert_equal(#sparse_metadata.submenu_parents, 0, "empty secondary groups should not register nested popups")
  assert_nil(sparse_by_name["music.studio.more_apps"], "empty More Apps should stay hidden")
  assert_nil(sparse_by_name["music.studio.kits"], "empty Kits should stay hidden")

  local one_child_model = {
    title = "Studio",
    ui = { item_name = "music_studio", icon = "󰝚" },
    sections = {
      {
        id = "apps",
        label = "Apps",
        color = "0xff74c7ec",
        entries = { entry("logic_pro", true), entry("garageband") },
      },
    },
  }
  local one_child_items = music.create_popup_items(
    setmetatable({ music_menu_model = one_child_model }, { __index = ctx })
  )
  local one_child_by_name = {}
  for _, item in ipairs(one_child_items) do one_child_by_name[item.name] = item end
  assert_equal(one_child_by_name["music.studio.more_apps"].click_script,
    "/custom/sketchybar -m --set music.studio.more_apps popup.drawing=toggle",
    "a lone Music child should not target a missing sibling")

  local kits_only_items = music.create_popup_items(setmetatable({
    music_menu_model = {
      title = "Studio",
      ui = { item_name = "music_studio", icon = "󰝚" },
      sections = {
        {
          id = "kits",
          label = "Kits + Folders",
          color = "0xffcba6f7",
          entries = { entry("samples") },
        },
      },
    },
  }, { __index = ctx }))
  local kits_only_by_name = {}
  for _, item in ipairs(kits_only_items) do kits_only_by_name[item.name] = item end
  assert_equal(kits_only_by_name["music.studio.kits"].click_script,
    "/custom/sketchybar -m --set music.studio.kits popup.drawing=toggle",
    "a lone Kits child should not target a missing More Apps sibling")
end)

run_test("music integration: exposes configured popup parent name", function()
  local root = make_fixture_root()
  local ctx = build_ctx(root)
  ctx.state.menus.music.item_name = "studio_menu"

  assert_equal(music.get_item_name(ctx), "studio_menu", "popup manager should be able to register the configured item name")

  local model = music.build_menu_model(ctx)
  local popup_items = music.create_popup_items(setmetatable({ music_menu_model = model }, { __index = ctx }))
  assert_equal(popup_items[1].position, "popup.studio_menu", "popup rows should attach to the configured item name")
end)

run_test("music integration: YAMS Takes opens without starting capture", function()
  local root = make_fixture_root()
  local app = root .. "/Test YAMS.app"
  local ctx = build_ctx(root)
  ctx.state.menus.music.app_paths.yams = app
  for _, row in ipairs(music.create_popup_items(ctx)) do
    assert_true(row.name ~= "music.studio.takes", "absent YAMS should hide Takes")
  end
  mkdir(app)
  local items, metadata = music.create_popup_items(ctx)
  local rows = {}
  for _, item in ipairs(items) do rows[item.name] = item end
  local anchor = rows["music.studio.takes"]
  assert_equal(anchor.position, "popup.music_studio")
  assert_true(table.concat(metadata.submenu_parents, "|"):find("music.studio.takes", 1, true))
  assert_true(anchor.click_script:find("jam-status", 1, true))
  assert_true(not anchor.click_script:find("yams-jam", 1, true))
  assert_true(anchor.click_script:find('armed) title="Armed"', 1, true))
  assert_equal(rows["music.studio.takes.sep"].position, "popup.music.studio.takes")
  local actions = {
    show = "YAMS Quick Record", start = "Start take", stop = "Stop & save",
    mark = "Mark favorite", reveal = "Reveal takes", arm = "Arm rolling capture",
    last30 = "Save last 30 seconds", last120 = "Save last 2 minutes",
    last300 = "Save last 5 minutes", disarm = "Disarm rolling capture",
  }
  for verb, label in pairs(actions) do
    local item = rows["music.studio.takes." .. verb]
    assert_equal(item.position, "popup.music.studio.takes")
    assert_equal(item.label, label)
    local script = item.click_script
    assert_true(script:find("'" .. app .. "/Contents/Resources/yams-jam' " .. verb .. ";", 1, true))
    assert_true(script:find("music.studio.takes popup.drawing=off --set music_studio popup.drawing=off", 1, true))
    local _, calls = script:gsub("yams%-jam' %w+;", "")
    assert_equal(calls, 1, "each take row sends exactly one command")
  end
end)

run_test("music integration: TR-1000 submenu, Jam Triage, TP-7 Companion, and YAMS Hub", function()
  local root = make_fixture_root()
  local app = root .. "/yams.app"
  local helper = root .. "/scripts/tr1000_web_open.sh"
  mkdir(app)
  mkdir(root .. "/scripts")
  mkdir(root .. "/Ghostty.app")
  assert_true(command_ok(os.execute(string.format("printf '#!/bin/sh\\n' > %q && chmod +x %q", helper, helper))),
    "create executable tr1000_web_open.sh fixture")

  local ctx = build_ctx(root, { CONFIG_DIR = root, SKETCHYBAR_BIN = "/custom/sketchybar" })
  ctx.state.menus.music.app_paths.yams = app

  local items, metadata = music.create_popup_items(ctx)
  local rows = {}
  for _, item in ipairs(items) do rows[item.name] = item end

  assert_equal(rows["music.studio.apps.yams"].label, "YAMS Studio Hub",
    "YAMS primary launcher should use YAMS Studio Hub label")
  assert_true(rows["music.studio.apps.yams"].click_script:find("yams%.app", 1, false) ~= nil,
    "YAMS Studio Hub should open yams.app")

  local tr1000 = rows["music.studio.tr1000"]
  assert_true(tr1000 ~= nil, "TR-1000 submenu anchor should exist")
  assert_equal(tr1000.position, "popup.music_studio", "TR-1000 submenu should sit on root popup")
  assert_true(table.concat(metadata.submenu_parents, "|"):find("music.studio.tr1000", 1, true) ~= nil,
    "TR-1000 should register as a nested popup")

  assert_true(rows["music.studio.tr1000.web"] ~= nil, "TR-1000 Remote Web UI row should exist")
  assert_equal(rows["music.studio.tr1000.web"].position, "popup.music.studio.tr1000")
  assert_true(rows["music.studio.tr1000.web"].click_script:find("tr1000_web_open.sh", 1, true) ~= nil,
    "TR-1000 Remote Web UI should invoke tr1000_web_open.sh helper")
  assert_true(rows["music.studio.tr1000.web"].click_script:find(
    "--set music.studio.tr1000 popup.drawing=off --set music_studio popup.drawing=off", 1, true) ~= nil,
    "TR-1000 Remote Web UI should close nested and parent popups")

  assert_true(rows["music.studio.tr1000.web_lan"] ~= nil, "TR-1000 Portable Web UI (LAN + QR) row should exist")
  assert_equal(rows["music.studio.tr1000.web_lan"].position, "popup.music.studio.tr1000")
  assert_equal(rows["music.studio.tr1000.web_lan"].label, "TR-1000 Portable Web UI (LAN + QR)")
  assert_true(rows["music.studio.tr1000.web_lan"].click_script:find('tr1000_web_open.sh" --lan', 1, true) ~= nil,
    "TR-1000 Portable Web UI should invoke tr1000_web_open.sh --lan")

  assert_true(rows["music.studio.tr1000.app_bridge"] ~= nil, "TR-1000 App Bridge Doctor row should exist")
  assert_equal(rows["music.studio.tr1000.app_bridge"].position, "popup.music.studio.tr1000")
  assert_true(rows["music.studio.tr1000.app_bridge"].click_script:find("tr1000_app_bridge.py doctor", 1, true) ~= nil,
    "TR-1000 App Bridge Doctor should run tr1000_app_bridge.py doctor")

  assert_true(rows["music.studio.tr1000.tui"] ~= nil, "TR-1000 Terminal Controller row should exist")
  assert_true(rows["music.studio.tr1000.tui"].click_script:find("studio tr1000 ui", 1, true) ~= nil,
    "TR-1000 Terminal Controller should launch studio tr1000 ui")

  assert_true(rows["music.studio.tr1000.audit"] ~= nil, "TR-1000 Project Audit / Status row should exist")
  assert_true(rows["music.studio.tr1000.audit"].click_script:find("studio tr1000 status", 1, true) ~= nil,
    "TR-1000 audit row should check studio tr1000 status")
  assert_true(rows["music.studio.tr1000.audit"].click_script:find("studio tr1000 organize", 1, true) ~= nil,
    "TR-1000 audit row should run studio tr1000 organize")

  assert_true(rows["music.studio.tr1000.yams_surface"] ~= nil, "YAMS TR-1000 Surface row should exist")
  assert_true(rows["music.studio.tr1000.yams_surface"].click_script:find("--panel tr1000", 1, true) ~= nil,
    "YAMS TR-1000 Surface should open YAMS with --panel tr1000")

  assert_true(rows["music.studio.workflow.studio_triage"] ~= nil, "Studio Jam Triage row should exist")
  assert_equal(rows["music.studio.workflow.studio_triage"].position, "popup.music_studio")
  assert_true(rows["music.studio.workflow.studio_triage"].click_script:find("studio triage", 1, true) ~= nil,
    "Studio Jam Triage should run studio triage")

  assert_true(rows["music.studio.devices.tp7_companion"] ~= nil, "TP-7 Companion row should exist")
  assert_equal(rows["music.studio.devices.tp7_companion"].position, "popup.music.studio.devices")
  assert_true(rows["music.studio.devices.tp7_companion"].click_script:find("studio tp7 ports", 1, true) ~= nil,
    "TP-7 Companion should run studio tp7 ports")

  assert_true(rows["music.studio.devices.yams_triage"] ~= nil, "YAMS Audio Triage row should exist")
  assert_true(rows["music.studio.devices.yams_triage"].click_script:find("--panel triage", 1, true) ~= nil,
    "YAMS Audio Triage should open YAMS with --panel triage")
end)
