-- Managed-account identity and freshness through the real cache parsers and
-- drawing boundary. No native Cairo dependency in CI.
local root = arg[1]
local shared = dofile(root .. '/conky/renderer-shared.lua')
local ui = shared.ui
local now = 1800000000
local original_time = os.time
os.time = function() return now end
local files = {}
local function account(label, id, selected, freshness, resets)
  return table.concat({'account', label, '', selected and '1' or '0', '1', '', '0',
    id, tostring(now - 60), '300', freshness or 'fresh', resets or ''}, '\t')
end
local function bar(label, id, window, used, source)
  return table.concat({'bar', label, '', '0', window, tostring(used), tostring(100 - used), '',
    tostring(now + 300000), '300060', '604800', id, source}, '\t')
end
local a, b, c, d, e = string.rep('a', 64), string.rep('b', 64), string.rep('c', 64), string.rep('d', 64), string.rep('e', 64)
files['codex-usage-render.tsv'] = table.concat({
  account('dual', a, true), account('alias', a, false),
  account('second', b, false), account('third', c, false),
  'account\tunknown\t\t0\t0\tNo measurement\t0',
  bar('dual', a, 'weekly', 20, 'codex/secondary'),
  bar('second', b, 'weekly', 40, 'codex/secondary'),
  bar('third', c, 'weekly', 60, 'codex/secondary'),
}, '\n')
files['cursor-usage-render.tsv'] = table.concat({
  account('cursor', d, false), account('stale', e, false, 'stale'),
  bar('cursor', d, 'api', 10, 'cursor/api'), bar('cursor', d, 'included', 30, 'cursor/included'),
  bar('stale', e, 'api', 99, 'cursor/api'),
}, '\n')
shared.read_file = function(path) return files[path:match('/([^/]+)$')] end
local renderer = dofile(root .. '/conky/rate-limit-panel-renderer.lua')(shared, '/fixture')
local test = renderer._test
local usage = test.read_ai_usage()
assert(#usage.accounts == 6, 'stable identities must join aliases without adding quota rows')
local rows = {}
for _, row in ipairs(usage.accounts) do rows[row.label] = row end
assert(not rows.alias, 'alias rows must join the stable identity')
assert(rows.dual.is_selected and rows.dual.account_id == a, 'selected managed row keeps its hashed identity')
assert(rows.second.account_id == b and rows.third.account_id == c, 'each managed row keeps its hashed identity')
assert(rows.unknown.account_id == nil, 'legacy rows stay outside the managed identity contract')
assert(#test.get_row_windows(rows.cursor) == 2, 'Cursor API and Included windows are both retained')
assert(test.get_row_windows(rows.cursor)[2].label == 'included', 'Included must never be relabeled Auto')
local pace = test.calculate_provider_average_pace(usage.accounts, 'Codex')
local expected = 40 - (604800 - 300000) / 604800 * 100
assert(math.abs(pace - expected) < 0.0001, 'each stable account contributes once at baseline unknown-tier weight')
assert(not test.account_shows_pace(usage.accounts, rows.stale), 'stale measurements do not show pace ticks')
assert(test.calculate_provider_average_pace({rows.stale}, 'Cursor') == nil, 'stale quota cannot add apparent capacity')
local reset = rows.second.windows[1].reset_at_epoch
rows.second.windows[1].reset_at_epoch = now
assert(test.account_is_stale(rows.second), 'an elapsed reset invalidates a still-young cached fresh reading')
rows.second.windows[1].reset_at_epoch = reset

local frame, current, width, height
ui.draw = function(callback)
  ui.refresh_theme()
  callback({}, width, height)
end
ui.width = function(_, value, size) return #tostring(value) * (size or 13.5) * 0.6 end
ui.mark = function() return true end
ui.line_between = function() end
ui.icon = function(_, name)
  frame.icons[#frame.icons + 1] = name
end
ui.text = function(cr, value, x, y, opts)
  if frame and frame.texts then frame.texts[value] = true end
  if rows[value] then
    current = value
    frame.names[value] = {x = x, y = y, width = opts.width}
  end
  return ui.width(cr, value, opts and opts.size)
end
ui.rect = function(_, x, y, w, h, color)
  assert(x >= 0 and x + w <= width + 0.001 and y >= 0 and y + h <= height + 0.001, 'all shapes fit')
  if color == ui.raised then frame.selected = frame.selected + 1 end
  if color == ui.line and h == 3 then
    frame.bars[current] = frame.bars[current] or {}
    table.insert(frame.bars[current], {x=x, y=y, w=w})
  end
end
for _, theme in ipairs({'dark', 'light'}) do
  files['desktop-theme'] = theme
  for _, panel_width in ipairs({368, 608, 880, 1200, 1248, 1600}) do
    width, height = panel_width, panel_width >= 1200 and 112 or 300
    frame = {icons={}, names={}, bars={}, texts={}, selected=0}
    renderer.draw()
    assert(ui.theme == theme, 'exercise both real palettes')
    assert(frame.texts['Incl'], 'Cursor included pool renders with shortened Incl label')
    assert(not frame.texts['Included'], 'Cursor included pool must not render with full Included label')
    assert(#frame.icons == 0, 'availability icons are retired')
    assert(frame.selected == 0, 'rotation selection does not highlight a row')
    local two_col = panel_width >= 1200
    local col_w = two_col and math.floor(panel_width / 2) or panel_width
    local provider_width = col_w < 760 and 56 or 64
    for label, name in pairs(frame.names) do
      local col_x = (two_col and name.x >= panel_width / 2) and math.floor(panel_width / 2) or 0
      assert(name.x == col_x + provider_width,
        'account names must sit flush after the provider gutter: ' .. label)
      local expected_width = ui.width(nil, 'unknown', 13.5)
      if two_col and name.x >= panel_width / 2 then
        expected_width = ui.width(nil, 'cursor', 13.5)
      end
      assert(math.abs(name.width - expected_width) < 0.001,
        'each column closes the gap its own rows share')
    end
    for _, label in ipairs({'dual', 'second', 'third', 'unknown', 'cursor', 'stale'}) do
      assert(frame.names[label], 'every managed row must be drawn once: ' .. label)
    end
    local dual, second, third = frame.bars.dual[1], frame.bars.second[1], frame.bars.third[1]
    assert(dual.x == second.x and second.x == third.x and dual.w == second.w and second.w == third.w,
      'selection must not move bar or reset columns')
    assert(#frame.bars.cursor == 2, 'both supplied Cursor pools survive drawing at compact widths')
  end
end

now = now + 301
for _, label in ipairs({'dual', 'second', 'third', 'cursor', 'stale'}) do
  assert(test.account_is_stale(rows[label]), 'cached measurements expire after 300 seconds even when fetches stop')
end
assert(test.calculate_provider_average_pace(test.read_ai_usage().accounts, 'Codex') == nil,
  'cached fresh strings cannot extend measurement lifetime')

-- The JSON fallback must honor the same measurement fields and freshness gate.
files['codex-usage-render.tsv'], files['cursor-usage-render.tsv'] = nil, nil
files['codex-usage.json'] = string.format([[{"ok":true,"accounts":[
  {"label":"json","accountId":"%s","isSelected":false,"freshness":"fresh","observedAt":%d,"maxAgeSeconds":300,
   "windows":[{"label":"weekly","sourceName":"codex/secondary","usedPercent":23,
     "windowSeconds":604800,"resetAtEpoch":%d}]}]}]], a, now - 30, now + 300000)
local json_row = test.read_ai_usage().accounts[1]
assert(json_row.account_id == a, 'JSON managed identity requires freshness')
assert(not json_row.is_selected, 'JSON preserves selection')
assert(not test.account_is_stale(json_row), 'JSON preserves measurement time')
assert(json_row.windows[1].source_name == 'codex/secondary', 'JSON preserves quota identity')
files['codex-usage.json'] = string.format([[{"ok":true,"accounts":[
  {"label":"legacy","accountId":"%s","localAvailable":true,"cloudAvailable":true,
   "availabilityGeneratedAt":%d,"observedAt":%d,"maxAgeSeconds":300,"windows":[]}]}]], a, now, now)
local legacy_row = test.read_ai_usage().accounts[1]
assert(legacy_row.account_id == nil, 'freshness alone gates the managed account contract')

files['codex-usage-render.tsv'] = table.concat({
  account('dual', a, true, 'fresh', '2'),
  account('alias', a, false),
  account('second', b, false, 'fresh', ''),
  account('third', c, false),
  'account\tunknown\t\t0\t0\tNo measurement\t0',
  bar('dual', a, 'weekly', 20, 'codex/secondary'),
  bar('second', b, 'weekly', 40, 'codex/secondary'),
  bar('third', c, 'weekly', 60, 'codex/secondary'),
}, '\n')
local counted = {}
for _, row in ipairs(test.read_ai_usage().accounts) do counted[row.label] = row end
assert(counted.dual.resets_available == 2, 'a reported banked-reset count survives the render cache')
assert(counted.second.resets_available == nil, 'a blank count is unknown, not zero')
assert(counted.third.resets_available == nil, 'an omitted count stays unknown')
width, height = 608, 300
frame = {icons={}, names={}, bars={}, texts={}, selected=0}
renderer.draw()
assert(frame.texts["''"], 'two banked resets render as apostrophes after the name')
assert(not frame.texts['2'], 'the reset count is not drawn as a number')
assert(frame.bars.dual[1].x == frame.bars.second[1].x and frame.bars.second[1].x == frame.bars.third[1].x,
  'apostrophes do not move the shared bar origin')
assert(frame.names.dual.x == frame.names.second.x and frame.names.second.x == frame.names.third.x,
  'names stay flush when apostrophes are shown')
local unit = ui.width(nil, "'", 13.5)
local longest = ui.width(nil, 'unknown', 13.5)
assert(math.abs(frame.names.dual.width - (longest - 2 * unit)) < 0.001,
  'the name keeps the width left after its own apostrophes')
assert(math.abs(frame.bars.dual[1].x - (frame.names.second.x + longest + 4)) < 0.001,
  'bars start at the end of the longest name plus the shared clearance')
files['codex-usage-render.tsv'] = nil
files['codex-usage.json'] = string.format(
  [[{"ok":true,"accounts":[{"label":"json","accountId":"%s","freshness":"fresh","observedAt":%d,"rateLimitResetsAvailable":0,"windows":[]}]}]], a, now)
assert(test.read_ai_usage().accounts[1].resets_available == 0, 'a reported zero stays zero')

-- Self-describing accountColumns / barColumns in meta must protect against
-- column insertions, deletions, and reordering without duplicating accounts.
files['codex-usage.json'] = nil
files['codex-usage-render.tsv'] = table.concat({
  table.concat({
    'meta', 'ok', '1', 'updatedAt', '2026-12-02T14:46:50+00:00', 'error', '',
    'accountColumns',
    'label,planType,isSelected,ok,error,staleCache,localAvailable,accountId,availabilityGeneratedAt,observedAt,maxAgeSeconds,freshness,cloudAvailable,rateLimitResetsAvailable',
    'barColumns',
    'account,planType,isSelected,window,usedPercent,remainingPercent,extraFlag,resetsAt,resetAtEpoch,resetAfterSeconds,windowSeconds,accountId,sourceName',
  }, '\t'),
  table.concat({
    'account', 'aryk', 'plus', '0', '1', '', '0',
    '1', a, tostring(now - 30), tostring(now - 30), '300', 'fresh', '0', '2',
  }, '\t'),
  table.concat({
    'account', 'kian', 'go', '1', '1', '', '0',
    '1', b, tostring(now - 30), tostring(now - 30), '300', 'fresh', '0', '1',
  }, '\t'),
  table.concat({
    'bar', 'aryk', 'plus', '0', 'weekly', '25', '75', 'ignored',
    '2026-12-09T12:00:00+00:00', tostring(now + 300000), '300000', '604800', a, 'codex/secondary',
  }, '\t'),
  table.concat({
    'bar', 'kian', 'go', '1', 'monthly', '10', '90', 'ignored',
    '2027-01-01T14:00:00+00:00', tostring(now + 2592000), '2592000', '2592000', b, 'codex/monthly',
  }, '\t'),
}, '\n')
local shifted = test.read_ai_usage()
assert(#shifted.accounts == 2, 'shifted accountColumns must join bars by accountId without duplicating rows')
local by_label = {}
for _, row in ipairs(shifted.accounts) do by_label[row.label] = row end
assert(by_label.aryk.account_id == a and by_label.aryk.observed_at == now - 30,
  'shifted accountColumns reads accountId and observedAt by name')
assert(by_label.aryk.freshness == 'fresh' and by_label.aryk.resets_available == 2,
  'shifted accountColumns reads freshness and banked resets by name')
assert(not test.account_is_stale(by_label.aryk), 'shifted fresh measurement is not stale')
assert(#by_label.aryk.windows == 1 and by_label.aryk.windows[1].used_percent == 25
  and by_label.aryk.windows[1].source_name == 'codex/secondary',
  'shifted barColumns joins window metrics and sourceName by name')
assert(by_label.kian.is_selected and by_label.kian.resets_available == 1
  and #by_label.kian.windows == 1 and by_label.kian.windows[1].window_seconds == 2592000,
  'accounts observed in the same second stay distinct when schema columns shift')

-- Omitting an optional column from accountColumns leaves it nil rather than reading a neighbor.
files['codex-usage-render.tsv'] = table.concat({
  'meta\tok\t1\taccountColumns\tlabel,planType,isSelected,ok,error,staleCache,accountId,observedAt,maxAgeSeconds,freshness',
  table.concat({'account', 'trimmed', 'plus', '0', '1', '', '0', c, tostring(now - 20), '300', 'fresh', '99'}, '\t'),
}, '\n')
local trimmed = test.read_ai_usage().accounts[1]
assert(trimmed.account_id == c and trimmed.resets_available == nil,
  'absent optional column in accountColumns must stay nil')

os.time = original_time
print('managed rate-limit consumer OK')
