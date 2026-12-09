addon.name    = 'thfaim'
addon.author  = 'Claude'
addon.version = '2.0.6'
addon.desc    = 'Shows Sneak Attack / Trick Attack alignment for THF, with a config window.'
addon.link    = ''

require('common')
local chat     = require('chat')
local imgui    = require('imgui')
local settings = require('settings')

local JOB_THF           = 6
local BUFF_SNEAK_ATTACK = 65
local BUFF_TRICK_ATTACK = 87

----------------------------------------------------------------
-- settings
----------------------------------------------------------------
local function make_defaults()
    return T{
        -- display
        mode       = 1,      -- 1 = text, 2 = bars, 3 = compact
        show_sa    = true,
        show_ta    = true,
        show_radar = false,
        scale      = 1.0,
        pos_x      = 600,
        pos_y      = 400,
        bg_alpha   = 0.6,
        lock_pos   = false,
        radar_size = 120,
        radar_range = 15,
        ring_size  = 70,
        -- tuning
        sa_arc     = 45,
        ta_arc     = 30,
        ta_range   = 8,
        ally_lock  = '',     -- '' = auto
        -- colors / thresholds
        col_hi     = { 0.31, 1.00, 0.31, 1.0 },
        col_mid    = { 1.00, 0.90, 0.24, 1.0 },
        col_lo     = { 1.00, 0.35, 0.35, 1.0 },
        hi_thr     = 80,
        mid_thr    = 50,
        -- alerts
        alert_flash = true,
        alert_sound = false,
        alert_thr   = 90,
        alert_sa    = true,
        alert_ta    = true,
        sound_path  = 'C:\\Windows\\Media\\Windows Ding.wav',
        -- visibility
        only_thf    = false,
        buff_only   = false,
        hide_no_buff = false,
        -- misc
        flip        = false,
        debug       = false,
    }
end

-- older saved settings may lack newer keys; fill in anything missing
local function fill_missing(t)
    for k, v in pairs(make_defaults()) do
        if t[k] == nil then t[k] = v end
    end
    return t
end

local cfg = fill_missing(settings.load(make_defaults()))
settings.register('settings', 'settings_update', function(s)
    if s ~= nil then cfg = fill_missing(s) end
    settings.save()
end)

local config_open = false
local dirty       = false
local force_pos   = false
local flash_until = 0
local alert_prev  = { sa = false, ta = false }

----------------------------------------------------------------
-- helpers
----------------------------------------------------------------
local function say(msg)
    print(chat.header(addon.name):append(chat.message(msg)))
end

local function angle_between(ax, ay, bx, by)
    local m = math.sqrt(ax * ax + ay * ay) * math.sqrt(bx * bx + by * by)
    if m == 0 then return nil end
    local c = (ax * bx + ay * by) / m
    c = math.max(-1, math.min(1, c))
    return math.deg(math.acos(c))
end

local function pct(deviation, arc)
    return math.max(0, math.floor((1 - deviation / arc) * 100 + 0.5))
end

local function color_for(p)
    if p >= cfg.hi_thr then return cfg.col_hi
    elseif p >= cfg.mid_thr then return cfg.col_mid
    else return cfg.col_lo end
end

local function get_pos(ent, idx)
    return ent:GetLocalPositionX(idx), ent:GetLocalPositionY(idx)
end

local function get_forward(ent, idx)
    local yaw = ent:GetLocalPositionYaw(idx)
    if cfg.flip then
        return math.cos(yaw), math.sin(yaw)
    end
    return math.cos(yaw), -math.sin(yaw)
end

local packet_buffs = {}
local src_info = { player = 0, party = 0, packet = 0, err = '' }

local function get_buffs(player)
    local has = {}
    local function add(list, key)
        local n = 0
        if list == nil then return 0 end
        for _, id in pairs(list) do
            if type(id) == 'number' and id > 0 and id < 1024 and id ~= 255 then
                has[id] = true
                n = n + 1
            end
        end
        src_info[key] = n
    end
    local ok, err = pcall(function() add(player:GetBuffs(), 'player') end)
    if not ok then src_info.err = 'player: ' .. tostring(err) end
    ok, err = pcall(function() add(AshitaCore:GetMemoryManager():GetParty():GetStatusIcons(0), 'party') end)
    if not ok then src_info.err = 'party: ' .. tostring(err) end
    add(packet_buffs, 'packet')
    return has
