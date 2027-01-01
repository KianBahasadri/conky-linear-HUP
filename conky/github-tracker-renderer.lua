-- Recent contributions as square days. Weeks run along the window's longer side, the
-- latest last.
return function(shared, repo_root)
  local github_path = repo_root .. '/cache/github-contributions.json'
  local ui = shared.ui
  -- Whole pixels keep every gap the same width.
  local step, size = 12, 10
  local function parse_entries()
    local content = shared.read_file(github_path)
    if not content or not shared.json_boolean(content, 'ok', false) then
      return {}
    end

    local entries = {}
    for _, object in ipairs(shared.json_array_objects(content, 'contributions')) do
      local date = shared.json_string(object, 'date', '')
      local year, month, day = date:match('^(%d+)%-(%d+)%-(%d+)$')
      local level = shared.json_number(object, 'level', 0)
      local count = shared.json_number(object, 'count', nil)
      if year then
        table.insert(entries, {
          year = tonumber(year),
          month = tonumber(month),
          day = tonumber(day),
          level = shared.clamp(level, 0, 4),
          count = count,
        })
      end
    end

    return entries
  end

  local function weekday_offset(entry)
    if not entry then
      return 0
    end
    local stamp = os.time({ year = entry.year, month = entry.month, day = entry.day, hour = 12 })
    return (tonumber(os.date('*t', stamp).wday) or 1) - 1
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local entries = parse_entries()
      local raw = shared.read_file(github_path) or '{}'
      if #entries == 0 then
        ui.text(cr, 'No contributions', 0, 14, {size = 15, mono = true, color = ui.muted, width = width}); return
      end
      local stale = shared.json_boolean(raw, 'stale', false)
      local offset = weekday_offset(entries[1])
      local weeks = math.ceil((offset + #entries) / 7)
      local vertical = height > width
      -- `Stale` takes the place of the oldest weeks: two rows, or four columns.
      local skipped = not stale and 0 or vertical and 2 or 4
      local room = math.floor(((vertical and height or width) + step - size) / step) - skipped
      local first_week = math.max(0, weeks - room)
      if stale then ui.status(cr, 'Stale', 0, 14, 'caution') end
      for index, entry in ipairs(entries) do
        local slot = index - 1 + offset
        local week = math.floor(slot / 7) - first_week
        local column, row = week + skipped, slot % 7
        if vertical then column, row = row, column end
        if week >= 0 then ui.rect(cr, column * step, row * step, size, size,
          entry.level > 0 and ui.accent or ui.line, 2, ({0.5, 0.25, 0.42, 0.6, 0.8})[entry.level + 1]) end
      end
    end)
  end
  return {draw = draw}
end
