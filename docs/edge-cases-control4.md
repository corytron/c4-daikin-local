# Control4-side edge cases: the Smarter Daikin One Thermostat driver

Status: research, 2026-12-18, issue #11 (and #6 for K1 to K4), read-only. Input to gate G1 ([`design.md`](design.md) §1.1). Rows K7 onward continue §6's K-items. Nothing is built: "Contract" says what the text of `design.md` (and `scaffold-design.md`) implies today.

## How to read this

**Sources** (paraphrased, never quoted). Snap One's references under `~/c4-tools/reference/`:

- **TS** `docs-driverworks-proxyprotocol-tstat/source/includes/`, the thermostat proxy guide (its git head is a commit titled "align with proxy code"). `TS 120/_60-CONNECTION` means `120_thermostat_protocol_notifications/_60-CONNECTION.md`; folders 100 capabilities, 105 conditionals, 110 connection classes, 115 events, 120 notifications, 125 dynamic notifications, 130 commands, 140 variables, 3 what's new.
- **PP** `docs-driverworks-proxyprotocol/source/includes/`, the older combined guide (thermostat folders 94 to 102).
- **API** `docs-driverworks-api/source/includes/`, **FUND** `docs-driverworks-fundamentals/source/includes/`, **XML** `docs-driverworks-xml/source/includes/`, cited the same way.

Sibling findings measured on this owner's controller (OS 3.4.3, Composer Pro 3.4.2): **MF** `~/projects/c4-modernforms-driver/docs/edge-cases-control4.md` (fact F*n* or row), **DN** `~/projects/c4-denon-driver/docs/edge-cases-control4.md`, **HUEM** `~/projects/c4-hue-driver/docs/motion-control4-research.md`, **HUEL** `~/projects/c4-hue-driver/docs/driver-locals-design.md`. **assumed** = no source; to be checked.

**Marks:** **A** automatic, **O** offered (a property, action or event the dealer acts on), **F** forbidden without a click. **Sim** = a scenario family or mutation of [`comfortsim-model.md`](comfortsim-model.md); **Cn** = a check on the real controller (§"Controller checks").

## K1 to K4 settled from the documentation

