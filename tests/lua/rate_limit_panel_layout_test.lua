-- Exercise the rendered layout through its drawing boundary, keeping the real
-- cache parser and pagination while avoiding a Cairo dependency in CI.
local root = arg[1]
local shared = dofile(root .. '/conky/renderer-shared.lua')
local ui = shared.ui
local files, accounts, window_counts = {}, {}, {}
local width, height, now = 608, 532, 120000
local frame, current_account

local function add_account(provider, label, selected, windows, used)
  accounts[#accounts + 1] = label
  window_counts[label] = #windows
  local filename = provider .. '-usage-render.tsv'
  local rows = {}
  for line in (files[filename] or 'meta\tok\t1'):gmatch('[^\n]+') do
    rows[#rows + 1] = line
  end
  rows[#rows + 1] = table.concat({
    'account', label, 'pro', selected and '1' or '0', '1', '', '0',
    label, tostring(now), '300', 'fresh', '',
  }, '\t')
  for _, name in ipairs(windows) do
    local seconds = name == '5h' and 18000 or name == 'monthly' and 2592000 or 604800
    rows[#rows + 1] = table.concat({
      'bar', label, 'pro', selected and '1' or '0', name,
      tostring(used or 35), '65', '', tostring(now + 3600), '3600', tostring(seconds),
    }, '\t')
  end
  files[filename] = table.concat(rows, '\n')
end

for index = 1, 8 do
  add_account('codex', 'cdx' .. index, index == 3,
    index == 3 and {'5h', 'weekly', 'reserve'} or {'5h', 'weekly'})
end
for index = 1, 3 do add_account('cursor', 'cur' .. index, index == 3, {'auto', 'api'}) end
for index = 1, 2 do
  add_account('gemini', 'gem' .. index, index == 2,
    index == 1 and {'gemini-5h', 'gemini-weekly', 'argon'} or {'gemini-5h', 'gemini-weekly'})
end

