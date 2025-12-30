-- @description trs_Set Startup Action
-- @author Taras Umanskiy
-- @version 1.3
-- @provides [main] .
-- @link https://github.com/Tarasmetal/ReaScripts
-- @donation https://paypal.me/Tarasmetal
-- @about
--   Native gfx window to select actions and run them as a startup action list.
-- @changelog
--   + Added native gfx action manager
--   + Search supports named command IDs such as _RS...
--   + Named command IDs are matched via NamedCommandLookup

local r = reaper
local gfx = gfx
local SECTION = "trs_Set Startup Action"
local WINDOW_TITLE = "trs_Set Startup Action"
local INITIAL_W, INITIAL_H = 760, 520

local _, script_path = r.get_action_context()
local script_dir = script_path:match("^(.*[\\/])") or ""
local settings_path = script_dir .. "trs_Set Startup Action.ini"

local function load_actions()
  local actions = {}
  local file = io.open(settings_path, "r")
  if not file then return actions end
  for line in file:lines() do
    local command, name = line:match("^(.-)\t(.*)$")
    if command and command ~= "" then
      actions[#actions + 1] = { command = command, name = name or command }
    end
  end
  file:close()
  return actions
end

local actions = load_actions()
local action_catalog = {}
local catalog_error = nil
local selected_action, selected_saved = 1, 1
local filter, status = "", ""
local list_scroll = 0

local function save_actions()
  local lines = {}
  for _, action in ipairs(actions) do
    local name = (action.name or action.command):gsub("[\r\n\t]", " ")
    lines[#lines + 1] = action.command .. "\t" .. name
  end
  local file, err = io.open(settings_path, "w")
  if not file then
    status = "Cannot write settings file: " .. tostring(err)
    return false
  end
  file:write(table.concat(lines, "\n"))
  file:close()
  return true
end

local function enumerate_actions()
  if not r.CF_EnumerateActions then
    catalog_error = "Action list enumeration requires the SWS extension."
    return
  end
  local index = 0
  while true do
    local command, name = r.CF_EnumerateActions(0, index, "")
    if not command or command == 0 or command == "" then break end
    local command_string = tostring(command)
    local named_command = r.ReverseNamedCommandLookup and r.ReverseNamedCommandLookup(tonumber(command_string) or 0) or ""
    action_catalog[#action_catalog + 1] = {
      command = command_string,
      named_command = tostring(named_command or ""),
      name = tostring(name or command),
    }
    index = index + 1
  end
  if #action_catalog == 0 then
    catalog_error = "No actions found. Check that SWS is installed."
  end
end

enumerate_actions()

local function text_width(text)
  local width = gfx.measurestr(text)
  return width
end

local function draw_text(x, y, text, color)
  gfx.set(color[1], color[2], color[3], 1)
  gfx.x, gfx.y = x, y
  gfx.drawstr(text)
end

local WHITE = {0.92, 0.93, 0.95}
local MUTED = {0.62, 0.66, 0.72}
local BLUE = {0.25, 0.58, 0.92}
local DARK = {0.10, 0.11, 0.13}
local ROW = {0.15, 0.16, 0.19}
local HIGHLIGHT = {0.20, 0.31, 0.43}

local function fill(x, y, w, h, color)
  gfx.set(color[1], color[2], color[3], 1)
  gfx.rect(x, y, w, h, 1)
end

local function button(x, y, w, h, label, enabled)
  fill(x, y, w, h, enabled and BLUE or ROW)
  draw_text(x + 10, y + 7, label, enabled and WHITE or MUTED)
  local mx, my = gfx.mouse_x, gfx.mouse_y
  return enabled and (gfx.mouse_cap & 1 == 1) and mx >= x and mx <= x + w and my >= y and my <= y + h
end

local function visible_catalog()
  local result = {}
  local query = filter:lower()
  local resolved_query_id = query ~= "" and r.NamedCommandLookup(filter) or 0
  for _, action in ipairs(action_catalog) do
    local command_id = tostring(action.command):lower()
    local named_id = tostring(action.named_command or ""):lower()
    local id_matches = (resolved_query_id ~= 0 and tonumber(action.command) == resolved_query_id)
      or command_id:find(query, 1, true)
      or (named_id ~= "" and named_id:find(query, 1, true))
    if query == "" or action.name:lower():find(query, 1, true) or id_matches then
      result[#result + 1] = action
    end
  end
  return result
end

local function generate_startup_script()
  if #actions == 0 then
    status = "Add at least one action before generating the startup script."
    return
  end

  local generated_path = script_dir .. "trs_Set Startup Action.lua"
  local generated_source = [=[-- @description trs_Set_Startup_Action
-- @author Taras Umanskiy
-- @version 1.0
-- @provides [main] .
-- @link https://github.com/Tarasmetal/ReaScripts
-- @donation https://paypal.me/Tarasmetal
-- @about Runs actions listed in trs_Set_Startup_Action.ini beside this script.

local r = reaper
local _, script_path = r.get_action_context()
local script_dir = script_path:match("^(.*[\\/])") or ""
local ini_path = script_dir .. "trs_Set Startup Action.ini"
local file, err = io.open(ini_path, "r")
if not file then
  r.ShowMessageBox("Cannot open startup actions file:\\n" .. ini_path .. "\\n\\n" .. tostring(err), "trs_Set Startup Action", 0)
  return
end

r.Undo_BeginBlock()
r.PreventUIRefresh(1)
for line in file:lines() do
  local command = line:match("^(.-)\\t") or line
  if command ~= "" then
    local command_id = tonumber(command) or r.NamedCommandLookup(command)
    if command_id and command_id ~= 0 then
      r.Main_OnCommand(command_id, 0)
    else
      r.ShowConsoleMsg("trs_Set Startup Action: action not found: " .. command .. "\\n")
    end
  end
end
file:close()
r.PreventUIRefresh(-1)
r.Undo_EndBlock("trs_Set Startup Action", -1)
r.UpdateTimeline()
r.UpdateArrange()
]=]

  local file, err = io.open(generated_path, "w")
  if not file then
    status = "Cannot generate startup script: " .. tostring(err)
    return
  end
  file:write(generated_source)
  file:close()
  status = "Generated: trs_Set Startup Action.lua"
end

local last_cap = 0
local function frame()
  local cap = gfx.mouse_cap
  local clicked = (cap & 1 == 1) and (last_cap & 1 == 0)
  last_cap = cap
  local w, h = gfx.w, gfx.h
  local margin, gap = 18, 16
  local content_top, footer_h = 132, 78
  local col_w = math.max(120, (w - margin * 2 - gap) / 2)
  local left_x, right_x = margin, margin + col_w + gap
  local list_y = content_top
  local list_h = math.max(60, h - content_top - footer_h - 18)
  local footer_y = h - footer_h
  fill(0, 0, w, h, DARK)
  draw_text(18, 14, "Startup actions", WHITE)
  draw_text(18, 43, "Filter Action List", MUTED)
  fill(left_x, 64, col_w, 29, ROW)
  draw_text(26, 70, filter == "" and "Type to filter actions..." or filter, filter == "" and MUTED or WHITE)
  draw_text(left_x, 103, catalog_error or ("Available actions: " .. #action_catalog), catalog_error and {1, 0.55, 0.40} or MUTED)
  draw_text(right_x, 14, "Actions to run at startup", WHITE)
  draw_text(right_x, 43, "Saved actions: " .. #actions, MUTED)
  fill(left_x, list_y, col_w, list_h, ROW)
  fill(right_x, 64, col_w, list_h + 68, ROW)

  local found = visible_catalog()
  selected_action = math.max(1, math.min(selected_action, math.max(1, #found)))
  local row_h = 25
  local rows = math.max(1, math.floor((list_h - 10) / row_h))
  list_scroll = math.max(0, math.min(list_scroll, math.max(0, #found - rows)))
  for i = 1, rows do
    local idx = i + list_scroll
    local action = found[idx]
    if action then
      local y = list_y + 5 + (i - 1) * row_h
      if idx == selected_action then fill(left_x + 2, y, col_w - 4, row_h, HIGHLIGHT) end
      local label = action.name
      while #label > 1 and text_width(label) > col_w - 20 do label = label:sub(1, -2) end
      draw_text(left_x + 8, y + 4, label, WHITE)
      if clicked and gfx.mouse_x >= left_x and gfx.mouse_x <= left_x + col_w and gfx.mouse_y >= y and gfx.mouse_y < y + row_h then
        selected_action = idx
      end
    end
  end

  for i, action in ipairs(actions) do
    local y = 70 + (i - 1) * row_h
    if y + row_h > 64 + list_h + 58 then break end
    if i == selected_saved then fill(right_x + 2, y, col_w - 4, row_h, HIGHLIGHT) end
    local label = action.name
    while #label > 1 and text_width(label) > col_w - 20 do label = label:sub(1, -2) end
    draw_text(right_x + 8, y + 4, label, WHITE)
    if clicked and gfx.mouse_x >= right_x and gfx.mouse_x <= right_x + col_w and gfx.mouse_y >= y and gfx.mouse_y < y + row_h then
      selected_saved = i
    end
  end

  local button_w = math.max(75, (w - margin * 2 - 20) / 3)
  if button(margin, footer_y, button_w, 34, "Add selected", #found > 0) and clicked then
    local action = found[selected_action]
    if action then
      local duplicate = false
      for _, existing in ipairs(actions) do if existing.command == action.command then duplicate = true end end
      if not duplicate then actions[#actions + 1] = {command = action.command, name = action.name}; save_actions(); status = "Action added." end
    end
  end
  if button(margin + button_w + 10, footer_y, button_w, 34, "Remove selected", #actions > 0) and clicked then
    table.remove(actions, selected_saved)
    selected_saved = math.max(1, math.min(selected_saved, #actions))
    save_actions(); status = "Action removed."
  end
  if button(margin + (button_w + 10) * 2, footer_y, button_w, 34, "Generate startup script", #actions > 0) and clicked then generate_startup_script() end
  draw_text(margin, footer_y + 43, status ~= "" and status or "Settings: trs_Set Startup Action.ini", MUTED)

  local char = gfx.getchar()
  if char == 27 then return end
  if gfx.mouse_wheel ~= 0 then
    list_scroll = math.max(0, list_scroll - (gfx.mouse_wheel > 0 and 3 or -3))
    gfx.mouse_wheel = 0
  end
  if char == 22 then -- Ctrl+V
    if r.CF_GetClipboard then
      local clipboard = r.CF_GetClipboard()
      if clipboard and clipboard ~= "" then
        filter = filter .. clipboard:gsub("[\r\n]", " ")
        selected_action = 1
      end
    else
      status = "Clipboard paste requires the SWS extension."
    end
  elseif char >= 32 and char <= 126 then
    filter = filter .. string.char(char)
    selected_action = 1
  end
  if char == 8 then filter = filter:sub(1, -2); selected_action = 1 end
  if char == 13 and found[selected_action] then
    local action = found[selected_action]
    actions[#actions + 1] = {command = action.command, name = action.name}
    save_actions(); status = "Action added."
  end
  if char == -1 then return end
  return r.defer(frame)
end

gfx.init(WINDOW_TITLE, INITIAL_W, INITIAL_H, 0)
gfx.setfont(1, "Arial", 15)
r.defer(frame)