-- @description Playback Playlist: project region playlists (native GUI)
-- @author Taras Umanskiy
-- @version 1.33
-- @provides [main] .
-- @link http://vk.com/tarasmetal
-- @donation https://vk.com/Tarasmetal
-- @about Native REAPER gfx interface, no extensions required. Playlists are stored in PlaybackList beside the project file.
-- @changelog
--   v.1.33 + Индикатор входящих MIDI сообщений в верхней кнопке MIDI: зелёная вспышка при получении любого события.
--   v.1.32 + Плавное сглаживание углов кнопок и панелей с субпиксельным покрытием и кэшированием формы скруглений.
--   v.1.31 + Нативный GUI на gfx без библиотек: тёмная тема, панель регионов, прокрутка, перетаскивание, транспорт, MIDI Learn и сохранение окна.
--   v.1.30 + Управление с клавиатуры: вверх/вниз — выбор региона, Enter — Play/Stop, Ctrl — пауза/возобновление.
--   v.1.29 + Следующий и предыдущий регион только выделяются; Play запускает выбранный регион вручную.
--   v.1.28 + MIDI Learn для Play, Stop, Pause, следующего и предыдущего региона; сохранение назначений Note/CC.
--   v.1.27 + Переход запускается за 1/8 длительности региона, чтобы smooth seek успевал до конца.
--   v.1.26 + Переход подготавливается за одну восьмую ноту до конца региона.
--   v.1.25 + Чекбокс непрерывного воспроизведения перенесён вправо от кнопки >>>.
--   v.1.24 + Красная кнопка Stop «s» снова сразу справа от >> у играющего региона.
--   v.1.23 + Кнопка Stop «s» справа от длительности; под Total duration кнопки плеера <<<, Play, Pause, >>>.
--   v.1.22 + Красная кнопка Stop «s» показывается справа от >> у играющего региона.
--   v.1.21 + Длительность регионов отображается серым цветом справа от названия.
--   v.1.20 + Показаны длительности регионов и общая длительность выбранного плейлиста с учётом повторов.
--   v.1.19 + Подпись «Play consecutively» перенесена во всплывающую подсказку чекбокса.
--   v.1.18 + Смежные регионы играют непрерывно, повтор перехода выполняется на ходу.
--   v.1.17 + Исправлено подтверждение переходов между регионами, включая повторы и переходы назад.
--   v.1.16 + Переход к следующему региону, когда остаётся 1/4 длительности текущего.
--   v.1.15 + Переход к следующему региону, когда остаётся 1/8 длительности текущего.
--   v.1.14 + Убрана стрелка перед названием играющего региона.
--   v.1.13 + Жёлтая кнопка играющего региона показывает >>.
--   v.1.12 + Кнопка играющего региона подсвечивается жёлтым, символ на ней чёрный.
--   v.1.11 + Подсветка сохраняется при переходе между регионами без остановки воспроизведения.
--   v.1.10 + Название играющего региона в плейлисте подсвечивается жёлтым.
--   v.1.9 + Убраны видимые ID регионов из плейлиста и панели Project regions.
--   v.1.8 + Файлы playlist_<Name>.txt; безопасное переименование и миграция числовых файлов.
--   v.1.7 + Исправлено переключение на первый плейлист при переименовании выбранной вкладки.
--   v.1.6 + Поле Name уменьшено на треть; каждый плейлист хранится в отдельном файле, старый формат переносится автоматически.
--   v.1.5 + Кнопка Project regions открывает и закрывает боковое окно регионов слева от плейлиста.


local version = '1.33'

local r = reaper
local playlists = {}
local selected = 1
local playing = false
local playing_playlist
local paused = false
local single_region = false
local play_consecutively = false
local step = 0
local target_start, target_end, expected_end
local seek_requested_at, seek_from, seek_retried
local project = r.EnumProjects(-1, '')
local _, project_file = r.EnumProjects(-1, '')
local last_position
local storage_error
local show_regions = false
local next_playlist_id = 1
local keyboard_ctrl_was_down = false
local keyboard_owns_focus = false

local get_recent_midi = r.GetRecentInputEvent or r.MIDI_GetRecentInputEvent
local midi_section = 'trs_Playback_Playlist_MIDI'
local midi_actions = {
  { id = 'play', label = 'Play' },
  { id = 'stop', label = 'Stop' },
  { id = 'pause', label = 'Pause' },
  { id = 'next', label = 'Next track' },
  { id = 'previous', label = 'Previous track' },
}
local midi_map, midi_cc_high = {}, {}
local midi_learning
local midi_received_at
local last_midi_event = get_recent_midi and get_recent_midi(0) or 0
for _, action in ipairs(midi_actions) do
  local status, number = r.GetExtState(midi_section, action.id):match('^(%d+),(%d+)$')
  status, number = tonumber(status), tonumber(number)
  if status and number and number <= 127
      and ((status & 0xF0) == 0x90 or (status & 0xF0) == 0xB0)
      and status <= 255 then
    midi_map[action.id] = { status = status, number = number }
  end
end

local function storage_path()
  local _, filename = r.EnumProjects(-1, '')
  if not filename or filename == '' then return nil end
  local directory = filename:match('^(.*)[/\\][^/\\]+$')
  if not directory then return nil end
  local separator = r.GetOS():match('Win') and '\\' or '/'
  return directory .. separator .. 'PlaybackList', separator
end

