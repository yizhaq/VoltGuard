-- ============================================================================
-- VoltGuard - LiPo battery widget for FrSky ETHOS (Tandem X18RS and other radios)
-- Install to: RADIO:/scripts/VoltGuard/main.lua
-- ============================================================================

local KEY  = "mybatt"      -- unique widget key, 7 characters max
local NAME = "VoltGuard"

-- ---------------------------------------------------------------------------
-- Constants
-- ---------------------------------------------------------------------------

-- LiPo: empty / full voltage per cell
local CELL_MIN, CELL_MAX = 3.50, 4.20

local CELL_CHOICES = {}
for i = 1, 14 do CELL_CHOICES[i] = { i .. "S", i } end

-- Alert stages: 1 = first alert, 2 = second alert, 3 = landing
local STAGES = 3
-- Colors: green / orange (second alert) / red (landing)
local LEVEL_OK, LEVEL_WARNING, LEVEL_CRITICAL = 0, 1, 2

local WAKEUP_PERIOD = 0.05   -- s, 20 Hz is plenty
local BLINK_PERIOD  = 0.5    -- s, each blink phase
local STALE_MS      = 5000   -- ms, a value older than this = no signal
local LOST_MS       = 1500   -- ms, same, when ETHOS also reports telemetry lost
local MIN_VALID_V   = 0.5    -- V, anything below means "no battery / no value"

local BEEP_COUNT    = 3      -- beeps at the landing alert
local BEEP_HZ       = 1800
local BEEP_MS       = 180
local BEEP_STEP     = 0.35   -- s between beeps
local LEVEL_HYST    = 2      -- %, stops the color flickering around a threshold
local REARM_HOLD    = 30     -- s above a threshold before its alert re-arms

local SETTLE_TIME    = 2.5   -- s, a small change must last this long to be shown
local JUMP_TENTHS    = 3     -- 0.1 V units, a change this big is shown at once
local RELEASE_TIME   = 0.3   -- s, the button must stay released this long to count again
local HOLD_RESET     = 3.0   -- s, holding the button this long resets the minimum
local SPEAK_GAP      = 1.0   -- s, never two readings closer than this

local START_QUIET    = 5     -- s after the signal appears with no voice alerts
local SWAP_GAP       = 10    -- s without signal that may mean a new battery
local SWAP_RISE      = 10    -- %, how much fuller a new battery has to be

local DEFAULT_SENSOR = "ADC2"
local DEFAULT_SWITCH = "SJ\u{2193}"   -- SJ pressed (SJ + down arrow)

local NO_RX = "NO  RX"       -- two spaces: the ETHOS font has a very thin space
local ALIGN_CENTER = TEXT_CENTERED or CENTERED
local ALIGN_LEFT   = TEXT_LEFT or LEFT
local ALIGN_RIGHT  = TEXT_RIGHT or RIGHT
local FONTS = { FONT_XXL, FONT_XL, FONT_L, FONT_M, FONT_S, FONT_XS, FONT_XXS }

-- Colors are created once, never inside paint()
local C_CASE       = lcd.RGB(255, 255, 255)
local C_TRACK      = lcd.RGB(8, 10, 14)
local C_TRACK_DAY  = lcd.RGB(215, 215, 215)
local C_TEXT       = lcd.RGB(255, 255, 255)
local C_DIM        = lcd.RGB(160, 170, 185)
local C_FILL       = lcd.RGB(255, 248, 215)
local C_PCT        = lcd.RGB(240, 226, 140)
local C_ORANGE     = lcd.RGB(255, 150, 20)
local C_RED        = lcd.RGB(240, 50, 50)
local C_BG_WARN    = lcd.RGB(120, 62, 0)
local C_BG_CRIT    = lcd.RGB(165, 0, 0)

local LEVEL_COLOR = { [0] = C_FILL, C_ORANGE, C_RED }
local BLINK_BG    = { C_BG_WARN, C_BG_CRIT }

local LIMIT_LABELS   = { "First Alert", "Second Alert", "Landing Alert" }
local LIMIT_DEFAULTS = { 70, 35, 15 }

local floor, max, min = math.floor, math.max, math.min

local function clamp(v, lo, hi)
  if v < lo then return lo elseif v > hi then return hi end
  return v
