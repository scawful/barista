local menu = require("menu")

run_test("menu: menus.apple.enabled=false skips the Apple chip", function()
  local previous = package.loaded.apple_menu_enhanced
  local setup_calls = 0
  package.loaded.apple_menu_enhanced = {
    setup = function()
      setup_calls = setup_calls + 1
      return { popup_parents = { "apple_menu" } }
    end,
  }
  local ok, metadata = pcall(menu.render_all_menus, {
    state = { menus = { apple = { enabled = false } } },
    theme = { WHITE = "0xffffffff", bar = { bg = "0xff000000" } },
    scripts = { yabai_control = "/tmp/scripts/yabai_control.sh" },
  })
  package.loaded.apple_menu_enhanced = previous
  assert_true(ok, metadata)
  assert_equal(setup_calls, 0, "disabled Apple menu should not render")
  assert_equal(#metadata.popup_parents, 0, "disabled Apple menu registers no popup parent")
end)

run_test("menu: enhanced Apple menu receives the resolved SketchyBar binary", function()
  local previous = package.loaded.apple_menu_enhanced
  local received = nil
  local metadata = nil

  package.loaded.apple_menu_enhanced = {
    setup = function(ctx)
      received = ctx
      return {
        popup_parents = { "apple_menu" },
        submenu_parents = { "menu.level1", "menu.level2" },
        submenu_ancestors = {
          ["menu.level2"] = { "menu.level1" },
        },
      }
    end,
  }

  local ok, err = pcall(function()
    metadata = menu.render_all_menus({
      theme = { WHITE = "0xffffffff", bar = { bg = "0xff000000" } },
      scripts = { yabai_control = "/tmp/scripts/yabai_control.sh" },
      SKETCHYBAR_BIN = "/opt/homebrew/bin/sketchybar",
      sketchybar_bin = "/opt/homebrew/bin/sketchybar",
    })
  end)

  package.loaded.apple_menu_enhanced = previous
  assert_true(ok, err)
  assert_true(received ~= nil, "enhanced Apple menu should be invoked")
  assert_equal(received.SKETCHYBAR_BIN, "/opt/homebrew/bin/sketchybar", "uppercase binary path should be forwarded")
  assert_equal(received.sketchybar_bin, "/opt/homebrew/bin/sketchybar", "lowercase binary path should be forwarded")
  assert_equal(
    table.concat(metadata.submenu_ancestors["menu.level2"] or {}, "|"),
    "menu.level1",
    "enhanced menu ancestor metadata should survive aggregation"
  )
end)

run_test("menu: legacy fallback omits Barista Files and Kino on work profiles and when disabled", function()
  local menu_renderer = require("menu_renderer")
  local previous_loaded = package.loaded.apple_menu_enhanced
  local previous_preload = package.preload.apple_menu_enhanced
  local previous_create = menu_renderer.create
  local captured = nil
  local tmp_root = string.format("%s/barista_menu_context_%d", os.getenv("TMPDIR") or "/tmp", math.random(100000, 999999))
  local kino_app = tmp_root .. "/Kino.app"
  local crate_app = tmp_root .. "/Crate.app"
  local prism_app = tmp_root .. "/Prism.app"
  os.execute(string.format("mkdir -p %q %q %q", kino_app, crate_app, prism_app))

  package.loaded.apple_menu_enhanced = nil
  package.preload.apple_menu_enhanced = function()
    error("forced fallback for test")
  end
  menu_renderer.create = function()
    return {
      render = function(_, items)
        captured = items
      end,
      get_metadata = function()
        return {}
      end,
    }
  end

  local function render_for(state)
    captured = nil
    local ok, err = pcall(menu.render_all_menus, {
      state = state,
      sbar = { add = function() end },
      theme = { WHITE = "0xffffffff", bar = { bg = "0xff000000" } },
      paths = {
        apple_launcher = "/tmp/open_control_panel.sh",
        kino_app = kino_app,
        crate_app = crate_app,
        prism_app = prism_app,
      },
      scripts = { yabai_control = "/tmp/scripts/yabai_control.sh" },
      subscribe_popup_autoclose = function() end,
      call_script = function(path, ...)
        local parts = { path }
        for _, value in ipairs({ ... }) do
          table.insert(parts, tostring(value))
        end
        return table.concat(parts, " ")
      end,
      open_path = function(path)
        return "open " .. tostring(path)
      end,
    })
    assert_true(ok, err)
    local names = {}
    for _, item in ipairs(captured or {}) do
      names[item.name] = true
    end
    return names
  end

  local ok_run, run_err = pcall(function()
    local work = render_for({ profile = "work" })
    assert_nil(work["menu.tools.barista.files"], "work hides legacy Barista Files row")
    assert_nil(work["menu.tools.crate"], "work hides legacy Crate row")
    assert_nil(work["menu.tools.prism"], "work hides legacy Prism row")
    assert_nil(work["menu.tools.kino"], "work hides legacy Kino row")
    assert_true(work["menu.tools.barista.config"] == true, "work keeps Barista config row")

    local restricted = render_for({ profile = "work", machine = { profile_variant = "restricted-work", restricted = true } })
    assert_nil(restricted["menu.tools.barista.files"], "restricted-work hides legacy Barista Files row")
    assert_nil(restricted["menu.tools.crate"], "restricted-work hides legacy Crate row")
    assert_nil(restricted["menu.tools.prism"], "restricted-work hides legacy Prism row")
    assert_nil(restricted["menu.tools.kino"], "restricted-work hides legacy Kino row")

    local disabled = render_for({
      profile = "personal",
      menus = {
        apple = {
          items = {
            barista_files = { enabled = false },
            crate = { enabled = false },
            prism = { enabled = false },
            kino = { enabled = false },
          },
        },
      },
    })
    assert_nil(disabled["menu.tools.barista.files"], "explicit disable hides legacy Barista Files row")
    assert_nil(disabled["menu.tools.crate"], "explicit disable hides legacy Crate row")
    assert_nil(disabled["menu.tools.prism"], "explicit disable hides legacy Prism row")
    assert_nil(disabled["menu.tools.kino"], "explicit disable hides legacy Kino row")

    local personal = render_for({ profile = "personal" })
    assert_true(personal["menu.tools.barista.files"] == true, "personal keeps legacy Barista Files row")
    assert_true(personal["menu.tools.crate"] == true, "personal keeps legacy Crate row when installed")
    assert_true(personal["menu.tools.prism"] == true, "personal keeps legacy Prism row when installed")
    assert_true(personal["menu.tools.kino"] == true, "personal keeps legacy Kino row when installed")

    local carried_over = render_for({
      profile = "work",
      menus = {
        apple = {
          items = {
            barista_files = { enabled = true },
            crate = { enabled = true },
            prism = { enabled = true },
            kino = { enabled = true },
          },
        },
      },
    })
    assert_nil(carried_over["menu.tools.barista.files"], "carried-over enabled=true keeps legacy Barista Files row hidden on work")
    assert_nil(carried_over["menu.tools.crate"], "carried-over enabled=true keeps legacy Crate row hidden on work")
    assert_nil(carried_over["menu.tools.prism"], "carried-over enabled=true keeps legacy Prism row hidden on work")
    assert_nil(carried_over["menu.tools.kino"], "carried-over enabled=true keeps legacy Kino row hidden on work")
  end)

  os.execute(string.format("rm -rf %q", tmp_root))
  package.loaded.apple_menu_enhanced = previous_loaded
  package.preload.apple_menu_enhanced = previous_preload
  menu_renderer.create = previous_create
  assert_true(ok_run, run_err)
end)
