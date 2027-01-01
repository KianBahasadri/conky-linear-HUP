-- Validate the weather summary's readings and fit without Cairo in CI.
local root = arg[1]
local shared = dofile(root .. '/conky/renderer-shared.lua')
local ui = shared.ui
local factory = dofile(root .. '/conky/thermometer-renderer.lua')
local midnight, offset = 1725148800, -14400
local content, icons, labels, text_colors, boxes = '', {}, {}, {}, {}
local width, height, clock = 300, 52, 0
shared.read_file = function() return content end
shared.set_hex = function() end
ui.group = function(_, _, callback) callback() end
ui.draw = function(callback) callback({}, width, height) end
ui.width = function(_, value, size) return utf8.len(value) * size * 0.45 end
ui.text = function(cr, value, x, y, opts)
  local w = ui.width(cr, value, opts.size or 15)
  labels[#labels + 1] = value
  text_colors[#text_colors + 1] = opts.color or false
  boxes[#boxes + 1] = {left = x, right = x + math.min(w, opts.width or w), top = y - (opts.size or 15) * 0.75, bottom = y}
  return w
end
ui.icon = function(_, name, x, y, size, color)
  icons[#icons + 1] = {name = name, color = color}
  boxes[#boxes + 1] = {left = x, right = x + size, top = y, bottom = y + size}
end

local function fixture(temperature, condition, count, stale, uv, rain, danger, aqi, wind_speed, wind_unit)
  local days = {}
  for index = 1, count or 7 do
    local date = os.date('!%Y-%m-%d', midnight - (8 - index) * 86400)
    days[#days + 1] = string.format('{"date":"%s","temperatureCelsius":21}', date)
  end
  local extra = ''
  if aqi ~= nil then extra = extra .. string.format(',"aqi":%s', aqi) end
  if wind_speed ~= nil then extra = extra .. string.format(',"windSpeed":%s', wind_speed) end
  if wind_unit ~= nil then extra = extra .. string.format(',"windUnit":"%s"', wind_unit) end
  content = string.format([[{"ok":true,"stale":%s,"uvIndex":%s,"precipitationProbability":%s%s,"thermometer":{
    "ok":true,"date":"%s","temperatureCelsius":%s,"previousDays":[%s],
    "condition":"%s","danger":%s,"sunriseMinute":390,"sunsetMinute":1140,"utcOffsetSeconds":%d}}]],
    stale and 'true' or 'false', uv or 4, rain or 35, extra, os.date('!%Y-%m-%d', midnight), temperature,
    table.concat(days, ','), condition or 'clear', danger and 'true' or 'false', offset)
end

local function at_minute(minute) return midnight - offset + minute * 60 end
local component = factory(shared, '/fixture')
local original_time = os.time
os.time = function() return clock end
-- labels: temperature, comparison, then the conditions
local function draw(minute)
  clock = at_minute(minute or 840)
  icons, labels, text_colors, boxes = {}, {}, {}, {}
  component.draw()
end
for _, sample in ipairs({{15, 'Far below average'}, {15.1, 'Below average'}, {18.9, 'Below average'},
    {19, 'Around average'}, {23, 'Around average'}, {23.1, 'Above average'},
    {26.9, 'Above average'}, {27, 'Far above average'}}) do
  fixture(sample[1])
  draw()
  assert(labels[1] == string.format('%.0f°', sample[1]) and labels[2] == sample[2],
    'Celsius threshold boundary was misclassified')
  assert(text_colors[1] == ui.ink and icons[1].color == ui.muted, 'safe weather stays neutral')
  assert(table.concat(labels, ' ', 3) == 'UV 4, rain 35%, sunset 7:00 PM', 'details show UV, rain chance, and the next sun event')
end

fixture(21)
draw(300)
assert(labels[#labels] == 'sunrise 6:30 AM', 'before dawn the next sun event is sunrise')

fixture(21, 'rain', 7, false, 4, 35, true)
draw()
assert(icons[1].name == 'triangle-alert' and icons[1].color == ui.danger and text_colors[1] == ui.danger,
  'dangerous conditions must replace the glyph and color the temperature')

for _, condition in ipairs({'clear', 'cloudy', 'rain', 'snow'}) do
  fixture(21, condition)
  local day = ({clear = 'sun', cloudy = 'cloud-sun', rain = 'cloud-rain', snow = 'snowflake'})[condition]
  local night = ({clear = 'moon', cloudy = 'cloud-moon', rain = 'cloud-rain', snow = 'snowflake'})[condition]
  assert(component.read(at_minute(389)).glyph == night)
  assert(component.read(at_minute(390)).glyph == day, 'sunrise must switch immediately using location time')
  assert(component.read(at_minute(1139)).glyph == day)
  assert(component.read(at_minute(1140)).glyph == night, 'sunset must switch immediately using location time')
end

for _, temperature in ipairs({'null', '1e999', 'true'}) do
  fixture(temperature)
  assert(not component.read(at_minute(840)).ok, 'invalid current readings must not look average')
end
fixture(21, 'clear', 6)
assert(not component.read(at_minute(840)).ok, 'a partial week must be unavailable')
fixture(21)
content = content:gsub('"temperatureCelsius":21}', '"temperatureCelsius":null}', 1)
assert(not component.read(at_minute(840)).ok, 'an invalid historical reading must be unavailable')
fixture(21)
assert(not component.read(at_minute(1440)).ok, 'a new local day needs a fresh complete week and sun times')
fixture(21, 'unknown')
assert(not component.read(at_minute(840)).ok, 'unknown weather must not invent clear skies')
fixture(21, 'clear', 7, true)
draw()
assert(labels[2] == 'Stale', 'retained weather must be visibly marked stale')

-- Optional readings: omitted when quiet or unavailable, colored by severity.
for _, sample in ipairs({
  {{0, 0}}, {{'null', 'null'}}, {{-1, 101}}, {{'true', '1e999'}},
  {{2.0, 0}, 'UV 2', 'muted'}, {{4.26, 0}, 'UV 4.3', 'caution'}, {{8.5, 0}, 'UV 8.5', 'danger'},
  {{0, 35.6}, 'rain 36%', 'muted'}, {{0, 65}, 'rain 65%', 'caution'},
  {{0, 0, 40}}, {{0, 0, 75}, 'AQI 75', 'caution'}, {{0, 0, 150}, 'AQI 150', 'danger'},
  {{0, 0, nil, 8, 'km/h'}}, {{0, 0, nil, 15, 'km/h'}, '15 km/h', 'muted'},
  {{0, 0, nil, 35, 'km/h'}, '35 km/h', 'caution'}, {{0, 0, nil, 55, 'km/h'}, '55 km/h', 'danger'},
  {{0, 0, nil, 6, 'mph'}}, {{0, 0, nil, 14, 'mph'}, '14 mph', 'muted'},
}) do
  local input, label, color = sample[1], sample[2], sample[3]
  fixture(21, 'clear', 7, false, input[1], input[2], false, input[3], input[4], input[5])
  draw()
  assert(labels[#labels] == 'sunset 7:00 PM' and #labels == (label and 4 or 3),
    'quiet readings must be omitted: ' .. (label or 'none'))
  if label then
    assert(labels[3] == label .. ',' and text_colors[3] == ui[color], 'wrong reading: ' .. label)
  end
end

-- Every condition at once still fits both rail widths without overlapping.
for _, rail in ipairs({260, 300}) do
  width = rail
  fixture(-21, 'rain', 7, false, 8.5, 100, true, 150, 55, 'km/h')
  draw()
  local shown = table.concat(labels, ' ')
  for _, value in ipairs({'UV 8.5', 'rain 100%', 'AQI 150', '55 km/h'}) do
    assert(shown:find(value, 1, true), 'conditions outrank sun times: ' .. value)
  end
  for index, box in ipairs(boxes) do
    assert(box.left >= 0 and box.right <= rail and box.bottom <= height + 2, 'weather must fit its window')
    for other = 1, index - 1 do
      local b = boxes[other]
      assert(box.right <= b.left or b.right <= box.left or box.bottom <= b.top or b.bottom <= box.top,
        'weather readings must not overlap')
    end
  end
end

content = '{"ok":false}'
draw()
assert(#labels == 1 and labels[1] == 'Weather unavailable', 'missing weather explains itself')
os.time = original_time
print('weather summary OK')