end

-- ---------------------------------------------------------------------------
-- Voltage source
-- ---------------------------------------------------------------------------

local telemetryActive = nil

local function telemetryLost()
  if not telemetryActive then
    telemetryActive = system.getSource({
      category = CATEGORY_SYSTEM_EVENT,
      member = SYSTEM_EVENT_TELEMETRY_ACTIVE or TELEMETRY_ACTIVE,
    })
  end
  return telemetryActive ~= nil and telemetryActive:state() == false
end

-- Raw sensor voltage, or nil when there is no signal.
-- A telemetry sensor keeps its last value after signal loss, so the link state
-- and the age of the value are checked as well.
local function readRaw(widget)
  local src = widget.source
  if not src then return nil end
  local v = src:value()
  if type(v) ~= "number" or v < MIN_VALID_V then return nil end
  if src:category() == CATEGORY_TELEMETRY_SENSOR then
    local lost = telemetryLost()
    local age = src.age and src:age() or nil      -- age() exists since ETHOS 1.6.2
    if age then
      if age > (lost and LOST_MS or STALE_MS) then return nil end
    elseif lost then
      return nil
    end
  end
  return v
end

local function calibrate(widget, raw)
  return raw * widget.ratio / 1000 + widget.offset / 100
end

-- Steadies the shown voltage, so it does not flip between two tenths
local function steady(widget, volts, now)
  local new = floor(volts * 10 + 0.5)
  local shown = widget.tenths
  if not shown or math.abs(new - shown) >= JUMP_TENTHS then
    widget.since = nil
    return new
  end
  if new == shown then
    widget.since = nil
    return shown
  end
  local dir = new > shown and 1 or -1
  if not widget.since or widget.dir ~= dir then
    widget.since, widget.dir = now, dir
  elseif now - widget.since >= SETTLE_TIME then
    widget.since = nil
    return new
  end
  return shown
end

local function percentOf(widget, volts)
  local pct = (volts / widget.cells - CELL_MIN) / (CELL_MAX - CELL_MIN) * 100
  return floor(clamp(pct, 0, 100) + 0.5)
end

-- Shared by all copies of the widget, so two copies never talk twice
local lastSpoken, lastBeep = -10, -10

local function speak(widget)
  local now = os.clock()
  if widget.tenths and now - lastSpoken >= SPEAK_GAP then
    lastSpoken = now
    system.playNumber(widget.tenths / 10, UNIT_VOLT, 1)
  end
end

local function beep()
  local now = os.clock()
  if now - lastBeep >= BEEP_STEP * 0.8 then
    lastBeep = now
    system.playTone(BEEP_HZ, BEEP_MS)
  end
end

-- ---------------------------------------------------------------------------
-- Defaults
-- ---------------------------------------------------------------------------

local function isSet(source)
  return source ~= nil and source:name() ~= "---"
end

local function defaultSensor()
  return system.getSource({ category = CATEGORY_TELEMETRY_SENSOR, name = DEFAULT_SENSOR })
end

-- Looked up by name: the position numbers differ between radios
local function defaultSwitch()
  for member = 0, 63 do
    local s = system.getSource({ category = CATEGORY_SWITCH_POSITION, member = member })
    if s and s:name() == DEFAULT_SWITCH then return s end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Alerts
-- ---------------------------------------------------------------------------

-- Lowest threshold crossed: 0 (none) to 3 (landing)
local function nextStage(widget, pct)
  local limits, old = widget.limits, widget.stage
  for i = STAGES, 1, -1 do
    if pct <= limits[i] + (old >= i and LEVEL_HYST or 0) then return i end
  end
  return 0
end

local function resetAlerts(widget)
  for i = 1, STAGES do
    widget.done[i] = false
    widget.clearAt[i] = false
  end
  widget.pending, widget.beeps = nil, 0
end

-- Power-up, model change and battery connection never read the voltage: the
-- thresholds that are already crossed are marked as done. Only a threshold
-- crossed later is read. A battery that is already at the landing level still
-- gets the warning beeps.
local function takeBaseline(widget, now)
  resetAlerts(widget)
  if not widget.alerts then return end
  for i = 1, widget.stage do widget.done[i] = true end
  if widget.stage == STAGES then
    widget.pending, widget.beeps, widget.mute = STAGES, BEEP_COUNT, true
    widget.nextStepAt = now
  end