**K1 Proxy and capabilities.** The reference tree now holds the thermostat proxy guide (TS); design §6's "no thermostat proxy document yet" is out of date. The proxy's binding class is `THERMOSTAT` on a proxy binding in 5000 to 5999, 5001 in every example (XML `50_connections_xml/_15-id.md`, `_30-type.md`). The proxy's own name is never written out in TS; it is `thermostatV2` by two indirect sources: FUND `9_commands/_1-COMMANDS.md` lists `thermostatV2.c4i` as a selectable device type, and Snap One's Temperature Display driver is a `thermostatV2` device (HUEM §3.1, "Consumers", verified from that driver's files). FUND `8_proxies_and_proxy_types/_2-MODIFYINGTHEDEFAULTNAMINGOFPROXIES.md` shows `~thermostat`, which no other source supports. Every capability design §6 names exists in TS 100. **Answer:** `thermostatV2` on 5001, class `THERMOSTAT`; confirm with **C1**.

**K2 Presets, fields, schedule, sensor selection.** `can_preset` turns presets on; `preset_fields` is a template of driver-defined fields shown when a preset is created or edited; `can_preset_schedule` lets Navigators schedule presets; all three are dynamic (TS 100; TS 125/_70-CAN_PRESET, _80-CAN_PRESET_SCHEDULE; TS 120/_260-PRESET_FIELDS_CHANGED). The proxy sends `SET_PRESETS` (every preset with its stored field values) on any add, edit, rename or delete and on connect (TS 130/_187-SET_PRESETS), and `SET_EVENTS` (the whole event list, day, hour, minute, preset) on any event change, on renaming or deleting a preset that has events, and on connect (TS 130/_176-SET_EVENTS). Preset scheduling and the legacy schedule exclude each other (TS 100, `scheduling`, `schedule_default`). **Can a preset field carry a sensor selection? Yes, as one choice from a list the driver defines.** Documented field types are `number` and `list` (TS 120/_260), and the older guide's own example of a custom preset field is a list labelled "Temperature Sensor" choosing primary and secondary sensors (PP `99_thermostat_protocol_notifications/_13-CUSTOMFIELDSCHANGED.md`). A multi-select field is not documented. How Navigator and Composer Pro 3.4.2 render such a field: **C6**.

**K3 Who executes scheduled preset events.** The proxy's preset scheduler (Director) decides when; at that moment it sends `SET_EVENT` with the preset name to the driver, which the proxy does not handle: the driver applies the preset and answers `PRESET_CHANGED` (TS 130/_173-SET_EVENT; PP `101_thermostat_proxy_unhandeled_commands/_15-UNHANDLEDCOMMANDS.md`). `SET_EVENTS` exists for drivers that push the schedule into hardware; this driver only keeps it. The proxy also re-sends the current event when the driver connects (TS 130/_173; TS 120/_60-CONNECTION): see K20. **Answer:** the Director times it, the driver executes it.

**K4 The remaining capabilities.** `has_connection_status`: static; the `CONNECTION` notification sets `IS_CONNECTED`, sends value-unavailable or last-known to the proxy's output bindings, and on true re-sends presets and preset events and forces the current event out (TS 100; TS 120/_60). Offline Navigators show a dash for the temperature and no controls (PP `99_thermostat_protocol_notifications/_9-CONNECTION.md`). `has_humidity`: dynamic; adds or removes output binding 3 (TS 100; TS 110/_1). Setpoint limits: static `setpoint_*_min/max_c/_f` doubles, changed at run time by `DYNAMIC_CAPABILITIES_CHANGED`, whose limit parameters are **integers** while resolutions are doubles (TS 120/_90). `ALLOWED_HVAC_MODES_CHANGED` sets the mode list and may set `CAN_HEAT`, `CAN_COOL`, `CAN_AUTO` (TS 120/_40). `has_extras`: dynamic; the extras XML schema is not in either guide (TS 125/_180; PP 99/_23). `has_remote_sensor`: static, with `SET_REMOTE_SENSOR` and `REMOTE_SENSOR_CHANGED` (TS 100; TS 130/_188; TS 120/_265). Nothing in K4 is marked 4.3.0; TS's what's-new pages say OS 3.0 to 3.4.2 changed nothing and have no 4.0 to 4.2 pages (TS 3/). Whether every unflagged behaviour holds on 3.4.3: **C7**.

## 1. The driver's life in a project

**K7 Proxy-less skeleton, proxy added later.** **F** · no sim.
Ev: proxies are created only when a device is added; adding a `<proxy>` in an update needs a new driver file (FUND `14_updating_released_drivers/_2-DRIVERUPDATECONSIDERATIONS.md`; MF F1). Contract: scaffold §5 ships no proxy, G2 adds it: **wrong** if the skeleton is ever added to the house project. Risk: the device must be deleted and re-added, losing programming. Do: never add the skeleton under the release file name to the house; the first house install declares `thermostatV2` on 5001, every static capability (K8) and the sensor bindings (K42). Proxy-less builds only in a throwaway file name (MF D27).

**K8 A `<capabilities>` change.** **A** · C2.
Ev: a capability change needs the owner's controller reboot; "Restart Director" does not load it (MF F26, D27; DN K8). Static here: `has_connection_status`, `has_remote_sensor`, `hvac_states`, `fan_states`, `scheduling`, `can_change_scale`'s XML value, the initial limit and resolution values (TS 100). Dynamic: presets, preset scheduling, preset fields, humidity, extras, limits, resolutions, deadbands, mode lists (TS 120/_90). Contract: silent. Do: freeze the static set at first install; turn presets on at G4 by `CAN_PRESET`/`CAN_PRESET_SCHEDULE` at run time, so no reboot. C2: a dynamic `CAN_PRESET` turned on at run time shows preset screens on 3.4.3.

**K9 What the proxy holds after a restart.** **A** · C3.
Ev: the proxy sends `QUERY_SETTINGS` each time it has loaded the driver's capabilities (TS 130/_147); whether dynamic capabilities survive a Director restart is undocumented; `FORCE_INFO` re-sends held values to the UI (TS 120/_135); before any dynamic limits arrive the defaults are 0 to 100 (TS 120/_90). Contract: silent. Do: on `QUERY_SETTINGS` and in late init, send every dynamic capability, then state; all sends idempotent.

**K10 Driver added.** **A/O** · no sim.
Ev: `DIT_ADDING` (API `22_miscellaneous/_25-OnDriverInit.md`). Contract: §4.4 step 1 takes the thermostat's setpoints as targets at the first poll; no thermostat is picked yet (§3.1). Do: **A** report `CONNECTION` false until the first good poll (Navigator shows a dash); **O** an action "Create Home, Away and Sleep presets" (the proxy ignores a duplicate name, TS 130/_80-PRESET_ADD; that a driver can send `PRESET_ADD` to its own proxy is assumed); never on every start.

**K11 Updated in place.** **A**, **F** for the `jit` change · Sim (restart at any tick, exists).
Ev: `OnDriverDestroyed(DIT_UPDATING)` kills timers, then init with `DIT_UPDATING` (FUND `28_api_specific_info/_3-DRIVERINIANDDESTRUCT.md`); switching PUC Lua and LuaJIT loses properties and state for a while (FUND 14/_2). Contract: §4.4 start restores a pending write; silent on the replayed event (K20) and on the script attribute. Do: an in-flight write is judged by the next poll (write_failed); **F** changing the `jit` attribute after 1.0.

**K12 Driver removed.** **A** best effort, **O** before cut-over · C4; sim the unshift.
Ev: `OnDriverRemovedFromProject` is called on delete (API `22_miscellaneous/_26-OnDriverRemovedFromProject.md`); `OnDriverDestroyed(DIT_LOADED)` cannot tell removal from shutdown (API `22_miscellaneous/_24-OnDriverDestroyed.md`). Contract: silent. Risk: the thermostat keeps setpoints shifted by up to `C` for good. Do: **A** in `OnDriverRemovedFromProject`, if online and not off, one write of the targets' grid points (`applied = 0`); **O** an action "Return the thermostat to my targets" for cut-over and for a dealer who removes a dead controller. C4: does a `C4:url` started there complete?

**K13 Director restart, controller reboot.** **A** · Sim (exists).
Ev: all `OnDriverInit`, then all `OnDriverLateInit`; bindings are restored before late init; `OnBindingChanged` for existing bindings at start is undocumented (MF F22, F23, C15). Contract: §4.4 start, I4. Do: late init re-registers watched variables (K44), asks each bound provider with `GetBoundProviderDevice` (API `32_serial_network_device/_4-GetBoundProviderDevice.md`) and `GET_SENSOR_VALUE`, restores the engine, reads before writing.

**K14 Power cut, persisted values behind the thermostat.** **A** · Sim: new world condition "persist lag".
Ev: Director writes persisted data to disk only after a quiet spell; frequent calls can keep it from ever being saved (FUND `24_persisting_driver_data/_1-PERSISTINGDRIVERDATA.md`). Contract: §4.4 step 2 compares the first poll with the persisted `written`; comfortsim §3.4 assumes persisted state "survives exactly": **wrong** after a power cut. Risk: the driver's own last write reads as a manual change: the target moves by an offset step and an override is reported (I7). Do: at start, a mismatch is "origin unknown", not a manual change, when `dev - user` is within `C + R` and on the grid: adopt `written = dev`, `applied = dev - user`, keep the targets, no override; otherwise a manual change. Persist one table, only when a persisted field changes.

**K15 Project restored from a backup.** **A**, **O** · Sim: restore with state hours to weeks old.
Ev: properties and persisted values come back from the backup (MF F25, D10; DN K34; FUND 24/_1). Contract: §4.4 start restores "as it is", I10: silent on age. Risk: old targets, override and pending against a thermostat that moved on; a stale pending write judged lost and re-sent with old values. Do: **A** persist `saved_at`; if older than 6 h at start, drop `pending`, apply K14's rule, and fire "started from old state"; **O** the status names the age and offers "Take targets from the thermostat".

**K16 A second instance on the same thermostat.** **A**, **O** · C12; Sim: two engines on one thermostat.
Ev: `C4:GetDevices` by driver file lists every device of the file, and `GetDeviceVariable` reads another device's variable (MF F20; API `36_variable/_5-GetDeviceVariable.md`). Contract: DF7 says detection needs an undocumented read: **wrong**. Risk: each instance reads the other's writes as manual changes; targets drift, overrides flap. Do: **A** each instance publishes its pinned MAC in a variable; at pin and at late init it lists its siblings and, on a match, stops writing and shows "Same thermostat as device N"; **O** "Take over".

**K17 OS 3.x against 4.x.** **A** · C7.
Ev: 4.3.0 added `PRESET_ID`, `PRESET_RENAME`, `PRESET_EDIT`, hold-until capabilities, `can_fixed_schedule_and_presets`, lock screen (TS 3/_30-WhatwasNewin430); nothing is listed for 3.x; the guide was aligned with current proxy code. Contract: D18 minimum OS 3.3.0. Do: presets by name everywhere, `PRESET_ID` used only when present; declare no 4.3.0 capability; one code path. C7: on 3.4.3, `QUERY_SETTINGS`, `FORCE_INFO` and the replay of K20 behave as TS says.

**K18 The stock cloud driver alongside (D20).** **O** · no sim.
Ev: no API writes or moves programming (MF F19, F21). Contract: D20, G5. Risk: two thermostats in Room A; programming, Home Connect and Siri may follow the stock one. Do: **O** distinct name (Q10); the cut-over checklist lists the stock device's programming and bridge exposure; nothing automatic.

## 2. The proxy: presets, schedule, hold

**K19 Which schedule.** **A** · no sim.
Ev: preset scheduling and the legacy schedule exclude each other; `can_fixed_schedule_and_presets` is 4.3.0 and gives no preset events (TS 100). Contract: D4. Do: `can_preset` and `can_preset_schedule` true at run time, no `schedule_default`, `scheduling` false. The driver keeps the last `SET_EVENTS` list so it knows the event in force (K20, K21).

**K20 The current event replayed on connect.** **A** · C5; Sim: reconnect and restart with a hold in force.
Ev: on `CONNECTION` true the proxy re-sends presets and events and forces the current event out; `SET_EVENT` comes again when the driver connects (TS 120/_60; TS 130/_173). Contract: §4.4 `user_target` from the schedule clears the override; §7 reports offline and online: **wrong** together. Risk: every Wi-Fi drop, restart or update re-applies the scheduled preset and erases a held manual change (D10, I6). Do: persist the last applied occurrence (preset and the event's day, hour, minute, plus the date); on `SET_EVENT`, find the event in force from `SET_EVENTS` and the clock; the same occurrence already applied is a replay: send `PRESET_CHANGED`, change no target. A new occurrence (one missed while Director was down included) is applied. Send `CONNECTION` only on a real transition (K36).

**K21 Hold and the manual override.** **O** (the owner picks the default) · Sim (events against holds).
Ev: hold modes are a list the driver declares and may change at run time; `SET_MODE_HOLD` and `HOLD_MODE_CHANGED`; "Hold Until" needs date handling, its finer capabilities are 4.3.0 (TS 100 `hold_modes`; TS 120/_20, _150; TS 130/_182; TS 3/_30). Contract: §6 "a manual override shows as a hold"; §4.4: any schedule event clears it: so a hold is only ever "until next". Do: hold modes `Off,Until Next,Permanent`. A wall change, a Navigator setpoint or a preset run by hand (`SET_PRESET`, TS 130/_186) sets the default hold (property, start "Until Next"). The next `SET_EVENT` ends Until Next and is applied; under Permanent it is recorded, not applied. `SET_MODE_HOLD Off` clears the override and applies the event in force. No "2 Hours" or "Hold Until".

**K22 Presets edited, renamed, deleted while active.** **A** · Lua specs (no timing).
Ev: `SET_PRESETS` carries everything after each change; `previous_name` appears only in the first update after a rename; deleting a preset deletes its events; an empty `PRESET_CHANGED` clears the shown preset (TS 130/_187, _90, _140; TS 120/_250). Contract: silent. Risk: a driver keying its own data by preset name loses it on a rename it missed. Do: the driver stores nothing per preset; all preset data lives in the preset's fields. Active preset edited with no hold: apply the new targets. Renamed: show the new name (by id, else `previous_name`, else unchanged fields). Deleted: empty `PRESET_CHANGED`, targets unchanged.

**K23 A sensor set in a preset.** **O** · C6.
Ev: K2; a changed field template can leave existing presets with values it no longer offers (TS 120/_260). Contract: Q7, D16. Do: list field `sensor_set`, values `all`, `set1` to `set4` fixed for good, labels from properties; list field `occupancy` with D16's two behaviours. A missing or unknown value means `all`. Resend the template only when a label changes.

**K24 Preset setpoints in both scales.** **A** · CPU table test (exhaustive).
Ev: a preset may carry `_f`, `_c` or both; the proxy fills the missing side from the scale's resolution and never reconciles a mismatch (TS 130/_80). Contract: §4.1 says Fahrenheit only at the edge. Risk: a `_c` filled at 0.5 °C resolution is off by up to 0.45 °F. Do: read the field of the proxy's scale (here `_f`), else the other; convert to cC; clamp to the limits at apply (K30); the template's `min`/`max` follow the polled limits.

## 3. The proxy: setpoints, modes, scale, display

**K25 Fahrenheit outside, Celsius inside.** **A** · CPU table test.
Ev: `SET_SETPOINT_HEAT`/`_COOL` reach the driver with both `FAHRENHEIT` and `CELSIUS` as decimal strings and `SETPOINT` as an integer in the current scale; the proxy clamps to its limits first; setpoint notifications take a value and its scale (TS 130/_200, _190; TS 120/_140, _70). Contract: §4.1 silent on which parameter. Risk: 72 °F read as 22.2 °C and shown back as 71.9 or 72.1 (I9 jitter). Do: read the parameter of the proxy's scale; whole °F to cC and back is exact at 1 °F; notify in the proxy's scale, rounded to its resolution; never use `SETPOINT` (an integer loses 0.5 °C).

**K26 A scale change.** **F** at Control4, **A** at the wall. Since D36 (#116) Navigator has its own scale, picked in the Extras; the proxy's own scale control stays off and the thermostat's units are never written.
Ev: `can_change_scale` lets Navigator and Composer change the hardware's scale through `SET_SCALE`; its default reads true in TS 120/_90 and false in TS 125/_15-CAN_CHANGE_SCALE. Contract: D21 (`tempUnits` is a documented key but not approved). Do: declare `can_change_scale` false explicitly; the proxy's scale follows the polled `tempUnits` with `SCALE_CHANGED`, the resolutions and the preset template re-sent. A wall change of units is the Daikin document's row.

**K27 Limits and resolution.** **A** · Sim (limits, grid: exist).
Ev: limit parameters of `DYNAMIC_CAPABILITIES_CHANGED` are integers; °F current-temperature resolution goes no finer than 0.2 (TS 120/_90; TS 100). Contract: §6 silent. Risk: a 32.2 °C limit sent as 32, or rounded outward, so the proxy accepts a target the thermostat refuses. Do: °F limits as whole degrees; °C limits rounded inward; resolution 1 °F and 0.5 °C until P3; resend when a poll's limits change.

**K28 Auto and the deadband.** **A** · Sim: auto with Navigator moving one setpoint.
Ev: in auto the UIs move both setpoints by `setpoint_heatcool_deadband_*` (integers when sent dynamically) but send only the one the person moved; the driver notifies both if both moved (TS 100). Contract: §4.4 keeps `delta` only on the sent values; the targets can break it: **silent**. Risk: Navigator shows heat at or above cool. Do: the glue pushes the other target to keep `delta` (on the grid) and notifies both; declare the deadbands rounded up from `setpointDelta` (its unit: probe P12).

**K29 Modes, off, single setpoint.** **A** · C10.
Ev: mode list dynamic with `CAN_HEAT/COOL/AUTO`; `HVAC_MODE_CHANGED` names its example "Emergency"; `hvac_states` static (TS 120/_40, _200; TS 100). Contract: §6 modes from `availableModes`. Do: modes from `availableModes`; `has_single_setpoint` false; in off a Navigator setpoint changes the target only (§4.4). `hvac_states` is static, so its list (Daikin's eight states mapped) is final at first install (K8). C10: which emergency heat name gets Navigator's icon.

**K30 Current temperature and its storms.** **A** · no sim.
Ev: every proxy variable change fires an event; `Temperature Change` is event 100; conditionals compare integers in the project's scale (TS 115; TS 105). Contract: §6 shows the average. Risk: every sensor tick fires programming. Do: send `TEMPERATURE_CHANGED` only when the shown value (at the declared resolution) changes.

**K31 Feedback loop through our own proxy.** **A** · no sim.
Ev: the proxy's Temperature output (binding 1) passes the shown temperature on (TS 110/_1); `OnBindingValidate` can refuse a binding (API `32_serial_network_device/_26-OnBindingValidate.md`). Contract: silent. Risk: our average bound or watched back into a slot. Do: refuse a binding whose provider is our proxy (9051) and a watch of our own devices; the same source in two slots is the sensor document's row.

**K32 Humidity binding.** **A**.
Ev: `HAS_HUMIDITY` adds or removes output binding 3 (TS 100; TS 110/_1). Risk: a poll missing `spaceHum` turns it off and drops the dealer's bindings. Do: true when the first poll has `spaceHum`; never turned off at run time.

**K33 Offline in Navigator.** **A** · Sim: flapping Wi-Fi.
Ev: K4. Contract: §7 reports offline; DF4 after three failed polls. Risk: flapping toggles Navigator and replays the event (K20). Do: `CONNECTION` false after three failed polls, true after one good one, only on a change; values held as they were.

**K34 Remote sensor as averaging on or off.** **O** · C8.
Ev: `has_remote_sensor` is static; `SET_REMOTE_SENSOR IN_USE` and `REMOTE_SENSOR_CHANGED` (TS 100; TS 130/_188; TS 120/_265). Contract: §6 command "averaging on or off". Do: map `IN_USE` to averaging only if C8 shows Navigator offers a usable toggle; the decision is final at first install.

**K35 Extras.** **F** for v1.
Ev: dynamic; schema not in either guide; from OS 3 a single XML string only (TS 125/_180; TS 120/_100; PP 99/_23). Contract: backlog. Do: not declared; addable later without a reboot.

**K36 Programming and legacy commands.** **A**.
Ev: older variable-driven commands `SET_HVAC_MODE`, `SET_FAN_MODE`, `SET_HOLD_MODE` still reach the driver (TS 130/_178); `HEAT_SETPOINT_F/_C` are writable variables (TS 140). Do: legacy commands handled as their new forms; every Control4 path to a target goes through `user_target`.

**K37 Siri through Home Connect and Homebridge.** unverifiable here · C13.
Ev: neither guide mentions bridges. Assumed: they read the proxy's variables and send `SET_SETPOINT_*`, so they show the average and the targets (I9) and their writes are `user_target`. How a bridge maps auto's two setpoints to one Siri target is unknown. K6 stands, after G2.

## 4. Sensor inputs on the Control4 side

**K38 The binding route.** **A** · C9 (= K5).
Ev: `TEMPERATURE_VALUE`: `VALUE_INITIALIZE` (status, timestamp, the value in the provider proxy's own scale only), `VALUE_CHANGED` (both scales, timestamp), `VALUE_UNAVAILABLE` (offline or unbound), `GET_SENSOR_VALUE` from the consumer, which some providers ignore (TS `110_thermostat_connection_classes/_2-TEMPERATUREAND OUTDOORVALUECONNECTIONCLASSES.md`). TS describes the proxy as provider; consumer behaviour is assumed. Control bindings use ids 1 to 999 (XML 50/_15). Contract: §5 cites the class correctly but as the proxy's. Do: eight consumer bindings (proposed 101 to 108) declared at first install; read `CELSIUS`, else `FAHRENHEIT` converted; the key present in `VALUE_INITIALIZE` names its scale; `VALUE_UNAVAILABLE` takes the slot out at once; the timestamp sets the age when it is not in the future.

**K39 A steady room looks stale.** **A** · Sim (sensor model: reports only on change).
Ev: providers report on change (comfortsim §3.3, assumed for the real ones); one thermostat drops readings older than 900 s and providers re-send to avoid it (HUEM §3.1). Contract: §5 `S` = 1800 s, silent. Risk: a steady room leaves the average. Do: at age `S/2` send `GET_SENSOR_VALUE`; an answer refreshes the age; silence ends at `S`. The variable route cannot do this (K40).

**K40 The variable-watch route.** **A**, **O** · C11.
Ev: registration fails if the variable is missing; the callback fires once at registration with the current value; values are strings without timestamp or unit (API `36_variable/_10-RegisterVariableListener.md`, `_9-OnWatchedVariableChanged.md`); `GetDeviceVariable` is not for `OnDriverInit` (API 36/_5); re-registration after a restart is assumed needed. Picking: `DEVICE_SELECTOR` is documented (FUND `15_composerpro_interface_into_the_sdk/_3.1-DEVICESELECTOR.md`); a `VARIABLE_SELECTOR` property appears only in JumpStart's designation format (FUND `26.5_jumpstart/_2.5-DriverDesignation.md`). Contract: §5 silent. Do: **A** register in late init and on a property change; the registration callback is "last known", its age carried on from the persisted last change if the value is unchanged; **O** a per-slot scale (C/F), no guessing.

| Detects | Binding | Variable watch |
|---|---|---|
| Source offline | `VALUE_UNAVAILABLE`, when the provider sends it | nothing; stale at `S` |
| Reading age | provider's timestamp | arrival time only |
| Steady and alive | `GET_SENSOR_VALUE`, if answered | no |
| Scale | named by the message | a property |
| Source deleted | unbind, assumed (K41) | undocumented (K41) |

**K41 A source deleted, replaced or renamed.** **A**, **O** · C10.
Ev: `OnBindingChanged` comes for control bindings (API `9_helper/_12-OnBindingChanged.md`); `OnItemRemoved` and `OnItemNameChanged` system events exist, their data undocumented (API `7_event/_1-RegisteringforSystemEvents.md`); `GetDeviceDisplayName` (API `32_serial_network_device/_6-GetDeviceDisplayName.md`). Contract: silent. Do: **A** an unbind empties the slot; a watched device whose variable reads nil at late init or hourly shows "source missing" and fires an event; names refreshed from the device; **F** binding or watching a "similar" device by itself; **O** "Clear slot".

**K42 A source in the other scale.** **A** · Sim: mutation "wrong scale".
Ev: K38; the proxy's `TEMPERATURE` variable is an integer in the active scale beside float `_C` and `_F` variables (TS 140). Risk: a dealer watches the wrong one. Do: a plausibility band (5 to 40 °C after conversion); outside it the slot is out with "check scale".

## 5. State, time, size

**K43 Persisted state lost.** **A**, **O** · Sim (restart with state lost).
Ev: persisted data is per device id; delete and re-add loses it; a failed LuaJIT load loses it for a while (MF F25; FUND 14/_2). Contract: §4.4 step 1 adopts the thermostat's setpoints as targets: **wrong** when the offset was not zero: up to `C` is baked into the targets. Do: **A** mirror the targets in read-only properties (saved with the project, MF F25) and restore from them when the persisted table is missing; **O** status "Targets taken from the thermostat: check them" when neither exists.

**K44 Persisted state from another build.** **A**.
Ev: persisted keys survive updates (MF F25). Contract: D14 silent on format. Do: one table with `schema`; older schemas migrate; a newer schema (a downgrade) keeps unknown fields untouched; key names frozen.

**K45 Timers across a long stall.** **A** · Sim: stalls of 1 to 30 min.
Ev: a repeating timer reports skipped calls (API `34_timer/_1-SetTimer.md`); Director runs at most four `C4:url` transfers at once (MF F30). Contract: silent. Risk: after a stall every window and age jumps: all sensors stale, a pending write judged lost. Do: a tick gap over three poll intervals is `offline(now)`, then read first.

**K46 Clock jumps.** **A** · Sim: mutation "clock jump".
Ev: `C4:GetTime` is wall-clock milliseconds since the epoch (API `3_whats_new/_14-WhatsNewin323.md`); no monotonic clock is documented. Contract: §4 `now` in seconds, silent. Risk: a backward jump blocks writes for hours (`P`) and keeps readings fresh; a forward jump makes all stale. Do: the engine's `now` is the driver's own clock, advanced by each tick's gap clamped to 0 to three intervals; wall time only for the schedule (K20).

**K47 Eight slots of properties.** **A**.
Ev: a Lua 5.1 function holds at most 200 locals and 60 upvalues, and the Hue bridge driver hit it (HUEL §1); this repository checks 180 and 50 (`docs/cicd-gitops-design.md`, `lua-limits`); Composer clips values at about 75 characters (MF F29). Contract: §5 at least eight slots. Do: slot properties "Slot N …", parsed by pattern into one table in a `dk.slots` module; no handler per property.

**K48 The frozen surface.** **A**.
Ev: in updates, events, commands and variables must not be removed or renumbered; variables are created in `OnDriverInit` in a fixed order (FUND 14/_2; MF F23, F24; DN K7, K12). Contract: §6 lists them; silent on freezing. Do: every variable in `OnDriverInit` with fixed ids; a manifest check in CI (DN N2).

## End matter

### 1. Where the contract is silent or wrong, by risk

1. K20 the replayed event erases a held manual change (§4.4, §7; D10).
2. K7 a proxy-less skeleton in the house cannot gain its proxy (scaffold §5).
3. K14 a power cut turns the driver's own write into a "manual change" (§4.4 step 2; comfortsim §3.4).
4. K43 lost state bakes the offset into the targets (§4.4 step 1).
5. K15 a restore from backup runs on weeks-old state (§4.4 start).
6. K12 removal leaves the thermostat shifted.
7. K16 two instances fight; DF7 wrongly says this cannot be detected.
8. K46, K45 clock jumps and stalls move every window.
9. K28 auto targets can break the deadband.
10. K39 a steady room leaves the average.
11. K21 hold semantics; K22 preset edits; K25 scale parameters; K27 integer limits; K32 humidity binding.

### 2. Controller checks proposed (each a short sitting; a throwaway driver file where capabilities differ, MF D27)

| Id | Check | Settles |
|---|---|---|
| C1 | A file declaring `thermostatV2` on 5001 (`THERMOSTAT`) gives a thermostat device and Navigator screen | K1 |
| C2 | `CAN_PRESET` and `CAN_PRESET_SCHEDULE` sent at run time bring preset screens without a reboot. **Settled on OS 3.4.2 (#83): yes**; the phone app showed the Presets list and a Schedule tab with no reboot | K8, K19 |
| C3 | What the proxy shows after a Director restart before the driver re-sends; is `QUERY_SETTINGS` sent | K9 |
| C4 | A `C4:url` started in `OnDriverRemovedFromProject` completes | K12 |
| C5 | `SET_EVENT` re-sent on `CONNECTION` true and at Director start, on 3.4.3 | K20 |
| C6 | A custom `list` preset field shows in Navigator (phone, T-series) and Composer Pro 3.4.2. **Phone (iOS app, OS 3.4.2): a custom list field shows, with a tick box; a custom number field does not show at all (#98).** T-series and Composer not checked | K2, K23 |
| C7 | `QUERY_SETTINGS`, `FORCE_INFO` and preset behaviour on 3.4.3 as TS says | K4, K17 |
| C8 | Navigator's remote-sensor toggle with `has_remote_sensor` | K34 |
| C9 | What the ecobee Remote Sensor driver sends on a `TEMPERATURE_VALUE` binding; does it answer `GET_SENSOR_VALUE` | K5, K38, K39 |
| C10 | A watched test device deleted: listener, `OnItemRemoved` data; the emergency heat name Navigator shows | K41, K29 |
| C11 | A `VARIABLE_SELECTOR` property in Composer Pro 3.4.2 and the value it gives Lua | K40 |
| C12 | `C4:GetDevices` by file name lists a sibling instance and its variable | K16 |
| C13 | Home Connect and Homebridge: what they read and write | K6, K37 |
| C14 | A `DEVICE_SELECTOR` limited to a `.c4z` name. **Measured on Composer Pro 3.4.2 / OS 3.4.3 (#100): `<item>control4_thermostat_ecobee_sensor.c4z</item>` works; the picker shows the project tree (location > building > floor > room) with a tick box per sensor. Lua gets the ids of the sensors' proxies (`uibutton.c4i`), comma separated, not the driver that holds `TEMPERATURE`; `C4:GetBoundProviderDevice(proxy, 5001)` answers that driver's id (also `C4:GetProxyDevicesById(driver)` the other way). `SetPropertyAttribs(name, 1)` hides a LABEL row as it does any other (#118). As a command's parameter in programming, the same selector gives a value box and a "..." button that opens the device tree with only the matching sensors (#118); the value a programmed line hands Lua is not measured yet, so the driver takes the proxy's id or the sensor driver's.** | K5, D35 |

### 3. Corrections to design §6 (for the coordinator)

- Replace the opening note: the tstat guide is in the reference tree (TS; plus PP 94 to 102). K1 to K4 become answered rows pointing here.
- Proxy `thermostatV2` on 5001, class `THERMOSTAT`, declared in the first house install with the final static capabilities and eight consumer `TEMPERATURE_VALUE` bindings (K7, K8, K38); presets and preset scheduling switched on dynamically (K19).
- "Preset and hold": hold modes `Off,Until Next,Permanent`, the replay rule (K20, K21); a preset's sensor set is a list field (K23).
- Properties: per-slot route and scale (K40); targets mirrored read-only (K43); default hold (K21).
- Commands: "Return the thermostat to my targets" (K12), "Create Home, Away and Sleep presets" (K10), "Take over" (K16), "Clear slot" (K41).
- Variables: the pinned MAC (K16). Events: started from old state (K15), duplicate instance (K16), sensor source missing (K41).
- Modes: `can_change_scale` false; the scale follows `tempUnits` (K26); deadbands from `setpointDelta` (K28); limits rounded inward (K27).
- Beyond §6: §4.4 start and step 1 (K14, K15, K43), the driver's own clock and stall rule (K45, K46), the target deadband (K28); DF7 (K16); comfortsim §3.4 "persist lag", replay, clock-jump and wrong-scale mutations; §5 refresh of steady sensors (K39).

### 4. Not verified here

The proxy name (indirect, C1); every behaviour on 3.4.3 versus the 4.3-era guide (C7); consumer-side `TEMPERATURE_VALUE` semantics; custom preset field rendering; whether dynamic capabilities survive a restart; watched devices deleted; a driver sending proxy commands such as `PRESET_ADD` to its own proxy; `VARIABLE_SELECTOR` as a property; the extras schema; bridges and Siri; whether persisted data written just before a power cut reaches disk (simulated, not checked).
