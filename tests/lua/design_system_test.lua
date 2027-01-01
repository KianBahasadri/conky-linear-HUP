-- Shared component contracts: bounded paging, severity geometry, and the
-- vector path reader every Lucide icon and provider mark depends on.
local root = arg[1]
local ui = dofile(root .. '/conky/renderer-shared.lua').ui

-- A bounded passive list must eventually expose every record, exactly once
-- per cycle, without requesting a record outside the cached dataset.
local original_time = os.time
for count = 0, 40 do
  for capacity = 1, 12 do
    local seen = {}
    local pages = math.max(1, math.ceil(count / capacity))
    for page = 0, pages - 1 do
      os.time = function() return page * 30 end
      local first, last, label = ui.page(count, capacity)
      assert(last - first + 1 <= capacity)
      assert(last <= count)
      assert((label ~= '') == (pages > 1))
      for index = first, last do
        assert(not seen[index], 'record repeated within one complete cycle')
        seen[index] = true
      end
    end
    for index = 1, count do assert(seen[index], 'record never displayed') end
  end
end

-- Rows fit the region untouched; a list that overflows gives up one row of
-- height to the footer that reports the visible range.
os.time = function() return 0 end
local first, last, label = ui.rows(4, 200, 44)
assert(first == 1 and last == 4 and label == '', 'a fitting list must not page')
local _, overflow_last, overflow_label = ui.rows(40, 200, 44)
assert(overflow_last == 4 and overflow_label ~= '', 'an overflowing list reserves its footer')
local _, footer_last = ui.rows(4, 200, 44, 0, true)
assert(footer_last == 4, 'a reserved footer must not drop a fitting record')
os.time = original_time

-- Variable-height records fit within available height and drop extras without paging.
local fits_first, fits_last, fits_label = ui.stack({26, 26, 44}, 200, 0)
assert(fits_first == 1 and fits_last == 3 and fits_label == '', 'a fitting stack must return all records')
local _, reserved_last = ui.stack({26, 26, 44}, 200, 0, true)
assert(reserved_last == 3, 'a reserved footer must not drop a fitting record')

-- Overflowing stack: drops extras, never pages or rotates.
local over_first, over_last, over_label = ui.stack({44, 44, 44, 44, 44}, 120, 0)
assert(over_first == 1 and over_last == 2 and over_label == '', 'overflowing stack must drop extras and not page')

local over_footer_first, over_footer_last = ui.stack({44, 44, 44, 44}, 100, 0, true)
assert(over_footer_first == 1 and over_footer_last == 1, 'overflowing stack with footer reserves footer space')

local tall_first, tall_last = ui.stack({200, 26}, 100, 0)
assert(tall_first == 1 and tall_last == 1, 'an oversized first record is still displayed')

-- Variable-height records pack whole rows into pages and rotate.
os.time = function() return 0 end
local pack_first, pack_last, pack_label = ui.pack({18, 18, 36, 18}, 200, 0)
assert(pack_first == 1 and pack_last == 4 and pack_label == '', 'a fitting pack must not page')
local _, page_last, page_label = ui.pack({18, 18, 36, 18, 18, 18, 18, 18, 18, 18}, 90, 0)
assert(page_last == 3 and page_label ~= '', 'an overflowing pack reserves its footer and pages whole records')
os.time = function() return 30 end
local page2_first = ui.pack({18, 18, 36, 18, 18, 18, 18, 18, 18, 18}, 90, 0)
assert(page2_first > 1, 'pack pages rotate')
os.time = original_time

assert(ui.radius('danger') == 0, 'danger shapes are square')
assert(ui.radius('caution') == 4, 'caution shapes are intermediate')
assert(ui.radius('good') == 6 and ui.radius(nil, 10) == 10, 'good shapes keep the base radius')