end

local function updateAlerts(widget, now)
  if not widget.alerts then
    resetAlerts(widget)
    return
  end
  local stage = widget.stage
  local done, clearAt = widget.done, widget.clearAt

  -- Entering a stage: one reading (with beeps first at the landing stage)
  if stage > 0 and not done[stage] then
    for i = 1, stage do done[i] = true end
    widget.pending, widget.mute = stage, false
    widget.beeps = (stage == STAGES) and BEEP_COUNT or 0
    widget.nextStepAt = now
  end

  -- Re-arm only after the voltage stayed above the threshold for a while
  for i = 1, STAGES do
    if done[i] and stage < i then
      if not clearAt[i] then
        clearAt[i] = now
      elseif now - clearAt[i] >= REARM_HOLD then
        done[i], clearAt[i] = false, false
      end
    else
      clearAt[i] = false
    end
  end

  -- Play one step at a time (never blocks)
  if widget.pending and now >= widget.nextStepAt then
    if widget.beeps > 0 then
      beep()
      widget.beeps = widget.beeps - 1
      widget.nextStepAt = now + BEEP_STEP
    else
      if not widget.mute then speak(widget) end
      widget.pending = nil
    end
  end
end

-- ---------------------------------------------------------------------------
-- Manual reading switch
-- ---------------------------------------------------------------------------

-- A short press reads the voltage when the button is let go. Holding it for
-- HOLD_RESET seconds resets the minimum (one beep) and reads nothing, so no
-- voice can come from this widget while the button is down. The alerts are left
-- as they are.
local function updateSwitch(widget, now)
  local sw = widget.readSwitch
  if not sw then return end
  if sw:state() == true then
    widget.releasedAt = nil
    -- armed is false on the first pass: a button already held does nothing
    if widget.armed then
      widget.armed, widget.pressedAt = false, now
    elseif widget.pressedAt and not widget.wasReset
        and now - widget.pressedAt >= HOLD_RESET then
      widget.wasReset = true
      widget.minRaw = widget.raw     -- nil without signal, the live value otherwise
      beep()
    end
  else
    widget.releasedAt = widget.releasedAt or now
    if now - widget.releasedAt >= RELEASE_TIME then
      if widget.pressedAt and not widget.wasReset then speak(widget) end
      widget.pressedAt, widget.wasReset, widget.armed = nil, false, true
    end
  end
end

-- ---------------------------------------------------------------------------
-- Widget life cycle
-- ---------------------------------------------------------------------------

local function create()
  local widget = {
    -- settings
    source = nil, cells = 6,
    ratio = 1000,            -- 0.1 % units (1000 = 100.0 %)
    offset = 0,              -- 0.01 V units
    showMin = true,
    alerts = true,
    limits = { 70, 35, 15 }, -- %, first alert / second alert / landing
    readSwitch = defaultSwitch(),
    -- live values (cache)
    raw = nil, minRaw = nil,
    tenths = nil, minTenths = nil, percent = nil,
    stage = 0, level = LEVEL_OK, blink = false,
    done = {}, clearAt = {}, pending = nil, beeps = 0, nextStepAt = 0,
    mute = false,
    baseline = "start",      -- "start" / "swap" while waiting to take a baseline
    quietUntil = nil, lostAt = nil, lastPct = nil,
    voltText = NO_RX, pctText = "--%", minText = "MIN  --.-V",
    -- timing
    nextWakeup = 0, nextLookup = 0, armed = false, releasedAt = nil, pressedAt = nil, wasReset = false,
    -- layout cache
    layW = 0, layH = 0,
  }
  resetAlerts(widget)
  return widget
end

local function updateMinText(widget)
  if widget.minTenths then
    widget.minText = string.format("MIN  %.1fV", widget.minTenths / 10)
  else
    widget.minText = "MIN  --.-V"
  end
end

