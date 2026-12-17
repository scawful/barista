-- Emacs Integration Module
-- Integration with Emacs and org-mode workflows

local emacs = {}

local HOME = os.getenv("HOME")
local CONFIG_DIR = os.getenv("BARISTA_CONFIG_DIR") or (HOME .. "/.config/sketchybar")
local CODE_DIR = os.getenv("BARISTA_CODE_DIR") or (HOME .. "/src")
local EMACS_DIR = CODE_DIR .. "/config/emacs"
local DOCS_DIR = CODE_DIR .. "/docs/workflow"
local TASKS_DIR = CODE_DIR .. "/folio/tasks"
local TASK_STATES = {
  TODO = true,
  NEXT = true,
  ACTIVE = true,
  WAITING = true,
  BLOCKED = true,
  DONE = true,
  CANCELLED = true,
}

-- Configuration
emacs.config = {
  emacs_dir = EMACS_DIR,
  docs_dir = DOCS_DIR,
  tasks_file = TASKS_DIR .. "/active.md",
  rom_workflow = DOCS_DIR .. "/rom-hacking.org",
  dev_workflow = DOCS_DIR .. "/development.org",
  workspace_name = "Emacs", -- Default workspace/space name for Emacs
}

local function expand_path(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  if path:sub(1, 2) == "~/" then
    return HOME .. path:sub(2)
  end
  return path
end

local function resolve_scripts_dir()
  local override = os.getenv("BARISTA_SCRIPTS_DIR")
  if override and override ~= "" then
    return expand_path(override)
  end

  local ok, json = pcall(require, "json")
  if ok then
    local state_path = CONFIG_DIR .. "/state.json"
    local file = io.open(state_path, "r")
    if file then
      local content = file:read("*a")
      file:close()
      local ok_decode, data = pcall(json.decode, content)
      if ok_decode and type(data) == "table" and type(data.paths) == "table" then
        local candidate = expand_path(data.paths.scripts_dir or data.paths.scripts)
        if candidate and candidate ~= "" then
          return candidate
        end
      end
    end
  end

  local config_scripts = CONFIG_DIR .. "/scripts"
  local probe = io.open(config_scripts .. "/yabai_control.sh", "r")
  if probe then
    probe:close()
    return config_scripts
  end

  local legacy_scripts = HOME .. "/.config/scripts"
  local legacy_probe = io.open(legacy_scripts .. "/yabai_control.sh", "r")
  if legacy_probe then
    legacy_probe:close()
    return legacy_scripts
  end

  return config_scripts
end

-- Check if Emacs is installed
function emacs.is_installed()
  local handle = io.popen("command -v emacs 2>/dev/null")
  if not handle then return false end
  local result = handle:read("*a")
  handle:close()
  return result and result ~= ""
end

-- Check if Emacs is running
function emacs.is_running()
  local handle = io.popen("pgrep -x Emacs 2>/dev/null")
  if not handle then return false end
  local result = handle:read("*a")
  handle:close()
  return result and result ~= ""
end

-- Launch Emacs
function emacs.launch()
  os.execute("open -a Emacs &")
  return true
end

-- Launch Emacs with a specific file
function emacs.open_file(file_path)
  local cmd = string.format("open -a Emacs %q &", file_path)
  os.execute(cmd)
  return true
end

-- Launch emacsclient (if server is running)
function emacs.emacsclient(file_path)
  if file_path then
    local cmd = string.format("emacsclient -n %q 2>/dev/null || open -a Emacs %q", file_path, file_path)
    os.execute(cmd)
  else
    os.execute("emacsclient -n -c 2>/dev/null || open -a Emacs")
  end
  return true
end

-- Focus Emacs workspace using yabai
function emacs.focus_workspace(yabai_control_script)
  if not yabai_control_script then
    local scripts_dir = resolve_scripts_dir()
    yabai_control_script = scripts_dir .. "/yabai_control.sh"
  end

  local cmd = string.format(
    "bash %q space-focus-app Emacs",
    yabai_control_script
  )
  os.execute(cmd)
  return true
end

-- Get recent org files
function emacs.get_recent_org_files(max_count)
  max_count = max_count or 5

  local cmd = string.format(
    "find %q -type f -name '*.org' -exec stat -f '%%m %%N' {} \\; 2>/dev/null | sort -rn | head -n %d",
    emacs.config.docs_dir,
    max_count
  )

  local handle = io.popen(cmd)
  if not handle then
    return {}
  end

  local org_files = {}
  for line in handle:lines() do
    local timestamp, path = line:match("^(%d+)%s+(.+)$")
    if path then
      local name = path:match("([^/]+)$")
      table.insert(org_files, {
        path = path,
        name = name,
        timestamp = tonumber(timestamp) or 0,
      })
    end
  end
  handle:close()

  return org_files
end

local function parse_task_line(line, section)
  local status, title = line:match("^%*+%s+(%u+)%s+(.+)$")
  if status and TASK_STATES[status] and title then
    return status, title
  end

  local marker, markdown_title = line:match("^%s*[-*]%s+%[([ xX%-])%]%s+(.+)$")
  if not marker then
    return nil, nil
  end
  local explicit_state, explicit_title = markdown_title:match("^%[(%u+)%]%s+(.+)$")
  if explicit_state and not TASK_STATES[explicit_state] then
    explicit_state, explicit_title = nil, nil
  end
  if marker == "x" or marker == "X" then
    return "DONE", explicit_title or markdown_title
  end
  if marker == "-" then
    return "CANCELLED", explicit_title or markdown_title
  end
  if explicit_state then
    return explicit_state, explicit_title
  end
  local normalized_section = (section or ""):lower()
  if normalized_section == "active" then
    return "ACTIVE", markdown_title
  end
  if normalized_section == "waiting" then
    return "WAITING", markdown_title
  end
  if normalized_section == "blocked" then
    return "BLOCKED", markdown_title
  end
  return "TODO", markdown_title
end

local function task_rows()
  local file = io.open(emacs.config.tasks_file, "r")
  if not file then
    return {}
  end

  local rows = {}
  local section = ""
  for line in file:lines() do
    local markdown_section = line:match("^##+%s+(.+)%s*$")
    if markdown_section then
      section = markdown_section
    else
      local status, title = parse_task_line(line, section)
      if status and title then
        table.insert(rows, { status = status, title = title })
      end
    end
  end
  file:close()
  return rows
end

-- Get open task count from the canonical Markdown/Org task board.
function emacs.get_task_count()
  local todo_count = 0
  for _, task in ipairs(task_rows()) do
    if task.status ~= "DONE" and task.status ~= "CANCELLED" then
      todo_count = todo_count + 1
    end
  end
  return todo_count
end

-- Get done task count
function emacs.get_done_count()
  local done_count = 0
  for _, task in ipairs(task_rows()) do
    if task.status == "DONE" then
      done_count = done_count + 1
    end
  end
  return done_count
end

-- Parse tasks from the canonical Markdown/Org task board.
function emacs.get_tasks(max_count)
  max_count = max_count or 10
  local tasks = {}
  for _, task in ipairs(task_rows()) do
    if #tasks >= max_count then
      break
    end
    table.insert(tasks, task)
  end
  return tasks
end

-- Open the canonical task board.
function emacs.open_tasks()
  return emacs.open_file(emacs.config.tasks_file)
end

-- Open ROM workflow
function emacs.open_rom_workflow()
  return emacs.open_file(emacs.config.rom_workflow)
end

-- Open dev workflow
function emacs.open_dev_workflow()
  return emacs.open_file(emacs.config.dev_workflow)
end

-- Execute org-capture (requires emacsclient)
function emacs.org_capture(template_key)
  local cmd
  if template_key then
    cmd = string.format("emacsclient -e '(org-capture nil \"%s\")' 2>/dev/null", template_key)
  else
    cmd = "emacsclient -e '(org-capture)' 2>/dev/null"
  end
  os.execute(cmd)
  return true
end

-- Execute arbitrary elisp command
function emacs.eval_elisp(elisp_code)
  local cmd = string.format("emacsclient -e %q 2>/dev/null", elisp_code)
  local handle = io.popen(cmd)
  if not handle then
    return nil
  end

  local result = handle:read("*a")
  handle:close()
  return result
end

-- Check if Emacs server is running
function emacs.server_running()
  local result = emacs.eval_elisp("(server-running-p)")
  return result and result:match("t")
end

-- Create menu items for Emacs integration
function emacs.create_menu_items(ctx)
  local items = {}

  -- Launch/Focus Emacs
  local emacs_running = emacs.is_running()
  local emacs_icon = "󰘔"
  local emacs_label = emacs_running and "Focus Emacs" or "Launch Emacs"

  table.insert(items, {
    type = "item",
    name = "emacs.launch",
    icon = emacs_icon,
    label = emacs_label,
    action = emacs_running
      and ctx.call_script(ctx.scripts.yabai_control, "space-focus-app", "Emacs")
      or "open -a Emacs",
  })

  -- Workflow documents
  table.insert(items, {
    type = "item",
    name = "emacs.tasks",
    icon = "󰩹",
    label = "Task Board",
    action = ctx.open_path(emacs.config.tasks_file),
  })

  table.insert(items, {
    type = "item",
    name = "emacs.rom_workflow",
    icon = "󰊕",
    label = "ROM Workflow",
    action = ctx.open_path(emacs.config.rom_workflow),
  })

  table.insert(items, {
    type = "item",
    name = "emacs.dev_workflow",
    icon = "",
    label = "Dev Workflow",
    action = ctx.open_path(emacs.config.dev_workflow),
  })

  local scripts_dir = (ctx.paths and ctx.paths.scripts_dir) or (ctx.CONFIG_DIR or CONFIG_DIR) .. "/scripts"
  local workbench = scripts_dir .. "/emacs_workbench.sh"
  local function workbench_action(action)
    return ctx.call_script(workbench, action)
  end
  local workspace_items = {}
  for _, entry in ipairs({
    { "zelda", "Zelda Hacking", "󰊕" },
    { "opxy", "Workstation", "󰎈" },
    { "studio", "Studio", "󰓃" },
    { "dev", "Dev Tools", "󰆍" },
    { "writing", "Writing", "󰈙" },
  }) do
    table.insert(workspace_items, {
      type = "item", name = "emacs.workspace." .. entry[1], label = entry[2],
      icon = entry[3], action = workbench_action(entry[2]),
    })
  end
  if ctx.call_script then
    table.insert(items, {
      type = "submenu",
      name = "emacs.workspaces",
      icon = "󰕰",
      label = "Workspaces",
      items = workspace_items,
    })
    table.insert(items, {
      type = "item", name = "emacs.projects", icon = "󰉋", label = "Find Project",
      action = workbench_action("projects"),
    })
    table.insert(items, {
      type = "item", name = "emacs.recent_org", icon = "󰈙", label = "Recent Org Files",
      action = workbench_action("recent-org"),
    })
  end

  -- Org capture (if server is running)
  if emacs.server_running() then
    table.insert(items, {
      type = "separator",
      name = "emacs.sep1",
    })

    table.insert(items, {
      type = "item",
      name = "emacs.capture",
      icon = "󰄀",
      label = "Org Capture",
      action = "emacsclient -e '(org-capture)' 2>/dev/null &",
    })
  end

  -- Open Emacs config directory
  if emacs.config.emacs_dir then
    table.insert(items, {
      type = "item",
      name = "emacs.config",
      icon = "󰒓",
      label = "Emacs Config",
      action = ctx.open_path(emacs.config.emacs_dir),
    })
  end

  return items
end

-- Get status text for display
function emacs.get_status_text()
  if emacs.is_running() then
    local task_count = emacs.get_task_count()
    if task_count > 0 then
      return string.format("%d tasks", task_count)
    else
      return "Running"
    end
  else
    return "Not Running"
  end
end

-- Get icon for status
function emacs.get_status_icon()
  if emacs.is_running() then
    return ""
  else
    return ""
  end
end

return emacs
