-- Characterization harness: cache parse, due-today filter, grouping by due date,
-- and title fitting. Run via tests/test_lua_renderers.py; a nonzero exit means an
-- assertion failed.
local root = arg[1]
local cache_root = arg[2]

local shared = dofile(root .. '/conky/renderer-shared.lua')
local factory = dofile(root .. '/conky/linear-card-renderer.lua')

local failures = 0

local function eq(actual, expected, label)
  if actual ~= expected then
    print('FAIL ' .. label .. ': expected ' .. string.format('%q', tostring(expected))
      .. ', got ' .. string.format('%q', tostring(actual)))
    failures = failures + 1
  end
end

local function write_cards(json)
  os.execute('mkdir -p "' .. cache_root .. '/cache"')
  local file = io.open(cache_root .. '/cache/linear-cards.json', 'w')
  if not file then
    print('FAIL could not write ' .. cache_root .. '/cache/linear-cards.json')
    os.exit(1)
  end
  file:write(json)
  file:close()
end

local function visible(json)
  if json then write_cards(json) end
  local renderer = factory(shared, cache_root)
  return #renderer.visible_cards(renderer.read_cards().cards)
end

os.remove(cache_root .. '/cache/linear-cards.json')
eq(visible(), 0, 'missing cache has no cards')
eq(visible('{}'), 0, 'empty payload has no cards')

local plain = {}
for index = 1, 6 do plain[index] = string.format('{"identifier":"HUP-%d","title":"Task %d"}', index, index) end
eq(visible('{"cards":[' .. table.concat(plain, ',') .. ']}'), 6, 'every plain card is visible')

-- A due-today unfinished card hides everything not due/done/backlog/competition.
table.insert(plain, 1, '{"identifier":"R","title":"red","dueToday":true}')
eq(visible('{"cards":[' .. table.concat(plain, ',') .. ']}'), 1, 'due work hides the rest')
plain[1] = '{"identifier":"R","title":"red","dueToday":true,"done":true}'
eq(visible('{"cards":[' .. table.concat(plain, ',') .. ']}'), 7, 'done card does not trigger the filter')

-- Structural characters and nested arrays inside strings/objects must not
-- truncate a card before its state flags are read.
eq(visible([[{"cards":[
  {"identifier":"R","title":"close } [ bracket","metadata":{"nested":[1,2]},"dueToday":true},
  {"identifier":"HUP-2","title":"hidden"}
]}]]), 1, 'nested JSON and braces in title preserve due-today filter')
eq(visible('{"cards":[{"identifier":"broken","title":"unterminated}]}'), 0, 'malformed cache degrades to an empty panel')