local function wakeup(widget)
  local now = os.clock()
  if now < widget.nextWakeup then return end
  widget.nextWakeup = now + WAKEUP_PERIOD

  local dirty = false

  -- No sensor chosen: use ADC2 as soon as the receiver reports it
  if not isSet(widget.source) and now >= widget.nextLookup then
    widget.nextLookup = now + 1
    widget.source = defaultSensor() or widget.source
  end

  -- Values
  local raw = readRaw(widget)
  local tenths, percent = nil, nil
  if raw then
    if not widget.minRaw or raw < widget.minRaw then widget.minRaw = raw end
    tenths = steady(widget, max(0, calibrate(widget, raw)), now)
    percent = percentOf(widget, tenths / 10)
  end
  widget.raw = raw

  if tenths ~= widget.tenths then
    widget.tenths = tenths
    widget.voltText = tenths and string.format("%.1fV", tenths / 10) or NO_RX
    dirty = true
  end
  if percent ~= widget.percent then
    widget.percent = percent
    widget.pctText = percent and (percent .. "%") or "--%"
    dirty = true
  end

  local minTenths = widget.minRaw
    and floor(max(0, calibrate(widget, widget.minRaw)) * 10 + 0.5) or nil
  if minTenths ~= widget.minTenths then
    widget.minTenths = minTenths
    updateMinText(widget)
    dirty = true
  end

  -- Level and alerts (frozen while there is no signal)
  if percent then
    widget.stage = nextStage(widget, percent)
    local level = max(LEVEL_OK, widget.stage - 1)
    if level ~= widget.level then
      widget.level = level
      dirty = true
    end

    if widget.lostAt and widget.lastPct and not widget.baseline
        and now - widget.lostAt >= SWAP_GAP then
      widget.baseline = "swap"
    end
    widget.lostAt = nil

    if widget.baseline then
      -- let the first readings settle before deciding anything
      widget.quietUntil = widget.quietUntil or now + START_QUIET
      if now >= widget.quietUntil then
        if widget.baseline == "start" or percent >= widget.lastPct + SWAP_RISE then
          takeBaseline(widget, now)
        end
        widget.baseline, widget.quietUntil = nil, nil
      end
    end
    if not widget.baseline then
      updateAlerts(widget, now)
      widget.lastPct = percent
    end
  else
    widget.quietUntil = nil
    widget.lostAt = widget.lostAt or now
  end
  local minBefore = widget.minRaw
  updateSwitch(widget, now)
  if widget.minRaw ~= minBefore then
    widget.minTenths = widget.minRaw
      and floor(max(0, calibrate(widget, widget.minRaw)) * 10 + 0.5) or nil
    updateMinText(widget)
    dirty = true
  end

  -- Blinking
  local blink = percent ~= nil and widget.level > LEVEL_OK
    and floor(now / BLINK_PERIOD) % 2 == 0
  if blink ~= widget.blink then
    widget.blink = blink
    dirty = true
  end

  if dirty then lcd.invalidate() end
end

-- ---------------------------------------------------------------------------
-- Layout: computed only when the window size changes
-- ---------------------------------------------------------------------------

-- Largest font in which the text fits the box
local function fitFont(text, maxW, maxH)
  local font, tw, th
  for i = 1, #FONTS do
    font = FONTS[i]
    lcd.font(font)
    tw, th = lcd.getTextSize(text)
    if tw <= maxW and th <= maxH then break end
  end
  return font, th, tw
end

