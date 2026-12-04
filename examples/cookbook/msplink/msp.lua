-- msp.lua: MSP requests to a flight controller over Ethos telemetry.
-- https://frskyrc.github.io/ethos-lua-doc/guides/flight-controller/
--
-- Works over S.Port / F.Port (sport.getSensor) and CRSF / ELRS (crsf.getSensor).
-- One request is in flight at a time. Call link:wakeup() from your script's
-- wakeup handler; replies arrive through the callbacks given to link:request().

local msp = {}

local VERSION = 2                 -- MSPv2 framing, in bits 5-6 of the status byte
local START = 0x10                -- status bit 4: first chunk of a message
local ERROR = 0x80                -- status bit 7: the FC reports an error
local TIMEOUT = 1.0               -- seconds without progress before a resend
local MAX_TRIES = 3
local MAX_FRAMES_PER_WAKEUP = 8   -- bound on frames read in one wakeup

---------------------------------------------------------------- transports
-- A transport sends one chunk (status byte + data) and hands back received
-- chunks. receive() returns nil when nothing is queued, false for a frame
-- that is not an MSP reply, or the chunk table and its length.

-- --8<-- [start:sport]
local function sportTransport(moduleIndex)
  local REQUEST_PHYS = 0x0D       -- the radio writes MSP requests to this physical ID
  local REPLY_PHYS_SPORT = 0x1B   -- the FC answers when the receiver polls 0x1B
  local REPLY_PHYS_FPORT = 0x00   -- over F.Port, replies arrive with physical ID 0
  local REQUEST_PRIM, REPLY_PRIM = 0x30, 0x32

  local sensor = sport.getSensor({ module = moduleIndex, primId = REPLY_PRIM })
  if not sensor then return nil end

  local out = { physId = REQUEST_PHYS, primId = REQUEST_PRIM, appId = 0, value = 0 }
  local rx = {}

  return {
    name = "S.Port",
    chunkOut = 6, -- status + 5 bytes: D1-D2 (App-ID) and D3-D6 (value)
    send = function(c)
      out.appId = c[1] | (c[2] << 8)
      out.value = c[3] | (c[4] << 8) | (c[5] << 16) | (c[6] << 24)
      return sensor:pushFrame(out)
    end,
    receive = function()
      local f = sensor:popFrame()
      if not f then return nil end
      local phys = f:physId()
      if f:primId() ~= REPLY_PRIM or (phys ~= REPLY_PHYS_SPORT and phys ~= REPLY_PHYS_FPORT) then
        return false
      end
      local id, v = f:appId(), f:value()
      rx[1], rx[2] = id & 0xFF, (id >> 8) & 0xFF
      rx[3], rx[4], rx[5], rx[6] = v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF
      return rx, 6
    end,
  }
end

-- --8<-- [end:sport]

-- --8<-- [start:crsf]
local function crsfTransport()
  local ADDR_FC, ADDR_RADIO = 0xC8, 0xEA
  local MSP_REQ, MSP_RESP, MSP_WRITE = 0x7A, 0x7B, 0x7C

  local sensor = crsf.getSensor()
  if not sensor then return nil end

  local out, rx = {}, {}

  return {
    name = "CRSF",
    chunkOut = 8, -- status + 7 bytes per request frame
    send = function(c, isWrite)
      out[1], out[2] = ADDR_FC, ADDR_RADIO   -- extended header: destination, origin
      for i = 1, #c do out[i + 2] = c[i] end
      return sensor:pushFrame(isWrite and MSP_WRITE or MSP_REQ, out)
    end,
    receive = function()
      local command, data = sensor:popFrame(MSP_RESP)
      if not command then return nil end
      if data[1] ~= ADDR_RADIO or data[2] ~= ADDR_FC then return false end
      local n = #data - 2
      for i = 1, n do rx[i] = data[i + 2] end
      return rx, n
    end,
  }
end

-- --8<-- [end:crsf]

msp.sportTransport = sportTransport
msp.crsfTransport = crsfTransport

-- --8<-- [start:detect]
-- Picks the transport from the model's enabled RF module. Call it once
-- telemetry is up: the CRSF link statistics source used here only exists
-- after the link has been discovered.
function msp.detect()
  local internal, external = model.getModule(0), model.getModule(1)
  if internal and internal:enable() then return sportTransport(0) end
  if external and external:enable() then
    if system.getSource({ crsfId = 0x14, subIdStart = 0, subIdEnd = 1 }) then
      return crsfTransport()
    end
    return sportTransport(1)
  end
  return nil
end
-- --8<-- [end:detect]

---------------------------------------------------------------- the link
local Link = {}
Link.__index = Link

