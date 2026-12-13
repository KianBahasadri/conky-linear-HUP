-- Characterization harness for the quota panel's self-sizing cache adapters.
local root = arg[1]
local cache_root = arg[2]

local shared = dofile(root .. '/conky/renderer-shared.lua')
local factory = dofile(root .. '/conky/rate-limit-panel-renderer.lua')

local failures = 0

local function eq(actual, expected, label)
  if actual ~= expected then
    print('FAIL ' .. label .. ': expected ' .. string.format('%q', tostring(expected))
      .. ', got ' .. string.format('%q', tostring(actual)))
    failures = failures + 1
  end
end

os.execute('mkdir -p "' .. cache_root .. '/cache"')
for _, name in ipairs({
  'codex', 'claude', 'cursor', 'gemini', 'grok', 'opencode', 'commandcode', 'backblaze',
}) do
  os.remove(cache_root .. '/cache/' .. name .. '-usage-render.tsv')
end

local json_path = cache_root .. '/cache/codex-usage.json'
local function write_json(content)
  local file = io.open(json_path, 'w')
  if not file then
    print('FAIL could not write ' .. json_path)
    os.exit(1)
  end
  file:write(content)
  file:close()
end

local function spacer_for(content)
  write_json(content)
  return factory(shared, cache_root).height_spacer()
end

os.remove(json_path)
eq(factory(shared, cache_root).height_spacer(), '${voffset 112}',
  'missing caches use the window floor')

local accounts = {}
for index = 1, 20 do
  table.insert(accounts, string.format([[
    {"ok":true,"label":"acct-%d","planType":"plus","isSelected":false,
     "note":"brace } and bracket ] stay text","windows":[
       {"label":"weekly","usedPercent":0,"remainingPercent":100,
        "resetAtEpoch":0,"resetAfterSeconds":0,"windowSeconds":604800}
     ]}]], index))
end

local current_shape = '{"ok":true,"error":"","accounts":['
  .. table.concat(accounts, ',') .. ']}'
eq(spacer_for(current_shape), '${voffset 496}',
  'current nested Codex JSON fallback sizes all accounts')

local bars = {}
for index = 1, 20 do
  table.insert(bars, string.format(
    '{"account":"acct-%d","planType":"plus","window":"weekly","usedPercent":0,"remainingPercent":100}',
    index
  ))
end
eq(spacer_for('{"ok":true,"bars":[' .. table.concat(bars, ',') .. ']}'),
  '${voffset 496}', 'legacy flattened Codex JSON fallback remains supported')

eq(spacer_for('{"ok":true,"accounts":[{"label":"unterminated}]}'),
  '${voffset 112}', 'malformed JSON cache degrades to the window floor')

local test_accounts = {
  { provider = 'Cursor', label = 'sepehr', plan_type = 'pro' },
  { provider = 'Cursor', label = 'kian', plan_type = 'free' },
  { provider = 'Cursor', label = '21kb60', plan_type = 'pro' },
  { provider = 'Codex', label = 'sepehr', plan_type = 'plus' },
  { provider = 'Codex', label = 'bashir', plan_type = 'free' },
  { provider = 'Codex', label = 'kian', plan_type = 'pro' },
  { provider = 'Codex', label = 'ahmad', plan_type = 'plus' },
  { provider = 'OpenCode', label = 'default', plan_type = 'go' },
  { provider = 'Gemini', label = 'kian', plan_type = 'pro' },
  { provider = 'Gemini', label = 'baba', plan_type = 'free' },
}
local renderer = factory(shared, cache_root)
renderer._test.sort_accounts(test_accounts)
local ordered = {}
for _, acct in ipairs(test_accounts) do
  table.insert(ordered, acct.provider .. ':' .. acct.label)
end
eq(table.concat(ordered, ','),
  'Codex:ahmad,Codex:bashir,Codex:kian,Codex:sepehr,Gemini:baba,Gemini:kian,Cursor:21kb60,Cursor:kian,Cursor:sepehr,OpenCode:default',
  'accounts within each provider are sorted alphabetically without separating free accounts')