-- Left: a slim battery icon over the full height.
-- Right: the voltage, with the percentage and the (optional) minimum below it.
local function layout(widget, w, h)
  widget.layW, widget.layH = w, h

  local m = clamp(floor(min(w, h) * 0.08), 3, 14)
  local availH = h - m * 2
  local iw = clamp(floor(availH * 0.48), 10, max(10, floor(w * 0.18)))
  local ih = min(availH, floor(iw * 2.4))
  widget.icoX, widget.icoY = m, floor((h - ih) / 2)
  widget.icoW, widget.icoH = iw, ih
  widget.capH = max(2, floor(ih * 0.06))
  widget.capW = max(4, floor(iw * 0.4))
  widget.wall = iw >= 40 and 3 or (iw >= 20 and 2 or 1)

  local x = m + iw + max(m, 8)
  local rw = max(10, w - x - m)
  local cx = x + floor(rw / 2)
  local showMin = widget.showMin and availH >= 34

  -- Bottom row: percentage and minimum in the same font
  local rowFont, rowH = fitFont(showMin and "100% MIN  88.8V" or "100%",
    rw, floor(availH * 0.34))

  -- Voltage above it
  local room = availH - rowH
  local font, voltH = fitFont("88.8V", rw - 1, room + 8)   -- fonts have spare height
  widget.voltFont, widget.bigH = font, nil

  -- Only in large windows: drawn digits, larger than the largest font
  if h >= 220 and w >= 500 then
    lcd.font(FONT_XXL)
    local unitW = lcd.getTextSize("V")
    local bigH = floor(min(room * 0.75, (rw - unitW) / 2.25))
    if bigH > voltH then
      widget.bigH = bigH
      widget.noRxDy = floor((bigH - voltH) / 2)
      voltH = bigH + floor(bigH * 0.15)
    end
  end

  local y = floor((h - voltH - rowH) / 2)
  widget.voltX, widget.voltY = cx, y
  widget.rowFont, widget.rowY = rowFont, y + voltH
  widget.showRowMin = showMin
  widget.pctX = showMin and x or cx
  widget.minX = w - m
end

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------

-- Segments: top, top-right, bottom-right, bottom, bottom-left, top-left, middle
local SEGMENTS = {
  ["0"] = { 1, 2, 3, 4, 5, 6 }, ["1"] = { 2, 3 },       ["2"] = { 1, 2, 7, 5, 4 },
  ["3"] = { 1, 2, 7, 3, 4 },    ["4"] = { 6, 7, 2, 3 }, ["5"] = { 1, 6, 7, 3, 4 },
  ["6"] = { 1, 6, 7, 5, 3, 4 }, ["7"] = { 1, 2, 3 },    ["8"] = { 1, 2, 3, 4, 5, 6, 7 },
  ["9"] = { 1, 2, 3, 4, 6, 7 },
}

-- One segment: a bar with pointed ends, centered on (cx, cy)
local function drawSegment(cx, cy, len, t, vertical)
  local a, b = floor(len / 2), floor(t / 2)
  local body = a - b
  if vertical then
    lcd.drawFilledRectangle(cx - b, cy - body, b * 2 + 1, body * 2 + 1)
    lcd.drawFilledTriangle(cx - b, cy - body, cx + b, cy - body, cx, cy - a)
    lcd.drawFilledTriangle(cx - b, cy + body, cx + b, cy + body, cx, cy + a)
  else
    lcd.drawFilledRectangle(cx - body, cy - b, body * 2 + 1, b * 2 + 1)
    lcd.drawFilledTriangle(cx - body, cy - b, cx - body, cy + b, cx - a, cy)
    lcd.drawFilledTriangle(cx + body, cy - b, cx + body, cy + b, cx + a, cy)
  end
end

local function drawDigit(char, x, y, w, h, t)
  local segments = SEGMENTS[char]
  if not segments then return end
  local b = floor(t / 2)
  local left, right, mid = x + b, x + w - b, x + floor(w / 2)
  local top, bottom, center = y + b, y + h - b, y + floor(h / 2)
  local hLen, vLen = right - left - 2, center - top - 2
  local upper, lower = floor((top + center) / 2), floor((center + bottom) / 2)
  for i = 1, #segments do
    local s = segments[i]
    if s == 1 then drawSegment(mid, top, hLen, t, false)
    elseif s == 2 then drawSegment(right, upper, vLen, t, true)
    elseif s == 3 then drawSegment(right, lower, vLen, t, true)
    elseif s == 4 then drawSegment(mid, bottom, hLen, t, false)
    elseif s == 5 then drawSegment(left, lower, vLen, t, true)
    elseif s == 6 then drawSegment(left, upper, vLen, t, true)
    else drawSegment(mid, center, hLen, t, false) end
  end
end

-- Big voltage, centered on cx, e.g. "22.8V" (the "V" uses the largest font)
local function drawBigVoltage(text, cx, y, h)
  local t = max(4, floor(h * 0.15))
  local w = floor(h * 0.54)
  local gap = floor(h * 0.15)
  lcd.font(FONT_XXL)
  local unitW, unitH = lcd.getTextSize("V")

  local count = #text - 1                     -- without the "V"
  local total = (count - 1) * (w + gap) + t + gap + unitW
  local x = floor(cx - total / 2)
  for i = 1, count do
    local char = text:sub(i, i)
    if char == "." then
      lcd.drawFilledRectangle(x, y + h - t, t, t)
      x = x + t + gap
    else
      drawDigit(char, x, y, w, h, t)
      x = x + w + gap
    end
  end
  lcd.drawText(x, y + h - floor(unitH * 0.82), "V")
