local locator = {}

local HOME = os.getenv("HOME") or ""

local path_cache = {}
local command_cache = {}

function locator.clear_cache()
  path_cache = {}
  command_cache = {}
end

local function option_value(opts, key)
  if type(opts) ~= "table" then
    return nil
  end
  if type(opts.paths) == "table" then
    local path_value = opts.paths[key]
    if type(path_value) == "string" and path_value ~= "" then
      return path_value
    end
  end
  local direct_value = opts[key]
  if type(direct_value) == "string" and direct_value ~= "" then
    return direct_value
  end
  return nil
end

function locator.expand_path(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if path:sub(1, 2) == "~/" then
    return HOME .. path:sub(2)
  end
  return path
end

function locator.path_exists(path, want_dir)
  path = locator.expand_path(path) or path
  if not path or path == "" then
    return false
  end

  local cache_key = (want_dir and "d:" or "f:") .. path
  if path_cache[cache_key] ~= nil then
    return path_cache[cache_key]
  end

  local result = false
  local file, _, errcode = io.open(path, "r")
  if file then
    local _, _, read_code = file:read(0)
    file:close()
    local is_dir = (read_code == 21) -- EISDIR on POSIX/macOS
    if want_dir then
      result = is_dir
    else
      result = not is_dir
    end
  elseif want_dir and errcode ~= 2 then
    -- On POSIX, if io.open failed with something other than ENOENT (errno 2),
    -- e.g. permission issues or search-only directory, fall back to test -d
    local ok = os.execute(string.format("test -d %q", path))
    result = ok == true or ok == 0
  end

  if result then
    path_cache[cache_key] = true
  end
  return result
end

function locator.path_is_executable(path)
  path = locator.expand_path(path) or path
  if not path or path == "" then
    return false
  end

  local cache_key = "x:" .. path
  if path_cache[cache_key] ~= nil then
    return path_cache[cache_key]
  end

  local file = io.open(path, "r")
  if not file then
    return false
  end
  file:close()

  local ok = os.execute(string.format("test -x %q", path))
  local result = ok == true or ok == 0
  if result then
    path_cache[cache_key] = true
  end
  return result
end

function locator.command_path(command)
  if not command or command == "" then
    return nil
  end

  if command_cache[command] ~= nil then
    return command_cache[command] or nil
  end

  local handle = io.popen(string.format("command -v %q 2>/dev/null", command))
  if not handle then
    return nil
  end

  local result = handle:read("*a") or ""
  handle:close()
  result = result:gsub("%s+$", "")
  if result == "" then
    return nil
  end
  command_cache[command] = result
  return result
end

function locator.resolve_path(candidates, want_dir)
  local fallback = nil
  local max_index = 0

  for index in pairs(candidates or {}) do
    if type(index) == "number" and index > max_index then
      max_index = index
    end
  end

  for i = 1, max_index do
    local candidate = locator.expand_path(candidates[i])
    if candidate and candidate ~= "" then
      fallback = fallback or candidate
      if locator.path_exists(candidate, want_dir) then
        return candidate, true
      end
    end
  end

  return fallback, false
end

function locator.resolve_executable_path(candidates)
  local fallback = nil
  local max_index = 0

  for index in pairs(candidates or {}) do
    if type(index) == "number" and index > max_index then
      max_index = index
    end
  end

  for i = 1, max_index do
    local candidate = locator.expand_path(candidates[i])
    if candidate and candidate ~= "" then
      fallback = fallback or candidate
      if locator.path_is_executable(candidate) then
        return candidate, true
      end
    end
  end

  return fallback, false
end

function locator.resolve_config_dir(opts)
  local config_dir = option_value(opts, "config_dir")
    or os.getenv("BARISTA_CONFIG_DIR")
    or (HOME .. "/.config/sketchybar")
  return locator.expand_path(config_dir) or config_dir
end

function locator.load_state(config_dir)
  local ok_json, json = pcall(require, "json")
  if not ok_json then
    return nil
  end

  local file = io.open((config_dir or locator.resolve_config_dir()) .. "/state.json", "r")
  if not file then
    return nil
  end

  local contents = file:read("*a")
  file:close()

  local ok_decode, data = pcall(json.decode, contents)
  if not ok_decode or type(data) ~= "table" then
    return nil
  end
  return data
end

function locator.resolve_code_dir(opts)
  local state_paths = type(opts) == "table"
    and type(opts.state) == "table"
    and type(opts.state.paths) == "table"
    and opts.state.paths
    or nil

  local explicit = option_value(opts, "code_dir")
    or os.getenv("BARISTA_CODE_DIR")
    or (state_paths and (state_paths.code_dir or state_paths.code))
  if explicit and explicit ~= "" then
    return locator.expand_path(explicit) or explicit
  end

  for _, fallback in ipairs({ HOME .. "/src", HOME .. "/Code" }) do
    if locator.path_exists(fallback, true) then
      return fallback
    end
  end
  return HOME .. "/src"
end

function locator.resolve_yaze_dir(opts)
  local code_dir = locator.resolve_code_dir(opts)
  return locator.resolve_path({
    option_value(opts, "yaze"),
    os.getenv("BARISTA_YAZE_DIR"),
    code_dir .. "/hobby/yaze",
    code_dir .. "/yaze",
  }, true)
end

function locator.resolve_afs_root(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "afs"),
    use_global_apps and os.getenv("AFS_ROOT") or nil,
    code_dir .. "/lab/afs",
    code_dir .. "/afs",
  }, true)
