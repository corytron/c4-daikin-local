# Edge cases: the sensor sources (S rows)

Status: **research**, 2026-12-18, issue #11, read-only. One pass over the sensor side of [`design.md`](design.md) §1.1 (D24). Nothing here is decided: each row proposes, and the coordinator writes the decisions into the contract.

Per row: **Evidence** (a source tag, or "assumed"); **Today** (what the contract as written does); **Proposal**: *automatic*, *offered* (property, action or event) or *forbidden without a click*, default offer; **Sim**: covered by [`comfortsim-model.md`](comfortsim-model.md), could be (what to add), or cannot. Units as design §4.1 (cC); starting values `C` 200, `W` 900 s, `B` 30, `P` 600 s, `R` 50, `S` 1800 s.

## Sources

| Tag | Source |
|---|---|
| E1 | ecobee developer API, RemoteSensor object page (read 2026-12-18) |
| E2 | ecobee developer API, RemoteSensorCapability object page (read 2026-12-18) |
| E3 | ecobee developer API, thermostat summary operation page (read 2026-12-18) |
| E4 | ecobee SmartSensor 2-pack tech sheet, EB-RSHM2PK-01 (distributor copy, read 2026-12-18) |
| C1 | Control4 dealer notice "ecobee driver" on docs.control4.com (undated; "Thursday, March 26th") |
| HA | Home Assistant core, `homeassistant/components/ecobee/` on `dev` (read 2026-12-18): `sensor.py`, `binary_sensor.py`, `__init__.py` |
| PY | `pyecobee/const.py` (python-ecobee-api, `master`), lines 22 to 24 |
| HAI | Home Assistant core issues #43897, #54685, #103717, #106626, #139797, #146560 |
| HAF | Home Assistant forum threads 433440 (null readings, 2022) and 684547 (occupancy stuck occupied, 2024 to 2025) |
| HY | Homey forum thread 151629 (stale ecobee values, 2026-02) |
| HB | homebridge-ecobee3-sensors issues #33, #54, #55 |
| TR | Trunetto troubleshooting pages on SmartSensor offline and not updating (third-party, seen through search summaries only; weak) |
| DW1 | DriverWorks thermostat proxy reference, `110_thermostat_connection_classes/_1-THERMOSTATCONNECTIONCLASSES.md` |
| DW2 | same folder, `_2-TEMPERATUREAND OUTDOORVALUECONNECTIONCLASSES.md` |
| DW3 | DriverWorks API reference, `36_variable/_10-RegisterVariableListener.md` |
| DW4 | `36_variable/_9-OnWatchedVariableChanged.md` |
| DW5 | `36_variable/_5-GetDeviceVariable.md` |
| GK | general HVAC or Lua 5.1 knowledge, not sourced |

Control4's own ecobee drivers are barely documented in public: C1 shows an ecobee-side change broke them and needed a PIN re-pair; nothing public describes the Remote Sensor driver's connections or variables. Everything here about that driver is **unverified** until K5/Q3.

## A. Is it a temperature at all (parse and scale)

### S1 Text, empty, "unknown", missing
**Evidence:** ecobee returns the string "unknown" for an unknown capability value (E2). HA returns no value for "unknown" and two numeric sentinels before dividing (HA `sensor.py` lines 168 to 173; PY lines 22 to 24). A watched variable arrives as a string (DW4); `GetDeviceVariable` returns nil when the variable does not exist (DW5). Forum reports of null readings for a week (HAF 433440).
**Today:** silent. §5 assumes a number.
**Risk:** a Lua `tonumber` of junk is nil; unguarded arithmetic raises an error inside a callback, or a default of 0 enters the average (see S2).
**Proposal:** *automatic*: anything that is not a finite number after parsing is "no reading" for that slot; the slot keeps its previous value and age, and its status shows the raw text (cleaned, cut to 40 characters).
**Sim:** cannot on the GPU (the sim works on integers already parsed). A Lua unit test with fuzz vectors.