end

-- buffs also arrive in packet 0x063 (type 9); sent whenever they change
ashita.events.register('packet_in', 'thfaim_packet_in', function(e)
    if e.id == 0x0063 and struct.unpack('B', e.data, 0x04 + 1) == 9 then
        local t = {}
        for i = 0, 31 do
            local id = struct.unpack('H', e.data, 0x0C + 1 + i * 2)
            if id ~= nil and id > 0 and id ~= 255 and id ~= 0xFFFF then t[#t + 1] = id end
        end
        packet_buffs = t
    end
end)

local function play_alert_sound()
    local path = cfg.sound_path
    if path == nil or path == '' then return end
    if not ashita.fs.exists(path) then
        say('Sound file not found: ' .. path)
        return
    end
    pcall(ashita.misc.play_sound, path)
end

local function trigger_alert()
    if cfg.alert_flash then flash_until = os.clock() + 1.0 end
    if cfg.alert_sound then play_alert_sound() end
end

----------------------------------------------------------------
-- alignment calculations
----------------------------------------------------------------
local function sneak_attack(ent, mobIdx, meIdx)
    local mx, my = get_pos(ent, mobIdx)
    local px, py = get_pos(ent, meIdx)
    local fx, fy = get_forward(ent, mobIdx)
    local ang = angle_between(fx, fy, px - mx, py - my)
    if ang == nil then return 0, 180 end
    return pct(180 - ang, cfg.sa_arc), 180 - ang
end

local function trick_attack(ent, mobIdx, allyIdx, meIdx)
    local mx, my = get_pos(ent, mobIdx)
    local ax, ay = get_pos(ent, allyIdx)
    local px, py = get_pos(ent, meIdx)
    local ang = angle_between(mx - ax, my - ay, px - ax, py - ay)
    if ang == nil then return 0, 180 end
    return pct(180 - ang, cfg.ta_arc), 180 - ang
end

-- returns percent, deviation, name, entity index  (or nil if no ally)
local function best_ally(ent, party, mobIdx, meIdx)
    local best_p, best_dev, best_name, best_idx = -1, 0, nil, nil
    local myZone = party:GetMemberZone(0)
    local lock = (cfg.ally_lock or ''):lower()

    for i = 1, 5 do
        if party:GetMemberIsActive(i) == 1 and party:GetMemberZone(i) == myZone then
            local idx  = party:GetMemberTargetIndex(i)
            local name = party:GetMemberName(i)
            if idx ~= 0 and name ~= nil and name ~= '' then
                if lock == '' or name:lower() == lock then
                    local ax, ay = get_pos(ent, idx)
                    local px, py = get_pos(ent, meIdx)
                    local d = math.sqrt((ax - px) ^ 2 + (ay - py) ^ 2)
                    if d <= cfg.ta_range then
                        local p, dev = trick_attack(ent, mobIdx, idx, meIdx)
                        if p > best_p then best_p, best_dev, best_name, best_idx = p, dev, name, idx end
                    end
                end
            end
        end
    end

    if best_name then return best_p, best_dev, best_name, best_idx end
    return nil
end

----------------------------------------------------------------
-- radar (top-down view, mob facing is always "up")
----------------------------------------------------------------
local function draw_radar(ent, mobIdx, meIdx, allyIdx, sa_p)
    local size = cfg.radar_size * cfg.scale
    local draw = imgui.GetWindowDrawList()
    local x0, y0 = imgui.GetCursorScreenPos()
    imgui.Dummy({ size, size })

    local function U(c) return imgui.GetColorU32(c) end
    local cx, cy, r = x0 + size / 2, y0 + size / 2, size / 2 - 2
    local range = cfg.radar_range

    draw:AddCircleFilled({ cx, cy }, r, U({ 0, 0, 0, 0.35 }), 40)

    -- sneak attack cone: straight behind the mob (down on screen)
    local a = math.rad(cfg.sa_arc)
    draw:AddTriangleFilled(
        { cx, cy },
        { cx - math.sin(a) * r, cy + math.cos(a) * r },
        { cx + math.sin(a) * r, cy + math.cos(a) * r },
        U({ 0.3, 1.0, 0.3, 0.18 }))
    draw:AddCircle({ cx, cy }, r, U({ 1, 1, 1, 0.45 }), 40, 1.0)

    -- mob and its facing direction
    draw:AddLine({ cx, cy }, { cx, cy - r * 0.55 }, U({ 1, 0.4, 0.4, 1 }), 2.0)
    draw:AddCircleFilled({ cx, cy }, 4, U({ 1, 0.4, 0.4, 1 }), 12)

    local mx, my = get_pos(ent, mobIdx)
    local fx, fy = get_forward(ent, mobIdx)
    local rx, ry = fy, -fx

    local function to_screen(wx, wy)
        local dx, dy = wx - mx, wy - my
        local u = dx * fx + dy * fy
        local s = dx * rx + dy * ry
        local px, py = s / range * r, -u / range * r
        local len = math.sqrt(px * px + py * py)
        if len > r - 3 then px, py = px / len * (r - 3), py / len * (r - 3) end
        return cx + px, cy + py
    end

    -- trick attack ally and the line behind them
    if allyIdx ~= nil then
        local ax, ay = to_screen(get_pos(ent, allyIdx))
        local dx, dy = ax - cx, ay - cy
        local len = math.sqrt(dx * dx + dy * dy)
        if len > 1 then
            dx, dy = dx / len, dy / len
            local ex, ey = ax + dx * r, ay + dy * r
            local el = math.sqrt((ex - cx) ^ 2 + (ey - cy) ^ 2)
            if el > r then ex, ey = cx + (ex - cx) / el * r, cy + (ey - cy) / el * r end
            draw:AddLine({ ax, ay }, { ex, ey }, U({ 0.4, 0.7, 1.0, 0.8 }), 1.5)
        end
        draw:AddCircleFilled({ ax, ay }, 4, U({ 0.4, 0.7, 1.0, 1 }), 12)
    end

    -- you
    local px, py = to_screen(get_pos(ent, meIdx))
    draw:AddCircleFilled({ px, py }, 5, U(color_for(sa_p)), 12)
    draw:AddCircle({ px, py }, 5, U({ 1, 1, 1, 1 }), 12, 1.0)
end

----------------------------------------------------------------
-- overlay
----------------------------------------------------------------
-- circular gauges: entries = { { label = 'SA', value = 87, sub = nil }, ... }
local function text_width(text)
    local ok, w = pcall(imgui.CalcTextSize, text)
    if ok and type(w) == 'table' then w = w[1] end
    if ok and type(w) == 'number' then return w end
    return #text * 7
end

local function draw_gauges(entries)
    local size = cfg.ring_size * cfg.scale
    local gap = 12 * cfg.scale
    local label_h = 20
    local draw = imgui.GetWindowDrawList()
    local x0, y0 = imgui.GetCursorScreenPos()
    local total_w = #entries * size + (#entries - 1) * gap
    imgui.Dummy({ total_w, size + label_h })

    local function U(c) return imgui.GetColorU32(c) end

    for i, e in ipairs(entries) do
        local cx = x0 + (i - 1) * (size + gap) + size / 2
        local cy = y0 + size / 2
        local r = size / 2 - 4
        local thick = math.max(3, size * 0.09)

        -- track
        draw:AddCircle({ cx, cy }, r, U({ 1, 1, 1, 0.20 }), 48, thick)

        -- progress arc, clockwise from the top
        local text = '--'
        if e.value ~= nil then
            text = string.format('%d%%', e.value)
            local f = math.max(0, math.min(1, e.value / 100))
            local segs = 48
            local steps = math.ceil(f * segs)
            local col = U(color_for(e.value))
            for s = 0, steps - 1 do
                local a1 = -math.pi / 2 + 2 * math.pi * (s / segs)
                local a2 = -math.pi / 2 + 2 * math.pi * (math.min(s + 1, f * segs) / segs)
                draw:AddLine(
                    { cx + math.cos(a1) * r, cy + math.sin(a1) * r },
                    { cx + math.cos(a2) * r, cy + math.sin(a2) * r },
                    col, thick)
            end
        end

        -- percentage in the middle, label underneath
        local tw = text_width(text)
        draw:AddText({ cx - tw / 2, cy - 7 }, U({ 1, 1, 1, 1 }), text)

        local label = e.label
        if e.sub ~= nil then label = label .. ' ' .. e.sub:sub(1, 8) end
        local lw = text_width(label)
        draw:AddText({ cx - lw / 2, y0 + size + 2 }, U({ 1, 1, 1, 0.9 }), label)
    end
end

local window_flags = bit.bor(
    ImGuiWindowFlags_NoTitleBar,
    ImGuiWindowFlags_AlwaysAutoResize,
    ImGuiWindowFlags_NoFocusOnAppearing,
    ImGuiWindowFlags_NoNav,
    ImGuiWindowFlags_NoScrollbar
)

local function hidden(reason, quiet)
    alert_prev.sa, alert_prev.ta = false, false
    if quiet or not cfg.debug then return end
    imgui.SetNextWindowBgAlpha(cfg.bg_alpha)
    imgui.SetNextWindowPos({ cfg.pos_x, cfg.pos_y }, ImGuiCond_FirstUseEver)
    if imgui.Begin('thfaim', true, window_flags) then
        imgui.Text('thfaim: ' .. reason)
    end
    imgui.End()
end

local function bar_row(label, value, extra)
    imgui.Text(label)
    imgui.SameLine()
    imgui.PushStyleColor(ImGuiCol_PlotHistogram, color_for(value))
    imgui.ProgressBar(value / 100, { 150 * cfg.scale, 16 * cfg.scale }, string.format('%d%%', value))
    imgui.PopStyleColor()
    if extra then
        imgui.SameLine()
        imgui.Text(extra)
    end
end

local function render_overlay()
    local mm = AshitaCore:GetMemoryManager()
    local party, target, ent, player = mm:GetParty(), mm:GetTarget(), mm:GetEntity(), mm:GetPlayer()
    if party == nil or target == nil or ent == nil or player == nil then return end

    if cfg.only_thf and player:GetMainJob() ~= JOB_THF and player:GetSubJob() ~= JOB_THF then
        return hidden('not a THF')
    end

    -- hide everything (even the debug messages) unless SA or TA is up, whatever is targeted
    local buffs = get_buffs(player)
    if cfg.hide_no_buff and not buffs[BUFF_SNEAK_ATTACK] and not buffs[BUFF_TRICK_ATTACK] then
        return hidden('neither Sneak Attack nor Trick Attack is active', true)
    end

    local meIdx = party:GetMemberTargetIndex(0)
    if meIdx == 0 then return hidden('player index not found') end

    -- GetIsSubTargetActive returns a number and 0 is truthy in Lua, so compare explicitly
    local slot = (target:GetIsSubTargetActive() == 1) and 1 or 0
    local tIdx = target:GetTargetIndex(slot)
    if tIdx == 0 then return hidden('no target') end
    if bit.band(ent:GetSpawnFlags(tIdx), 0x10) == 0 then return hidden('target is not a monster') end
    if ent:GetHPPercent(tIdx) == 0 then return hidden('target is dead') end

    -- (buffs already read above)
    local show_sa = cfg.show_sa and (not cfg.buff_only or buffs[BUFF_SNEAK_ATTACK] == true)
    local show_ta = cfg.show_ta and (not cfg.buff_only or buffs[BUFF_TRICK_ATTACK] == true)
    if not show_sa and not show_ta and not cfg.show_radar then
        return hidden('nothing to show (buff-only is on and no buff is active)')
    end

    local sa, sa_dev = sneak_attack(ent, tIdx, meIdx)
    local ta, ta_dev, ally, allyIdx = best_ally(ent, party, tIdx, meIdx)

    -- alerts: fire once when a value rises past the threshold
    local function check_alert(key, enabled, value)
        local ready = (enabled and value >= cfg.alert_thr) and true or false
        if ready and not alert_prev[key] then trigger_alert() end
        alert_prev[key] = ready
    end
    check_alert('sa', show_sa and cfg.alert_sa, sa)
    check_alert('ta', show_ta and cfg.alert_ta and ta ~= nil, ta or 0)

    -- window setup
    local flashing = os.clock() < flash_until
    local alpha = cfg.bg_alpha
    local pushed = 0
    if flashing then
        alpha = 0.55 + 0.35 * math.sin(os.clock() * 18)
        imgui.PushStyleColor(ImGuiCol_WindowBg, { 0.10, 0.50, 0.15, 1.0 })
        pushed = 1
    end
    imgui.SetNextWindowBgAlpha(alpha)
    imgui.SetNextWindowPos({ cfg.pos_x, cfg.pos_y }, force_pos and ImGuiCond_Always or ImGuiCond_FirstUseEver)
    force_pos = false

    local flags = window_flags
    if cfg.lock_pos then flags = bit.bor(flags, ImGuiWindowFlags_NoMove) end

    if imgui.Begin('thfaim', true, flags) then
        if imgui.SetWindowFontScale ~= nil then
            imgui.SetWindowFontScale(cfg.scale)
        end

        -- remember where the person dragged the window
        local wx, wy = imgui.GetWindowPos()
        if wx ~= nil and (math.abs(wx - cfg.pos_x) > 0.5 or math.abs(wy - cfg.pos_y) > 0.5) then
            cfg.pos_x, cfg.pos_y = math.floor(wx + 0.5), math.floor(wy + 0.5)
            dirty = true
        end

        if cfg.mode == 2 then
            -- bars
            if show_sa then
                bar_row('SA', sa, cfg.debug and string.format('%.0f deg off', sa_dev) or nil)
            end
            if show_ta then
                if ta ~= nil then
                    bar_row('TA', ta, ally .. (cfg.debug and string.format(' (%.0f deg off)', ta_dev) or ''))
                else
                    imgui.Text('TA  --  (no ally in range)')
                end
            end
        elseif cfg.mode == 4 then
            -- circles
            local entries = {}
            if show_sa then entries[#entries + 1] = { label = 'SA', value = sa } end
            if show_ta then entries[#entries + 1] = { label = 'TA', value = ta, sub = ally } end
            if #entries > 0 then
                local ok, err = pcall(draw_gauges, entries)
                if not ok then
                    cfg.mode = 1
                    dirty = true
                    say('Circle style failed to draw, switched back to Text: ' .. tostring(err))
                end
            end
        elseif cfg.mode == 3 then
            -- compact, one line
            if show_sa then
                imgui.TextColored(color_for(sa), string.format('SA %d%%', sa))
            end
            if show_sa and show_ta then imgui.SameLine() end
            if show_ta then
                if ta ~= nil then
                    imgui.TextColored(color_for(ta), string.format('TA %d%%', ta))
                else
                    imgui.Text('TA --')
                end
            end
        else
            -- text
            if show_sa then
                imgui.TextColored(color_for(sa), string.format('SA  %3d%%', sa))
                if cfg.debug then
                    imgui.SameLine()
                    imgui.Text(string.format('(%.0f deg off)', sa_dev))
                end
            end
            if show_ta then
                if ta ~= nil then
                    imgui.TextColored(color_for(ta), string.format('TA  %3d%%', ta))
                    imgui.SameLine()
                    imgui.Text(string.format('(%s)', ally))
                    if cfg.debug then
                        imgui.SameLine()
                        imgui.Text(string.format('%.0f deg off', ta_dev))
                    end
                else
                    imgui.Text('TA   --   (no ally in range)')
                end
            end
        end

        if cfg.show_radar then
            local ok, err = pcall(draw_radar, ent, tIdx, meIdx, allyIdx, sa)
            if not ok then
                cfg.show_radar = false
                dirty = true
                say('Radar turned off because it failed to draw: ' .. tostring(err))
            end
        end
    end
    imgui.End()

    if pushed > 0 then imgui.PopStyleColor(pushed) end
end

----------------------------------------------------------------
-- config window
----------------------------------------------------------------
local TIPS = {
    -- display
    mode_1 = 'Text style: plain colored lines such as\n"SA  87%" and "TA  92% (AllyName)".',
    mode_2 = 'Bars style: a colored progress bar for each of SA and TA.',
    mode_3 = 'Compact style: SA and TA on a single short line.',
    mode_4 = 'Circles style: circular gauges that fill clockwise,\nwith the percentage in the middle.',
    ring_size = 'Diameter of each circular gauge (Circles style only).',
    show_sa = 'Show the Sneak Attack gauge.\nSA % = how closely you are standing directly behind the target.',
    show_ta = 'Show the Trick Attack gauge.\nTA % = how closely an ally is lined up between you and the target.',
    show_radar = 'Show a small top-down map with you, the target\nand the Trick Attack ally, so you can see where to move.',
    radar_size = 'Size of the radar square, in pixels.',
    radar_range = 'How many yalms around the target the radar covers.\nSmaller = more zoomed in.',
    scale = 'Overall size of the overlay.\n(On builds that cannot scale text this only changes\nbars, circles and the radar.)',
    bg_alpha = 'Background opacity of the overlay.\n0 = fully see-through, 1 = solid.',
    pos_x = 'Horizontal position of the overlay on screen, in pixels.',
    pos_y = 'Vertical position of the overlay on screen, in pixels.',
    lock_pos = 'Stops the overlay from being dragged with the mouse,\nso you cannot move it by accident.',
    -- tuning
    sa_arc = 'How many degrees away from directly behind the target\nstill counts for Sneak Attack. At 45, standing 45 degrees\noff shows 0%. Higher = more forgiving.',
    ta_arc = 'How many degrees off the line (you - ally - target)\nstill counts for Trick Attack. Higher = more forgiving.',
    ta_range = 'Only allies within this many yalms of the target\nare considered for Trick Attack.',
    flip = 'Turn this on if the percentages look mirrored,\ne.g. 100% when you are in front instead of behind.',
    -- colors
    col_hi = 'Color used when the percentage is at or above the High threshold.',
    col_mid = 'Color used when the percentage is at or above the Medium\nthreshold but below High.',
    col_lo = 'Color used when the percentage is below the Medium threshold.',
    hi_thr = 'Percentages at or above this use the High color.',
    mid_thr = 'Percentages at or above this (but below High)\nuse the Medium color. Anything lower uses the Low color.',
    -- alerts
    alert_flash = 'Flash the overlay green when SA or TA reaches the alert threshold.',
    alert_sound = 'Play the sound file when SA or TA reaches the alert threshold.',
    alert_sa = 'Allow alerts for Sneak Attack.',
    alert_ta = 'Allow alerts for Trick Attack.',
    alert_thr = 'The alert fires once when SA or TA rises to this %.\nIt re-arms after the value drops below it again.',
    test_alert = 'Trigger the alert now to preview the flash and/or sound.',
    -- visibility
    only_thf = 'Only show the overlay if THF is your main or sub job.',
    hide_no_buff = 'Hide the entire overlay unless the Sneak Attack or\nTrick Attack buff is on you (whatever you have targeted).\nOff recast is not enough; the buff must be up.',
    buff_only = 'Show the SA gauge only while Sneak Attack is up,\nand the TA gauge only while Trick Attack is up.',
    -- ally
    ally_auto = 'Automatically use the best-aligned party member for Trick Attack.',
    ally_pick = 'Lock Trick Attack to this party member only.',
    -- advanced
    debug = 'Show the angle off for each gauge, and small messages\nexplaining why the overlay is hidden (no target, not a\nmonster, etc.). Turn off for a clean screen.',
    reset = 'Reset every thfaim setting back to its default.',
}

local function tip(key)
    local t = TIPS[key]
    if t ~= nil and imgui.IsItemHovered() then
        -- never pass a percent sign to imgui: it is treated as a format code and can crash the game
        t = t:gsub('%%', ' percent')
        imgui.BeginTooltip()
        imgui.Text(t)
        imgui.EndTooltip()
    end
end

local function checkbox(label, key)
    local v = { cfg[key] }
    local changed = imgui.Checkbox(label, v)
    tip(key)
    if changed then cfg[key] = v[1]; dirty = true; return true end
    return false
end

local function slider_int(label, key, mn, mx)
    local v = { cfg[key] }
    local changed = imgui.SliderInt(label, v, mn, mx)
    tip(key)
    if changed then cfg[key] = v[1]; dirty = true; return true end
    return false
end

local function slider_float(label, key, mn, mx, fmt)
    local v = { cfg[key] }
    local changed = imgui.SliderFloat(label, v, mn, mx, fmt or '%.2f')
    tip(key)
    if changed then cfg[key] = v[1]; dirty = true; return true end
    return false
end

local function color_edit(label, key)
    local c = cfg[key]
    local v = { c[1], c[2], c[3], c[4] }
    local changed = imgui.ColorEdit4(label, v)
    tip(key)
    if changed then
        cfg[key] = { v[1], v[2], v[3], v[4] }
        dirty = true
    end
end

local function mode_button(label, m)
    local active = (cfg.mode == m)
    if active then imgui.PushStyleColor(ImGuiCol_Button, { 0.20, 0.50, 0.90, 1.0 }) end
    if imgui.Button(label) then cfg.mode = m; dirty = true end
    tip('mode_' .. m)
    if active then imgui.PopStyleColor() end
end

local function render_config()
    if not config_open then return end

    imgui.SetNextWindowSize({ 440, 580 }, ImGuiCond_FirstUseEver)
    local open = { true }
    if imgui.Begin('ThfAim Config', open, ImGuiWindowFlags_NoCollapse) then

        if imgui.CollapsingHeader('Display', ImGuiTreeNodeFlags_DefaultOpen) then
            imgui.Text('Style:')
            imgui.SameLine(); mode_button('Text', 1)
            imgui.SameLine(); mode_button('Bars', 2)
            imgui.SameLine(); mode_button('Compact', 3)
            imgui.SameLine(); mode_button('Circles', 4)
            if cfg.mode == 4 then
                slider_int('Circle size', 'ring_size', 40, 160)
            end
            checkbox('Show Sneak Attack (SA)', 'show_sa')
            checkbox('Show Trick Attack (TA)', 'show_ta')
            checkbox('Show top-down radar', 'show_radar')
            if cfg.show_radar then
                slider_int('Radar size', 'radar_size', 80, 220)
                slider_int('Radar range (yalms)', 'radar_range', 8, 30)
            end
            slider_float('Scale', 'scale', 0.6, 2.5)
            if imgui.SetWindowFontScale == nil then
                imgui.Text('(Your Ashita build cannot scale text; scale affects bars and radar only.)')
            end
            slider_float('Background opacity', 'bg_alpha', 0.0, 1.0)
            if slider_int('Position X', 'pos_x', 0, 3840) then force_pos = true end
            if slider_int('Position Y', 'pos_y', 0, 2160) then force_pos = true end
            checkbox('Lock position (no dragging)', 'lock_pos')
            imgui.Text('Tip: you can also drag the overlay with the mouse.')
        end

        if imgui.CollapsingHeader('Tuning') then
            slider_int('SA tolerance (degrees)', 'sa_arc', 10, 90)
            slider_int('TA tolerance (degrees)', 'ta_arc', 10, 90)
            slider_int('TA ally range (yalms)', 'ta_range', 2, 20)
            checkbox('Flip facing convention (use if values look mirrored)', 'flip')
        end

        if imgui.CollapsingHeader('Colors and thresholds') then
            color_edit('High color', 'col_hi')
            color_edit('Medium color', 'col_mid')
            color_edit('Low color', 'col_lo')
            slider_int('High at or above (%)', 'hi_thr', 1, 100)
            slider_int('Medium at or above (%)', 'mid_thr', 0, 99)
        end

        if imgui.CollapsingHeader('Alerts') then
            checkbox('Flash the overlay', 'alert_flash')
            checkbox('Play a sound', 'alert_sound')
            checkbox('Alert for SA', 'alert_sa')
            checkbox('Alert for TA', 'alert_ta')
            slider_int('Alert at or above (%)', 'alert_thr', 50, 100)
            imgui.Text('Sound file: ' .. tostring(cfg.sound_path))
            imgui.Text('(change with /thfaim sound <path to .wav>)')
            if imgui.Button('Test alert') then trigger_alert() end
            tip('test_alert')
        end

        if imgui.CollapsingHeader('Visibility') then
            checkbox('Only show when THF is main or sub job', 'only_thf')
            checkbox('Hide the whole display unless SA or TA is active', 'hide_no_buff')
            checkbox('Show each of SA / TA only while its own buff is active', 'buff_only')
            imgui.Text('(Active = the Sneak Attack / Trick Attack buff is up, not off recast.)')
            local pl = AshitaCore:GetMemoryManager():GetPlayer()
            if pl ~= nil then
                local b = get_buffs(pl)
                local ids = {}
                for id, _ in pairs(b) do ids[#ids + 1] = tostring(id) end
                table.sort(ids)
                imgui.Separator()
                imgui.Text('Detected right now:')
                imgui.Text('  Sneak Attack: ' .. (b[BUFF_SNEAK_ATTACK] and 'ACTIVE' or 'not active'))
                imgui.Text('  Trick Attack: ' .. (b[BUFF_TRICK_ATTACK] and 'ACTIVE' or 'not active'))
                imgui.Text(string.format('  Sources: player=%d party=%d packet=%d %s', src_info.player, src_info.party, src_info.packet, src_info.err))
                imgui.Text('  All buff IDs: ' .. (#ids > 0 and table.concat(ids, ', ') or 'none'))
            end
        end

        if imgui.CollapsingHeader('Trick Attack ally') then
            local lock = cfg.ally_lock or ''
            imgui.Text(lock == '' and 'Currently: auto (best aligned party member)' or ('Currently locked to: ' .. lock))
            if imgui.Button('Auto') then cfg.ally_lock = ''; dirty = true end
            tip('ally_auto')
            local party = AshitaCore:GetMemoryManager():GetParty()
            if party ~= nil then
                for i = 1, 5 do
                    if party:GetMemberIsActive(i) == 1 then
                        local n = party:GetMemberName(i)
                        if n ~= nil and n ~= '' then
                            imgui.SameLine()
                            if imgui.Button(n .. '##ally' .. i) then cfg.ally_lock = n; dirty = true end
                            tip('ally_pick')
                        end
                    end
                end
            end
        end

        if imgui.CollapsingHeader('Advanced') then
            checkbox('Debug (show angles and why the overlay is hidden)', 'debug')
            if imgui.Button('Reset everything to defaults') then
                for k, v in pairs(make_defaults()) do cfg[k] = v end
                force_pos = true
                dirty = true
            end
            tip('reset')
        end
    end
    imgui.End()

    if not open[1] then config_open = false end
end

ashita.events.register('d3d_present', 'thfaim_present', function()
    render_overlay()
    render_config()

    -- save once nothing is being dragged or edited
    if dirty and not imgui.IsAnyItemActive() and not imgui.IsMouseDown(0) then
        settings.save()
        dirty = false
    end
end)

----------------------------------------------------------------
-- commands
----------------------------------------------------------------
ashita.events.register('command', 'thfaim_command', function(e)
    local args = e.command:args()
    if #args == 0 then return end
    local c1 = args[1]:lower()
    if c1 ~= '/thfaim' and c1 ~= '/taim' then return end
    e.blocked = true

    local cmd = args[2] and args[2]:lower() or 'config'
    local n = tonumber(args[3])

    if cmd == 'config' or cmd == 'cfg' then
        config_open = not config_open
    elseif cmd == 'sa' and n then
        cfg.sa_arc = n; settings.save(); say('SA tolerance: ' .. n .. ' degrees')
    elseif cmd == 'ta' and n then
        cfg.ta_arc = n; settings.save(); say('TA tolerance: ' .. n .. ' degrees')
    elseif cmd == 'range' and n then
        cfg.ta_range = n; settings.save(); say('TA ally range: ' .. n .. ' yalms')
    elseif cmd == 'ally' then
        if args[3] == nil or args[3]:lower() == 'auto' then
            cfg.ally_lock = ''
            say('TA ally: auto')
        else
            cfg.ally_lock = args[3]
            say('TA ally locked to ' .. args[3])
        end
        settings.save()
    elseif cmd == 'sound' and args[3] then
        cfg.sound_path = table.concat(args, ' ', 3)
        settings.save()
        say('Alert sound set to ' .. cfg.sound_path)
    elseif cmd == 'flip' then
        cfg.flip = not cfg.flip; settings.save(); say('Flip: ' .. tostring(cfg.flip))
    elseif cmd == 'debug' then
        cfg.debug = not cfg.debug; settings.save(); say('Debug: ' .. tostring(cfg.debug))
    else
        say('/thfaim config            - open the settings window')
        say('/thfaim ally <name|auto>  - lock TA to one party member')
        say('/thfaim sound <path>      - set the alert .wav file')
        say('/thfaim sa|ta|range <n>   - quick tuning')
        say('/thfaim flip | debug      - toggles')
    end
end)

ashita.events.register('load', 'thfaim_load', function()
    say('Loaded. Type /thfaim config to open the settings window.')
end)
