-- Interop test: the radio side (examples/cookbook/msplink/msp.lua) against the
-- controller side (examples/controller/*.c), byte for byte on the wire.
-- Fakes Ethos's sport/crsf sensor objects; the controller runs in test/driver.
--
--   cd examples/controller/test
--   cc -std=c99 -Wall -Wextra -o driver driver.c ../msp_tlm.c ../sport_msp.c ../crsf_msp.c ../example_commands.c
--   lua5.4 interop.lua ./driver ../../cookbook/msplink/msp.lua

local DRIVER, MSP_PATH = arg[1], arg[2]

local clock = 0
os.clock = function() return clock end

---------------------------------------------------------------- driver process
-- A fresh controller for each transport. A FIFO gives both directions.
local fifo, fromDriver, toDriver

local function startDriver()
  fifo = os.tmpname()
  os.remove(fifo)
  assert(os.execute("mkfifo " .. fifo))
  fromDriver = assert(io.popen(DRIVER .. " < " .. fifo, "r"))
  toDriver = assert(io.open(fifo, "w"))
end

local function stopDriver()
  toDriver:close()
  fromDriver:close()
  os.remove(fifo)
end

local function hex(bytes)
  local t = {}
  for i = 1, #bytes do t[i] = string.format("%02X", bytes[i]) end
  return table.concat(t)
end

local function unhex(s)
  local t = {}
  for h in s:gmatch("%x%x") do t[#t + 1] = tonumber(h, 16) end
  return t
end

local function exchange(kind, bytes)
  toDriver:write(kind, " ", hex(bytes), "\n")
  toDriver:flush()
  return unhex(assert(fromDriver:read("l")))
end

---------------------------------------------------------------- wire encodings
local function sportChecksum(p, n)
  local sum = 0
  for i = 1, n do
    sum = sum + p[i]
    sum = (sum + (sum >> 8)) & 0xFF
  end
  return 0xFF - sum
end

local function crc8(p, first, last)
  local crc = 0
  for i = first, last do
    crc = crc ~ p[i]
    for _ = 1, 8 do
      crc = (crc & 0x80 ~= 0) and (((crc << 1) ~ 0xD5) & 0xFF) or ((crc << 1) & 0xFF)
    end
  end
  return crc
end

---------------------------------------------------------------- fake Ethos
local env = {}

local function install(kind)
  env.downlink = {}   -- wire bytes the receiver will put on the bus / frames to send
  env.inbound = {}    -- frames popFrame() returns
  env.refuse = 0
  env.dropNext = false

  _G.model = { getModule = function(i)
    local on = (kind == "sport" and i == 0) or (kind == "crsf" and i == 1)
    return { enable = function() return on end }
  end }
  _G.system = { getSource = function(t)
    if kind == "crsf" and t.crsfId == 0x14 then return {} end
  end }

  _G.sport = { getSensor = function()
    return {
      pushFrame = function(_, f)
        if env.refuse > 0 then env.refuse = env.refuse - 1; return false end
        assert(f.physId == 0x0D and f.primId == 0x30)
        local d = { 0x30, f.appId & 0xFF, (f.appId >> 8) & 0xFF,
          f.value & 0xFF, (f.value >> 8) & 0xFF, (f.value >> 16) & 0xFF, (f.value >> 24) & 0xFF }
        d[8] = sportChecksum(d, 7)
        local w = env.downlink
        w[#w + 1] = 0x7E; w[#w + 1] = 0x0D
        for i = 1, 8 do
          if d[i] == 0x7E or d[i] == 0x7D then w[#w + 1] = 0x7D; w[#w + 1] = d[i] ~ 0x20
          else w[#w + 1] = d[i] end
        end
        return true
      end,
      popFrame = function()
        local f = table.remove(env.inbound, 1)
        if not f then return nil end
        return {
          physId = function() return f.phys end, primId = function() return f.prim end,
          appId = function() return f.appId end, value = function() return f.value end,
        }
      end,
    }
  end }

  _G.crsf = { getSensor = function()
    return {
      pushFrame = function(_, frameType, data)
        if env.refuse > 0 then env.refuse = env.refuse - 1; return false end
        env.lastCrsfType = frameType
        local f = { 0xC8, #data + 2, frameType }
        for i = 1, #data do f[#f + 1] = data[i] end
        f[#f + 1] = crc8(f, 3, #f)
        env.downlink[#env.downlink + 1] = f
        return true
      end,
      popFrame = function(_, typeFilter)
        assert(typeFilter == 0x7B)
        local f = table.remove(env.inbound, 1)
        if not f then return nil end
        return f.type, f.data
      end,
    }
  end }

  -- One bus cycle: the receiver forwards any request, then gives the
  -- controller one slot to answer in.
  if kind == "sport" then
    env.tick = function()
      local bytes = env.downlink
      env.downlink = {}
      bytes[#bytes + 1] = 0x7E; bytes[#bytes + 1] = 0x1B -- poll the controller
      local r = exchange("S", bytes)
      if #r == 0 then return end
      if env.dropNext then env.dropNext = false; return end
      local d, i = {}, 1
      while i <= #r do
        if r[i] == 0x7D then d[#d + 1] = r[i + 1] ~ 0x20; i = i + 2 else d[#d + 1] = r[i]; i = i + 1 end
      end
      assert(#d == 8, "S.Port reply must be 8 bytes")
      assert(d[8] == sportChecksum(d, 7), "S.Port checksum")
      env.inbound[#env.inbound + 1] = { phys = 0x1B, prim = d[1],
        appId = d[2] | (d[3] << 8), value = d[4] | (d[5] << 8) | (d[6] << 16) | (d[7] << 24) }
    end
  else
    env.tick = function()
      local f = table.remove(env.downlink, 1) or {}
      local r = exchange("C", f)
      if #r == 0 then return end
      if env.dropNext then env.dropNext = false; return end
      assert(r[1] == 0xC8 and r[2] == #r - 2, "CRSF length")
      assert(r[#r] == crc8(r, 3, #r - 1), "CRSF CRC")
      local data = {}
      for i = 4, #r - 1 do data[#data + 1] = r[i] end -- destination, origin, chunk
      env.inbound[#env.inbound + 1] = { type = r[3], data = data }
    end
  end
end

---------------------------------------------------------------- tests
local function run(link, ticks)
  for _ = 1, ticks or 600 do
    env.tick()
    link:wakeup()
    clock = clock + 0.02
    if not link:busy() then return end
  end
end

local pass, fail = 0, 0
local function check(name, ok)
  if ok then pass = pass + 1 else fail = fail + 1; print("FAIL " .. name) end
end

local function bytes(s)
  local t = {}
  for i = 1, #s do t[i] = s:byte(i) end
  return t
end

for _, kind in ipairs({ "sport", "crsf" }) do
  startDriver()
  install(kind)
  local msp = dofile(MSP_PATH)
  local link = msp.open()
  check(kind .. ": detect", link ~= nil)

  local api
  link:request(1, nil, function(d) api = d end)
  run(link)
  check(kind .. ": MSP_API_VERSION", api and #api == 3 and api[2] == 1 and api[3] == 0)

  local name
  link:request(10, nil, function(d) name = string.char(table.unpack(d)) end)
  run(link)
  check(kind .. ": MSP_NAME", name == "My model")

  -- 0x7E and 0x7D in the payload exercise S.Port byte stuffing
  local saved
  link:request(11, bytes("Renamed \x7E\x7D"), nil, nil, true)
  link:request(250, nil, function() saved = true end, nil, true)
  if kind == "crsf" then run(link, 1); check("crsf: writes use 0x7C", env.lastCrsfType == 0x7C) end
  run(link)
  link:request(10, nil, function(d) name = string.char(table.unpack(d)) end)
  run(link)
  check(kind .. ": MSP_SET_NAME + MSP_EEPROM_WRITE", saved and name == "Renamed \x7E\x7D")

  local long
  link:request(77, nil, function(d) long = d end)
  run(link)
  local ok = long and #long == 100
  for i = 1, 100 do ok = ok and long[i] == i end
  check(kind .. ": 100-byte reply", ok)

  local reason
  link:request(99, nil, function() reason = "reply" end, function(r) reason = r end)
  run(link)
  check(kind .. ": unknown command gives an error", reason == "error")

  env.refuse = 3
  api = nil
  link:request(1, nil, function(d) api = d end)
  run(link)
  check(kind .. ": refused pushFrame is retried", api and #api == 3)

  -- lose one chunk in the middle of a long reply: the radio resends
  long = nil
  link:request(77, nil, function(d) long = d end)
  for t = 1, 600 do
    if t == 4 then env.dropNext = true end
    env.tick(); link:wakeup(); clock = clock + 0.02
    if not link:busy() then break end
  end
  check(kind .. ": recovers from a lost reply chunk", long and #long == 100 and long[100] == 100)
  stopDriver()
end

print(string.format("%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
