-- Training and weight under the weather summary in the bottom-left rail: a row of
-- tiles for the latest session, then the work index and the weight with their charts.
-- Beside a horizontal contribution calendar the two charts stack at full width in a
-- tall window; beside a vertical one they sit next to each other in a short window.
return function(shared, repo_root)
  local workouts_path = repo_root .. '/cache/workouts-status.json'
  local weight_path = repo_root .. '/cache/weight-status.json'
  local ui = shared.ui
  local sessions = 12
  local value_size, caption_size = 24, 14
  local stacked = (os.getenv('GITHUB_CALENDAR') or ''):lower() == 'horizontal'
  local tiles_h, tile_gap = 35, 8
  local section_gap, heading_h = 12, 32
  local content_h, chart_min = 78, 30
  local chart_h = chart_min -- grows with the window

  local function text(content, key)
    return shared.json_string(content, key, nil) or ''
  end

  -- "3.2 km" becomes the large number and its small unit.
  local function split_unit(value)
    local number, unit = value:match('^(%S+)%s+(.+)$')
    return number or value, unit or ''
  end

  local function read_recent(content, key)
    local values = {}
    for _, entry in ipairs(shared.json_array_objects(content, 'recent')) do
      values[#values + 1] = shared.json_number(entry, key, nil) or 0
    end
    return {table.unpack(values, math.max(1, #values - sessions + 1))}
  end

  -- An age appears only once it is worth acting on.
  local function age_alert(content, caution_days, danger_days)
    if shared.json_boolean(content, 'stale', false) then return {text = 'Stale', color = ui.caution} end
    local days = shared.json_number(content, 'ageDays', nil) or shared.json_number(content, 'lastAgeDays', nil) or 0
    local color = days > danger_days and ui.danger or days > caution_days and ui.caution
    return color and {text = string.format('%.0fd ago', days), color = color} or nil
  end

  -- The normalized work index joins distance and strength; nil without one.
  local function read_work(content)
    local combined = shared.json_field(content, 'combinedWork')
    local value = shared.json_number(combined, 'value', nil)
    if not value then return nil end
    local work = {points = {}, forecast = {}, value = string.format('%.0f', value)}
    local percent = shared.json_number(combined, 'changePercent', nil)
    work.change = percent and math.abs(percent) >= 0.5 and string.format('%+.0f%%', percent)
    local entries = shared.json_array_objects(content, 'recent')
    for index = math.max(1, #entries - sessions + 1), #entries do
      work.points[#work.points + 1] = {value = shared.json_number(entries[index], 'combinedWorkIndex', nil),
        starts = shared.json_boolean(entries[index], 'combinedWorkBreak', true)}
    end
    for _, entry in ipairs(shared.json_array_objects(combined, 'forecast')) do
      work.forecast[#work.forecast + 1] = shared.json_number(entry, 'value', nil)
    end
    return work
  end

  local function read_workouts()
    local content = shared.read_file(workouts_path)
    if not content or not shared.json_boolean(content, 'ok', false) then
      local message = content and text(content, 'error') or ''
      return {error = message ~= '' and message or 'No workouts uploaded yet'}
    end
    local tiles = {}
    local function add(value, caption) tiles[#tiles + 1] = {value = value, caption = caption} end
    local distance, unit = split_unit(text(content, 'lastDistanceText'))
    local reps, reps_unit = '', ''
    if text(content, 'lastStrengthText') ~= '' then reps, reps_unit = split_unit(text(content, 'trainingShortDetail')) end
    -- A session without distance leads with its repetitions.
    local strength_only = (tonumber(distance) or 0) == 0 and reps ~= ''
    if strength_only then add(reps, reps_unit) else add(distance, unit) end
    local duration = text(content, 'trainingDuration')
    if duration == '' then duration = text(content, 'lastDurationText') end
    if duration:match('%d') then add(duration, 'time') end
    local pace = text(content, 'lastRunPaceText')
    if pace == '' then pace = text(content, 'lastPaceText') end
    if pace:match('%d') then add(split_unit(pace)) end
    local heart = text(content, 'lastHeartRateShortText'):match('%d+') or text(content, 'lastHeartRateText'):match('%d+')
    if heart then
      local partial = shared.json_boolean(content, 'trainingHeartRatePartial', false)
      add((partial and '~' or '') .. heart, 'bpm')
      tiles[#tiles].anchor = true
    end
    if reps ~= '' and not strength_only then add(reps, reps_unit) end
    -- An age worth acting on takes the place of the first unit.
    local alert = age_alert(content, 9, math.huge)
    if alert then tiles[1].caption, tiles[1].color = alert.text, alert.color end
    return {tiles = tiles, work = read_work(content), recent = read_recent(content, 'distanceUnits')}
  end

  local function read_weight()
    local content = shared.read_file(weight_path)
    if not content or not shared.json_boolean(content, 'ok', false) then
      local message = content and text(content, 'error') or 'No openScale backup uploaded yet'
      return {error = message ~= '' and message or 'Weight data unavailable'}
    end
    local value, unit = split_unit(text(content, 'lastWeightText'))
    local parts = {}
    local delta = text(content, 'trendDeltaText')
    if delta == '' then delta = text(content, 'changeText') end
    if delta:match('%d') then
      local kind = text(content, 'progressKind')
      parts[1] = {text = split_unit(delta), color = (kind == 'danger' or kind == 'caution') and ui[kind] or nil}
    end
    local goal = shared.json_number(content, 'goalWeight', nil)
    if goal then parts[#parts + 1] = {text = string.format('goal %.0f', goal)} end
    return {value = value, unit = unit, parts = parts, alert = age_alert(content, 3, 5),
      recent = read_recent(content, 'value')}
  end

  local function draw_error(cr, message, left, width, top)
    ui.font(cr, 14)
    for index, line in ipairs(shared.wrap_title(cr, message, width, 2)) do
      ui.text(cr, line, left, top + 14 + (index - 1) * 17, {size = 14, color = ui.muted, width = width})
    end
  end

  local function draw_value(cr, value, left, top, color)
    return ui.text(cr, value, left, top + 18, {size = value_size, mono = true, bold = true, color = color or ui.ink})
  end

  local function draw_caption(cr, value, left, top, color)
    return ui.text(cr, value, left, top + 32, {size = caption_size, mono = true, color = color or ui.muted})
  end

  -- The latest session across the rail. Returns where its heart rate starts, so
  -- the weight below can share that column.
  local function draw_tiles(cr, tiles, width, top)
    local total, count, anchor = 0, 0, nil
    for _, tile in ipairs(tiles) do
      tile.width = math.max(ui.width(cr, tile.value, value_size, true, true), ui.width(cr, tile.caption, caption_size, true))
      if total + tile.width + count * 8 > width then break end
      total, count = total + tile.width, count + 1
    end
    local space = math.min(30, (width - total) / math.max(1, count - 1))
    local x = 0
    for index = 1, count do
      local tile = tiles[index]
      draw_value(cr, tile.value, x, top)
      draw_caption(cr, tile.caption, x, top, tile.color)
      if tile.anchor then anchor = x end
      x = x + tile.width + space
    end
    return anchor
  end

  -- Comma-separated caption that drops trailing parts until it fits.
  local function draw_parts(cr, parts, left, width, top)
    local x = left
    for index, part in ipairs(parts) do
      local following = parts[index + 1]
      local fits = following and x - left + ui.width(cr, part.text .. ', ' .. following.text, caption_size, true) <= width
      x = x + draw_caption(cr, part.text .. (fits and ', ' or ''), x, top, part.color)
      if not fits then break end
    end
    return x - left
  end

  -- A number and its unit on the left, and on the right a comma-separated line that
  -- drops trailing parts until it fits.
  local function draw_heading(cr, value, unit, parts, width, top, color)
    local left = ui.text(cr, value, 0, top + 25, {size = 34, mono = true, bold = true, color = color or ui.ink}) + 5
    left = left + ui.text(cr, unit, left, top + 25, {size = 18, mono = true, color = ui.muted}) + 12
    local shown, used = {}, 0
    for index, part in ipairs(parts) do
      local separator = index > 1 and ', ' or ''
      local part_width = ui.width(cr, separator .. part.text, 15, true)
      if left + used + part_width > width then break end
      if index > 1 then shown[index - 1].text = shown[index - 1].text .. separator end
      shown[index], used = {text = part.text, color = part.color}, used + part_width
    end
    local x = width
    for index = #shown, 1, -1 do
      ui.text(cr, shown[index].text, x, top + 25,
        {size = 15, mono = true, color = shown[index].color or ui.muted, align = 'right'})
      x = x - ui.width(cr, shown[index].text, 15, true)
    end
  end

  -- One distance bar per session from a zero baseline. The work index runs over
  -- them on its own scale, and its dashed end is the forecast.
  local function draw_sessions(cr, values, work, left, width, top)
    local peak = 0
    for _, value in ipairs(values) do peak = math.max(peak, value) end
    local ahead = work and #work.forecast or 0
    local bar = math.floor(width / 22)
    local step = (width - bar) / (sessions + ahead - 1)
    local function center(index) return left + width - bar / 2 - (#values + ahead - index) * step end
    for index, value in ipairs(values) do
      if peak > 0 then
        local h, latest = value / peak * chart_h, not work and index == #values
        ui.rect(cr, center(index) - bar / 2, top + chart_h - h, bar, h,
          latest and ui.accent or ui.ink, 3, latest and 1 or 0.26)
      end
    end
    if not work then return end
    local low, high = 100, 100
    local function widen(value) low, high = math.min(low, value), math.max(high, value) end
    for _, point in ipairs(work.points) do if point.value then widen(point.value) end end
    for _, value in ipairs(work.forecast) do widen(value) end
    -- At least 40 points of range, so a small change does not look dramatic.
    local middle, span = (low + high) / 2, math.max(40, high - low)
    local function y(value) return top + chart_h / 2 - (value - middle) / span * (chart_h - 8) end
    local run, last = {}, nil
    local function flush()
      if #run > 1 then ui.polyline(cr, run, ui.accent, 2, 1, true) end
      if #run == 1 then ui.circle(cr, run[1][1], run[1][2], 1.5, ui.accent) end
      run = {}
    end
    for index, point in ipairs(work.points) do
      if point.starts or not point.value then flush() end
      last = point.value and {center(index), y(point.value)} or nil
      if last then run[#run + 1] = last end
    end
    flush()
    if not last then return end
    local from = last
    for index, value in ipairs(work.forecast) do
      local to = {center(#values + index), y(value)}
      ui.dash(cr, from[1], from[2], to[1], to[2], ui.accent, 2, 3, 3)
      from = to
    end
    ui.circle(cr, last[1], last[2], 3.5, ui.accent)
  end

  local function draw_line(cr, values, left, width, top)
    if #values < 2 then return end
    local low, high = math.min(table.unpack(values)), math.max(table.unpack(values))
    local radius, points = 4, {}
    -- At least one unit of range, so a flat week does not look dramatic.
    local span = math.max(1, high - low)
    for index, value in ipairs(values) do
      points[index] = {left + radius + (index - 1) / (#values - 1) * (width - 2 * radius),
        top + chart_h - radius - (value - low) / span * (chart_h - 2 * radius)}
    end
    ui.polyline(cr, points, ui.muted, 2.5, 1, true)
    ui.circle(cr, points[#points][1], points[#points][2], radius, ui.accent)
  end

  local function weight_parts(weight)
    local parts = {}
    if weight.alert then parts[1] = weight.alert end
    for _, part in ipairs(weight.parts) do parts[#parts + 1] = part end
    return parts
  end

  local function draw_stacked(cr, workouts, weight, width, height)
    chart_h = math.floor((height - tiles_h) / 2 - section_gap - heading_h)
    if workouts.error then draw_error(cr, workouts.error, 0, width, 0)
    else
      draw_tiles(cr, workouts.tiles, width, 0)
      local work, top = workouts.work, tiles_h + section_gap
      if work then
        draw_heading(cr, work.value, 'Work', {work.change and {text = work.change}}, width, top, ui.accent)
      end
      draw_sessions(cr, workouts.recent, work, 0, width, top + heading_h)
    end
    local top = height - heading_h - chart_h
    if weight.error then draw_error(cr, weight.error, 0, width, top); return end
    draw_heading(cr, weight.value, weight.unit, weight_parts(weight), width, top)
    draw_line(cr, weight.recent, 0, width, top + heading_h)
  end

  local function draw_side_by_side(cr, workouts, weight, width, height)
    -- A window too short for the charts keeps the numbers.
    local charts, top, anchor = height >= content_h, tiles_h + tile_gap, nil
    chart_h = chart_min + math.max(0, height - content_h)
    if workouts.error then draw_error(cr, workouts.error, 0, width, 0)
    else anchor = draw_tiles(cr, workouts.tiles, width, 0) end
    local left = math.floor(shared.clamp(anchor or 0, width * 0.56, width * 0.62))
    if not workouts.error then
      local used, work = 0, workouts.work
      if work then
        used = math.max(draw_value(cr, work.value, 0, top, ui.accent),
          draw_caption(cr, 'Work' .. (work.change and ' ' .. work.change or ''), 0, top)) + 10
      end
      if charts then draw_sessions(cr, workouts.recent, work, used, left - 18 - used, top + 3) end
    end
    if weight.error then draw_error(cr, weight.error, left, width - left, top); return end
    local used = draw_value(cr, weight.value, left, top) + 3
    used = used + ui.text(cr, weight.unit, left + used, top + 18, {size = caption_size, mono = true, color = ui.muted})
    used = math.max(used, draw_parts(cr, weight_parts(weight), left, width - left - 40, top)) + 10
    if charts then draw_line(cr, weight.recent, left + used, width - left - used, top + 3) end
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local layout = stacked and draw_stacked or draw_side_by_side
      layout(cr, read_workouts(), read_weight(), width, height)
    end)
  end
  return {draw = draw}
end