shared.read_file = function(path) return files[path:match('/([^/]+)$')] end
ui.draw = function(callback) callback({}, width, height) end
ui.width = function(_, value, size) return #tostring(value) * (size or 13.5) * 0.6 end
ui.text = function(cr, value, x, y, opts)
  value = tostring(value)
  if window_counts[value] then
    current_account = value
    frame.names[value] = (frame.names[value] or 0) + 1
    frame.name_widths[value] = opts and opts.width or 0
  end
  if value:find(' of ', 1, true) then
    frame.footer = value
    frame.footers[#frame.footers + 1] = {value = value, x = x}
  end
  frame.labels[#frame.labels + 1] = {value = value, x = x, y = y, color = opts and opts.color or nil}
  return ui.width(cr, value, opts and opts.size)
end
ui.row = function(_, x, y, w, h)
  frame.rows[#frame.rows + 1] = {x = x, y = y, w = w, h = h}
end
ui.rect = function(_, x, y, w, h, color)
  local rect = {x = x, y = y, w = w, h = h, color = color}
  assert(w > 0 and h > 0, 'rendered rectangles must have positive dimensions')
  assert(x >= 0 and y >= 0 and x + w <= width + 0.001 and y + h <= height + 0.001,
    'rendered rectangles must stay inside the panel')
  if color == ui.raised then frame.selected[#frame.selected + 1] = rect end
  if h == 3 and color ~= ui.line then
    frame.fills[#frame.fills + 1] = rect
  end
  if color == ui.line and h == 3 then
    assert(current_account, 'quota bars must belong to an account')
    local bars = frame.bars[current_account] or {}
    bars[#bars + 1] = rect
    frame.bars[current_account] = bars
  end
end
ui.icon = function(_, name, x, y)
  frame.icons[#frame.icons + 1] = {name = name, x = x, y = y}
end
ui.mark = function(_, key, x, y, size, color)
  frame.marks[#frame.marks + 1] = {key = key, x = x, y = y, size = size, color = color}
  return true
end
ui.line_between = function(_, x1, y1, x2, y2)
  frame.lines[#frame.lines + 1] = {x1 = x1, y1 = y1, x2 = x2, y2 = y2}
end
local original_time = os.time
os.time = function() return now end
local renderer = dofile(root .. '/conky/rate-limit-panel-renderer.lua')(shared, '/fixture')

local function draw()
  frame = {
    names = {}, name_widths = {}, labels = {}, bars = {}, fills = {}, selected = {}, rows = {},
    icons = {}, marks = {}, lines = {}, footers = {},
  }
  current_account = nil
  renderer.draw()
  return frame
end

local function assert_all_accounts(result)
  assert(#result.icons == 0, 'availability icons are retired')
  for _, label in ipairs(accounts) do
    assert(result.names[label] == 1, 'each account must be drawn exactly once: ' .. label)
    local expected = ui.width(nil, 'cdx1', 13.5)
    assert(math.abs((result.name_widths[label] or 0) - expected) < 0.001,
      'the name area closes the gap every row shares: ' .. label)
    assert(#(result.bars[label] or {}) == window_counts[label],
      'all quota windows must remain visible: ' .. label)
  end
end

local complete = draw()
assert_all_accounts(complete)
assert(not complete.footer, '13 accounts must fit without pagination on the left monitor')
assert(#complete.rows == #accounts, 'every account row is drawn')
local last_bottom = 0
for _, rect in ipairs(complete.rows) do
  assert(rect.h <= 24, 'account rows must remain compact on the left monitor')
  last_bottom = math.max(last_bottom, rect.y + rect.h)
end
assert(last_bottom == height, 'the last account row must end at the panel bottom')
local function pace_ys(result)
  local found = {}
  for _, label in ipairs(result.labels) do
    if label.value:find('%', 1, true) or label.value == '—' then
      found[#found + 1] = label.y
    end
  end
  return found
end
local function group_baseline(rows, i, j)
  return (rows[i].y + rows[j].y + rows[j].h) / 2 + 4
end
local paces = pace_ys(complete)
assert(#paces == 3, 'each provider group has one pace value')
assert(math.abs(paces[1] - group_baseline(complete.rows, 1, 8)) < 0.001,
  'eight accounts center the pace between the fourth and fifth')
assert(math.abs(paces[2] - group_baseline(complete.rows, 9, 10)) < 0.001,
  'two accounts center the pace between them')
assert(math.abs(paces[3] - group_baseline(complete.rows, 11, 13)) < 0.001,
  'three accounts center the pace on the second')
assert(complete.labels[1].y > 100, 'fitting compact content must move down inside its reserved region')
local found_reserve, found_argon = false, false
for _, label in ipairs(complete.labels) do
  if label.value == 'Reserve' then found_reserve = true end
  if label.value == 'Argon' then found_argon = true end
end
assert(found_reserve, 'the reserve pool must retain its distinguishing label')
assert(found_argon, 'the argon pool must retain its distinguishing label')
for _, bars in pairs(complete.bars) do
  for index, bar in ipairs(bars) do
    assert(bar.w >= 30, 'every horizontal quota bar needs usable width, including Reserve')
    if index > 1 then
      local previous = bars[index - 1]
      assert(bar.y == previous.y and bar.x > previous.x + previous.w,
        'horizontal quota windows must share a baseline without overlapping')
    end
  end
end

-- A manually narrower panel must use vertical space for windows, including
-- the reserve third window, without clipping any bars.
width, height = 368, 700
local stacked = draw()
assert_all_accounts(stacked)
assert(not stacked.footer, 'the tall narrow fixture must fit all accounts')
for _, bars in pairs(stacked.bars) do
  for index, bar in ipairs(bars) do
    assert(bar.w >= 100, 'stacking must leave useful bar lengths on narrower panels')
    if index > 1 then
      local previous = bars[index - 1]
      assert(bar.y >= previous.y + 16, 'each narrow quota window needs its own text baseline')
    end
  end
end
assert(stacked.rows[#stacked.rows].y + stacked.rows[#stacked.rows].h == height,
  'fitting stacked rows must also remain bottom anchored')

-- Exercise actual timed pages at both widths and prove a full rotation visits
-- every account once, while every bar remains above the footer.
for _, panel_width in ipairs({608, 368}) do
  width, height, now = panel_width, 100, 120000
  local seen_pages, seen_accounts = {}, {}
  local completed_cycle = false
  for _ = 1, #accounts + 1 do
    local page = draw()
    assert(page.footer, 'short panels must report which accounts are visible')
    if seen_pages[page.footer] then
      completed_cycle = true
      break
    end
    seen_pages[page.footer] = true
    for label, count in pairs(page.names) do
      assert(count == 1 and not seen_accounts[label], 'an account must not repeat within one page cycle')
      seen_accounts[label] = true
    end
    for _, bars in pairs(page.bars) do
      for _, bar in ipairs(bars) do
        assert(bar.y + bar.h <= height - 16, 'paged bars must leave the footer clear')
      end
    end
    now = now + 30
  end
  assert(completed_cycle, 'page rotation must complete within the account count')
  for _, label in ipairs(accounts) do assert(seen_accounts[label], 'paging must reach ' .. label) end
end

-- Wide panels keep the same band while the live cache loses or gains profiles.
local codex_profiles = files['codex-usage-render.tsv']
local function set_codex_count(count)
  local rows = {}
  for line in codex_profiles:gmatch('[^\n]+') do
    local index = tonumber(line:match('^%w+\tcdx(%d+)\t'))
    if not index or index <= count then rows[#rows + 1] = line end
  end
  files['codex-usage-render.tsv'] = table.concat(rows, '\n')
end

local function assert_filled_columns(result, bottoms)
  local columns = {}
  for _, rect in ipairs(result.rows) do
    local bottom = columns[rect.x] or 0
    assert(rect.y == bottom, 'wide rows must fill their column without gaps')
    assert(rect.h >= 16, 'wide rows must retain readable minimum spacing')
    columns[rect.x] = rect.y + rect.h
  end
  for x, bottom in pairs(columns) do
    assert(bottom == (bottoms and bottoms[x] or height),
      'wide columns must stay flush with their allocated top and bottom edges')
  end
end

width, height = 1248, 112
for _, count in ipairs({5, 4, 2, 0, 5}) do
  set_codex_count(count)
  local band = draw()
  assert(not band.footer, 'fitting wide profiles must not need a footer')
  assert_filled_columns(band)
  for _, label in ipairs(accounts) do
    local codex_index = tonumber(label:match('^cdx(%d+)$'))
    local expected = not codex_index or codex_index <= count
    assert(band.names[label] == (expected and 1 or nil),
      'live profile changes must be reflected exactly once: ' .. label)
    if expected then
      assert(#band.bars[label] == window_counts[label], 'wide rows must preserve every quota window')
    end
  end
end

local function reset_fixture()
  accounts, window_counts, files = {}, {}, {}
end

local function load_specs(specs)
  reset_fixture()
  for _, spec in ipairs(specs) do
    add_account(string.lower(spec.provider), spec.label, spec.selected or false,
      spec.windows or {'5h', 'weekly'}, spec.used)
  end
end

local function column_origin(x)
  return x < width / 2 and 0 or width / 2
end

local function assert_column_name_alignment(result, label)
  local origins = {}
  local col_w = width >= 1200 and math.floor(width / 2) or width
  local provider_width = col_w < 760 and 56 or 64
  for _, text in ipairs(result.labels) do
    if window_counts[text.value] then
      local column = column_origin(text.x)
      assert(origins[column] == nil or origins[column] == text.x,
        label .. ': account names in one column must share an origin: ' .. text.value)
      origins[column] = text.x
      assert(text.x == column + provider_width,
        label .. ': account names must sit flush after the provider gutter')
    end
  end
end

local function assert_marks_and_rules(result, label)
  local marks, rules = {}, {}
  local col_w = width >= 1200 and math.floor(width / 2) or width
  local provider_width = col_w < 760 and 56 or 64
  for _, mark in ipairs(result.marks) do
    local column = column_origin(mark.x)
    if mark.x < column + provider_width then
      marks[column] = (marks[column] or 0) + 1
    end
  end
  for _, line in ipairs(result.lines) do
    if math.abs(line.x2 - line.x1) > 100 then
      local column = column_origin(line.x1)
      rules[column] = (rules[column] or 0) + 1
    end
  end
  for column, count in pairs(marks) do
    assert((rules[column] or 0) == count - 1,
      label .. ': each distinct provider group boundary needs one rule')
  end
end

local function fit_case(label, specs, check)
  load_specs(specs)
  local result = draw()
  assert(#result.footers == 0, label .. ': fitting columns must not paginate')
  assert_all_accounts(result)
  assert_filled_columns(result)
  assert_column_name_alignment(result, label)
  assert_marks_and_rules(result, label)
  local paces, provider_marks = 0, 0
  local col_w = width >= 1200 and math.floor(width / 2) or width
  local provider_width = col_w < 760 and 56 or 64
  for _, mark in ipairs(result.marks) do
    if mark.x < column_origin(mark.x) + provider_width then
      provider_marks = provider_marks + 1
    end
  end
  for _, text in ipairs(result.labels) do
    if text.value:find('%%') or text.value == '—' then paces = paces + 1 end
  end
  assert(paces == provider_marks, label .. ': each provider group keeps one pace readout')
  if check then check(result) end
  return result
end

-- A single Cursor account must share the height with Codex, Gemini, and
-- OpenCode instead of pinning the later providers to one column.
fit_case('Cursor versus three providers', {
  {provider = 'Codex', label = 'cdx1'}, {provider = 'Codex', label = 'cdx2'},
  {provider = 'Gemini', label = 'gem1', windows = {'gemini-5h', 'gemini-weekly'}},
  {provider = 'Gemini', label = 'gem2', windows = {'gemini-5h', 'gemini-weekly'}},
  {provider = 'Cursor', label = 'cur1', windows = {'auto', 'api'}},
  {provider = 'OpenCode', label = 'opn1'},
})

-- A dominant Codex group plus one Cursor account splits Codex rather than
-- leaving Cursor alone under a full-height column.
local codex_heavy = {}
for index = 1, 8 do codex_heavy[#codex_heavy + 1] = {provider = 'Codex', label = 'cdx' .. index} end
codex_heavy[#codex_heavy + 1] = {provider = 'Cursor', label = 'cur1', windows = {'auto', 'api'}}
fit_case('Codex-heavy distribution', codex_heavy, function(result)
  local rows = {}
  for _, rect in ipairs(result.rows) do rows[column_origin(rect.x)] = (rows[column_origin(rect.x)] or 0) + 1 end
  assert(rows[0] == 5 and rows[width / 2] == 4,
    'Codex-heavy rows must split five and four without premature pagination')
end)

-- The mirror case keeps Cursor as the dominant split provider.
local cursor_heavy = {}
for index = 1, 8 do cursor_heavy[#cursor_heavy + 1] = {provider = 'Cursor', label = 'cur' .. index, windows = {'auto', 'api'}} end
cursor_heavy[#cursor_heavy + 1] = {provider = 'Codex', label = 'cdx1'}
cursor_heavy[#cursor_heavy + 1] = {provider = 'Gemini', label = 'gem1', windows = {'gemini-5h', 'gemini-weekly'}}
cursor_heavy[#cursor_heavy + 1] = {provider = 'OpenCode', label = 'opn1'}
fit_case('Cursor-heavy distribution', cursor_heavy)

-- Stacked 24px Gemini Pro rows share the band with standard 16px rows.
fit_case('mixed stacked Gemini rows', {
  {provider = 'Codex', label = 'cdx1'}, {provider = 'Codex', label = 'cdx2'},
  {provider = 'Codex', label = 'cdx3'},
  {provider = 'Cursor', label = 'cur1', windows = {'auto', 'api'}},
  {provider = 'Gemini', label = 'gem1',
    windows = {'gemini-5h', '5h', 'gemini-weekly', 'weekly'}},
  {provider = 'Gemini', label = 'gem2',
    windows = {'gemini-5h', '5h', 'gemini-weekly', 'weekly'}},
})

fit_case('single provider', {
  {provider = 'Codex', label = 'cdx1'}, {provider = 'Codex', label = 'cdx2'},
  {provider = 'Codex', label = 'cdx3'},
})
local single_account = fit_case('single account', {{provider = 'Codex', label = 'one1'}})
for _, rect in ipairs(single_account.rows) do
  assert(rect.x == 0, 'the single account row must stay in the left column')
end

-- Total height above two bands forces independent pages in both columns.
local overflow_specs = {}
for index = 1, 8 do overflow_specs[#overflow_specs + 1] = {provider = 'Codex', label = 'cdx' .. index} end
for index = 1, 6 do overflow_specs[#overflow_specs + 1] = {provider = 'Cursor', label = 'cur' .. index, windows = {'auto', 'api'}} end
for index = 1, 2 do overflow_specs[#overflow_specs + 1] = {provider = 'Gemini', label = 'gem' .. index, windows = {'gemini-5h', 'gemini-weekly'}} end
load_specs(overflow_specs)
local seen, pages = {}, 0
for _ = 1, 4 do
  local page = draw()
  pages = pages + 1
  assert(page.footer, 'overflowing wide columns must report the visible profiles')
  assert(#page.footers == 2, 'both overflowing columns must keep their own footer')
  assert_filled_columns(page, {[0] = height - 16, [width / 2] = height - 16})
  local footer_columns = {}
  for _, footer in ipairs(page.footers) do
    footer_columns[footer.x <= width / 2 and 0 or width / 2] = true
  end
  assert(footer_columns[0] and footer_columns[width / 2], 'each column keeps a footer at its own edge')
  for account_label, bars in pairs(page.bars) do
    assert(footer_columns[column_origin(bars[1].x)], 'bars must belong to a footered column: ' .. account_label)
    for _, bar in ipairs(bars) do
      assert(bar.y + bar.h <= height - 16, 'wide quota bars must stay above their column footer')
    end
  end
  for account_label, count in pairs(page.names) do
    assert(count == 1, 'an account must not repeat within one wide page')
    assert(not seen[account_label], 'wide pages must not repeat accounts within a cycle')
    seen[account_label] = true
  end
  now = now + 30
  local complete = true
  for _, spec in ipairs(overflow_specs) do
    if not seen[spec.label] then complete = false end
  end
  if complete then break end
end
assert(pages == 2, 'two balanced overflow columns need exactly two pages')
for _, spec in ipairs(overflow_specs) do
  assert(seen[spec.label], 'wide paging must reach every profile: ' .. spec.label)
end

-- A split provider still shows its full-provider pace average in both halves.
local pace_specs = {}
for index = 1, 8 do
  pace_specs[#pace_specs + 1] = {
    provider = 'Codex', label = 'cdx' .. index,
    windows = {'weekly'}, used = (index - 1) * 10,
  }
end
local pace_result = fit_case('split provider pace', pace_specs)
local paces_by_column = {}
for _, text in ipairs(pace_result.labels) do
  if text.value:find('%%') then paces_by_column[column_origin(text.x)] = text.value end
end
local expected_delta = 35 - ((604800 - 3600) / 604800 * 100)
local expected_pace = string.format('%+.0f%%', expected_delta)
assert(paces_by_column[0] == expected_pace and paces_by_column[width / 2] == expected_pace,
  'both halves of a split provider must use the full-provider pace average')

-- Names sit flush after the provider gutter in both columns with no icons.
local flush = fit_case('flush names without icons', {
  {provider = 'Codex', label = 'cdx1'},
  {provider = 'Codex', label = 'cdx2'},
  {provider = 'Cursor', label = 'cur1', windows = {'auto', 'api'}},
  {provider = 'Cursor', label = 'cur2', windows = {'auto', 'api'}},
})
local flush_columns = {}
for _, text in ipairs(flush.labels) do
  if window_counts[text.value] then
    flush_columns[column_origin(text.x)] = true
  end
end
assert(flush_columns[0] and flush_columns[width / 2],
  'flush names must remain covered in both columns')

-- Backblaze egress displays its usage/allowance readout with caution (80-99%)
-- and danger (>=100%) coloring while keeping the Backblaze brand mark.
local function assert_backblaze_state(used_pct, display_label, expected_color, label)
  reset_fixture()
  window_counts['egress'] = 1
  files['backblaze-usage-render.tsv'] = table.concat({
    'meta\tok\t1\taccountColumns\tlabel,planType,isSelected,ok,error,staleCache\tbarColumns\taccount,planType,isSelected,window,usedPercent,remainingPercent,resetsAt,resetAtEpoch,resetAfterSeconds,windowSeconds,accountId,sourceName,displayLabel',
    'account\tegress\tb2\t1\t1\t\t0',
    table.concat({
      'bar', 'egress', 'b2', '1', 'monthly',
      tostring(used_pct), tostring(math.max(0, 100 - used_pct)), '',
      tostring(now + 1296000), '1296000', '2592000', '', '', display_label,
    }, '\t'),
  }, '\n')
  local result = draw()
  local found_label, found_mark = false, false
  for _, text in ipairs(result.labels) do
    if text.value == display_label then
      found_label = true
      assert(text.color == (expected_color == ui.accent and ui.muted or expected_color),
        label .. ': readout color must reflect state')
    elseif text.value == 'egress' then
      assert(text.color == (expected_color == ui.accent and ui.ink or expected_color),
        label .. ': account label color must reflect state')
    end
  end
  for _, mark in ipairs(result.marks) do
    if mark.key == 'backblaze' then found_mark = true end
  end
  assert(found_label, label .. ': displayLabel must be rendered')
  assert(found_mark, label .. ': backblaze mark must be drawn')
  assert(#result.fills == 1 and result.fills[1].color == expected_color,
    label .. ': bar fill color must match semantic severity')
end

assert_backblaze_state(25, '375 GB / 1.5 TB', ui.accent, 'Backblaze normal egress')
assert_backblaze_state(85, '1.27 / 1.5 TB (85%)', ui.caution, 'Backblaze near-allowance egress')
assert_backblaze_state(110, '1.65 / 1.5 TB (+150 GB)', ui.danger, 'Backblaze over-allowance egress')

-- Gemini companion Claude/Opus rows: inline (<claude icon>) width alignment,
-- omitted Other prefixes, per-row danger coloring, narrow pitch, and wide paging.
local function setup_gemini_companion_fixture()
  reset_fixture()
  window_counts['cdx1'] = 2
  window_counts['gem_pro'] = 5
  window_counts['gem_free'] = 2
  files['codex-usage-render.tsv'] = table.concat({
    'meta\tok\t1',
    'account\tcdx1\tpro\t0\t1\t\t0\tcdx1\t' .. tostring(now) .. '\t300\tfresh\t',
    'bar\tcdx1\tpro\t0\t5h\t20\t80\t\t' .. tostring(now + 3600) .. '\t3600\t18000',
    'bar\tcdx1\tpro\t0\tweekly\t30\t70\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
  }, '\n')
  files['gemini-usage-render.tsv'] = table.concat({
    'meta\tok\t1',
    'account\tgem_pro\tpro\t1\t1\t\t0\tgem_pro\t' .. tostring(now) .. '\t300\tfresh\t',
    'account\tgem_free\tfree\t0\t1\t\t0\tgem_free\t' .. tostring(now) .. '\t300\tfresh\t',
    'bar\tgem_pro\tpro\t1\tgemini-5h\t25\t75\t\t' .. tostring(now + 3600) .. '\t3600\t18000',
    'bar\tgem_pro\tpro\t1\tgemini-weekly\t40\t60\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
    'bar\tgem_pro\tpro\t1\targon\t15\t85\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
    'bar\tgem_pro\tpro\t1\topus-5h\t100\t0\t\t' .. tostring(now + 3600) .. '\t3600\t18000',
    'bar\tgem_pro\tpro\t1\topus-weekly\t50\t50\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
    'bar\tgem_free\tfree\t0\tgemini-weekly\t10\t90\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
    'bar\tgem_free\tfree\t0\tother-weekly\t60\t40\t\t' .. tostring(now + 3600) .. '\t3600\t604800',
  }, '\n')
end

setup_gemini_companion_fixture()
width, height = 608, 532
local narrow_companion = draw()
assert(#narrow_companion.rows == 5, '1 Codex + 2 Gemini accounts with companions produce 5 rows')
for _, rect in ipairs(narrow_companion.rows) do
  assert(rect.h == 24, 'narrow single-column companion and primary rows use 24px pitch')
end
assert(narrow_companion.names['gem_pro'] == 2, 'Pro Gemini renders primary and companion rows')
assert(narrow_companion.names['gem_free'] == 2, 'Free Gemini renders primary and companion rows')
assert(#narrow_companion.bars['gem_pro'] == 5, 'Pro Gemini primary (3) + companion (2) keep all 5 bars')
assert(#narrow_companion.bars['gem_free'] == 2, 'Free Gemini primary (1) + companion (1) keep both bars')

-- All first bars in the single column must align on the same x-origin despite the inline icon suffix.
local first_bar_x = narrow_companion.bars['cdx1'][1].x
assert(narrow_companion.bars['gem_pro'][1].x == first_bar_x, 'Gemini Pro primary bar aligns with column origin')
assert(narrow_companion.bars['gem_pro'][4].x == first_bar_x, 'Gemini Pro companion bar aligns with column origin')
assert(narrow_companion.bars['gem_free'][1].x == first_bar_x, 'Gemini Free primary bar aligns with column origin')
assert(narrow_companion.bars['gem_free'][2].x == first_bar_x, 'Gemini Free companion bar aligns with column origin')

-- No leading Other prefix on companion rows, and danger color applies uniformly to companion name + parens + icon.
local danger_open_parens, danger_close_parens, inline_claude_marks = 0, 0, 0
local gem_pro_colors = {}
for _, lbl in ipairs(narrow_companion.labels) do
  assert(lbl.value ~= 'Other', 'companion rows must omit leading Other bar prefix')
  if lbl.value == 'gem_pro' then gem_pro_colors[#gem_pro_colors + 1] = lbl.color end
  if lbl.value == ' (' and lbl.color == ui.danger then danger_open_parens = danger_open_parens + 1 end
  if lbl.value == ')' and lbl.color == ui.danger then danger_close_parens = danger_close_parens + 1 end
end
for _, mark in ipairs(narrow_companion.marks) do
  if mark.x >= 56 then
    inline_claude_marks = inline_claude_marks + 1
    if mark.color == ui.danger then
      assert(mark.size == 10, 'inline claude mark uses 10px icon size')
    end
  end
end
assert(inline_claude_marks == 2, 'both Gemini companion rows draw an inline claude mark')
assert(#gem_pro_colors == 2 and gem_pro_colors[1] == ui.ink and gem_pro_colors[2] == ui.danger,
  'only the exhausted companion row turns danger color while its primary row stays ink')
assert(danger_open_parens == 1 and danger_close_parens == 1,
  'companion parentheses inherit danger color when a companion bar is full')

-- Wide 112px two-column layout balances and paginates cleanly with Gemini companion rows.
setup_gemini_companion_fixture()
width, height = 1248, 112
local wide_companion = draw()
assert(not wide_companion.footer, '5 rows (1 Codex + 4 Gemini) fit in two 112px columns without paging')
assert_filled_columns(wide_companion)
assert(#wide_companion.rows == 5, 'wide two-column layout renders all primary and companion rows')

-- Overflowing wide layout with many Gemini primary + companion rows rotates all pages cleanly.
reset_fixture()
local gemini_overflow = {'meta\tok\t1'}
for i = 1, 8 do
  local lbl = 'gem' .. i
  window_counts[lbl] = 4
  gemini_overflow[#gemini_overflow + 1] = table.concat({
    'account', lbl, 'pro', '0', '1', '', '0', lbl, tostring(now), '300', 'fresh', '',
  }, '\t')
  for _, w in ipairs({
    {'gemini-5h', 18000}, {'gemini-weekly', 604800},
    {'opus-5h', 18000}, {'opus-weekly', 604800},
  }) do
    gemini_overflow[#gemini_overflow + 1] = table.concat({
      'bar', lbl, 'pro', '0', w[1], '35', '65', '', tostring(now + 3600), '3600', tostring(w[2]),
    }, '\t')
  end
end
files['gemini-usage-render.tsv'] = table.concat(gemini_overflow, '\n')
width, height, now = 1248, 112, 120000
local gem_seen_rows = 0
for _ = 1, 2 do
  local p = draw()
  assert(#p.footers == 2, 'overflowing Gemini companion layout paginates both columns')
  for _, bar_list in pairs(p.bars) do
    for _, bar in ipairs(bar_list) do
      assert(bar.y + bar.h <= height - 16, 'paged Gemini companion bars stay above footer')
    end
  end
  gem_seen_rows = gem_seen_rows + #p.rows
  now = now + 30
end
assert(gem_seen_rows == 16, 'wide paging across 2 pages visits all 8 primary + 8 companion Gemini rows')

os.time = original_time
print('rate-limit-panel responsive layout OK')