local function encode(value)
  return (tostring(value):gsub('([^%w%-_%.])', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

local function decode(value)
  return (value:gsub('%%(%x%x)', function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function regions()
  local result = {}
  local _, markers, count = r.CountProjectMarkers(0)
  for i = 0, markers + count - 1 do
    local ok, is_region, start_pos, end_pos, name, id = r.EnumProjectMarkers3(0, i)
    if ok and is_region then
      result[#result + 1] = { id = id, start_pos = start_pos, end_pos = end_pos, name = name }
    end
  end
  table.sort(result, function(a, b) return a.start_pos < b.start_pos end)
  return result
end

local function find_region(id, list)
  for _, region in ipairs(list) do
    if region.id == id then return region end
  end
end

local function region_duration(region)
  return math.max(0, region.end_pos - region.start_pos)
end

local function format_duration(seconds)
  local total_minutes = math.floor(seconds / 60)
  local display_seconds = math.floor(seconds % 60 + 0.5)
  if display_seconds == 60 then
    total_minutes = total_minutes + 1
    display_seconds = 0
  end
  return string.format('%02d:%02d', total_minutes, display_seconds)
end

local function safe_name(name)
  local value = name:gsub('[<>:"/\\|%?%*%c]', '_'):gsub('[%. ]+$', '')
  if value == '' then return nil end
  return value
end

local function playlist_file(directory, separator, filename)
  return directory .. separator .. filename
end

local function filename_for(name)
  local safe = safe_name(name)
  return safe and ('playlist_' .. safe .. '.txt') or nil
end

local function filename_taken(filename, except)
  for _, item in ipairs(playlists) do
    if item ~= except and item.filename:lower() == filename:lower() then return true end
  end
  return false
end

local function save()
  local directory, separator = storage_path()
  if not directory then
    storage_error = 'Save the REAPER project before editing playlists.'
    return false
  end
  r.RecursiveCreateDirectory(directory, 0)
  for _, playlist in ipairs(playlists) do
    local path = playlist_file(directory, separator, playlist.filename)
    local file, err = io.open(path, 'wb')
    if not file then storage_error = err; return false end
    local ok, write_err = file:write('1\n', encode(playlist.name), '\n', table.concat(playlist.items, ','), '\n')
    local closed, close_err = file:close()
    if not ok or not closed then
      storage_error = write_err or close_err
      return false
    end
  end
  storage_error = nil
  return true
end

local function parse_items(ids)
  local items = {}
  for id in ids:gmatch('[^,]+') do
    local number = tonumber(id)
    if number then items[#items + 1] = number end
  end
  return items
end

local function load_legacy(data)
  local lines = {}
  for line in (data .. '\n'):gmatch('(.-)\n') do lines[#lines + 1] = line end
  if lines[1] ~= '1' then return end
  local count = tonumber(lines[2]) or 0
  for i = 1, count do
    local name, ids = (lines[i + 2] or ''):match('^(.-)\t(.*)$')
    if name then
      local title = decode(name)
      local filename = filename_for(title)
      if not filename or filename_taken(filename) then
        storage_error = 'Duplicate or invalid playlist name: ' .. title
        return false
      end
      playlists[#playlists + 1] = { id = next_playlist_id, filename = filename, name = title, items = parse_items(ids) }
      next_playlist_id = next_playlist_id + 1
    end
  end
  return true
end

local function load()
  playlists = {}
  next_playlist_id = 1
  storage_error = nil
  local directory, separator = storage_path()
  if not directory then return end
  local legacy_path = directory .. separator .. 'playlists.txt'
  local legacy = io.open(legacy_path, 'rb')
  if legacy then
    local index = 0
    while true do
      local filename = r.EnumerateFiles(directory, index)
      if not filename then break end
      if filename:match('^playlist_.+%.txt$') then legacy:close(); legacy = nil; break end
      index = index + 1
    end
  end
  if legacy then
    local data = legacy:read('*a')
    legacy:close()
    if not load_legacy(data) then
      storage_error = 'Invalid playlists.txt; migration skipped.'
      return
    end
    if save() then
      local archived, err = os.rename(legacy_path, directory .. separator .. 'playlists.txt.migrated')
      if not archived then storage_error = 'Cannot archive playlists.txt: ' .. tostring(err) end
    end
    return
  end
  local index = 0
  while true do
    local filename = r.EnumerateFiles(directory, index)
    if not filename then break end
    if filename:match('^playlist_.+%.txt$') then
      local file = io.open(directory .. separator .. filename, 'rb')
      if file then
        local version, name, ids = file:read('*l', '*l', '*l')
        file:close()
        if version == '1' and name and ids then
          playlists[#playlists + 1] = { id = next_playlist_id, filename = filename, name = decode(name), items = parse_items(ids) }
          next_playlist_id = next_playlist_id + 1
        end
      end
    end
    index = index + 1
  end
  table.sort(playlists, function(a, b) return a.filename:lower() < b.filename:lower() end)
  for _, playlist in ipairs(playlists) do
    if playlist.filename:match('^playlist_%d+%.txt$') then
      local filename = filename_for(playlist.name)
      if filename and not filename_taken(filename, playlist) then
        local old = playlist_file(directory, separator, playlist.filename)
        local new = playlist_file(directory, separator, filename)
        local existing = io.open(new, 'rb')
        if existing then existing:close() else
          local renamed = os.rename(old, new)
          if renamed then playlist.filename = filename end
        end
      end
    end
  end
end

local function stop_playlist(stop_transport)
  playing = false
  playing_playlist = nil
  paused = false
  single_region = false
  step = 0
  expected_end = nil
  seek_requested_at = nil
  seek_from = nil
  seek_retried = false
  last_position = nil
  if stop_transport then r.OnStopButton() end
end

local function seek_to_region_start()
  local transport_playing = r.GetPlayState() & 1 ~= 0
  seek_from = transport_playing and r.GetPlayPosition2() or nil
  seek_requested_at = r.time_precise()
  r.SetEditCurPos2(0, target_start, false, true)
  if not transport_playing then r.OnPlayButton() end
end

local function start_region(index, region, playlist, play_single)
  if not playlist.selection_pending then playlist.selected_step = index end
  step = index
  target_start, target_end = region.start_pos, region.end_pos
  last_position = nil
  seek_retried = false
  single_region = play_single
  playing_playlist = playlist
  playing = true
  paused = false
  seek_to_region_start()
end

local function find_playable_step(index, playlist)
  local list = regions()
  while playlist and index <= #playlist.items do
    local region = find_region(playlist.items[index], list)
    if region and region.end_pos > region.start_pos then
      return index, region
    end
    index = index + 1
  end
end

local function find_playable_step_back(index, playlist)
  local list = regions()
  while playlist and index >= 1 do
    local region = find_region(playlist.items[index], list)
    if region and region.end_pos > region.start_pos then
      return index, region
    end
    index = index - 1
  end
end

local function pause_playlist()
  if not playing or paused then return end
  paused = true
  r.OnPauseButton()
end

local function resume_playlist()
  if not playing or not paused then return end
  paused = false
  local position = r.GetPlayPosition2()
  local rate = r.Master_GetPlayRate(project)
  expected_end = r.time_precise() + math.max(0, target_end - position) / rate + 1
  last_position = position
  r.OnPlayButton()
end

local function play_step(index, playlist)
  local next_index, region = find_playable_step(index, playlist)
  if region then
    start_region(next_index, region, playlist, false)
    return
  end
  stop_playlist(true)
end

local function play_region(index, region, playlist)
  if not region or region.end_pos <= region.start_pos then return end
  playlist.selection_pending = nil
  start_region(index, region, playlist, not play_consecutively)
end

local function play_or_resume(playlist)
  if playlist and playlist.selection_pending then
    local index, region = find_playable_step(playlist.selected_step or 1, playlist)
    if region then play_region(index, region, playlist) end
    return
  end
  if playing and paused then
    resume_playlist()
    return
  end
  if playing then return end
  play_step(playlist and playlist.selected_step or 1, playlist)
  if playing then single_region = not play_consecutively end
end

local function skip_previous(playlist)
  local current = playlist.selected_step or (playing and playing_playlist == playlist and step) or 1
  local index, region = find_playable_step_back(current - 1, playlist)
  if region then
    playlist.selected_step, playlist.selection_pending = index, true
  end
end

local function skip_next(playlist)
  local current = playlist.selected_step or (playing and playing_playlist == playlist and step) or 1
  local index, region = find_playable_step(current + 1, playlist)
  if region then
    playlist.selected_step, playlist.selection_pending = index, true
  end
end

local function run_midi_action(action)
  if action == 'stop' then stop_playlist(true); return end
  if action == 'pause' then pause_playlist(); return end
  local playlist = playing_playlist or playlists[selected]
  if not playlist then return end
  if action == 'play' then play_or_resume(playlist)
  elseif action == 'next' then skip_next(playlist)
  elseif action == 'previous' then skip_previous(playlist) end
end

local function poll_midi()
  if not get_recent_midi then return end
  local newest = get_recent_midi(0)
  if not newest or newest == last_midi_event then return end
  if newest == 0 then last_midi_event = 0; midi_cc_high = {}; return end
  midi_received_at = r.time_precise()
  local events = {}
  -- The API exposes newest events first. Find the previous event by its ID,
  -- rather than subtracting IDs, so counter wrap/reset also works.
  for i = 0, 255 do
    local count, a, b, c = get_recent_midi(i)
    if not count or count == 0 or count == last_midi_event then break end
    local message = type(c) == 'string' and c
      or type(a) == 'string' and a or type(b) == 'string' and b
    if message and #message >= 3 then events[#events + 1] = message end
  end
  last_midi_event = newest
  for i = #events, 1, -1 do
    local status, number, value = events[i]:byte(1, 3)
    local kind = status & 0xF0
    local is_note = kind == 0x90 and value > 0
    local is_cc = kind == 0xB0
    if is_note or is_cc then
      local key = status * 128 + number
      local trigger = is_note or (value >= 64 and not midi_cc_high[key])
      if is_cc then midi_cc_high[key] = value >= 64 end
      if midi_learning then
        -- Do not learn a button release, or execute the learned command.
        if is_note or value >= 64 then
          local action = midi_learning
          midi_map[action] = { status = status, number = number }
          r.SetExtState(midi_section, action, status .. ',' .. number, true)
          midi_learning = nil
        end
      elseif trigger then
        for _, action in ipairs(midi_actions) do
          local map = midi_map[action.id]
          if map and map.status == status and map.number == number then
            run_midi_action(action.id)
          end
        end
      end
    end
  end
end

local function move_item(items, from, to)
  if from == to then return end
  local item = table.remove(items, from)
  table.insert(items, to, item)
  for _, playlist in ipairs(playlists) do
    if playlist.items == items and playlist.selected_step then
      local index = playlist.selected_step
      if index == from then index = to
      elseif from < index and to >= index then index = index - 1
      elseif from > index and to <= index then index = index + 1 end
      playlist.selected_step = index
    end
  end
  stop_playlist(false)
  save()
end

-- All drawing and input use REAPER's built-in gfx API.
local ui_section = 'trs_Playback_Playlist_GUI'
local ui = {
  scroll = {}, scale = 1, mouse_x = 0, mouse_y = 0, previous_cap = 0,
  widgets = {}, show_midi = false, key_down = {}, follow_selection = true,
}
local colors = {
  background = 0x13161D, panel = 0x1B202A, raised = 0x252C39,
  hover = 0x303A4B, border = 0x343D4F, text = 0xE9EDF5,
  muted = 0x929EB3, faint = 0x66738A, accent = 0xEEC46A,
  accent_dark = 0x342F25, blue = 0x8CADF7, selected = 0x28374E,
  red = 0xEF7E87, red_dark = 0x3A252E, green = 0x8ED6B3,
}

local function clamp(value, low, high)
  return math.max(low, math.min(value, high))
end

local function set_color(color, alpha)
  gfx.set(((color >> 16) & 255) / 255, ((color >> 8) & 255) / 255,
    (color & 255) / 255, alpha or 1)
end

local function rect(x, y, w, h, color)
  if w <= 0 or h <= 0 then return end
  set_color(color)
  local s = ui.scale
  gfx.rect(x * s, y * s, w * s, h * s, 1)
end

local corner_cache = {}

local function corner_rows(radius)
  if corner_cache[radius] then return corner_cache[radius] end
  local rows = {}
  for y = 0, radius - 1 do
    local row = { inset = radius, edge = {} }
    for x = 0, radius - 1 do
      local coverage = 0
      -- Integrate horizontal pixel coverage over eight vertical subpixels.
      for sample = 0, 7 do
        local dy = radius - (y + (sample + 0.5) / 8)
        local boundary = radius - math.sqrt(math.max(0, radius * radius - dy * dy))
        coverage = coverage + clamp(x + 1 - boundary, 0, 1) / 8
      end
      if coverage >= 1 then row.inset = x; break end
      if coverage > 0 then row.edge[#row.edge + 1] = { x = x, alpha = coverage } end
    end
    rows[y + 1] = row
  end
  corner_cache[radius] = rows
  return rows
end

local function card(x, y, w, h, color, radius)
  if w <= 0 or h <= 0 then return end
  local s = ui.scale
  local left, top = math.floor(x * s + 0.5), math.floor(y * s + 0.5)
  local width = math.floor((x + w) * s + 0.5) - left
  local height = math.floor((y + h) * s + 0.5) - top
  if width <= 0 or height <= 0 then return end
  local rad = math.max(0, math.min(math.floor((radius or 7) * s + 0.5), width // 2, height // 2))
  set_color(color)
  if rad == 0 then gfx.rect(left, top, width, height, 1); return end
  if height > rad * 2 then gfx.rect(left, top + rad, width, height - rad * 2, 1) end
  for index, row in ipairs(corner_rows(rad)) do
    local upper, lower = top + index - 1, top + height - index
    set_color(color)
    if width > row.inset * 2 then
      gfx.rect(left + row.inset, upper, width - row.inset * 2, 1, 1)
      gfx.rect(left + row.inset, lower, width - row.inset * 2, 1, 1)
    end
    for _, pixel in ipairs(row.edge) do
      set_color(color, pixel.alpha)
      local lx, rx = left + pixel.x, left + width - pixel.x - 1
      gfx.rect(lx, upper, 1, 1, 1)
      gfx.rect(rx, upper, 1, 1, 1)
      gfx.rect(lx, lower, 1, 1, 1)
      gfx.rect(rx, lower, 1, 1, 1)
    end
  end
  set_color(color)
end

local function font(index)
  gfx.setfont(index or 1)
end

local function fit_label(value, width)
  local text = tostring(value):gsub('[\r\n\t]', ' ')
  if width <= 0 then return '' end
  if gfx.measurestr(text) / ui.scale <= width then return text end
  if gfx.measurestr('...') / ui.scale > width then return '' end
  while #text > 0 and gfx.measurestr(text .. '...') / ui.scale > width do
    -- Remove one whole UTF-8 character, including malformed imported names.
    local index = #text
    while index > 1 and text:byte(index) >= 128 and text:byte(index) < 192 do
      index = index - 1
    end
    text = text:sub(1, index - 1)
  end
  return text .. '...'
end

local function text(value, x, y, w, h, color, index, align)
  font(index)
  value = fit_label(value, w)
  set_color(color or colors.text)
  local tw, th = gfx.measurestr(value)
  local dx = align == 'right' and w - tw / ui.scale
    or align == 'center' and (w - tw / ui.scale) / 2 or 0
  gfx.x, gfx.y = (x + dx) * ui.scale, (y + (h - th / ui.scale) / 2) * ui.scale
  gfx.drawstr(value)
end

local function inside(x, y, w, h)
  return ui.mouse_x >= x and ui.mouse_x < x + w
    and ui.mouse_y >= y and ui.mouse_y < y + h
end

local function widget(id, x, y, w, h, callback, tip, kind, data)
  local item = { id = id, x = x, y = y, w = w, h = h, callback = callback,
    kind = kind, data = data }
  ui.widgets[#ui.widgets + 1] = item
  local hovered = inside(x, y, w, h)
  if hovered and tip then ui.tip = tip end
  return hovered
end

local function icon(kind, x, y, color)
  local s = ui.scale
  set_color(color)
  if kind == 'play' then
    gfx.triangle((x - 4) * s, (y - 6) * s, (x - 4) * s, (y + 6) * s, (x + 6) * s, y * s)
  elseif kind == 'pause' then
    rect(x - 5, y - 6, 3, 12, color); rect(x + 2, y - 6, 3, 12, color)
  elseif kind == 'stop' then
    rect(x - 5, y - 5, 10, 10, color)
  elseif kind == 'next' or kind == 'previous' then
    local direction = kind == 'next' and 1 or -1
    gfx.triangle((x - 5 * direction) * s, (y - 5) * s,
      (x - 5 * direction) * s, (y + 5) * s, (x + 3 * direction) * s, y * s)
    rect(x + (direction == 1 and 4 or -6), y - 5, 2, 10, color)
  end
end

local function button(id, label, x, y, w, h, callback, options)
  local opts = options or {}
  local hovered = false
  if not opts.disabled then
    hovered = widget(id, x, y, w, h, callback, opts.tip)
  end
  local bg = opts.active and colors.accent_dark or colors.raised
  if opts.primary then bg = hovered and 0xF8D78C or colors.accent
  elseif hovered then bg = colors.hover end
  if opts.danger and hovered then bg = colors.red_dark end
  if ui.active and ui.active.id == id and ui.left_down then bg = colors.selected end
  card(x, y, w, h, bg, 5)
  local fg = opts.disabled and colors.faint or opts.primary and colors.background
    or opts.danger and colors.red or opts.active and colors.accent or colors.text
  if opts.icon then
    icon(opts.icon, x + (label == '' and w / 2 or 18), y + h / 2, fg)
    if label ~= '' then text(label, x + 33, y, w - 39, h, fg, 1) end
  else
    text(label, x + 7, y, w - 14, h, fg, 1, 'center')
  end
end

local function reset_input()
  ui.active, ui.drag, ui.bar_drag = nil, nil, nil
  ui.previous_cap = gfx.mouse_cap
  keyboard_owns_focus = false
  keyboard_ctrl_was_down = false
  ui.key_down = {}
end

local function rename_playlist(playlist)
  if not playlist or not storage_path() then return end
  local ok, value = r.GetUserInputs('Rename playlist', 1, 'Name:,extrawidth=180', playlist.name)
  reset_input()
  if not ok or value == playlist.name then return end
  local filename = filename_for(value)
  if not filename or filename_taken(filename, playlist) then
    storage_error = 'Invalid or duplicate playlist name.'
    return
  end
  if filename ~= playlist.filename then
    local directory, separator = storage_path()
    local new_path = playlist_file(directory, separator, filename)
    if filename:lower() ~= playlist.filename:lower() then
      local existing = io.open(new_path, 'rb')
      if existing then
        existing:close()
        storage_error = 'Playlist file already exists: ' .. filename
        return
      end
    end
    local renamed, err = os.rename(playlist_file(directory, separator, playlist.filename), new_path)
    if not renamed then storage_error = tostring(err); return end
    playlist.filename = filename
  end
  playlist.name = value
  save()
end

local function new_playlist()
  local directory, separator = storage_path()
  if not directory then return end
  local name, filename
  repeat
    name = 'Playlist ' .. next_playlist_id
    filename = filename_for(name)
    next_playlist_id = next_playlist_id + 1
    local file = io.open(playlist_file(directory, separator, filename), 'rb')
    if file then file:close()
    elseif not filename_taken(filename) then break end
  until false
  playlists[#playlists + 1] = { id = next_playlist_id - 1, filename = filename, name = name, items = {} }
  selected = #playlists
  ui.follow_selection = true
  stop_playlist(false)
  if save() then rename_playlist(playlists[selected]) end
end

local function remove_entry(playlist, index)
  if not playlist or not playlist.items[index] then return end
  table.remove(playlist.items, index)
  local current = playlist.selected_step or 1
  if index < current then current = current - 1 end
  playlist.selected_step = math.max(1, math.min(current, #playlist.items))
  stop_playlist(false)
  save()
end

local function playlist_menu(playlist)
  gfx.x, gfx.y = ui.mouse_x * ui.scale, ui.mouse_y * ui.scale
  local choice = gfx.showmenu('Rename playlist|Clear entries||Delete playlist')
  reset_input()
  if choice == 1 then rename_playlist(playlist)
  elseif choice == 2 then
    if playing_playlist == playlist then stop_playlist(true) end
    playlist.items = {}
    playlist.selected_step, playlist.selection_pending = nil, nil
    save()
  elseif choice == 3 then
    local directory, separator = storage_path()
    if not directory then return end
    local removed, err = os.remove(playlist_file(directory, separator, playlist.filename))
    if not removed then storage_error = 'Cannot delete playlist file: ' .. tostring(err); return end
    stop_playlist(false)
    table.remove(playlists, selected)
    selected = math.max(1, selected - 1)
    storage_error = nil
  end
end

local function choose_playlist()
  local entries = {}
  for index, playlist in ipairs(playlists) do
    -- gfx.showmenu uses these characters as markup.
    local label = playlist.name:gsub('[|<>#!\r\n]', ' ')
    entries[index] = (index == selected and '!' or '') .. label
  end
  gfx.x, gfx.y = 18 * ui.scale, 108 * ui.scale
  local choice = gfx.showmenu(table.concat(entries, '|'))
  reset_input()
  if choice > 0 and playlists[choice] then selected = choice; ui.follow_selection = true end
end

local function scroll_area(id, x, y, w, h, count, row_height)
  local rows = math.max(1, math.floor(h / row_height))
  local max_scroll = math.max(0, count - rows)
  local offset = clamp(ui.scroll[id] or 0, 0, max_scroll)
  if inside(x, y, w, h) and ui.wheel ~= 0 then
    local amount = math.max(1, math.floor(math.abs(ui.wheel) * 3 + 0.5))
    offset = clamp(offset - (ui.wheel > 0 and amount or -amount), 0, max_scroll)
  end
  ui.scroll[id] = offset
  widget('area_' .. id, x, y, w, h, nil, nil, 'area', id)
  if max_scroll > 0 then
    local track_x, track_h = x + w - 8, rows * row_height
    local thumb_h = math.max(25, track_h * rows / count)
    local travel = track_h - thumb_h
    local thumb_y = y + travel * offset / max_scroll
    rect(track_x, y, 4, track_h, colors.raised)
    card(track_x, thumb_y, 4, thumb_h, colors.faint, 2)
    widget('scroll_' .. id, track_x - 4, y, 12, track_h, nil, 'Drag to scroll', 'scroll',
      { id = id, top = y, travel = travel, maximum = max_scroll, thumb_y = thumb_y, thumb_h = thumb_h })
  end
  return offset, rows
end

local function draw_midi_settings(x, y, w, h)
  card(x, y, w, h, colors.panel)
  text('MIDI CONTROL', x + 16, y + 10, w - 32, 25, colors.blue, 2)
  if not get_recent_midi then
    text('MIDI Learn requires REAPER 7.03 or newer.', x + 16, y + 45, w - 32, 30, colors.muted)
    return
  end
  text('Enable control messages in Preferences > MIDI Devices.', x + 16, y + 38, w - 32, 25, colors.muted, 3)
  local offset, rows = scroll_area('midi', x + 12, y + 74, w - 24, math.max(34, h - 86), #midi_actions, 40)
  for index = offset + 1, math.min(#midi_actions, offset + rows) do
    local action = midi_actions[index]
    local row_y = y + 74 + (index - offset - 1) * 40
    local learning = midi_learning == action.id
    local map = midi_map[action.id]
    local assignment = map and string.format('Ch %d / %s %d', (map.status & 0x0F) + 1,
      (map.status & 0xF0) == 0x90 and 'Note' or 'CC', map.number) or 'Not assigned'
    text(action.label, x + 16, row_y, 94, 32, colors.text)
    text(learning and 'Waiting for MIDI...' or assignment, x + 116, row_y, w - 250, 32,
      learning and colors.accent or colors.muted, 3)
    button('learn_' .. action.id, learning and 'Cancel' or 'Learn', x + w - 126, row_y, 72, 30,
      function()
        midi_learning = not learning and action.id or nil
        last_midi_event = get_recent_midi(0) or 0
      end, { active = learning })
    button('unlearn_' .. action.id, 'x', x + w - 48, row_y, 28, 30, function()
      midi_map[action.id] = nil
      if midi_learning == action.id then midi_learning = nil end
      r.DeleteExtState(midi_section, action.id, true)
    end, { danger = true, tip = 'Remove MIDI assignment' })
  end
end

local function draw_regions(list, playlist, x, y, w, h)
  card(x, y, w, h, colors.panel)
  text('PROJECT REGIONS', x + 14, y + 10, w - 80, 26, colors.muted, 2)
  text(tostring(#list), x + w - 60, y + 10, 40, 26, colors.faint, 3, 'right')
  button('add_all', '+ Add all regions', x + 12, y + 45, w - 24, 30, function()
    for _, region in ipairs(list) do playlist.items[#playlist.items + 1] = region.id end
    save()
  end, { disabled = not playlist or #list == 0, tip = 'Append all regions; duplicates are allowed' })
  local offset, rows = scroll_area('regions', x + 10, y + 88, w - 20, math.max(40, h - 100), #list, 42)
  if #list == 0 then
    text('No regions in this project', x + 16, y + 95, w - 32, 40, colors.faint, 3, 'center')
  end
  for index = offset + 1, math.min(#list, offset + rows) do
    local region = list[index]
    local row_y = y + 88 + (index - offset - 1) * 42
    local label = region.name ~= '' and region.name or 'Untitled'
    local hovered = inside(x + 10, row_y, w - 26, 38)
    if hovered then card(x + 8, row_y, w - 22, 38, colors.raised, 4) end
    text(label, x + 16, row_y + 1, w - 66, 20, colors.text)
    text(format_duration(region_duration(region)), x + 16, row_y + 19, w - 66, 16, colors.faint, 3)
    button('add_region_' .. index, '+', x + w - 48, row_y + 4, 28, 28, function()
      playlist.items[#playlist.items + 1] = region.id
      save()
    end, { disabled = not playlist, tip = 'Add ' .. label .. ' to playlist' })
  end
end

local function draw_entries(list, playlist, x, y, w, h)
  card(x, y, w, h, colors.panel)
  text('PLAYLIST ENTRIES', x + 16, y + 10, w - 145, 28, colors.muted, 2)
  text(playlist and #playlist.items .. ' entries' or '', x + w - 122, y + 10, 104, 28, colors.faint, 3, 'right')
  if not playlist then
    text('Create your first playlist', x + 20, y + h / 2 - 25, w - 40, 30, colors.text, 4, 'center')
    text('Use + New, then add project regions.', x + 20, y + h / 2 + 8, w - 40, 24, colors.muted, 1, 'center')
    return
  end
  local by_id = {}
  for _, region in ipairs(list) do by_id[region.id] = region end
  local list_x, list_y, list_w, list_h = x + 10, y + 48, w - 20, math.max(46, h - 60)
  local row_h = 46
  local rows = math.max(1, math.floor(list_h / row_h))
  local scroll_id = 'playlist_' .. playlist.id
  local selected_step = playlist.selected_step or 1
  if ui.follow_selection or ui.last_playlist ~= playlist.id or ui.last_selection ~= selected_step then
    local offset = ui.scroll[scroll_id] or 0
    if selected_step <= offset then offset = selected_step - 1
    elseif selected_step > offset + rows then offset = selected_step - rows end
    ui.scroll[scroll_id] = math.max(0, offset)
    ui.follow_selection = false
  end
  ui.last_playlist, ui.last_selection = playlist.id, selected_step
  local offset
  offset, rows = scroll_area(scroll_id, list_x, list_y, list_w, list_h, #playlist.items, row_h)
  ui.entry_area = { x = list_x, y = list_y, w = list_w - 12, h = rows * row_h,
    row_h = row_h, offset = offset, rows = rows, count = #playlist.items, id = scroll_id, playlist = playlist }
  if #playlist.items == 0 then
    text('Your playlist is empty', x + 20, y + h / 2 - 20, w - 40, 28, colors.text, 4, 'center')
    text('Open Regions to add entries. Repeats are welcome.', x + 20, y + h / 2 + 12, w - 40, 24, colors.muted, 3, 'center')
  end
  for index = offset + 1, math.min(#playlist.items, offset + rows) do
    local region = by_id[playlist.items[index]]
    local label = region and (region.name ~= '' and region.name or 'Untitled')
      or ('Missing region ' .. playlist.items[index])
    local row_y, row_w = list_y + (index - offset - 1) * row_h, list_w - 14
    local active = playing and playing_playlist == playlist and step == index
    local chosen = selected_step == index
    local hovered = inside(list_x, row_y, row_w, 42)
    card(list_x, row_y, row_w, 42, active and colors.accent_dark
      or chosen and colors.selected or hovered and colors.raised or colors.panel, 5)
    if active or chosen then rect(list_x, row_y + 9, 3, 24, active and colors.accent or colors.blue) end
    widget('entry_' .. playlist.id .. '_' .. index, list_x, row_y, row_w, 42, function()
      playlist.selected_step, playlist.selection_pending = index, true
    end, label .. ' / Drag to reorder', 'entry', { playlist = playlist, index = index, region = region })
    text(string.format('%02d', index), list_x + 10, row_y, 25, 42, active and colors.accent or colors.faint, 3)
    button('entry_play_' .. index, '', list_x + 39, row_y + 6, 30, 30,
      function() play_region(index, region, playlist) end,
      { icon = 'play', active = active, disabled = not region, tip = 'Play this region' })
    local name_x = list_x + 80
    if active then
      button('entry_stop_' .. index, '', list_x + 74, row_y + 6, 30, 30,
        function() stop_playlist(true) end, { icon = 'stop', danger = true, tip = 'Stop' })
      name_x = list_x + 114
    end
    text(label, name_x, row_y, list_x + row_w - name_x - 100, 42,
      active and colors.accent or not region and colors.red or colors.text)
    text(region and format_duration(region_duration(region)) or '--:--',
      list_x + row_w - 95, row_y, 52, 42, colors.muted, 3, 'right')
    button('remove_entry_' .. index, 'x', list_x + row_w - 34, row_y + 8, 26, 26,
      function() remove_entry(playlist, index) end, { danger = true, tip = 'Remove from playlist' })
  end
end

local function draw_transport(list, playlist, x, y, w)
  card(x, y, w, 108, colors.panel)
  local total = 0
  local by_id = {}
  for _, region in ipairs(list) do by_id[region.id] = region end
  if playlist then
    for _, id in ipairs(playlist.items) do
      if by_id[id] then total = total + region_duration(by_id[id]) end
    end
  end
  local status = paused and 'PAUSED' or playing and 'PLAYING' or 'READY'
  local current = playing and playing_playlist and by_id[playing_playlist.items[step]]
  local title = current and (current.name ~= '' and current.name or 'Untitled') or 'Playback Playlist'
  text(status, x + 16, y + 8, 72, 26, playing and colors.accent or colors.green, 2)
  text(title, x + 92, y + 8, w - 245, 26, colors.text)
  text('TOTAL  ' .. format_duration(total), x + w - 142, y + 8, 126, 26, colors.muted, 3, 'right')
  local elapsed = playing and clamp(r.GetPlayPosition2() - target_start, 0, target_end - target_start) or 0
  local duration = playing and target_end - target_start or 0
  rect(x + 16, y + 39, w - 32, 3, colors.raised)
  if duration > 0 then rect(x + 16, y + 39, (w - 32) * elapsed / duration, 3, colors.accent) end
  button('previous', '', x + 16, y + 54, 36, 36, function() skip_previous(playlist) end,
    { icon = 'previous', disabled = not playlist, tip = 'Select previous region / Up' })
  button('play', paused and 'Resume' or 'Play', x + 60, y + 54, 92, 36,
    function() play_or_resume(playlist) end, { icon = 'play', primary = true,
      disabled = not playlist or #playlist.items == 0 or (playing and not paused and not playlist.selection_pending),
      tip = 'Play selected region / Enter' })
  button('pause', '', x + 160, y + 54, 36, 36, function() pause_playlist() end,
    { icon = 'pause', active = paused, disabled = not playing or paused, tip = 'Pause / hold Ctrl' })
  button('stop', '', x + 204, y + 54, 36, 36, function() stop_playlist(true) end,
    { icon = 'stop', danger = true, tip = 'Stop / Enter' })
  button('next', '', x + 248, y + 54, 36, 36, function() skip_next(playlist) end,
    { icon = 'next', disabled = not playlist, tip = 'Select next region / Down' })
  button('consecutive', play_consecutively and 'AUTO ON' or 'AUTO OFF', x + 300, y + 54, 102, 36, function()
    play_consecutively = not play_consecutively
    if playing then single_region = not play_consecutively end
  end, { active = play_consecutively, tip = 'Play consecutively through the playlist' })
  if w > 600 then
    text(format_duration(elapsed) .. ' / ' .. format_duration(duration), x + w - 166, y + 54,
      150, 36, colors.muted, 3, 'right')
  end
end

local function draw(list)
  ui.widgets, ui.tip, ui.entry_area = {}, nil, nil
  local w, h = gfx.w / ui.scale, gfx.h / ui.scale
  rect(0, 0, w, h, colors.background)
  text('PLAYBACK', 18, 12, 140, 30, colors.text, 4)
  text('PLAYLIST', 159, 13, 120, 30, colors.accent, 2)
  text('v' .. version, 270, 13, 55, 30, colors.faint, 3)
  button('regions', 'Regions', w - 206, 14, 88, 30, function()
    show_regions = not show_regions
    ui.show_midi = false
  end, { active = show_regions, tip = 'Show or hide project regions' })
  button('midi', 'MIDI', w - 108, 14, 90, 30, function()
    ui.show_midi = not ui.show_midi
  end, { active = ui.show_midi or midi_learning ~= nil,
    tip = get_recent_midi and 'MIDI Learn settings / Green light: incoming MIDI messages'
      or 'MIDI input monitoring requires REAPER 7.03 or newer.' })
  local midi_active = midi_received_at and r.time_precise() - midi_received_at < 0.20
  card(w - 96, 25, 8, 8, midi_active and colors.green or colors.border, 4)
  local playlist = playlists[selected]
  local saved = storage_path() ~= nil
  button('choose_playlist', playlist and playlist.name .. '  /' or 'Select playlist', 18, 62, w - 252, 36,
    choose_playlist, { disabled = #playlists == 0, tip = 'Choose playlist' })
  button('new', '+ New', w - 224, 62, 80, 36, new_playlist, { disabled = not saved })
  button('rename', 'Rename', w - 136, 62, 80, 36, function() rename_playlist(playlist) end,
    { disabled = not playlist or not saved })
  button('playlist_menu', '...', w - 48, 62, 30, 36, function() playlist_menu(playlist) end,
    { disabled = not playlist or not saved, tip = 'Clear or delete playlist' })
  local content_y, content_h = 112, math.max(160, h - 260)
  if storage_error then
    card(18, content_y, w - 36, 30, colors.red_dark, 4)
    text(storage_error, 28, content_y, w - 56, 30, colors.red, 3)
    widget('storage_error', 18, content_y, w - 36, 30, nil, storage_error)
    content_y, content_h = content_y + 38, content_h - 38
  end
  if not saved then
    card(18, content_y, w - 36, content_h, colors.panel)
    text('Save the REAPER project first', 40, content_y + content_h / 2 - 28, w - 80, 32, colors.text, 4, 'center')
    text('Playlists are stored in PlaybackList beside your project.', 40,
      content_y + content_h / 2 + 10, w - 80, 26, colors.muted, 1, 'center')
  elseif ui.show_midi then
    draw_midi_settings(18, content_y, w - 36, content_h)
  elseif show_regions and w < 790 then
    draw_regions(list, playlist, 18, content_y, w - 36, content_h)
  else
    local main_x = 18
    if show_regions then
      draw_regions(list, playlist, 18, content_y, 252, content_h)
      main_x = 282
    end
    draw_entries(list, playlist, main_x, content_y, w - main_x - 18, content_h)
  end
  draw_transport(list, playlist, 18, h - 134, w - 36)
  text('Up / Down  Select     Enter  Play / Stop     Hold Ctrl  Pause', 20, h - 23,
    w - 40, 20, colors.faint, 3)
end

local function handle_keyboard(keys, focused)
  if not focused then
    keyboard_owns_focus, keyboard_ctrl_was_down = false, false
    ui.key_down = {}
    return
  end
  local ctrl = gfx.mouse_cap & 4 ~= 0
  if not keyboard_owns_focus then
    keyboard_owns_focus, keyboard_ctrl_was_down = true, ctrl
    for _, key in ipairs({ 13, 30064, 1685026670, 26162 }) do
      ui.key_down[key] = gfx.getchar(key) > 0
    end
    return
  end
  for key in pairs(ui.key_down) do
    if gfx.getchar(key) <= 0 then ui.key_down[key] = nil end
  end
  local playlist = playlists[selected]
  for _, key in ipairs(keys) do
    if playlist and not ui.key_down[key] then
      if key == 30064 then skip_previous(playlist)
      elseif key == 1685026670 then skip_next(playlist)
      elseif key == 13 then
        if playing then stop_playlist(true) else play_or_resume(playlist) end
      elseif key == 26162 then rename_playlist(playlist) end -- F2
      ui.key_down[key] = true
    end
  end
  if ctrl and not keyboard_ctrl_was_down and playing and not paused then pause_playlist()
  elseif not ctrl and keyboard_ctrl_was_down and playing and paused then resume_playlist() end
  keyboard_ctrl_was_down = ctrl
end

local function hit_widget()
  for index = #ui.widgets, 1, -1 do
    local item = ui.widgets[index]
    if inside(item.x, item.y, item.w, item.h) then return item end
  end
end

local function handle_mouse(focused)
  local cap = gfx.mouse_cap
  local down, was_down = cap & 1 ~= 0, ui.previous_cap & 1 ~= 0
  local item = hit_widget()
  if not focused and not down then reset_input(); return end
  if down and not was_down then
    ui.active = item
    ui.press_x, ui.press_y = ui.mouse_x, ui.mouse_y
    if item and item.kind == 'scroll' then
      local data = item.data
      ui.bar_drag = data
      ui.bar_grab = ui.mouse_y >= data.thumb_y and ui.mouse_y <= data.thumb_y + data.thumb_h
        and ui.mouse_y - data.thumb_y or data.thumb_h / 2
    end
  end
  if down and ui.bar_drag then
    local data = ui.bar_drag
    ui.scroll[data.id] = math.floor(clamp((ui.mouse_y - data.top - ui.bar_grab)
      / math.max(1, data.travel), 0, 1) * data.maximum + 0.5)
  elseif down and ui.active and ui.active.kind == 'entry' then
    if not ui.drag and math.abs(ui.mouse_x - ui.press_x) + math.abs(ui.mouse_y - ui.press_y) > 6 then
      ui.drag = ui.active.data
      ui.drag_tick = r.time_precise()
    end
    local area = ui.entry_area
    if ui.drag and area and ui.drag.playlist == area.playlist then
      local now = r.time_precise()
      if now - ui.drag_tick > 0.10 and ui.mouse_x >= area.x and ui.mouse_x < area.x + area.w then
        local direction = ui.mouse_y < area.y + 18 and -1 or ui.mouse_y > area.y + area.h - 18 and 1 or 0
        ui.scroll[area.id] = clamp((ui.scroll[area.id] or 0) + direction, 0, math.max(0, area.count - area.rows))
        ui.drag_tick = now
      end
      if inside(area.x, area.y, area.w, area.h) then
        local target = clamp(area.offset + math.floor((ui.mouse_y - area.y) / area.row_h) + 1, 1, area.count)
        rect(area.x + 4, area.y + (target - area.offset - 1) * area.row_h,
          area.w - 8, 2, colors.accent)
      end
    end
  end
  if not down and was_down then
    local active, drag, area = ui.active, ui.drag, ui.entry_area
    ui.active, ui.drag, ui.bar_drag = nil, nil, nil
    if drag and area and drag.playlist == area.playlist and inside(area.x, area.y, area.w, area.h) then
      local target = clamp(area.offset + math.floor((ui.mouse_y - area.y) / area.row_h) + 1, 1, area.count)
      move_item(drag.playlist.items, drag.index, target)
    elseif not drag and active and item and active.id == item.id and item.callback then
      item.callback()
    end
  end
  if cap & 2 ~= 0 and ui.previous_cap & 2 == 0 and item and item.kind == 'entry' then
    local entry = item.data
    entry.playlist.selected_step, entry.playlist.selection_pending = entry.index, true
    gfx.x, gfx.y = ui.mouse_x * ui.scale, ui.mouse_y * ui.scale
    local choice = gfx.showmenu('Play region|Move up|Move down||Remove from playlist')
    reset_input()
    if choice == 1 then play_region(entry.index, entry.region, entry.playlist)
    elseif choice == 2 and entry.index > 1 then move_item(entry.playlist.items, entry.index, entry.index - 1)
    elseif choice == 3 and entry.index < #entry.playlist.items then move_item(entry.playlist.items, entry.index, entry.index + 1)
    elseif choice == 4 then remove_entry(entry.playlist, entry.index) end
  end
  ui.previous_cap = cap
end

local function draw_tooltip()
  if ui.tip ~= ui.last_tip then ui.last_tip, ui.tip_since = ui.tip, r.time_precise() end
  if not ui.tip or ui.left_down or r.time_precise() - (ui.tip_since or 0) < 0.65 then return end
  local w, h = gfx.w / ui.scale, gfx.h / ui.scale
  font(3)
  local value = fit_label(ui.tip, w - 40)
  local width = gfx.measurestr(value) / ui.scale + 20
  local x = clamp(ui.mouse_x + 12, 6, w - width - 6)
  local y = clamp(ui.mouse_y + 22, 6, h - 34)
  card(x, y, width, 26, colors.border, 4)
  text(value, x + 10, y, width - 20, 26, colors.text, 3)
end

local function initialize_window()
  local saved = r.GetExtState(ui_section, 'window')
  local dock, x, y, w, h = saved:match('^(%-?%d+),(%-?%d+),(%-?%d+),(%d+),(%d+)$')
  dock, x, y = tonumber(dock) or 0, tonumber(x), tonumber(y)
  w, h = clamp(tonumber(w) or 940, 560, 2400), clamp(tonumber(h) or 660, 400, 1800)
  show_regions = r.GetExtState(ui_section, 'regions') ~= '0'
  gfx.ext_retina = 1
  if x and y then gfx.init('Playback Playlist ' .. version, w, h, dock, x, y)
  else gfx.init('Playback Playlist ' .. version, w, h, dock) end
  r.atexit(function()
    local state, wx, wy, ww, wh = gfx.dock(-1, 0, 0, 0, 0)
    r.SetExtState(ui_section, 'window', string.format('%d,%d,%d,%d,%d', state, wx, wy, ww, wh), true)
    r.SetExtState(ui_section, 'regions', show_regions and '1' or '0', true)
    stop_playlist(false)
    gfx.quit()
  end)
end

local function prepare_frame()
  ui.scale = math.min(math.max(1, gfx.ext_retina or 1), math.max(0.5, gfx.w / 560), math.max(0.5, gfx.h / 440))
  if ui.font_scale ~= ui.scale then
    ui.font_scale = ui.scale
    local face = r.GetOS():match('Win') and 'Segoe UI' or 'Arial'
    gfx.setfont(1, face, math.floor(15 * ui.scale + 0.5))
    gfx.setfont(2, face, math.floor(12 * ui.scale + 0.5), 98)
    gfx.setfont(3, face, math.floor(12 * ui.scale + 0.5))
    gfx.setfont(4, face, math.floor(23 * ui.scale + 0.5), 98)
  end
  ui.mouse_x, ui.mouse_y = gfx.mouse_x / ui.scale, gfx.mouse_y / ui.scale
  ui.left_down = gfx.mouse_cap & 1 ~= 0
  ui.wheel = gfx.mouse_wheel / 120
  gfx.mouse_wheel = 0
end

local function loop()
  local current_project, current_file = r.EnumProjects(-1, '')
  if current_project ~= project or current_file ~= project_file then
    stop_playlist(false)
    ui.scroll = {}
    ui.last_playlist, ui.last_selection = nil, nil
    reset_input()
    project = current_project
    project_file = current_file
    selected = 1
    load()
  end
  if playing then
    local state = r.GetPlayState()
    local position = r.GetPlayPosition2()
    local now = r.time_precise()
    local transition_at = target_end - (target_end - target_start) / 16
    local stop_at = target_end - 0.015
    if state & 2 ~= 0 then
      paused = true
    elseif state & 1 == 0 then
      stop_playlist(false)
    elseif paused then
      paused = false
      local rate = r.Master_GetPlayRate(project)
      expected_end = now + math.max(0, target_end - position) / rate + 1
      last_position = position
    elseif seek_requested_at then
      -- The transport can still report the previous position while a seek is pending.
      local elapsed = now - seek_requested_at
      local rate = r.Master_GetPlayRate(project)
      local waiting_for_rewind = seek_from and seek_from > target_start and position >= seek_from
      if position >= target_start and position <= target_start + elapsed * rate + 0.1
          and not waiting_for_rewind then
        seek_requested_at = nil
        seek_from = nil
        last_position = position
        expected_end = now + (target_end - target_start) / rate + 1
      elseif elapsed > 2 then
        if not single_region and not seek_retried then
          -- Retry the seek while the transport keeps playing.
          seek_retried = true
          seek_to_region_start()
        else
          stop_playlist(true)
        end
      end
    elseif position >= math.min(transition_at, stop_at)
        and last_position and position >= last_position
        and now <= expected_end then
      local next_index, region
      if not single_region then
        next_index, region = find_playable_step(step + 1, playing_playlist)
      end
      if region and math.abs(region.start_pos - target_end) < 0.000001 then
        if position >= target_end then
          step, target_start, target_end = next_index, region.start_pos, region.end_pos
          if not playing_playlist.selection_pending then playing_playlist.selected_step = step end
          expected_end = now + (target_end - position) / r.Master_GetPlayRate(project) + 1
        end
        last_position = position
      elseif region and position >= transition_at then
        start_region(next_index, region, playing_playlist, false)
      elseif not region and position >= stop_at then
        stop_playlist(true)
      else
        last_position = position
      end
    elseif position < target_start - 0.05 or position > target_end + 0.25
        or now > expected_end then
      stop_playlist(false)
    else
      last_position = position
    end
  end
  poll_midi()
  local keys = {}
  for _ = 1, 64 do
    local key = gfx.getchar()
    if key < 0 then stop_playlist(false); return end
    if key == 0 then break end
    keys[#keys + 1] = key
  end
  prepare_frame()
  local focused = gfx.getchar(65536) & 2 ~= 0
  handle_keyboard(keys, focused)
  draw(regions())
  handle_mouse(focused)
  draw_tooltip()
  gfx.update()
  r.defer(loop)
end

load()
initialize_window()
r.defer(loop)