### S2 Sentinels: 0, −500.2, 100 °C / 212 °F
**Evidence:** pyecobee defines −5002 (unknown) and −5003 (calibrating) (PY 22 to 23); in tenths of °F those read −500.2 and −500.3 °F if passed through. Through HomeKit, ecobee remote sensors have shown 0 °C during a restart (HAI #54685) and 100 °C (212 °F) after the ecobee thermostat restarted (HAI #139797). Not the cloud path this driver uses, but proof that placeholder values leak out of ecobee chains.
**Today:** silent: such a value is averaged.
**Risk:** one 100 °C reading among three moves `tavg` by 2633 cC; the window mean passes −`C` after 3 samples (90 s) and the house runs 2 °C off target until the value leaves.
**Proposal:** *automatic*: a plausibility range on the converted value, start **5.00 to 45.00 °C**; outside it the reading is "no reading" and the slot shows "implausible". The range is a property so an unheated space can widen it.
**Sim:** could: a `bad_value` world fault that injects one out-of-range report; new invariant I11 (below) judges it. The parse half is Lua-only.

### S3 Wrong scale: °F taken as °C, or the reverse
**Evidence:** A binding's `VALUE_CHANGED` carries both a Celsius and a Fahrenheit value; `VALUE_INITIALIZE` carries only the value in the proxy's current scale (DW2). A watched variable is a bare string with no unit (DW4); what scale the ecobee Remote Sensor driver's variable uses, and whether it follows the project's scale, is unknown (assumed; K5).
**Today:** silent. §4.1 converts at the thermostat edge only.
**Risk:** 70 °F read as 70 °C is excluded by S2's range. 21 °C read as 21 °F is −6.1 °C, also excluded. The dangerous zone is small but real: 41 to 45 °F read as °C passes 5 to 45 °C. A dealer who changes the project's scale may silently flip every watched slot (assumed). A binding parsed by position rather than by the key named gets the wrong one at initialize.
**Proposal:** *automatic*: a binding reads the value by its named Celsius key, else converts the Fahrenheit key; never by position. *Offered*: a per-slot scale property for variable watches (°C, °F, tenths of °F), no auto-detection; a slot whose values sit outside the range for the chosen scale but inside it for the other scale shows "wrong scale?" (and is excluded by S2).
**Sim:** cannot (parse layer). Lua unit test.

### S4 Tenths and other factors
**Evidence:** ecobee's API carries temperature as an integer string of tenths of °F, "720" for 72 °F (E2); HA divides by 10 (HA `sensor.py` line 176). Whether Control4's driver passes the raw string anywhere is unknown (assumed; K5).
**Today:** silent.
**Risk:** "720" as °F is 382 °C and as cC is 7.2 °C. The second passes the S2 range; it is caught only by the S5 deviation check.
**Proposal:** *offered*: "tenths of °F" is one of the S3 scale choices; *automatic*: S5's gross-deviation check.
**Sim:** cannot (parse). Lua unit test.

### S5 Absurd but in range, negative, or far from everything
**Evidence:** GK; the attic rooms of the sim legitimately run up to 6 °C above the house (comfortsim §3.1).
**Today:** silent.
**Risk:** a reading that is plausible as a temperature but not as this house (7 °C from S4, a sensor left in a garage) pulls the average up to `C`.
**Proposal:** *automatic*: a reading more than **1000 cC** from the thermostat's own last reading is "implausible here" and excluded while it lasts (skipped when the thermostat is offline). *Offered*: a per-slot deviation limit from the median of the other fresh sensors, start **400 cC**, flagged as "outlier" in status and an event; whether outliers are excluded automatically is a property, default off (the S26 study decides).
**Sim:** could: `outlier` study sweep (below).

### S6 The wrong variable or connection is watched
**Evidence:** `RegisterVariableListener` fails when the variable does not exist (DW3); variables are named and numbered by the source driver. A driver update that renumbers variables, or a dealer who picks humidity or a setpoint, makes the slot read another quantity (assumed).
**Today:** silent; §5 lets a property name "a device and one of its variables".
**Risk:** humidity 40 to 60 read as °C is excluded by S2; read as °F (4 to 16 °C) it is excluded mostly by S5. A cooling setpoint read as a temperature is plausible and close to the room: undetectable by value, and it never moves (S10).
**Proposal:** *offered*: the slot status shows the source's variable name next to its value so a mistake is visible; S10's stuck detector catches a setpoint. *Forbidden without a click*: rebinding to another variable after a driver update (the driver never guesses a new variable id).
**Sim:** cannot.

### S7 Coarse quantization of the source
**Evidence:** ecobee keeps tenths of °F (E2), 5.6 cC. Whether the Control4 variable carries tenths or whole degrees is unknown (assumed; K5). A whole-°F source moves in 56 cC steps.
**Today:** silent; the sim quantizes to 0.1 °F only (comfortsim §3.3).
**Risk:** with whole-degree values a steady room may not change for hours, so report-on-change looks stale (S8); and one sensor's step of 56 cC moves a three-sensor average by 19 cC, close to `B`.
**Proposal:** *automatic*: none beyond S8. Record the resolution in the probe of K5.
**Sim:** could: add whole °F and 0.5 °C to the sensor quantization draw; sweep against `S` (study `quantization`).

## B. Freshness and time

### S8 A value that stops changing: stale or a steady room?
**Evidence:** the sim's sensors report only on change (comfortsim §3.3); ecobee sends sensor data at intervals of up to 3 minutes (E1, E3); whether Control4's driver fires when the value is unchanged is unknown (assumed; K5); a binding's `VALUE_CHANGED` is by name a change (DW2).
**Today:** §5 ages a reading by its last arrival, so a steady room ages out after `S`. The sim's noise (sd 10 cC per report) makes changes frequent; real sensors may filter more (assumed).
**Risk:** false stale: on a quiet night every sensor may drop out together, the offset returns to 0 (fail-safe), and comes back when rooms move: two paced writes and a comfort step each time.
**Proposal:** *automatic*: two ages per slot, **since last report** and **since last change**. Freshness uses the source's own liveness where it exists (binding status, S14; an online variable for watches) and the report age; a long "since last change" alone is handled by S10, not by `S`. *Offered*: `S` as now.
**Sim:** could: a `low_noise` world draw (noise sd 0 to 2 cC) with report-on-change, to count false stale events; study `quantization`.

### S9 The cloud returns the last value as if fresh
**Evidence:** HA leaves a sensor's state untouched when no listed sensor matches its name (`sensor.py` lines 183 to 196), so a deleted sensor stays with its last value (HAI #106626); a sensor kept its last value while its thermostat was offline (HAI #43897); HA ties availability to the ecobee's cloud connection flag (`sensor.py` lines 160 to 162). Whether Control4's driver re-sends a frozen value: unknown (assumed; K5).
**Today:** silent: if the source re-sends, the report age never grows and a dead sensor counts forever, its error growing as the house changes, up to holding the offset at the clamp.
**Proposal:** *automatic*: S8's two ages; *offered*: S10's stuck detector raises an event and the slot status; the slot leaves the average automatically only when the source itself reports unavailable.
**Sim:** could: a `resend` cloud draw that repeats the last value every 180 s even after a battery dies; new invariant I12 (below).

### S10 A stuck reading
**Evidence:** comfortsim §3.3 draws one stuck sensor; under report-on-change it then stops reporting and is indistinguishable from a dead battery, so the sim does not yet test a stuck value that keeps arriving. Stale integrations in other hubs (HY; HAF 684547 for occupancy).
**Today:** stale only by `S` (silent when re-sent, S9).
**Risk:** as S9.
**Proposal:** *offered*: a stuck detector: no change for **6 h** while the thermostat's reading or another fresh sensor moved by at least **100 cC** in that time; the slot shows "stuck?" and an event fires; a property chooses whether stuck slots leave the average (default: they do not; the owner decides after the first real data).
**Sim:** could: with `resend` (S9); sweep the 6 h threshold against false stuck flags on steady rooms.

### S11 Slow cloud: old readings beside a fresh thermostat reading
**Evidence:** no faster than 3 minutes (E1, E3; HA throttles to 180 s, `__init__.py` line 32); equipment messages up to every 3 min, full status every 15 min (E3). The sim draws a cloud delay of 0 to 300 s (comfortsim §3.3). Control4's driver adds its own poll period (unknown).
**Today:** the gap is `tstat(now) − tavg` with `tavg` up to `S` old (§4.4 step 3).
**Risk:** after a preset raises the target, the hallway warms within minutes while room readings lag by up to 15 min or more: the gap swings, the offset pulls the wrong way briefly, possible overshoot (GK). `W` = 900 s smooths part of it.
**Proposal:** *offered*: the study decides whether `W` must exceed the typical reading age; no new rule yet.
**Sim:** could: `sensor_lag` study sweep, cloud delay 0 to 900 s, crossed with preset steps.

### S12 Cloud out, rate-limited, or authorization lost
**Evidence:** C1 (an ecobee change broke Control4's ecobee integration; a PIN re-pair was needed); repeated token invalidation in other integrations (HB #55; HAI #146560). ecobee limits polling to once per 3 minutes and to two or three open requests (E3). All ecobee slots share one chain.
**Today:** §5 and I5: each slot goes stale after `S`, then the offset goes to 0 and "no fresh sensors" fires. Correct, and the sim covers outages of 10 min to 6 h.
**Risk:** a common-mode loss that needs a person (re-pair) may last weeks unnoticed; the house runs as stock meanwhile (acceptable). As slots expire one at a time, the last one carries the whole average for a while (S35).
**Proposal:** *automatic*: as the contract. *Offered*: the "no fresh sensors" event repeats daily while it lasts, and status says since when.
**Sim:** covered (cloud outage); add authorization loss as an outage of days.

### S13 Driver or Director restart: a value with no age
**Evidence:** a new listener is called at once with the current value (DW3); a watched value carries no timestamp (DW4). Sensor state is not in the persisted list of §4.3.
**Today:** silent: the first callback after a restart looks fresh even if the source has been dead for days. If instead slots start empty, `tavg` is absent until each changes: the offset goes to 0 and back (two writes).
**Proposal:** *automatic*: persist per slot the last value, last-report time and last-change time; at registration, a value equal to the persisted one keeps its persisted ages; a different one is fresh now. Bindings take S14's status.
**Sim:** could: driver restarts are drawn (comfortsim §3.4) but the sensor manager's state is not modelled across them; add it and a `forget_sensor_age` mutation.

### S14 Binding status, timestamps and the clock
**Evidence:** `VALUE_INITIALIZE` reports a status of default, active or last-known, with a timestamp of the last value; `VALUE_UNAVAILABLE` reports offline or unbound; `VALUE_CHANGED` carries a timestamp (DW2). Their epoch and clock are not stated (assumed). `GET_SENSOR_VALUE` is not implemented by some senders (DW2).
**Today:** silent on all three.
**Risk:** a last-known value taken as fresh; a foreign timestamp taken literally; a controller clock jump (NTP after a power cut) ages every slot past `S` at once, or makes ages negative (GK).
**Proposal:** *automatic*: unavailable is stale at once; a last-known value is shown, not counted until a change; the timestamp only drops a message older than the last; ages come from the driver's clock, a negative age is unknown (not fresh). `GET_SENSOR_VALUE` once after binding; no answer is not an error.
**Sim:** cannot (messages); clock jumps could be a world draw shared with the K document.

### S15 Recovery after a long outage: the first sample is the whole gap
**Evidence:** §4.4 step 3: when `tavg` is absent the window is emptied; at recovery `rmean` of one sample is that sample.
**Today:** **wrong for its intent.** The first poll after recovery sets `target` to the full gap (up to `C`) and step 4 writes it as soon as `P` allows. Same at every start (the window is not persisted) and when a preset's sensor set has no fresh member at first (S38). The house drifted during the outage, so the gap may be large; the engine has no integrator state, so nothing else accumulates.
**Risk:** a 2 °C setpoint step a few seconds after sensors come back or the driver restarts.
**Proposal:** *automatic*: limit how far one offset write may move `applied`, start **100 cC** (`C`/2), so a full swing takes two paced writes; or seed the window so that missing time counts as the applied offset. The study picks one.
**Sim:** could: `no_step_limit` mutation and a new invariant I13 (below); the `sensors` sweep measures the comfort cost.

### S16 A sensor at the edge of range flapping in and out
**Evidence:** range 50 ft (E4); upstairs sensors on a downstairs ecobee is the owner's open Q4; third-party guides tie dropouts to range and battery (TR, weak).
**Today:** each expiry and return moves `tavg` by that sensor's difference times its weight share; events "stale" and "recovered" fire each time.
**Risk:** offset churn and event noise; writes are bounded by `P`.
**Proposal:** *automatic*: a stale slot rejoins after **2 reports at least 180 s apart**; events are rate-limited to one per slot per hour.
**Sim:** could: a `flap` sensor draw (dropouts of 5 to 60 min, several a day).

## C. A sensor's life

### S17 Battery slow death
**Evidence:** CR2477, up to five years (E4). ecobee's capability types include no battery (E2); Control4's driver may expose one (unknown). A low cell reports less often and may read erratically before stopping (TR, weak). ecobee has a replacement page for SmartSensors with early-draining batteries (seen in search results, not read).
**Today:** stale after `S` once reports stop (sim covers the clean death).
**Risk:** a drifting phase that is plausible and fresh.
**Proposal:** *offered*: report-gap statistics per slot (median interval over 24 h) in status, and an event when it triples; S5 and S10 catch the drift and freeze.
**Sim:** covered for death; could add a `drift` fault (a ramp of 50 to 300 cC over days before death).

### S18 Battery replaced, sensor calibrating
**Evidence:** pyecobee's "calibrating" sentinel (PY line 23); weak report of up to 15 minutes before a fresh sensor reads true (TR).
**Today:** S1/S2 apply.
**Proposal:** *automatic*: S1, S2 and S16's rejoin rule.
**Sim:** no need beyond S16.

### S19 Sensor moved to another room
**Evidence:** GK; ecobee names are set by the person (E1) and need not follow a move; moving sensors confused another hub's room mapping (HB #33).
**Today:** silent; the slot follows the device, not the room.
**Risk:** the average weights the wrong room; per-preset sensor sets (Sleep: bedrooms) select the wrong place.
**Proposal:** *offered*: status shows each slot's value beside the average so a move is visible; an event when a slot's level relative to the median shifts by more than **200 cC** and stays for a day. No automatic action.
**Sim:** cannot meaningfully (a bias step could be drawn, but the right answer is a person's).

### S20 Removed from its ecobee
**Evidence:** HA keeps a deleted sensor and its last value (HAI #106626; `sensor.py` lines 183 to 196).
**Today:** stale after `S` if nothing is re-sent; else S9.
**Proposal:** as S9 and S10; *offered*: an event after **24 h** stale says "check the source".
**Sim:** as S9.

### S21 Re-paired or renamed
**Evidence:** a sensor has an id and a four-character code (the code is printed on ecobee3 sensors) besides its name (E1). HA matches sensors by name (`sensor.py` lines 117 and 183), so a rename loses it there. Whether Control4's driver keys by name, id or code is unknown (assumed; K5).
**Today:** a rename or re-pair that orphans the Control4 device leaves the slot stale (S20).
**Proposal:** *forbidden without a click*: the driver never re-points a slot to another device by name. *Offered*: the 24 h stale event (S20).
**Sim:** cannot.

### S22 Source driver updated, replaced or deleted in Composer
**Evidence:** listener registration fails for a missing variable (DW3); `GetDeviceVariable` returns nil (DW5); a binding that is removed sends unbound (DW2).
**Today:** silent for watches (the slot simply ages); bindings are not addressed.
**Proposal:** *automatic*: at load and hourly, re-check each watched device and variable and re-register; a missing one is "source missing", stale at once, with an event. *Forbidden without a click*: picking a replacement.
**Sim:** cannot (Composer); belongs with the K document's binding rows.

### S23 The sensors' own ecobee (downstairs) offline, rebooting or without power
**Evidence:** SmartSensors talk to their ecobee by radio (E4), so with it down nothing is measured. HA marks the sensors unavailable from the ecobee's cloud connection flag (`sensor.py` lines 160 to 162); placeholder spikes at an ecobee restart on the HomeKit path (HAI #139797, #54685).
**Today:** stale after `S` (or never, S9).
**Proposal:** *automatic*: if the source exposes the ecobee's connection state (K5), slots behind it are stale at once when it is disconnected; S2 rejects spikes.
**Sim:** covered as a cloud outage; correlated spikes at recovery could be added to `bad_value`.

### S24 The downstairs ecobee's own settings change what the sensors report
**Evidence:** with ecobee's "adjust temperature for humidity" on, the API's sensor temperatures were humidity-adjusted, with no flag saying so (HB #54, 2024). `inUse` says whether a comfort setting uses a sensor (E1); a weak source says sensors outside comfort settings refresh less often (TR). Follow Me and Smart Home/Away use the sensors (secondary sources only).
**Today:** silent. Q5 asks the reverse (motion upstairs moving the downstairs ecobee).
**Risk:** a bias that moves with humidity (summer), a reporting cadence that changes when the downstairs comfort settings are edited, and the downstairs system reacting to upstairs rooms.
**Proposal:** *offered* (manual step for the owner, written in the setup guide): on the downstairs ecobee, humidity adjustment off, and the spare sensors excluded from every comfort setting, Follow Me and Smart Home/Away, after K5 shows whether exclusion slows their reports.
**Sim:** could: a `feels_like` bias that follows a humidity curve (0 to 150 cC).

### S25 Upstairs sensors out of reach of the downstairs ecobee (Q4)
**Evidence:** range 50 ft through walls and floors, varying with the house (E4).
**Today:** stale or flapping (S16).
**Proposal:** *offered*: S16; the decision is the owner's (Q4).
**Sim:** covered by S16's draw.

## D. Placement and physics

### S26 Direct sun on one sensor
**Evidence:** GK; sim draws a +5 °C sun fault for two hours (comfortsim §3.3).
**Today:** bounded by the clamp; "offset at clamp" fires on the edge. Three equal sensors, rooms and hallway at 21.0 °C, Room A's sensor reads 26.0: `tavg` = 6800/3 = 2267, gap −167, heat setpoint on a 50 cC grid 19.5 °C: the house runs about 1.5 °C cold in heat (overcooled in cool) for the sun hours plus `W`. Room A occupied, "three times": 12000/5 = 2400, gap −300, clamped −200. "Only occupied", Room A alone: −500, clamped −200. Navigator shows the inflated average, so the person may lower the target too.
**Proposal:** *offered*: S5's median deviation flag (400 cC) with the automatic-exclusion property off by default; the study decides whether it should be on.
**Sim:** covered (sun fault); add the `outlier` sweep: limit 200 to 800 cC, exclusion on and off, judged on comfort RMS.

### S27 A supply register, lamp or TV beside a sensor
**Evidence:** GK.
**Today:** silent. A sensor that follows the equipment's output closes a fast loop (on, reading up, offset down, off); `W` and `P` slow it, but it hunts (Q6).
**Proposal:** *offered*: correlate each slot's changes with the thermostat's `state` over a day; status "reacts to equipment?". No automatic action.
**Sim:** could: a `register` world draw, the sensor reading room + k × equipment output (k 0 to 3 °C at full output); count compressor starts against the baseline.

### S28 Exterior wall, open window, door to outside
**Evidence:** GK.
**Today:** clamp bounds; transient effects are smoothed by `W`.
**Proposal:** *automatic*: none; S5's flag covers gross cases. A window open for hours is a person's state; the driver does not guess it.
**Sim:** could: a cold step of 3 to 8 °C for 10 to 90 minutes in one room.

### S29 A room the equipment cannot reach (closed damper or door)
**Evidence:** GK, and §4's arithmetic: the thermostat holds its reading at its setpoint, so `setpoint = user + tstat − tavg` drives `tavg` to `user`: an integrator through the thermostat, bounded only by `C`.
**Today:** the offset sits at `C` while the room is shut; every other room runs up to 2 °C past target; "offset at clamp" fires once. The worst physics row: silent and sustained.
**Proposal:** *offered*: a saturation diagnostic: offset at the clamp for **2 h**, naming the slot that contributes most to the gap; an event and status. Exclusion is the dealer's click (*forbidden without a click*).
**Sim:** could: a `closed_room` draw (one room's share of output set to 0 for hours).

### S30 Stratification, heating against cooling, auto
**Evidence:** GK: upper floors run warm, more so in cooling; the attic rooms of the sim (comfortsim §3.1).
**Today:** one offset for both setpoints and every mode (§4.4 send); in auto both setpoints shift together and `delta` is kept. Silent on asymmetry.
**Risk:** the same sun or stratification error under-heats in winter (comfort) but over-cools in summer (energy and comfort).
**Proposal:** *offered*: none until the study shows a need; candidate is a separate clamp per direction per mode.
**Sim:** could: run `attic` and `safeguards` split by mode and report each.

### S31 A constant bias between sensor models and the thermostat
**Evidence:** sim draws a per-sensor bias, sd 30 cC (comfortsim §3.3); a humidity-dependent bias exists (S24, HB #54); no ecobee accuracy figure is published in its tech sheet (E4).
**Today:** absorbed (the design's purpose: targets are in the average's terms), but it spends clamp headroom: a 100 cC constant leaves 100 cC for real differences.
**Proposal:** *offered*: per-slot calibration (default 0, ±300 cC), set by a person after a side-by-side test; status "share of time at clamp, last 7 days".
**Sim:** covered for random bias; add a `bias` sweep 0 to 150 cC against clamp occupancy.

### S32 The thermostat's own reading is the wrong one
**Evidence:** GK (self-heating, a draft, sun in the hallway).
**Today:** correct by design: the gap is `tstat − tavg`, so a hallway error of e becomes an offset of e, within `C`. With no fresh sensor the fail-safe falls back to the hallway error (I5), as the stock driver would.
**Proposal:** *automatic*: as the contract.
**Sim:** covered (the hallway is its own room); could add a hallway bias draw.

## E. Configuration

### S33 The same source in two slots
**Evidence:** §5 allows any slot to name any source.
**Today:** silent: the source counts twice.
**Proposal:** *automatic*: a slot naming the same device and variable (or bound to the same device) as an earlier slot is shown "duplicate of slot N" and ignored; weight is the tool for counting a room more.
**Sim:** cannot (configuration).

### S34 Weights of zero, all zero, negative or fractional
**Evidence:** §4.1 `rmean(sum, n)` divides by `n`; with every fresh weight 0, `n` = 0. In Lua 5.1, 0/0 is NaN; `math.min(C, NaN)` returns `C` while `math.max(NaN, −C)` returns NaN (GK, Lua's comparisons), so depending on how the clamp is written the result is a silent full offset of +`C` or a NaN setpoint sent to `/control`. The sim draws weights 1 to 3 only (comfortsim §3.3).
**Today:** **wrong**: undefined.
**Proposal:** *automatic*: weights are integers 0 to 10 (a ranged property); 0 means excluded; a total fresh weight of 0 is "no fresh sensor"; the engine rejects any non-finite value before step 3.
**Sim:** could: draw weight 0 on some slots and all-zero on some trials; a `zero_weight_div` mutation trips I2 or I1.

### S35 One sensor against eight
**Evidence:** arithmetic: one sensor's error reaches the gap scaled by its weight share, 1/8 with eight equal sensors, all of it with one.
**Today:** silent; `tavg` exists whenever any one slot is fresh, so as slots expire (S12) the last one steers alone.
**Proposal:** *offered*: a "minimum fresh sensors" property, start **2 when three or more slots are configured, else 1**; below it the target is 0 and an event fires.
**Sim:** could: extend the `sensors` sweep with this minimum.

### S36 A source that is not a room: this driver, the stock Daikin driver, the ecobee's own reading
**Evidence:** the thermostat proxy offers its temperature as an output connection of class `TEMPERATURE_VALUE` (DW1), the same class a slot consumes; this driver also publishes `AVERAGE_TEMPERATURE` (§6). The stock cloud driver stays installed (D20) and reports the same thermostat's reading. ecobee lists the thermostat itself as a remote sensor of type "thermostat" (E1).
**Today:** silent.
**Risk:** own average fed back: a loop. Stock driver: the Daikin's sensor counted as a room, weakening the offset. ecobee's own reading: a downstairs hallway counted as an upstairs room.
**Proposal:** *automatic*: refuse this driver's own device as a source. *Offered*: a warning when a source is any thermostat proxy; the setup guide names the other two.
**Sim:** cannot.

### S37 A room leaves the zone (the attic gets its own unit)
**Evidence:** design §10 backlog; sim `attic` study.
**Today:** the include and exclude command and per-preset participation exist (§5, §6). Nothing detects it.
**Risk:** the Daikin chases a room another unit controls; with that unit cooling it hard, the offset swings the other way.
**Proposal:** *forbidden without a click*: exclusion is the dealer's; the setup guide says to exclude a room that gains its own equipment. S27's diagnostic may show it.
**Sim:** could: an attic with its own setpoint and capacity.

### S38 Night against day use; a preset changes the sensor set
**Evidence:** D16 and §5 (per-preset participation); sim occupancy biased by hour (comfortsim §3.1).
**Today:** at a preset change the target is sent at once with the current offset (§4.4 user_target), and new gap samples from the new set enter a window holding the old set's samples: the offset ramps over `W`. Correct, apart from S15 when the new set has no fresh member at first.
**Proposal:** *automatic*: as the contract, plus S15's step limit.
**Sim:** covered (presets); the `occupancy` study reports the ramp.

## F. Occupancy

### S39 Occupancy that never clears (pets, a fan, a stuck flag)
**Evidence:** occupied for 30 minutes after motion (E1, E2); a stuck "occupied" on the ecobee's own sensor through HomeKit, never fixed (HAF 684547). Pets triggering motion sensors: GK.
**Today:** silent; a permanently occupied room always counts, and under "only occupied" it alone may steer at night.
**Proposal:** *offered*: per-slot status "occupied continuously for N h" and an event at **24 h**; a per-slot property "ignore occupancy".
**Sim:** could: a `pet` draw (one room occupied always).

### S40 Occupancy that never sets
**Evidence:** an ecobee sensor whose occupancy capability did not appear at all (HAI #103717); a sensor facing a wall (GK).
**Today:** silent; that room counts only when nobody is anywhere (fallback).
**Proposal:** *offered*: status "no occupancy seen in 7 days".
**Sim:** could: a `blind` draw.

### S41 Occupancy that flaps
**Evidence:** ecobee latches for 30 min (E1), so it cannot flap fast. Presence sources planned later (Aqara through a bridge) may change state in seconds (assumed; GK for mmWave false triggers by fans and curtains).
**Today:** each change is a step in `tavg` under "only occupied".
**Proposal:** *automatic*: an occupancy change counts only after it has held **600 s** (for every source; harmless for ecobee).
**Sim:** could: a flapping source with dwell 10 to 120 s.

### S42 "Only occupied": a person walks between rooms
**Evidence:** D16, §5; ecobee's latch (E1).
**Today:** Room A 20.0 °C occupied alone, Room B 23.0, Room C 21.5. The person walks to B: both latched for 30 min (`tavg` 2150, gap −150), then A clears (2300, another −150). At one sample per 30 s in `W` = 900 s the mean moves 5 cC per sample: past the deadband in 3 min, the whole step in 15 min, writes paced by `P`. Within about 45 min the heat setpoint is 2 °C lower (−300 clamped to −200) and Navigator's temperature jumps 3 °C. ecobee's Follow Me avoids such jumps on purpose (secondary sources only).
**Risk:** designed behaviour, but large: the clamp is spent on following a person.
**Proposal:** *offered*: S15's step limit; the study compares "three times" with "only occupied"; the setup guide recommends "three times" until the study says otherwise.
**Sim:** covered (occupancy behaviours, `occupancy` study); add the step limit to it.

### S43 Occupancy source stale, or occupied while the temperature is stale
**Evidence:** §5 says nothing about the occupancy source's age.
**Today:** silent: an occupied flag that stops arriving latches forever; under "only occupied", an occupied slot with a stale temperature may block the "none occupied" fallback.
**Proposal:** *automatic*: occupancy older than `S` counts as unoccupied; "only occupied" means occupied among **fresh** slots, falling back to all fresh slots when that set is empty.
**Sim:** could: comfortsim models occupancy reports but not their staleness; add, and a `stale_occupied` mutation.

### S44 Every sensor gone
**Evidence:** §5, §4.4 step 3, I5.
**Today:** correct: offset to 0 within `W + P`, event, thermostat on its own reading. Combined with S35 and S15.
**Proposal:** *automatic*: as the contract.
**Sim:** covered (5% of trials have no sensors; outages; `no_failsafe` mutation).

## 1. Where the contract is silent or wrong, by risk to the house

1. **S34** weights summing to zero: division by zero, a NaN setpoint or a silent +`C` (wrong).
2. **S2, S3, S4, S5** no plausibility or scale rule: a placeholder or wrong-scale value holds the offset at the clamp for as long as it lasts (silent).
3. **S9, S10, S20** age measured by arrival: a dead sensor that is re-sent never goes stale (silent).
4. **S29** a room the equipment cannot reach holds the offset at the clamp indefinitely; one edge event only (silent).
5. **S15** smoothing does not apply on recovery or start: the first sample is the whole gap (wrong for its intent).
6. **S36** a source that is this driver or another thermostat (silent).
7. **S43** occupancy staleness and "only occupied" with stale temperatures (silent).
8. **S13, S14** restart ages, binding status and clock (silent).
9. **S35** one remaining sensor steers alone (silent).
10. **S24** humidity-adjusted readings and downstairs participation (silent; setup).
11. **S8** report-on-change ages out steady rooms (silent; may cause churn).
12. **S33** duplicate slots (silent).
13. **S27** register-coupled sensor, hunting (silent; Q6).
14. **S39 to S41** occupancy stuck, blind or flapping (silent).

## 2. Safeguards proposed for design §4 and §5

| # | Safeguard | Rows | Start |
|---|---|---|---|
| SG1 | Parse gate: only a finite number is a reading; anything else keeps the previous value and age (automatic) | S1, S2 | n/a |
| SG2 | Plausibility range after conversion (automatic exclusion) | S2, S3, S6 | 5.00 to 45.00 °C, property |
| SG3 | Explicit scale: bindings by named key; watches by a per-slot scale property (°C, °F, tenths °F) | S3, S4 | per slot |
| SG4 | Gross deviation from the thermostat's reading excludes (automatic) | S4, S5, S6 | 1000 cC |
| SG5 | Outlier flag: deviation from the median of the other fresh slots; auto-exclusion a property, off | S5, S26 | 400 cC |
| SG6 | Two ages per slot, since report and since change; liveness from the source when it exists | S8, S9, S20, S23 | `S` 1800 s |
| SG7 | Stuck detector: no change while others moved (offered; exclusion a property, off) | S9, S10, S17 | 6 h, 100 cC |
| SG8 | Rejoin hysteresis and event rate limit | S16, S18 | 2 reports ≥ 180 s apart; 1 event per slot per hour |
| SG9 | Offset step limit per offset write | S15, S38, S42 | 100 cC |
| SG10 | Minimum fresh sensors | S12, S35 | 2 with ≥ 3 slots, else 1 |
| SG11 | Integer weights 0 to 10; zero total is "no fresh sensor"; non-finite values rejected before the engine | S34 | 0 to 10 |
| SG12 | Source identity: own device refused, duplicates ignored, thermostat proxies warned | S33, S36 | n/a |
| SG13 | Sensor state persisted (value, report and change times); restored ages kept when the value matches | S13 | n/a |
| SG14 | Binding messages: unavailable is stale at once; last-known is not fresh; ages from the driver's clock, negative is unknown | S14 | n/a |
| SG15 | Source re-check at load and hourly; "source missing" status | S22 | 1 h |
| SG16 | Occupancy: stale is unoccupied; "only occupied" among fresh slots; 600 s hold; 24 h always-occupied and 7-day never-occupied flags | S39 to S43 | 600 s, 24 h, 7 d |
| SG17 | Clamp-saturation diagnostic naming the largest contributor | S26, S29, S31 | 2 h at clamp |
| SG18 | Per-slot calibration property and 7-day clamp share in status | S31, S24 | 0, ±300 cC |

New invariants for §4.5, judged by the sim: **I11** no reading outside SG2's range, or more than SG4's limit from the thermostat, enters `tavg`; **I12** a sensor that stopped measuring (world truth) leaves the average within `S` when it stops reporting, or within the stuck threshold when its value is re-sent with exclusion on; **I13** one offset write moves `applied` by at most the SG9 limit.

## 3. Simulation additions

- **World draws:** `resend` cloud (last value every 180 s, also after death); `low_noise` sensors (sd 0 to 2 cC); whole °F and 0.5 °C source quantization; `bad_value` placeholders (0 °C, −500.2 °F, 100 °C, correlated after an ecobee restart); `drift` before death; `flap`; `register`; `closed_room`; open-window cold steps; `feels_like`; zero weights; `pet`, `blind`, fast-flapping occupancy; occupancy staleness; sensor state across restarts; clock jumps; days-long cloud loss.
- **Mutations:** `zero_weight_div` (I1/I2), `no_plausibility` (I11), `age_by_report` with `resend` (I12), `no_step_limit` (I13), `forget_sensor_age` (I12 after restart), `stale_occupied` (I12 or comfort).
- **Study sweeps:** `outlier` (SG5 limit 200 to 800 cC, exclusion on/off, with sun); `quantization` (resolution × `S`, false stale count); `sensor_lag` (cloud delay 0 to 900 s × preset steps); `bias` (0 to 150 cC, clamp occupancy); extend `sensors` with SG10 and SG8, and `occupancy` with SG9; split `attic` and `safeguards` by heat and cool (S30).
- Parse and scale rows (S1, S3, S4, S6) are Lua unit tests with fuzz vectors, not GPU work.

## 4. Checks that need the real sensors or Composer

1. **K5/Q3** in Composer, one ecobee Remote Sensor: connection class; variables (names, ids, types); scale, resolution, and whether it follows the project scale; re-sends of unchanged values; poll period; online, battery or ecobee-connection variables; what it shows for "unknown", a deleted sensor, a disconnected ecobee, a Director restart.
2. A bound sensor's `VALUE_INITIALIZE` status and timestamp; does it answer `GET_SENSOR_VALUE`?
3. Downstairs ecobee: humidity adjustment on? Spare sensors in comfort settings, Follow Me, Smart Home/Away (Q5)? Does exclusion slow their reports?
4. Every upstairs sensor reporting steadily for 24 h (Q4).
5. All sensors beside the Daikin thermostat for an hour: each constant offset (SG18).
6. A steady night: longest time without a change per sensor (S8).
7. Occupancy per room over a day; pets (S39).

## 5. Not verified

- ecobee's support site: no article surfaced; battery death, recalibration and the cadence of non-participating sensors rest on TR only.
- ecobee's own meaning of −5002 and −5003 (only pyecobee names them); Follow Me and Smart Home/Away algorithms (secondary sources).
- Control4's ecobee drivers: no public documentation; the RTI driver store page needs a login (and is another platform).
- The year of C1; the epoch of the binding `TIMESTAMP` (DW2 is silent).
- That ecobee no longer issues developer keys (one comment in HAF 684547; Control4 uses its own key).
- Aqara presence: not researched (assumed).