function msp.open(transport)
  transport = transport or msp.detect()
  if not transport then return nil end
  return setmetatable({ t = transport, queue = {}, chunk = {}, seq = 0 }, Link)
end

function Link:name() return self.t.name end

function Link:busy() return self.cur ~= nil or #self.queue > 0 end

-- Queue a request. payload is a table of bytes (nil for none). onReply(data)
-- gets the reply bytes, onError(reason) gets "error" or "timeout". isWrite
-- marks commands that change settings (CRSF sends them as frame type 0x7C).
function Link:request(cmd, payload, onReply, onError, isWrite)
  self.queue[#self.queue + 1] = {
    cmd = cmd, payload = payload or {}, onReply = onReply, onError = onError,
    isWrite = isWrite, tries = 0,
  }
end

-- Forget everything queued or in flight, without calling any callback.
function Link:clear()
  for i = #self.queue, 1, -1 do self.queue[i] = nil end
  self.cur, self.rx = nil, nil
end

-- (Re)start the request in flight: MSPv2 body = flags, cmd (16 bit), size (16 bit), payload.
local function begin(self, r)
  local p = r.payload
  local body = { 0, r.cmd & 0xFF, (r.cmd >> 8) & 0xFF, #p & 0xFF, (#p >> 8) & 0xFF }
  for i = 1, #p do body[i + 5] = p[i] & 0xFF end
  r.body, r.pos = body, 1
  r.tries = r.tries + 1
  r.lastProgress = os.clock()
  self.rx = nil -- a half-received reply belongs to the previous attempt
end

-- Send the next chunk of the request. One per wakeup: S.Port carries one
-- downlink frame per poll cycle anyway.
local function sendChunk(self, r)
  local c, n = self.chunk, self.t.chunkOut
  c[1] = (self.seq & 0x0F) | (VERSION << 5) | (r.pos == 1 and START or 0)
  for i = 2, n do c[i] = r.body[r.pos + i - 2] or 0 end -- pad the last chunk with zeros
  if self.t.send(c, r.isWrite) == false then return end -- Ethos queue full: same chunk next time
  self.seq = (self.seq + 1) & 0x0F
  r.pos = r.pos + n - 1
end

-- Feed one received chunk into the reply. Returns true when it is complete.
local function onChunk(self, r, c, n)
  local status = c[1]
  local seq = status & 0x0F
  local i

  if status & START ~= 0 then
    if n < 6 or (status >> 5) & 0x03 ~= VERSION then return false end
    local cmd = c[3] | (c[4] << 8)                 -- c[2] is the MSPv2 flags byte
    if cmd ~= r.cmd then self.rx = nil; return false end -- a late answer to something else
    self.rx = { size = c[5] | (c[6] << 8), err = status & ERROR ~= 0, seq = seq, data = {} }
    i = 7
  else
    local rx = self.rx
    if not rx or seq ~= ((rx.seq + 1) & 0x0F) then self.rx = nil; return false end -- chunk lost
    rx.seq = seq
    i = 2
  end

  r.lastProgress = os.clock() -- a long reply keeps its request alive while chunks arrive
  local rx = self.rx
  local data = rx.data
  while i <= n and #data < rx.size do
    data[#data + 1] = c[i]
    i = i + 1
  end
  return #data >= rx.size
end

local function finish(self, r, reason)
  local rx = self.rx
  self.cur, self.rx = nil, nil
  if reason then
    if r.onError then r.onError(reason) end
  elseif rx.err then
    if r.onError then r.onError("error") end
  elseif r.onReply then
    r.onReply(rx.data)
  end
end

function Link:wakeup()
  local r = self.cur
  if not r then
    if #self.queue == 0 then return end
    r = table.remove(self.queue, 1)
    self.cur = r
    begin(self, r)
  end

  if r.pos <= #r.body then sendChunk(self, r) end

  for _ = 1, MAX_FRAMES_PER_WAKEUP do
    local c, n = self.t.receive()
    if c == nil then break end
    if c and onChunk(self, r, c, n) then
      finish(self, r)
      return
    end
  end

  if os.clock() - r.lastProgress > TIMEOUT then
    if r.tries >= MAX_TRIES then
      finish(self, r, "timeout")
    else
      begin(self, r)
    end
  end
end

---------------------------------------------------------------- reading replies
-- MSP is little-endian. i is the 1-based index of the first byte.
function msp.u8(d, i) return d[i] end
function msp.u16(d, i) return d[i] | (d[i + 1] << 8) end
function msp.u32(d, i) return d[i] | (d[i + 1] << 8) | (d[i + 2] << 16) | (d[i + 3] << 24) end
function msp.s16(d, i)
  local v = msp.u16(d, i)
  return v >= 0x8000 and v - 0x10000 or v
end

return msp
