-- Personal Profile (scawful)
-- ROM hacking, personal Emacs workflows, development tools

local profile = {}
local HOME = os.getenv("HOME")
local CODE_DIR = os.getenv("BARISTA_CODE_DIR") or (HOME .. "/src")
local CONFIG_DIR = os.getenv("BARISTA_CONFIG_DIR") or (HOME .. "/.config/sketchybar")

-- Profile metadata
profile.name = "personal"
profile.description = "Personal development setup with ROM hacking and Emacs"
profile.author = "scawful"

-- Integration toggles
profile.integrations = {
  control_center = true, -- Primary window-manager status + controls
  yaze = true,        -- ROM hacking with Yaze
  oracle = true,      -- Oracle cockpit + shortcuts
  music = true,       -- Studio launchers + SongForge helpers
  emacs = true,       -- Personal Emacs org-mode workflows
  halext = false,     -- halext-org (when ready)
  journal = true,     -- Journal/org-mode capture + inbox
  halext_org = true,  -- Halext-org dashboard widget
  workspace = true,   -- Workspace status
}

-- Window manager mode (expects yabai/skhd for personal setup)
profile.modes = {
  window_manager = "required",
}

-- Custom paths
profile.paths = {
  rom_doc = CODE_DIR .. "/docs/workflow/rom-hacking.org",
  yaze = CODE_DIR .. "/hobby/yaze",
  -- Installed qualified z3ed (symlink to ~/.yaze/qualified/<sha>/z3ed), not the
  -- shared yaze checkout's dev build.
  z3ed = (os.getenv("HOME") or "") .. "/.local/bin/z3ed",
  workflow_data = CONFIG_DIR .. "/data/workflow_shortcuts.json",
}

-- Custom menu sections (add to Apple menu)
profile.menu_sections = {
  { type = "submenu", name = "menu.emacs.section", icon = "", label = "Emacs Workspace", order = 60 },
}

-- Appearance preferences (these override state.json on profile load)
-- Comment out or remove to preserve existing state.json values
profile.appearance = {
  -- bar_height = 38,
  -- corner_radius = 0,
  -- bar_color = "0xd03b2b4a",
  -- blur_radius = 30,
  -- widget_scale = 1.0,
}

-- Widget configuration
profile.widgets = {
  agents = true,          -- Codex/Claude/Cursor/Gemini sessions, usage, local models
  afs_approvals = true,   -- badge for pending AFS agent-gate approvals (hidden when 0)
  clock = true,
  battery = true,
  network = true,
  system_info = true,
  volume = true,
}

-- Space configuration
profile.spaces = {
  count = 10,
  -- default_mode removed - let users set via control panel
  -- DO NOT set default_mode here unless you want to force window management
  icons = {
    ["1"] = "",  -- Code
    ["2"] = "",  -- Browser
    ["3"] = "󰊕",  -- ROM Hacking
    ["4"] = "",  -- Emacs
  }
}

-- Custom scripts (optional)
profile.scripts = function(base_scripts)
  -- Extend base scripts with profile-specific ones
  return base_scripts
end

-- Initialization hook (called once on profile load)
profile.init = function(sbar, config, modules)
  print("Loaded personal profile: ROM hacking + Emacs")
end

return profile
