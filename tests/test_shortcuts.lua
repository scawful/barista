-- test_shortcuts.lua - Focused tests for shortcuts helper logic

local ok, shortcuts = pcall(require, "shortcuts")
local shell_utils = require("shell_utils")

if not ok then
  run_test("shortcuts module: load (skipped)", function()
    print("    ⊘ " .. tostring(shortcuts))
    assert_true(true, "skipped — module not loadable in test env")
  end)
  return
end

run_test("shortcuts.resolve_control_center_item_name: default fallback", function()
  local name = shortcuts.resolve_control_center_item_name({}, function()
    return nil
  end)
  assert_equal(name, "control_center", "default control_center name")
end)

run_test("shortcuts.resolve_control_center_item_name: state fallback", function()
  local name = shortcuts.resolve_control_center_item_name({
    integrations = {
      control_center = { item_name = "state_hub" },
    },
  }, function()
    return nil
  end)
  assert_equal(name, "state_hub", "state item name")
end)

run_test("shortcuts.resolve_control_center_item_name: env override wins", function()
  local name = shortcuts.resolve_control_center_item_name({
    integrations = {
      control_center = { item_name = "state_hub" },
    },
  }, function(key)
    if key == "BARISTA_CONTROL_CENTER_ITEM_NAME" then
      return "env_hub"
    end
    return nil
  end)
  assert_equal(name, "env_hub", "env should override state")
end)

run_test("shortcuts.get_command: toggle_control_center is a popup toggle command", function()
  local command = shortcuts.get_command("toggle_control_center")
  assert_type(command, "string", "toggle command")
  assert_true(command:match("invoke_popup_click%.sh") ~= nil,
    "persisted shortcut should forward through the live generation-bound click")
  assert_true(command:match("control_center") ~= nil,
    "persisted shortcut should target the configured control center")
end)

run_test("shortcuts.build_control_center_toggle_command: item names are POSIX quoted", function()
  local hostile = "$(touch /tmp/barista-control-center-injection)'item"
  local command = shortcuts.build_control_center_toggle_command(hostile, {
    sketchybar_bin = "/custom/sketchybar",
    popup_manager_script = "/custom/popup_manager",
    popup_topology_token = "generation-1",
  })
  assert_true(command:find("/custom/popup_manager switch", 1, true) ~= nil, "shortcut should use the shared switch helper")
  assert_true(command:find("BARISTA_POPUP_TOPOLOGY_TOKEN=generation-1", 1, true) ~= nil,
    "shortcut should bind the click to the current topology generation")
  assert_true(command:find("--set '$(", 1, true) ~= nil, "item name should start in a single-quoted field")
  assert_true(command:find("'\"'\"'", 1, true) ~= nil, "embedded apostrophe should be escaped")
end)

run_test("shortcuts.set_popup_topology_token: refreshes the cached control-center action", function()
  shortcuts.set_popup_topology_token("generation-current")
  assert_true(
    shortcuts.actions.toggle_control_center:find(
      "BARISTA_POPUP_TOPOLOGY_TOKEN=generation-current",
      1,
      true
    ) ~= nil,
    "cached shortcut action should use the current topology generation"
  )
  shortcuts.set_popup_topology_token(nil)
end)

run_test("shortcuts.build_terminal_session_command: shell text is passed as argv", function()
  local tmpdir = os.tmpname() .. ".d"
  os.remove(tmpdir)
  assert_true(os.execute("mkdir -p " .. shell_utils.shell_quote(tmpdir)) ~= nil, "create terminal test directory")
  local marker = tmpdir .. "/injected"
  local log = tmpdir .. "/osascript.log"
  local fake = assert(io.open(tmpdir .. "/osascript", "w"))
  fake:write("#!/bin/sh\n/usr/bin/printf '%s\\n' \"$@\" >", shell_utils.shell_quote(log), "\n")
  fake:close()
  assert_true(os.execute("chmod +x " .. shell_utils.shell_quote(tmpdir .. "/osascript")) ~= nil, "make fake osascript executable")

  local payload = "printf '%s' \"$(touch " .. marker .. ")\""
  local command = shortcuts.build_terminal_session_command(payload)
  local result = os.execute("PATH=" .. shell_utils.shell_quote(tmpdir .. ":/usr/bin:/bin") .. " " .. command)
  assert_true(result == true or result == 0, "terminal argv command should execute")
  assert_true(io.open(marker, "r") == nil, "outer shell must not evaluate terminal payload")
  local logged = assert(io.open(log, "r")):read("*a")
  assert_true(logged:find(payload, 1, true) ~= nil, "osascript should receive the original shell text as one argument")

  os.remove(log)
  os.remove(tmpdir .. "/osascript")
  os.execute("rmdir " .. shell_utils.shell_quote(tmpdir) .. " >/dev/null 2>&1")
end)

