-- @description trs_Set_Startup_Action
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