-- Path data is parsed once per frame for every icon and mark; a silently
-- dropped command would leave a mark half-drawn on the desktop.
local operations = {}
local point = {0, 0}
local function record(name)
  return function(_, ...)
    local args = {...}
    operations[#operations + 1] = name
    if #args >= 2 then point = {args[#args - 1], args[#args]} end
  end
end
cairo_move_to, cairo_line_to, cairo_curve_to = record('move'), record('line'), record('curve')
cairo_close_path, cairo_arc, cairo_arc_negative = record('close'), record('arc'), record('arc')
cairo_save, cairo_restore = function() end, function() end
cairo_translate, cairo_rotate, cairo_scale = function() end, function() end, function() end

local function commands(d)
  operations, point = {}, {0, 0}
  ui.path({}, d)
  return table.concat(operations, ' ')
end
assert(commands('M0 0 L10 10') == 'move line', 'absolute lines are drawn')
assert(commands('m1 1 l2 2 z') == 'move line close', 'relative commands are drawn')
assert(commands('M0 0 h5 v5') == 'move line line', 'shorthand axes become lines')
assert(commands('M0 0 C1 1 2 2 3 3 S4 4 5 5') == 'move curve curve', 'smooth curves reflect')
assert(commands('M0 0 Q1 1 2 2 T4 4') == 'move curve curve', 'quadratics become cubics')
assert(commands('M0 0 A5 5 0 0 1 10 0') == 'move arc', 'elliptical arcs are drawn')
commands('M2 2 L5 5 Z l1 1')
assert(point[1] == 3 and point[2] == 3, 'close returns to the subpath start')

for name, paths in pairs(ui.icons) do
  for _, d in ipairs(paths) do
    assert(commands(d):find('move'), 'icon ' .. name .. ' has an unreadable path')
  end
end
for name, mark in pairs(ui.marks) do
  assert(#mark.view == 4 and mark.ratio > 0, 'mark ' .. name .. ' needs a viewBox and ratio')
  for _, piece in ipairs(mark.paths) do
    assert(commands(piece.d):find('move'), 'mark ' .. name .. ' has an unreadable path')
  end
end

cairo_new_path, cairo_stroke, cairo_fill = function() end, function() end, function() end
cairo_set_line_width = function() end
cairo_set_line_cap = function() end
cairo_set_line_join = function() end
cairo_set_source_rgba = function() end
cairo_text_extents_t = { create = function() return { width = 10, x_advance = 10 } end }
cairo_text_extents = function() end
cairo_select_font_face, cairo_set_font_size, cairo_show_text = function() end, function() end, function() end

-- Bars clamp their fills and keep the pace tick inside the track.
local real_rect, drawn = ui.rect, {}
ui.rect = function(_, x, y, w, h, color) drawn[#drawn + 1] = {x = x, w = w, color = color} end
ui.bar({}, 10, 0, 200, {{130, ui.danger}, {25, ui.muted}}, 150)
assert(drawn[1].color == ui.line and drawn[1].w == 200, 'the track spans the full width')
assert(drawn[2].w == 200 and drawn[3].w == 50, 'fills are percentages of the track, clamped at its end')
assert(drawn[4].color == ui.derived and drawn[4].x + drawn[4].w == 210, 'the tick stays inside the track')
drawn = {}
ui.bar({}, 0, 0, 100, {})
assert(#drawn == 1, 'a bar without readings is only its track')
drawn = {}
ui.bar({}, 0, 0, 100, {{1, ui.accent}}, 0, 10)
assert(drawn[2].w == 10, 'any use shows at least a thick bar\'s round cap')
assert(drawn[3].x == 0 and drawn[4].x == 0, 'the gap around a tick stays inside the track')
ui.rect = real_rect

-- A dial's round fill ends at its reading and never passes the track.
local real_arc, real_text, arcs = cairo_arc, ui.text, {}
cairo_arc = function(_, _, _, _, from, to) arcs[#arcs + 1] = math.deg(to - from) end
ui.text = function() return 0 end
ui.dial({}, 'CPU', '50', '%', 40, 40, 30, 0.5, 0.7)
assert(math.abs(arcs[1] - 270) < 0.01 and arcs[2] < 135 and arcs[2] > 120, 'half a reading fills half the dial')
arcs = {}
ui.dial({}, 'CPU', '—', '', 40, 40, 30)
assert(#arcs == 1, 'a missing reading is only its track')
cairo_arc, ui.text = real_arc, real_text

-- Some glyphs draw wider than their cursor advance.
-- A label given its measured width must survive ui.text's ink-based truncation.
local metrics = {
  PT = {width = 14, x_advance = 13},
  ['PT '] = {width = 14, x_advance = 16},
  ['P...'] = {width = 15, x_advance = 15},
  ['...'] = {width = 9, x_advance = 9},
}
local drawn_text
cairo_text_extents = function(_, value, extents)
  local measured = assert(metrics[value], 'unexpected text measurement: ' .. value)
  extents.width, extents.x_advance = measured.width, measured.x_advance
end
cairo_show_text = function(_, value) drawn_text = value end
local advance = ui.text({}, 'PT', 0, 18, {size = 11, width = ui.width({}, 'PT', 11)})
assert(drawn_text == 'PT', 'a fitting project acronym must not become an ellipsis')
assert(advance == 13, 'drawing keeps the font advance for following text')
assert(ui.width({}, 'PT ', 11) == 16, 'measurement must also preserve trailing spacing')
ui.text({}, 'PT', 0, 18, {size = 11, width = 12})
assert(drawn_text == '...', 'a genuinely constrained project acronym still truncates')

-- HiDPI scaling: ui.draw scales Cairo by conky_ui_scale and hands logical dimensions
-- to the renderer callback, while leaving default 1x rendering unscaled.
local scale_calls = {}
local saved_cairo_scale = cairo_scale
local saved_create, saved_destroy, saved_surface_destroy = cairo_create, cairo_destroy, cairo_surface_destroy
local saved_window, saved_surface = conky_window, conky_surface
cairo_scale = function(_, sx, sy) scale_calls[#scale_calls + 1] = {sx, sy} end
cairo_create = function() return {} end
cairo_destroy = function() end
cairo_surface_destroy = function() end
conky_surface = function() return {} end
conky_window = {width = 376, height = 224}

local got_w, got_h
conky_ui_scale = 2
ui.draw(function(_, w, h) got_w, got_h = w, h end)
assert(#scale_calls == 1 and scale_calls[1][1] == 2 and scale_calls[1][2] == 2, 'ui.draw must scale Cairo at 2x')
assert(got_w == 188 and got_h == 112, 'ui.draw must pass logical dimensions at 2x')

scale_calls = {}
conky_ui_scale = nil
ui.draw(function(_, w, h) got_w, got_h = w, h end)
assert(#scale_calls == 0, 'ui.draw must not call cairo_scale at 1x')
assert(got_w == 376 and got_h == 224, 'ui.draw keeps raw dimensions at 1x')

cairo_scale = saved_cairo_scale
cairo_create, cairo_destroy, cairo_surface_destroy = saved_create, saved_destroy, saved_surface_destroy
conky_window, conky_surface = saved_window, saved_surface

print('design-system components OK')