run_test("shortcuts.get_command: task focus uses the compact calendar surface", function()
  local shortcut = shortcuts.get("open_task_focus")
  local command = shortcuts.get_command("open_task_focus")
  assert_true(shortcut ~= nil, "open_task_focus shortcut should be listed")
  assert_equal(shortcut.symbol, "⌘⌥D", "open_task_focus symbol")
  assert_type(command, "string", "task focus command")
  assert_true(command:match("scripts/task_focus%.sh") ~= nil, "task focus should use task_focus.sh")
end)

run_test("shortcuts.get_command: task capture is declarative and provider-backed", function()
  local command = shortcuts.get_command("capture_task")
  assert_type(command, "string", "capture task command")
  assert_true(command:match("scripts/task_capture%.sh") ~= nil, "capture should use task_capture.sh")

  local found = false
  for _, shortcut in ipairs(shortcuts.list_declared()) do
    if shortcut.action == "capture_task" then
      found = true
      assert_equal(shortcut.symbol, "⌘⌥N", "capture task symbol")
      assert_equal(shortcut.requires, "task_source", "capture should require a configured task source")
    end
  end
  assert_true(found, "capture task shortcut should remain in the portable catalog")
end)

run_test("shortcuts.has_task_source: state and environment remain machine-local", function()
  assert_true(shortcuts.has_task_source({
    menus = { calendar = { task_sources = { "~/tasks/work.md" } } },
  }, function() return nil end), "configured state source should enable task actions")
  assert_true(shortcuts.has_task_source({}, function(key)
    if key == "BARISTA_TASK_SOURCES" then return "~/tasks/env.md" end
    return nil
  end), "environment source should enable task actions")
  assert_true(not shortcuts.has_task_source({}, function() return nil end), "missing sources should keep capture disabled")
end)

run_test("shortcuts.resolve_task_config: nonblank environment values override local config", function()
  local env = {
    BARISTA_CALENDAR_TASK_SOURCES = "   ",
    BARISTA_TASK_SOURCES = "~/tasks/from-env.md",
    BARISTA_TASK_PROVIDER = "syshelp",
    BARISTA_SYSHELP_BIN = "/opt/local/bin/syshelp",
    BARISTA_CAPTURE_SECTION = "Inbox",
    BARISTA_CAPTURE_STATE = "NEXT",
  }
  local resolved = shortcuts.resolve_task_config({
    menus = {
      calendar = {
        task_sources = { "~/tasks/from-state.md" },
        task_provider = "files",
      },
    },
  }, function(key)
    return env[key]
  end)

  assert_equal(resolved.task_sources, "~/tasks/from-env.md", "blank primary env should not shadow fallback")
  assert_equal(resolved.task_provider, "syshelp", "provider env override")
  assert_equal(resolved.syshelp_path, "/opt/local/bin/syshelp", "syshelp env override")
  assert_equal(resolved.capture_section, "Inbox", "capture section env override")
  assert_equal(resolved.capture_state, "NEXT", "capture state env override")
end)

run_test("shortcuts.build_task_script_action: task values use POSIX single quoting", function()
  local hostile = "~/tasks/it's-$(not-a-command)-`still-data`.md"
  local command = shortcuts.build_task_script_action("task_capture.sh", {
    menus = { calendar = { task_sources = { hostile } } },
  }, function() return nil end, "/tmp/barista")

  assert_true(command:find("BARISTA_CALENDAR_TASK_SOURCES='", 1, true) ~= nil, "source should be single quoted")
  assert_true(command:find("'\\''", 1, true) ~= nil, "embedded apostrophes should be escaped")
  assert_true(command:find("'/tmp/barista/scripts/task_capture.sh'", 1, true) ~= nil, "script path should be quoted")
end)

run_test("shortcuts AFS Studio action: manifest-backed launcher wins", function()
  local command = shortcuts._build_afs_studio_action({
    apps_launcher = "/tmp/code/tools/afs/launch.sh",
    apps_launcher_ok = true,
    studio_launcher = "/tmp/code/lab/afs-scawful/scripts/afs/utils/afs-studio",
    studio_launcher_ok = true,
  })
  assert_true(command:match("/lab/afs/apps/studio") == nil, "AFS Studio must not target retired apps/studio")
  assert_true(command:match("tools/afs/launch%.sh.*launch afs_studio") ~= nil, "AFS Studio should use the manifest launcher")
end)

