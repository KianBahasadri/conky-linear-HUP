-- The design-guide's theme tokens and passive Cairo components.
-- Text coordinates are baselines; component coordinates are top-left corners.
-- Overlays begin directly with their content; only task cards, callouts, and charts are filled.
local module_dir = (debug.getinfo(1, 'S').source:gsub('^@', '')):match('^(.*)/') or './conky'
local theme_path = module_dir .. '/../cache/desktop-theme'
-- Dark cockpit: one cyan `accent` marks live data and the nearest work, `derived`
-- marks time pace and estimates in plain ink, and only caution and danger are warm.
local palettes = {
  dark = {
    canvas = '0a0e10', raised = '121a1e',
    ink = 'dbe3e6', muted = '8d999d', faint = '737f84',
    line = '263137', line_strong = '3a4a51',
    accent = '62c8d8', good = '8d999d', caution = 'd6ad63',
    danger = 'df7e78', derived = 'dbe3e6', soft_alpha = 0.14,
  },
  light = {
    canvas = 'ecefec', raised = 'ffffff',
    ink = '172027', muted = '536168', faint = '606c71',
    line = 'c8d1d0', line_strong = '9dacab',
    accent = '006f7c', good = '536168', caution = '805600',
    danger = '9a332f', derived = '172027', soft_alpha = 0.12,
  },
}

