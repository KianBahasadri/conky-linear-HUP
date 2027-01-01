-- Task cards in deadline order, flowing down balanced columns like newspaper text:
-- a day that fills one column continues in the next under a repeated heading.
return function(shared, repo_root)
  local cards_path = repo_root .. '/cache/linear-cards.json'
  local ui = shared.ui
  local title_sizes = {16, 15, 14, 13}
  local column_min_width, column_max_width, column_gap = 180, 300, 12
  local card_height, card_gap, heading_height, max_spread = 48, 6, 36, 48
  -- Finished work shares one card, a line per task.
  local done_height, done_gap, done_padding = 20, 0, 8

  local function size_of(task)
    if task.card.done then return done_height, done_gap end
    return card_height, card_gap
  end

  local function read_cards()
    local content = shared.read_file(cards_path)
    if not content then
      return { cards = {}, error = '' }
    end

    local error_message = shared.json_string(content, 'error', nil)
    -- Payload-level lifetime of done cards in seconds; precomputed by the
    -- fetcher from LINEAR_DONE_LOOKBACK_HOURS so the renderer stays dumb.
    local done_lookback_seconds = shared.json_number(content, 'doneLookbackSeconds', nil)
    local cards = {}
    for _, object in ipairs(shared.json_array_objects(content, 'cards')) do
      local identifier = shared.json_string(object, 'identifier', ''):gsub('%S+', function(id)
        return (id:gsub('^KIAN%-(%d+)$', '%1'))
      end)
      local labels = shared.json_array_strings(object, 'labels')
      local label = #labels > 0 and table.concat(labels, ', ') or shared.json_string(object, 'label', '')
      local project_name = shared.json_string(object, 'projectName', '')
      local project_icon = shared.json_string(object, 'projectIcon', '')
      local state = shared.json_string(object, 'state', '')
      local title = shared.json_string(object, 'title', nil)
      local done = shared.json_boolean(object, 'done', false)
      local due_today = shared.json_boolean(object, 'dueToday', false)
      local due_date = shared.json_string(object, 'dueDate', '')
      local due_iso = shared.json_string(object, 'dueIso', '')
      local competition_upcoming = shared.json_boolean(object, 'competitionUpcoming', false)
      local competition_due_date = shared.json_string(object, 'competitionDueDate', '')
      local backlog_due_soon = shared.json_boolean(object, 'backlogDueSoon', false)
      local urgent = shared.json_boolean(object, 'urgent', false)
      local completed_at_epoch = shared.json_number(object, 'completedAtEpoch', 0)

      if title then
        table.insert(cards, {
          identifier = identifier,
          label = label,
          project_name = project_name,
          project_icon = project_icon,
          state = state,
          title = title,
          done = done,
          due_today = due_today,
          due_date = due_date,
          due_iso = due_iso,
          competition_upcoming = competition_upcoming,
          competition_due_date = competition_due_date,
          backlog_due_soon = backlog_due_soon,
          urgent = urgent,
          completed_at_epoch = completed_at_epoch,
        })
      end
    end

    return {
      cards = cards,
      error = error_message or '',
      done_lookback_seconds = done_lookback_seconds,
    }
  end

  local function visible_cards(cards)
    local has_red_cards = false
    for _, card in ipairs(cards) do
      if card.due_today and not card.done then
        has_red_cards = true
        break
      end
    end

    if not has_red_cards then
      return cards
    end

    local filtered_cards = {}
    for _, card in ipairs(cards) do
      if card.done or card.due_today or card.competition_upcoming or card.backlog_due_soon then
        table.insert(filtered_cards, card)
      end
    end
    return filtered_cards
  end

  -- Heading, sort position, and the metadata line's deadline text. Deadlines
  -- within a week are named by weekday; undated work falls back to its state.
  local function group_of(card)
    local due = card.due_date ~= '' and card.due_date or card.competition_due_date
    if card.done then return 'Done', 99, '' end
    local late = due:match('^Overdue · (.+)$')
    if late then return 'Overdue', 0, late end
    if due == 'Today' or (due == '' and card.due_today) then return 'Today', 1, '' end
    if due == 'Tomorrow' then return 'Tomorrow', 2, '' end
    if due ~= '' then
      local year, month, day = card.due_iso:match('^(%d+)%-(%d+)%-(%d+)')
      if year then
        local stamp = os.time({year = year, month = month, day = day, hour = 12})
        local days = math.floor((stamp - os.time()) / 86400 + 0.5)
        if days >= 2 and days <= 6 then return os.date('%A', stamp), 1 + days, '' end
      end
      return 'Later', 20, due
    end
    if card.state == 'In Progress' then return 'In progress', 30, '' end
    return 'To do', 31, ''
  end

  -- Every task in reading order, tagged with its heading's group.
  local function build_tasks(cards)
    local groups, by_name, tasks = {}, {}, {}
    for _, card in ipairs(cards) do
      local name, order, due = group_of(card)
      local group = by_name[name]
      if not group then
        group = {name = name, order = order, tasks = {}}
        by_name[name] = group
        groups[#groups + 1] = group
      end
      group.tasks[#group.tasks + 1] = {card = card, due = due, group = group}
    end
    table.sort(groups, function(a, b) return a.order < b.order end)
    for index, group in ipairs(groups) do
      -- Without anything due or late, the nearest work takes the emphasis.
      group.lead = index == 1 and group.order > 1 and not group.tasks[1].card.done
      for _, task in ipairs(group.tasks) do tasks[#tasks + 1] = task end
    end
    return tasks
  end

  -- Fill columns top to bottom; each column opens with its group's heading.
  local function flow(tasks, height)
    local columns, column = {}, nil
    for _, task in ipairs(tasks) do
      local starts = not column or column[#column].task.group ~= task.group
      local size, gap = size_of(task)
      if starts then gap = card_gap end
      local needed = size + (column and gap or 0) + (starts and heading_height or 0)
        + (starts and task.card.done and 2 * done_padding or 0)
      if not column or column.used + needed > height then
        column = {used = 0}
        columns[#columns + 1] = column
        starts, needed = true, size + heading_height + (task.card.done and 2 * done_padding or 0)
      end
      column[#column + 1] = {task = task, heading = starts}
      column.used = column.used + needed
    end
    return columns
  end

  -- The shortest columns that hold everything, or one rotating page of full ones.
  local function build_columns(cards, count, height)
    local tasks = build_tasks(cards)
    if #flow(tasks, height) > count then
      local columns = flow(tasks, height - 16)
      local page = math.floor(os.time() / 30) % math.ceil(#columns / count)
      local shown, before, last = {}, 0, 0
      for index, column in ipairs(columns) do
        if index <= page * count then before = before + #column
        elseif #shown < count then shown[#shown + 1], last = column, last + #column end
      end
      return shown, string.format('%d–%d of %d', before + 1, before + last, #tasks)
    end
    -- A few tasks stay together instead of spreading one per column.
    local limit = heading_height + 3 * card_height + 2 * card_gap
    local columns = flow(tasks, math.min(limit, height))
    while #columns > count do
      limit = limit + 4
      columns = flow(tasks, math.min(limit, height))
    end
    return columns, ''
  end

  local function title_layout(cr, card, width)
    for _, size in ipairs(title_sizes) do
      ui.font(cr, size, false, 'medium')
      local lines = shared.wrap_title(cr, card.title, width, 32)
      if #lines == 1 then return {text = lines[1], size = size} end
    end
    local size = title_sizes[#title_sizes]
    return {text = shared.wrap_title(cr, card.title, width, 1)[1], size = size}
  end

  local function metadata(task)
    local card, parts = task.card, {}
    for _, value in ipairs({task.due, card.project_name, card.identifier, card.label}) do
      if value ~= '' then parts[#parts + 1] = value end
    end
    return table.concat(parts, ', ')
  end

  local function draw_card(cr, task, x, y, width, height, lookback)
    local card, group = task.card, task.group
    local age = card.completed_at_epoch > 0 and os.time() - card.completed_at_epoch or 0
    local fade = card.done and (1 - shared.clamp(age / lookback, 0, 1)) or 1
    if card.done then
      -- The oldest line stays readable; it leaves the list instead of vanishing.
      ui.group(cr, 0.88 + 0.12 * fade, function()
        ui.text(cr, card.title, x + 15, y + 15, {size = 14, color = ui.muted, width = width - 30})
      end)
      return
    end
    local tint = (group.order <= 1 and ui.danger or card.urgent and ui.caution)
    ui.group(cr, fade, function()
      ui.rect(cr, x, y, width, height, tint and ui.canvas or ui.raised, 16, 0.88)
      if tint then ui.rect(cr, x, y, width, height, tint, 16, 0.15)
      elseif group.lead or card.state == 'In Progress' then
        ui.rect(cr, x, y, width, height, ui.accent, 16, 0.15)
      end
      local left, right, top = x + 15, x + width - 15, y + (height - card_height) / 2
      if card.urgent then
        left = left + ui.text(cr, 'Urgent', left, top + 18, {size = 13, bold = 'medium', color = ui.caution}) + 6
      end
      local icon_width = ui.emoji(cr, card.project_icon, left, top + 18, 11)
      if icon_width > 0 then left = left + icon_width + 5 end
      ui.text(cr, metadata(task), left, top + 18, {size = 13, color = ui.muted, width = right - left})
      local layout = title_layout(cr, card, width - 30)
      ui.text(cr, layout.text, x + 15, top + 38,
        {size = layout.size, bold = 'medium', color = ui.ink})
    end)
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local state = read_cards()
      local cards = visible_cards(state.cards)
      if #cards == 0 then
        if state.error ~= '' then ui.callout(cr, 'Unavailable', state.error, 0, 0, width, 'danger')
        else ui.text(cr, 'No active issues', 0, 20, {size = 15, color = ui.muted}) end
        return
      end
      -- Wide columns first; narrower ones only when the tasks do not fit otherwise.
      local count = math.ceil((width + column_gap) / (column_max_width + column_gap))
      local most = math.max(count, math.floor((width + column_gap) / (column_min_width + column_gap)))
      local lookback = math.max(1, state.done_lookback_seconds or 18 * 3600)
      local columns, page = build_columns(cards, count, height)
      while page ~= '' and count < most do
        count = count + 1
        columns, page = build_columns(cards, count, height)
      end
      local column_width = math.min(column_max_width, (width - (#columns - 1) * column_gap) / #columns)
      local tallest = 0
      for _, column in ipairs(columns) do tallest = math.max(tallest, column.used) end
      for index, column in ipairs(columns) do
        -- Space left in a column goes above its later headings, so bottoms line up.
        local later = -1
        for _, entry in ipairs(column) do if entry.heading then later = later + 1 end end
        local spread = later > 0 and math.min(max_spread, (tallest - column.used) / later) or 0
        local x, y = (index - 1) * (column_width + column_gap), 0
        for row, entry in ipairs(column) do
          local group = entry.task.group
          local size, gap = size_of(entry.task)
          if row > 1 then y = y + (entry.heading and card_gap + spread or gap) end
          if entry.heading then
            local right = x + 2 + ui.text(cr, group.name, x + 2, y + 26, {size = 26, mono = true, bold = true,
              color = group.order <= 1 and ui.danger or group.lead and ui.ink or ui.muted})
            -- A group that runs on is counted once, where it starts.
            if entry.task == group.tasks[1] then
              ui.text(cr, tostring(#group.tasks), right + 7, y + 26, {size = 18, mono = true, color = ui.muted})
            end
            y = y + heading_height
            if entry.task.card.done then
              ui.rect(cr, x, y, column_width, (#column - row + 1) * done_height + 2 * done_padding, ui.raised, 16, 0.88)
              y = y + done_padding
            end
          end
          draw_card(cr, entry.task, x, y, column_width, size, lookback)
          y = y + size
        end
      end
      ui.footer(cr, page, width, height)
    end)
  end

  return {
    draw = draw,
    build_columns = build_columns,
    metadata = metadata,
    read_cards = read_cards,
    title_layout = title_layout,
    visible_cards = visible_cards,
  }
end