run_test("shortcuts AFS Studio action: missing launcher fallback stays hidden", function()
  local command = shortcuts._build_afs_studio_action({
    studio_launcher = "/tmp/code/lab/afs-scawful/scripts/afs/utils/afs-studio",
    studio_launcher_ok = false,
  })
  assert_equal(command, "", "unresolved launcher fallback must not become an action")
end)

run_test("shortcuts.get_command: missing AFS Labeler has no synthetic build action", function()
  local command = shortcuts.get_command("launch_afs_labeler")
  assert_type(command, "string", "AFS Labeler command")
  assert_true(command:match("/lab/afs/apps/studio") == nil, "Labeler must not target retired apps/studio")
  assert_true(command:match("cmake %-%-build") == nil, "missing Labeler should not synthesize a build command")
end)

run_test("shortcuts.list_declared: documentation catalog is machine-independent", function()
  local declared = shortcuts.list_declared()
  assert_equal(#declared, #shortcuts.global, "declared catalog should include every global shortcut")
  local found_conditional = false
  for _, shortcut in ipairs(declared) do
    if shortcut.action == "toggle_task_source_popup" or shortcut.requires == "window_manager" then
      found_conditional = found_conditional or shortcut.requires ~= nil
    end
  end
  assert_true(found_conditional, "declared catalog should retain conditional shortcuts and their availability metadata")
end)

run_test("shortcuts.get_command: window display moves route through yabai_control", function()
  local next_command = shortcuts.get_command("window_display_next")
  local prev_command = shortcuts.get_command("window_display_prev")
  assert_type(next_command, "string", "window_display_next command")
  assert_type(prev_command, "string", "window_display_prev command")
  assert_true(next_command:match("yabai_control%.sh' 'window%-display%-next") ~= nil, "next display move should route through yabai_control.sh")
  assert_true(prev_command:match("yabai_control%.sh' 'window%-display%-prev") ~= nil, "prev display move should route through yabai_control.sh")
end)

run_test("shortcuts.get_command: reload uses serialized reload helper", function()
  local command = shortcuts.get_command("reload_sketchybar")
  assert_type(command, "string", "reload command")
  assert_true(command:match("plugins/reload_sketchybar%.sh") ~= nil, "reload should use serialized helper")
  assert_true(command:match("sketchybar %-%-reload") == nil, "reload shortcut should not call raw sketchybar --reload")
end)

run_test("shortcuts.get_command: open_terminal prefers Ghostty-style launch", function()
  local command = shortcuts.get_command("open_terminal")
  assert_type(command, "string", "open_terminal command")
  assert_true(command ~= "", "open_terminal command should not be empty")
  assert_true(
    command:match("Ghostty") ~= nil or command:match("open %-a Terminal") ~= nil,
    "open_terminal should prefer Ghostty and fall back to Terminal"
  )
  if command:match("Ghostty") ~= nil then
    assert_true(command:match("mkdir") ~= nil, "Ghostty terminal launch should be debounced")
    assert_true(command:match("bash %-lc '") ~= nil, "Ghostty terminal launch should pass a literal bash payload")
    assert_true(command:match("%$lock_dir") ~= nil, "Ghostty terminal launch should preserve lock_dir for bash")
  end
end)

run_test("shortcuts.get: cmd+alt+Z opens the Oracle yaze hub popup (2026-11-16)", function()
  local shortcut = shortcuts.get("toggle_oracle_hub")
  assert_true(shortcut ~= nil, "toggle_oracle_hub shortcut should be listed")
  assert_equal(shortcut.symbol, "⌘⌥Z", "toggle_oracle_hub symbol")
  local command = shortcuts.get_command("toggle_oracle_hub")
  assert_true(command:find("invoke_popup_click.sh", 1, true) ~= nil, "hub shortcut should open a popup")
  assert_true(command:find("triforce", 1, true) ~= nil, "hub shortcut should target the triforce popup")
  assert_nil(shortcuts.get("launch_z3ed"), "launch_z3ed shortcut should be gone")
end)

run_test("shortcuts.list_declared: includes agentic launchers and direct space shortcuts", function()
  local declared = shortcuts.list_declared()
  local by_action = {}
  for _, item in ipairs(declared) do
    by_action[item.action] = item
  end

  assert_true(by_action.launch_antigravity ~= nil, "launch_antigravity should be declared")
  assert_equal(by_action.launch_antigravity.symbol, "⌘⌥A", "antigravity shortcut symbol")

  assert_true(by_action.launch_claude_code ~= nil, "launch_claude_code should be declared")
  assert_equal(by_action.launch_claude_code.symbol, "⌘⌥C", "claude code shortcut symbol")

  assert_true(by_action.open_workspace_navigator ~= nil, "open_workspace_navigator should be declared")
  assert_equal(by_action.open_workspace_navigator.symbol, "⌘⌥W", "workspace navigator symbol")

  assert_nil(by_action.stop_all_agents, "destructive stop action should not have a global shortcut")

  for index = 1, 10 do
    local key = index == 10 and "0" or tostring(index)
    assert_equal(by_action["focus_space_" .. index].symbol, "⌃" .. key, "focus space symbol")
    assert_equal(by_action["send_window_space_" .. index].symbol, "⌃⇧" .. key, "send space symbol")
  end
end)

run_test("shortcuts.get_command: space navigation actions route properly", function()
  for i = 1, 10 do
    local focus_cmd = shortcuts.get_command("focus_space_" .. i)
    assert_true(focus_cmd:match("yabai_control%.sh' 'space%-focus' '" .. i .. "'") ~= nil, "focus space " .. i)
    assert_true(focus_cmd:match("^yabai %-m") == nil, "focus space should not bypass yabai_control")

    local send_cmd = shortcuts.get_command("send_window_space_" .. i)
    assert_true(send_cmd:match("yabai_control%.sh' 'window%-space' '" .. i .. "'") ~= nil, "send window space " .. i)
  end
end)

run_test("shortcuts.get_command: agentic launcher commands resolve properly", function()
  local agy_cmd = shortcuts.get_command("launch_antigravity")
  assert_type(agy_cmd, "string", "agy cmd string")
  if agy_cmd ~= "" then
    assert_true(agy_cmd:match("open_local_workflow%.sh") ~= nil, "agy should use shared workflow runner")
    assert_true(agy_cmd:match("antigravity") ~= nil, "agy command should select antigravity workflow")
  end

  local claude_cmd = shortcuts.get_command("launch_claude_code")
  assert_type(claude_cmd, "string", "claude cmd string")
  if claude_cmd ~= "" then
    assert_true(claude_cmd:match("open_local_workflow%.sh") ~= nil, "claude should use shared workflow runner")
    assert_true(claude_cmd:match("claude%-code") ~= nil, "claude command should select claude workflow")
  end

  local ws_cmd = shortcuts.get_command("open_workspace_navigator")
  assert_type(ws_cmd, "string", "ws cmd string")
  if ws_cmd ~= "" then
    assert_true(ws_cmd:match("open_local_workflow%.sh") ~= nil, "workspace should use shared workflow runner")
    assert_true(ws_cmd:match("workspace%-navigator") ~= nil, "workspace command should select navigator workflow")
  end

  assert_equal(shortcuts.get_command("stop_all_agents"), "", "stop action should not be globally exposed")
end)


run_test("shortcuts.write_skhd_config: failed publication preserves the active file", function()
  local path = os.tmpname()
  local original = "# active shortcuts remain readable\n"
  local existing = assert(io.open(path, "w"))
  existing:write(original)
  existing:close()
  local rename = os.rename
  local pending
  os.rename = function(source, destination)
    pending = source
    assert_equal(destination, path, "publish target")
    local live = assert(io.open(path, "r"))
    assert_equal(live:read("*a"), original, "active config is unchanged before rename")
    live:close()
    local staged = assert(io.open(source, "r"))
    assert_true(staged:read("*a"):find("# SketchyBar Shortcuts", 1, true) == 1, "staged config is complete")
    staged:close()
    return nil, "simulated publication failure"
  end
  local ok_call, success, err = pcall(shortcuts.write_skhd_config, path)
  os.rename = rename
  assert_true(ok_call, "writer returns a recoverable error")
  assert_equal(success, false, "failed rename cannot report success")
  assert_true(err:find("simulated publication failure", 1, true) ~= nil, "publish failure is preserved")
  local live = assert(io.open(path, "r"))
  assert_equal(live:read("*a"), original, "failed publication preserves active bytes")
  live:close()
  assert_nil(io.open(pending, "r"), "failed staging file is removed")
  os.remove(path)
end)

run_test("shortcuts.write_skhd_config: identical output does not replace watched file", function()
  local path = os.tmpname()
  assert_true(shortcuts.write_skhd_config(path), "first publication succeeds")
  local rename = os.rename
  os.rename = function() error("unchanged output must not be republished") end
  local ok_call, success = pcall(shortcuts.write_skhd_config, path)
  os.rename = rename
  os.remove(path)
  assert_true(ok_call and success, "identical content succeeds without rename")
end)

run_test("shortcuts: Barista Files shortcut stays disabled on work and restricted-work profiles", function()
  local tmpbase = os.tmpname()
  os.remove(tmpbase)
  local tmpdir = tmpbase .. ".d"
  assert_true(os.execute("mkdir -p " .. shell_utils.shell_quote(tmpdir .. "/Applications/Barista Files.app")) ~= nil, "create fake app dir")

  local lua_bin = (type(arg) == "table" and arg[-1]) or "lua"
  local script_path = (type(arg) == "table" and arg[0]) or "tests/run_tests.lua"
  local repo_root = script_path:match("^(.+)/tests/[^/]+$") or "."
  local probe_path = tmpdir .. "/probe.lua"
  local probe = assert(io.open(probe_path, "w"))
  probe:write([[
local root = assert(os.getenv("BARISTA_CONFIG_DIR"))
package.path = root .. "/modules/?.lua;" .. root .. "/helpers/lib/?.lua;" .. package.path
local shortcuts = require("shortcuts")
local skhd = shortcuts.generate_skhd_config()
local declared_req = ""
for _, item in ipairs(shortcuts.list_declared()) do
  if item.action == "open_barista_files" then
    declared_req = tostring(item.requires or "")
  end
end
print(table.concat({
  shortcuts.get("open_barista_files") and "1" or "0",
  shortcuts.get_symbol("open_barista_files"),
  shortcuts.get_symbol("launch_barista_files"),
  shortcuts.get_command("open_barista_files") ~= "" and "1" or "0",
  shortcuts.get_command("launch_barista_files") ~= "" and "1" or "0",
  shortcuts.get_command("launch_afs_browser") ~= "" and "1" or "0",
  skhd:find("open_barista_files", 1, true) and "1" or "0",
  skhd:find("cmd + alt - e :", 1, true) and "1" or "0",
  declared_req,
}, "|"))
]])
  probe:close()

  local function run_case(state_json, extra_env)
    local state_path = tmpdir .. "/state.json"
    local sf = assert(io.open(state_path, "w"))
    sf:write(state_json)
    sf:close()
    local cmd = table.concat({
      "env -u BARISTA_PROFILE -u SKETCHYBAR_PROFILE",
      "HOME=" .. shell_utils.shell_quote(tmpdir),
      "BARISTA_CONFIG_DIR=" .. shell_utils.shell_quote(repo_root),
      "BARISTA_STATE_FILE=" .. shell_utils.shell_quote(state_path),
      "BARISTA_FILES_APP=" .. shell_utils.shell_quote(tmpdir .. "/Applications/Barista Files.app"),
      extra_env or "",
      shell_utils.shell_quote(lua_bin),
      shell_utils.shell_quote(probe_path),
    }, " ")
    local handle = assert(io.popen(cmd, "r"))
    local out = (handle:read("*a") or ""):gsub("%s+$", "")
    local ok_close = handle:close()
    assert_true(ok_close == true or ok_close == 0, "probe exited cleanly")
    return out
  end

  local ok_cases, err_cases = pcall(function()
    assert_equal(run_case('{"profile":"work"}'), "0|||0|0|0|0|0|barista_files", "work profile omits Barista Files shortcut")
    assert_equal(run_case('{"profile":"work","machine":{"profile_variant":"restricted-work","restricted":true}}'), "0|||0|0|0|0|0|barista_files", "restricted-work omits Barista Files shortcut")
    assert_equal(run_case('{}', "BARISTA_PROFILE=work"), "0|||0|0|0|0|0|barista_files", "BARISTA_PROFILE=work omits Barista Files shortcut")
    assert_equal(run_case('{"profile":"personal","menus":{"apple":{"items":{"barista_files":{"enabled":false}}}}}'), "0|||0|0|0|0|0|barista_files", "explicit disable omits Barista Files shortcut on personal")
    assert_equal(run_case('{"profile":"personal"}'), "1|⌘⌥E|⌘⌥E|1|1|1|1|1|barista_files", "personal keeps Barista Files shortcut")
    assert_equal(run_case('{"profile":"work","menus":{"apple":{"items":{"barista_files":{"enabled":true}}}}}'), "0|||0|0|0|0|0|barista_files", "carried-over enabled=true stays disabled on work")
    assert_equal(run_case('{"profile":"work","machine":{"profile_variant":"restricted-work","restricted":true},"menus":{"apple":{"items":{"barista_files":{"enabled":true}}}}}'), "0|||0|0|0|0|0|barista_files", "carried-over enabled=true stays disabled on restricted-work")
  end)

  os.execute("rm -rf " .. shell_utils.shell_quote(tmpdir))
  assert_true(ok_cases, err_cases)
end)
