-- test_profile.lua - Tests for modules/profile.lua

local profile = require("profile")

run_test("profile integrations: personal surfaces are opt-in", function()
  local expected = {
    minimal = false,
    cozy = false,
    work = false,
    personal = true,
  }

  for name, enabled in pairs(expected) do
    local selected = require("profiles." .. name)
    assert_equal(selected.integrations.oracle, enabled, name .. " oracle integration")
    assert_equal(selected.integrations.music, enabled, name .. " music integration")
  end
end)

run_test("profile integrations: unfinished work sources stay disabled", function()
  local work = require("profiles.work")
  assert_equal(work.integrations.halext, false, "work halext integration")
  assert_equal(work.integrations.oracle, false, "work Oracle integration")
  assert_equal(work.integrations.music, false, "work music integration")
  assert_equal(work.widgets.cpp_build_status, nil, "work should not advertise a dormant C++ widget")
  assert_equal(work.widgets.ssh_connections, nil, "work should not advertise a dormant SSH widget")
end)

run_test("get_selected_profile: nil state returns minimal", function()
  local result = profile.get_selected_profile(nil)
  assert_equal(result, "minimal", "default profile")
end)

run_test("get_selected_profile: empty state returns minimal", function()
  local result = profile.get_selected_profile({})
  assert_equal(result, "minimal", "empty state default")
end)

run_test("get_selected_profile: state.profile overrides", function()
  local result = profile.get_selected_profile({ profile = "custom" })
  assert_equal(result, "custom", "state override")
end)

run_test("get_selected_profile: BARISTA_PROFILE env overrides default", function()
  local result = profile.get_selected_profile({}, {
    env = {
      BARISTA_PROFILE = "personal",
    }
  })
  assert_equal(result, "personal", "BARISTA_PROFILE env override")
end)

run_test("get_selected_profile: SKETCHYBAR_PROFILE env fallback still works", function()
  local result = profile.get_selected_profile({}, {
    env = {
      SKETCHYBAR_PROFILE = "work",
    }
  })
  assert_equal(result, "work", "SKETCHYBAR_PROFILE env fallback")
end)

run_test("get_selected_profile: local config profile used when state/env unset", function()
  local result = profile.get_selected_profile({}, {
    config = {
      profile = "personal",
    }
  })
  assert_equal(result, "personal", "config profile override")
end)

run_test("get_selected_profile: state still beats env and local config", function()
  local result = profile.get_selected_profile({ profile = "cozy" }, {
    env = {
      BARISTA_PROFILE = "work",
    },
    config = {
      profile = "personal",
    }
  })
  assert_equal(result, "cozy", "state should win")
end)

run_test("merge_config: nil profile returns base", function()
  local base = { widgets = { clock = true } }
  local result = profile.merge_config(base, nil)
  assert_equal(result.widgets.clock, true, "base preserved")
end)

run_test("merge_config: appearance merge (only nil keys)", function()
  local base = { appearance = { bar_height = 28 } }
  local prof = { appearance = { bar_height = 32, corner_radius = 5 } }
  local result = profile.merge_config(base, prof)
  -- bar_height already set in base, should NOT be overwritten
  assert_equal(result.appearance.bar_height, 28, "existing preserved")
  -- corner_radius was nil, should be set
  assert_equal(result.appearance.corner_radius, 5, "new key set")
end)

run_test("merge_config: widgets merge (only nil keys)", function()
  local base = { widgets = { clock = true } }
  local prof = { widgets = { clock = false, battery = true } }
  local result = profile.merge_config(base, prof)
  assert_equal(result.widgets.clock, true, "existing preserved")
  assert_equal(result.widgets.battery, true, "new widget set")
end)

run_test("merge_config: state defaults do not shadow profile widgets", function()
  local state = require("state")
  for _, name in ipairs({ "minimal", "cozy", "work", "personal" }) do
    local selected = require("profiles." .. name)
    local result = profile.merge_config(state.normalize({}), selected)
    for key, value in pairs(selected.widgets or {}) do
      assert_equal(result.widgets[key], value, name .. " widgets." .. key)
    end
  end
end)

run_test("merge_config: modes merge (auto overridden)", function()
  local base = { modes = { window_manager = "auto" } }
  local prof = { modes = { window_manager = "disabled" } }
  local result = profile.merge_config(base, prof)
  assert_equal(result.modes.window_manager, "disabled", "auto overridden")
end)

run_test("merge_config: modes merge (explicit not overridden)", function()
  local base = { modes = { window_manager = "required" } }
  local prof = { modes = { window_manager = "disabled" } }
  local result = profile.merge_config(base, prof)
  -- "required" is not nil and not "auto", should be preserved
  assert_equal(result.modes.window_manager, "required", "explicit preserved")
end)

