# Edge cases: the thermostat and its equipment (T-rows)

> **Status: research, 2026-12-18, issue #11, read-only.** Nothing here was tried on the house thermostat and no request went to the local network. The document lists what a Daikin One Touch, its equipment and the other things that write to it do over the life of the system. For each case it says what the contract ([`design.md`](design.md)) does as written today and proposes what is **automatic**, what is **offered** (a property, action or event the dealer acts on) and what is **forbidden without a click**. The default is to offer, not act (design §1.1). The coordinator moves each decision into the contract; until then these are proposals. Placeholders only: thermostat `10.0.2.180`, MAC `00:00:5E:00:53:D1`, host `daikinone-thermostat-0053d1.local`, name "Thermostat A".

## Sources

Every claim cites one of these. "Assumed" means no source was found.

| Key | Source |
|---|---|
| LA | Daikin One Local API page, read 2026-12-18 at `daikincomfort.com/dakin-one-local-api`. The `daikinone.com/openapi/local-api/` URL returned an empty page to the fetch tool, so this is the same reference served from Daikin's other site. |
| OA | Daikin Open API (cloud) page, `daikincomfort.com/dakin-one-open-api`. Cloud evidence only: it shows how the thermostat behaves when written through the cloud, not through the Local API. |
| HO | *Daikin One+ and Touch homeowner menu outline*, v3.9 software, unitary (`daikin-one-unitary-homeowner-settings-outline.pdf`), and its VRV/mini-split twin. v3.9 predates the Local API toggle. |
| TRC | *Daikin One Touch Smart Thermostat*, training module TRC-10 (`daikinonetouchinstallationguide.pdf`), cited by page. |
| HA | `saxonthebeach908/ha-daikin-one-local` (Home Assistant, Local API, tested on firmware 4.1.6), cited by file and line. |
| HB | `weijianw/homebridge-daikin-one-local` (Homebridge, Local API, One Touch on a FIT heat pump). |
| HBO | `jeffschubert/homebridge-daikin-oneplus` (cloud and local transports, with mDNS follow). |
| SKY | `apetrycki/daikinskyport` (Home Assistant, cloud), code and issues. |
| U10444 | `spongebobmoviept-lab/daikin-one-local-control4`, README only. The driver is encrypted and was not read. |
| C4F | c4forums topic 39019, the stock Chowmain Daikin One+ driver. The page returned 403, so this rests on a search engine's summary. |
| §2.1 | The contract's own measurements, firmware 4.1.6. |

## 1. Identity, discovery, firmware

### T1 Thermostat replaced (new unit, new MAC)
- **Evidence:** identity is the TXT `mac` (design §3.1 DF3). A new unit ships with the Local API off [LA, "Enabling"].
- **Contract today:** DF4 looks only for the pinned MAC, so the driver never follows. The new unit shows in Found Thermostats once its API is on (P13 says whether it announces before that). The contract says nothing about engine state on a new pick. The persisted `written`, `prev` and `pending` belong to the old unit. At the first poll, §4.4 step 2 compares the new unit's setpoints with them, reports a manual change and moves the person's targets by the difference.
- **Risk:** on replacement day the targets jump by an arbitrary amount, with a false "manual override".
- **Proposal: forbidden without a click** (the pick is the click). Picking a different MAC resets `written`, `prev`, `pending`, `applied` and `dirty`. It keeps the person's targets and the override flag (they belong to Control4, not to step 1). It treats the first poll as a reconnect, then sends the targets.
- **Probe:** none. **Sim:** could. World event `replace` (setpoints jump to defaults, persisted state kept); mutation `repin_keeps_written` trips I7.

