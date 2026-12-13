return function(shared, repo_root)
  local ui = shared.ui
  local five_hour_window_seconds, weekly_window_seconds, pace_threshold = 18000, 604800, 10
  local codex_usage_path = repo_root .. '/cache/codex-usage.json'
  local codex_usage_tsv_path = repo_root .. '/cache/codex-usage-render.tsv'
  local claude_usage_tsv_path = repo_root .. '/cache/claude-usage-render.tsv'
  local cursor_usage_tsv_path = repo_root .. '/cache/cursor-usage-render.tsv'
  local gemini_usage_tsv_path = repo_root .. '/cache/gemini-usage-render.tsv'
  local grok_usage_tsv_path = repo_root .. '/cache/grok-usage-render.tsv'
  local opencode_usage_tsv_path = repo_root .. '/cache/opencode-usage-render.tsv'
  local commandcode_usage_tsv_path = repo_root .. '/cache/commandcode-usage-render.tsv'
  local backblaze_usage_tsv_path = repo_root .. '/cache/backblaze-usage-render.tsv'
  local usage_history_path = repo_root .. '/cache/rate-limit-usage-history.tsv'
  -- Local day boundary for the bar split. Must match scripts/fetch_common.py.
  local day_start_hour = 5
  local function account_is_stale(account)
    if account.stale then return true end
    if account.freshness then
      local observed = account.observed_at or 0
      local age = os.time() - observed
      if account.freshness ~= 'fresh' or observed <= 0 or age < 0
        or age > math.min(300, account.max_age_seconds or 300) then return true end
      for _, window in ipairs(account.windows or {}) do
        local reset = window.reset_at_epoch or 0
        if reset > 0 and reset <= os.time() then return true end
      end
    end
    return false
  end

  local function seconds_until_reset(window)
    if window.reset_at_epoch and window.reset_at_epoch > 0 then
      return math.max(0, window.reset_at_epoch - os.time())
    end
    return math.max(0, window.reset_after_seconds or 0)
  end

  local function normalized_window_label(window)
    local label = string.lower(window.label or '')
    if label == 'auto' or label == 'api' or label == 'included' or label == 'incl' or label == 'reserve' or label == 'argon'
       or label == 'opus' or label == 'claude'
       or label:find('^gemini%-') or label:find('^other%-') or label:find('^3p%-')
       or label:find('^argon%-') or label:find('^opus%-') or label:find('^claude%-') then
      return label
    end

    local win_seconds = window.window_seconds or 0
    local reset_seconds = seconds_until_reset(window)

    if win_seconds >= 20 * 86400 or reset_seconds > 8 * 86400 then
      return 'monthly'
    end
    if (label == 'monthly' or label == 'month') and win_seconds > 0 and win_seconds <= 8 * 86400 and reset_seconds <= 8 * 86400 then
      return 'weekly'
    end
    if label == '5h' and reset_seconds > 86400 then
      return 'weekly'
    end
    return label
  end

  local function window_duration(window)
    if window.window_seconds and window.window_seconds > 0 then
      return window.window_seconds
    end
    -- Nullable durations in the consumer contract do not imply a 5h window.
    if window.source_name and window.source_name ~= '' then return 0 end
    local norm = normalized_window_label(window)
    if norm == 'weekly' or norm == 'reserve' or norm == 'argon' or norm:find('weekly', 1, true) then
      return weekly_window_seconds
    end
    if norm == 'monthly' then
      return 31 * 86400
    end
    if norm == 'daily' then
      return 86400
    end
    return five_hour_window_seconds
  end

  local function unescape_tsv(value)
    local output = {}
    local index = 1

    while index <= #value do
      local character = value:sub(index, index)
      if character == '\\' and index < #value then
        local next_character = value:sub(index + 1, index + 1)
        if next_character == 't' then
          table.insert(output, '\t')
        elseif next_character == 'n' then
          table.insert(output, ' ')
        elseif next_character == '\\' then
          table.insert(output, '\\')
        else
          table.insert(output, next_character)
        end
        index = index + 2
      else
        table.insert(output, character)
        index = index + 1
      end
    end

    return table.concat(output)
  end

  local function split_tsv(line)
    local fields = {}
    for field in (line .. '\t'):gmatch('(.-)\t') do
      table.insert(fields, unescape_tsv(field))
    end
    return fields
  end

  -- A reported count of zero is still a count. Missing, blank, and malformed
  -- values stay unknown so the row does not invent "no resets left".
  local function banked_resets(value)
    local count = tonumber(value)
    if count and count >= 0 and count == math.floor(count) then
      return count
    end
    return nil
  end

  local default_account_columns = {
    label = 2,
    planType = 3,
    isSelected = 4,
    ok = 5,
    error = 6,
    staleCache = 7,
    accountId = 8,
    observedAt = 9,
    maxAgeSeconds = 10,
    freshness = 11,
    rateLimitResetsAvailable = 12,
  }
  local default_bar_columns = {
    account = 2,
    planType = 3,
    isSelected = 4,
    window = 5,
    usedPercent = 6,
    remainingPercent = 7,
    resetsAt = 8,
    resetAtEpoch = 9,
    resetAfterSeconds = 10,
    windowSeconds = 11,
    accountId = 12,
    sourceName = 13,
    displayLabel = 14,
  }

  local function parse_column_map(spec)
    local columns = {}
    local index = 2
    for name in (spec .. ','):gmatch('(.-),') do
      if name ~= '' then
        columns[name] = index
      end
      index = index + 1
    end
    return columns
  end

  local function column_value(fields, columns, name)
    local index = columns[name]
    return index and fields[index] or nil
  end

  local function read_usage_tsv(path, provider)
    local content = shared.read_file(path)
    if not content then
      return nil
    end

    local usage = {
      ok = false,
      error = '',
      accounts = {},
    }
    local account_index = {}
    local account_columns = default_account_columns
    local bar_columns = default_bar_columns

    for line in content:gmatch('[^\r\n]+') do
      local fields = split_tsv(line)
      local row_type = fields[1]

      if row_type == 'meta' then
        for index = 2, #fields, 2 do
          local key = fields[index]
          local value = fields[index + 1] or ''
          if key == 'ok' then
            usage.ok = value == '1'
          elseif key == 'error' then
            usage.error = value
          elseif key == 'accountColumns' and value ~= '' then
            account_columns = parse_column_map(value)
          elseif key == 'barColumns' and value ~= '' then
            bar_columns = parse_column_map(value)
          end
        end
      elseif row_type == 'account' then
        local label = column_value(fields, account_columns, 'label') or ''
        local account_id = column_value(fields, account_columns, 'accountId')
        local key = account_id ~= nil and account_id ~= '' and account_id or label
        if label ~= '' and not account_index[key] then
          account_index[key] = {
            label = label,
            provider = provider,
            plan_type = column_value(fields, account_columns, 'planType') or '',
            is_selected = column_value(fields, account_columns, 'isSelected') == '1',
            ok = column_value(fields, account_columns, 'ok') == '1',
            error = column_value(fields, account_columns, 'error') or '',
            stale = column_value(fields, account_columns, 'staleCache') == '1',
            account_id = account_id,
            observed_at = tonumber(column_value(fields, account_columns, 'observedAt')),
            max_age_seconds = tonumber(column_value(fields, account_columns, 'maxAgeSeconds')),
            freshness = column_value(fields, account_columns, 'freshness'),
            resets_available = banked_resets(
              column_value(fields, account_columns, 'rateLimitResetsAvailable')
            ),
            windows = {},
          }
          table.insert(usage.accounts, account_index[key])
        end
      elseif row_type == 'bar' then
        local label = column_value(fields, bar_columns, 'account') or ''
        local bar_account_id = column_value(fields, bar_columns, 'accountId')
        local key = bar_account_id ~= nil and bar_account_id ~= '' and bar_account_id or label
        if label ~= '' then
          if not account_index[key] then
            account_index[key] = {
              label = label,
              provider = provider,
              plan_type = column_value(fields, bar_columns, 'planType') or '',
              is_selected = column_value(fields, bar_columns, 'isSelected') == '1',
              ok = true,
              error = '',
              stale = false,
              windows = {},
            }
            table.insert(usage.accounts, account_index[key])
          end

          local raw_label = column_value(fields, bar_columns, 'window') or ''
          local source_name = column_value(fields, bar_columns, 'sourceName')
          local display_label = column_value(fields, bar_columns, 'displayLabel')
          local reset_at_epoch = tonumber(column_value(fields, bar_columns, 'resetAtEpoch')) or 0
          local reset_after_seconds = tonumber(
            column_value(fields, bar_columns, 'resetAfterSeconds')
          ) or 0
          table.insert(account_index[key].windows, {
            label = normalized_window_label({
              label = raw_label,
              reset_at_epoch = reset_at_epoch,
              reset_after_seconds = reset_after_seconds,
            }),
            raw_label = source_name ~= nil and source_name ~= '' and source_name or raw_label,
            source_name = source_name,
            display_label = display_label ~= '' and display_label or nil,
            used_percent = tonumber(column_value(fields, bar_columns, 'usedPercent')) or 0,
            remaining_percent = tonumber(column_value(fields, bar_columns, 'remainingPercent')) or 0,
            resets_at = column_value(fields, bar_columns, 'resetsAt') or '',
            reset_at_epoch = reset_at_epoch,
            reset_after_seconds = reset_after_seconds,
            window_seconds = tonumber(column_value(fields, bar_columns, 'windowSeconds')) or 0,
          })
        end
      end
    end

    return usage
  end

  local function read_codex_usage_tsv()
    return read_usage_tsv(codex_usage_tsv_path, 'Codex')
  end

  local function read_claude_usage_tsv()
    return read_usage_tsv(claude_usage_tsv_path, 'Claude')
  end

  local function read_cursor_usage_tsv()
    return read_usage_tsv(cursor_usage_tsv_path, 'Cursor')
  end

  local function read_gemini_usage_tsv()
    return read_usage_tsv(gemini_usage_tsv_path, 'Gemini')
  end

  local function read_grok_usage_tsv()
    return read_usage_tsv(grok_usage_tsv_path, 'Grok')
  end

  local function read_opencode_usage_tsv()
    return read_usage_tsv(opencode_usage_tsv_path, 'OpenCode')
  end

  local function read_commandcode_usage_tsv()
    return read_usage_tsv(commandcode_usage_tsv_path, 'CommandCode')
  end

  local function read_backblaze_usage_tsv()
    return read_usage_tsv(backblaze_usage_tsv_path, 'Backblaze')
  end

  local function read_codex_usage_json()
    local content = shared.read_file(codex_usage_path)
    if not content then
      return nil
    end

    local ok = shared.json_boolean(content, 'ok', false)
    local error_message = shared.json_string(content, 'error', '')
    local accounts = {}
    local account_index = {}

    local function parse_window(object, label_key)
      local label = shared.json_string(object, label_key, nil)
      if not label then
        return nil
      end
      local used_percent = shared.json_number(object, 'usedPercent', 0)
      local reset_at_epoch = shared.json_number(object, 'resetAtEpoch', 0)
      local reset_after_seconds = shared.json_number(object, 'resetAfterSeconds', 0)
      return {
        label = normalized_window_label({
          label = label,
          reset_at_epoch = reset_at_epoch,
          reset_after_seconds = reset_after_seconds,
        }),
        raw_label = shared.json_string(object, 'sourceName', label),
        source_name = shared.json_string(object, 'sourceName', nil),
        used_percent = used_percent,
        remaining_percent = shared.json_number(
          object,
          'remainingPercent',
          math.max(0, 100 - used_percent)
        ),
        resets_at = shared.json_string(object, 'resetsAt', ''),
        reset_at_epoch = reset_at_epoch,
        reset_after_seconds = reset_after_seconds,
        window_seconds = shared.json_number(object, 'windowSeconds', 0),
      }
    end

    -- Current cache shape: account records own nested window arrays.  Keeping
    -- account-level stale/error state makes the JSON fallback behave the same
    -- as the render TSV when that derived cache has not been written yet.
    for _, object in ipairs(shared.json_array_objects(content, 'accounts')) do
      local label = shared.json_string(object, 'label', nil)
      if label then
        local account = {
          label = label,
          provider = 'Codex',
          plan_type = shared.json_string(object, 'planType', ''),
          is_selected = shared.json_boolean(object, 'isSelected', false),
          account_id = shared.json_string(object, 'freshness', nil) ~= nil
            and shared.json_string(object, 'accountId', nil) or nil,
          observed_at = shared.json_number(object, 'observedAt', 0),
          max_age_seconds = shared.json_number(object, 'maxAgeSeconds', 300),
          freshness = shared.json_string(object, 'freshness', nil),
          resets_available = banked_resets(shared.json_number(object, 'rateLimitResetsAvailable', nil)),
          ok = shared.json_boolean(object, 'ok', false),
          error = shared.json_string(object, 'error', ''),
          stale = shared.json_boolean(object, 'staleCache', false) or shared.json_boolean(object, 'stale', false),
          windows = {},
        }
        for _, window_object in ipairs(shared.json_array_objects(object, 'windows')) do
          local window = parse_window(window_object, 'label')
          if window then
            table.insert(account.windows, window)
          end
        end
        account_index[label] = account
        table.insert(accounts, account)
      end
    end

    -- Compatibility with the older flattened `bars` cache shape.
    if #accounts == 0 then
      for _, object in ipairs(shared.json_array_objects(content, 'bars')) do
        local label = shared.json_string(object, 'account', nil)
        local window = parse_window(object, 'window')
        if label and window then
          if not account_index[label] then
            account_index[label] = {
              label = label,
              provider = 'Codex',
              plan_type = shared.json_string(object, 'planType', ''),
              is_selected = shared.json_boolean(object, 'isSelected', false),
              ok = shared.json_boolean(object, 'ok', true),
              error = shared.json_string(object, 'error', ''),
              stale = shared.json_boolean(object, 'stale', false),
              windows = {},
            }
            table.insert(accounts, account_index[label])
          elseif shared.json_boolean(object, 'isSelected', false) then
            account_index[label].is_selected = true
          end
          table.insert(account_index[label].windows, window)
        end
      end
    end

    return {
      ok = ok,
      error = error_message,
      accounts = accounts,
    }
  end

  local function plan_sort_rank(account)
    local provider = string.lower(account.provider or '')
    if provider == 'codex' then
      return 0
    elseif provider == 'gemini' then
      return 5
    elseif provider == 'claude' then
      return 10
    elseif provider == 'cursor' then
      return 20
    elseif provider == 'opencode' then
      return 30
    elseif provider == 'backblaze' then
      return 32
    elseif provider == 'grok' then
      return 35
    elseif provider == 'commandcode' then
      return 39
    end

    return 40
  end

  local function is_free_account(account)
    return string.lower(account.plan_type or '') == 'free'
  end


  local function sort_accounts(accounts)
    for index, account in ipairs(accounts or {}) do
      account.original_index = index
    end

    table.sort(accounts, function(left, right)
      local left_rank = plan_sort_rank(left)
      local right_rank = plan_sort_rank(right)
      if left_rank == right_rank then
        local left_label = string.lower(left.label or '')
        local right_label = string.lower(right.label or '')
        if left_label ~= right_label then
          return left_label < right_label
        end
        return (left.original_index or 0) < (right.original_index or 0)
      end
      return left_rank < right_rank
    end)
  end

  local function read_ai_usage()
    local codex_usage = read_codex_usage_tsv() or read_codex_usage_json()
    local cursor_usage = read_cursor_usage_tsv()
    local gemini_usage = read_gemini_usage_tsv()
    local usage = {
      ok = false,
      error = '',
      accounts = {},
    }

    if codex_usage then
      usage.ok = usage.ok or codex_usage.ok
      usage.error = codex_usage.error or ''
      for _, account in ipairs(codex_usage.accounts or {}) do
        account.provider = account.provider or 'Codex'
        table.insert(usage.accounts, account)
      end
    end

    if cursor_usage then
      usage.ok = usage.ok or cursor_usage.ok
      if usage.error == '' then
        usage.error = cursor_usage.error or ''
      end
      for _, account in ipairs(cursor_usage.accounts or {}) do
        account.provider = account.provider or 'Cursor'
        table.insert(usage.accounts, account)
      end
    end

    if gemini_usage then
      usage.ok = usage.ok or gemini_usage.ok
      if usage.error == '' then
        usage.error = gemini_usage.error or ''
      end
      for _, account in ipairs(gemini_usage.accounts or {}) do
        account.provider = account.provider or 'Gemini'
        table.insert(usage.accounts, account)
      end
    end

    local opencode_usage = read_opencode_usage_tsv()
    if opencode_usage then
      usage.ok = usage.ok or opencode_usage.ok
      if usage.error == '' then
        usage.error = opencode_usage.error or ''
      end
      for _, account in ipairs(opencode_usage.accounts or {}) do
        account.provider = account.provider or 'OpenCode'
        table.insert(usage.accounts, account)
      end
    end

    local backblaze_usage = read_backblaze_usage_tsv()
    if backblaze_usage then
      usage.ok = usage.ok or backblaze_usage.ok
      if usage.error == '' then
        usage.error = backblaze_usage.error or ''
      end
      for _, account in ipairs(backblaze_usage.accounts or {}) do
        account.provider = account.provider or 'Backblaze'
        table.insert(usage.accounts, account)
      end
    end

    if usage then
      sort_accounts(usage.accounts)
    end
    return usage
  end

  local function format_reset(seconds)
    if seconds <= 0 then
      return 'wait'
    end

    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)

    if days > 0 then
      return string.format('%dd %dh', days, hours)
    end
    if hours > 0 then
      return string.format('%dh %02dm', hours, minutes)
    end
    return string.format('%dm', minutes)
  end

  local function format_window_span(seconds)
    if seconds >= 86400 then
      return string.format('%dd', math.floor(seconds / 86400))
    end
    if seconds >= 3600 then
      return string.format('%dh', math.floor(seconds / 3600))
    end
    return string.format('%dm', math.floor(seconds / 60))
  end

  -- Nothing used and no countdown left means the window has not started rather
  -- than run out: a rolling window nobody has touched carries no reset at all,
  -- so its remaining seconds read zero from the very beginning.
  local function window_has_not_started(window)
    if not window or (window.used_percent or 0) > 0 then
      return false
    end
    return seconds_until_reset(window) <= 0
  end

  local function format_window_countdown(window)
    if window.source_name and window.source_name ~= '' and (window.reset_at_epoch or 0) <= 0
       and ((window.used_percent or 0) > 0 or window_duration(window) <= 0) then return '—' end
    if window_has_not_started(window) then
      return format_window_span(window_duration(window))
    end
    return format_reset(seconds_until_reset(window))
  end

  local function find_weekly_window(account)
    for _, window in ipairs(account.windows or {}) do
      if normalized_window_label(window) == 'weekly' then
        return window
      end
    end
    return nil
  end

  local function find_monthly_window(account)
    for _, window in ipairs(account.windows or {}) do
      if normalized_window_label(window) == 'monthly' then
        return window
      end
    end
    return nil
  end

  local function find_five_hour_window(account)
    for _, window in ipairs(account.windows or {}) do
      if normalized_window_label(window) == '5h' then
        return window
      end
    end
    return nil
  end

  local function remaining_for_pace(window, window_seconds)
    -- A window that has not started has its whole span still ahead of it, so
    -- its zero countdown must not read as fully elapsed and pin the tick to
    -- the right edge.
    if window_has_not_started(window) then
      return window_seconds
    end

    -- Unused sliding resets report remaining == full duration at fetch time.
    -- Live epoch countdown would otherwise make expected > 0 a few seconds later
    -- and draw a left-edge tick on a window that has not actually started.
    local snapshot_remaining = tonumber(window.reset_after_seconds) or 0
    if snapshot_remaining >= window_seconds then
      return window_seconds
    end
    return seconds_until_reset(window)
  end

  local function calculate_window_pace(window, window_seconds)
    if not window or window_seconds <= 0 then
      return nil
    end
    if window.source_name and window.source_name ~= ''
       and (window.reset_at_epoch or 0) <= 0 and (window.used_percent or 0) > 0 then
      return nil
    end

    local elapsed_seconds = window_seconds - remaining_for_pace(window, window_seconds)
    local expected = shared.clamp((elapsed_seconds / window_seconds) * 100, 0, 100)
    local actual = shared.clamp(window.used_percent, 0, 100)
    local delta = actual - expected
    local state = 'neutral'

    if delta >= pace_threshold then
      state = 'over'
    elseif expected >= pace_threshold and delta <= -pace_threshold then
      state = 'under'
    end

    return {
      expected = expected,
      actual = actual,
      delta = delta,
      state = state,
    }
  end

  local function provider_name(account)
    return string.lower(account.provider or 'codex')
  end

  local function account_shows_pace(accounts, account)
    return not account_is_stale(account)
  end

  local function window_reset_has_passed(window)
    -- Only absolute reset timestamps can prove a cached window is over.
    if window.reset_at_epoch and window.reset_at_epoch > 0 then
      return window.reset_at_epoch <= os.time()
    end
    return false
  end

  local function window_needs_refresh(account, window)
    -- Placeholder bars stand in for an account with no cached sample at all.
    if window.needs_refresh then
      return true
    end

    -- Every expired/stale account: keep cached fill and reset until that
    -- window's reset time has already passed.
    return account_is_stale(account) and window_reset_has_passed(window)
  end

  local function account_has_filled_bar(account, wins)
    for _, window in ipairs(wins or {}) do
      if not window_needs_refresh(account, window) and (window.used_percent or 0) >= 100 then
        return true
      end
    end
    return false
  end

  local function account_has_caution_bar(account, wins)
    if provider_name(account) ~= 'backblaze' then
      return false
    end
    for _, window in ipairs(wins or {}) do
      local pct = window.used_percent or 0
      if not window_needs_refresh(account, window) and pct >= 80 and pct < 100 then
        return true
      end
    end
    return false
  end

  local function get_row_windows(account)
    local provider = provider_name(account)
    local windows = account.windows or {}

    if provider == 'grok' or provider == 'backblaze' then
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == 'monthly' then return { w } end
      end
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == 'weekly' then return { w } end
      end
      if windows[1] then return { windows[1] } end
      return {}
    end

    if provider == 'opencode' or provider == 'commandcode' or provider == 'codex' then
      local result = {}
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == '5h' then table.insert(result, w) end
      end
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == 'weekly' then table.insert(result, w) end
      end
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == 'monthly' then table.insert(result, w) end
      end
      for _, w in ipairs(windows) do
        if normalized_window_label(w) == 'reserve' then table.insert(result, w) end
      end
      return result
    end

    if provider == 'gemini' then
      local is_free = is_free_account(account)
      local result = {}
      local seen = {}
      local order = is_free
        and { 'gemini-weekly', 'weekly', 'gemini' }
        or { 'gemini-5h', '5h', 'gemini-weekly', 'weekly', 'gemini', 'argon', 'argon-weekly', 'argon-5h' }
      for _, target in ipairs(order) do
        for _, w in ipairs(windows) do
          if normalized_window_label(w) == target and not seen[w] then
            table.insert(result, w)
            seen[w] = true
          end
        end
      end
      return result
    end

    if provider == 'cursor' and account.account_id then
      local result = {}
      for _, label in ipairs({'api', 'included', 'incl', 'auto'}) do
        for _, window in ipairs(windows) do
          if normalized_window_label(window) == label then result[#result + 1] = window end
        end
      end
      return result
    end

    local first, second
    for _, window in ipairs(windows) do
      local window_label = normalized_window_label(window)
      if provider == 'cursor' and window_label == 'api' then
        if not is_free_account(account) then
          second = window
        end
      elseif provider == 'cursor' and window_label == 'auto' then
        first = window
      elseif window_label == 'weekly' then
        second = window
      elseif not first then
        first = window
      end
    end

    local result = {}
    if first then table.insert(result, first) end
    if second then table.insert(result, second) end
    return result
  end

  local function first_matching_window(windows, targets)
    for _, target in ipairs(targets) do
      for _, window in ipairs(windows) do
        if normalized_window_label(window) == target then
          return window
        end
      end
    end
    return nil
  end

  local function get_gemini_opus_windows(account)
    if provider_name(account) ~= 'gemini' then
      return {}
    end
    local windows = account.windows or {}
    local result = {}
    if is_free_account(account) then
      local weekly = first_matching_window(windows, {
        'opus-weekly', 'claude-weekly', 'other-weekly', '3p-weekly',
        'opus', 'claude', 'other',
      })
      if weekly then
        result[1] = weekly
      end
      return result
    end
    local five = first_matching_window(windows, {
      'opus-5h', 'claude-5h', 'other-5h', '3p-5h',
    })
    local weekly = first_matching_window(windows, {
      'opus-weekly', 'claude-weekly', 'other-weekly', '3p-weekly',
    })
    if five then result[#result + 1] = five end
    if weekly then result[#result + 1] = weekly end
    return result
  end

  local function calculate_provider_average_pace(accounts, provider)
    local provider_lower = string.lower(provider or '')
    local delta_total = 0
    local delta_count = 0

    for _, account in ipairs(accounts or {}) do
      if string.lower(account.provider or '') == provider_lower and not account_is_stale(account) then
        if provider_lower == 'gemini' then
          local acct_delta_total = 0
          local acct_delta_count = 0
          local seen = {}
          for _, window_list in ipairs({get_row_windows(account), get_gemini_opus_windows(account)}) do
            for _, window in ipairs(window_list) do
              if not seen[window] then
                seen[window] = true
                local pace = calculate_window_pace(window, window_duration(window))
                if pace then
                  acct_delta_total = acct_delta_total + pace.delta
                  acct_delta_count = acct_delta_count + 1
                end
              end
            end
          end
          if acct_delta_count > 0 then
            local acct_avg_delta = acct_delta_total / acct_delta_count
            -- Pro Gemini accounts carry 20x the capacity weight of a Free account.
            local weight = string.lower(account.plan_type or '') == 'pro' and 20 or 1
            delta_total = delta_total + acct_avg_delta * weight
            delta_count = delta_count + weight
          end
        elseif provider_lower == 'cursor' or provider_lower == 'grok' then
          local acct_delta_total = 0
          local acct_delta_count = 0
          for _, window in ipairs(get_row_windows(account)) do
            local pace = calculate_window_pace(window, window_duration(window))
            if pace then
              acct_delta_total = acct_delta_total + pace.delta
              acct_delta_count = acct_delta_count + 1
            end
          end
          if acct_delta_count > 0 then
            local acct_avg_delta = acct_delta_total / acct_delta_count
            -- Pro Cursor accounts carry 20x the capacity weight of a Free account.
            local weight = string.lower(account.plan_type or '') == 'pro' and 20 or 1
            delta_total = delta_total + acct_avg_delta * weight
            delta_count = delta_count + weight
          end
        elseif provider_lower == 'codex' then
          -- Prefer weekly, then 5h, then monthly (for free accounts).
          -- Capacity weights: Pro is 400x Free (20x Plus), Plus is 20x Free, Free is 1x.
          local window = find_weekly_window(account) or find_five_hour_window(account) or find_monthly_window(account)
          if window then
            local pace = calculate_window_pace(window, window_duration(window))
            if pace then
              local plan = string.lower(account.plan_type or '')
              local weight = plan == 'pro' and 400 or (plan == 'plus' and 20 or 1)
              delta_total = delta_total + pace.delta * weight
              delta_count = delta_count + weight
            end
          end
        elseif provider_lower == 'opencode' or provider_lower == 'commandcode' or provider_lower == 'backblaze' then
          local monthly = find_monthly_window(account)
          if monthly then
            local pace = calculate_window_pace(monthly, window_duration(monthly))
            if pace then
              delta_total = delta_total + pace.delta
              delta_count = delta_count + 1
            end
          end
        else
          local weekly = find_weekly_window(account) or find_monthly_window(account)
          if weekly then
            local pace = calculate_window_pace(weekly, window_duration(weekly))
            if pace then
              delta_total = delta_total + pace.delta
              delta_count = delta_count + 1
            end
          end
        end
      end
    end

    if delta_count == 0 then
      return nil
    end

    return delta_total / delta_count
  end

  local provider_labels = {Codex='Codex', Claude='Claude', Cursor='Cursor',
    Gemini='Antigravity', Grok='Grok', OpenCode='OpenCode', CommandCode='Cmd',
    Backblaze='Backblaze'}
  local window_labels = {
    ['5h'] = '', weekly = '', monthly = '', month = '',
    reserve = 'Reserve', argon = 'Argon', ['argon-weekly'] = 'Argon', ['argon-5h'] = 'Argon',
    auto = 'Auto', api = 'API', included = 'Incl', incl = 'Incl',
    gemini = '', other = 'Other', opus = '', claude = '',
    ['gemini-5h'] = '', ['gemini-weekly'] = '', ['other-5h'] = 'Other',
    ['other-weekly'] = 'Other', ['3p-weekly'] = 'Other', ['3p-5h'] = 'Other',
    ['opus-5h'] = '', ['opus-weekly'] = '', ['claude-5h'] = '', ['claude-weekly'] = '',
  }

  local function row_height(width) return width < 880 and 24 or 16 end

  -- Pro Gemini has both 5h and weekly pools: stack Gem/Other within each
  -- duration column on a 24px row when both durations have multiple pools.
  -- Free Gemini and single-row horizontal layouts stay on the 16px grid.
  local function gemini_duration_columns(wins)
    local five, week = {}, {}
    for _, window in ipairs(wins or {}) do
      local norm = normalized_window_label(window)
      if norm == 'argon' or norm:find('weekly', 1, true) then
        week[#week + 1] = window
      else
        five[#five + 1] = window
      end
    end
    if #five <= 1 or #week <= 1 then return nil end
    return {five, week}
  end

  local function account_pitch(width, account, wins)
    if width < 560 then
      return math.max(24, #wins * 16 + 4)
    end
    local rh = row_height(width)
    if rh > 16 then return rh end
    if provider_name(account) == 'gemini' and gemini_duration_columns(wins) then
      return 24
    end
    return rh
  end

  -- Most recent local 05:00 at or before `now`. Today for the bar split starts then.
  local function day_start_epoch(now)
    now = now or os.time()
    local parts = os.date('*t', now)
    local start = os.time({
      year = parts.year, month = parts.month, day = parts.day,
      hour = day_start_hour, min = 0, sec = 0,
    })
    if now < start then
      local yesterday = os.date('*t', start - 12 * 3600)
      start = os.time({
        year = yesterday.year, month = yesterday.month, day = yesterday.day,
        hour = day_start_hour, min = 0, sec = 0,
      })
    end
    return start
  end

  local function read_usage_history()
    local content = shared.read_file(usage_history_path)
    if not content or content == '' then
      return {}
    end
    local rows = {}
    for line in content:gmatch('[^\r\n]+') do
      local fields = split_tsv(line)
      if #fields >= 6 then
        rows[#rows + 1] = {
          t = tonumber(fields[1]) or 0,
          provider = fields[2] or '',
          account = fields[3] or '',
          window = fields[4] or '',
          reset = tonumber(fields[5]) or 0,
          used = tonumber(fields[6]) or 0,
        }
      end
    end
    return rows
  end

  -- Used percent already on this same quota window at local 05:00.
  -- A window that opened at or after 05:00 has none. Missing history leaves
  -- the whole fill in the current color.
  local function used_before_today(account, window, history, now)
    local used = shared.clamp(window.used_percent or 0, 0, 100)
    if used <= 0 then
      return 0
    end
    now = now or os.time()
    local day_start = day_start_epoch(now)
    local window_seconds = tonumber(window.window_seconds) or 0
    local reset = tonumber(window.reset_at_epoch) or 0
    if reset > 0 and window_seconds > 0 and (reset - window_seconds) >= day_start then
      return 0
    end
    local provider = provider_name(account)
    local label = window.raw_label or window.label or ''
    local account_label = account.account_id or account.label or ''
    local best_t, best_used = nil, 0
    for _, sample in ipairs(history or {}) do
      if sample.provider == provider
          and sample.account == account_label
          and sample.window == label
          and sample.reset == reset
          and sample.t <= day_start
          and (not best_t or sample.t > best_t) then
        best_t = sample.t
        best_used = sample.used or 0
      end
    end
    if not best_t then
      return 0
    end
    if best_used < 0 then
      best_used = 0
    end
    if best_used > used then
      return used
    end
    return best_used
  end

  -- One quota window: label and countdown on the sides of a flat observed bar
  -- with a derived-color tick at the expected on-pace position.
  -- Fill already consumed at local 05:00 is muted; fill since then keeps the bar color.
  local function draw_window(cr, account, window, x, y, width, show_pace, tall, by, pitch, history, omit_prefix)
    local compact = by ~= nil
    local size = compact and 9 or 11
    local refresh = window_needs_refresh(account, window)
    local raw_used = window.used_percent or 0
    local used = shared.clamp(raw_used, 0, 100)
    local is_backblaze = provider_name(account) == 'backblaze'
    local is_caution = is_backblaze and not refresh and raw_used >= 80 and raw_used < 100
    local norm_label = normalized_window_label(window)
    local name = omit_prefix and '' or window.display_label
    if not omit_prefix and (not name or name == '') then
      name = window_labels[norm_label]
      if name == nil then
        name = window_labels[window.label]
      end
      if name == nil then
        name = window.label or ''
      end
    end
    local count = refresh and 'Refresh' or format_window_countdown(window)
    local color = refresh and ui.caution or raw_used >= 100 and ui.danger or is_caution and ui.caution or ui.accent
    local bar_h = 3
    local offset = math.max(0, math.floor(((pitch or 16) - 16) / 2))
    by = by or (y + 7 + offset)
    local text_y = compact and (by + 4) or (y + 12 + offset)

    local nw = (name ~= '') and ui.width(cr, name, size, true) or 0
    local count_width = ui.width(cr, '00d 00h', size, true)
    local count_x = x + width - count_width
    local gap = compact and 4 or 6
    local bx = (nw > 0) and (x + nw + gap) or x
    local bx2 = count_x - gap
    local bw = math.max(10, bx2 - bx)

    if nw > 0 then
      local label_color = raw_used >= 100 and ui.danger or is_caution and ui.caution or ui.muted
      ui.text(cr, name, x, text_y, {size = size, mono = true, color = label_color})
    end
    local count_color = refresh and ui.caution or ui.muted
    ui.text(cr, count, count_x, text_y, {size = size, mono = true, color = count_color})

    ui.rect(cr, bx, by, bw, bar_h, ui.line, 0)
    if not refresh and used > 0 then
      local prior = used_before_today(account, window, history)
      local prior_w = bw * prior / 100
      local today_w = bw * (used - prior) / 100
      if prior_w > 0 then
        ui.rect(cr, bx, by, prior_w, bar_h, ui.muted, 0)
      end
      if today_w > 0 then
        ui.rect(cr, bx + prior_w, by, today_w, bar_h, color, 0)
      end
    end
    if show_pace and not refresh then
      local pace = calculate_window_pace(window, window_duration(window))
      if pace and pace.expected > 0 then
        local px = math.floor(shared.clamp(bx + bw * pace.expected / 100, bx, bx + bw) + 0.5)
        local is_above_bar = not refresh and used > 0 and pace.expected <= used
        local alpha = is_above_bar and 1.0 or 0.7
        ui.line_between(cr, px + 0.5, by - 1, px + 0.5, by + bar_h + 1, ui.derived, 1, alpha)
      end
    end
  end

  local standard_row_pitch = 16

  local function build_entries(accounts, pitch_width)
    local entries = {}
    for _, account in ipairs(accounts or {}) do
      local windows = get_row_windows(account)
      entries[#entries + 1] = {
        account = account,
        windows = windows,
        pitch = account_pitch(pitch_width, account, windows),
      }
      if provider_name(account) == 'gemini' then
        local opus_windows = get_gemini_opus_windows(account)
        if #opus_windows > 0 then
          entries[#entries + 1] = {
            account = account,
            windows = opus_windows,
            pitch = account_pitch(pitch_width, account, opus_windows),
            companion_mark = 'claude',
          }
        end
      end
    end
    return entries
  end

  local function group_entries(entries)
    local groups = {}
    for _, entry in ipairs(entries) do
      local provider = entry.account.provider
      local group = groups[#groups]
      if not group or group.provider ~= provider then
        group = {
          provider = provider,
          order = #groups + 1,
          entries = {},
          height = 0,
          count = 0,
        }
        groups[#groups + 1] = group
      end
      group.entries[#group.entries + 1] = entry
      group.height = group.height + entry.pitch
      group.count = group.count + 1
    end
    return groups
  end

  local function side_measure(side, groups)
    local height, count, order_score = 0, 0, 0
    for order, group in ipairs(groups) do
      local slice = side[order]
      if slice then
        for index = slice.first, slice.last do
          height = height + group.entries[index].pitch
        end
        count = count + slice.last - slice.first + 1
        order_score = order_score + order
      end
    end
    return height, count, order_score
  end

  local function make_candidate(left, right, groups, height)
    local left_height, left_count, left_order = side_measure(left, groups)
    local right_height, right_count = side_measure(right, groups)
    return {
      left = left,
      right = right,
      left_height = left_height,
      right_height = right_height,
      left_count = left_count,
      right_count = right_count,
      overflow = math.max(0, left_height - height) + math.max(0, right_height - height),
      imbalance = math.abs(left_height - right_height),
      row_difference = math.abs(left_count - right_count),
      left_is_taller = left_height >= right_height,
      -- Prefer keeping earlier canonical providers in the left column so
      -- equivalent assignments do not swap sides between refreshes.
      order_score = left_order,
    }
  end

  local function candidate_is_better(candidate, best)
    if not best then return true end
    if candidate.overflow ~= best.overflow then return candidate.overflow < best.overflow end
    if candidate.imbalance ~= best.imbalance then return candidate.imbalance < best.imbalance end
    if candidate.row_difference ~= best.row_difference then
      return candidate.row_difference < best.row_difference
    end
    if candidate.left_is_taller ~= best.left_is_taller then return candidate.left_is_taller end
    if candidate.order_score ~= best.order_score then
      return candidate.order_score < best.order_score
    end
    return false
  end

  -- A compact subset of providers stays ordered on each side. Enumerating the
  -- small provider set is exact and avoids splitting a group unnecessarily.
  local function best_whole_provider_columns(groups, height)
    local best = nil
    local combinations = 2 ^ #groups
    for mask = 1, combinations - 2 do
      -- The earliest canonical provider stays on the left. Mirror assignments
      -- have identical height metrics, so this only fixes orientation.
      if mask % 2 == 1 then
        local left, right = {}, {}
        for order = 1, #groups do
          local bit = math.floor(mask / (2 ^ (order - 1))) % 2
          local side = bit == 1 and left or right
          side[order] = {first = 1, last = groups[order].count}
        end
        local candidate = make_candidate(left, right, groups, height)
        if candidate_is_better(candidate, best) then best = candidate end
      end
    end
    return best
  end

  local function dominant_group(groups)
    local dominant = nil
    for _, group in ipairs(groups) do
      if not dominant or group.height > dominant.height
        or (group.height == dominant.height and group.count > dominant.count)
        or (group.height == dominant.height and group.count == dominant.count
          and group.order < dominant.order) then
        dominant = group
      end
    end
    return dominant
  end

  -- Split one dominant provider into two alphabetically ordered halves while
  -- assigning the remaining whole groups around it.
  local function best_split_provider_columns(groups, split_order, height)
    local split_group = groups[split_order]
    local other_count = #groups - 1
    local assignments = 2 ^ other_count
    local best = nil
    for split_index = 1, split_group.count - 1 do
      for assignment = 0, assignments - 1 do
        local left, right = {}, {}
        local bit_index = 0
        for order, group in ipairs(groups) do
          if order == split_order then
            left[order] = {first = 1, last = split_index}
            right[order] = {first = split_index + 1, last = group.count}
          else
            local bit = math.floor(assignment / (2 ^ bit_index)) % 2
            bit_index = bit_index + 1
            local side = bit == 1 and left or right
            side[order] = {first = 1, last = group.count}
          end
        end
        -- Keep the earliest canonical provider on the left, even when the
        -- dominant group being split sits later in the provider order.
        if not left[1] then left, right = right, left end
        local candidate = make_candidate(left, right, groups, height)
        if candidate_is_better(candidate, best) then best = candidate end
      end
    end
    return best
  end

  local function entries_for_side(side, groups)
    local entries = {}
    for order, group in ipairs(groups) do
      local slice = side[order]
      if slice then
        for index = slice.first, slice.last do
          local entry = group.entries[index]
          entries[#entries + 1] = {
            account = entry.account,
            windows = entry.windows,
            pitch = entry.pitch,
            companion_mark = entry.companion_mark,
          }
        end
      end
    end
    return entries
  end

  local function plan_columns(accounts, pitch_width, height)
    local entries = build_entries(accounts, pitch_width)
    if #entries == 0 then return {}, {} end
    local groups = group_entries(entries)
    if #entries == 1 then
      return entries_for_side({[1] = {first = 1, last = 1}}, groups), {}
    end

    local best = best_whole_provider_columns(groups, height)
    local total_height = 0
    for _, group in ipairs(groups) do total_height = total_height + group.height end

    local split_needed = #groups == 1 and groups[1].count >= 2
    if best then
      if total_height <= 2 * height and best.overflow > 0 then split_needed = true end
      if best.imbalance > 2 * standard_row_pitch then split_needed = true end
    end

    if split_needed then
      local dominant = dominant_group(groups)
      local split = best_split_provider_columns(groups, dominant.order, height)
      if candidate_is_better(split, best) then best = split end
    end

    return entries_for_side(best.left, groups), entries_for_side(best.right, groups)
  end

  -- Pace text baseline for a provider group. The logo is centered 4px above it,
  -- so an odd count lands on the middle row and an even count lands on the
  -- boundary between the two middle rows.
  local function group_mark_baseline(top, bottom)
    return (top + bottom) / 2 + 4
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local history = read_usage_history()
      local usage = read_ai_usage() or {ok=false, accounts={}, error='Waiting for usage data'}
      local accounts = usage.accounts or {}
      if #accounts == 0 then
        ui.callout(cr, 'Unavailable', usage.error or 'Waiting for usage data', 0, 0, width, 'danger')
        return
      end
      local is_two_col = width >= 1200
      local col_w = is_two_col and math.floor(width / 2) or width
      -- One apostrophe per banked reset, drawn immediately after that name.
      -- Zero and unknown counts add none. The name area is the widest of those
      -- name-plus-apostrophe spans, so a gap every row would share is closed
      -- and a shorter name or fewer apostrophes keeps only its own difference.
      local name_gap = 4
      local claude_mark_size = 10
      local claude_mark_pad = 1
      local function reset_marks(account)
        local count = account.resets_available
        if count and count > 0 then return string.rep("'", count) end
        return ''
      end
      local function span_width(value, bold)
        return ui.width(cr, value, 13.5, false, bold)
      end
      local function companion_suffix_width(entry)
        if not entry.companion_mark then return 0 end
        return span_width(' (', nil) + claude_mark_pad + claude_mark_size + claude_mark_pad + span_width(')', nil)
      end
      local function column_name_limit(column)
        -- Fit the rows in this column. A longer name in the other column
        -- must not leave a gap in front of every bar here.
        local limit = 0
        for _, entry in ipairs(column) do
          local account = entry.account
          local marks = reset_marks(account)
          local text = span_width(account.label, nil)
          if marks ~= '' then text = text + span_width(marks, nil) end
          text = text + companion_suffix_width(entry)
          limit = math.max(limit, text)
        end
        return limit
      end
      local pitch_width = is_two_col and math.max(880, col_w) or width

      local function draw_column(column, col_x, col_width, top)
        if #column == 0 then return end
        local narrow = not is_two_col and col_width < 880
        local stacked = narrow and col_width < 560
        local provider_width = col_width < 760 and 56 or 64
        local name_limit = column_name_limit(column)
        local name_width = name_limit + name_gap
        local y = top or 0
        local groups = {}
        for _, entry in ipairs(column) do
          local account = entry.account
          local pitch = entry.pitch
          local wins = entry.windows
          if ui.row then ui.row(cr, col_x, y, col_width, pitch) end
          local name_baseline = y + 12 + math.max(0, math.floor((pitch - 16) / 2))
          local group = groups[#groups]
          if not group or group.provider ~= account.provider then
            groups[#groups + 1] = {provider = account.provider, top = y, bottom = y + pitch}
          else
            group.bottom = y + pitch
          end
          local has_filled_bar = account_has_filled_bar(account, wins)
          local has_caution_bar = account_has_caution_bar(account, wins)
          local name_color = has_filled_bar and ui.danger or has_caution_bar and ui.caution or ui.ink
          local name_x = col_x + provider_width
          local marks_text = reset_marks(account)
          local marks_width = marks_text ~= '' and span_width(marks_text, nil) or 0
          local suffix_width = companion_suffix_width(entry)
          local name_advance = ui.text(cr, account.label, name_x, name_baseline,
            {size = 13.5, color = name_color, width = math.max(0, name_limit - marks_width - suffix_width)})
          local cursor_x = name_x + name_advance
          if marks_text ~= '' then
            cursor_x = cursor_x + ui.text(cr, marks_text, cursor_x, name_baseline,
              {size = 13.5, color = name_color})
          end
          if entry.companion_mark then
            cursor_x = cursor_x + ui.text(cr, ' (', cursor_x, name_baseline,
              {size = 13.5, color = name_color})
            ui.mark(cr, entry.companion_mark, cursor_x + claude_mark_pad + claude_mark_size / 2,
              name_baseline - 4, claude_mark_size, name_color)
            cursor_x = cursor_x + claude_mark_pad + claude_mark_size + claude_mark_pad
            ui.text(cr, ')', cursor_x, name_baseline,
              {size = 13.5, color = name_color})
          end
          local x = col_x + provider_width + name_width
          local bar_area = col_width - (provider_width + name_width)
          local omit_prefix = entry.companion_mark ~= nil
          if #wins == 0 then
            ui.text(cr, 'Retrying: ' .. (account.error ~= '' and account.error or 'No usable windows'),
              x, name_baseline, {size = 12, color = ui.danger, width = bar_area - 8})
          else
            local columns = provider_name(account) == 'gemini' and gemini_duration_columns(wins)
            local show_pace = account_shows_pace(accounts, account)
            if stacked then
              for i, window in ipairs(wins) do
                draw_window(cr, account, window, x, y + 2 + (i - 1) * 16,
                  bar_area - 16, show_pace, false, nil, 16, history, omit_prefix)
              end
            elseif columns and pitch > 18 then
              local ww = bar_area / #columns
              local lines = 1
              for _, group in ipairs(columns) do lines = math.max(lines, #group) end
              local bar_h = 3
              local gap = (pitch - lines * bar_h) / (lines + 1)
              for col, group in ipairs(columns) do
                for row, window in ipairs(group) do
                  local by = y + gap * row + bar_h * (row - 1)
                  draw_window(cr, account, window, x + (col - 1) * ww,
                    y, ww - 16, show_pace, pitch > 24, by, pitch, history, omit_prefix)
                end
              end
            else
              local window_columns = #wins
              local ww = bar_area / window_columns
              for i, window in ipairs(wins) do
                draw_window(cr, account, window, x + (i - 1) * ww,
                  y, ww - 16, show_pace, pitch > 24, nil, pitch, history, omit_prefix)
              end
            end
          end
          y = y + pitch
        end
        for _, group in ipairs(groups) do
          -- The logo and pace percentage share the group's vertical center.
          local baseline = group_mark_baseline(group.top, group.bottom)
          local delta = calculate_provider_average_pace(accounts, group.provider)
          local delta_width = ui.text(cr, delta and string.format('%+.0f%%', delta) or '—',
            col_x + provider_width - 6, baseline, {size = 11, mono = true, color = ui.derived, align = 'right'})
          local pkey = provider_name({provider = group.provider})
          local mark_drawn = ui.mark(cr, pkey, col_x + 12, baseline - 4, 12, ui.ink)
          if not mark_drawn then
            ui.text(cr, provider_labels[group.provider] or group.provider, col_x + 6, baseline,
              {size = 13.5, color = ui.muted, width = provider_width - delta_width - 12})
          end
        end
        -- One horizontal rule between provider sections. A column with a single provider has none.
        for index = 1, #groups - 1 do
          local gy = groups[index].bottom
          ui.line_between(cr, col_x, gy + 0.5, col_x + col_width, gy + 0.5, ui.line, 1)
        end
      end

      local function draw_fitted_column(column, col_x, col_width)
        if #column == 0 then return end
        local pitches = {}
        for _, entry in ipairs(column) do pitches[#pitches + 1] = entry.pitch end
        local page_first, page_last, page = ui.pack(pitches, height, 0)
        local visible = {}
        for index = page_first, page_last do visible[#visible + 1] = column[index] end
        local used = 0
        for _, entry in ipairs(visible) do used = used + entry.pitch end
        local available = height - (page ~= '' and 16 or 0)
        local spare = math.max(0, available - used)
        local count = #visible
        -- Distribute whole pixels across the visible rows so both columns
        -- fill their allocation even when profiles change between frames.
        for row, entry in ipairs(visible) do
          entry.pitch = entry.pitch + math.floor(spare * row / count)
            - math.floor(spare * (row - 1) / count)
        end
        draw_column(visible, col_x, col_width)
        ui.footer(cr, page, col_x + col_width, height)
      end

      if is_two_col then
        local left, right = plan_columns(accounts, pitch_width, height)
        draw_fitted_column(left, 0, col_w)
        draw_fitted_column(right, col_w, width - col_w)
      else
        local entries = build_entries(accounts, pitch_width)
        local pitches = {}
        for _, entry in ipairs(entries) do pitches[#pitches + 1] = entry.pitch end
        local first, last, page = ui.pack(pitches, height, 0)
        local visible = {}
        for index = first, last do visible[#visible + 1] = entries[index] end
        -- Keep compact narrow rows at the bottom of their allocated region.
        -- The surrounding overlays retain their existing space and positions.
        local top = 0
        if width < 880 and page == '' then
          local used = 0
          for _, entry in ipairs(visible) do used = used + entry.pitch end
          top = math.max(0, height - used)
        end
        draw_column(visible, 0, width, top)
        ui.footer(cr, page, width, height)
      end
    end)
  end

  local function height_spacer()
    local usage = read_ai_usage()
    local count = usage and #usage.accounts or 0
    return string.format('${voffset %d}', math.max(112, 16 + math.max(1, count) * 24))
  end

  return {draw = draw, height_spacer = height_spacer,
    _test = {read_ai_usage = read_ai_usage, sort_accounts = sort_accounts,
             account_is_stale = account_is_stale,
             account_has_filled_bar = account_has_filled_bar,
             account_has_caution_bar = account_has_caution_bar,
             gemini_duration_columns = gemini_duration_columns,
             account_pitch = account_pitch,
             group_mark_baseline = group_mark_baseline,
             plan_columns = plan_columns,
             day_start_epoch = day_start_epoch,
             used_before_today = used_before_today,
             read_usage_history = read_usage_history,
             calculate_provider_average_pace = calculate_provider_average_pace,
             account_shows_pace = account_shows_pace,
             get_row_windows = get_row_windows,
             get_gemini_opus_windows = get_gemini_opus_windows,
             build_entries = build_entries,
             normalized_window_label = normalized_window_label}}
end
