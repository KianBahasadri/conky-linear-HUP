-- Spend map: every provider's month on one plane, as percent of its own limit.
return function(shared, repo_root)
  local data_path = repo_root .. '/cache/billing-usage-render.tsv'
  local ui = shared.ui
  local warning_at, ceiling = 75, 200

  local function split_tsv(line)
    local fields = {}
    for field in (line .. '\t'):gmatch('(.-)\t') do
      table.insert(fields, field)
    end
    return fields
  end

  local function unescape_tsv(value)
    local placeholder = '\1'
    return (value or '')
      :gsub('\\\\', placeholder)
      :gsub('\\t', ' ')
      :gsub('\\n', ' ')
      :gsub(placeholder, '\\')
  end

  local function fallback_status()
    local now = os.date('*t')
    local days_in_month = os.date('*t', os.time({
      year = now.year,
      month = now.month + 1,
      day = 0,
      hour = 12,
    })).day
    return {
      ok = false,
      day = now.day,
      days_in_month = days_in_month,
      elapsed = now.day / days_in_month,
      error = 'Waiting for billing data',
      providers = {},
    }
  end

  local function read_status()
    local content = shared.read_file(data_path)
    if not content then
      return fallback_status()
    end

    local status = fallback_status()
    local history_by_id = {}
    for line in content:gmatch('[^\r\n]+') do
      local fields = split_tsv(line)
      if fields[1] == 'meta' then
        local meta = {}
        for index = 2, #fields - 1, 2 do
          meta[fields[index]] = unescape_tsv(fields[index + 1])
        end
        status.ok = meta.ok == '1'
        status.day = tonumber(meta.day) or status.day
        status.days_in_month = tonumber(meta.daysInMonth) or status.days_in_month
        status.elapsed = tonumber(meta.elapsedFraction) or status.elapsed
        status.error = meta.error or ''
      elseif fields[1] == 'provider' then
        table.insert(status.providers, {
          id = unescape_tsv(fields[2]),
          code = unescape_tsv(fields[3]),
          kind = unescape_tsv(fields[5]),
          ok = fields[6] == '1',
          stale = fields[7] == '1',
          current_pressure = tonumber(fields[8]) or 0,
          forecast_pressure = tonumber(fields[9]) or 0,
          forecast_available = fields[10] == '1',
          source = unescape_tsv(fields[11]),
          history = {},
        })
      elseif fields[1] == 'history' then
        local id = unescape_tsv(fields[2])
        history_by_id[id] = history_by_id[id] or {}
        table.insert(history_by_id[id], {
          day = tonumber(fields[3]),
          pressure = tonumber(fields[4]) or 0,
        })
      end
    end
    for _, provider in ipairs(status.providers) do
      provider.history = history_by_id[provider.id] or provider.history
    end
    return status
  end

  -- Insert the point where a path of {t, value} samples passes through `level`.
  local function split_at(points, level)
    local result = {}
    for index, point in ipairs(points) do
      local previous = points[index - 1]
      if previous and (previous.value - level) * (point.value - level) < 0 then
        local share = (level - previous.value) / (point.value - previous.value)
        result[#result + 1] = {t = previous.t + (point.t - previous.t) * share, value = level}
      end
      result[#result + 1] = point
    end
    return result
  end

  local names = {aws = 'AWS', openrouter = 'OpenRouter', github_actions = 'GitHub',
    blacksmith = 'Blacksmith', azure = 'Azure', tinfoil = 'Tinfoil'}
  -- Normalize every provider to percent of its own limit and classify it.
  local function prepare(state)
    local model = {items = {}, elapsed = shared.clamp(state.elapsed, 0, 0.999), maximum = 100}
    for _, provider in ipairs(state.providers) do
      local item = {id = provider.id, name = names[provider.id] or provider.code, stale = provider.stale,
        ok = provider.ok, history = {}, stale_azure = provider.id == 'azure' and provider.stale}
      if provider.ok then
        local history_end = item.stale_azure and state.day or state.day - 1
        table.sort(provider.history, function(a, b) return (a.day or 0) < (b.day or 0) end)
        for _, sample in ipairs(provider.history) do
          if sample.day and sample.day >= 1 and sample.day <= history_end then
            item.history[#item.history + 1] = {day = sample.day,
              t = sample.day == state.day and model.elapsed or sample.day / state.days_in_month,
              value = sample.pressure * 100}
            model.maximum = math.max(model.maximum, sample.pressure * 100)
          end
        end
        if item.stale_azure then
          local latest = item.history[#item.history]
          if latest then item.current, item.current_t = latest.value, latest.t end
        else
          item.current, item.current_t = provider.current_pressure * 100, model.elapsed
        end
        item.forecast = item.current and provider.forecast_available and provider.forecast_pressure * 100 or nil
        model.maximum = math.max(model.maximum, item.current or 0, item.forecast or 0)
        -- A stale Azure reading is too old to date an overrun.
        if item.forecast and not item.stale_azure and item.current < 100 and item.forecast > 100 then
          item.over_t = split_at({{t = item.current_t, value = item.current}, {t = 1, value = item.forecast}}, 100)[2].t
          if not model.first_over or item.over_t < model.first_over.over_t then model.first_over = item end
        end
      end
      if item.current and item.current > 100 then item.severity, item.status = 'danger', 'Over limit now'
      elseif item.forecast and item.forecast > 100 then item.severity, item.status = 'danger', 'Forecast over limit'
      elseif item.forecast and item.forecast >= warning_at then item.severity, item.status = 'caution', 'Near limit'
      elseif item.forecast then item.severity, item.status = 'good', 'Within limit'
      elseif item.current then item.severity, item.status = 'neutral', 'No forecast'
      else item.severity, item.status = 'danger', 'Unavailable' end
      model.items[#model.items + 1] = item
    end
    return model
  end

  local label_pitch = 18

  -- Labels sit level with their line's end, pushed apart only when they collide.
  local function place_labels(items, top, bottom)
    for index, item in ipairs(items) do
      local previous = items[index - 1]
      item.label_y = math.max(item.target, previous and previous.label_y + label_pitch or top)
    end
    local limit = bottom
    for index = #items, 1, -1 do
      items[index].label_y = math.min(items[index].label_y, limit)
      limit = items[index].label_y - label_pitch
    end
  end

  local function percent(item) return string.format('%.0f%%', item.forecast or item.current) end
  local function warm(item)
    return (item.severity == 'danger' or item.severity == 'caution') and ui[item.severity]
  end

  -- The provider expected to use most of its limit, and when or whether it goes over.
  local function draw_heading(cr, item, state, width)
    ui.group(cr, item.stale and 0.6 or 1, function()
      local left = ui.text(cr, percent(item), 0, 26, {size = 34, mono = true, bold = true, color = warm(item) or ui.ink}) + 6
      local verdict = item.over_t and string.format('over on %d', math.ceil(item.over_t * state.days_in_month))
        or item.status:lower()
      ui.text(cr, verdict, width, 26, {size = 16, mono = true, color = warm(item) or ui.muted, align = 'right'})
      ui.text(cr, item.name, left, 26, {size = 18, mono = true, color = ui.muted,
        width = width - left - ui.width(cr, verdict, 16, true) - 10})
    end)
  end

  local function draw_map(cr, model, state, width, height)
    local notes, items = {}, {}
    for _, item in ipairs(model.items) do
      if item.current then items[#items + 1] = item
      else notes[#notes + 1] = item.name .. ' unavailable' end
      if item.stale_azure then notes[#notes + 1] = 'Re-authenticate Azure' end
    end
    table.sort(items, function(a, b)
      local first, second = a.forecast or a.current, b.forecast or b.current
      if first ~= second then return first > second end
      return a.name < b.name
    end)
    if #items > 0 then draw_heading(cr, items[1], state, width) end
    if #notes > 0 then
      ui.status(cr, table.concat(notes, ', '), 0, #items > 0 and 44 or 26, 'danger', {width = width})
    end
    -- The heading already names the first line; the others are labeled at their ends.
    local labeled, label_width = {table.unpack(items, 2)}, 6
    for _, item in ipairs(labeled) do
      label_width = math.max(label_width, 13 + ui.width(cr, percent(item), 18, true, true)
        + ui.width(cr, item.name, 14, true))
    end
    local top, bottom = #notes > 0 and 60 or 42, height - 22
    local plot_width, scale = width - label_width, math.min(ceiling, model.maximum)
    local function px(t) return t * plot_width end
    local function py(value) return bottom - math.min(scale, value) / scale * (bottom - top) end

    local today = px(model.elapsed)
    ui.rect(cr, 0, bottom, plot_width, 1, ui.line)
    ui.rect(cr, 0, math.floor(py(100)), plot_width, 1, ui.muted, 0, 0.7)
    ui.text(cr, 'Limit', 0, py(100) - 6, {size = 14, color = ui.muted})
    local today_x = shared.clamp(today, 18, plot_width - 18)
    ui.text(cr, 'Today', today_x, height - 5, {size = 14, align = 'center'})
    if today_x > 40 then ui.text(cr, '1', 0, height - 5, {size = 14, color = ui.muted}) end
    local first, over_x = model.first_over, nil
    if first then
      over_x = math.max(px(first.over_t), today_x + 30)
      ui.text(cr, tostring(math.ceil(first.over_t * state.days_in_month)), over_x, height - 5,
        {size = 14, align = 'center', color = ui.danger})
    end
    if today_x < plot_width - 40 and (over_x or 0) < plot_width - 26 then
      ui.text(cr, tostring(state.days_in_month), plot_width, height - 5, {size = 14, color = ui.muted, align = 'right'})
    end

    for _, item in ipairs(items) do item.target = py(item.forecast or item.current) + 5 end
    place_labels(labeled, top + 5, bottom)
    -- Lowest first, so the provider closest to its limit is drawn on top.
    for index = #items, 1, -1 do
      local item = items[index]
      local color = warm(item)
      local stroke = index == 1 and 3 or 1.5
      ui.group(cr, item.stale and 0.6 or 1, function()
        local samples = {}
        for _, sample in ipairs(item.history) do samples[#samples + 1] = sample end
        if not item.stale_azure then
          samples[#samples + 1] = {day = state.day, t = item.current_t, value = item.current}
        end
        -- Fill whatever a stretch of the line spends above the limit.
        local function fill_over(points)
          local area = {{px(points[1].t), py(100)}}
          for _, point in ipairs(split_at(split_at(points, 100), ceiling)) do
            area[#area + 1] = {px(point.t), py(math.max(100, point.value))}
          end
          area[#area + 1] = {px(points[#points].t), py(100)}
          ui.polygon(cr, area, ui.danger, 0.35)
        end
        -- Only consecutive stored days join; a lone day stays a point.
        local run = {}
        local function flush()
          if #run == 0 then return end
          if item.severity == 'danger' then fill_over(run) end
          local line = {}
          for index, sample in ipairs(run) do line[index] = {px(sample.t), py(sample.value)} end
          if #line == 1 then ui.circle(cr, line[1][1], line[1][2], 1.5, color or ui.muted) end
          ui.polyline(cr, line, color or ui.muted, stroke)
          run = {}
        end
        for position, sample in ipairs(samples) do
          if position > 1 and sample.day ~= samples[position - 1].day + 1 then flush() end
          run[#run + 1] = sample
        end
        flush()
        local x, y = px(item.current_t), py(item.current)
        if item.forecast then
          local ahead = {{t = item.current_t, value = item.current}, {t = 1, value = item.forecast}}
          if item.severity == 'danger' then fill_over(ahead) end
          ahead = split_at(ahead, ceiling)
          for index = 2, #ahead do
            ui.dash(cr, px(ahead[index - 1].t), py(ahead[index - 1].value), px(ahead[index].t),
              py(ahead[index].value), color or ui.muted, stroke, 3, 3)
          end
        end
        ui.circle(cr, x, y, index == 1 and 4 or 2.5, color or ui.ink)
        if index == 1 then return end
        local left = plot_width + 8
        left = left + ui.text(cr, percent(item), left, item.label_y,
          {size = 18, mono = true, bold = true, color = color or ui.ink}) + 5
        ui.text(cr, item.name, left, item.label_y,
          {size = 14, mono = true, color = color or ui.muted, width = width - left + 1})
      end)
    end
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local state = read_status()
      local model = prepare(state)
      if #model.items == 0 then
        ui.callout(cr, 'Unavailable', state.error ~= '' and state.error or 'No billing data',
          0, 0, width, 'danger')
        return
      end
      draw_map(cr, model, state, width, height)
    end)
  end

  return {draw = draw, _test = {prepare = prepare, place_labels = place_labels}}
end