end

function locator.resolve_afs_studio_root(opts, afs_root)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "afs_studio"),
    use_global_apps and os.getenv("AFS_STUDIO_ROOT") or nil,
    afs_root,
    afs_root and (afs_root .. "/apps/studio") or nil,
    code_dir .. "/lab/afs_suite",
    code_dir .. "/lab/afs/apps/studio",
    code_dir .. "/lab/afs_studio",
    code_dir .. "/afs/apps/studio",
    code_dir .. "/afs_studio",
  }, true)
end

function locator.resolve_afs_apps_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "afs_apps_launcher"),
    os.getenv("AFS_APPS_LAUNCHER"),
    code_dir .. "/tools/afs/launch.sh",
    use_global_apps and locator.command_path("afs-apps") or nil,
  })
end

function locator.resolve_afs_browser_app(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "afs_browser_app"),
    os.getenv("AFS_BROWSER_APP"),
    code_dir .. "/lab/afs_suite/build/apps/browser/afs-browser.app",
    code_dir .. "/lab/afs_suite/build_ai/apps/browser/afs-browser.app",
    code_dir .. "/lab/afs_suite/build/apps/browser/Debug/afs-browser.app",
    code_dir .. "/lab/afs_suite/build/apps/browser/Release/afs-browser.app",
    code_dir .. "/lab/afs/build/apps/browser/afs-browser.app",
    code_dir .. "/lab/afs/build_ai/apps/browser/afs-browser.app",
    code_dir .. "/lab/afs/build/apps/browser/Debug/afs-browser.app",
    code_dir .. "/lab/afs/build/apps/browser/Release/afs-browser.app",
    code_dir .. "/lab/afs/apps/browser/build/afs-browser.app",
    code_dir .. "/lab/afs/apps/browser/build_ai/afs-browser.app",
    code_dir .. "/lab/afs/apps/browser/build/Debug/afs-browser.app",
    code_dir .. "/lab/afs/apps/browser/build/Release/afs-browser.app",
    use_global_apps and (HOME .. "/Applications/AFS Browser.app") or nil,
    use_global_apps and (HOME .. "/Applications/afs-browser.app") or nil,
    use_global_apps and "/Applications/AFS Browser.app" or nil,
    use_global_apps and "/Applications/afs-browser.app" or nil,
  }, true)
end

function locator.resolve_ghostty_app(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "ghostty_app"),
    os.getenv("BARISTA_GHOSTTY_APP") or os.getenv("GHOSTTY_APP"),
    use_global_apps and "/Applications/Ghostty.app" or nil,
    use_global_apps and (HOME .. "/Applications/Ghostty.app") or nil,
    use_global_apps and "/Applications/ghostty.app" or nil,
    use_global_apps and (HOME .. "/Applications/ghostty.app") or nil,
  }, true)
