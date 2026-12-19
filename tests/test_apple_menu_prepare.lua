local apple_menu = require("apple_menu_enhanced")

local function command_ok(result)
  return result == true or result == 0
end

local function make_temp_dir(name)
  local tmpdir = (os.getenv("TMPDIR") or "/tmp"):gsub("/$", "")
  local safe_name = tostring(name):gsub("[^%w_-]", "_")
  local template = string.format("%s/barista_%s.XXXXXX", tmpdir, safe_name)
  local handle = io.popen("mktemp -d " .. string.format("%q", template))
  assert_true(handle ~= nil, "run mktemp")
  local path = handle:read("*l")
  local ok = handle:close()
  assert_true(command_ok(ok) and path and path ~= "", "create temp dir")
  return path
end

local function mkdir(path)
  local ok = os.execute(string.format("mkdir -p %q", path))
  assert_true(command_ok(ok), "mkdir " .. path)
end

local function write_file(path, content)
  local file = io.open(path, "w")
  assert_true(file ~= nil, "open " .. path)
  file:write(content or "")
  file:close()
end

local function chmod_x(path)
  local ok = os.execute(string.format("chmod +x %q", path))
  assert_true(command_ok(ok), "chmod " .. path)
end

local function cleanup(path)
  os.execute(string.format("rm -rf %q", path))
end

local function build_ctx(root, overrides)
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local state = {
    appearance = {
      menu_item_height = 23,
    },
    menus = {
      apple = {},
      apps = {
        enabled = false,
        items = {},
      },
    },
  }

  local ctx = {
    config_dir = config_dir,
    code_dir = code_dir,
    state = state,
    appearance = state.appearance,
    settings = {
      font = {
        text = "Source Code Pro",
        style_map = { Regular = "Regular", Bold = "Bold", Semibold = "Semibold" },
        sizes = { small = 12 },
      },
    },
    theme = {
      WHITE = "0xffffffff",
      DARK_WHITE = "0xffbac2de",
      BG_SEC_COLR = "0xff1e1e2e",
      SAPPHIRE = "0xff74c7ec",
      TEAL = "0xff94e2d5",
      PEACH = "0xfffab387",
      LAVENDER = "0xffb4befe",
      PINK = "0xfff5c2e7",
      YELLOW = "0xfff9e2af",
      RED = "0xfff38ba8",
      MAGENTA = "0xffcba6f7",
      MAUVE = "0xffcba6f7",
      BLUE = "0xff89b4fa",
      SKY = "0xff89dceb",
      GREEN = "0xffa6e3a1",
      bar = { bg = "0xff11111b" },
    },
    integrations = {},
    integration_flags = {},
    paths = {},
    use_global_apps = false,
    call_script = function(path, ...)
      local parts = { path }
      for _, arg in ipairs({ ... }) do
        table.insert(parts, tostring(arg))
      end
      return table.concat(parts, " ")
    end,
    open_path = function(path)
      return "open " .. tostring(path)
    end,
    font_string = function(family, style, size)
      return string.format("%s:%s:%s", family, style, tostring(size))
    end,
  }

  for key, value in pairs(overrides or {}) do
    ctx[key] = value
  end

  return ctx
end