run_test("merge_config: spaces count provides non-yabai fallback", function()
  local base = { spaces = {} }
  local prof = { spaces = { count = 6 } }
  local result = profile.merge_config(base, prof)
  assert_equal(result.spaces.count, 6, "space count merged for native fallback")
end)

run_test("get_integration_flags: nil profile", function()
  local result = profile.get_integration_flags(nil)
  assert_type(result, "table", "returns table")
end)

run_test("get_integration_flags: empty profile", function()
  local result = profile.get_integration_flags({})
  assert_type(result, "table", "returns table")
end)

run_test("get_integration_flags: returns integrations", function()
  local result = profile.get_integration_flags({ integrations = { yaze = true } })
  assert_equal(result.yaze, true, "yaze flag")
end)

run_test("get_menu_sections: nil profile", function()
  local result = profile.get_menu_sections(nil)
  assert_type(result, "table", "returns table")
  assert_equal(#result, 0, "empty")
end)

run_test("get_menu_sections: sorted by order", function()
  local p = { menu_sections = {
    { name = "B", order = 2 },
    { name = "A", order = 1 },
    { name = "C", order = 3 },
  }}
  local result = profile.get_menu_sections(p)
  assert_equal(result[1].name, "A", "sorted first")
  assert_equal(result[2].name, "B", "sorted second")
  assert_equal(result[3].name, "C", "sorted third")
end)

run_test("get_paths: nil profile", function()
  local result = profile.get_paths(nil)
  assert_type(result, "table", "returns table")
end)

run_test("get_paths: returns paths table", function()
  local result = profile.get_paths({ paths = { custom = "/foo" } })
  assert_equal(result.custom, "/foo", "custom path")
end)

run_test("is_work_profile: detects work, restricted, and machine variants", function()
  assert_true(profile.is_work_profile({ profile = "work" }, { env = {} }), "work profile")
  assert_true(profile.is_work_profile({ profile = "restricted" }, { env = {} }), "restricted profile")
  assert_true(profile.is_work_profile({ profile = "restricted-work" }, { env = {} }), "restricted-work profile")
  assert_true(profile.is_work_profile({ machine = { restricted = true } }, { env = {} }), "machine.restricted flag")
  assert_true(profile.is_work_profile({ machine = { profile_variant = "work" } }, { env = {} }), "work variant")
  assert_true(profile.is_work_profile({ machine = { profile_variant = "restricted-work" } }, { env = {} }), "restricted-work variant")
  assert_true(profile.is_work_profile({}, { env = { BARISTA_PROFILE = "work" } }), "BARISTA_PROFILE=work")
  assert_true(not profile.is_work_profile({ profile = "personal" }, { env = {} }), "personal profile")
  assert_true(not profile.is_work_profile({ profile = "cozy" }, { env = {} }), "cozy profile")
  assert_true(not profile.is_work_profile({ profile = "minimal" }, { env = {} }), "minimal profile")
  assert_true(not profile.is_work_profile({}, { env = {} }), "empty state defaults non-work")
end)

run_test("personal_apple_item_enabled: defaults off on work and honors explicit overrides", function()
  assert_true(not profile.personal_apple_item_enabled({ profile = "work" }, "barista_files", { env = {} }), "work default off")
  assert_true(not profile.personal_apple_item_enabled({ machine = { profile_variant = "restricted-work", restricted = true } }, "barista_files", { env = {} }), "restricted-work default off")
  assert_true(profile.personal_apple_item_enabled({ profile = "personal" }, "barista_files", { env = {} }), "personal default on")
  assert_true(profile.personal_apple_item_enabled({ profile = "minimal" }, "barista_files", { env = {} }), "minimal default on")
  assert_true(not profile.personal_apple_item_enabled({
    profile = "personal",
    menus = { apple = { items = { barista_files = { enabled = false } } } },
  }, "barista_files", { env = {} }), "explicit false hides on personal")
  assert_true(not profile.personal_apple_item_enabled({
    profile = "personal",
    menus = { apple = { items = { barista_files = { enabled = "false" } } } },
  }, "barista_files", { env = {} }), "string false hides on personal")
  assert_true(not profile.personal_apple_item_enabled({
    profile = "work",
    menus = { apple = { items = { barista_files = { enabled = true } } } },
  }, "barista_files", { env = {} }), "carried-over enabled=true stays hidden on work")
  assert_true(not profile.personal_apple_item_enabled({
    machine = { profile_variant = "restricted-work", restricted = true },
    menus = { apple = { items = { barista_files = { enabled = true } } } },
  }, "barista_files", { env = {} }), "carried-over enabled=true stays hidden on restricted-work")
end)
