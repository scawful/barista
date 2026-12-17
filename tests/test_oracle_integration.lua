local oracle = require("oracle")

local function command_ok(result)
  return result == true or result == 0
end

local function make_fixture_root()
  local tmpdir = (os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")
  local template = string.format("%s/barista_oracle_integration.XXXXXX", tmpdir)
  local handle = io.popen("mktemp -d " .. string.format("%q", template))
  assert_true(handle ~= nil, "run mktemp")
  local root = handle:read("*l")
  local ok = handle:close()
  assert_true(command_ok(ok) and root and root ~= "", "fixture root should be created")
  return root
end

local function build_ctx(overrides)
  overrides = overrides or {}
  local ctx = {
    CONFIG_DIR = "/tmp/config",
    state = {
      appearance = {
        menu_item_height = 23,
      },
      menus = {
        oracle = {
          triforce = {
            title = "Zelda Hacking",
            show_label = false,
          },
          sections = {
            play = { enabled = true },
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
        style_map = { Semibold = "Semibold", Bold = "Bold" },
        sizes = { small = 12 },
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
      MAGENTA = "0xffcba6f7",
      SAPPHIRE = "0xff74c7ec",
      DARK_WHITE = "0xffbac2de",
      BG_SEC_COLR = "0xff1e1e2e",
      bar = { bg = "0xff11111b" },
    },
    scripts = {
      runtime_update = "/tmp/runtime_update.sh",
      set_appearance = "/tmp/set_appearance.sh",
      oracle_layout = "/tmp/oracle_layout.sh",
      open_control_panel = "/tmp/open_control_panel.sh",
      open_oracle_agent_manager = "/tmp/open_oracle_agent_manager.sh",
      yabai_control = "/tmp/yabai_control.sh",
    },
    call_script = function(path, ...)
      local parts = { path }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, tostring(arg))
      end
      return table.concat(parts, " ")
    end,
    open_path = function(path)
      return "open " .. path
    end,
    icon_for = function(_, fallback)
      return fallback
    end,
    font_string = function(family, style, size)
      return string.format("%s:%s:%s", family, style, tostring(size))
    end,
    oracle_status_snapshot = {
      finish_line = {
        status_line = "Maku 0 • dirty",
        alerts_level = "warn",
        focus = {
          title = "Play Maku Tree at 0 crystals",
          label = "Maku 0",
          detail = "Verify message and icon state.",
          command = "./Scripts/Build/oos-session.sh maku --crystals 0",
        },
        today = {
          {
            title = "Maku 1",
            action = "session-maku-1",
            command = "./Scripts/Build/oos-session.sh maku --crystals 1",
          },
        },
        next = {
          {
            title = "Maku 3 / 5 / 7",
            action = "session-maku-3",
            command = "./Scripts/Build/oos-session.sh maku --crystals 3",
          },
        },
        blocked = {
          {
            title = "APU deadlock",
            action = "open-handoff",
          },
        },
      },
      commands = {
        quick = "./Scripts/Build/oos-quick.sh 168",
        verify = "./Scripts/Build/oos-verify.sh 168",
        sessions = {
          maku0 = "./Scripts/Build/oos-session.sh maku --crystals 0",
          maku3 = "./Scripts/Build/oos-session.sh maku --crystals 3",
          d6 = "./Scripts/Build/oos-session.sh d6",
          menu = "./Scripts/Build/oos-session.sh menu",
        },
      },
    },
  }

  for key, value in pairs(overrides) do
    ctx[key] = value
  end

  if type(overrides.state) == "table" then
    ctx.state = overrides.state
  end
  if overrides.appearance == nil then
    ctx.appearance = ctx.state and ctx.state.appearance or ctx.appearance
  end

  return ctx
end

-- oracle.json fixture: launcher entries and their exact destinations.
local function fixture_binding(root)
  local z3ed = root .. "/z3ed"
  assert_true(command_ok(os.execute(string.format("mkdir -p %q %q %q", root .. "/source", root .. "/notes", root .. "/Mesen2 OOS.app"))), "binding dirs")
  local z3ed_file = assert(io.open(z3ed, "w"))
  z3ed_file:write("#!/bin/sh\nexit 0\n")
  z3ed_file:close()
  assert_true(command_ok(os.execute(string.format("chmod +x %q", z3ed))), "z3ed fixture should be executable")
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", root .. "/Yaze Stable.app"))), "stable app fixture")
  return {
    stable_yaze_app = root .. "/Yaze Stable.app",
    stable_yaze_version = "0.8.0",
    repo = root .. "/source",
    version = 168,
    mesen_app = root .. "/Mesen2 OOS.app",
    z3ed = z3ed,
    main_test_command = "printf 'main test'",
    review_url = "http://127.0.0.1:55250/",
    source_dir = root .. "/source",
    notes_dir = root .. "/notes",
  }
end

run_test("oracle integration: shared model respects section visibility overrides", function()
  local root = make_fixture_root()
  local mesen_run = root .. "/mesen-run"
  local mesen_file = io.open(mesen_run, "w")
  assert_true(mesen_file ~= nil, "mesen fixture should be writable")
  mesen_file:write("#!/bin/sh\nexit 0\n")
  mesen_file:close()
  assert_true(command_ok(os.execute(string.format("chmod +x %q", mesen_run))), "mesen fixture should be executable")

  local binding = fixture_binding(root)
  binding.z3studio_app = root .. "/Z3Studio Fixture.app"
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", binding.z3studio_app))), "Z3Studio app fixture")
  local model = oracle.build_menu_model(build_ctx({ paths = { mesen_run = mesen_run }, oracle_binding = binding }))
  local by_id = {}
  for _, section in ipairs(model.sections) do
    by_id[section.id] = section
  end

  assert_equal(model.title, "Zelda Hacking", "menu title should follow the broader Zelda hub")
  assert_true(by_id.play ~= nil, "play section should exist")
  assert_nil(by_id.review, "review section removed")
  assert_true(by_id.yaze ~= nil, "yaze section should exist")
  assert_nil(by_id.build, "build section removed")
  assert_true(by_id.tools ~= nil, "tools section should exist")
  assert_nil(by_id.apps, "apps section is gone (2026-11-16 8-item set)")
  assert_equal(#model.sections, 3, "sections: edit, play, tools")
  local order = {}
  for _, section in ipairs(model.sections) do
    for _, entry in ipairs(section.entries) do table.insert(order, entry.id) end
  end
  assert_equal(table.concat(order, ","), "open_project,stable,roms,atlas,launch_main_test,mesen,z3studio,z3ed,source,notes",
    "project and stable launchers precede play and tools")
  local studio = by_id.tools.entries[1]
  assert_equal(studio.label, "Z3Studio", "first tool opens Z3Studio")
  assert_equal(studio.action, "/usr/bin/open -n -a '" .. binding.z3studio_app:gsub("'", "'\"'\"'") .. "'",
    "Z3Studio opens the bound app bundle")
end)

run_test("oracle integration: triforce-surface extensions are not listed (2026-11-16 yaze hub)", function()
  local model = oracle.build_menu_model(build_ctx(), {
    extension_items = {
      { id = "oracle_prototype_lab", label = "Prototype Lab", icon = "󰯙", action = "'/tmp/open-prototype-lab.sh'" },
    },
  })
  for _, section in ipairs(model.sections) do
    for _, entry in ipairs(section.entries) do
      assert_true(entry.id ~= "oracle_prototype_lab", "extension rows are no longer part of the triforce popup")
    end
  end
end)

run_test("oracle integration: triforce widget uses runtime overrides", function()
  local widget = oracle.create_triforce_widget({ ctx = build_ctx() })
  assert_true(widget ~= nil, "widget should be created")
  assert_equal(widget.icon.string, "󰯙", "widget should use the current triforce glyph")
  assert_equal(widget.label.drawing, false, "widget should default to icon-only")
  assert_nil(widget.update_freq, "triforce should not install a polling timer")
  assert_true(widget.script:match("/tmp/config/plugins/oracle_triforce%.sh") ~= nil, "widget should route anchor behavior through oracle_triforce.sh")
  assert_true(widget.click_script:match("popup%.drawing=toggle") ~= nil, "clicks should use a direct popup toggle")
  local toggle_at = widget.click_script:find("popup.drawing=toggle", 1, true)
  local refresh_at = widget.click_script:find("SENDER=popup_refresh", 1, true)
  assert_true(toggle_at ~= nil and refresh_at ~= nil and toggle_at < refresh_at, "clicks should toggle before starting async status refresh")
  assert_true(widget.click_script:find(">/dev/null 2>&1 &", 1, true) ~= nil, "status refresh should run in the background")
  assert_true(widget.click_script:match("BARISTA_TRIFORCE_ACTION=click") == nil, "clicks should not route toggle ownership through the controller")
end)

run_test("oracle integration: Main test row runs oracle.json main_test_command", function()
  local row
  for _, item in ipairs(oracle.create_triforce_popup_items(build_ctx({ oracle_binding = { main_test_command = "true" } }))) do
    if item.name == "oracle.triforce.play.launch_main_test" then row = item end
  end
  assert_true(row ~= nil, "main_test_command should add the Main test row")
  assert_equal(row.label, "Main test ROM", "row label")
  assert_true(row.click_script:find("launch_main_test", 1, true) ~= nil, "row should use the controller action")
  assert_true(row.click_script:find("/tmp/oos-launch-main-test.log", 1, true) ~= nil, "launch should have a dedicated log")
  assert_true(row.click_script:find("oos_play.py", 1, true) == nil, "Main test stays separate from the Play window")
  for _, item in ipairs(oracle.create_triforce_popup_items(build_ctx({ oracle_binding = {} }))) do
    assert_true(item.name ~= "oracle.triforce.play.launch_main_test", "no main_test_command, no Main test row")
  end
end)

run_test("oracle integration: Main test label names the pinned build", function()
  local row
  for _, item in ipairs(oracle.create_triforce_popup_items(build_ctx({
    oracle_binding = {
      main_test_command = "true",
      main_test_label = "OoS-b68.1",
    },
  }))) do
    if item.name == "oracle.triforce.play.launch_main_test" then row = item end
  end
  assert_true(row ~= nil, "labeled Main test row should exist")
  assert_equal(row.label, "OoS-b68.1", "VoiceOver/dock label should name the build")
end)

run_test("oracle integration: outdated play rows are gone (2026-11-07)", function()
  local by_name = {}
  for _, item in ipairs(oracle.create_triforce_popup_items(build_ctx({ oracle_status_snapshot = {} }))) do
    by_name[item.name] = item
  end
  for _, old in ipairs({ "play_status", "play_latest", "play_now", "launch_test", "launch_ganondorf", "launch_stable" }) do
    assert_nil(by_name["oracle.triforce.play." .. old], old .. " row should be removed")
  end
  assert_nil(by_name["oracle.triforce.focus"], "focus row should be gone")
  assert_nil(by_name["oracle.triforce.rom"], "ROM row should be gone")
end)

run_test("oracle integration: mesen row falls back to mesen-run without the app", function()
  local root = make_fixture_root()
  local mesen_run = root .. "/mesen-run"
  local mesen_file = io.open(mesen_run, "w")
  assert_true(mesen_file ~= nil, "mesen fixture should be writable")
  mesen_file:write("#!/bin/sh\nexit 0\n")
  mesen_file:close()
  assert_true(command_ok(os.execute(string.format("chmod +x %q", mesen_run))), "mesen fixture should be executable")

  local model = oracle.build_menu_model(build_ctx({
    paths = { mesen_run = mesen_run, mesen_app = root .. "/missing/Mesen2 OOS.app" },
  }))
  assert_equal(model.state.mesen_action, string.format("%q", mesen_run), "mesen row should run mesen-run when the app is missing")
end)

run_test("oracle integration: configured anchor label is passed to refresh", function()
  local ctx = build_ctx()
  ctx.state.menus.oracle.triforce.label = "Zelda $(echo unsafe)"
  ctx.state.menus.oracle.triforce.show_label = true
  local widget = oracle.create_triforce_widget({ ctx = ctx })

  assert_equal(widget.label.string, "Zelda $(echo unsafe)", "configured label should render before refresh")
  assert_equal(widget.label.drawing, true, "configured label should honor show_label")
  assert_true(widget.click_script:find("BARISTA_TRIFORCE_LABEL_OVERRIDE='Zelda $(echo unsafe)'", 1, true) ~= nil, "async refresh should preserve and quote the configured label")
end)

run_test("oracle integration: Open Oracle project routes through the yaze hub", function()
  local locator = require("tool_locator")
  local resolve = locator.resolve_yaze_app
  locator.resolve_yaze_app = function() return nil, false end
  local ok, items = pcall(oracle.create_triforce_popup_items, build_ctx({ oracle_binding = fixture_binding(make_fixture_root()) }))
  locator.resolve_yaze_app = resolve
  assert_true(ok, "popup should build without a global Yaze app")
  local by_name = {}
  for _, item in ipairs(items) do by_name[item.name] = item end
  local project = by_name["oracle.triforce.yaze.open_project"]
  assert_true(project ~= nil, "Open Oracle project row should exist")
  assert_equal(project.label, "Yaze OoS", "project launcher label")
  assert_true(project.click_script:find("oracle_yaze_hub.py", 1, true) ~= nil, "row should call the hub script")
  assert_true(project.click_script:find("open-yaze", 1, true) ~= nil, "row should use the open-yaze command (lock + pinned launcher)")
  assert_nil(project.click_script:find("open -n", 1, true), "no global app invocation")
  assert_true(project.click_script:find("popup.drawing=off", 1, true) ~= nil, "popup should close after dispatch")
  assert_equal(by_name["oracle.triforce.yaze.stable"].label, "Yaze 0.8.0", "stable release version")
  assert_true(by_name["oracle.triforce.yaze.stable"].click_script:find("Yaze Stable.app", 1, true) ~= nil, "stable uses its separate bundle")
  assert_true(by_name["oracle.triforce.yaze.atlas"].click_script:find("55260/atlas", 1, true) ~= nil, "opens the Atlas")
  assert_true(by_name["oracle.triforce.yaze.roms"].click_script:find("oracle_rom_library.py", 1, true) ~= nil, "opens the ROM Library")
end)

run_test("oracle integration: dev_launcher adds Yaze Dev without truncating Atlas", function()
  local root = make_fixture_root()
  local binding = fixture_binding(root)
  local dev_cmd = root .. "/Open Oracle (Development).command"
  local f = assert(io.open(dev_cmd, "w"))
  f:write("#!/bin/zsh\nexit 0\n")
  f:close()
  binding.dev_launcher = dev_cmd

  local items = oracle.create_triforce_popup_items(build_ctx({ oracle_binding = binding }))
  local by_name = {}
  for _, item in ipairs(items) do by_name[item.name] = item end

  assert_true(by_name["oracle.triforce.yaze.open_project"] ~= nil, "Yaze OoS remains present")
  assert_true(by_name["oracle.triforce.yaze.dev"] ~= nil, "Yaze Dev row should exist")
  assert_equal(by_name["oracle.triforce.yaze.dev"].label, "Yaze Dev", "Yaze Dev label")
  assert_true(by_name["oracle.triforce.yaze.dev"].click_script:find("oracle_yaze_hub.py", 1, true) ~= nil, "dev row calls oracle_yaze_hub.py")
  assert_true(by_name["oracle.triforce.yaze.dev"].click_script:find("open-yaze-dev", 1, true) ~= nil, "dev row invokes open-yaze-dev")
  assert_true(by_name["oracle.triforce.yaze.stable"] ~= nil, "Yaze Stable remains present")
  assert_true(by_name["oracle.triforce.yaze.roms"] ~= nil, "ROM Library remains present")
  assert_true(by_name["oracle.triforce.yaze.atlas"] ~= nil, "Oracle Atlas must not be truncated")
end)

run_test("oracle integration: legacy yaze.app and project paths are ignored", function()
  local root = make_fixture_root()
  local global_app = root .. "/yaze.app"
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", global_app))), "global app fixture")
  local items = oracle.create_triforce_popup_items(build_ctx({
    paths = { oracle_project_launcher = root .. "/missing.command", lyra_project = root .. "/working.yaze", yaze_app = global_app },
    oracle_binding = fixture_binding(root),
  }))
  for _, item in ipairs(items) do
    assert_true(item.name ~= "oracle.triforce.apps.lyra_project", "legacy project row must not return")
    assert_true((item.click_script or ""):find(global_app, 1, true) == nil, "no row opens a global yaze.app")
  end
end)

run_test("oracle integration: triforce popup uses apple-style sections and Oracle launchers", function()
  local root = make_fixture_root()
  local ghostty_app = root .. "/Ghostty.app"
  local yaze_app = root .. "/yaze.app"
  local z3ed = root .. "/z3ed"
  local mesen_run = root .. "/mesen-run"
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", ghostty_app))), "ghostty fixture should be created")
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", yaze_app))), "yaze fixture should be created")
  local z3ed_file = io.open(z3ed, "w")
  assert_true(z3ed_file ~= nil, "z3ed fixture should be writable")
  z3ed_file:write("#!/bin/sh\nexit 0\n")
  z3ed_file:close()
  assert_true(command_ok(os.execute(string.format("chmod +x %q", z3ed))), "z3ed fixture should be executable")
  local mesen_file = io.open(mesen_run, "w")
  assert_true(mesen_file ~= nil, "mesen fixture should be writable")
  mesen_file:write("#!/bin/sh\nexit 0\n")
  mesen_file:close()
  assert_true(command_ok(os.execute(string.format("chmod +x %q", mesen_run))), "mesen fixture should be executable")

  local mesen_app = root .. "/Mesen2 OOS.app"
  assert_true(command_ok(os.execute(string.format("mkdir -p %q", mesen_app))), "mesen app fixture should be created")
  local lyra_project = root .. "/Oracle-of-Secrets-Working.yaze"
  local lyra_file = io.open(lyra_project, "w")
  assert_true(lyra_file ~= nil, "lyra project fixture should be writable")
  lyra_file:write("[project]\n")
  lyra_file:close()

  local items = oracle.create_triforce_popup_items(build_ctx({
    paths = {
      ghostty_app = ghostty_app,
      yaze_app = yaze_app,
      lyra_project = lyra_project,
      oracle_project_launcher = "",
      z3ed = z3ed,
      mesen_run = mesen_run,
      mesen_app = mesen_app,
    },
    oracle_binding = fixture_binding(root),
  }))
  local by_name = {}
  for _, item in ipairs(items) do
    by_name[item.name] = item
  end

  assert_nil(by_name["oracle.triforce.rom"], "ROM row should be gone")
  assert_nil(by_name["oracle.triforce.focus"], "focus row should be gone")
  assert_true(by_name["oracle.triforce.play.header"] ~= nil, "play section header should exist")
  assert_equal(by_name["oracle.triforce.play.header"].label, "Play", "play section header should use the default section label")
  assert_true(by_name["oracle.triforce.yaze.header"] ~= nil, "yaze section header should exist")
  assert_nil(by_name["oracle.triforce.build.header"], "no build section")
  assert_nil(by_name["oracle.triforce.review.header"], "no review section")
  assert_equal(by_name["oracle.triforce.yaze.header"].label, "Edit", "edit section header label")
  assert_equal(by_name["oracle.triforce.tools.header"].label, "Tools", "tools section header label")
  assert_true(by_name["oracle.triforce.tools.z3ed"] ~= nil, "z3ed terminal row should exist")
  assert_true(by_name["oracle.triforce.tools.source"].click_script:find(root .. "/source", 1, true) ~= nil, "Oracle source opens source_dir")
  assert_true(by_name["oracle.triforce.tools.notes"].click_script:find(root .. "/notes", 1, true) ~= nil, "Oracle notes opens notes_dir")
  assert_true(by_name["oracle.triforce.play.mesen"].click_script:find("open -n -a", 1, true) ~= nil, "never activate Preview or a headless agent with the same bundle identifier")
  assert_true(by_name["oracle.triforce.play.mesen"].click_script:find("Mesen2 OOS.app", 1, true) ~= nil, "Mesen2 OOS row opens the app")
  assert_true(by_name["oracle.triforce.meta.sep"] ~= nil, "metadata separator should exist")
  assert_true(by_name["oracle.triforce.sep.yaze"] ~= nil or by_name["oracle.triforce.sep.play"] ~= nil, "section separator should exist")
  assert_true(by_name["oracle.triforce.play.header"].background.drawing == true, "section headers should draw a line like the apple menu")
  assert_equal(by_name["oracle.triforce.play.header"].background.height, 1, "section header line should be a hairline")
  -- Generic action-row checks; the Dev row they used was removed 2026-11-07.
  local test = by_name["oracle.triforce.play.launch_main_test"] or by_name["oracle.triforce.yaze.open_project"]
  assert_true(test ~= nil, "an action row should exist")
  assert_equal(test.background.height, 23, "action rows should use menu item height")
  assert_true(test.hover == true, "popup actions should opt into hover treatment")
  assert_true(test.click_script:find("popup%.drawing=off", 1, false) ~= nil, "popup actions should close the triforce popup after firing")
  assert_nil(by_name["oracle.triforce.play.continue"], "continue row should be gone")
  assert_nil(by_name["oracle.triforce.play.patch_continue"], "patch + launch row should be gone")
  assert_nil(by_name["oracle.triforce.play.verify"], "verify row should not be in the shallow popup")
  assert_nil(by_name["oracle.triforce.apps.oracle_hub"], "Oracle Hub launcher should be gone")
  -- Historical generic launchers must stay hidden.
  for _, gone in ipairs({ "yaze", "z3ed", "mesen_oos", "lyra_project", "director_validate", "director_list" }) do
    assert_nil(by_name["oracle.triforce.apps." .. gone], "old apps row " .. gone .. " should be gone")
  end
  assert_true(by_name["oracle.triforce.yaze.open_project"] ~= nil, "single yaze entry should exist")
  assert_nil(by_name["oracle.triforce.tools"], "tools is a direct section, not a submenu")
  assert_nil(by_name["oracle.triforce.queue"], "queue submenu should be gone")
  assert_nil(by_name["oracle.triforce.sessions"], "sessions submenu should be gone")
end)
