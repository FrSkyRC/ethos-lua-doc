# Talking to a flight controller

A Lua script can exchange data with the flight controller, or any other controller on the receiver's telemetry line (an ESC, a gimbal, a lighting controller). This page covers both sides: the Lua script on the radio and the C code in the controller.

There are two ways to do it:

| | Streamed telemetry | Request / response (MSP) |
| --- | --- | --- |
| Direction | Controller → radio | Both ways |
| Who starts | The controller, all the time | The Lua script, when it needs something |
| Lua API | [`system.getSource()`](../api/system/getSource.md), [`Source:value()`](../api/objects/Source/value.md) | [`sport.getSensor()`](../api/sport/getSensor.md) / [`crsf.getSensor()`](../api/crsf/getSensor.md), `pushFrame`, `popFrame` |
| Use it for | Values that change while flying: voltage, current, RPM, flight mode | Reading and writing settings, commands, anything bigger than one number |

Most projects use both: telemetry for the live values, MSP to read and change the configuration.

## The path

Everything travels over the radio link's telemetry. The RF module and the receiver only relay it, so the Lua script and the controller share the link with all the other telemetry:

```mermaid
flowchart LR
  L[Lua script] <-- "pushFrame / popFrame" --> E[Ethos]
  E <--> M[RF module]
  M <-. "radio link" .-> R[Receiver]
  R <-- "S.Port / F.Port / CRSF" --> C[Controller]
```

Two consequences shape all the code on this page:

- **It is slow.** On S.Port the controller sends 6 bytes each time the receiver polls it. On CRSF a reply frame carries up to 58 bytes, but frames go out only as fast as the telemetry rate allows. Plan for tens of bytes per request and a few requests per second, not kilobytes.
- **Frames get lost.** Every request needs a timeout and a resend, and the controller must cope with half-received requests.

## Streamed telemetry: controller to radio

The controller sends its values as telemetry sensors. Ethos discovers them like any other sensor, and Lua reads them with [`system.getSource()`](../api/system/getSource.md). The [Sources & telemetry](telemetry.md) guide covers the Lua side.

**S.Port.** The controller answers polls of its own physical ID with data frames: PRIM `0x10`, a 16-bit App-ID and a 32-bit value. Use a standard App-ID when one fits, so the radio shows the right name and unit. Otherwise use the DIY ranges `0x5100`–`0x51FF` and `0x5200`–`0x52FF`, and read them by App-ID:

```lua
local rpm = system.getSource({ category = CATEGORY_TELEMETRY_SENSOR, appId = 0x5100 })
```

The controller code below answers polls on physical ID `0x1B`. It marks the place where a data frame goes when no MSP reply is pending.

