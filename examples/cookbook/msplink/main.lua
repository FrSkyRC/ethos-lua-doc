-- MSP link tool: reads data from a flight controller and writes it back,
-- over S.Port / F.Port or CRSF / ELRS telemetry.
-- https://frskyrc.github.io/ethos-lua-doc/cookbook/msp-link/
--
-- It reads the MSP API version and the craft name, and saves a new craft name
-- (MSP_SET_NAME, then MSP_EEPROM_WRITE). These three commands exist in most
-- firmware that speaks MSP; check your firmware's list for anything else.

-- Absolute path: relative paths only resolve against this folder while
-- main.lua is loading.
local msp = assert(loadfile("SCRIPTS:/msplink/msp.lua"))()

local MSP_API_VERSION = 1
local MSP_NAME = 10
local MSP_SET_NAME = 11
local MSP_EEPROM_WRITE = 250
local MAX_NAME = 16

local telemetryActive -- system event source, looked up on create
local state           -- everything the open page owns; nil while closed

local function setStatus(text)
  if state.statusText ~= text then -- only touch the field when the text changes
    state.statusText = text
    state.statusField:value(text)
  end
end

local function bytesToString(data)
  local n = math.min(#data, MAX_NAME)
  return n > 0 and string.char(table.unpack(data, 1, n)) or ""
end

local function stringToBytes(s)
  local t = {}
  for i = 1, math.min(#s, MAX_NAME) do t[i] = s:byte(i) end
  return t
end

---------------------------------------------------------------- requests
local function readAll()
  local link = state.link
  setStatus("Reading...")
  link:request(MSP_API_VERSION, nil, function(d)
    state.apiField:value(string.format("%d.%d", msp.u8(d, 2), msp.u8(d, 3)))
  end, function(reason) setStatus("API version: " .. reason) end)

  link:request(MSP_NAME, nil, function(d)
    state.name = bytesToString(d)
    form.invalidate()            -- the text field reads state.name through its getter
    setStatus("Read OK")
  end, function(reason) setStatus("Name: " .. reason) end)
end

local function saveName()
  local link = state.link
  if not link or link:busy() then return end
  setStatus("Saving...")
  link:request(MSP_SET_NAME, stringToBytes(state.name), nil,
    function(reason) setStatus("Set name: " .. reason) end, true)
  -- Settings live in RAM until the FC writes them to flash. Most firmware
  -- refuses to save while armed.
  link:request(MSP_EEPROM_WRITE, nil, function() setStatus("Saved") end,
    function(reason) setStatus("Save: " .. reason) end, true)
end

---------------------------------------------------------------- page
local function create()
  telemetryActive = system.getSource({ category = CATEGORY_SYSTEM_EVENT, member = TELEMETRY_ACTIVE })
  state = { name = "", statusText = "" }

  local line = form.addLine("Status")
  state.statusField = form.addStaticText(line, nil, "Waiting for telemetry")

  line = form.addLine("Link")
  state.linkField = form.addStaticText(line, nil, "-")

  line = form.addLine("MSP API version")
  state.apiField = form.addStaticText(line, nil, "-")

  line = form.addLine("Craft name")
  form.addTextField(line, nil, function() return state.name end,
    function(v) state.name = v end)

  line = form.addLine("")
  local slots = form.getFieldSlots(line, { 0, 0 })
  form.addButton(line, slots[1], { text = "Read", press = function()
    if state.link and not state.link:busy() then readAll() end
  end })
  form.addButton(line, slots[2], { text = "Save", press = saveName })
  return state
end

local function wakeup()
  if not state then return end
  local link = state.link

  if not (telemetryActive and telemetryActive:state()) then
    if link then link:clear() end -- the FC can't answer: drop what is queued
    setStatus("Waiting for telemetry")
    return
  end

  if not link then
    -- Open the link once telemetry is up: CRSF detection needs a discovered sensor.
    link = msp.open()
    if not link then setStatus("No RF module enabled"); return end
    state.link = link
    state.linkField:value(link:name())
    readAll()
  end

  link:wakeup()
end

local function close()
  if state and state.link then state.link:clear() end
  state = nil -- release the link, its sensor and the form fields
end

local function init()
  system.registerSystemTool({
    name = "MSP link",
    icon = lcd.loadMask("SCRIPTS:/msplink/icon.png"),
    create = create, wakeup = wakeup, close = close,
  })
end

return { init = init }
