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
shared.truncate_title = function(_, value) return value end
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
  local bar = h == 4 or h == 10
  if bar and color ~= ui.line and color ~= ui.canvas and color ~= ui.derived then
    frame.fills[#frame.fills + 1] = rect
  end
  if color == ui.line and bar then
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
    local expected = ui.width(nil, 'cdx1', 14)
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

local function reset_fixture()
  accounts, window_counts, files = {}, {}, {}
end

-- Wide panels stack providers in two columns: every window keeps a bar, columns
-- start level, and the tallest one reaches the bottom edge.
local function band(specs, panel_width)
  reset_fixture()
  for _, spec in ipairs(specs) do
    for index = 1, spec.count do add_account(spec.provider, spec.provider .. index, false, spec.windows) end
  end
  width, height, now = panel_width, 240, 120000
  return draw()
end
local specs = {
  {provider = 'codex', count = 4, windows = {'5h', 'weekly'}},
  {provider = 'gemini', count = 2, windows = {'gemini-5h', 'gemini-weekly'}},
  {provider = 'cursor', count = 3, windows = {'auto', 'api'}},
}
for _, panel_width in ipairs({840, 1176, 1816}) do
  local wide = band(specs, panel_width)
  assert(not wide.footer, 'fitting columns must not paginate')
  local lowest, headings = 0, {}
  for _, label in ipairs(accounts) do
    assert(wide.names[label] == 1 and #wide.bars[label] == 2, 'every account keeps its windows: ' .. label)
    for _, bar in ipairs(wide.bars[label]) do
      assert(bar.w >= 60, 'every band bar needs usable width')
      lowest = math.max(lowest, bar.y + bar.h)
    end
  end
  for _, text in ipairs(wide.labels) do
    if text.value == 'Codex' or text.value == 'Antigravity' or text.value == 'Cursor' then
      headings[#headings + 1] = text.y
    end
  end
  table.sort(headings)
  assert(#headings == 3 and headings[1] == headings[2] and headings[3] > headings[2],
    'the two largest providers start level and the smallest goes underneath')
  assert(height - lowest == 3, 'the tallest column reaches the shared bottom edge')
end

-- The heading says who needs attention: out first, then whoever runs out soonest.
local outlook = renderer._test.provider_outlook
local function row(name, used, remaining, extra)
  local account = {provider = 'Codex', label = name, windows = {}}
  account.windows[1] = {label = 'weekly', used_percent = used, window_seconds = 604800,
    reset_at_epoch = now + remaining, reset_after_seconds = remaining}
  account.windows[2] = extra
  return {name = name, account = account, windows = account.windows}
end
local day = 86400
local function says(rows)
  local result = outlook(rows)
  return result and (result.name or '') .. result.text, result and result.color
end
local said, color = says({row('a', 10, 3.5 * day), row('b', 80, 3.5 * day)})
assert(said == 'b out in 21h' and color == ui.caution, 'the soonest to run out is named: ' .. tostring(said))
said, color = says({row('b', 80, 3.5 * day), row('c', 100, 2 * day)})
assert(said == 'c back in 2d 0h' and color == ui.danger, 'an exhausted account outranks the rest')
said = says({row('c', 100, 2 * day, {label = 'monthly', used_percent = 100, window_seconds = 30 * day,
  reset_at_epoch = now + 9 * day, reset_after_seconds = 9 * day})})
assert(said == 'c back in 9d 0h', 'an account is back once every exhausted window has reset')
said, color = says({row('a', 50, 3.5 * day)})
assert(said == 'lasts to reset' and color == ui.muted, 'even use lasts to the reset')
assert(says({row('a', 30, 6.9 * day)}) == nil, 'a window that just opened makes no prediction')
local stale = row('a', 100, 2 * day)
stale.account.stale = true
assert(says({stale}) == nil, 'stale readings make no prediction')

local solo = band({{provider = 'opencode', count = 1, windows = {'5h', 'weekly', 'monthly'}}}, 1176)
local solo_rows = {}
for _, text in ipairs(solo.labels) do solo_rows[text.value] = true end
assert(solo_rows['5h'] and solo_rows['7d'] and solo_rows['30d'] and solo_rows.opencode1
  and #solo.bars.opencode1 == 3, 'a lone account keeps its named windows side by side')

assert(solo.bars.opencode1[3].x > width / 2, 'a lone provider uses the whole width')

-- A provider whose rows break across pages keeps its whole label on each of them.
band({{provider = 'codex', count = 9, windows = {'5h', 'weekly'}},
  {provider = 'cursor', count = 7, windows = {'auto', 'api'}},
  {provider = 'gemini', count = 4, windows = {'gemini-5h', 'gemini-weekly'}}}, 1176)
local reached = {}
for _ = 1, 4 do
  local tops = {}
  for _, text in ipairs(draw().labels) do
    if text.value == 'Cursor' or text.value == 'Antigravity' then
      tops[#tops + 1] = text.y
      reached[text.value] = true
      assert(text.y + 15 <= height - 16, 'the outlook under ' .. text.value .. ' stays above the footer')
    end
  end
  assert(#tops < 2 or math.abs(tops[1] - tops[2]) >= 60, 'stacked labels never overlap')
  now = now + 30
end
assert(reached.Cursor and reached.Antigravity, 'paging reaches every provider')

-- Overflowing columns rotate until every account has been shown once.
band({{provider = 'codex', count = 17, windows = {'5h', 'weekly'}}}, 1176)
local seen = {}
for _ = 1, 10 do
  local page = draw()
  assert(page.footer, 'an overflowing column reports the visible range')
  for label in pairs(page.names) do
    seen[label] = true
    for _, bar in ipairs(page.bars[label]) do assert(bar.y + bar.h <= height - 16, 'bars stay above the footer') end
  end
  now = now + 30
end
for _, label in ipairs(accounts) do
  -- Ten pages outlast the 300-second freshness limit, which only dims readings.
  assert(seen[label], 'band paging must reach ' .. label)
end

-- Backblaze egress displays its usage/allowance readout with caution (80-99%)
-- and danger (>=100%) coloring while keeping the Backblaze brand mark.
width, height, now = 608, 300, 120000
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

-- The band keeps companion rows beside their primary account.
setup_gemini_companion_fixture()
width, height = 1176, 240
local band_companion = draw()
assert(band_companion.names['gem_pro'] == 2 and #band_companion.bars['gem_pro'] == 5
  and #band_companion.bars['gem_free'] == 2, 'band companion rows keep every window')
assert(#band_companion.marks == 2, 'both companion rows carry the Claude mark')

-- `columns` puts up to four providers next to each other under their headings.
local original_getenv = os.getenv
os.getenv = function(name) return name == 'RATE_LIMIT_PANEL_LAYOUT' and 'columns' or original_getenv(name) end
renderer = dofile(root .. '/conky/rate-limit-panel-renderer.lua')(shared, '/fixture')
os.getenv = original_getenv
local function headings_of(result)
  local found = {}
  for _, text in ipairs(result.labels) do
    if text.value == 'Codex' or text.value == 'Cursor' or text.value == 'Antigravity' or text.value == 'OpenCode' then
      found[#found + 1] = text
    end
  end
  return found
end
specs[4] = {provider = 'opencode', count = 1, windows = {'5h', 'weekly', 'monthly'}}
local side = band(specs, 1176)
local headings = headings_of(side)
assert(#headings == 4 and not side.footer, 'four providers fit next to each other')
for index = 2, 4 do
  assert(headings[index].y == headings[1].y and headings[index].x > headings[index - 1].x, 'headings share one line')
end
for _, label in ipairs(accounts) do
  assert(#side.bars[label] == window_counts[label], 'every account keeps its windows: ' .. label)
end
local lone = side.bars.opencode1
assert(lone[1].x == lone[3].x and lone[1].y < lone[2].y and lone[2].y < lone[3].y,
  'a lone account has a row per window')
-- A column that overflows must not push its neighbours past the bottom edge.
specs[1].count = 8
specs[5] = {provider = 'backblaze', count = 1, windows = {'monthly'}}
assert(band(specs, 1176).footer, 'too many rows still page')

os.time = original_time
print('rate-limit-panel responsive layout OK')