write_cards('{"cards":[{"identifier":"KIAN-123   KIAN-456   HUP-1","title":"Task with emoji","projectName":"Clusterfork","projectIcon":"🌀","labels":["backend","needs review"]}]}')
local parsed = factory(shared, cache_root).read_cards()
eq(#parsed.cards, 1, 'one card parsed')
eq(parsed.cards[1].project_name, 'Clusterfork', 'card retains project name')
eq(parsed.cards[1].project_icon, '🌀', 'card retains project icon')
eq(parsed.cards[1].identifier, '123   456   HUP-1', 'merged IDs drop only the KIAN prefix')
eq(parsed.cards[1].label, 'backend, needs review', 'card retains every issue label')

-- Title font stepping and truncation:
-- Titles start at 16px and do not wrap: if a title overflows one line, try
-- 15px, 14px, then 13px. If 13px still overflows, truncate on line 1 with ellipsis.
local current_font_size = 15
cairo_text_extents_t = cairo_text_extents_t or { create = function() return {} end }
cairo_set_font_size = function(_cr, size) current_font_size = size end
cairo_select_font_face = function() end
cairo_text_extents = function(_cr, value, extents)
  extents.width = #value * current_font_size
end

local linear_inst = factory(shared, cache_root)
local card_width = 200

local r_short = linear_inst.title_layout({}, {title = 'Short title'}, card_width)
eq(r_short.size, 16, 'short title stays at 16px')

local r15 = linear_inst.title_layout({}, {title = '123456 abcdef'}, card_width)
eq(r15.size, 15, 'title overflowing 16px steps down to 15px')

local r14 = linear_inst.title_layout({}, {title = '123456 abcdefg'}, card_width)
eq(r14.size, 14, 'title overflowing 15px steps down to 14px')

local r13 = linear_inst.title_layout({}, {title = '123456 abcdefgh'}, card_width)
eq(r13.size, 13, 'title overflowing 14px steps down to 13px')

local rover = linear_inst.title_layout({}, {title = '123456 abcdefghi'}, card_width)
eq(rover.size, 13, 'title overflowing 13px stays at 13px')
eq(rover.text:sub(-3), '...', 'title overflowing 13px is truncated with ellipsis')

-- Groups follow the deadline; undated work falls back to its workflow state.
local function card(title, due, iso, extra)
  local result = {title = title, due_date = due or '', due_iso = iso or '', competition_due_date = '',
    state = 'Todo', project_name = 'P', identifier = '1', label = ''}
  for key, value in pairs(extra or {}) do result[key] = value end
  return result
end
local function layout(cards, count, height)
  local parts = {}
  local columns, page = linear_inst.build_columns(cards, count, height or 600)
  for _, column in ipairs(columns) do
    local names = {}
    for _, entry in ipairs(column) do
      names[#names + 1] = (entry.heading and entry.task.group.name .. ':' or '') .. entry.task.card.title
    end
    parts[#parts + 1] = table.concat(names, ' ')
  end
  return table.concat(parts, ' | '), page
end
local original_time = os.time
local now = original_time({year = 2026, month = 11, day = 12, hour = 9})
os.time = function(date) return date and original_time(date) or now end
local dated = {
  card('later', 'Nov 22', '2026-11-22'), card('sat', 'Nov 14', '2026-11-14'), card('tmr', 'Tomorrow', '2026-11-13'),
  card('now', 'Today', '2026-11-12', {due_today = true}), card('late', 'Overdue · Nov 11', '2026-11-11', {due_today = true}),
}
eq(layout(dated, 5), 'Overdue:late Today:now | Tomorrow:tmr Saturday:sat | Later:later',
  'deadlines run down the columns in order, with weekdays inside a week')
eq(layout({card('a'), card('b', '', '', {state = 'In Progress'}), card('c', 'Today', '', {done = true})}, 5),
  'In progress:b To do:a | Done:c', 'undated and finished work keep their own groups')
local many = {}
for index = 1, 9 do many[index] = card(tostring(index)) end
eq(layout(many, 5), 'To do:1 2 3 | To do:4 5 6 | To do:7 8 9', 'a few tasks stay in readable runs')
eq(layout(many, 2), 'To do:1 2 3 4 5 | To do:6 7 8 9', 'a day continues in the next column under its heading')
local finished = {}
for index = 1, 7 do finished[index] = card(tostring(index), '', '', {done = true}) end
eq(layout(finished, 5, 192), 'Done:1 2 3 4 5 6 7', 'seven finished tasks share one short card')
local shown, page = layout(many, 2, 200)
local first = tonumber(page:match('^(%d+)'))
eq(page, first == 1 and '1–4 of 9' or first == 5 and '5–8 of 9' or '9–9 of 9', 'overflow rotates through full pages')
eq(shown:match('%d+'), tostring(first), 'a page starts at the task its footer names')
local lead = linear_inst.build_columns(dated, 5, 600)[1][1].task.group.lead
eq(lead, false, 'late work already stands out')
eq(linear_inst.build_columns({dated[2], dated[3]}, 5, 600)[1][1].task.group.lead, true, 'the nearest day takes the emphasis')

local function meta(value)
  return linear_inst.metadata(linear_inst.build_columns({value}, 1, 600)[1][1].task)
end
eq(meta(card('x', 'Nov 22', '2026-11-22', {label = 'Bug'})), 'Nov 22, P, 1, Bug', 'Later keeps its date in the metadata')
eq(meta(card('x', 'Overdue · Nov 11', '2026-11-11')), 'Nov 11, P, 1', 'overdue drops the word its heading already says')
eq(meta(card('x', 'Tomorrow', '2026-11-13')), 'P, 1', 'a date named by the heading is not repeated')
eq(meta(card('x', '', '', {competition_due_date = 'Nov 20'})), 'Nov 20, P, 1', 'competition deadlines count as deadlines')
os.time = original_time

if failures > 0 then
  print(failures .. ' failure(s)')
  os.exit(1)
end
print('linear-card characterization OK')
