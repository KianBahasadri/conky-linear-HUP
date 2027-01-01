-- Local repository health and session presence share one bounded list.
local module_dir = (debug.getinfo(1, 'S').source:gsub('^@', '')):match('^(.*)/') or './conky'
return function(shared, repo_root)
  local status_path = repo_root .. '/cache/git-status.json'
  local presence = dofile(module_dir .. '/repository-presence.lua')(shared, repo_root)
  local ui = shared.ui
  local settled_pitch, busy_pitch, line_pitch = 24, 42, 18
  local heading_height, dot_indent = 36, 18
  local icon_size, icon_gap = 14, 6
  -- A settled repository names its branch only when off a default branch.
  local default_branches = {}
  for name in (os.getenv('GIT_DEFAULT_BRANCHES') or 'main,master'):gmatch('[^,:%s]+') do
    default_branches[name] = true
  end

  local function json_string(content, key, fallback)
    local value = shared.json_string(content, key, nil)
    return value ~= nil and value or fallback or ''
  end

  local function json_number(content, key, fallback)
    local value = shared.json_number(content, key, nil)
    return value ~= nil and value or fallback or 0
  end

  local function json_bool(content, key)
    return shared.json_boolean(content, key, false)
  end

  local function parse_repo_object(object)
    return {
      name = json_string(object, 'name', 'repo'),
      path = json_string(object, 'path', ''),
      ok = json_bool(object, 'ok'),
      error = json_string(object, 'error', ''),
      branch = json_string(object, 'branch', ''),
      ahead = json_number(object, 'ahead', 0),
      behind = json_number(object, 'behind', 0),
      staged = json_number(object, 'staged', 0),
      modified = json_number(object, 'modified', 0),
      untracked = json_number(object, 'untracked', 0),
      conflicted = json_number(object, 'conflicted', 0),
      stash = json_number(object, 'stash', 0),
      state = json_string(object, 'state', 'error'),
      actions = json_string(object, 'actions', ''),
    }
  end

  local function read_status()
    local content = shared.read_file(status_path)
    if not content then
      return { ok = false, stale = false, error = 'Waiting for the first git status update', repos = {} }
    end
    local repos = {}
    for _, object in ipairs(shared.json_array_objects(content, 'repos')) do
      table.insert(repos, parse_repo_object(object))
    end
    return {
      ok = json_bool(content, 'ok'),
      stale = json_bool(content, 'stale'),
      error = json_string(content, 'error', ''),
      repos = repos,
    }
  end

  -- The worst thing true of a repository, as status text and severity. The
  -- order follows the fetcher's own severity ranking with the Actions result
  -- folded in: a failed run outranks every working-tree state but a conflict.
  -- Nil means the repository is settled and collapses to a single line.
  local function verdict(repo)
    if not repo.ok or repo.state == 'error' then return 'Error', 'danger' end
    if repo.state == 'conflict' then return 'Conflicts', 'danger' end
    if repo.actions == 'fail' then return 'CI failed', 'danger' end
    if repo.state == 'detached' then return 'Detached', 'caution' end
    if repo.state == 'behind' then return 'Behind ' .. repo.behind, 'caution' end
    if repo.state == 'dirty' then return 'Dirty', 'ink' end
    if repo.state == 'stash' then return 'Stashed', 'ink' end
    if repo.state == 'ahead' then return 'Ahead ' .. repo.ahead, 'ink' end
    if repo.actions == 'run' then return 'CI running', 'ink' end
    return nil, nil
  end

  local function counts_of(repo)
    if not repo.ok then return {repo.error ~= '' and repo.error or 'Unavailable'} end
    local counts = {}
    for _, pair in ipairs({{'staged', ' staged'}, {'modified', ' modified'}, {'untracked', ' new'},
      {'conflicted', ' conflicted'}, {'ahead', ' ahead'}, {'behind', ' behind'}, {'stash', ' stashed'}}) do
      if repo[pair[1]] > 0 then counts[#counts + 1] = string.format('%.0f', repo[pair[1]]) .. pair[2] end
    end
    return counts
  end

  local function is_white_count(token)
    return token:match('^%d+ modified$') ~= nil or token:match('^%d+ new$') ~= nil
  end

  local function token_runs(tokens, white_color)
    local runs = {}
    for _, token in ipairs(tokens) do
      local color = is_white_count(token) and (white_color or ui.ink) or ui.muted
      if #runs > 0 and runs[#runs].color == color then
        runs[#runs].text = runs[#runs].text .. ', ' .. token
      else
        if #runs > 0 then runs[#runs].text = runs[#runs].text .. ',' end
        runs[#runs + 1] = {text = token, color = color}
      end
    end
    return runs
  end

  local function draw_runs_right(cr, runs, right, baseline)
    local space_w = ui.width(cr, ' ', 14, true)
    local cur_right = right
    for i = #runs, 1, -1 do
      local run = runs[i]
      if i < #runs then cur_right = cur_right - space_w end
      local w = ui.text(cr, run.text, cur_right, baseline,
        {size = 14, mono = true, color = run.color, align = 'right', width = cur_right})
      cur_right = cur_right - w
    end
  end

  local function draw_runs_left(cr, runs, baseline, max_width)
    local x = dot_indent
    local space_w = ui.width(cr, ' ', 14, true)
    for index, run in ipairs(runs) do
      if index > 1 then x = x + space_w end
      local w = ui.text(cr, run.text, x, baseline,
        {size = 14, mono = true, color = run.color, width = max_width and math.max(0, max_width - x) or nil})
      x = x + w
    end
  end

  local function layout_row(cr, row, width)
    local layout = {branch = '', counts = '', tokens = {}, count_lines = {},
      presence_width = 0, branch_width = 0, counts_width = 0, pitch = settled_pitch}
    local function measure(text) return ui.width(cr, text, 14, true) end
    if row.repo then
      layout.label, layout.kind = verdict(row.repo)
      if row.repo.ok and (layout.label or not default_branches[row.repo.branch]) then
        layout.branch = row.repo.branch
      end
      layout.tokens = counts_of(row.repo)
      if layout.label == 'Dirty' then
        -- Working-tree counts say more than the word, when they fit beside the name.
        local changes, rest = {}, {}
        for _, token in ipairs(layout.tokens) do
          local list = (is_white_count(token) or token:match(' staged$')) and changes or rest
          list[#list + 1] = token
        end
        local text = table.concat(changes, ', ')
        local name_width = math.min(width * 0.4, ui.width(cr, row.name, 16, false, 'medium'))
        if text ~= '' and dot_indent + name_width + 12 + ui.width(cr, text, 14, false, 'medium') <= width then
          layout.label, layout.tokens = text, rest
        end
      end
    elseif row.login then
      layout.label, layout.kind = 'Unknown remote', 'danger'
    elseif row.error then
      layout.label, layout.kind, layout.tokens = 'Unavailable', 'danger', {row.error}
    end
    local icon_count = #row.devices + (row.cv and 1 or 0)
    local pw = icon_count * icon_size + math.max(0, icon_count - 1) * icon_gap
    layout.presence_width = pw
    layout.counts = table.concat(layout.tokens or {}, ', ')
    layout.counts_width = measure(layout.counts)
    local available = width - (layout.label and dot_indent or 0)
    local quiet_branch_space = math.min(width * 0.5, available - 96) - pw - (pw > 0 and 8 or 0)
    layout.expanded = layout.label and not row.login
      or pw > available * 0.5 or (layout.branch ~= '' and quiet_branch_space < 48)
    if layout.expanded then
      layout.pitch = busy_pitch
      local branch_min = layout.branch ~= '' and 48 or 0
      layout.presence_below = pw > 0 and (pw > width * 0.46
        or layout.counts_width + pw + branch_min + 24 > available)
      local detail_width = available - (pw > 0 and not layout.presence_below and pw + 12 or 0)
      if layout.counts_width + branch_min + 12 > detail_width and #layout.tokens > 1 then
        -- Preserve complete counts when all of them cannot share the branch's
        -- line. Wrap count tokens, never the status text or presence values.
        layout.presence_below = pw > 0
        local line = ''
        local line_tokens = {}
        for _, token in ipairs(layout.tokens) do
          local next_line = line == '' and token or line .. ', ' .. token
          if line ~= '' and measure(next_line) > available then
            layout.count_lines[#layout.count_lines + 1] = line_tokens
            line_tokens = {token}
            line = token
          else
            line_tokens[#line_tokens + 1] = token
            line = next_line
          end
        end
        if #line_tokens > 0 then layout.count_lines[#layout.count_lines + 1] = line_tokens end
        layout.counts = ''
        layout.counts_width = 0
        detail_width = available
        layout.pitch = layout.pitch + line_pitch * #layout.count_lines
      end
      layout.branch_width = math.max(0, math.min(width * 0.62,
        detail_width - layout.counts_width - (layout.counts_width > 0 and 12 or 0)))
      if layout.presence_below then layout.pitch = layout.pitch + 18 end
    else
      layout.branch_width = math.max(0, quiet_branch_space)
      -- Nothing but a name to show: it joins the closing line of names.
      layout.plain = layout.branch == '' and pw == 0
    end
    return layout
  end

  local function draw_presence(cr, row, right, baseline)
    local icon_y = baseline - 11
    if row.cv then
      -- CodeView identity and state use neutral ink.
      ui.icon(cr, row.cv.running and 'eye' or 'eye-closed', right - icon_size, icon_y, icon_size, ui.muted)
      right = right - icon_size - icon_gap
    end
    for index = #row.devices, 1, -1 do
      ui.icon(cr, row.devices[index].glyph, right - icon_size, icon_y, icon_size, ui.muted)
      right = right - icon_size - icon_gap
    end
  end

  local function draw_row(cr, row, layout, width, y)
    local name_right, left = width, layout.label and dot_indent or 0
    if layout.label then
      -- Ordinary unfinished work is live, not wrong.
      ui.circle(cr, 5, y + 11, 4.5, layout.kind == 'ink' and ui.accent or ui[layout.kind])
      name_right = width - ui.status(cr, layout.label, width, y + 16, layout.kind, {right = true}) - 12
    elseif not layout.expanded then
      draw_presence(cr, row, width, y + 16)
      name_right = width - layout.presence_width - (layout.presence_width > 0 and 8 or 0)
      if layout.branch ~= '' then
        name_right = name_right - ui.text(cr, layout.branch, name_right, y + 16,
          {size = 14, mono = true, color = ui.faint, align = 'right', width = layout.branch_width}) - 8
      end
    end
    ui.text(cr, row.name, left, y + 16, {size = layout.label and 16 or 15, bold = 'medium',
      color = layout.label and ui.ink or ui.muted, width = name_right - left})
    if not layout.expanded then return end
    local detail_right = width
    if layout.presence_width > 0 and not layout.presence_below then
      draw_presence(cr, row, width, y + 34)
      detail_right = width - layout.presence_width - 12
    end
    if layout.branch ~= '' then
      ui.text(cr, layout.branch, left, y + 34,
        {size = 14, mono = true, color = ui.muted, width = layout.branch_width})
    end
    if layout.counts ~= '' then
      local runs = token_runs(layout.tokens)
      draw_runs_right(cr, runs, detail_right, y + 34)
    end
    local baseline = y + 34
    for _, line_tokens in ipairs(layout.count_lines) do
      baseline = baseline + 18
      local runs = token_runs(line_tokens)
      draw_runs_left(cr, runs, baseline, width)
    end
    if layout.presence_below then draw_presence(cr, row, width, baseline + 18) end
  end

  -- Settled names run on as text instead of each taking a row.
  local function place_names(cr, names, width)
    local placed, x, line = {}, 0, 1
    for index, name in ipairs(names) do
      local name_width = ui.width(cr, name, 14)
      local comma = index < #names and ui.width(cr, ', ', 14) or 0
      if x > 0 and x + name_width + comma > width then x, line = 0, line + 1 end
      placed[index] = {name = name, x = x, line = line, width = math.min(name_width, width - x - comma)}
      x = x + name_width + comma
    end
    return placed, #names > 0 and line or 0
  end

  local function draw_heading(cr, open, total, width)
    local x = ui.text(cr, tostring(open > 0 and open or total), 0, 26, {size = 34, mono = true, bold = true, color = ui.ink}) + 6
    ui.text(cr, open == 0 and 'all settled' or open == 1 and 'needs attention' or 'need attention', x, 26,
      {size = 18, mono = true, color = ui.muted})
    if open > 0 then
      ui.text(cr, 'of ' .. total, width, 26, {size = 16, mono = true, color = ui.muted, align = 'right'})
    end
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local state = read_status()
      local sessions = presence.read()
      local rows = presence.join(state.repos, sessions)
      if #state.repos == 0 and not state.ok then
        table.insert(rows, 1, {name = 'Git', error = state.error, devices = {}})
      end
      if not sessions.ok then
        rows[#rows + 1] = {name = 'Sessions', error = sessions.error, devices = {}}
      end
      if #rows == 0 then
        ui.text(cr, 'No repositories', 0, 16, {size = 15, color = ui.muted})
        return
      end
      -- Open work first, then quiet rows with something to show, then bare names.
      local busy, quiet, names, open = {}, {}, {}, 0
      local top = #state.repos > 0 and heading_height or 0
      local total_height = top
      for _, row in ipairs(rows) do
        local layout = layout_row(cr, row, width)
        if layout.plain then names[#names + 1] = row.name
        else
          local list = layout.label and busy or quiet
          list[#list + 1] = {row = row, layout = layout}
          total_height = total_height + layout.pitch
          if layout.label and row.repo then open = open + 1 end
        end
      end
      for _, entry in ipairs(quiet) do busy[#busy + 1] = entry end
      local placed, lines = place_names(cr, names, width)
      total_height = total_height + lines * line_pitch + (lines > 0 and 4 or 0)
      -- Grow through the reserved rail at the normal size, then shrink the
      -- complete list together when needed. Never drop a repository as its
      -- status or session presence changes between draws.
      local available = math.max(1, height - (state.stale and 16 or 0))
      local scale = math.min(1, available / total_height)
      if scale < 1 then
        cairo_save(cr)
        cairo_scale(cr, scale, scale)
      end
      if top > 0 then draw_heading(cr, open, #state.repos, width / scale) end
      local y = top
      for _, entry in ipairs(busy) do
        draw_row(cr, entry.row, entry.layout, width / scale, y)
        y = y + entry.layout.pitch
      end
      for index, name in ipairs(placed) do
        local baseline = y + name.line * line_pitch
        local x = name.x + ui.text(cr, name.name, name.x, baseline, {size = 14, color = ui.muted, width = name.width})
        if index < #placed then ui.text(cr, ',', x, baseline, {size = 14, color = ui.muted}) end
      end
      if scale < 1 then cairo_restore(cr) end
      if state.stale then ui.footer(cr, 'Stale cache', width, height, ui.caution) end
    end)
  end
  return {draw = draw}
end