return function(shared)
  -- The Conky binding retains native extents allocations beyond Lua GC.
  -- Reuse one scratch struct per measurement path instead of allocating per text.
  local width_extents, text_extents, emoji_extents, callout_extents
  local ui = {
    sans = 'Barlow', mono = 'Barlow Condensed',
  }
  local theme_override = os.getenv('CONKY_OVERLAY_THEME')
  local function parse_ui_scale(raw)
    local value = tonumber(raw)
    if not value or value ~= value or value <= 0 or value == math.huge then
      return 1
    end
    return value
  end
  local env_ui_scale = parse_ui_scale(os.getenv('CONKY_UI_SCALE'))

  function ui.current_scale()
    if conky_ui_scale ~= nil then
      return parse_ui_scale(conky_ui_scale)
    end
    return env_ui_scale
  end

  function ui.refresh_theme()
    local theme = theme_override
    if not palettes[theme] then
      theme = (shared.read_file(theme_path) or ''):match('^%s*(%a+)%s*$')
    end
    -- Keep the last complete palette if the cache is missing or malformed.
    theme = palettes[theme] and theme or ui.theme or 'dark'
    if theme ~= ui.theme then
      for token, value in pairs(palettes[theme]) do ui[token] = value end
      ui.theme = theme
    end
  end
  ui.refresh_theme()
  ui.icons = dofile(module_dir .. '/lucide-icons.lua')
  ui.marks = dofile(module_dir .. '/provider-marks.lua')

  -- Severity geometry: good is the most rounded, caution intermediate, danger square.
  function ui.radius(kind, base)
    if kind == 'danger' then return 0 end
    if kind == 'caution' then return 4 end
    return base or 6
  end

  -- `mono` selects the condensed face for numbers. Every weight is its own family,
  -- because Cairo's toy API only distinguishes normal from bold.
  function ui.font(cr, size, mono, bold)
    local family = mono and ui.mono or ui.sans
    if bold then family = family .. ((mono or bold == 'medium') and ' Medium' or ' SemiBold') end
    cairo_select_font_face(cr, family, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size or 15)
  end

  function ui.width(cr, value, size, mono, bold)
    ui.font(cr, size, mono, bold)
    width_extents = width_extents or cairo_text_extents_t:create()
    local ext = width_extents
    cairo_text_extents(cr, tostring(value or ''), ext)
    -- Reserve both ink and spacing: some glyphs overhang their advance, and
    -- ui.text's truncation checks ink width against this measurement.
    return math.max(ext.x_advance, ext.width)
  end

  function ui.text(cr, value, x, y, opts)
    opts = opts or {}
    ui.font(cr, opts.size or 15, opts.mono, opts.bold)
    local label = tostring(value or '')
    if opts.width then label = shared.truncate_title(cr, label, math.max(0, opts.width)) end
    text_extents = text_extents or cairo_text_extents_t:create()
    local ext = text_extents
    cairo_text_extents(cr, label, ext)
    local advance = ext.x_advance
    if opts.align == 'right' then x = x - advance
    elseif opts.align == 'center' then x = x - advance / 2 end
    shared.set_hex(cr, opts.color or ui.ink, opts.alpha or 1)
    cairo_move_to(cr, x, y)
    cairo_show_text(cr, label)
    return advance
  end

  -- Color glyphs (Noto Color Emoji) alongside UI text; Cairo toy API does not
  -- fall back per glyph, so emoji characters require their own font selection.
  -- Joined emoji need precomposed artwork: the toy API cannot shape a ZWJ sequence.
  local emoji_artwork = {
    ['👮‍♂️'] = {file = 'emoji_u1f46e_200d_2642.png', base = '👮'},
  }
  function ui.emoji(cr, glyph, x, y, size)
    if not glyph or glyph == '' then return 0 end
    local artwork = emoji_artwork[glyph]
    cairo_select_font_face(cr, 'Noto Color Emoji', CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size or 11)
    emoji_extents = emoji_extents or cairo_text_extents_t:create()
    local ext = emoji_extents
    cairo_text_extents(cr, artwork and artwork.base or glyph, ext)
    if artwork then
      local surface = cairo_image_surface_create_from_png(module_dir .. '/../assets/emoji/' .. artwork.file)
      if cairo_surface_status(surface) ~= CAIRO_STATUS_SUCCESS then
        cairo_surface_destroy(surface)
        return 0
      end
      -- Use the base glyph's baseline and advance to match adjacent font emoji.
      local width, height = cairo_image_surface_get_width(surface), cairo_image_surface_get_height(surface)
      local scale = ext.height / height
      cairo_save(cr)
      cairo_translate(cr, x + (ext.x_advance - width * scale) / 2, y + ext.y_bearing)
      cairo_scale(cr, scale, scale)
      cairo_set_source_surface(cr, surface, 0, 0)
      cairo_paint_with_alpha(cr, 0.95)
      cairo_restore(cr)
      cairo_surface_destroy(surface)
      return ext.x_advance
    end
    shared.set_hex(cr, ui.ink, 0.95)
    cairo_move_to(cr, x, y)
    cairo_show_text(cr, glyph)
    return ext.x_advance
  end

  function ui.line_between(cr, x1, y1, x2, y2, color, width, alpha)
    cairo_new_path(cr)
    shared.set_hex(cr, color or ui.line, alpha or 1)
    cairo_set_line_width(cr, width or 1)
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_BUTT or 0)
    cairo_move_to(cr, x1, y1)
    cairo_line_to(cr, x2, y2)
    cairo_stroke(cr)
  end

  -- Straight dashed stroke drawn as explicit segments, so it needs no Cairo
  -- dash-array binding. `on`/`off` are dash lengths in pixels.
  function ui.dash(cr, x1, y1, x2, y2, color, width, on, off, alpha)
    local length = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
    if length == 0 then return end
    cairo_new_path(cr)
    shared.set_hex(cr, color or ui.line, alpha or 1)
    cairo_set_line_width(cr, width or 1)
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_BUTT or 0)
    local pos = 0
    while pos < length do
      local a, b = pos / length, math.min(pos + on, length) / length
      cairo_move_to(cr, x1 + (x2 - x1) * a, y1 + (y2 - y1) * a)
      cairo_line_to(cr, x1 + (x2 - x1) * b, y1 + (y2 - y1) * b)
      pos = pos + on + off
    end
    cairo_stroke(cr)
  end

  function ui.polyline(cr, points, color, width, alpha, round)
    if #points < 2 then return end
    cairo_new_path(cr)
    shared.set_hex(cr, color or ui.accent, alpha or 1)
    cairo_set_line_width(cr, width or 1.5)
    cairo_set_line_cap(cr, round and (CAIRO_LINE_CAP_ROUND or 1) or (CAIRO_LINE_CAP_BUTT or 0))
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND or 1)
    cairo_move_to(cr, points[1][1], points[1][2])
    for index = 2, #points do cairo_line_to(cr, points[index][1], points[index][2]) end
    cairo_stroke(cr)
  end

  function ui.polygon(cr, points, color, alpha)
    if #points < 3 then return end
    cairo_new_path(cr)
    cairo_move_to(cr, points[1][1], points[1][2])
    for index = 2, #points do cairo_line_to(cr, points[index][1], points[index][2]) end
    cairo_close_path(cr)
    shared.set_hex(cr, color, alpha or 1)
    cairo_fill(cr)
  end

  function ui.rect(cr, x, y, w, h, color, radius, alpha, border)
    if w <= 0 or h <= 0 then return end
    cairo_new_path(cr)
    if (radius or 0) > 0 then
      shared.rounded_rect(cr, x, y, w, h, math.min(radius, h / 2, w / 2))
    else cairo_rectangle(cr, x, y, w, h) end
    shared.set_hex(cr, color, alpha or 1)
    if border then cairo_set_line_width(cr, border == true and 1 or border); cairo_stroke(cr)
    else cairo_fill(cr) end
  end

  function ui.circle(cr, x, y, r, color, alpha, border)
    cairo_new_path(cr)
    cairo_arc(cr, x, y, r, 0, math.pi * 2)
    shared.set_hex(cr, color, alpha or 1)
    if border then cairo_set_line_width(cr, border == true and 1 or border); cairo_stroke(cr)
    else cairo_fill(cr) end
  end

  -- Draw `callback` into a group composited at `alpha` (stale data is dimmed).
  function ui.group(cr, alpha, callback)
    if alpha >= 1 then callback(); return end
    cairo_push_group(cr)
    local ok, err = pcall(callback)
    cairo_pop_group_to_source(cr)
    cairo_paint_with_alpha(cr, alpha)
    if not ok then error(err) end
  end

  -- SVG path data (M L H V C S Q T A Z, absolute or relative) appended to the
  -- current Cairo path. Elliptical arcs use the SVG endpoint parameterization.
  local function arc_to(cr, x1, y1, rx, ry, rotation, large, sweep, x2, y2)
    if rx == 0 or ry == 0 then cairo_line_to(cr, x2, y2); return end
    rx, ry = math.abs(rx), math.abs(ry)
    local phi = math.rad(rotation)
    local cos_phi, sin_phi = math.cos(phi), math.sin(phi)
    local dx, dy = (x1 - x2) / 2, (y1 - y2) / 2
    local x1p = cos_phi * dx + sin_phi * dy
    local y1p = -sin_phi * dx + cos_phi * dy
    local lambda = x1p ^ 2 / rx ^ 2 + y1p ^ 2 / ry ^ 2
    if lambda > 1 then rx, ry = rx * math.sqrt(lambda), ry * math.sqrt(lambda) end
    local numerator = rx ^ 2 * ry ^ 2 - rx ^ 2 * y1p ^ 2 - ry ^ 2 * x1p ^ 2
    local denominator = rx ^ 2 * y1p ^ 2 + ry ^ 2 * x1p ^ 2
    local coefficient = denominator > 0 and math.sqrt(math.max(0, numerator / denominator)) or 0
    if large == sweep then coefficient = -coefficient end
    local cxp, cyp = coefficient * rx * y1p / ry, -coefficient * ry * x1p / rx
    local cx = cos_phi * cxp - sin_phi * cyp + (x1 + x2) / 2
    local cy = sin_phi * cxp + cos_phi * cyp + (y1 + y2) / 2
    local function angle(ux, uy, vx, vy)
      local dot = ux * vx + uy * vy
      local length = math.sqrt((ux ^ 2 + uy ^ 2) * (vx ^ 2 + vy ^ 2))
      local value = math.acos(math.max(-1, math.min(1, dot / length)))
      if ux * vy - uy * vx < 0 then value = -value end
      return value
    end
    local theta = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
    local delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
    if not sweep and delta > 0 then delta = delta - 2 * math.pi
    elseif sweep and delta < 0 then delta = delta + 2 * math.pi end
    cairo_save(cr)
    cairo_translate(cr, cx, cy)
    cairo_rotate(cr, phi)
    cairo_scale(cr, rx, ry)
    if delta >= 0 then cairo_arc(cr, 0, 0, 1, theta, theta + delta)
    else cairo_arc_negative(cr, 0, 0, 1, theta, theta + delta) end
    cairo_restore(cr)
  end

  local function tokenize(d)
    local tokens, index = {}, 1
    while index <= #d do
      local character = d:sub(index, index)
      if character:match('[MmLlHhVvCcSsQqTtAaZz]') then
        tokens[#tokens + 1] = character
        index = index + 1
      elseif character:match('[%s,]') then
        index = index + 1
      else
        local start, stop = d:find('^[-+]?%d*%.?%d+', index)
        if not start then start, stop = d:find('^[-+]?%d+%.?', index) end
        if not start then break end
        local _, exponent = d:find('^[eE][-+]?%d+', stop + 1)
        if exponent then stop = exponent end
        tokens[#tokens + 1] = tonumber(d:sub(start, stop))
        index = stop + 1
      end
    end
    return tokens
  end

  function ui.path(cr, d)
    local tokens, index, command = tokenize(d), 1, 'M'
    local x, y, sx, sy, cx, cy, qx, qy, previous = 0, 0, 0, 0, 0, 0, 0, 0, ''
    local function number()
      local value = tokens[index]
      index = index + 1
      return type(value) == 'number' and value or 0
    end
    while index <= #tokens do
      if type(tokens[index]) == 'string' then
        command = tokens[index]
        index = index + 1
      end
      local relative, upper = command == command:lower(), command:upper()
      local ox, oy = relative and x or 0, relative and y or 0
      if upper == 'M' then
        x, y = ox + number(), oy + number()
        cairo_move_to(cr, x, y)
        sx, sy = x, y
        command = relative and 'l' or 'L'
      elseif upper == 'L' then
        x, y = ox + number(), oy + number()
        cairo_line_to(cr, x, y)
      elseif upper == 'H' then
        x = ox + number()
        cairo_line_to(cr, x, y)
      elseif upper == 'V' then
        y = oy + number()
        cairo_line_to(cr, x, y)
      elseif upper == 'C' or upper == 'S' then
        local x1, y1
        if upper == 'C' then x1, y1 = ox + number(), oy + number()
        elseif previous == 'C' then x1, y1 = 2 * x - cx, 2 * y - cy
        else x1, y1 = x, y end
        cx, cy = ox + number(), oy + number()
        x, y = ox + number(), oy + number()
        cairo_curve_to(cr, x1, y1, cx, cy, x, y)
      elseif upper == 'Q' or upper == 'T' then
        if upper == 'Q' then qx, qy = ox + number(), oy + number()
        elseif previous == 'Q' then qx, qy = 2 * x - qx, 2 * y - qy
        else qx, qy = x, y end
        local nx, ny = ox + number(), oy + number()
        cairo_curve_to(cr, x + 2 / 3 * (qx - x), y + 2 / 3 * (qy - y),
          nx + 2 / 3 * (qx - nx), ny + 2 / 3 * (qy - ny), nx, ny)
        x, y = nx, ny
      elseif upper == 'A' then
        local rx, ry, rotation = number(), number(), number()
        local large, sweep = number() ~= 0, number() ~= 0
        local nx, ny = ox + number(), oy + number()
        arc_to(cr, x, y, rx, ry, rotation, large, sweep, nx, ny)
        x, y = nx, ny
      elseif upper == 'Z' then
        cairo_close_path(cr)
        x, y = sx, sy
      end
      previous = (upper == 'C' or upper == 'S') and 'C' or (upper == 'Q' or upper == 'T') and 'Q' or ''
    end
  end

  -- Lucide icon with its top-left corner at (x, y); 16px by default.
  function ui.icon(cr, name, x, y, size, color)
    local paths = ui.icons[name]
    if not paths then return false end
    size = size or 16
    cairo_save(cr)
    cairo_translate(cr, x, y)
    cairo_scale(cr, size / 24, size / 24)
    cairo_new_path(cr)
    for _, d in ipairs(paths) do ui.path(cr, d) end
    shared.set_hex(cr, color or ui.muted, 1)
    cairo_set_line_width(cr, 2)
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND or 1)
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND or 1)
    cairo_stroke(cr)
    cairo_restore(cr)
    return true
  end

  -- Provider mark centered on (x, y). Wide marks use 1.2× `size` for their width.
  function ui.mark(cr, key, x, y, size, color)
    local mark = key and ui.marks[key]
    if not mark then return false end
    local mark_width = mark.ratio > 1.8 and size * 1.2 or size
    local scale = math.min(mark_width / mark.view[3], mark_width / mark.ratio / mark.view[4])
    cairo_save(cr)
    cairo_translate(cr, x - (mark.view[1] + mark.view[3] / 2) * scale,
      y - (mark.view[2] + mark.view[4] / 2) * scale)
    cairo_scale(cr, scale, scale)
    for _, piece in ipairs(mark.paths) do
      cairo_save(cr)
      local piece_scale = 1
      for operation, a, b in (piece.transform or ''):gmatch('(%a+)%(%s*([-%d%.]+)[%s,]*([-%d%.]*)%s*%)') do
        a, b = tonumber(a), tonumber(b)
        if operation == 'translate' then cairo_translate(cr, a, b or 0)
        elseif operation == 'scale' then
          cairo_scale(cr, a, b or a)
          piece_scale = piece_scale * math.min(a, b or a)
        end
      end
      cairo_new_path(cr)
      ui.path(cr, piece.d)
      cairo_set_fill_rule(cr, piece.evenodd and (CAIRO_FILL_RULE_EVEN_ODD or 1) or (CAIRO_FILL_RULE_WINDING or 0))
      if piece.fill ~= 'none' then
        local fill_color = piece.fill == 'currentColor' and (color or ui.ink) or piece.fill
        shared.set_hex(cr, fill_color, piece.opacity or 1)
        if piece.stroke then cairo_fill_preserve(cr) else cairo_fill(cr) end
      end
      if piece.stroke then
        local stroke_color = piece.stroke == 'currentColor' and (color or ui.ink) or piece.stroke
        shared.set_hex(cr, stroke_color, 1)
        local stroke_width = piece.stroke_width or 1
        if piece.non_scaling then stroke_width = stroke_width / (scale * piece_scale) end
        cairo_set_line_width(cr, stroke_width)
        cairo_stroke(cr)
      end
      cairo_restore(cr)
    end
    cairo_restore(cr)
    return true
  end

  -- Status text: 14px medium in the severity color, on the baseline `y`.
  function ui.status(cr, label, x, y, kind, opts)
    opts = opts or {}
    return ui.text(cr, label, x, y, {size = 14, bold = 'medium', width = opts.width,
      color = kind and ui[kind] or ui.muted, align = opts.right and 'right' or nil})
  end

  -- Flat bar with an optional pace or limit tick; `fills` are {percent, color, alpha}
  -- segments drawn over each other from the left edge. A `thick` bar has round ends
  -- and a gap around its tick.
  function ui.bar(cr, x, y, width, fills, tick, thick)
    local height = thick or 4
    local radius = thick and thick / 2 or 0
    ui.rect(cr, x, y, width, height, ui.line, radius)
    for _, fill in ipairs(fills) do
      local filled = width * shared.clamp(fill[1], 0, 100) / 100
      -- Anything used shows at least the round cap.
      if thick and filled > 0 then filled = math.max(thick, filled) end
      ui.rect(cr, x, y, filled, height, fill[2], radius, fill[3])
    end
    if tick then
      local tx = math.floor(x + (width - 2) * shared.clamp(tick, 0, 100) / 100 + 0.5)
      if thick then
        local left, right = math.max(x, tx - 2), math.min(x + width, tx + 4)
        ui.rect(cr, left, y, right - left, height, ui.canvas)
      end
      ui.rect(cr, tx, y - 3, 2, height + 6, ui.derived)
    end
  end

  -- A round-capped 270° dial around its value, with a dot at the recent peak.
  -- `fill` and `peak` are fractions of the scale; nil leaves an empty track.
  function ui.dial(cr, label, value, unit, cx, cy, radius, fill, peak, color)
    local band = radius * 0.27
    local cap = band / 2 / radius
    local first, sweep = math.rad(135), math.rad(270)
    local function angle(fraction) return first + shared.clamp(fraction, 0, 1) * sweep end
    local function arc(last, hex)
      cairo_new_path(cr)
      cairo_arc(cr, cx, cy, radius, first, math.max(first + 0.001, last))
      shared.set_hex(cr, hex, 1)
      cairo_set_line_width(cr, band)
      cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND or 1)
      cairo_stroke(cr)
    end
    arc(first + sweep, ui.line)
    -- The round end stops at the reading instead of passing it.
    if fill and fill > 0 then arc(angle(fill) - cap, color or ui.accent) end
    if peak and peak > 0 then
      ui.circle(cr, cx + radius * math.cos(angle(peak)), cy + radius * math.sin(angle(peak)), band * 0.34, ui.derived)
    end
    ui.text(cr, value, cx, cy + radius * 0.31, {size = radius * 0.86, mono = true, bold = true,
      color = color or ui.ink, align = 'center'})
    -- The dial itself reads as a percentage; any other unit joins the label.
    if unit ~= '' and unit ~= '%' then label = label .. ' ' .. unit end
    ui.text(cr, label, cx, cy + radius + 20, {size = 15, mono = true, color = color or ui.muted, align = 'center'})
  end

  -- Inline callout: a semibold status label followed by its message, borderless.
  function ui.callout(cr, label, message, x, y, width, kind)
    local semantic = kind and kind ~= 'info' and ui[kind] or nil
    local prefix = label .. ':'
    local prefix_width = ui.width(cr, prefix, 13.5, false, true)
    ui.font(cr, 13.5)
    local words, lines, current = {}, {}, ''
    for word in tostring(message or ''):gmatch('%S+') do words[#words + 1] = word end
    callout_extents = callout_extents or cairo_text_extents_t:create()
    local extents = callout_extents
    local limit = width - 20 - prefix_width - 5
    for _, word in ipairs(words) do
      local candidate = current == '' and word or current .. ' ' .. word
      cairo_text_extents(cr, candidate, extents)
      if extents.x_advance <= limit or current == '' then current = candidate
      else
        lines[#lines + 1] = current
        current, limit = word, width - 20
      end
      if #lines == 3 then break end
    end
    if current ~= '' and #lines < 3 then lines[#lines + 1] = current end
    local height = 16 + math.max(1, #lines) * 20
    ui.rect(cr, x, y, width, height, semantic or ui.raised, ui.radius(kind), semantic and ui.soft_alpha or 1)
    ui.text(cr, prefix, x + 10, y + 22, {size = 13.5, bold = true})
    for index, line in ipairs(lines) do
      ui.text(cr, line, x + 10 + (index == 1 and prefix_width + 5 or 0), y + 2 + index * 20,
        {size = 13.5, width = width - 20 - (index == 1 and prefix_width + 5 or 0)})
    end
    return height
  end

  function ui.ago(seconds)
    if not seconds or seconds < 0 then return 'unknown' end
    if seconds < 60 then return math.floor(seconds) .. 's' end
    if seconds < 3600 then return math.floor(seconds / 60) .. 'm' end
    if seconds < 86400 then return math.floor(seconds / 3600) .. 'h' end
    return math.floor(seconds / 86400) .. 'd'
  end

  -- Bounded passive panels rotate only when there are more records than fit.
  function ui.page(count, capacity, period)
    capacity = math.max(1, math.floor(capacity))
    local pages = math.max(1, math.ceil(count / capacity))
    local page = math.floor(os.time() / (period or 30)) % pages
    local first = page * capacity + 1
    return first, math.min(count, first + capacity - 1), pages > 1 and
      string.format('%d–%d of %d', first, math.min(count, first + capacity - 1), count) or ''
  end

  -- Rows of a fixed `pitch` below `top`. When records exceed the window (or
  -- `footer` is already needed), a 16px footer line is reserved for context.
  function ui.rows(count, height, pitch, top, footer)
    top = top or 0
    local capacity = math.max(1, math.floor((height - top) / pitch))
    if count <= capacity and not footer then return 1, count, '' end
    return ui.page(count, math.max(1, math.floor((height - top - 16) / pitch)))
  end

  -- Records whose heights differ. Fits whole records within the available
  -- window height and drops overflowing extras without paging.
  function ui.stack(heights, height, top, footer)
    if #heights == 0 then return 1, 0, '' end
    local available = height - (top or 0) - (footer and 16 or 0)
    local last, used = 0, 0
    for index, value in ipairs(heights) do
      if used + value > available then break end
      used = used + value
      last = index
    end
    return 1, math.max(1, last), ''
  end

  -- Variable-height records packed into pages, rotating like `ui.page`.
  function ui.pack(heights, height, top, period)
    if #heights == 0 then return 1, 0, '' end
    top = top or 0
    local function pages_for(available)
      local pages, current, used = {}, {}, 0
      for index, value in ipairs(heights) do
        local pitch = math.max(1, value)
        if #current > 0 and used + pitch > available then
          pages[#pages + 1] = current
          current, used = {}, 0
        end
        current[#current + 1] = index
        used = used + pitch
      end
      if #current > 0 then pages[#pages + 1] = current end
      return pages
    end
    local pages = pages_for(math.max(1, height - top))
    if #pages <= 1 then return 1, #heights, '' end
    pages = pages_for(math.max(1, height - top - 16))
    local slots = pages[math.floor(os.time() / (period or 30)) % #pages + 1]
    return slots[1], slots[#slots],
      string.format('%d–%d of %d', slots[1], slots[#slots], #heights)
  end

  function ui.footer(cr, text, width, height, color)
    if text and text ~= '' then
      ui.text(cr, text, width, height - 4, {size = 13, mono = true, color = color or ui.muted, align = 'right'})
    end
  end

  function ui.draw(callback)
    ui.refresh_theme()
    local surface, owned = shared.create_surface()
    if not surface then return end
    local cr = cairo_create(surface)
    local scale = ui.current_scale()
    local width, height = conky_window.width, conky_window.height
    if scale ~= 1 then
      cairo_scale(cr, scale, scale)
      width = width / scale
      height = height / scale
    end
    -- Cairo contexts are destroyed even if a renderer fails mid-frame.
    local ok, err = pcall(callback, cr, width, height)
    cairo_destroy(cr)
    if owned then cairo_surface_destroy(surface) end
    if not ok then error(err) end
  end

  return ui
end