### T2 Another thermostat answers at the pinned address (two swapped leases, or a new unit took the old one)
- **Evidence:** `GET /` and `/query/info` carry no MAC (§2.1). The name is picked from a short list (main room, upstairs, downstairs, hallway, bedroom, kitchen, other) [HO, Settings > thermostat > name], so two units can share a name.
- **Contract today:** **wrong.** DF4 starts only after three failed polls. Here every poll succeeds, so the driver keeps polling and writing to the other unit. Its setpoints are adopted as a person's change (D10). DF7 says duplicates go undetected.
- **Risk:** highest of all. Control4 silently drives the other floor's equipment, and its targets take that unit's values.
- **Proposal: automatic stop, no automatic act.** Check every announcement heard (every 2 to 3 min [LA]) and every answer to the driver's own questions. If the pinned MAC is announced at another address, or the polled address is announced with another MAC, writes stop at once: read-only, with the status "identity in doubt". DF4's confirm-and-move runs only once the pinned address stops answering; while it answers, the driver stays read-only until the dealer picks the row again (as built; whether a swap should heal by itself is open, #55). A change of `name` between polls also suspends writes until an mDNS answer confirms the MAC at that address. The unit at the old address is never adopted.
- **Probe:** P13: a direct question is needed for a quick check. **Sim:** not in comfortsim, because identity lies outside the engine. It belongs in the discovery module's fixture tests (a swap trace).

### T3 Renamed at the wall or in the app
- **Evidence:** the name is editable [HO]. The mDNS instance is `<name>._http._tcp.local` (§2.1). An mDNS responder renames an instance whose name collides (RFC 6762 §9). That this firmware does so is **assumed**.
- **Contract today:** DF3 never uses the name as identity, and DF5 cleans the text. Two units with one name show two identical rows.
- **Risk:** low, a confusing list.
- **Proposal: automatic.** The row label follows the latest name and also shows the last three MAC bytes (`53:D1`-style). The wall shows the full MAC under Settings > thermostat > wifi address [HO], so the dealer can match rows.
- **Probe:** P13 (TXT after a rename). **Sim:** n/a.

### T4 TXT values not in the form Daikin's page shows
- **Evidence:** measured `model=ONETOUCH`, `brand=DK` (§2.1). The page lists lowercase `onetouch`, and `daikin`, `amana` or `goodman` for the brand [LA]. HBO lowercases the MAC and requires only `mac`, `model` and `api_ver` (`src/localDiscovery.ts` L44–46). It compares models case-insensitively (`src/deviceIdentity.ts` L4–6).
- **Contract today:** **silent or ambiguous.** DF1 keeps answers "in Daikin's form". Read against the page's values, that filter drops the real thermostat.
- **Risk:** discovery finds nothing, today or after a firmware update changes case.
- **Proposal: automatic.** Require the four keys. `mac` must parse as six hex bytes, whatever the case or separator, and is normalised to 12 lowercase hex digits. `api_ver` must be an integer. `model` and `brand` are compared case-insensitively and used only for display.
- **Probe:** P13. **Sim:** n/a (discovery fixture: both casings).

### T5 Firmware update, applied by the thermostat itself
- **Evidence:** once Wi-Fi is set up, the thermostat checks for and installs updates by itself [TRC p.37]. The owner can also check for updates [HO, Settings > thermostat]. Daikin tells users to update before turning the API on [LA].
- **Contract today:** **silent.** §3 asks for a defensive client. Nothing covers a new `api_ver`, a renamed field, or the toggle being reset.
- **Risk:** an unannounced reboot (T11). Also possible: a changed `api_ver`, fields or port (T6), or the Local API switched back off (T7). The last is unknown.
- **Proposal: automatic report; writes stop without a click.** `firmware` and `api_ver` show in status, and a change is logged and fires an event. If `api_ver` is not 1, reads continue as long as `/query/info` still parses with every required key, but writes stop until a click ("Accept API version N"). A missing required key means "API changed", handled like offline.
- **Probe:** new **P16**. **Sim:** n/a.

### T6 The port changes (80 or 8081)
- **Evidence:** measured 80 (§2.1). The page's examples give both 8081 and no port [LA]. HA and HB take the advertised port (HA `config_flow.py` L55; HB README L28).
- **Contract today:** **silent.** DF2 stores the port, but DF4 follows only "another address".
- **Risk:** the driver stays offline for good after an update that moves the port, even though the new port is announced.
- **Proposal: automatic.** The pin is the pair (address, port). A change of either for the pinned MAC is followed after the DF2 check. A typed port wins (DF6).
- **Probe:** none. **Sim:** n/a.

### T7 Local API switched off at the wall
- **Evidence:** it is off by default and can be turned on only at the thermostat, not from the app [LA].
- **Contract today:** offline after three polls (§7), then DF4 listens. P13 says whether the unit still announces.
- **Risk:** the dealer chases a network fault when the cause is a toggle.
- **Proposal: automatic diagnosis.** If the pinned MAC is still announced at the same address while HTTP is refused, the status reads "on the network, Local API not answering: Settings > Wi-Fi > Local API".
- **Probe:** P13. **Sim:** covered as a reachability drop (comfortsim §3.2).

### T8 Factory reset
- **Evidence:** the setup options include a factory reset [TRC, "Begin set-up" slide]. Afterwards the Local API is off (the default [LA]). That Wi-Fi, name, units, deadband, limits and schedule also return to defaults is **assumed**.
- **Contract today:** offline (T7). When the API comes back, step 2 runs against the persisted `written` and adopts the default setpoints as the person's change.
- **Risk:** targets silently jump to the factory values, with an override.
- **Proposal: offered.** Any change seen at the first poll after more than 10 min offline is reported as "changed while offline" (event and status). The action "Send Control4 targets" restores the targets in one click. The driver never restores by itself (D10).
- **Probe:** none (destructive). **Sim:** could. World event `reset_defaults` during an outage, judged by exactly one manual-change report and no write-back.

### T9 Record lifetime, announce interval, goodbye
- **Evidence:** records carry a 120 s TTL and are repeated every 2 to 3 min. A goodbye (TTL 0) goes out at a graceful shutdown. Daikin says to treat a service as gone once its TTL passes unseen [LA].
- **Contract today:** **silent.** DF1 keeps the list current but gives no ageing rule.
- **Risk:** following the TTL strictly makes the list flap (180 s between repeats against a 120 s TTL). A goodbye during an update reboot would drop the pinned row.
- **Proposal: automatic.** An unpinned row ages out after three TTLs unseen. The pinned row is never removed by ageing or a goodbye; it shows "not announced since …". A goodbye for the pinned MAC is logged and does not by itself mark the unit offline. A goodbye removes the unpinned row it names; when several rows share that name it removes none, since it does not say which.
- **Probe:** P13 (the real interval). **Sim:** n/a.

### T10 One thermostat picked by two instances
- **Evidence:** DF7. Each engine sees the other's offset writes as a person's change (§4.4 step 2) and adds them to its own targets.
- **Contract today:** DF7 calls this undetected and leaves it to the manual.
- **Risk:** high. The targets ratchet by one offset per `P` until they hit the limits.
- **Proposal: automatic,** through the fight detector (T25).
- **Sim:** could, `second_engine` (T25).

## 2. Reachability and life events

### T11 Thermostat restart (menu, update, brown-out)
- **Evidence:** right after a restart, `spaceTemp` and `spaceHum` read 255 until the sensors are read (HA `coordinator.py` L38–55). The cloud API shows the same 255 marker, plus 32767, for one poll at a time several times a week (SKY #173).
- **Contract today:** **silent.** §4.1 converts with no range check, and §4.4 step 3 adds a gap sample of 255 °C − `tavg`. What the setpoints read in that window is unknown.
- **Risk:** high. One sample skews `rmean` over `W` to the clamp, and an offset write of ±`C` follows when `P` allows. Navigator shows 255 % humidity. If the setpoints also read a marker, step 2 adopts it as the person's targets.
- **Proposal: automatic.** A reading outside plausible bounds counts as absent: `spaceTemp` outside 0 to 50 °C, `spaceHum` outside 0 to 100, or exactly 255. It adds no gap sample, and Navigator keeps the last value, marked stale. A poll whose setpoints fall outside the reported limits, or whose limits are implausible, is not used for step 2 or for writing: the engine stays unsynced.
- **Probe:** new **P17**. **Sim:** could. World `reboot_sentinel` (255 for 1 to 5 polls after a thermostat restart, 0 to 2 a day); mutation `no_plausibility`; new counter `sentinel_writes`, which must be 0.

### T12 Wi-Fi loss
- **Evidence:** comfortsim §3.2. HB keeps the last reading for an hour (`src/platform.ts` L55–63).
- **Contract today:** handled: §7, I4, DF4.
- **Risk:** low.
- **Proposal:** as written.
- **Sim:** covered.

### T13 Power cut to the house
- **Evidence:** the thermostat sets its clock from the internet only [TRC p.37; HO, date & time]. When power returns, the equipment holds off its compressor (`state` 6 and 7 [LA]).
- **Contract today:** start (§4.4) plus offline; I4 means a read comes first.
- **Risk:** low. The thermostat may come back after the driver; that is handled. Its clock matters only if its schedule is on (T16).
- **Proposal:** as written, plus T11's plausibility check.
- **Sim:** could. A correlated event `power_cut`: driver restart, thermostat unreachable for 1 to 10 min, then the T11 markers.

### T14 Address change, reused old address, subnet move
- **Evidence:** DF4 and DF5. Something else that later answers at the old address returns non-JSON or a 404 (**assumed**).
- **Contract today:** DF4 follows within one announce period. A thermostat on another subnet is not followed.
- **Risk:** low, provided an unparseable answer counts as a failed poll.
- **Proposal: automatic.** A parse failure counts as a failed poll. Nothing is ever written to an address whose last `GET /` did not match (T2). A subnet move takes a new pick (offered: the list shows the unit if multicast reaches it).
- **Sim:** n/a (discovery fixture).

## 3. Its own behaviours and other writers

### T15 Schedule left on; a hold that expires
- **Evidence:**
  - The schedule runs up to 6 events a day. A change made while it runs lasts until the next event, or for 1, 2, 4 or 8 h [HO, schedule > override duration].
  - A change at the wall or in the app pauses the schedule, which resumes at the next event (HBO #3, #7).
  - Schedule times fall on a 15-min grid (SKY `daikinskyport.py` L630).
  - Through the cloud, a setpoint write turns the schedule off [OA].
- **Contract today:** D4 has the owner turn the schedule off. §9 leaves P4 to say how the driver notices it coming back. Step 2 turns every schedule step into a person's change.
- **Risk:** high if the schedule is on. Each step and each hold expiry is adopted into the Control4 targets with an override, so the two schedules overwrite each other every day. The API shows no schedule [LA].
- **Proposal: automatic detection, offered fix.** Tag a change as "looks like the thermostat's schedule" when it moves both setpoints at once, does not follow a driver write, and lands within one poll of a quarter hour. Two tags at the same time of day raise "the thermostat's schedule seems on: Settings > schedule > off". The change is still applied (D10).
- **Probe:** P4. **Sim:** partly covered (comfortsim §3.2, own schedule). Add a `schedule_hold` world (a wall press during a schedule becomes a hold that ends after 1, 2, 4 or 8 h or at the next event) and a counter `schedule_adopted` for this row's detector.

### T16 Away and geofencing at the thermostat
- **Evidence:**
  - Away has its own heat and cool setpoints and a "receive geofencing events" box [HO, away].
  - In the cloud, Away outranks the schedule, and a setpoint write ends Away [OA].
  - The cloud fields are `geofencingAway`, `hspAway` and `cspAway` (SKY `API_info.md` L135, L256–260). The cloud's "active" setpoints have been seen to differ from the ones in force on a One Touch (SKY #152).
  - The Local API shows nothing about Away [LA].
- **Contract today:** **silent** beyond §7 ("indistinguishable").
- **Risk:** medium to high. Entering Away moves the setpoints (adopted), and leaving it moves them back (adopted again). The net is right only if both moves are seen and no write falls between them. If the Local API behaves like the cloud, an offset write during Away ends it. It is unknown whether `/query/info` even shows the Away setpoints.
- **Proposal: offered.** The manual says to turn geofencing and Away off at the thermostat: Control4 owns Away (D4). The log tags a jump of both setpoints to the same pair, seen again later, as "thermostat Away?".
- **Probe:** new **P18**. **Sim:** could. An `away_toggle` world (both setpoints jump to a fixed pair and back), judged by target drift after the return being within `tol`.

### T17 Utility demand response
- **Evidence:** in an event the thermostat offsets heat by −1 to −7 °F and cool by +1 to +7 °F, or uses fixed setpoints (50 to 90 °F). It works only where the utility supports it [HO, energy > demand response].
- **Contract today:** **silent.**
- **Risk:** medium. The event's start and end are each adopted as a person's change. Driver writes during an event may be refused (loop, T21) or end the event: unknown.
- **Proposal: offered.** P19 records whether it is enabled; the manual leaves the choice to the owner. Patterned changes are tagged as in T15.
- **Probe:** P19. **Sim:** could, `dr_event` (as `away_toggle`, with an offset).

### T18 The Daikin app and voice assistants
- **Evidence:** the One Home app, Alexa and Google [TRC p.71]. They write through the cloud, and cloud writes end the schedule and Away [OA].
- **Contract today:** a manual change (D10, §7, Q9).
- **Risk:** low. It is correct under D10, apart from T19.
- **Proposal:** as written. The event says "changed outside Control4", not "at the wall".
- **Probe:** P10. **Sim:** covered (another writer).

### T19 A person at the wall sets an absolute value against a shifted display
- **Evidence:** §4.6. Someone who wants 72 °F while the display shows 74 °F (offset +2) sets 72, and the target becomes 70.
- **Contract today:** the owner was told (§4.6). D10 adopts the change relatively.
- **Risk:** medium: comfort and confusion, not equipment.
- **Proposal: offered.** The `DEVICE_*_SETPOINT` variables and the status line show "wall shows X (offset Y)". The manual explains it.
- **Sim:** covered (presses relative to the display). Could add a person who sets absolute values, to measure the comfort cost.

### T20 Coexistence with the stock cloud driver until cut-over
- **Evidence:** the stock driver is cloud-based, sponsored by Daikin, and offers schedule enable/disable, setpoints and fan [C4F]. The cloud limits are one poll per 3 min and 15 s to confirm [OA].
- **Contract today:** D20 keeps it installed; its writes are manual changes (§7).
- **Risk:** medium. Its programming or presets write through the cloud and are adopted. Its "schedule enable" turns the Daikin schedule back on (T15). Navigator shows two thermostats that disagree: the stock one shows the shifted setpoints.
- **Proposal: offered.** A cut-over checklist: before G2, move its programming and scheduled presets off it, and use no schedule command on it. The driver reports changes it did not make.
- **Probe:** P10. **Sim:** covered (another writer).

### T21 A write the thermostat does not take
- **Evidence:**
  - The wall has a 4-digit PIN lock [HO, display > lock]. Whether it blocks the Local API is unknown.
  - Refusals come back as `{error: true, reason}`, and values outside the limits or the auto delta are invalid [LA].
  - HB treats "Too many requests" as a 10 s cooldown and never replays the write (`src/daikinClient.ts` L80–85, test L227–243). That the device sends it is shown only by the plugin's test.
  - VRV master control and DR events restrict writes [OA; HO].
- **Contract today:** **wrong (unbounded).** A lost write sets `dirty` and is sent again at the next poll, without limit; `write_failed` does the same. `error: true` is not defined.
- **Risk:** high. A write that is never taken is re-sent every poll plus `G`, about every 90 s, for good. Each one logs "write lost" and may trip rate limits.
- **Proposal: automatic.**
  - An `error: true` answer is a refusal, not a failure. The reason is logged, and the same values are not sent again until something changes (targets, mode, limits, delta).
  - After three lost writes of the same values, re-sending stops and the status reads "the thermostat is not accepting writes". Retries back off to 5, 15, then 60 min.
- **Probe:** new **P20**; P5 extended (the answer to a write outside the limits or the delta). **Sim:** could. World `refuse_writes`: lock or DR windows where HTTP succeeds but nothing is applied, or an error comes back. New invariant **I11**, "re-sends of the same values are bounded", tripped by mutation `unbounded_resend`.

### T22 Other local clients
- **Evidence:**
  - The open-source local clients poll every 15 to 30 s (HA `const.py` L5; HB README L30).
  - A third-party encrypted Control4 driver claims local control over UDP 10444 [U10444 L3–4].
  - Daikin's page lists an older Control4 driver download [LA].
- **Contract today:** §7 and Q9.
- **Risk:** low for clients that only read (load: T24). Writers are D10 changes. A client that also shifts setpoints is T25.
- **Proposal:** the manual names them. P11 covers UDP 10444.
- **Sim:** covered.

### T23 Settings changed by other writers (`tempUnits`, `setpointDelta`)
- **Evidence:** both can be written through `/settings` by anyone [LA] and changed at the wall [HO].
- **Contract today:** read at every poll (delta), but the grid does not follow (T26).
- **Risk:** see T26 and T27.
- **Proposal: automatic.** A change to either is logged as its own event. The driver never writes `/settings` (D21).
- **Sim:** see T26.

### T24 Request floods and the poll rate
- **Evidence:**
  - The local clients send one request at a time (HA `api.py` L21–22; HB `src/daikinClient.ts` L18–22), space writes at least 3 s apart (HB L74–76), and time out after 5 to 10 s (HB L13–14; HA `api.py` L31).
  - Measured latency is 15 to 90 ms (§2.1).
- **Contract today:** D11 sets 30 s plus one poll 3 s after a write. §6 has a "poll now" command. Nothing limits concurrency or bursts.
- **Risk:** medium. Programming that fires "poll now" or bursts of target changes (a scene) can flood a small embedded server, on top of the other clients' polls.
- **Proposal: automatic.** One request in flight; at least 1 s between requests and 3 s between writes. "Poll now" folds into the next slot, and target changes within 2 s become one write. A slow thermostat gets backoff, not retries.
- **Probe:** P8 extended (how it answers under overload: HTTP 429, an error, or a stall). **Sim:** could. A `rate_limit` world that refuses requests closer than 3 s apart, judged by I11.

### T25 A writer that fights (a second engine, DR, a schedule)
- **Evidence:** follows from §4.4 step 2: every change the driver did not make is added to the targets.
- **Contract today:** **silent.**
- **Risk:** high with two engines (unbounded drift, T10); medium otherwise.
- **Proposal: automatic suspend, offered resume.** Offset writes are suspended (the offset is held, not withdrawn) when either holds:
  - more than four manual changes in an hour;
  - a manual change equal to ±`applied` within `P` of a driver write.

  The status reads "another writer is changing the setpoints". Adoption continues (D10), and offset writing resumes on a click.
- **Sim:** could. `second_engine` (two engines on one thermostat), with a `drift` counter: the target movement not traced to a person.

## 4. Units, grid, limits, delta

### T26 Display units changed at the wall (°F and °C)
- **Evidence:**
  - Units can be changed at the wall [HO, display > degree units].
  - With °F the setpoints sit on whole °F (§2.1; HA `climate.py` L3–6).
  - The cloud page says the thermostat's display rounds to 0.5 °C [OA], presumably with °C display.
- **Contract today:** **wrong for a live change.** `R` and `tol` are Composer settings chosen by P3 (§4.2), and nothing follows `tempUnits`.
- **Risk:** high. After a flip, a write of 22.2 °C may land as 22.0 or 22.5, outside `tol`. Step 2 then reports a manual change after every driver write and moves the targets by the rounding: I7 in real life (comfortsim's `grid_mismatch`).
- **Proposal: automatic.** The grid follows `tempUnits` at every poll: 0 means whole °F, 1 means 0.5 °C (pending P15). `tol` is set per grid, and the Composer `R` becomes an override. A flip is logged and starts no write.
- **Probe:** new **P15**. **Sim:** could. World `unit_flip` mid-trial; mutation `static_grid` trips I7.

### T27 `setpointDelta`: its unit and its changes
- **Evidence:**
  - It reads 2 with °F display (§2.1).
  - The wall offers a setpoint deadband of 2 to 9 °F or 1 to 5 °C, in 1 °F or 0.5 °C steps [HO, humidity > temperature setpoint deadband].
  - The cloud gives the minimum delta in 0.5 °C steps [OA].
  - Read as °F, 2 would be 1.1 °C.
- **Contract today:** delta is taken as °C (§4.4 send, §2.1).
- **Risk:** medium. If the device means °F, the driver keeps a wider gap than needed: the cool setpoint is raised up to 0.9 °C beyond the person's target, and I2 can fail. If the device means °C but the driver reads °F, writes in auto are refused (T21).
- **Proposal: automatic.** Parse as °C, as the page says, until P14 answers. Never write it (D21).
- **Probe:** new **P14**. **Sim:** covered (delta drawn from 100 to 300 cC).

### T28 Setpoints at a limit: rounding after the clamp
- **Evidence:** limits come in tenths of °C: the page's example is 32.2 [LA], which is 90 °F rounded. By §4.1's whole-°F `rgrid`, 3220 becomes 90 °F, which is 3222 cC: above the reported 3220.
- **Contract today:** **wrong.** §4.4 send rounds after clamping, and I1 requires values inside the limits. comfortsim §3.2 draws limits of 10 to 30 and 15 to 35 °C, all exact whole °F, so the study never meets the case.
- **Risk:** medium. The thermostat refuses (T21 loop) or clamps. I1 holds in the simulation and fails on the device.
- **Proposal: automatic** (a contract fix). At a limit, round inward to the grid point at or inside it, comparing within `tol`. In auto, if neither adjustment fits, send nothing and report it.
- **Probe:** P5 extended (a write exactly at a limit, and 0.1 beyond it). **Sim:** could. Draw limits as whole °F reported to 0.1 °C; mutation `round_after_clamp`, today's text, trips I1.

### T29 Limits or available modes changed (dealer, equipment added)
- **Evidence:** the limits and `availableModes` are read-only and reported by the thermostat [LA]. Emergency heat appears when the system is a heat pump with another heat source [HO, system mode]. Dealer settings sit behind an installer code [TRC p.57].
- **Contract today:** limits come from the last poll (§4.4), modes from `availableModes` (§6), and K4 covers dynamic capabilities.
- **Risk:** low to medium. A target outside the new limits is clamped at send, so Navigator shows a target that cannot be reached.
- **Proposal: automatic.** Limits and modes follow the poll and go to the proxy (K4). The targets are kept and shown as "limited to X". A mode Control4 asks for that is not in `availableModes` is refused locally.
- **Sim:** could, with limits changing mid-trial.

## 5. Equipment and states

### T30 Emergency heat (mode 4)
- **Evidence:** it appears on heat pumps with an auxiliary source and runs that source directly [TRC p.42; LA].
- **Contract today:** passes through (§6). The simulation treats it as heat (comfortsim §3.1).
- **Risk:** medium, in cost: the offset then acts on resistance heat.
- **Proposal: automatic,** as heat with T31's step cap. An offered property, "Offset in emergency heat", lets the dealer turn the offset off in this mode.
- **Sim:** see T31.

### T31 Auxiliary heat (`state` 8) started by an offset step

*Superseded by D38 (2026-12-28): auxiliary heat may run, and there is no upward step cap.*
- **Evidence:** auxiliary heat starts when the room falls a set amount below the heat setpoint: by default 3 °F (adjustable from 7 to 3). It is also locked out by outdoor temperature (auxiliary default 50 °F, heat pump 15 °F) [TRC p.44, "Aux Heat Control"]. `state` 8 means auxiliary heat [LA].
- **Contract today:** **silent.** `C` is 200 cC (3.6 °F) with no step limit, so one offset write can raise the heat setpoint by 3.6 °F at once.
- **Risk:** high, in cost. Each upward step in cold weather can start resistance heat, unseen by the person.
- **Proposal: automatic.** In heat and emergency heat, an upward offset change per write is capped at `U` (start at 55 cC, 1 °F, below the default differential). The offset climbs over several `P`. Downward steps are not capped.
- **Probe:** P19 (record the auxiliary source and its differential, read only). **Sim:** could. `aux_stage`: auxiliary heat starts when setpoint − `tstat` ≥ a drawn differential of 167 to 389 cC; metric: minutes of auxiliary heat. The study compares values of `U`.

### T32 Dehumidification overcool (`state` 2)
- **Evidence:** `state` 2 [LA]. Overcool to dehumidify is allowed by 0 to 3 °F (0 to 1.5 °C), with a dehumidify target of 35 to 75 % [HO, humidity].
- **Contract today:** the state is mapped (§6); nothing more.
- **Risk:** low to medium. A negative offset and the overcool add up in cool, so the house runs colder than either alone. The offset logic is unaffected, because it works on `tstat` − `tavg`, not on the error.
- **Proposal: automatic.** Show "cooling (dehumidifying)" where the proxy allows it, cooling otherwise. Explain it in the manual.
- **As built (#92):** the proxy declares Dehumidify, so `state` 2 shows as Dehumidify.
- **Sim:** cannot (no humidity model).

### T33 Waiting states (6, 7) and compressor delay
- **Evidence:** [LA]. The open-source clients map them to idle (HA `climate.py` L68–77; HBO `src/localTransport.ts` L67–76).
- **Contract today:** the mapping is not given.
- **Risk:** low.
- **Proposal: automatic.** Show idle, with "waiting" in the extras. Never read it as a fault.
- **As built (#92):** no extras in v1, so "waiting" is the Navigator message when nothing more pressing is shown.
- **Sim:** covered (comfortsim §3.2 reports waiting).

### T34 Defrost, equipment faults, lockouts
- **Evidence:** the Local API's states include no defrost or fault value [LA]. The cloud exposes fault codes (SKY `daikinskyport.py` L523–533). Alerts and an error history show at the wall [TRC p.7, p.46].
- **Contract today:** **silent.**
- **Risk:** low for the engine. The offset is relative and clamped, so nothing winds up. A fault stays invisible to Control4.
- **Proposal:** nothing automatic. The manual points to the wall and the app.
- **Sim:** cannot.

### T35 `state` 0 and values outside the list
- **Evidence:** the page's example shows `state` 0, which is not in its list [LA]; P11. HA shows unknown values as nothing (`climate.py` L171).
- **Contract today:** P11.
- **Risk:** low.
- **Proposal: automatic.** Any value outside 1 to 8 is "unknown", logged once, and never mapped to idle or off.
- **Sim:** n/a.

### T36 Fan modes
- **Evidence:** `fan` 0 is auto (runs with the equipment), 1 is on, 2 is circulate on its schedule [LA; HA `const.py` L17–19]. `fanState` read 0 while cooling on 4.1.6 (HA `climate.py` L221–222).
- **Contract today:** **silent.** §6 lists HVAC modes but not fan modes. D21 allows `fan`, a documented key.
- **Risk:** low.
- **Proposal: automatic.** Auto, On and Circulate map to 0, 1 and 2 and are sent only when Control4 asks. `fanState` is not used.
- **Revisited (#92):** the fan running is shown: On when `fanState` is 1 or `state` calls for heat, cool, aux heat or the fan, since `fanState` read 0 while the owner's Fit called for heat.
- **Sim:** n/a.

### T37 Mode changed at the wall while an offset is applied
- **Evidence:** the poll carries `mode`. In auto the device keeps the delta and may move the other setpoint (P12).
- **Contract today:**
  - Steps 2 to 4 run in every mode.
  - In off, nothing is written and the shifted setpoints stay in the thermostat; on leaving off, step 4 writes if the gap moved.
  - Between heat and cool nothing is needed: the offset has the same sign for both setpoints.
  - Into auto, a setpoint the device moves to keep the delta is adopted as a manual change.
- **Risk:** low to medium. Entering auto can move the person's other target.
- **Proposal: automatic,** as written. A change in the same poll as a switch into auto, equal to the delta push, is labelled "moved by the thermostat for auto" in the event (and still adopted).
- **Probe:** P12. **Sim:** covered (both answers to the delta question).

### T38 The thermostat's own remote sensors
- **Evidence:** the thermostat takes up to 8 Daikin remote sensors, with an "include thermostat" option [HO, equipment > remote sensors]. HA's README says `spaceTemp` includes their average (L22; the integration's statement, not Daikin's).
- **Contract today:** **silent.** `tstat` is treated as the hallway reading.
- **Risk:** medium. With Daikin sensors fitted, the driver averages an average. Adding or removing one steps `tstat`, and the gap with it.
- **Proposal: offered.** The manual says the Control4 sensors replace Daikin remote sensors; P19 records what is fitted. A step of more than 1 °C in `spaceTemp` between polls is logged.
- **Sim:** could, with a world `tstat_step`.

### T39 The thermostat's clock, daylight saving, time zone
- **Evidence:** the date and time come from the internet when Wi-Fi is connected [TRC p.37]; the time zone is picked from a list [HO].
- **Contract today:** the driver uses its own clock (§4.1).
- **Risk:** low under D4. With the schedule on, a wrong clock after an outage without internet runs its events at the wrong hours (T15). DST in the driver is on the K side.
- **Proposal:** none beyond T15.
- **Sim:** n/a.

## 6. Security and answers

### T40 No authentication
- **Evidence:** plain HTTP with no authentication [LA]; HB's README warns the same (L42). A form-encoded POST is a CORS "simple request", so any web page open on the LAN can send `/control` with no preflight. That rests on the browser's fetch rules; it is **assumed** for this device and untested.
- **Contract today:** §9: the VLAN is the owner's call; answers are parsed defensively.
- **Risk:** medium. Anything on the LAN can change the mode, setpoints, units or deadband, and the driver adopts it (D10).
- **Proposal: offered.** The manual recommends an ACL that lets only the controller (and the owner's tools) reach port 80 on the thermostat. Settings changes are logged (T23).
- **Sim:** n/a.

### T41 Answer forms of a write
- **Evidence:** the page documents `{error: false}` for a success [LA]. HA and HB see an empty 200 (HA `api.py` L35; HB `src/daikinClient.ts` L31–36). HB accepts 0.11 °C as confirmation (L96).
- **Contract today:** P5.
- **Risk:** low to medium. Treating an empty body as a failure feeds T21.
- **Proposal: automatic.** An empty 2xx or `{error: false}` means accepted. `{error: true}` means refused (T21). Anything else is `write_failed`. The poll still confirms (§4.4).
- **Sim:** could, with the answer form drawn per trial.

## 7. Summary

### 7.1 Rows where the contract is silent or wrong, by risk
1. **T2**: a swapped or replacement unit answering at the pinned address is never detected (DF4 waits for failed polls). The driver writes to the wrong equipment.
2. **T21**: writes the thermostat never takes are re-sent forever (§4.4 `dirty`); `error: true` is undefined.
3. **T11**: the 255 markers after a restart enter the gap; the offset goes to the clamp and setpoint markers could be adopted as targets.
4. **T26**: a unit change at the wall leaves `R` and `tol` static, so false manual changes move the targets after every write (I7).
5. **T31**: an upward offset step larger than the auxiliary differential starts resistance heat; there is no step cap.
6. **T25 / T10**: two engines or a fighting writer ratchet the targets without bound; there is no fight detector.
7. **T15 / T16 / T17**: schedule, hold expiry, Away and DR are adopted as the person's targets; a driver write may end Away.
8. **T1**: a new pick keeps the old unit's `written` and reports a false manual change.
9. **T28**: `rgrid` after the clamp lands outside the limits on a °F grid; I1 is wrong on the device and blind in the simulation.
10. **T8**: a factory reset's defaults are adopted silently.
11. **T4**: DF1's "Daikin's form" could filter out the real thermostat (`ONETOUCH` / `DK`).
12. **T6**: a port change is not followed.
13. **T5**: no rule for a new `api_ver`.
14. **T27**: the unit of `setpointDelta` is unconfirmed.
15. **T38**: the thermostat's own sensor averaging is ignored.
16. **T9**: no ageing rule; the TTL against the announce interval makes the list flap.
17. **T24**: no concurrency or burst limit; "poll now" is uncapped.
18. **T36**: fan modes are missing from §6.
19. **T35**, **T33**, **T32**: state mapping.

### 7.2 New probe items (all with the owner at the thermostat; the reads are GET-only)
- **P14**: set the deadband at the wall to 3 °F, read `setpointDelta`; then 4 °F, read again (T27).
- **P15**: with Celsius display, write a setpoint off the 0.5 °C grid and read it back; then switch back to Fahrenheit (T26).
- **P16**: after a restart from the menu, and after the next firmware update when one comes: is the Local API still on, on the same port, with the same TXT keys (T5, T6)?
- **P17**: restart from the menu while the probe reads `/query/info` every 2 s for 3 min. Record the markers and whether the setpoints and mode survive (T11).
- **P18**: with the schedule off, set Away at the wall. What does `/query/info` show? Does a local setpoint write end Away (T16)?
- **P19**: an inventory read at the wall, no writes: demand response on or off, remote sensors, auxiliary heat source and its differential, lock PIN set (T17, T31, T38).
- **P20**: with the screen locked, does `/control` apply, and what does it answer (T21)?
- Extended: **P5** (the answer to a write outside the limits or the delta, and exactly at a limit: T21, T28); **P8** (the answer under overload: T24); **P13** (the real announce interval and goodbye: T9).

### 7.3 New simulation scenarios and mutations
- Worlds: `refuse_writes` and `rate_limit` (T21, T24), `reboot_sentinel` (T11), `unit_flip` (T26), `schedule_hold` (T15), `away_toggle` and `dr_event` (T16, T17), `second_engine` (T10, T25), `aux_stage` (T31), `replace` and `reset_defaults` (T1, T8), `power_cut` (T13), `tstat_step` (T38), limits as whole °F reported to 0.1 °C (T28), the answer form drawn per trial (T41).
- Invariant **I11**: re-sends of the same values are bounded. Counters: `sentinel_writes` = 0, `drift`, `schedule_adopted`, minutes of auxiliary heat.
- Mutations: `unbounded_resend` (I11), `no_plausibility` (`sentinel_writes`), `static_grid` (I7), `round_after_clamp` (I1), `repin_keeps_written` (I7).
- Not in comfortsim: T2, T3, T4, T6, T9, T14 belong in the discovery module's fixture tests. T32 and T34 cannot be simulated.

### 7.4 Not verified
- The page at `daikinone.com/openapi/local-api/` returned empty to the fetch tool; Daikin's copy on `daikincomfort.com` was used instead.
- The c4forums thread on the stock driver refused the fetch (403). Its features rest on a search summary.
- No official One Touch homeowner guide was reached. The v3.9 settings outlines predate the Local API.
- Whether the device itself sends "Too many requests": only HB's test shows it.
- The UDP 10444 driver is encrypted and was not read.
- Unknown on the device:
  - whether a lock, Away, a hold or a DR event affects Local API writes;
  - whether a local write ends the schedule or Away as a cloud write does;
  - the Celsius grid;
  - the unit of `setpointDelta`;
  - whether the Local API toggle survives updates;
  - mDNS renaming on a name clash;
  - the values right after a restart (only HA's note);
  - whether `spaceTemp` includes the Daikin remote sensors (only HA's README).