**CRSF.** Standard CRSF frames (battery, GPS, attitude, flight mode) become sensors automatically. For data in frames of your own, [`CrsfSensor:popFrame()`](../api/objects/CrsfSensor/popFrame.md) hands the raw frame to Lua: decode it and publish the value into a sensor your script creates with [`model.createSensor()`](../api/model/createSensor.md) (see [Writing values](telemetry.md#writing-values-lua-created-sensors)).

## Request / response with MSP

For anything else, the radio sends a request and the controller answers it. The protocol here is **MSP** (MultiWii Serial Protocol): a command number, a payload of bytes, and a reply with the same command number. Many flight controllers already speak it over telemetry. A custom controller can use the same framing, and the Lua code on this page then works with it unchanged.

### Commands

An MSP command is a 16-bit number, and each controller defines its own list. A few have kept their numbers across most firmware that uses MSP:

| Command | Number | Request | Reply |
| --- | --- | --- | --- |
| `MSP_API_VERSION` | 1 | none | protocol version, API major, API minor (one byte each) |
| `MSP_NAME` | 10 | none | the craft name, one byte per character, no terminator |
| `MSP_SET_NAME` | 11 | the new name | empty |
| `MSP_EEPROM_WRITE` | 250 | none | empty, once the settings are saved to flash |

Numbers in a payload are little-endian. A write command changes the setting in RAM only; `MSP_EEPROM_WRITE` then saves all settings to flash. Most firmware refuses to save while armed.

### Chunks

A telemetry frame is far smaller than most MSP messages, so each message is cut into **chunks**, one per telemetry frame. Every chunk starts with a status byte:

| Bits | Meaning |
| --- | --- |
| 0–3 | Sequence number. It goes up by one per chunk (wrapping at 16), so the receiving side can see a lost chunk |
| 4 | Start: set on the first chunk of a message |
| 5–6 | MSP version of the header that follows: `1` or `2` |
| 7 | Error, in replies: the controller couldn't run the command |

The first chunk then carries the MSP header, and the payload follows, over as many chunks as it needs. The last chunk is padded with zeros; the receiver knows the size from the header. There is no MSP checksum: the telemetry frame has its own.

| Version | Header after the status byte |
| --- | --- |
| 2 (used on this page) | flags (`0`), command (16 bit), payload size (16 bit) |
| 1 | payload size (8 bit), command (8 bit). A size of `0xFF` is followed by the real size in 16 bits |

The controller answers in the version of the request. Over S.Port a version 2 start chunk holds the header and no payload, and each following chunk holds 5 payload bytes. So a reply of *N* bytes takes 1 + ⌈*N* / 5⌉ polls.

### Over S.Port and F.Port

The radio sends request chunks as S.Port frames to physical ID `0x0D`, and the controller sends reply chunks when the receiver polls it on physical ID `0x1B`. The 6 chunk bytes travel in the App-ID (2 bytes) and value (4 bytes) fields:

| | Physical ID | PRIM | App-ID | Value |
| --- | --- | --- | --- | --- |
| Request (radio → controller) | `0x0D` | `0x30` | chunk bytes 1–2 | chunk bytes 3–6 |
| Reply (controller → radio) | `0x1B` | `0x32` | chunk bytes 1–2 | chunk bytes 3–6 |

PRIM `0x30` and `0x32` are the configuration read and response frame types of the S.Port protocol. Over F.Port, replies reach the radio with physical ID `0x00` instead of `0x1B`, and a controller should accept requests with PRIM `0x31` as well as `0x30`.

On the bus, a poll of `0x1B` is the receiver sending `0x7E 0x1B` and going quiet. The controller then has its slot (a few milliseconds) to send one frame: `0x32`, the 6 chunk bytes and the checksum, byte-stuffed like every S.Port frame.

### Over CRSF and ELRS

CRSF has frame types for MSP. They use the extended header, which carries a destination and an origin address:

| Frame | Type | Destination | Origin | Then |
| --- | --- | --- | --- | --- |
| Read request (radio → controller) | `0x7A` | `0xC8` (flight controller) | `0xEA` (radio) | one chunk, 8 bytes |
| Write request (radio → controller) | `0x7C` | `0xC8` | `0xEA` | one chunk, 8 bytes |
| Reply (controller → radio) | `0x7B` | `0xEA` | `0xC8` | one chunk, up to 58 bytes |

In Lua, `pushFrame(type, data)` takes the frame type and the bytes after it, from the destination address on; Ethos adds the sync byte, the length and the CRC. `popFrame(0x7B)` returns the type and the same part of a reply frame. Send commands that change settings as `0x7C`, everything else as `0x7A`.

## The radio side (Lua)

The complete client is in the [MSP link recipe](../cookbook/msp-link.md): one file, `msp.lua`, that any widget, tool or task can load. It has three parts.

**Transports.** One per link type. Each sends one chunk and hands back the chunks it receives:

=== "S.Port / F.Port"

    ```lua
    --8<-- "examples/cookbook/msplink/msp.lua:sport"
    ```

=== "CRSF / ELRS"

    ```lua
    --8<-- "examples/cookbook/msplink/msp.lua:crsf"
    ```

**Choosing the transport.** The model's enabled RF module decides it. An internal module is S.Port; an external one is CRSF when a CRSF link statistics sensor exists, and S.Port otherwise. That sensor exists only once the link is up, so pick the transport after telemetry is active:

```lua
--8<-- "examples/cookbook/msplink/msp.lua:detect"
```

**The link.** It queues requests and keeps one in flight. On each wakeup it sends the next chunk, reads replies, puts chunks back together, and resends a request that got no answer. Using it takes a few lines:

```lua
local msp = assert(loadfile("SCRIPTS:/myscript/msp.lua"))()
local link

local function wakeup()
  if not link then
    link = msp.open()            -- nil until an RF module is enabled
    if not link then return end
    link:request(1, nil,         -- MSP_API_VERSION, no payload
      function(data) print("API", data[2] .. "." .. data[3]) end,
      function(reason) print("failed:", reason) end)   -- "timeout" or "error"
  end
  link:wakeup()                  -- does at most one send and a few reads
end
```

Writes take a payload table and `true` as the last argument:

```lua
link:request(11, { string.byte("Heli 1", 1, -1) }, nil, onError, true)   -- MSP_SET_NAME
link:request(250, nil, onSaved, onError, true)                          -- MSP_EEPROM_WRITE
```

## The controller side (C)

The controller needs the mirror image: reassemble request chunks, run the command, and send the reply in chunks. The code below is plain C99 with no allocation and no hardware access, split the same way as the Lua side: a transport-agnostic core, and glue for each link.

=== "msp_tlm.h"

    ```c
    --8<-- "examples/controller/msp_tlm.h"
    ```

=== "msp_tlm.c"

    ```c
    --8<-- "examples/controller/msp_tlm.c"
    ```

=== "sport_msp.c"

    ```c
    --8<-- "examples/controller/sport_msp.c"
    ```

=== "crsf_msp.c"

    ```c
    --8<-- "examples/controller/crsf_msp.c"
    ```

=== "example_commands.c"

    ```c
    --8<-- "examples/controller/example_commands.c"
    ```

The headers `sport_msp.h` and `crsf_msp.h` are in [`examples/controller/`](https://github.com/FrSkyRC/ethos-lua-doc/tree/main/examples/controller) with the rest.

Wiring it into a firmware:

```c
static msp_tlm_t msp;
static sport_msp_t sport;

void telemetry_init(void)
{
    msp_tlm_init(&msp, example_msp_handler);
    sport_msp_init(&sport, &msp, uart_write);   /* your half-duplex UART send */
}

void uart_rx_byte(uint8_t b)                    /* from the UART receive interrupt or DMA */
{
    sport_msp_byte(&sport, b);
}
```

For CRSF, pass each CRC-checked frame from your CRSF parser to `crsf_msp_frame()`, and call `crsf_msp_poll()` when your telemetry schedule has a slot, usually right after a channels frame. When it returns 0, send your other telemetry in that slot.

Points to get right in the controller:

- **Answer polls at once.** The receiver listens only for the rest of its slot. Feed `sport_msp_byte()` from the receive interrupt or a fast loop, not from a 100 Hz task.
- **Run the handler outside the interrupt** if commands take time (writing flash does). Set a flag when a request completes, and run the command from the main loop. Until the reply is ready, answer polls with sensor data or nothing. The radio waits.
- **Reply in the request's version.** This code speaks version 2 only, and answers anything else with an error.
- **Give replies priority over sensor data.** A reply that comes slowly hits the radio's timeout. Some firmware sends no sensor data at all for a short time after an MSP reply.

## Rules that keep the link healthy

Both sides of the code above already follow these rules:

- **One request in flight.** Chunks of two messages can't be told apart. Queue the rest.
- **Match the reply to the request** by command number, and drop anything else. A reply can arrive late, after its request timed out.
- **Resends can be answered twice.** If the first answer was only slow, the controller answers both copies, and the late one can arrive while the next request with the same command is in flight. Make writes safe to repeat (send the value, not an increment), or wait one timeout before sending the same command again.
- **Keep a refused chunk.** `pushFrame` returns `false` when Ethos's outgoing queue is full. Send the same chunk again next time. If you drop it, the controller never sees the request and you lose a whole timeout.
- **Bound every loop in `wakeup`.** Read a few frames per call, not "until empty": on a busy link the queue may not empty. From Ethos 26.2, [`system.getInstructionsUsage()`](../api/system/getInstructionsUsage.md) tells you how much of the wakeup's budget is used.
- **Reuse buffers** for chunks and frames. Only a finished reply needs a new table, because the callback may keep it.
- **Stay off the link while flying** unless you need to be on it. Every MSP reply chunk takes the place of a sensor value, so sensors update less often. If the telemetry-lost alarm fires, clear the queue: the controller can't answer.
- **Treat timeouts as normal.** The pilot may have walked out of range or unplugged the battery.

## Testing

The Ethos simulator has no controller to answer, but it shows whether your script loads and drives the `sport`/`crsf` objects without errors (see [AI agents & ethos-tools](../tools/ai-agents.md)). To test the protocol itself, [`examples/controller/test/`](https://github.com/FrSkyRC/ethos-lua-doc/tree/main/examples/controller/test) runs `msp.lua` against the C code on a PC. It encodes every frame byte for byte as on the wire: stuffing and checksums for S.Port, CRC for CRSF. It also loses chunks on purpose and refuses `pushFrame` calls:

```bash
cd examples/controller/test
cc -std=c99 -Wall -Wextra -o driver driver.c ../msp_tlm.c ../sport_msp.c ../crsf_msp.c ../example_commands.c
lua5.4 interop.lua ./driver ../../cookbook/msplink/msp.lua
```

It needs Lua 5.4 and a system with `mkfifo` (Linux, macOS or WSL).

## API used

[`sport.getSensor`](../api/sport/getSensor.md) · [`LuaSPortSensor:pushFrame`](../api/objects/LuaSPortSensor/pushFrame.md) · [`LuaSPortSensor:popFrame`](../api/objects/LuaSPortSensor/popFrame.md) · [`LuaSPortFrame`](../api/objects/LuaSPortFrame/index.md) · [`crsf.getSensor`](../api/crsf/getSensor.md) · [`CrsfSensor:pushFrame`](../api/objects/CrsfSensor/pushFrame.md) · [`CrsfSensor:popFrame`](../api/objects/CrsfSensor/popFrame.md) · [`model.getModule`](../api/model/getModule.md) · [`system.getSource`](../api/system/getSource.md)