end

function locator.resolve_lm_studio_app(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "lm_studio_app"),
    os.getenv("BARISTA_LM_STUDIO_APP") or os.getenv("LM_STUDIO_APP") or os.getenv("LMSTUDIO_APP"),
    use_global_apps and "/Applications/LM Studio.app" or nil,
    use_global_apps and (HOME .. "/Applications/LM Studio.app") or nil,
    use_global_apps and "/Applications/LMStudio.app" or nil,
    use_global_apps and (HOME .. "/Applications/LMStudio.app") or nil,
  }, true)
end

function locator.resolve_chatgpt_app(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "chatgpt_app"),
    os.getenv("BARISTA_CHATGPT_APP") or os.getenv("CHATGPT_APP"),
    use_global_apps and "/Applications/ChatGPT.app" or nil,
    use_global_apps and (HOME .. "/Applications/ChatGPT.app") or nil,
  }, true)
end

function locator.resolve_claude_app(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "claude_app"),
    os.getenv("BARISTA_CLAUDE_APP") or os.getenv("CLAUDE_APP"),
    use_global_apps and "/Applications/Claude.app" or nil,
    use_global_apps and (HOME .. "/Applications/Claude.app") or nil,
  }, true)
end

function locator.resolve_cursor_app(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_path({
    option_value(opts, "cursor_app"),
    os.getenv("BARISTA_CURSOR_APP") or os.getenv("CURSOR_APP"),
    use_global_apps and "/Applications/Cursor.app" or nil,
    use_global_apps and (HOME .. "/Applications/Cursor.app") or nil,
  }, true)
end

function locator.resolve_cortex_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  local resolved, found = locator.resolve_executable_path({
    option_value(opts, "cortex_bin"),
    option_value(opts, "cortex"),
    os.getenv("BARISTA_CORTEX_BIN") or os.getenv("CORTEX_BIN"),
    use_global_apps and (HOME .. "/.local/bin/cortex") or nil,
    code_dir .. "/lab/cortex/cortex",
    code_dir .. "/lab/cortex/.build/arm64-apple-macosx/release/cortex",
    code_dir .. "/lab/cortex/.build/arm64-apple-macosx/debug/cortex",
    code_dir .. "/cortex/cortex",
  })
  if found then
    return resolved, true
  end

  if use_global_apps then
    resolved = locator.command_path("cortex")
    if resolved then
      return resolved, true
    end
  end

  return resolved, false
end

function locator.resolve_stemforge_app(opts)
  local code_dir = locator.resolve_code_dir(opts)
  return locator.resolve_path({
    option_value(opts, "stemforge_app"),
    os.getenv("STEMFORGE_APP"),
    code_dir .. "/tools/stemforge/build/StemForge_artefacts/Release/Standalone/StemForge.app",
    code_dir .. "/tools/stemforge/build_ai/StemForge_artefacts/Release/Standalone/StemForge.app",
    code_dir .. "/tools/stemforge/build/StemForge_artefacts/Debug/Standalone/StemForge.app",
    code_dir .. "/lab/stemforge/build/StemForge_artefacts/Release/Standalone/StemForge.app",
    code_dir .. "/stemforge/build/StemForge_artefacts/Release/Standalone/StemForge.app",
    HOME .. "/Applications/StemForge.app",
    "/Applications/StemForge.app",
  }, true)
end

function locator.resolve_stem_sampler_app(opts)
  local code_dir = locator.resolve_code_dir(opts)
  return locator.resolve_path({
    option_value(opts, "stem_sampler_app"),
    os.getenv("STEM_SAMPLER_APP"),
    code_dir .. "/tools/stem-sampler/StemSampler.app",
    code_dir .. "/tools/stemsampler/StemSampler.app",
    code_dir .. "/tools/stem_sampler/StemSampler.app",
    HOME .. "/Applications/StemSampler.app",
    "/Applications/StemSampler.app",
  }, true)
end

local function resolve_open_oracle_yaze_app()
  -- Prefer the hash-checked qualified app named by Open Oracle.command so
  -- Apple-menu / ROM-hacking fallbacks never open an older Nightly by accident.
  local launcher = os.getenv("BARISTA_ORACLE_PROJECT_LAUNCHER")
    or ((HOME or "") .. "/Zelda/Projects/Oracle-of-Secrets/Open Oracle.command")
  launcher = locator.expand_path(launcher) or launcher
  local handle = io.open(launcher, "r")
  if not handle then
    return nil
  end
  local text = handle:read("*a") or ""
  handle:close()
  local relative = text:match("oracle_app=%$HOME(/%.yaze/qualified/[0-9a-f]+/yaze%.app)/Contents/MacOS/yaze")
  if not relative then
    return nil
  end
  return (HOME or "") .. relative
end

function locator.resolve_yaze_app(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local yaze_dir = os.getenv("BARISTA_YAZE_DIR")
    or option_value(opts, "yaze")
    or select(1, locator.resolve_yaze_dir(opts))
  local nightly_prefix = os.getenv("BARISTA_YAZE_NIGHTLY_PREFIX")
    or os.getenv("YAZE_NIGHTLY_PREFIX")
    or (HOME .. "/.local/yaze/nightly")
  local open_oracle_app = resolve_open_oracle_yaze_app()

  return locator.resolve_path({
    option_value(opts, "yaze_app"),
    os.getenv("BARISTA_YAZE_APP") or os.getenv("YAZE_APP"),
    open_oracle_app,
    HOME .. "/.yaze/oracle/yaze.app",
    "/Applications/yaze.app",
    HOME .. "/Applications/yaze.app",
    -- Nightly is development-only; keep it after the Oracle-qualified pins.
    nightly_prefix .. "/current/yaze.app",
    nightly_prefix .. "/yaze.app",
    HOME .. "/Applications/Yaze Nightly.app",
    HOME .. "/Applications/yaze nightly.app",
    HOME .. "/applications/Yaze Nightly.app",
    HOME .. "/applications/yaze nightly.app",
    "/Applications/Yaze Nightly.app",
    "/Applications/yaze nightly.app",
    yaze_dir and (yaze_dir .. "/build/presets/mac-ai/bin/Debug/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build/presets/mac-ai-fast/bin/Debug/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build/presets/mac-ai/bin/Release/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build_ai/bin/Debug/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build_ai/bin/Release/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build_ai/bin/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build/bin/Release/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build/bin/Debug/yaze.app") or nil,
    yaze_dir and (yaze_dir .. "/build/bin/yaze.app") or nil,
    code_dir .. "/hobby/yaze/build/presets/mac-ai/bin/Debug/yaze.app",
    code_dir .. "/hobby/yaze/build/presets/mac-ai-fast/bin/Debug/yaze.app",
    code_dir .. "/hobby/yaze/build_ai/bin/Debug/yaze.app",
    code_dir .. "/hobby/yaze/build_ai/bin/Release/yaze.app",
    code_dir .. "/hobby/yaze/build_ai/bin/yaze.app",
    code_dir .. "/hobby/yaze/build/bin/Release/yaze.app",
    code_dir .. "/hobby/yaze/build/bin/Debug/yaze.app",
    code_dir .. "/hobby/yaze/build/bin/yaze.app",
    code_dir .. "/yaze/build_ai/bin/Debug/yaze.app",
    code_dir .. "/yaze/build_ai/bin/Release/yaze.app",
    code_dir .. "/yaze/build_ai/bin/yaze.app",
    code_dir .. "/yaze/build/bin/Release/yaze.app",
    code_dir .. "/yaze/build/bin/Debug/yaze.app",
    code_dir .. "/yaze/build/bin/yaze.app",
  }, true)
end

function locator.resolve_yaze_launcher()
  local override = os.getenv("BARISTA_YAZE_LAUNCHER") or os.getenv("YAZE_LAUNCHER")
  if override and override ~= "" then
    override = locator.expand_path(override) or override
    if locator.path_is_executable(override) then
      return override, true
    end
    local resolved = locator.command_path(override)
    if resolved then
      return resolved, true
    end
  end

  local resolved = locator.command_path("yaze-nightly")
  if resolved then
    return resolved, true
  end

  return nil, false
end

function locator.resolve_z3ed_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local yaze_dir = os.getenv("BARISTA_YAZE_DIR")
    or option_value(opts, "yaze")
    or select(1, locator.resolve_yaze_dir(opts))

  local resolved, found = locator.resolve_executable_path({
    option_value(opts, "z3ed"),
    option_value(opts, "z3ed_launcher"),
    os.getenv("BARISTA_Z3ED_BIN") or os.getenv("Z3ED_BIN"),
    yaze_dir and (yaze_dir .. "/scripts/z3ed") or nil,
    yaze_dir and (yaze_dir .. "/dist/yaze-macos-local-test/z3ed") or nil,
    yaze_dir and (yaze_dir .. "/build/presets/mac-ai-fast/z3ed") or nil,
    yaze_dir and (yaze_dir .. "/build/presets/mac-ai/z3ed") or nil,
    code_dir .. "/hobby/yaze/scripts/z3ed",
    code_dir .. "/hobby/yaze/dist/yaze-macos-local-test/z3ed",
    code_dir .. "/hobby/yaze/build/presets/mac-ai-fast/z3ed",
    code_dir .. "/hobby/yaze/build/presets/mac-ai/z3ed",
    code_dir .. "/yaze/scripts/z3ed",
    code_dir .. "/yaze/dist/yaze-macos-local-test/z3ed",
    code_dir .. "/yaze/build/presets/mac-ai-fast/z3ed",
    code_dir .. "/yaze/build/presets/mac-ai/z3ed",
  })
  if found then
    return resolved, true
  end

  resolved = locator.command_path("z3ed")
  if resolved then
    return resolved, true
  end

  return resolved, false
end

function locator.resolve_sys_manual_binary(opts)
  local code_dir = locator.resolve_code_dir(opts)
  return locator.resolve_executable_path({
    code_dir .. "/lab/sys_manual/build/sys_manual",
    code_dir .. "/sys_manual/build/sys_manual",
    "/Applications/sys_manual.app/Contents/MacOS/sys_manual",
  })
end

function locator.resolve_help_center_bin(config_dir)
  return locator.resolve_executable_path({
    config_dir .. "/gui/bin/help_center",
    config_dir .. "/build/bin/help_center",
  })
end

function locator.resolve_icon_browser_bin(config_dir)
  return locator.resolve_executable_path({
    config_dir .. "/gui/bin/icon_browser",
    config_dir .. "/build/bin/icon_browser",
  })
end

function locator.resolve_mesen_run(opts)
  local override = option_value(opts, "mesen_run")
    or os.getenv("MESEN_RUN")
    or os.getenv("MESEN_RUN_BIN")
  if override and override ~= "" then
    override = locator.expand_path(override) or override
    if locator.path_is_executable(override) then
      return override, true
    end
    local resolved = locator.command_path(override)
    if resolved then
      return resolved, true
    end
  end

  local resolved = locator.command_path("mesen-run")
  if resolved then
    return resolved, true
  end

  return locator.resolve_executable_path({
    HOME .. "/bin/mesen-run",
    HOME .. "/.local/bin/mesen-run",
  })
end

function locator.resolve_afs_studio_binary(studio_root)
  return locator.resolve_path({
    studio_root and (studio_root .. "/build_ai/apps/studio/afs-studio.app") or nil,
    studio_root and (studio_root .. "/build_ai/apps/studio/afs-studio") or nil,
    studio_root and (studio_root .. "/build/apps/studio/afs-studio.app") or nil,
    studio_root and (studio_root .. "/build/apps/studio/afs-studio") or nil,
    studio_root and (studio_root .. "/build/afs_studio") or nil,
    studio_root and (studio_root .. "/build/bin/afs_studio") or nil,
  }, false)
end

function locator.resolve_afs_studio_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  return locator.resolve_executable_path({
    option_value(opts, "afs_studio_launcher"),
    os.getenv("AFS_STUDIO_LAUNCHER"),
    code_dir .. "/lab/afs-scawful/scripts/afs/utils/afs-studio",
    code_dir .. "/afs-scawful/scripts/afs/utils/afs-studio",
  })
end

function locator.resolve_afs_labeler_binary(studio_root, opts)
  local command_path = locator.command_path("afs-labeler") or locator.command_path("afs_labeler")
  local resolved, found = locator.resolve_executable_path({
    option_value(opts, "afs_labeler_bin"),
    os.getenv("AFS_LABELER_BIN"),
    command_path,
    studio_root and (studio_root .. "/build_ai/apps/studio/afs-labeler") or nil,
    studio_root and (studio_root .. "/build/apps/studio/afs-labeler") or nil,
    studio_root and (studio_root .. "/build/afs_labeler") or nil,
    studio_root and (studio_root .. "/build/bin/afs_labeler") or nil,
  })
  if found then
    return resolved, true
  end

  local app, app_found = locator.resolve_path({
    option_value(opts, "afs_labeler_app"),
    os.getenv("AFS_LABELER_APP"),
    studio_root and (studio_root .. "/build_ai/apps/studio/afs-labeler.app") or nil,
    studio_root and (studio_root .. "/build/apps/studio/afs-labeler.app") or nil,
  }, true)
  if app_found then
    return app, true
  end
  return nil, false
end

function locator.afs_studio_layout(studio_root)
  if not studio_root or studio_root == "" then
    return "legacy"
  end
  if locator.path_exists(studio_root .. "/apps/studio", true)
      or locator.path_exists(studio_root .. "/build_ai/apps/studio", true)
      or locator.path_exists(studio_root .. "/build/apps/studio", true) then
    return "suite"
  end
  return "legacy"
end

function locator.afs_build_dir(studio_root)
  if locator.path_exists(studio_root .. "/build_ai", true) then
    return "build_ai"
  end
  if locator.path_exists(studio_root .. "/build", true) then
    return "build"
  end
  return "build"
end

function locator.resolve_antigravity_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "antigravity_launcher"),
    os.getenv("ANTIGRAVITY_LAUNCHER"),
    use_global_apps and locator.command_path("agy") or nil,
    use_global_apps and (HOME .. "/.local/bin/agy") or nil,
    code_dir .. "/config/dotfiles/bin/agy",
  })
