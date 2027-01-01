-- Weather summary: the temperature, how it compares with the past week, the
-- conditions worth acting on, and the next sunrise or sunset.
return function(shared, repo_root)
  local ui = shared.ui
  local modes = {'Far below average', 'Below average', 'Around average', 'Above average', 'Far above average'}

  local function minute(value)
    return value and value == math.floor(value) and value >= 0 and value < 1440
  end

  local function optional_number(content, key, maximum)
    local value = shared.json_number(content, key)
    if value and value >= 0 and (not maximum or value <= maximum) then return value end
  end

  local function read(now)
    local content = shared.read_file(repo_root .. '/cache/weather-status.json')
    local data = shared.json_field(content, 'thermometer')
    local unavailable = {ok = false}
    if not shared.json_boolean(content, 'ok', false)
        or not shared.json_boolean(data, 'ok', false) then return unavailable end
    local temperature = shared.json_number(data, 'temperatureCelsius')
    local previous = shared.json_array_objects(data, 'previousDays')
    local offset = shared.json_number(data, 'utcOffsetSeconds')
    local sunrise = shared.json_number(data, 'sunriseMinute')
    local sunset = shared.json_number(data, 'sunsetMinute')
    if not temperature or #previous ~= 7 or not offset or offset ~= math.floor(offset)
        or math.abs(offset) > 86400 or not minute(sunrise) or not minute(sunset)
        or sunrise >= sunset then return unavailable end
    local local_now = (now or os.time()) + offset
    if shared.json_string(data, 'date') ~= os.date('!%Y-%m-%d', local_now) then return unavailable end
    local sum = 0
    for index, day in ipairs(previous) do
      local value = shared.json_number(day, 'temperatureCelsius')
      local expected = os.date('!%Y-%m-%d', local_now - (8 - index) * 86400)
      if not value or shared.json_string(day, 'date') ~= expected then return unavailable end
      sum = sum + value
    end
    local difference = temperature - sum / 7
    local level = difference <= -6 and 1 or difference < -2 and 2
      or difference <= 2 and 3 or difference < 6 and 4 or 5
    local clock = os.date('!*t', local_now)
    local is_day = clock.hour * 60 + clock.min >= sunrise and clock.hour * 60 + clock.min < sunset
    local condition = shared.json_string(data, 'condition')
    local glyphs = {clear = is_day and 'sun' or 'moon', cloudy = is_day and 'cloud-sun' or 'cloud-moon',
      rain = 'cloud-rain', snow = 'snowflake'}
    if not glyphs[condition] then return unavailable end
    local danger = shared.json_boolean(data, 'danger', false)
    return {ok = true, stale = shared.json_boolean(content, 'stale', false),
      temperature = temperature, mode = modes[level], danger = danger,
      glyph = danger and 'triangle-alert' or glyphs[condition], is_day = is_day, sunrise = sunrise, sunset = sunset,
      uv_index = optional_number(content, 'uvIndex'),
      rain_chance_percent = optional_number(content, 'precipitationProbability', 100),
      aqi = optional_number(content, 'aqi'),
      wind_speed = optional_number(content, 'windSpeed'),
      wind_unit = shared.json_string(content, 'windUnit', 'km/h')}
  end

  local function sun_time(value)
    local hour = math.floor(value / 60)
    return string.format('%d:%02d %s', hour % 12 == 0 and 12 or hour % 12,
      value % 60, hour < 12 and 'AM' or 'PM')
  end

  -- Conditions worth acting on, then the next sun event, which gives way first.
  local function details(data)
    local parts = {}
    local function add(text, severity)
      parts[#parts + 1] = {text = text, color = severity and ui[severity] or ui.muted}
    end
    if data.uv_index and data.uv_index >= 1 then
      add('UV ' .. string.format('%.1f', data.uv_index):gsub('%.0$', ''),
        data.uv_index >= 8 and 'danger' or data.uv_index >= 3 and 'caution')
    end
    if data.rain_chance_percent and data.rain_chance_percent > 0 then
      add(string.format('rain %.0f%%', data.rain_chance_percent), data.rain_chance_percent >= 50 and 'caution')
    end
    if data.aqi and data.aqi > 50 then
      add(string.format('AQI %.0f', data.aqi), data.aqi > 100 and 'danger' or 'caution')
    end
    local mph = data.wind_unit == 'mph'
    if data.wind_speed and data.wind_speed >= (mph and 8 or 12) then
      add(string.format('%.0f %s', data.wind_speed, data.wind_unit),
        data.wind_speed >= (mph and 30 or 50) and 'danger' or data.wind_speed >= (mph and 20 or 30) and 'caution')
    end
    add(data.is_day and 'sunset ' .. sun_time(data.sunset) or 'sunrise ' .. sun_time(data.sunrise))
    return parts
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local data = read()
      if not data.ok then
        ui.text(cr, 'Weather unavailable', 0, height - 6, {color = ui.muted})
        return
      end
      ui.group(cr, data.stale and 0.55 or 1, function()
        local left = ui.text(cr, string.format('%.0f°', data.temperature), 0, height - 4,
          {size = 60, mono = true, color = data.danger and ui.danger or ui.ink}) + 14
        -- Up to two lines; a comma stays with the reading before it.
        local lines, used = {{}}, 0
        for _, part in ipairs(details(data)) do
          local line = lines[#lines]
          local part_width = ui.width(cr, part.text .. ', ', 15, true)
          if #line > 0 and left + used + part_width > width then
            if #lines == 2 then break end
            line, used = {}, 0
            lines[2] = line
          end
          line[#line + 1] = {text = part.text, color = part.color, x = left + used}
          used = used + part_width
        end
        local first = #lines == 2 and 14 or 20
        ui.icon(cr, data.glyph, width - 18, first - 14, 18, data.danger and ui.danger or ui.muted)
        ui.text(cr, data.stale and 'Stale' or data.mode, left, first, {size = 15, width = width - left - 24})
        for row, line in ipairs(lines) do
          for index, part in ipairs(line) do
            local last = index == #line and row == #lines
            ui.text(cr, part.text .. (last and '' or ','), part.x, first + (#lines == 2 and 18 or 23) * row - (row - 1),
              {size = 15, mono = true, color = part.color})
          end
        end
      end)
    end)
  end

  return {draw = draw, read = read}
end