end

local function drawBattery(widget, color, caseColor, trackColor)
  local x, y, w, h = widget.icoX, widget.icoY, widget.icoW, widget.icoH
  local cap, wall = widget.capH, widget.wall

  lcd.color(caseColor)
  lcd.drawFilledRectangle(x + floor((w - widget.capW) / 2), y, widget.capW, cap)
  lcd.drawFilledRectangle(x, y + cap, w, h - cap)

  local ix, iy = x + wall, y + cap + wall
  local iw, ih = w - wall * 2, h - cap - wall * 2
  lcd.color(trackColor)
  lcd.drawFilledRectangle(ix, iy, iw, ih)

  local pct = widget.percent
  if pct and pct > 0 then
    local pad = wall > 1 and 2 or 0
    local fullH = ih - pad * 2
    local fillH = max(2, floor(fullH * pct / 100 + 0.5))
    lcd.color(color)
    lcd.drawFilledRectangle(ix + pad, iy + pad + fullH - fillH, iw - pad * 2, fillH)
  end
end

local function paint(widget)
  local w, h = lcd.getWindowSize()
  if not w or not h or w < 40 or h < 20 then return end
  if w ~= widget.layW or h ~= widget.layH then layout(widget, w, h) end

  local valid = widget.percent ~= nil
  local level = valid and widget.level or LEVEL_OK
  local blink = widget.blink
  local color = LEVEL_COLOR[level]

  -- The background is the radio's own: the widget paints it only while blinking.
  -- Text follows the theme, white on a blinking background.
  local dark = not lcd.darkMode or lcd.darkMode()
  local text = lcd.themeColor(THEME_DEFAULT_COLOR)
  if blink then
    lcd.color(BLINK_BG[level])
    lcd.drawFilledRectangle(0, 0, w, h)
    text = C_TEXT
  end
  -- Cream and pale yellow are unreadable on a light theme
  if level == LEVEL_OK and not dark then color = text end

  drawBattery(widget, color, text, (dark or blink) and C_TRACK or C_TRACK_DAY)

  -- Texts
  lcd.color(valid and text or C_RED)
  if widget.bigH and valid then
    drawBigVoltage(widget.voltText, widget.voltX, widget.voltY, widget.bigH)
  else
    lcd.font(widget.voltFont)
    local y = widget.voltY + (widget.bigH and widget.noRxDy or 0)
    lcd.drawText(widget.voltX, y, widget.voltText, ALIGN_CENTER)
    lcd.drawText(widget.voltX + 1, y, widget.voltText, ALIGN_CENTER)   -- bold
  end

  lcd.font(widget.rowFont)
  lcd.color(not valid and C_DIM
    or (blink and text or (level > LEVEL_OK and color or (dark and C_PCT or text))))
  local align = widget.showRowMin and ALIGN_LEFT or ALIGN_CENTER
  lcd.drawText(widget.pctX, widget.rowY, widget.pctText, align)
  lcd.drawText(widget.pctX + 1, widget.rowY, widget.pctText, align)

  if widget.showRowMin then
    lcd.color(text)
    lcd.drawText(widget.minX, widget.rowY, widget.minText, ALIGN_RIGHT)
    lcd.drawText(widget.minX - 1, widget.rowY, widget.minText, ALIGN_RIGHT)
  end
end

-- ---------------------------------------------------------------------------
-- Minimum reset
-- ---------------------------------------------------------------------------

local function resetMin(widget)
  widget.minRaw = widget.raw     -- nil without signal, the live value otherwise
  resetAlerts(widget)
  widget.baseline, widget.quietUntil, widget.lastPct = "start", nil, nil
end

-- ---------------------------------------------------------------------------
-- Settings page
-- ---------------------------------------------------------------------------

