# MSP link tool

A System tool that talks to a flight controller over telemetry. It reads the controller's MSP API version and craft name, and saves a new craft name. The work is in `msp.lua`, a small MSP client that any widget, tool or task can load. The [Talking to a flight controller](../guides/flight-controller.md) guide explains the protocol and shows the controller side in C.

![The MSP link tool open in the simulator, waiting for telemetry](../assets/cookbook-msplink.png){ loading=lazy width=480 }

## What it demonstrates

- **One client for S.Port, F.Port, CRSF and ELRS.** The transport is chosen from the model's enabled RF module once telemetry is up.
- **Non-blocking requests.** `link:wakeup()` sends at most one chunk and reads a few frames per call. Replies arrive through callbacks.
- **Timeouts and resends**, with a request kept alive while the chunks of a long reply keep arriving.
- **Writes and saving**: `MSP_SET_NAME`, then `MSP_EEPROM_WRITE`.
- **Gated UI updates.** The status field changes only when its text does.

## The scripts

=== "main.lua"

    ```lua title="scripts/msplink/main.lua" linenums="1"
    --8<-- "examples/cookbook/msplink/main.lua"
    ```

=== "msp.lua"

    ```lua title="scripts/msplink/msp.lua" linenums="1"
    --8<-- "examples/cookbook/msplink/msp.lua"
    ```

The folder also holds `icon.png`, the tool's icon.

## Use it

Copy `msplink/` into the radio's `scripts/` folder and restart. **MSP link** appears on the System menu. With the model's receiver bound and the flight controller powered, open the tool: it reads the API version and the name as soon as telemetry is active. Change the name and press **Save** while disarmed.

The commands it uses (1, 10, 11 and 250) exist in most firmware that speaks MSP. For anything else, look up the command numbers and payload layouts in your firmware's MSP protocol header.

!!! info "Tested"
    The tool was opened in the Ethos 26.2 simulator (X20S). With no controller to answer, it shows *Waiting for telemetry*. Both transports were then driven from a test tool through a full request, resend and timeout cycle with no Lua errors. The protocol was tested against the C controller code in [`examples/controller/test/`](https://github.com/FrSkyRC/ethos-lua-doc/tree/main/examples/controller/test), over S.Port and CRSF.

## Variations

- **Poll a value.** Request a status command every second or two from a task, and publish the result into a DIY sensor so other widgets and logs can use it.
- **Read a whole page of settings** with one command, decode the reply with `msp.u8`/`msp.u16`/`msp.s16`/`msp.u32`, edit the values in a form, and send them back with the matching set command.
- **Share one link.** Load `msp.lua` once in a task and expose the link to your widgets, so they don't keep requests of their own in flight at the same time.

## API used

[`sport.getSensor`](../api/sport/getSensor.md) · [`crsf.getSensor`](../api/crsf/getSensor.md) · [`LuaSPortSensor:pushFrame`](../api/objects/LuaSPortSensor/pushFrame.md) · [`CrsfSensor:popFrame`](../api/objects/CrsfSensor/popFrame.md) · [`model.getModule`](../api/model/getModule.md) · [`system.registerSystemTool`](../api/system/registerSystemTool.md) · [`form.addStaticText`](../api/form/addStaticText.md) · [`form.addTextField`](../api/form/addTextField.md)