local plan_columns = renderer._test.plan_columns
local standard_windows = {{label = '5h'}, {label = 'weekly'}}
local stacked_gemini_windows = {
  {label = 'gemini-5h'}, {label = '5h'},
  {label = 'gemini-weekly'}, {label = 'weekly'},
}
local function account(provider, label, windows)
  return {
    provider = provider,
    label = label,
    plan_type = 'pro',
    windows = windows or standard_windows,
  }
end
local function column_height(column)
  local height = 0
  for _, entry in ipairs(column) do height = height + entry.pitch end
  return height
end
local function column_keys(column)
  local keys = {}
  for _, entry in ipairs(column) do
    keys[#keys + 1] = entry.account.provider .. ':' .. entry.account.label
  end
  return table.concat(keys, ',')
end
local function plan(accounts)
  renderer._test.sort_accounts(accounts)
  local left, right = plan_columns(accounts, 1248, 112)
  return left, right
end
local function assert_wide_fit(left, right, label)
  eq(column_height(left) <= 112, true, label .. ': the left column must not overflow')
  eq(column_height(right) <= 112, true, label .. ': the right column must not overflow')
  eq(math.abs(column_height(left) - column_height(right)) <= 32, true,
    label .. ': columns must stay within two standard rows of each other')
end

local mixed_left, mixed_right = plan(test_accounts)
eq(column_height(mixed_left), 80, 'the four Codex rows plus OpenCode balance the left column')
eq(column_height(mixed_right), 80, 'Gemini and Cursor balance the right column')
eq(column_keys(mixed_left),
  'Codex:ahmad,Codex:bashir,Codex:kian,Codex:sepehr,OpenCode:default',
  'whole provider groups may share a column without a fixed Gemini split')
eq(column_keys(mixed_right),
  'Gemini:baba,Gemini:kian,Cursor:21kb60,Cursor:kian,Cursor:sepehr',
  'the other whole provider groups fill the right column')

local cursor_small = {
  account('Cursor', 'only'), account('Codex', 'cdx1'), account('Codex', 'cdx2'),
  account('Gemini', 'gem1'), account('Gemini', 'gem2'), account('OpenCode', 'oc1'),
}
local cursor_left, cursor_right = plan(cursor_small)
eq(column_height(cursor_left), 48, 'Cursor alone is weighted against three provider groups')
eq(column_height(cursor_right), 48, 'the Codex/Gemini/OpenCode side balances Cursor')
eq(column_keys(cursor_left), 'Codex:cdx1,Codex:cdx2,Cursor:only',
  'the small Cursor group joins the left column instead of squishing the right')
assert_wide_fit(cursor_left, cursor_right, 'Cursor versus three providers')

local codex_heavy = {}
for index = 1, 8 do codex_heavy[#codex_heavy + 1] = account('Codex', 'cdx' .. index) end
codex_heavy[#codex_heavy + 1] = account('Cursor', 'cur1')
local codex_left, codex_right = plan(codex_heavy)
eq(column_keys(codex_left), 'Codex:cdx1,Codex:cdx2,Codex:cdx3,Codex:cdx4,Codex:cdx5',
  'a dominant Codex group splits its first alphabetical half onto the left')
eq(column_keys(codex_right), 'Codex:cdx6,Codex:cdx7,Codex:cdx8,Cursor:cur1',
  'the remaining Codex profiles and Cursor fill the right without paging')
eq(column_height(codex_left), 80, 'the Codex-heavy left column keeps five readable rows')
eq(column_height(codex_right), 64, 'the Codex-heavy right column keeps four readable rows')
assert_wide_fit(codex_left, codex_right, 'Codex-heavy distribution')

local cursor_heavy = {}
for index = 1, 8 do cursor_heavy[#cursor_heavy + 1] = account('Cursor', 'cur' .. index) end
cursor_heavy[#cursor_heavy + 1] = account('Codex', 'cdx1')
cursor_heavy[#cursor_heavy + 1] = account('Gemini', 'gem1')
cursor_heavy[#cursor_heavy + 1] = account('OpenCode', 'oc1')
local cursor_heavy_left, cursor_heavy_right = plan(cursor_heavy)
eq(column_keys(cursor_heavy_left),
  'Codex:cdx1,Cursor:cur4,Cursor:cur5,Cursor:cur6,Cursor:cur7,Cursor:cur8',
  'a Cursor-heavy panel splits Cursor while keeping Codex on the left')
eq(cursor_heavy_left[1].account.provider, 'Codex',
  'the earliest canonical provider stays on the left')
assert_wide_fit(cursor_heavy_left, cursor_heavy_right, 'Cursor-heavy distribution')

local tall_gemini = {
  account('Codex', 'cdx1'), account('Codex', 'cdx2'), account('Codex', 'cdx3'),
  account('Cursor', 'cur1'),
  account('Gemini', 'gem1', stacked_gemini_windows),
  account('Gemini', 'gem2', stacked_gemini_windows),
}
local tall_left, tall_right = plan(tall_gemini)
eq(column_height(tall_left), 48, 'three standard Codex rows fill the left half')
eq(column_height(tall_right), 64, 'two 24px Gemini Pro rows plus Cursor fill the right half')
local tall_pitches = {}
for _, entry in ipairs(tall_right) do
  if entry.account.provider == 'Gemini' then tall_pitches[#tall_pitches + 1] = entry.pitch end
end
eq(table.concat(tall_pitches, ','), '24,24', 'stacked Gemini Pro rows keep their taller pitch')
assert_wide_fit(tall_left, tall_right, 'mixed 24px and 16px rows')

local single_provider = {
  account('Codex', 'cdx1'), account('Codex', 'cdx2'), account('Codex', 'cdx3'),
}
local single_left, single_right = plan(single_provider)
eq(column_keys(single_left), 'Codex:cdx1,Codex:cdx2', 'a lone provider splits its first half left')
eq(column_keys(single_right), 'Codex:cdx3', 'a lone provider keeps its second half right')
eq(column_height(single_left), 32, 'the left half takes the taller share of an odd row count')
eq(column_height(single_right), 16, 'the right half keeps the remaining readable row')

local single_left_account, single_right_account = plan({account('Codex', 'only')})
eq(column_keys(single_left_account), 'Codex:only', 'a single account stays cleanly in the left column')
eq(#single_right_account, 0, 'a single account leaves the right column empty')

local overflow_accounts = {}
for index = 1, 14 do overflow_accounts[#overflow_accounts + 1] = account('Codex', 'cdx' .. index) end
for index = 1, 3 do overflow_accounts[#overflow_accounts + 1] = account('Cursor', 'cur' .. index) end
for index = 1, 2 do overflow_accounts[#overflow_accounts + 1] = account('Gemini', 'gem' .. index) end
local overflow_left, overflow_right = plan(overflow_accounts)
eq(column_height(overflow_left) > 112, true, 'true wide overflow keeps the left column paginating')
eq(column_height(overflow_right) > 112, true, 'true wide overflow keeps the right column paginating')
eq(column_height(overflow_left) + column_height(overflow_right) - 224, 80,
  'overflowing columns share only the height that cannot fit in two bands')

local has_filled = renderer._test.account_has_filled_bar
local normal_acct = { stale = false }
local partial_wins = { { used_percent = 50.0 }, { used_percent = 0.0 } }
local full_wins = { { used_percent = 50.0 }, { used_percent = 100.0 } }
local over_wins = { { used_percent = 105.0 } }
local refresh_wins = { { used_percent = 100.0, needs_refresh = true } }

eq(has_filled(normal_acct, partial_wins), false, 'partial bars do not trigger filled status')
eq(has_filled(normal_acct, full_wins), true, '100% bar triggers filled status')
eq(has_filled(normal_acct, over_wins), true, 'over 100% bar triggers filled status')
eq(has_filled(normal_acct, refresh_wins), false, 'refresh-needed bar does not trigger filled status')

local gemini_wins = {
  {label = 'gemini-5h'}, {label = 'gemini-weekly'},
  {label = 'other-5h'}, {label = 'other-weekly'},
}
local columns = renderer._test.gemini_duration_columns(gemini_wins)
eq(columns ~= nil, true, 'pro Gemini windows split into duration columns')
eq(columns[1][1].label, 'gemini-5h', '5h column starts with Gem')
eq(columns[1][2].label, 'other-5h', '5h column stacks Other under Gem')
eq(columns[2][1].label, 'gemini-weekly', 'weekly column starts with Gem')
eq(columns[2][2].label, 'other-weekly', 'weekly column stacks Other under Gem')
eq(renderer._test.gemini_duration_columns({{label = 'gemini-weekly'}, {label = 'other-weekly'}}) == nil, true,
  'weekly-only Gemini stays a single row')
eq(renderer._test.account_pitch(1040, {provider = 'Gemini'}, gemini_wins), 24,
  'pro Gemini uses a slightly taller row for the compact 2×2 stack')
eq(renderer._test.gemini_duration_columns({{label = 'gemini-5h'}, {label = 'gemini-weekly'}}) == nil, true,
  'unstacked Gemini stays a single row')
eq(renderer._test.gemini_duration_columns({{label = 'gemini-5h'}, {label = 'gemini-weekly'}, {label = 'argon'}}) == nil, true,
  'Gemini Pro with Argon weekly pool stays a single horizontal row')
eq(renderer._test.account_pitch(1040, {provider = 'Gemini'}, {{label = 'gemini-5h'}, {label = 'gemini-weekly'}}), 16,
  'gemini without other stays a single 16px line')
eq(renderer._test.account_pitch(1040, {provider = 'Gemini'}, {{label = 'gemini-5h'}, {label = 'gemini-weekly'}, {label = 'argon'}}), 16,
  'gemini with argon stays a single 16px line')
eq(renderer._test.account_pitch(1040, {provider = 'Gemini'}, {{label = 'gemini-weekly'}}), 16,
  'free Gemini keeps a single line')
eq(renderer._test.account_pitch(1040, {provider = 'Codex'}, gemini_wins), 16,
  'non-Gemini accounts keep a single line')

local baseline = renderer._test.group_mark_baseline
eq(baseline(0, 48), 28, 'three equal rows center the pace on the second')
eq(baseline(0, 64), 36, 'four equal rows center the pace between the second and third')
eq(baseline(10, 26), 22, 'one row keeps the pace on that row')

local noon = os.time({year = 2026, month = 10, day = 21, hour = 12, min = 0, sec = 0})
local noon_start = renderer._test.day_start_epoch(noon)
local noon_parts = os.date('*t', noon_start)
eq(noon_parts.year, 2026, 'day start keeps the year')
eq(noon_parts.month, 10, 'day start keeps the month')
eq(noon_parts.day, 21, 'afternoon belongs to the same local day')
eq(noon_parts.hour, 5, 'day start is 05:00')
eq(noon_parts.min, 0, 'day start is on the hour')

local early = os.time({year = 2026, month = 10, day = 21, hour = 4, min = 30, sec = 0})
local early_parts = os.date('*t', renderer._test.day_start_epoch(early))
eq(early_parts.day, 20, 'before 05:00 still belongs to the previous local day')
eq(early_parts.hour, 5, 'previous day also starts at 05:00')

local day_start = noon_start
local reset = day_start + 500000
local history = {
  {t = day_start - 60, provider = 'codex', account = 'ahmad', window = 'weekly', reset = reset, used = 16},
  {t = day_start + 60, provider = 'codex', account = 'ahmad', window = 'weekly', reset = reset, used = 31},
  {t = day_start - 10, provider = 'cursor', account = 'ahmad', window = 'weekly', reset = reset, used = 90},
}
local weekly = {
  label = 'weekly', raw_label = 'weekly', used_percent = 31,
  reset_at_epoch = reset, window_seconds = 604800,
}
eq(renderer._test.used_before_today({provider = 'Codex', label = 'ahmad'}, weekly, history, noon), 16,
  'usage already recorded at 05:00 stays the prior portion')
eq(renderer._test.used_before_today(
  {provider = 'Codex', label = 'ahmad'},
  {label = 'weekly', raw_label = 'weekly', used_percent = 10, reset_at_epoch = reset, window_seconds = 604800},
  history, noon), 10,
  'a later drop does not draw prior usage past the current fill')
local opened_today = {
  label = '5h', raw_label = '5h', used_percent = 13,
  reset_at_epoch = noon + 18000, window_seconds = 18000,
}
eq(renderer._test.used_before_today({provider = 'Codex', label = 'sepehr'}, opened_today, history, noon), 0,
  'a window that opened after 05:00 is all current usage')
eq(renderer._test.used_before_today({provider = 'Codex', label = 'ryan'}, weekly, {}, noon), 0,
  'missing history leaves the whole fill in the current color')

local history_path = cache_root .. '/cache/rate-limit-usage-history.tsv'
local history_file = io.open(history_path, 'w')
history_file:write(string.format('%d\tcodex\tahmad\tweekly\t%d\t16.0\n', day_start - 60, reset))
history_file:close()
local loaded = renderer._test.read_usage_history()
eq(#loaded, 1, 'history file yields one sample')
eq(loaded[1].used, 16, 'history file keeps the used percent')
eq(loaded[1].account, 'ahmad', 'history file keeps the account')

-- Gemini pace calculation weights Pro accounts 20x relative to Free accounts.
local calc_pace = renderer._test.calculate_provider_average_pace
local gemini_mixed_accounts = {
  {
    provider = 'Gemini', label = 'kian', plan_type = 'pro',
    windows = {
      { label = 'gemini-weekly', used_percent = 65, reset_after_seconds = 302400, window_seconds = 604800 },
      { label = 'gemini-5h', used_percent = 65, reset_after_seconds = 9000, window_seconds = 18000 },
    }
  },
  {
    provider = 'Gemini', label = 'baba', plan_type = 'free',
    windows = {
      { label = 'gemini-weekly', used_percent = 44, reset_after_seconds = 302400, window_seconds = 604800 },
    }
  },
}
-- Window pace: elapsed = 302400 / 604800 = 50%, expected = 50%
-- kian windows: used = 65%, expected = 50% -> delta = +15%
-- baba window: used = 44%, expected = 50% -> delta = -6%
-- Weighted avg: (20 * 15 + 1 * -6) / 21 = (300 - 6) / 21 = 14%
local gemini_delta = calc_pace(gemini_mixed_accounts, 'Gemini')
eq(gemini_delta ~= nil, true, 'Gemini pace calculation produces a value with mixed free/pro')
eq(math.floor(gemini_delta + 0.5), 14, 'Gemini Pro carries 20x the weight of Gemini Free in pace delta')

local shows_pace = renderer._test.account_shows_pace
eq(shows_pace(gemini_mixed_accounts, gemini_mixed_accounts[1]), true, 'Gemini Pro shows pace')
eq(shows_pace(gemini_mixed_accounts, gemini_mixed_accounts[2]), true, 'Gemini Free (baba) shows pace')

local cursor_mixed_accounts = {
  {
    provider = 'Cursor', label = 'sepehr', plan_type = 'pro',
    windows = {
      { label = 'auto', used_percent = 65, reset_after_seconds = 1296000, window_seconds = 2592000 },
      { label = 'api', used_percent = 65, reset_after_seconds = 1296000, window_seconds = 2592000 },
    }
  },
  {
    provider = 'Cursor', label = 'kian', plan_type = 'free',
    windows = {
      { label = 'auto', used_percent = 44, reset_after_seconds = 1296000, window_seconds = 2592000 },
    }
  },
}
eq(shows_pace(cursor_mixed_accounts, cursor_mixed_accounts[1]), true, 'Cursor Pro shows pace')
eq(shows_pace(cursor_mixed_accounts, cursor_mixed_accounts[2]), true, 'Cursor Free shows pace')

local get_row_windows = renderer._test.get_row_windows
eq(#get_row_windows(cursor_mixed_accounts[1]), 2, 'Cursor Pro returns auto and api windows')
eq(#get_row_windows(cursor_mixed_accounts[2]), 1, 'Cursor Free returns only auto window')
local free_with_api = {
  provider = 'Cursor', label = 'free_with_api', plan_type = 'free',
  windows = {
    { label = 'auto', used_percent = 20, reset_after_seconds = 1000, window_seconds = 2000 },
    { label = 'api', used_percent = 0, reset_after_seconds = 1000, window_seconds = 2000 },
  }
}
local free_windows = get_row_windows(free_with_api)
eq(#free_windows, 1, 'Cursor Free drops api window even if present in raw windows')
eq(free_windows[1].label, 'auto', 'Cursor Free retains auto window')

-- Cursor pace calculation: sepehr delta = +15 (weight 20), kian delta = -6 (weight 1)
-- (20 * 15 + 1 * -6) / 21 = 14%
local cursor_delta = calc_pace(cursor_mixed_accounts, 'Cursor')
eq(cursor_delta ~= nil, true, 'Cursor pace calculation produces a value with mixed free/pro')
eq(math.floor(cursor_delta + 0.5), 14, 'Cursor Pro carries 20x the weight of Cursor Free in pace delta')

local codex_mixed_accounts = {
  {
    provider = 'Codex', label = 'kian', plan_type = 'pro',
    windows = {
      { label = 'weekly', used_percent = 65, reset_after_seconds = 302400, window_seconds = 604800 },
    }
  },
  {
    provider = 'Codex', label = 'ahmad', plan_type = 'plus',
    windows = {
      { label = 'weekly', used_percent = 55, reset_after_seconds = 302400, window_seconds = 604800 },
    }
  },
  {
    provider = 'Codex', label = 'bashir', plan_type = 'free',
    windows = {
      { label = 'monthly', used_percent = 50, reset_after_seconds = 1296000, window_seconds = 2592000 },
    }
  },
}
eq(shows_pace(codex_mixed_accounts, codex_mixed_accounts[1]), true, 'Codex Pro shows pace')
eq(shows_pace(codex_mixed_accounts, codex_mixed_accounts[2]), true, 'Codex Plus shows pace')
eq(shows_pace(codex_mixed_accounts, codex_mixed_accounts[3]), true, 'Codex Free shows pace')

-- Codex pace calculation: kian (pro, weight 400) delta = +15, ahmad (plus, weight 20) delta = +5, bashir (free, weight 1) delta = 0
-- (400 * 15 + 20 * 5 + 1 * 0) / 421 = (6000 + 100) / 421 = 6100 / 421 = 14.489% -> 14%
local codex_delta = calc_pace(codex_mixed_accounts, 'Codex')
eq(codex_delta ~= nil, true, 'Codex pace calculation produces a value with mixed free/plus/pro')
eq(math.floor(codex_delta + 0.5), 14, 'Codex Pro (400x) and Plus (20x) properly weight against Free (1x) in pace delta')

local has_caution = renderer._test.account_has_caution_bar
local b2_acct = {
  provider = 'Backblaze', label = 'egress', plan_type = 'b2', stale = false,
  windows = {
    {
      label = 'monthly', display_label = '1.27 / 1.5 TB (85%)',
      used_percent = 85.0, reset_after_seconds = 1296000, window_seconds = 2592000,
    },
  },
}
eq(#get_row_windows(b2_acct), 1, 'Backblaze renders its monthly egress window')
eq(has_caution(b2_acct, b2_acct.windows), true, 'Backblaze flags near-allowance egress (80-99%) as caution')
eq(has_filled(b2_acct, b2_acct.windows), false, 'Backblaze at 85% is not yet filled/over')
eq(has_caution({ provider = 'Codex', stale = false }, b2_acct.windows), false, 'caution highlight stays scoped to Backblaze')
local b2_over = {
  provider = 'Backblaze', label = 'egress', plan_type = 'b2', stale = false,
  windows = {
    {
      label = 'monthly', display_label = '1.65 / 1.5 TB (+150 GB)',
      used_percent = 110.0, reset_after_seconds = 1296000, window_seconds = 2592000,
    },
  },
}
eq(has_caution(b2_over, b2_over.windows), false, 'Backblaze over 100% escalates past caution')
eq(has_filled(b2_over, b2_over.windows), true, 'Backblaze over 100% triggers filled/danger status')
local b2_delta = calc_pace({ b2_acct }, 'Backblaze')
eq(b2_delta ~= nil, true, 'Backblaze pace calculation produces a monthly delta')
eq(math.floor(b2_delta + 0.5), 35, 'Backblaze pace delta compares used% against elapsed billing period')

-- Gemini companion Claude/Opus window selection, entry emission, history matching, and pace averaging.
local get_opus_windows = renderer._test.get_gemini_opus_windows
local build_entries = renderer._test.build_entries

local pro_with_both = {
  provider = 'Gemini', label = 'kian', plan_type = 'pro',
  windows = {
    { label = 'gemini-5h', used_percent = 10, reset_after_seconds = 9000, window_seconds = 18000 },
    { label = 'gemini-weekly', used_percent = 10, reset_after_seconds = 302400, window_seconds = 604800 },
    { label = 'argon', used_percent = 20, reset_after_seconds = 302400, window_seconds = 604800 },
    { label = 'other-5h', used_percent = 30, reset_after_seconds = 9000, window_seconds = 18000 },
    { label = 'other-weekly', used_percent = 40, reset_after_seconds = 302400, window_seconds = 604800 },
    { label = 'opus-5h', used_percent = 50, reset_after_seconds = 9000, window_seconds = 18000 },
    { label = 'opus-weekly', used_percent = 60, reset_after_seconds = 302400, window_seconds = 604800 },
  },
}
local pro_primary = get_row_windows(pro_with_both)
eq(#pro_primary, 3, 'Gemini Pro primary row keeps gemini-5h, gemini-weekly, and argon')
eq(pro_primary[1].label, 'gemini-5h', 'Pro primary first window is gemini-5h')
eq(pro_primary[2].label, 'gemini-weekly', 'Pro primary second window is gemini-weekly')
eq(pro_primary[3].label, 'argon', 'Pro primary third window is argon')

local pro_opus = get_opus_windows(pro_with_both)
eq(#pro_opus, 2, 'Gemini Pro companion row selects 5h and weekly Claude/Opus windows')
eq(pro_opus[1].label, 'opus-5h', 'Pro companion prefers dedicated opus-5h over other-5h')
eq(pro_opus[2].label, 'opus-weekly', 'Pro companion prefers dedicated opus-weekly over other-weekly')

local pro_3p_only = {
  provider = 'Gemini', label = 'kian2', plan_type = 'pro',
  windows = {
    { label = 'gemini-5h', used_percent = 10 },
    { label = '3p-weekly', used_percent = 25 },
    { label = '3p-5h', used_percent = 15 },
  },
}
local pro_3p_opus = get_opus_windows(pro_3p_only)
eq(#pro_3p_opus, 2, 'Gemini Pro companion falls back to 3p-5h and 3p-weekly')
eq(pro_3p_opus[1].label, '3p-5h', 'Pro companion 5h falls back to 3p-5h')
eq(pro_3p_opus[2].label, '3p-weekly', 'Pro companion weekly falls back to 3p-weekly')

local free_with_opus = {
  provider = 'Gemini', label = 'baba', plan_type = 'free',
  windows = {
    { label = 'gemini-weekly', used_percent = 40, reset_after_seconds = 302400, window_seconds = 604800 },
    { label = 'other-5h', used_percent = 10, reset_after_seconds = 9000, window_seconds = 18000 },
    { label = 'other-weekly', used_percent = 70, reset_after_seconds = 302400, window_seconds = 604800 },
    { label = 'claude-weekly', used_percent = 65, reset_after_seconds = 302400, window_seconds = 604800 },
  },
}
local free_primary = get_row_windows(free_with_opus)
eq(#free_primary, 1, 'Gemini Free primary row keeps only gemini-weekly')
eq(free_primary[1].label, 'gemini-weekly', 'Free primary row label is gemini-weekly')
local free_opus = get_opus_windows(free_with_opus)
eq(#free_opus, 1, 'Gemini Free companion row keeps only one weekly Claude/Opus bar')
eq(free_opus[1].label, 'claude-weekly', 'Free companion prefers claude-weekly over other-weekly')

local free_fallback_other = {
  provider = 'Gemini', label = 'baba_fb', plan_type = 'free',
  windows = {
    { label = 'gemini', used_percent = 20 },
    { label = 'other', used_percent = 30 },
  },
}
eq(#get_opus_windows(free_fallback_other), 1, 'Gemini Free companion accepts retrieveUserQuota other fallback')
eq(get_opus_windows(free_fallback_other)[1].label, 'other', 'Free fallback keeps other label')

local gemini_no_opus = {
  provider = 'Gemini', label = 'solo', plan_type = 'pro',
  windows = {
    { label = 'gemini-5h', used_percent = 10 },
    { label = 'gemini-weekly', used_percent = 20 },
  },
}
local built = build_entries({ gemini_no_opus, pro_with_both, free_with_opus }, 1040)
eq(#built, 5, 'build_entries emits companion rows only for Gemini accounts with Claude/Opus windows')
eq(built[1].account.label, 'solo', 'solo emits primary row')
eq(built[1].companion_mark, nil, 'primary row has no companion mark')
eq(built[2].account.label, 'kian', 'kian emits primary row')
eq(built[2].companion_mark, nil, 'kian primary row has no companion mark')
eq(built[3].account.label, 'kian', 'kian companion row immediately follows kian primary row')
eq(built[3].companion_mark, 'claude', 'kian companion row carries claude mark')
eq(built[3].pitch, 16, 'wide companion row keeps 16px pitch')
eq(built[4].account.label, 'baba', 'baba emits primary row')
eq(built[5].account.label, 'baba', 'baba companion row immediately follows baba primary row')
eq(built[5].companion_mark, 'claude', 'baba companion row carries claude mark')
local built_narrow = build_entries({ pro_with_both }, 608)
eq(built_narrow[2].pitch, 24, 'narrow single-column companion row uses 24px pitch')

-- Pace averaging: kian (Pro, weight 20) displays 5 windows:
-- gemini-5h (10%, exp 50% -> -40), gemini-weekly (10% -> -40), argon (20% -> -30),
-- opus-5h (50% -> 0), opus-weekly (60% -> +10). Avg = (-40 -40 -30 + 0 + 10) / 5 = -20%.
-- baba (Free, weight 1) displays 2 windows:
-- gemini-weekly (40% -> -10), claude-weekly (65% -> +15). Avg = (-10 + 15) / 2 = +2.5%.
-- Weighted avg = (20 * -20 + 1 * 2.5) / 21 = -397.5 / 21 = -18.928...
local gemini_opus_pace = calc_pace({ pro_with_both, free_with_opus }, 'Gemini')
eq(gemini_opus_pace ~= nil, true, 'Gemini pace includes companion Claude/Opus windows')
eq(math.abs(gemini_opus_pace - (-397.5 / 21)) < 0.001, true,
  'Gemini pace weights each account once (20x Pro, 1x Free) across all displayed primary + companion windows')

local opus_reset = day_start + 3600
local opus_history = {
  {t = day_start - 60, provider = 'gemini', account = 'kian', window = 'opus-5h', reset = opus_reset, used = 18},
}
local opus_win = {
  label = 'opus-5h', raw_label = 'opus-5h', used_percent = 50,
  reset_at_epoch = opus_reset, window_seconds = 18000,
}
eq(renderer._test.used_before_today(pro_with_both, opus_win, opus_history, noon), 18,
  'companion row history matches using underlying account.label')

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print('rate-limit-panel characterization OK')