local function configure(widget)
  local line, field

  line = form.addLine("Voltage Sensor")
  form.addSourceField(line, nil,
    function() return widget.source end,
    function(v)
      widget.source = v
      widget.raw = nil
      resetMin(widget)       -- the old minimum belongs to another sensor
    end)

  line = form.addLine("Cells")
  form.addChoiceField(line, nil, CELL_CHOICES,
    function() return widget.cells end,
    function(v) widget.cells = v end)

  line = form.addLine("Ratio")
  field = form.addNumberField(line, nil, 500, 2000,
    function() return widget.ratio end,
    function(v) widget.ratio = v end)
  field:decimals(1)
  field:suffix("%")
  field:default(1000)

  line = form.addLine("Offset")
  field = form.addNumberField(line, nil, -500, 500,
    function() return widget.offset end,
    function(v) widget.offset = v end)
  field:decimals(2)
  field:suffix("V")
  field:default(0)

  line = form.addLine("Show Min Voltage")
  form.addBooleanField(line, nil,
    function() return widget.showMin end,
    function(v)
      widget.showMin = v
      widget.layW = 0        -- forces a new layout
      lcd.invalidate()
    end)

  line = form.addLine("Enable Alerts")
  form.addBooleanField(line, nil,
    function() return widget.alerts end,
    function(v) widget.alerts = v end)

  for i = 1, STAGES do
    line = form.addLine(LIMIT_LABELS[i])
    field = form.addNumberField(line, nil, 0, 99,
      function() return widget.limits[i] end,
      function(v) widget.limits[i] = v end)
    field:suffix("%")
    field:default(LIMIT_DEFAULTS[i])
  end

  line = form.addLine("Read Voltage Switch")
  form.addSwitchField(line, nil,
    function() return widget.readSwitch end,
    function(v)
      widget.readSwitch = v
      widget.armed, widget.releasedAt, widget.pressedAt = false, nil, nil
    end)
end

-- ---------------------------------------------------------------------------
-- Storage
-- ---------------------------------------------------------------------------

local function readInt(label, default, lo, hi)
  local v = storage.read(label)
  if type(v) ~= "number" then return default end
  return clamp(floor(v), lo, hi)
end

-- A saved Source / switch, or nil for anything else
local function asSource(v)
  local t = type(v)
  if t == "userdata" or t == "table" then return v end
  return nil
end

-- ETHOS restores values by ORDER, not by label: read() and write() must keep
-- the same order. The second value is the format number; versions before it
-- stored the battery type (1-4) there.
local FORMAT = 104

local function read(widget)
  widget.source     = asSource(storage.read("source"))
  local format      = readInt("format", 1, 1, 9999)
  widget.cells      = readInt("cells", 6, 1, 14)
  widget.ratio      = readInt("ratio", 1000, 500, 2000)
  widget.offset     = readInt("offset", 0, -500, 500)
  widget.alerts     = storage.read("alerts") ~= false
  local second      = readInt("second", 35, 0, 99)
  widget.limits[3]  = readInt("landing", 15, 0, 99)

  if format >= 103 then
    widget.limits[2] = second
    widget.limits[1] = readInt("first", 70, 0, 99)
    widget.showMin   = storage.read("showMin") ~= false
    local sw = asSource(storage.read("readSwitch"))
    -- Settings saved before SJ became the default move to SJ once
    if format >= FORMAT then widget.readSwitch = sw end
  else
    -- Older settings: the second alert takes the new default (35 %), and the
    -- very first version has one extra number before the switch
    local sw = storage.read("readSwitch")
    if type(sw) == "number" then storage.read("readSwitch") end
  end
end

local function write(widget)
  storage.write("source", widget.source)
  storage.write("format", FORMAT)
  storage.write("cells", widget.cells)
  storage.write("ratio", widget.ratio)
  storage.write("offset", widget.offset)
  storage.write("alerts", widget.alerts)
  storage.write("second", widget.limits[2])
  storage.write("landing", widget.limits[3])
  storage.write("first", widget.limits[1])
  storage.write("showMin", widget.showMin)
  storage.write("readSwitch", widget.readSwitch)
end

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------

local function init()
  system.registerWidget({
    key = KEY, name = NAME,
    create = create, wakeup = wakeup, paint = paint,
    configure = configure, read = read, write = write,
    title = false,
  })
end

return { init = init }
