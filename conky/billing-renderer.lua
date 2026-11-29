-- Budget map: the design guide's dynamic time/limit plane shared by every provider.
return function(shared, repo_root)
  local data_path = repo_root .. '/cache/billing-usage-render.tsv'
  local ui = shared.ui
  local warning_at = 75
  local tilt_intensity = 0.2
  local compression_intensity = 0
  local severity_intensity = 0.8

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
          detail = unescape_tsv(fields[12]),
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

  local names = {aws = 'AWS', openrouter = 'OpenRouter', github_actions = 'GitHub Actions',
    blacksmith = 'Blacksmith', azure = 'Azure', tinfoil = 'Tinfoil'}
  local logos = {aws = 'aws', openrouter = 'openrouter', github_actions = 'github-actions',
    blacksmith = 'blacksmith', azure = 'azure', tinfoil = 'tinfoil'}

  -- Normalize every provider to percent of its own limit and classify it the
  -- way the budget map's inspection text does.
  local function prepare(state)
    local model = {items = {}, elapsed = shared.clamp(state.elapsed, 0, 0.999), maximum = 100}
    for _, provider in ipairs(state.providers) do
      local item = {id = provider.id, name = names[provider.id] or provider.code,
        logo = logos[provider.id], stale = provider.stale, detail = provider.detail,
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

  -- Catalog defaults: overages drive tilt and compression, while the camera
  -- stays at zero and the at-or-below-limit usage mapping remains linear.
  local function draw_map(cr, model, state, width, height)
    local clearance = width < 480 and 8 or 16
    local plane_width = width - 2 * clearance
    local depth = height - 2 * clearance - 5
    local baseline_y = height - clearance - 2
    local maximum = model.maximum
    local overage = math.max(0, maximum - 100)
    local perspective = 0
    if maximum > 132 then
      perspective = (0.4 + 0.21 * math.min(5, (maximum - 132) / 100)) * tilt_intensity
    elseif maximum > 100 then
      perspective = (maximum - 100) / 32 * 0.4 * tilt_intensity
    end
    local compression = compression_intensity + severity_intensity * 0.6 * math.min(5, overage / 100)
    local limit_usage = 100 * (1 + compression) / (overage + 100 * (1 + compression))
    local function point(t, value)
      local usage = value / maximum
      if overage > 0 then
        if value <= 100 then
          usage = limit_usage * value / 100
        else
          local progress = (value - 100) / overage
          local compressed = progress * (1 + compression) / (1 + compression * progress)
          usage = limit_usage + (1 - limit_usage) * compressed
        end
      end
      local distance = 1 + perspective * usage
      return {width / 2 + (t - 0.5) * plane_width / distance,
        baseline_y - depth * usage * (1 + perspective) / distance}
    end
    if maximum > 100 then
      ui.polygon(cr, {point(0, 100), point(1, 100), point(1, maximum), point(0, maximum)}, ui.danger, ui.soft_alpha * 0.35)
    end
    for _, t in ipairs({0, 0.25, 0.5, 0.75, 1}) do
      local a, b = point(t, 0), point(t, maximum)
      ui.line_between(cr, a[1], a[2], b[1], b[2], ui.line, 1)
    end
    local ticks = {}
    for tick = 0, maximum, 25 do
      if tick <= 300 or (tick - 100) % 100 == 0 then
        ticks[#ticks + 1] = tick
      end
    end
    if ticks[#ticks] < maximum then ticks[#ticks + 1] = maximum end
    for _, value in ipairs(ticks) do
      local a, b = point(0, value), point(1, value)
      local is_red = value >= 100 and (value - 100) % 100 == 0
      if is_red then
        ui.line_between(cr, a[1], a[2], b[1], b[2], ui.danger, 1.5, 0.4)
      else
        ui.line_between(cr, a[1], a[2], b[1], b[2], ui.line, 1)
      end
    end
    local near_left, near_right = point(0, 0), point(1, 0)
    ui.line_between(cr, near_left[1], near_left[2], near_right[1], near_right[2], ui.line_strong, 1.5)

    -- Prepaid runway providers share the same zero-future-draw point. Spread
    -- coincident logos horizontally; observations and forecasts keep their
    -- original coordinates.
    local mark_size = width < 480 and 16 or 22
    local mark_positions, coincident = {}, {}
    for _, item in ipairs(model.items) do
      if item.current and not item.stale_azure then
        coincident[item.current] = coincident[item.current] or {}
        table.insert(coincident[item.current], item)
      end
    end
    for value, items in pairs(coincident) do
      if #items > 1 then
        local origin = point(model.elapsed, value)
        local half_width, pitch = mark_size * 0.6, mark_size * 1.2 + 2
        local span = (#items - 1) * pitch
        local first = shared.clamp(origin[1] - span / 2, half_width, width - half_width - span)
        for index, item in ipairs(items) do
          mark_positions[item] = {first + (index - 1) * pitch, origin[2]}
        end
      end
    end

    local plotted, stale_azure_mark = false, nil
    for _, item in ipairs(model.items) do
      if item.current or item.forecast then plotted = true end
      local opacity = (item.severity == 'good' or item.severity == 'caution') and 0.45 or 1
      if item.stale then opacity = opacity * 0.6 end
      ui.group(cr, opacity, function()
        local observations = {}
        for _, sample in ipairs(item.history) do observations[#observations + 1] = sample end
        if item.current and not item.stale_azure then
          observations[#observations + 1] = {day = state.day, t = item.current_t, value = item.current}
        end
        -- Only consecutive stored days join into a trail; a lone sample stays a point.
        local run = {}
        for index, sample in ipairs(observations) do
          local p = point(sample.t, sample.value)
          sample.p = p
          local previous = observations[index - 1]
          if previous and sample.day == previous.day + 1 then run[#run + 1] = p
          else
            ui.polyline(cr, run, ui.accent, 2, 1, true)
            run = {p}
          end
        end
        ui.polyline(cr, run, ui.accent, 2, 1, true)
        for _, sample in ipairs(observations) do
          ui.circle(cr, sample.p[1], sample.p[2], 2, ui.accent)
        end
        local current = item.current and point(item.current_t, item.current)
        local show_forecast = item.forecast and item.forecast >= 50
        local endpoint = show_forecast and point(1, item.forecast) or nil
        if current and endpoint then
          ui.dash(cr, current[1], current[2], endpoint[1], endpoint[2], ui.derived, 2, 5, 5)
          if (item.current or 0) > 100 or item.forecast > 100 then
            local delta = item.forecast - (item.current or 0)
            local crossing = delta ~= 0 and (100 - (item.current or 0)) / delta or 0
            local boundary = point(item.current_t + (1 - item.current_t) * shared.clamp(crossing, 0, 1), 100)
            local from = (item.current or 0) > 100 and current or boundary
            local to = item.forecast > 100 and endpoint or boundary
            ui.dash(cr, from[1], from[2], to[1], to[2], ui.danger, 2, 5, 5)
          end
        end
        local mark = mark_positions[item] or current
        if item.stale_azure then stale_azure_mark = mark end
        if mark and not ui.mark(cr, item.logo, mark[1], mark[2], mark_size) then
          ui.circle(cr, mark[1], mark[2], 4, ui.accent)
          ui.circle(cr, mark[1], mark[2], 4, ui.canvas, 1, 2)
        end
        if endpoint then
          local color = ui[item.severity] or ui.muted
          if item.severity == 'good' then
            ui.circle(cr, endpoint[1], endpoint[2], 3.5, color)
          else
            local radius = item.severity == 'caution' and 2 or 0
            ui.rect(cr, endpoint[1] - 3.5, endpoint[2] - 3.5, 7, 7, color, radius)
          end
        end
      end)
    end
    if stale_azure_mark then
      local label = 'Re-authenticate'
      local x, y = stale_azure_mark[1], stale_azure_mark[2]
      local gap = mark_size / 2 + 4
      local badge_y = shared.clamp(y - 10, 0, height - 20)
      local badge_width = ui.width(cr, label, 12, false, 'medium') + 16
      local badge_x = x + gap
      if badge_x + badge_width > width - 4 then
        badge_x = x - gap - badge_width
      end
      ui.rect(cr, badge_x, badge_y, badge_width, 20, ui.canvas)
      ui.badge(cr, label, badge_x, badge_y, 'danger')
    end
    if not plotted then
      ui.text(cr, 'Budget data unavailable', width / 2, height / 2,
        {size = 14, color = ui.muted, align = 'center'})
    end
    return height
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local state = read_status()
      local model = prepare(state)
      -- An empty dataset gets a visible message rather than a healthy-looking
      -- empty plane.
      if #model.items == 0 then
        ui.callout(cr, 'Unavailable', state.error ~= '' and state.error or 'No billing data',
          0, 0, width, 'danger')
        return
      end
      draw_map(cr, model, state, width, height)
    end)
  end

  return {draw = draw, _test = {prepare = prepare}}
end
