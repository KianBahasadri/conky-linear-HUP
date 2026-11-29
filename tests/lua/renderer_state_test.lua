-- Exercise the real cache adapters and display decisions without a Cairo
-- dependency in CI. Record semantic output at the shared drawing boundary.
local root = arg[1]
local shared = dofile(root .. '/conky/renderer-shared.lua')
local ui = shared.ui
local files, labels, trails, dashes, rects, lines, text_calls = {}, {}, {}, {}, {}, {}, {}
local marks, icons, badges = {}, {}, {}
local width, height = 1136, 420
shared.read_file = function(path) return files[path:match('/([^/]+)$')] end
shared.wrap_title = function(_, value) return {value} end
ui.draw = function(callback) callback({}, width, height) end
ui.font = function() end
ui.text = function(_, value, _, _, opts)
  labels[#labels + 1] = tostring(value)
  text_calls[#text_calls + 1] = {text = tostring(value), color = opts and opts.color}
  return #tostring(value) * 6
end
ui.width = function(_, value) return #tostring(value) * 6 end
ui.rect = function(_, x, y, w, h, color) rects[#rects + 1] = {x = x, y = y, w = w, h = h, color = color} end
ui.circle = function() end
ui.line_between = function(_, x1, y1, x2, y2, color)
  lines[#lines + 1] = {x1 = x1, y1 = y1, x2 = x2, y2 = y2, color = color}
end
ui.dash = function(_, x1, y1, x2, y2, color) dashes[#dashes + 1] = {x1 = x1, y1 = y1, x2 = x2, y2 = y2, color = color} end
ui.polygon = function() end
ui.polyline = function(_, points, color)
  trails[#trails + 1] = {points = points, color = color}
end
ui.icon = function(_, name, x, y, size)
  icons[#icons + 1] = {name = name, x = x, y = y, size = size}
  return true
end
ui.mark = function(_, key, x, y, size)
  marks[#marks + 1] = {key = key, x = x, y = y, size = size}
  return true
end
ui.group = function(_, alpha, callback) callback() end
ui.badge = function(_, value, x, y, kind, opts)
  labels[#labels + 1] = value
  local w = #value * 6 + 16
  badges[#badges + 1] = {x = opts and opts.right and x - w or x, y = y, w = w, kind = kind}
  return w
end
ui.callout = function(_, label, message) labels[#labels + 1] = label .. ': ' .. message; return 36 end
ui.metric = function(_, label, value) labels[#labels + 1] = label; labels[#labels + 1] = value end
ui.reading = function(_, _, value, unit) labels[#labels + 1] = value .. (unit or '') end
local arc_gauge_calls = {}
ui.arc_gauge = function(_, icon, value, unit, x, y, width, opts)
  labels[#labels + 1] = value .. (unit or '')
  arc_gauge_calls[#arc_gauge_calls + 1] = {icon = icon, value = value, unit = unit, opts = opts}
end
ui.emoji = function(_, glyph) labels[#labels + 1] = glyph; return 12 end
local original_time = os.time
os.time = function(date) return date and original_time(date) or 120000 end

local function draw(name)
  labels, trails, dashes, rects, lines, text_calls = {}, {}, {}, {}, {}, {}
  marks, icons, badges = {}, {}, {}
  dofile(root .. '/conky/' .. name)(shared, '/fixture').draw()
end
local function has(value)
  for _, label in ipairs(labels) do if label:find(value, 1, true) then return true end end
  return false
end
local function text_color_for(value)
  for _, call in ipairs(text_calls) do
    if call.text == value then return call.color end
  end
  return nil
end

files['codex-usage-render.tsv'] = table.concat({
  'meta\tok\t1',
  'account\tcached\tplus\t1\t0\texpired\t1',
  'bar\tcached\tplus\t1\t5h\t95\t5\t\t119999\t0\t18000',
  'bar\tcached\tplus\t1\tweekly\t42\t58\t\t130000\t10000\t604800',
}, '\n')
draw('rate-limit-panel-renderer.lua')
assert(has('Refresh'), 'expired reset must request refresh')
assert(has('2h') and has('46m'), 'unexpired cached quota must remain visible')
assert(not has('95%'), 'expired quota must not remain a usable reading')
files['codex-usage-render.tsv'] = 'meta\tok\t0\naccount\tbroken\tplus\t0\t0\tUnauthorized\t0'
draw('rate-limit-panel-renderer.lua')
assert(has('Retrying: Unauthorized'), 'failed account must not disappear')

files['rate-limit-usage-history.tsv'] = '1\tcodex\tfullacct\tweekly\t600000\t40.0\n'
files['codex-usage-render.tsv'] = table.concat({
  'meta\tok\t1',
  'account\tfullacct\tplus\t0\t1\t\t0',
  'bar\tfullacct\tplus\t0\tweekly\t100\t0\t\t600000\t480000\t604800',
}, '\n')
draw('rate-limit-panel-renderer.lua')
local bar_fills = {}
for _, rect in ipairs(rects) do
  if rect.h == 3 and rect.color ~= ui.line then
    bar_fills[#bar_fills + 1] = rect
  end
end
assert(#bar_fills == 2, 'full split bar must draw both prior and today segments')
assert(bar_fills[1].color == ui.muted, 'before-today segment on a full bar must stay muted')
assert(bar_fills[2].color == ui.danger, 'today segment on a full bar must be red')
files['rate-limit-usage-history.tsv'] = nil

files['github-contributions.json'] = [[{"ok":true,"contributions":[
  {"date":"2026-09-01","level":2}]}]]
draw('github-tracker-renderer.lua')
assert(#labels == 0, 'the github tracker must stay free of text')

-- The map itself stays free of text.
files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t5\tdaysInMonth\t30\telapsedFraction\t0.1667',
  'provider\taws\tAWS\tffffff\tmetered\t1\t0\t0.3\t1.7\t1\tcache\t$3 now / $10 cap',
  'history\taws\t1\t0.1',
  'history\taws\t3\t0.2',
}, '\n')
draw('billing-renderer.lua')
assert(not has('AWS') and not has('Forecast over limit'), 'the budget map must stay free of provider summary text')
for _, trail in ipairs(trails) do
  assert(trail.color ~= ui.accent or #trail.points < 2,
    'observed history must not bridge missing calendar days')
end

local billing_mod = dofile(root .. '/conky/billing-renderer.lua')(shared, '/fixture')
local test_prep = billing_mod._test.prepare
local model_sub = test_prep({elapsed = 0.2, day = 6, days_in_month = 30, providers = {
  {id = 'aws', code = 'AWS', ok = true, stale = false, current_pressure = 0.3, forecast_pressure = 0.5, forecast_available = true, history = {}}
}})
assert(model_sub.maximum == 100, 'under-limit providers keep baseline 100 scale')

local model_mod = test_prep({elapsed = 0.2, day = 6, days_in_month = 30, providers = {
  {id = 'aws', code = 'AWS', ok = true, stale = false, current_pressure = 0.3, forecast_pressure = 1.6, forecast_available = true, history = {}}
}})
assert(model_mod.maximum == 160, 'overage expands scale to largest supplied percentage')

local model_high = test_prep({elapsed = 0.2, day = 6, days_in_month = 30, providers = {
  {id = 'bsm', code = 'BSM', ok = true, stale = false, current_pressure = 0.5, forecast_pressure = 3.9, forecast_available = true, history = {}}
}})
assert(model_high.maximum == 390, 'overage expands scale without capping at 200%')

files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t6\tdaysInMonth\t30\telapsedFraction\t0.2',
  'provider\tbsm\tBSM\tffffff\tallowance\t1\t0\t0.5\t3.9\t1\tblacksmith\t$5 now',
}, '\n')
draw('billing-renderer.lua')
local found_endpoint = false
local far_edge
for _, line in ipairs(lines) do
  if (line.color == ui.line or line.color == ui.danger) and line.y1 == line.y2 and (not far_edge or line.y1 < far_edge.y1) then
    far_edge = line
  end
end
assert(far_edge, 'the maximum-usage edge must be horizontal')
for _, rect in ipairs(rects) do
  if rect.color == ui.danger then
    found_endpoint = true
    assert(math.abs(rect.y + 3.5 - far_edge.y1) < 0.001, 'trajectory must end on the maximum-usage edge')
    assert(math.abs(rect.x + 3.5 - far_edge.x2) < 0.001,
      'trajectory must reach the month-end corner')
  end
end
assert(found_endpoint, 'forecast overage endpoint marker must be drawn')

local model_caution = test_prep({elapsed = 0.2, day = 6, days_in_month = 30, providers = {
  {id = 'aws', code = 'AWS', ok = true, stale = false, current_pressure = 0.1, forecast_pressure = 0.75, forecast_available = true, history = {}}
}})
assert(model_caution.items[1].severity == 'caution', 'forecast at 75% triggers caution')

files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t6\tdaysInMonth\t30\telapsedFraction\t0.2',
  'provider\taws\tAWS\tffffff\tmetered\t1\t0\t0.1\t0.45\t1\taws\t$1 now',
}, '\n')
draw('billing-renderer.lua')
assert(#rects == 0, 'trajectories under 50% usage omit the forecast endpoint')
local has_forecast_connector = false
for _, dash in ipairs(dashes) do
  if dash.color == ui.derived then has_forecast_connector = true end
end
assert(not has_forecast_connector, 'trajectories under 50% usage omit the predicted line')

-- Runway providers share a current coordinate without hiding each other's logo.
width, height = 316, 128
files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t6\tdaysInMonth\t30\telapsedFraction\t0.2',
  'provider\topenrouter\tOR\tffffff\tprepaid\t1\t0\t0\t0.6\t1\tcredits\t$12 left',
  'provider\ttinfoil\tTF\tffffff\tprepaid\t1\t0\t0\t0.8\t1\tcredits\t$10 left',
}, '\n')
draw('billing-renderer.lua')
assert(#marks == 2 and marks[1].key == 'openrouter' and marks[2].key == 'tinfoil',
  'both runway providers must draw their own vector logo')
assert(marks[2].x - marks[1].x > marks[1].size * 1.2,
  'coincident logos must not overlap')
local origin = (marks[1].x + marks[2].x) / 2
assert(#dashes == 2 and math.abs(dashes[1].x1 - origin) < 0.001
  and math.abs(dashes[2].x1 - origin) < 0.001,
  'forecast paths must start at the exact shared data coordinate')
files['billing-usage-render.tsv'] = files['billing-usage-render.tsv']:gsub('elapsedFraction\t0%.2', 'elapsedFraction\t0.999', 1)
draw('billing-renderer.lua')
for _, mark in ipairs(marks) do
  assert(mark.x - mark.size * 0.6 >= 0 and mark.x + mark.size * 0.6 <= width,
    'coincident logos must fit at the month-end window edge')
end

local billing_file = 'billing-usage-render.tsv'
local fresh_azure = 'provider\tazure\tAZR\t38bdf8\tprepaid\t1\t0\t0.3\t0.7\t1\tazure-credits'
files[billing_file] = table.concat({
  'meta\tok\t1\tday\t15\tdaysInMonth\t30\telapsedFraction\t0.5',
  fresh_azure, 'history\tazure\t14\t0.25',
}, '\n')
draw('billing-renderer.lua')
local fresh_mark = marks[1]
assert(fresh_mark.key == 'azure' and #badges == 0, 'fresh Azure uses the normal marker')

local stale_azure = fresh_azure:gsub('\tprepaid\t1\t0\t', '\tprepaid\t1\t1\t', 1)
for _, meta in ipairs({
  'meta\tok\t1\tday\t15\tdaysInMonth\t30\telapsedFraction\t0.5',
  'meta\tok\t1\tday\t24\tdaysInMonth\t30\telapsedFraction\t0.8',
}) do
  files[billing_file] = table.concat({meta, stale_azure, 'history\tazure\t14\t0.25', 'history\tazure\t15\t0.3'}, '\n')
  draw('billing-renderer.lua')
  assert(marks[1].x == fresh_mark.x and marks[1].y == fresh_mark.y, 'stale Azure must stay at the last observation')
  assert(dashes[1].x1 == fresh_mark.x and dashes[1].y1 == fresh_mark.y, 'stale forecast must use its original starting point')
  for _, trail in ipairs(trails) do
    for _, point in ipairs(trail.points) do
      assert(point[1] <= fresh_mark.x, 'stale Azure must not add samples to the trail')
    end
  end
  local badge = badges[1]
  assert(has('Re-authenticate') and badge.kind == 'danger' and badge.x > fresh_mark.x + fresh_mark.size / 2,
    'stale Azure needs a red re-authentication badge to the right of its mark')
end

local month_end = 'meta\tok\t1\tday\t30\tdaysInMonth\t30\telapsedFraction\t1'
files[billing_file] = month_end .. '\n' .. fresh_azure
draw('billing-renderer.lua')
local final_day_x = marks[1].x
files[billing_file] = table.concat({month_end, stale_azure, 'history\tazure\t30\t0.3'}, '\n')
draw('billing-renderer.lua')
assert(marks[1].x == final_day_x, 'same-day stale Azure keeps the month-end marker inset')
assert(badges[1].x >= 0 and badges[1].x + badges[1].w < final_day_x - marks[1].size / 2,
  'the badge must fit beside the marker near month-end without moving it')
width, height = 1136, 420

files['weather-status.json'] = [[{"ok":true,"temperature":16,"aqi":23}]]
files['workouts-status.json'] = [[{"ok":true,"weekRuns":4,"lastDistanceText":"2.6 km","lastPaceText":"5:53 /km",
  "lastRunPaceText":"5:12 /km","lastScoreText":"26:10",
  "lastDurationText":"29:25","lastHeartRateShortText":"168 bpm","lastCadenceShortText":"80 spm",
  "lastAgeText":"2d ago","lastAgeDays":2,
  "progressVerdict":"Better","progressKind":"good","trendText":"−0:42","fitnessBaselineScore":34.0,
  "recent":[{"distanceUnits":3.0,"runUnits":null,"score":null,"fitness":34.2,"inWindow":true,"isLast":false},
    {"distanceUnits":5.0,"runUnits":4.1,"score":36.4,"fitness":35.0,"inWindow":true,"isLast":true}]}]]
files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"22d ago","ageDays":22,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Better","progressKind":"good","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
width, height = 188, 112
draw('weather-renderer.lua')
assert(not has('AQI') and not has('Temp') and has('2.6km') and has('199.1 lb') and has('−2.3'),
  'replace the old weather metrics while preserving compact training and weight')
assert(not has('Better') and not has('Worse') and #trails >= 1 and not has('5K 26:10'),
  'legacy caches retain volume and weight while hiding unvalidated fitness predictions')
assert(not has('Weather unavailable'), 'the thermometer belongs to its own window')
assert(has('22d') and has('Aug 13') and has('→ 183 lb'),
  'weight must show compact measurement age, previous comparison date, and goal target')
assert(text_color_for('22d') == ui.danger, 'weigh-in older than 5 days must be red')

-- Weigh-in age coloring thresholds: <=3 days muted, >3 days caution, >5 days danger
files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"3d ago","ageDays":3,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(text_color_for('3d') == ui.muted, 'weigh-in within 3 days must be muted')

files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"4d ago","ageDays":4,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(text_color_for('4d') == ui.caution, 'weigh-in more than 3 days ago must be caution yellow')

files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"6d ago","ageDays":6,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(text_color_for('6d') == ui.danger, 'weigh-in more than 5 days ago must be danger red')

files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"22d ago","ageDays":22,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Better","progressKind":"good","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
local max_trail_y = 0
for _, trail in ipairs(trails) do
  for _, pt in ipairs(trail.points) do
    if pt[2] > max_trail_y then max_trail_y = pt[2] end
  end
end
assert(max_trail_y >= height - 4, 'personal-metrics bands must anchor flush to the bottom of the shared row')
assert(has('5:12/km') and not has('5:53') and not has('−0:42') and not has('Building baseline'),
  'static legacy fallback keeps recorded pace without old fitness changes or input requests')

files['workouts-status.json'] = [[{"ok":true,"lastDateText":"Today","lastAgeDays":0,
  "lastDistanceText":"4.9 km","lastRunPaceText":"6:07 /km","lastLapCount":4,
  "lastStrengthText":"32 push · 12 pull · 44 sit","lastHeartRateShortText":"151 bpm",
  "trainingDuration":"34:32","trainingWeather":"~10°C 50%","trainingWeatherShort":"~10°50%","trainingWeatherMinimal":"~10°C",
  "trainingHeadline":"4 laps · 34:32","trainingShortHeadline":"4 laps",
  "trainingDetail":"32 push · 12 pull · 44 sit","trainingShortDetail":"32/12/44 reps",
  "trainingPace":"Run 6:07/km","trainingComparison":"","trainingKind":"neutral",
  "volumeChanges":{"volumeRunMeters":1600,"volumePushups":11,"volumePullups":3,"volumeSitups":14},
  "combinedWork":{"value":160,"change":60,"changePercent":60,"forecast":[{"step":1,"value":170},{"step":2,"value":180}]},
  "recent":[{"combinedWorkIndex":100,"combinedWorkBreak":true,"isLast":false},
    {"combinedWorkIndex":160,"combinedWorkBreak":false,"isLast":true}]}]]
os.time = function(date) return date and original_time(date) or 120000 end
width = 188
draw('weather-renderer.lua')
assert(has('4.9km') and has('6:07/km') and has('32/12/44') and has('151') and has('34:32') and has('Work 160') and has('~10°C 50%') and not has('RPE'),
  'compact summary must retain distance, pace, reps, HR, timing, combined work, and exercise-time weather together')
assert(#icons == 2 and icons[1].name == 'rotate-cw' and icons[2].name == 'heart',
  'lap count and heart rate use compact vector symbols')
local blue = ui.theme == 'light' and '2563b8' or '72aaff'
local rising, projected = 0, 0
for _, line in ipairs(lines) do
  if line.color == blue then
    assert(line.y2 < line.y1, 'more combined work must make the observed curve rise')
    rising = rising + 1
  end
end
for _, dash in ipairs(dashes) do
  if dash.color == ui.derived then projected = projected + 1 end
end
assert(rising == 1 and projected == 2 and text_color_for('~10°C 50%') == ui.derived,
  'one blue observed curve must be separate from the two dashed purple projected steps')
width = 132
local generic_width = ui.width
ui.width = function(_, value) return (utf8.len(tostring(value)) or #tostring(value)) * 7 end
draw('weather-renderer.lua')
assert(has('4.9km') and has('6:07/km') and has('32/12/44') and has('151') and has('34:32') and not has('32 push'),
  'narrow screens use compact complete repetition totals')
local static_labels = table.concat(labels, '|')
os.time = function(date) return date and original_time(date) or 120012 end
draw('weather-renderer.lua')
assert(table.concat(labels, '|') == static_labels and has('4.9km') and has('Work +60%'),
  'all workout metrics must stay static as time passes')
files['workouts-status.json'] = files['workouts-status.json']:gsub('"combinedWorkBreak":false', '"combinedWorkBreak":true')
draw('weather-renderer.lua')
for _, line in ipairs(lines) do
  assert(line.color ~= blue, 'the combined curve must not bridge missing recorded work')
end
ui.width = generic_width
width = 188
draw('thermometer-renderer.lua')
assert(has('Weather') and has('unavailable') and not has('199.1 lb'), 'a legacy cache cannot invent a weekly comparison')
height = 70
files['workouts-status.json'] = [[{"ok":true,"lastDistanceText":"2.6 km","lastRunPaceText":"5:12 /km","lastDurationText":"29:25"}]]
os.time = function(date) return date and original_time(date) or 120000 end
draw('weather-renderer.lua')
assert(has('2.6km') and has('199.1 lb') and not has('1/2'),
  'a shortened window must retain both static workout and weight summaries')
assert(not has('Weather unavailable'), 'compact summaries must not overlap')
os.time = function(date) return date and original_time(date) or 120030 end
draw('weather-renderer.lua')
assert(has('199.1 lb') and has('2.6km') and not has('2/2'), 'shortened summaries must never paginate')
assert(not has('Weather unavailable'), 'compact summaries must not overlap')
width, height = 1136, 124
files['weight-status.json'] = [[{"ok":true,"stale":true,"lastWeightText":"199.1 lb"}]]
draw('weather-renderer.lua')
assert(has('199.1 lb') and has('Stale'), 'an incomplete upload must keep and mark cached weight')
files['weight-status.json'] = [[{"ok":false,"error":"No openScale backup uploaded yet"}]]
draw('weather-renderer.lua')
assert(has('No openScale backup uploaded yet') and not has('199.1 lb'),
  'missing weight data must explain itself without inventing a weight')

-- A settled repository must collapse to its name: no badge, and no branch
-- unless it sits somewhere other than the default. Anything unsettled keeps
-- its badge, and the badge names the worst thing true of the repository.
files['git-status.json'] = [[{"ok":true,"stale":false,"repos":[
  {"name":"alpha","ok":true,"branch":"main","state":"clean","actions":"ok"},
  {"name":"bravo","ok":true,"branch":"release/2.4","state":"clean","actions":"ok"},
  {"name":"charlie","ok":true,"branch":"main","state":"dirty","actions":"ok","modified":2},
  {"name":"delta","ok":true,"branch":"main","state":"dirty","actions":"fail","modified":1},
  {"name":"echo","ok":true,"branch":"main","state":"conflict","actions":"ok","conflicted":3},
  {"name":"foxtrot","ok":true,"branch":"main","state":"clean","actions":"run"}]}]]
height = 420
draw('git-status-renderer.lua')
assert(has('alpha') and has('bravo') and has('charlie'), 'every repository must appear')
assert(not has('Passed'), 'a passing run must not put a badge on a settled repository')
assert(not has('Clean'), 'a settled repository must not spend a line saying so')
assert(has('release/2.4'), 'an off-default branch is the reason to read a settled line')
assert(has('Dirty') and has('M2'), 'an unsettled repository keeps its badge and counts')
assert(has('CI failed'), 'a failed run outranks the working tree it was run against')
assert(has('Conflicts'), 'a conflict outranks every other state')
assert(has('CI running'), 'a clean repository with a live run is not settled')
files['git-status.json'] = '{"ok":false,"stale":false,"error":"gh timed out","repos":[]}'
draw('git-status-renderer.lua')
assert(has('Unavailable') and has('gh timed out'), 'an empty fleet must explain itself')

files['linear-cards.json'] = [[{"cards":[
  {"identifier":"KIAN-100","title":"Ship emoji","projectName":"Clusterfork","projectIcon":"🌀","state":"In Progress"},
  {"identifier":"KIAN-101","title":"No icon","projectName":"Plain Project","projectIcon":"","state":"Todo"},
  {"identifier":"KIAN-102","title":"Fix crash","projectName":"WidgetProj","label":"Bug","labels":["Bug","backend"],"dueDate":"Sep 09","state":"In Progress"},
  {"identifier":"KIAN-103","title":"Urgent task","projectName":"UrgProj","label":"Follow up","dueDate":"Sep 10","urgent":true}
]}]]
draw('linear-card-renderer.lua')
assert(has('Clusterfork') and has('🌀'), 'card with project emoji must render both')
assert(has('Plain Project'), 'card without emoji must render project name')
assert(has('Ship emoji') and has('100'), 'card title and issue number must render')
assert(not has('KIAN-'), 'redundant team prefix must not render')
assert(not has('In Progress'), 'in-progress state label must not render')
assert(not has('Todo'), 'todo state label must not render')
assert(has('Bug, backend') and has('Follow up'), 'issue labels and legacy single labels must render')
assert(has('Sep 09'), 'deadlines must render upstairs')
assert(has('Urgent · Sep 10'), 'urgent cards with deadlines must render both upstairs')
assert(has('102') and has('103'), 'all issue numbers must render')

local original_popen = io.popen
io.popen = function() return nil end
files['stat'] = 'cpu  1000 200 300 4000 50 10 20 0\n'
files['meminfo'] = 'MemTotal: 16000000 kB\nMemAvailable: 8000000 kB\n'
files['route'] = 'eth0\t00000000\t0102A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n'
files['dev'] = 'eth0: 1000000 0 0 0 0 0 0 0 500000 0 0 0 0 0 0 0\n'
files['resource-net-peaks.tsv'] = '# hour_epoch rx_peak_bps tx_peak_bps network_id\n119999 5000000 1000000 eth0@192.168.2.1\n'
draw('resource-monitor-renderer.lua')
assert(has('50%'), 'memory percentage must render')

-- Test resource monitor peak hold and slowed decay
local res_mod = dofile(root .. '/conky/resource-monitor-renderer.lua')(shared, '/fixture')
arc_gauge_calls = {}
os.time = function() return 1000 end
files['meminfo'] = 'MemTotal: 100000 kB\nMemAvailable: 20000 kB\n' -- 80% RAM
res_mod.draw()
local ram_peak_1 = res_mod._test.peaks['ram']
assert(ram_peak_1 == 80, 'initial peak equals reading: ' .. tostring(ram_peak_1))
assert(arc_gauge_calls[2].opts.peak == 80 and arc_gauge_calls[2].opts.peak_hold == true, 'passes peak and peak_hold')

-- 10 seconds later, reading drops to 40%.
-- Decay is 0.05% (0.0005) of max (100) per second = 0.05 / sec.
-- In 10 seconds, decay is 0.5. Peak should be 80 - 0.5 = 79.5%.
os.time = function() return 1010 end
files['meminfo'] = 'MemTotal: 100000 kB\nMemAvailable: 60000 kB\n' -- 40% RAM
res_mod.draw()
local ram_peak_2 = res_mod._test.peaks['ram']
assert(math.abs(ram_peak_2 - 79.5) < 0.01, 'decayed peak after 10s should be 79.5%: ' .. tostring(ram_peak_2))

-- 2 seconds later, reading spikes to 90%. Peak should immediately push up to 90%.
os.time = function() return 1012 end
files['meminfo'] = 'MemTotal: 100000 kB\nMemAvailable: 10000 kB\n' -- 90% RAM
res_mod.draw()
local ram_peak_3 = res_mod._test.peaks['ram']
assert(ram_peak_3 == 90, 'spike immediately pushes peak to 90%: ' .. tostring(ram_peak_3))

os.time = original_time
io.popen = original_popen
print('renderer data and state semantics OK')