end

function locator.resolve_claude_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "claude_launcher"),
    os.getenv("CLAUDE_LAUNCHER"),
    use_global_apps and locator.command_path("claude") or nil,
    use_global_apps and (HOME .. "/.local/bin/claude") or nil,
    code_dir .. "/config/dotfiles/bin/claude",
  })
end

function locator.resolve_loom_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "loom_launcher"),
    os.getenv("LOOM_LAUNCHER"),
    use_global_apps and locator.command_path("loom") or nil,
    code_dir .. "/lab/loom/bin/loom",
    code_dir .. "/lab/loom/loom",
  })
end

function locator.resolve_ws_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "ws_launcher"),
    os.getenv("WS_LAUNCHER"),
    use_global_apps and locator.command_path("ws") or nil,
    code_dir .. "/tools/ws/bin/ws",
    code_dir .. "/config/dotfiles/bin/ws",
  })
end

function locator.resolve_stop_agents_launcher(opts)
  local code_dir = locator.resolve_code_dir(opts)
  local use_global_apps = not (type(opts) == "table" and opts.use_global_apps == false)
  return locator.resolve_executable_path({
    option_value(opts, "stop_agents_launcher"),
    os.getenv("STOP_AGENTS_LAUNCHER"),
    use_global_apps and locator.command_path("stop-agents") or nil,
    code_dir .. "/config/dotfiles/bin/stop-agents",
    code_dir .. "/tools/ws/stop-all-agents.sh",
  })
end

return locator
