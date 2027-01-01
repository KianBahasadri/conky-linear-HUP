-- One line of Minecraft server status: players, latency, and host load.
return function(shared, repo_root)
  local status_path = repo_root .. '/cache/minecraft-status.json'
  local ui = shared.ui
  local function read_status()
    local content = shared.read_file(status_path)
    if not content then
      return { ok = false, error = 'No minecraft-status.json cache found' }
    end
    return {
      ok = shared.json_boolean(content, 'ok', false),
      error = shared.json_string(content, 'error', ''),
      online = shared.json_number(content, 'onlinePlayers', 0),
      latency_ms = shared.json_number(content, 'latencyMs', 0),
      server_info_ok = shared.json_boolean(content, 'serverInfoOk', false),
      cpu_percent = shared.json_number(content, 'cpuPercent', 0),
      last_player_seen_epoch = shared.json_number(content, 'lastPlayerSeenAtEpoch', nil),
    }
  end

  local function draw()
    ui.draw(function(cr, width, height)
      local state, y = read_status(), height - 4
      local x = ui.text(cr, 'Minecraft', 0, y, {size = 14, bold = 'medium'}) + 6
      if not state.ok then
        x = x + ui.status(cr, 'Unavailable', x, y, 'danger') + 8
        ui.text(cr, state.error, x, y, {size = 14, color = ui.muted, width = width - x})
        return
      end
      local host = string.format('%.0f ms', state.latency_ms)
      if state.server_info_ok then host = host .. string.format(', CPU %.0f%%', state.cpu_percent) end
      local host_width = ui.text(cr, host, width, y, {size = 14, mono = true, color = ui.muted, align = 'right'})
      local players = string.format('%d online', state.online)
      if state.online == 0 and state.last_player_seen_epoch then
        players = 'last player ' .. ui.ago(os.time() - state.last_player_seen_epoch) .. ' ago'
      end
      ui.text(cr, players, x, y, {size = 14, color = ui.muted, width = width - x - host_width - 12})
    end)
  end
  return {draw = draw}
end