run_test("apple_menu.prepare: expands approved app launchers and keeps Oracle out of Apple", function()
  local root = make_temp_dir("apple_menu_prepare_dedup")
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local barista_files_app = root .. "/apps/Barista Files.app"
  local legacy_browser_app = root .. "/apps/afs-browser.app"
  local studio_root = root .. "/afs_suite"
  local studio_launcher = root .. "/bin/afs-studio"
  local cortex_bin = root .. "/bin/cortex"
  local lm_studio_app = root .. "/apps/LM Studio.app"
  local ghostty_app = root .. "/apps/Ghostty.app"
  local chatgpt_app = root .. "/apps/ChatGPT.app"
  local claude_app = root .. "/apps/Claude.app"
  local cursor_app = root .. "/apps/Cursor.app"
  local yaze_app = root .. "/apps/yaze.app"
  local mesen_run = root .. "/bin/mesen-run"
  local menu_action = config_dir .. "/bin/menu_action"

  mkdir(config_dir .. "/bin")
  mkdir(code_dir .. "/lab")
  mkdir(barista_files_app)
  mkdir(legacy_browser_app)
  mkdir(studio_root)
  mkdir(root .. "/bin")
  mkdir(lm_studio_app)
  mkdir(ghostty_app)
  mkdir(chatgpt_app)
  mkdir(claude_app)
  mkdir(cursor_app)
  mkdir(yaze_app)
  write_file(config_dir .. "/bin/open_oracle_agent_manager.sh", "#!/bin/sh\nexit 0\n")
  write_file(menu_action, "#!/bin/sh\nexit 0\n")
  write_file(studio_launcher, "#!/bin/sh\nexit 0\n")
  write_file(cortex_bin, "#!/bin/sh\nexit 0\n")
  write_file(mesen_run, "#!/bin/sh\nexit 0\n")
  chmod_x(studio_launcher)
  chmod_x(cortex_bin)
  chmod_x(mesen_run)
  chmod_x(menu_action)

  local prepared = apple_menu.prepare(build_ctx(root, {
    paths = {
      barista_files_app = barista_files_app,
      afs_browser_app = legacy_browser_app,
      afs_studio = studio_root,
      afs_studio_launcher = studio_launcher,
      cortex_bin = cortex_bin,
      lm_studio_app = lm_studio_app,
      ghostty_app = ghostty_app,
      chatgpt_app = chatgpt_app,
      claude_app = claude_app,
      cursor_app = cursor_app,
      yaze_app = yaze_app,
      mesen_run = mesen_run,
    },
  }))

  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  local ai_by_id = {}
  local root_app_ids = {}
  for _, entry in ipairs((by_id.ai_apps and by_id.ai_apps.items) or {}) do
    ai_by_id[entry.id] = entry
  end
  for _, entry in ipairs(prepared.rendered or {}) do
    if entry.section == "apps" then
      table.insert(root_app_ids, entry.id)
    end
  end

  assert_nil(by_id.afs_browser, "deprecated AFS Browser should stay retired even when afs-browser.app exists")
  assert_true(by_id.barista_files ~= nil, "Barista Files should appear in the Apple menu apps section")
  assert_equal(by_id.barista_files.label, "Barista Files", "Barista Files row label")
  assert_equal(by_id.barista_files.shortcut_action, "launch_barista_files", "Barista Files should expose its launch shortcut action")
  assert_true(by_id.barista_files.action:find("Barista Files%.app", 1, false) ~= nil, "Barista Files row should open the app bundle")
  assert_true(by_id.cortex ~= nil, "Cortex should appear as an approved app launcher")
  assert_equal(by_id.cortex.label, "Cortex", "Cortex row label")
  assert_equal(by_id.cortex.action, string.format("%q", cortex_bin), "Cortex should launch the app binary directly")
  assert_true(by_id.ghostty ~= nil, "Ghostty should appear as an approved app launcher")
  assert_equal(by_id.ghostty.label, "Ghostty", "Ghostty row label")
  assert_true(by_id.ghostty.action:find("Ghostty%.app", 1, false) ~= nil, "Ghostty row should open the app bundle")
  assert_true(by_id.ai_apps ~= nil, "multiple AI launchers should collapse into one root submenu")
  assert_equal(by_id.ai_apps.label, "AI Apps", "AI submenu label")
  assert_equal(by_id.ai_apps.name, "menu.tools.ai_apps", "AI submenu should use a stable popup name")
  assert_equal(by_id.ai_apps.submenu, true, "AI Apps should render as a child popup")
  assert_equal(#by_id.ai_apps.items, 4, "AI submenu should preserve every available launcher")
  assert_equal(
    table.concat(root_app_ids, "|"),
    "barista_files|cortex|ghostty|ai_apps",
    "the root should keep non-AI launchers direct and replace four AI rows with one child"
  )
  assert_true(ai_by_id.lm_studio ~= nil, "LM Studio should appear in the AI Apps submenu")
  assert_equal(ai_by_id.lm_studio.label, "LM Studio", "LM Studio row label")
  assert_true(ai_by_id.lm_studio.action:find("LM Studio%.app", 1, false) ~= nil, "LM Studio row should open the app bundle")
  assert_true(ai_by_id.chatgpt ~= nil, "ChatGPT should appear in the AI Apps submenu")
  assert_true(ai_by_id.chatgpt.action:find("ChatGPT%.app", 1, false) ~= nil, "ChatGPT row should open the app bundle")
  assert_true(ai_by_id.claude ~= nil, "Claude should appear in the AI Apps submenu")
  assert_true(ai_by_id.claude.action:find("Claude%.app", 1, false) ~= nil, "Claude row should open the app bundle")
  assert_true(ai_by_id.cursor ~= nil, "Cursor should appear in the AI Apps submenu")
  assert_true(ai_by_id.cursor.action:find("Cursor%.app", 1, false) ~= nil, "Cursor row should open the app bundle")
  assert_nil(by_id.lm_studio, "grouped LM Studio should leave the root")
  assert_nil(by_id.chatgpt, "grouped ChatGPT should leave the root")
  assert_nil(by_id.claude, "grouped Claude should leave the root")
  assert_nil(by_id.cursor, "grouped Cursor should leave the root")
  assert_nil(by_id.afs_studio, "AFS Studio should no longer appear in the Apple menu")
  assert_nil(by_id.afs_labeler, "missing AFS Labeler should not become a build action")
  assert_nil(by_id.oracle_agent_manager, "Oracle Hub should move out of the Apple menu")
  assert_nil(by_id.yaze, "Yaze should move out of the Apple menu")
  assert_nil(by_id.mesen_oos, "Mesen2 OoS should move out of the Apple menu")
  assert_equal(prepared.menu_action, menu_action,
    "prepare should resolve the menu-action helper even without a top-level override")

  cleanup(root)
end)

run_test("apple_menu.prepare: agents widget takes the Files and AI launchers", function()
  local root = make_temp_dir("apple_menu_prepare_agents_split")
  local barista_files_app = root .. "/apps/Barista Files.app"
  local ghostty_app = root .. "/apps/Ghostty.app"
  local chatgpt_app = root .. "/apps/ChatGPT.app"
  local claude_app = root .. "/apps/Claude.app"

  mkdir(root .. "/config")
  mkdir(root .. "/code/lab")
  mkdir(barista_files_app)
  mkdir(ghostty_app)
  mkdir(chatgpt_app)
  mkdir(claude_app)

  local ctx = build_ctx(root, {
    paths = {
      barista_files_app = barista_files_app,
      ghostty_app = ghostty_app,
      chatgpt_app = chatgpt_app,
      claude_app = claude_app,
    },
  })
  ctx.state.widgets = { agents = true }

  local prepared = apple_menu.prepare(ctx)
  local root_ids = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    root_ids[entry.id] = true
  end
  local function ids(entries)
    local out = {}
    for _, entry in ipairs(entries or {}) do
      table.insert(out, entry.id)
    end
    return table.concat(out, "|")
  end

  assert_true(root_ids.ghostty, "Ghostty should stay in the Apple menu")
  assert_nil(root_ids.barista_files, "Barista Files should leave the Apple menu")
  assert_nil(root_ids.ai_apps, "AI Apps should leave the Apple menu")
  assert_true(root_ids.reload_bar, "controls should stay in the Apple menu")
  assert_equal(ids(prepared.agent_entries.tools), "chatgpt|claude", "AI apps should move to the agents tool rows")
  assert_equal(ids(prepared.agent_entries.apps), "barista_files", "Barista Files should move below the agent sessions")
  assert_true(prepared.agent_entries.apps[1].display_label:find("^Barista Files") ~= nil,
    "moved rows should carry a display label (with any shortcut hint)")

  ctx.state.widgets = { agents = false }
  local without = apple_menu.prepare(ctx)
  local kept = {}
  for _, entry in ipairs(without.rendered or {}) do
    kept[entry.id] = true
  end
  assert_true(kept.barista_files and kept.ai_apps, "without the agents widget the Apple menu keeps its launchers")
  assert_equal(#without.agent_entries.tools, 0, "without the agents widget nothing moves")

  cleanup(root)
end)

run_test("apple_menu.prepare: one available AI launcher stays direct", function()
  local root = make_temp_dir("apple_menu_prepare_single_ai")
  local chatgpt_app = root .. "/apps/ChatGPT.app"

  mkdir(root .. "/config")
  mkdir(root .. "/code/lab")
  mkdir(chatgpt_app)

  local prepared = apple_menu.prepare(build_ctx(root, {
    paths = {
      chatgpt_app = chatgpt_app,
    },
  }))
  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  assert_true(by_id.chatgpt ~= nil, "a lone ChatGPT launcher should stay on the root")
  assert_nil(by_id.ai_apps, "a lone AI launcher should not add another navigation level")

  cleanup(root)
end)

run_test("apple_menu.prepare: project shortcut IDs cannot enter the AI Apps child", function()
  local root = make_temp_dir("apple_menu_prepare_ai_id_collision")
  local chatgpt_app = root .. "/apps/ChatGPT.app"
  local claude_app = root .. "/apps/Claude.app"

  mkdir(root .. "/config")
  mkdir(root .. "/code/lab")
  mkdir(chatgpt_app)
  mkdir(claude_app)

  local ctx = build_ctx(root, {
    paths = {
      chatgpt_app = chatgpt_app,
      claude_app = claude_app,
    },
  })
  ctx.state.menus.apps = {
    enabled = true,
    file = "data/missing-project-shortcuts.json",
    items = {
      {
        id = "chatgpt",
        label = "ChatGPT Project",
        action = "echo project-chatgpt",
        available = true,
        section = "apps",
      },
    },
  }

  local prepared = apple_menu.prepare(ctx)
  local by_name = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_name[entry.name] = entry
  end

  assert_true(by_name["menu.tools.ai_apps"] ~= nil, "two base AI apps should still create the child")
  assert_equal(#by_name["menu.tools.ai_apps"].items, 2, "only the two base launchers should enter AI Apps")
  assert_equal(by_name["menu.tools.ai_apps"].items[1].name, "menu.tools.chatgpt", "base ChatGPT child")
  assert_equal(by_name["menu.tools.ai_apps"].items[2].name, "menu.tools.claude", "base Claude child")
  assert_true(by_name["menu.tools.project.chatgpt"] ~= nil,
    "a colliding project shortcut ID should remain direct on the Apps root")

  cleanup(root)
end)

run_test("apple_menu.prepare: Barista Files falls back to barista_agent.sh files when no app bundle exists", function()
  local root = make_temp_dir("apple_menu_prepare_barista_files_script")
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local afs_root = code_dir .. "/lab/afs"
  local apps_launcher = code_dir .. "/tools/afs/launch.sh"
  local agent_script = config_dir .. "/scripts/barista_agent.sh"

  mkdir(config_dir .. "/scripts")
  mkdir(afs_root)
  mkdir(code_dir .. "/tools/afs")
  write_file(apps_launcher, "#!/bin/sh\nexit 0\n")
  write_file(agent_script, "#!/bin/sh\nexit 0\n")
  chmod_x(apps_launcher)
  chmod_x(agent_script)

  local prepared = apple_menu.prepare(build_ctx(root, {
    paths = {
      afs = afs_root,
      afs_apps_launcher = apps_launcher,
    },
  }))

  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  assert_nil(by_id.afs_browser, "deprecated AFS Browser should not be promoted")
  assert_true(by_id.barista_files ~= nil, "Barista Files fallback row should render")
  assert_equal(by_id.barista_files.label, "Barista Files", "Barista Files fallback row label")
  assert_equal(
    by_id.barista_files.action,
    string.format("%q files", agent_script),
    "Barista Files fallback should route through config_dir/scripts/barista_agent.sh files"
  )
  assert_true(by_id.barista_files.missing ~= true, "Barista Files row should not be marked missing when barista_agent.sh exists")
  assert_nil(by_id.afs_labeler, "missing Labeler should stay hidden")

  cleanup(root)
end)

run_test("apple_menu.prepare: AFS Labeler app bundles launch through open", function()
  local root = make_temp_dir("apple_menu_prepare_afs_labeler_app")
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local afs_root = code_dir .. "/lab/afs"
  local labeler_app = root .. "/apps/AFS Labeler.app"

  mkdir(config_dir)
  mkdir(afs_root)
  mkdir(labeler_app)

  local ctx = build_ctx(root, {
    paths = {
      afs = afs_root,
      afs_labeler_app = labeler_app,
    },
  })
  ctx.state.menus.apple.items = {
    afs_labeler = { enabled = true },
  }
  local prepared = apple_menu.prepare(ctx)

  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  assert_true(by_id.afs_labeler ~= nil, "explicit AFS Labeler app should render")
  assert_equal(
    by_id.afs_labeler.action,
    string.format("open %q", labeler_app),
    "AFS Labeler app should launch through open"
  )

  cleanup(root)
end)

run_test("apple_menu.prepare: Barista Files falls back to barista-files://hub when open URL fallback applies", function()
  local root = make_temp_dir("apple_menu_prepare_barista_files_url")
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local afs_root = code_dir .. "/lab/afs"
  local studio_launcher = code_dir .. "/lab/afs-scawful/scripts/afs/utils/afs-studio"

  mkdir(config_dir)
  mkdir(afs_root)
  mkdir(code_dir .. "/lab/afs-scawful/scripts/afs/utils")
  write_file(studio_launcher, "#!/bin/sh\nexit 0\n")
  chmod_x(studio_launcher)

  local prepared = apple_menu.prepare(build_ctx(root, {
    open_url = function(url)
      return string.format("open %q", url)
    end,
    paths = {
      afs = afs_root,
      afs_studio_launcher = studio_launcher,
    },
  }))

  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  assert_nil(by_id.afs_browser, "deprecated AFS Browser should not be promoted")
  assert_true(by_id.barista_files ~= nil, "Barista Files row should render with open URL fallback")
  assert_equal(by_id.barista_files.label, "Barista Files", "canonical row should use Barista Files label")
  assert_equal(by_id.barista_files.action, 'open "barista-files://hub"', "Barista Files row should fall back to barista-files://hub")
  assert_true(by_id.barista_files.missing ~= true, "Barista Files row should not be marked missing when open URL fallback applies")

  cleanup(root)
end)

run_test("apple_menu.prepare: missing app rows stay hidden instead of becoming CLI build affordances", function()
  local root = make_temp_dir("apple_menu_prepare_afs_missing")
  local legacy_browser_app = root .. "/apps/afs-browser.app"
  local studio_launcher = root .. "/bin/afs-studio"
  mkdir(root .. "/config")
  mkdir(root .. "/code/lab")
  mkdir(legacy_browser_app)
  mkdir(root .. "/bin")
  write_file(studio_launcher, "#!/bin/sh\nexit 0\n")
  chmod_x(studio_launcher)

  local prepared = apple_menu.prepare(build_ctx(root, {
    paths = {
      afs_browser_app = legacy_browser_app,
      afs_studio_launcher = studio_launcher,
    },
  }))
  local by_id = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
  end

  assert_nil(by_id.afs_browser, "deprecated AFS Browser should remain hidden even with legacy paths")
  assert_nil(by_id.barista_files, "missing Barista Files without app, script, or URL fallback should be hidden")
  assert_nil(by_id.cortex, "missing Cortex should be hidden")
  assert_nil(by_id.lm_studio, "missing LM Studio should be hidden")
  assert_nil(by_id.ghostty, "missing Ghostty should be hidden")
  assert_nil(by_id.chatgpt, "missing ChatGPT should be hidden")
  assert_nil(by_id.claude, "missing Claude should be hidden")
  assert_nil(by_id.cursor, "missing Cursor should be hidden")
  assert_nil(by_id.afs_context, "AFS Context Query should not appear by default")
  assert_nil(by_id.afs_scratchpad, "AFS Scratchpad should not appear by default")
  assert_nil(by_id.afs_labeler, "missing AFS Labeler should stay hidden")

  cleanup(root)
end)

run_test("apple_menu.prepare: personal workflows collapse to two child menus", function()
  local root = make_temp_dir("apple_menu_prepare_agentic_workspaces")
  local config_dir = root .. "/config"
  local code_dir = root .. "/code"
  local cortex_bin = root .. "/bin/cortex"

  mkdir(config_dir)
  mkdir(root .. "/bin")
  write_file(cortex_bin, "#!/bin/sh\nexit 0\n")
  chmod_x(cortex_bin)

  local ctx = build_ctx(root, { paths = { cortex_bin = cortex_bin } })
  ctx.state.menus.extensions = {
    packs = { "personal" },
    items = {
      { id = "antigravity", pack = "personal", label = "Antigravity", command = "run antigravity", surface = "apple_menu", section = "workflows", workflow_group = "agentic_ai", shortcut_action = "launch_antigravity", order = 100 },
      { id = "loom", pack = "personal", label = "Loom", command = "run loom", surface = "apple_menu", section = "workflows", workflow_group = "agentic_ai", order = 110 },
      { id = "workspace_navigator", pack = "personal", label = "Workspace Navigator", command = "run ws", surface = "apple_menu", section = "workflows", workflow_group = "workspaces", shortcut_action = "open_workspace_navigator", order = 200 },
      { id = "workspace_yaze", pack = "personal", label = "Zelda (yaze)", command = "open yaze", surface = "apple_menu", section = "workflows", workflow_group = "workspaces", order = 210 },
    },
  }
  local prepared = apple_menu.prepare(ctx)

  assert_true(prepared.sections.workflows ~= nil, "workflows section should be defined")
  assert_equal(prepared.sections.workflows.label, "Workflows", "workflows section label")

  local by_id = {}
  local workflow_roots = {}
  for _, entry in ipairs(prepared.rendered or {}) do
    by_id[entry.id] = entry
    if entry.section == "workflows" then
      table.insert(workflow_roots, entry)
    end
  end

  assert_equal(#workflow_roots, 2, "workflows should consume at most two root rows")
  assert_equal(workflow_roots[1].id, "agentic_ai", "agentic child should be first")
  assert_equal(workflow_roots[2].id, "workspaces", "workspace child should be second")
  assert_equal(#workflow_roots[1].items, 2, "agentic child should preserve launchers")
  assert_equal(#workflow_roots[2].items, 2, "workspace child should preserve launchers")
  assert_equal(workflow_roots[1].items[1].shortcut_action, "launch_antigravity", "shortcut metadata survives grouping")
  assert_equal(workflow_roots[2].items[1].shortcut_action, "open_workspace_navigator", "workspace shortcut metadata survives grouping")
  assert_nil(by_id.antigravity, "agent launchers should leave the root")
  assert_nil(by_id.workspace_navigator, "workspace launchers should leave the root")
  assert_nil(by_id.stop_agents, "emergency stop should never appear in the Apple menu")
  assert_true(by_id.cortex ~= nil, "Cortex should remain in the Apps surface")

  cleanup(root)
end)

local function has_entry_id(entries, target_id)
  for _, entry in ipairs(entries or {}) do
    if entry.id == target_id then
      return true
    end
  end
  return false
end

run_test("apple_menu.prepare: Barista Files and Barista View stay hidden on work and restricted-work even when installed", function()
  local root = make_temp_dir("apple_menu_prepare_work_isolation")
  local config_dir = root .. "/config"
  local barista_files_app = root .. "/apps/Barista Files.app"
  local barista_view_app = root .. "/apps/Barista View.app"
  local agent_script = config_dir .. "/scripts/barista_agent.sh"
  mkdir(config_dir .. "/scripts")
  mkdir(barista_files_app)
  mkdir(barista_view_app)
  write_file(agent_script, "#!/bin/sh\nexit 0\n")
  chmod_x(agent_script)

  local cases = {
    { label = "work/agents-off", profile = "work", machine = { profile_variant = "work", restricted = false }, agents = false },
    { label = "work/agents-on", profile = "work", machine = { profile_variant = "work", restricted = false }, agents = true },
    { label = "restricted-work/agents-off", profile = "work", machine = { profile_variant = "restricted-work", restricted = true }, agents = false },
    { label = "restricted-work/agents-on", profile = "work", machine = { profile_variant = "restricted-work", restricted = true }, agents = true },
  }

  for _, tc in ipairs(cases) do
    local ctx = build_ctx(root, {
      open_url = function(url)
        return string.format("open %q", url)
      end,
      paths = {
        barista_files_app = barista_files_app,
        barista_view_app = barista_view_app,
      },
    })
    ctx.state.profile = tc.profile
    ctx.state.machine = tc.machine
    ctx.state.widgets = { agents = tc.agents }
    ctx.state.menus.apple.show_missing = true

    local prepared = apple_menu.prepare(ctx)
    for _, item_id in ipairs({ "barista_files", "barista_view" }) do
      assert_true(not has_entry_id(prepared.rendered, item_id), tc.label .. ": " .. item_id .. " hidden from Apple menu")
      assert_true(not has_entry_id(prepared.agent_entries.apps, item_id), tc.label .. ": " .. item_id .. " hidden from Agents apps")
      assert_true(not has_entry_id(prepared.agent_entries.tools, item_id), tc.label .. ": " .. item_id .. " hidden from Agents tools")
      assert_true(not has_entry_id(prepared.agent_entries.workflows, item_id), tc.label .. ": " .. item_id .. " hidden from Agents workflows")
    end
  end

  local carried_over_work = build_ctx(root, {
    paths = { barista_files_app = barista_files_app, barista_view_app = barista_view_app },
  })
  carried_over_work.state.profile = "work"
  carried_over_work.state.menus.apple.items = {
    barista_files = { enabled = true },
    barista_view = { enabled = true },
  }
  local carried_work_rendered = apple_menu.prepare(carried_over_work).rendered
  assert_true(not has_entry_id(carried_work_rendered, "barista_files"), "carried-over personal enable flag stays hidden on work (barista_files)")
  assert_true(not has_entry_id(carried_work_rendered, "barista_view"), "carried-over personal enable flag stays hidden on work (barista_view)")

  local carried_over_restricted = build_ctx(root, {
    paths = { barista_files_app = barista_files_app, barista_view_app = barista_view_app },
  })
  carried_over_restricted.state.profile = "work"
  carried_over_restricted.state.machine = { profile_variant = "restricted-work", restricted = true }
  carried_over_restricted.state.menus.apple.items = {
    barista_files = { enabled = true },
    barista_view = { enabled = true },
  }
  local carried_restricted_rendered = apple_menu.prepare(carried_over_restricted).rendered
  assert_true(not has_entry_id(carried_restricted_rendered, "barista_files"), "carried-over personal enable flag stays hidden on restricted-work (barista_files)")
  assert_true(not has_entry_id(carried_restricted_rendered, "barista_view"), "carried-over personal enable flag stays hidden on restricted-work (barista_view)")

  local personal_on = build_ctx(root, {
    paths = { barista_files_app = barista_files_app, barista_view_app = barista_view_app },
  })
  personal_on.state.profile = "personal"
  local personal_on_rendered = apple_menu.prepare(personal_on).rendered
  assert_true(has_entry_id(personal_on_rendered, "barista_files"), "personal shows Barista Files when installed")
  assert_true(has_entry_id(personal_on_rendered, "barista_view"), "personal shows Barista View when installed")

  local personal_off = build_ctx(root, {
    paths = { barista_files_app = barista_files_app, barista_view_app = barista_view_app },
  })
  personal_off.state.profile = "personal"
  personal_off.state.menus.apple.items = {
    barista_files = { enabled = false },
    barista_view = { enabled = false },
  }
  local personal_off_rendered = apple_menu.prepare(personal_off).rendered
  assert_true(not has_entry_id(personal_off_rendered, "barista_files"), "explicit disable hides Barista Files on personal")
  assert_true(not has_entry_id(personal_off_rendered, "barista_view"), "explicit disable hides Barista View on personal")

  cleanup(root)
end)

