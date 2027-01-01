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
ui.text = function(_, value, x, y, opts)
  labels[#labels + 1] = tostring(value)
  text_calls[#text_calls + 1] = {text = tostring(value), x = x, y = y, color = opts and opts.color}
  return #tostring(value) * 6
end
ui.width = function(_, value, _, mono) return utf8.len(tostring(value)) * (mono and 5 or 6) end
ui.rect = function(_, x, y, w, h, color) rects[#rects + 1] = {x = x, y = y, w = w, h = h, color = color} end
local circles = {}
ui.circle = function(_, x, y, r, color) circles[#circles + 1] = {x = x, y = y, r = r, color = color} end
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
ui.status = function(_, value, _, _, kind)
  labels[#labels + 1] = value
  badges[#badges + 1] = {text = value, kind = kind}
  return #value * 7
end
ui.callout = function(_, label, message) labels[#labels + 1] = label .. ': ' .. message; return 36 end
ui.dial = function(_, _, value, unit) labels[#labels + 1] = value .. (unit or '') end
ui.emoji = function(_, glyph) labels[#labels + 1] = glyph; return 12 end
local original_time = os.time
os.time = function(date) return date and original_time(date) or 120000 end

local function draw(name)
  labels, trails, dashes, rects, lines, text_calls = {}, {}, {}, {}, {}, {}
  marks, icons, badges, circles = {}, {}, {}, {}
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
  if rect.h == 10 and rect.color ~= ui.line and rect.color ~= ui.canvas then
    bar_fills[#bar_fills + 1] = rect
  end
end
assert(#bar_fills == 2, 'full split bar must draw the whole fill and its earlier part')
assert(bar_fills[1].color == ui.danger, 'the fill on a full bar must be danger')
assert(bar_fills[2].color == ui.muted and math.abs(bar_fills[2].w - bar_fills[1].w * 0.4) < 0.001,
  'usage from before today must stay muted on a full bar')
files['rate-limit-usage-history.tsv'] = nil

files['github-contributions.json'] = [[{"ok":true,"contributions":[
  {"date":"2026-09-01","level":2}]}]]
draw('github-tracker-renderer.lua')
assert(#labels == 0 and #rects > 0, 'the calendar begins with its squares and adds no text')
files['github-contributions.json'] = files['github-contributions.json']:gsub('"ok":true', '"ok":true,"stale":true')
draw('github-tracker-renderer.lua')
assert(has('Stale') and #rects > 0, 'a stale calendar says so beside its squares')
for _, rect in ipairs(rects) do assert(rect.w == rect.h, 'contribution days are square') end

-- Every provider shares one month-by-percentage plane.
local function text_call(value)
  for _, call in ipairs(text_calls) do if call.text == value then return call end end
end
files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t5\tdaysInMonth\t30\telapsedFraction\t0.1667',
  'provider\taws\tAWS\tffffff\tmetered\t1\t0\t0.3\t1.6\t1\tcache',
  'provider\tazure\tAZR\tffffff\tprepaid\t1\t0\t0.2\t0.4\t1\tcache',
  'provider\ttinfoil\tTF\tffffff\tprepaid\t1\t0\t0.1\t0\t0\tcache',
  'provider\tblacksmith\tBSM\tffffff\tallowance\t0\t0\t0\t0\t0\tcache',
  'history\taws\t1\t0.1', 'history\taws\t2\t0.15', 'history\taws\t4\t0.2',
}, '\n')
width, height = 300, 166
draw('billing-renderer.lua')
assert(has('AWS') and has('160%') and has('over on 19') and has('Azure') and has('40%') and has('Limit') and has('Today'),
  'lines are labeled in place')
assert(text_color_for('160%') == ui.danger and text_color_for('40%') == ui.ink, 'only the overrun is colored')
assert(text_color_for('10%') == ui.ink and #dashes == 2, 'a provider without a forecast shows its current usage')
assert(badges[1].text == 'Blacksmith unavailable' and badges[1].kind == 'danger', 'a failed provider is named')
local runs = {}
for _, trail in ipairs(trails) do if #trail.points > 1 then runs[#runs + 1] = #trail.points end end
assert(#runs == 2 and runs[1] == 2 and runs[2] == 2, 'observed history must not bridge missing calendar days')
local limit
for _, rect in ipairs(rects) do if rect.color == ui.muted then limit = rect end end
for _, line in ipairs(dashes) do
  assert(line.x2 == limit.w, 'forecasts end at the month edge')
  assert((line.y2 < limit.y) == (line.color == ui.danger), 'only an overrun crosses the limit line')
end
assert(text_color_for('19') == ui.danger, 'the day an overrun starts is dated')
assert(text_call('AWS').y == 26 and text_call('160%').y == 26 and text_call('40%').y > 48,
  'the highest provider leads the heading and the rest are labeled at their lines')

-- All six supported providers finishing together keep separate labels inside the panel.
local many = {'meta\tok\t1\tday\t1\tdaysInMonth\t30\telapsedFraction\t0'}
for index = 1, 6 do many[#many + 1] = 'provider\tp' .. index .. '\tP' .. index .. '\tffffff\tmetered\t1\t0\t0\t0.02\t1\tcache' end
files['billing-usage-render.tsv'] = table.concat(many, '\n')
draw('billing-renderer.lua')
local previous
for index = 1, 6 do
  local call = assert(text_call('P' .. index), 'every provider keeps its label')
  assert(index > 1 or has('within limit'), 'the heading gives a verdict when nothing runs over')
  assert(call.y <= height - 22 and (index == 1 or call.y > 48) and (not previous or call.y - previous >= 18), 'labels must not overlap')
  previous = call.y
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

local model_caution = test_prep({elapsed = 0.2, day = 6, days_in_month = 30, providers = {
  {id = 'aws', code = 'AWS', ok = true, stale = false, current_pressure = 0.1, forecast_pressure = 0.75, forecast_available = true, history = {}}
}})
assert(model_caution.items[1].severity == 'caution', 'forecast at 75% triggers caution')
assert(not model_caution.first_over, 'a forecast inside the limit has no overrun date')

local function provider(id, current, forecast, stale)
  return {id = id, code = id, ok = true, stale = stale or false, current_pressure = current,
    forecast_pressure = forecast, forecast_available = true, history = {{day = 10, pressure = current}}}
end
local model_over = test_prep({elapsed = 0.5, day = 15, days_in_month = 30, providers = {
  provider('aws', 1.1, 2), provider('tinfoil', 0.5, 1.25), provider('openrouter', 0.5, 1.5), provider('azure', 0.9, 3, true)}})
assert(model_over.first_over.id == 'openrouter' and math.abs(model_over.first_over.over_t - 0.75) < 0.001,
  'only the earliest upcoming overrun from fresh data is dated')

local stale_azure = 'provider\tazure\tAZR\t38bdf8\tprepaid\t1\t1\t0.6\t0.7\t1\tazure-credits\t$6 now'
files['billing-usage-render.tsv'] = table.concat({
  'meta\tok\t1\tday\t24\tdaysInMonth\t30\telapsedFraction\t0.8', stale_azure, 'history\tazure\t15\t0.3'}, '\n')
draw('billing-renderer.lua')
assert(badges[1].text == 'Re-authenticate Azure' and badges[1].kind == 'danger', 'stale Azure asks for a new login')
local last = circles[#circles]
assert(math.abs(last.x - 0.5 * (width - 6)) < 0.001 and dashes[1].x1 == last.x,
  'stale Azure and its forecast must stay at the last observation')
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
width, height = 300, 78
draw('weather-renderer.lua')
assert(not has('AQI') and not has('Temp') and has('2.6') and has('199.1') and has('−2.3'),
  'replace the old weather metrics while preserving compact training and weight')
assert(not has('Better') and not has('Worse') and #trails >= 1 and not has('5K 26:10'),
  'legacy caches retain volume and weight while hiding unvalidated fitness predictions')
assert(not has('Weather unavailable'), 'the thermometer belongs to its own window')
assert(has('22d ago') and not has('goal 183'), 'an old weigh-in shows its age before the goal')
assert(text_color_for('22d ago, ') == ui.danger, 'weigh-in older than 5 days must be red')

-- Weigh-in age coloring thresholds: <=3 days muted, >3 days caution, >5 days danger
files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"3d ago","ageDays":3,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(not has('3d') and has('goal 183'), 'a recent weigh-in shows the goal instead of its age')

files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"4d ago","ageDays":4,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(text_color_for('4d ago, ') == ui.caution, 'weigh-in more than 3 days ago must be caution yellow')

files['weight-status.json'] = [[{"ok":true,"stale":false,"lastWeight":199.1,"lastWeightText":"199.1 lb",
  "lastDateText":"Aug 19","ageText":"6d ago","ageDays":6,"changeText":"−2.3 lb","previousDateText":"Aug 13",
  "progressVerdict":"Steady","progressKind":"neutral","trendDeltaText":"−2.3 lb",
  "goalWeight":183.0,"unit":"lb",
  "recent":[{"value":201.4,"isLast":false},{"value":199.1,"isLast":true}]}]]
draw('weather-renderer.lua')
assert(text_color_for('6d ago, ') == ui.danger, 'weigh-in more than 5 days ago must be danger red')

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
assert(max_trail_y == height - 6 and circles[#circles].y + circles[#circles].r <= height,
  'the weight line ends with the captions of its row')
assert(has('5:12') and has('/km') and has('168') and has('bpm') and not has('5:53') and not has('−0:42') and not has('Building baseline'),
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
files['workouts-status.json'] = files['workouts-status.json']:gsub('"recent":%[.*$',
  '"recent":[{"distanceUnits":2,"combinedWorkIndex":100},{"distanceUnits":0,"combinedWorkIndex":130,"combinedWorkBreak":false},'
  .. '{"distanceUnits":4,"combinedWorkIndex":160,"combinedWorkBreak":false}]}')
width = 260
draw('weather-renderer.lua')
assert(has('4.9') and has('6:07') and has('151') and has('32/12/44') and has('34:32') and has('160') and has('Work +60%'),
  'training keeps distance, pace, heart rate, repetitions, duration, and the work index')
assert(#dashes == 2 and dashes[1].color == ui.accent, 'the work forecast continues as a dashed line')
local first, latest = rects[1], rects[#rects]
assert(latest.h == 30 and first.h == 15 and latest.x + latest.w < width * 0.62 - 18
  and first.y + first.h == latest.y + latest.h, 'session bars share a zero baseline and leave room for the forecast')
assert(latest.color == ui.ink and first.color == ui.ink, 'bars stay quiet under the work line')
for _, call in ipairs(text_calls) do assert(call.x >= 0 and call.x <= width, 'personal metrics stay inside the rail') end
local short_height = height
height = 178
local original_getenv = os.getenv
os.getenv = function(name) return name == 'GITHUB_CALENDAR' and 'horizontal' or original_getenv(name) end
draw('weather-renderer.lua')
os.getenv = original_getenv
assert(has('160') and has('Work') and has('+60%') and has('32/12/44'), 'stacked charts keep every reading')
assert(rects[#rects].w > latest.w and #dashes == 2, 'stacked charts take the full width')
height = short_height
files['workouts-status.json'] = files['workouts-status.json']:gsub('4.9 km', '0.0 km')
  :gsub('"lastAgeDays":0', '"lastAgeDays":12')
width = 200
draw('weather-renderer.lua')
assert(has('32/12/44') and not has('0.0'), 'a session without distance leads with its repetitions')
assert(text_color_for('12d ago') == ui.caution and not has('reps'), 'a long break takes the place of the first unit')
width = 260
draw('thermometer-renderer.lua')
assert(has('Weather unavailable') and not has('199.1'), 'a legacy cache cannot invent a weekly comparison')
height = 70
files['workouts-status.json'] = [[{"ok":true,"lastDistanceText":"2.6 km","lastRunPaceText":"5:12 /km","lastDurationText":"29:25"}]]
os.time = function(date) return date and original_time(date) or 120000 end
draw('weather-renderer.lua')
assert(has('2.6') and has('199.1') and #rects == 0 and not has('1/2'),
  'a shortened window must retain both static workout and weight summaries')
assert(not has('Weather unavailable'), 'compact summaries must not overlap')
os.time = function(date) return date and original_time(date) or 120030 end
draw('weather-renderer.lua')
assert(has('199.1') and has('2.6') and not has('2/2'), 'shortened summaries must never paginate')
assert(not has('Weather unavailable'), 'compact summaries must not overlap')
width, height = 1136, 124
files['weight-status.json'] = [[{"ok":true,"stale":true,"lastWeightText":"199.1 lb"}]]
draw('weather-renderer.lua')
assert(has('199.1') and has('Stale'), 'an incomplete upload must keep and mark cached weight')
files['weight-status.json'] = [[{"ok":false,"error":"No openScale backup uploaded yet"}]]
draw('weather-renderer.lua')
assert(has('No openScale backup uploaded yet') and not has('199.1'),
  'missing weight data must explain itself without inventing a weight')

-- Minecraft is one line: players or the last one seen, then latency and load.
width, height = 300, 20
files['minecraft-status.json'] = [[{"ok":true,"onlinePlayers":3,"latencyMs":25,"serverInfoOk":true,"cpuPercent":12}]]
draw('minecraft-status-renderer.lua')
assert(has('3 online') and has('25 ms, CPU 12%'), 'the server line shows players, latency, and load')
files['minecraft-status.json'] = '{"ok":true,"onlinePlayers":0,"latencyMs":25,"lastPlayerSeenAtEpoch":' .. os.time() - 720 .. '}'
draw('minecraft-status-renderer.lua')
assert(has('last player 12m ago') and not has('CPU'), 'an empty server shows when it was last used')
files['minecraft-status.json'] = '{"ok":false,"error":"timed out"}'
draw('minecraft-status-renderer.lua')
assert(has('Unavailable') and has('timed out'), 'an unreachable server explains itself')

-- A settled repository must collapse to its name: no status, and no branch
-- unless it sits somewhere other than the default. Anything unsettled keeps
-- its status, which names the worst thing true of the repository.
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
assert(not has('Passed'), 'a passing run must not put a status on a settled repository')
assert(not has('Clean'), 'a settled repository must not spend a line saying so')
assert(has('release/2.4'), 'an off-default branch is the reason to read a settled line')
assert(has('2 modified') and has('of 6'), 'an unsettled repository keeps its status and counts')
assert(has('CI failed'), 'a failed run outranks the working tree it was run against')
assert(has('Conflicts'), 'a conflict outranks every other state')
assert(has('CI running'), 'a clean repository with a live run is not settled')
assert(text_color_for('4') == ui.ink and #circles >= 4 and circles[1].color == ui.accent and circles[2].color == ui.danger,
  'the heading counts open repositories, and only trouble gets a warm dot')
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
assert(has('Sep 09') and has('Sep 10') and has('Urgent'), 'deadlines and urgency must render')
assert(has('102') and has('103'), 'all issue numbers must render')
files['linear-cards.json'] = [[{"cards":[
  {"identifier":"A-1","title":"late","dueToday":true,"dueDate":"Overdue · Sep 10"},
  {"identifier":"A-2","title":"now","dueToday":true,"dueDate":"Today"},
  {"identifier":"A-3","title":"finished","done":true}]}]]
draw('linear-card-renderer.lua')
assert(text_color_for('Overdue') == ui.danger and text_color_for('Today') == ui.danger, 'late and due work are danger')
assert(text_color_for('Done') == ui.muted and text_color_for('finished') == ui.muted, 'finished work is quiet')

local original_popen = io.popen
io.popen = function() return nil end
files['stat'] = 'cpu  1000 200 300 4000 50 10 20 0\n'
files['meminfo'] = 'MemTotal: 16000000 kB\nMemAvailable: 8000000 kB\n'
files['route'] = 'eth0\t00000000\t0102A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n'
files['dev'] = 'eth0: 1000000 0 0 0 0 0 0 0 500000 0 0 0 0 0 0 0\n'
files['resource-net-peaks.tsv'] = '# hour_epoch rx_peak_bps tx_peak_bps network_id\n119999 5000000 1000000 eth0@192.168.2.1\n'
draw('resource-monitor-renderer.lua')
assert(has('50%'), 'memory percentage must render')

os.time = original_time
io.popen = original_popen
print('renderer data and state semantics OK')
