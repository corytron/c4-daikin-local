# Smarter Daikin One Thermostat

A Control4 driver for Daikin One thermostats over Daikin's Local API on the home network. It holds the house to the average of the rooms you choose instead of the wall the thermostat hangs on. This is an independent, community-written driver: it is not made, endorsed or sponsored by Daikin, Snap One or Control4.

> **Before you start.** Keep a Composer backup before you install or update. Update the driver in place (Driver > Add or Update Driver or Agent); never delete the device and add it again, because that loses the thermostat it follows, its room sensors, its presets and every connection and programming line that names it. The driver needs Control4 OS 3.3.0 or later.

[TOC]

## What it does

- To Control4 it is one ordinary thermostat: temperature, heat and cool targets, mode, fan, humidity, presets, a schedule and hold. Everything runs over your own network, with no Daikin cloud account in the path.
- It averages the ecobee room sensors you pick. It keeps that average between your targets.
- Presets and the schedule are Control4's own. Each preset can also say which rooms count, and how much.
- It finds the thermostat on the network and follows it when its address changes.

The thermostat accepts a setpoint but not a room temperature. So when the rooms are warmer or cooler than the wall, the driver sends the thermostat setpoints that are shifted by the difference, up to 3.6 °F either way. **The numbers on the wall can therefore differ from your targets in the app.** That is the driver working, and the app's Extras page shows both. A change made at the wall while the thermostat runs moves your target by the same number of degrees. A setpoint chosen there while it is off, or while turning it on, becomes your target as it is. When no room sensor gives a reading, the driver removes the shift and the thermostat runs on its own reading.

## What you need

- A Control4 controller on OS 3.3.0 or later, and Composer Pro.
- A Daikin One thermostat on the same network as the controller. The driver was tested on a Daikin One Touch.
- For averaging: ecobee room sensors already in the project through Control4's ecobee driver.

## At the thermostat, first

1. Turn on the Local API: **Settings > Wi-Fi > Local API**. It is off by default, and only the thermostat itself can turn it on.
2. Turn the thermostat's own schedule off: **Settings > schedule**. It must stay off, because Control4 runs the schedule. The driver cannot turn it off for you.

## Setup in Composer

1. Stop using any other driver for the same thermostat: take it off the rooms, and remove its schedule and programming. Two drivers would each undo what the other sends. Delete the old one when you are happy with this one.
2. Add **Smarter Daikin One Thermostat** to the room the thermostat is in.
3. Pick the thermostat under **Found Thermostats**. If the list stays empty, type its IP address under **Address**.
4. Under **Room Sensors**, press Select and tick the ecobee sensors that count, up to eight.
5. In Connections, connect the thermostat to each room it serves (the room's Temperature and Temperature Control).
6. On the Actions tab, press **Create Home, Away and Sleep Presets** if you want a starting set.
7. Choose File > Refresh Navigators.

**Status** should then read "Running on the average of N readings", followed by the temperature.

## Properties

| Property | What it is |
|---|---|
| Driver Version | Read-only. The build number of the installed driver. |
| Status | Read-only. What the house is running on, or what needs attention. |
| Found Thermostats | The Daikin One thermostats found on the network. Pick yours. |
| Address | The thermostat's IP address. Type it only if the thermostat is not found. |
| Room Sensors | The ecobee sensors to average, picked by room and name. |
| Count the Thermostat | No (default) or Yes. Yes puts the thermostat's own reading in the average like one more room. |
| Occupied Rooms | How a room with people in it counts: Count the same (default), Count more, or Only occupied rooms. |
| Room Sensor 1 to 8 | Read-only, one line for each sensor in use: its name, its reading and how old the reading is. |
| Default Hold | What a change by hand does to the schedule: Until Next (default) lasts until the next scheduled preset; Permanent lasts until someone ends the hold. |
| Advanced Settings | Hidden (default) or Shown. Shown adds the tuning and diagnostic properties. The defaults suit a normal house. |
| Debug Mode | Off (default) or On. On writes what the driver sees and does to the Lua tab. |

Settings named "(cC)" under Advanced Settings are in hundredths of a degree Celsius: 100 is 1 °C, or 1.8 °F.

## In the Control4 app

### Targets, mode and fan

A change shows at once. If the thermostat does not take a mode or a fan choice, the app goes back to what the thermostat reports.

The fan has four choices:

- **Auto**, **On** and **Circulate** are the thermostat's own circulate air settings: off, always on, and on a schedule.
- **Clean 3 Hours** runs the fan for three hours, then puts back the fan setting from before. Any other fan choice ends it early, and it goes on after a restart of the controller. Heating and cooling carry on as usual.

Clean 3 Hours is like One Clean in Daikin's app but is not the same thing: One Clean picks its own fan speed (Daikin's app names it; medium on the system this was tested on), and Daikin's Local API cannot set the speed. To come closest, set the circulate air speed in Daikin's app to the same one. Daikin's app shows circulate air as always on while it runs. Before removing the driver, choose another fan setting, or the fan stays on.

### Presets

The starting set is Home 69 / 77 °F, Away 64 / 80 °F and Sleep 66 / 76 °F (heat / cool). Change them, or add your own, in the app. Editing the preset that is in use applies it at once.

The preset editor also has a weight from 0 to 10 for the thermostat and for each room sensor. For example, to let only the bedrooms count for Sleep, give them a weight and give the other rooms 0. A weight you leave unticked follows the Composer settings.

### Schedule and hold

Make the schedule on the app's Schedule tab. A target changed by hand, in the app or at the wall, sets a hold. Set the hold to Off to go back to the schedule straight away.

### Extras

- **Rooms:** the average, each room's reading, and why a room is left out if it is.
- **Setpoints:** the offset in use and the setpoints the thermostat itself shows.
- **Units:** Fahrenheit or Celsius for the app only. The thermostat keeps its own units.

## Actions

| Action | When to use it |
|---|---|
| Create Home, Away and Sleep Presets | Once, for a starting set. A preset that already has one of those names is left alone. |
| Return To My Targets | Go back to your Control4 targets after a change made outside Control4. |
| Take Targets From Thermostat | Make the thermostat's current setpoints your targets. |
| Take Over | When Status says another device in the project has the same thermostat, and this is the one that should control it. |
| Resume Offset Writes | After Status says another writer is changing the setpoints, and you have stopped that writer. |
| Accept API Version | After a firmware update that changed the Local API's version, when Status asks for it. |

## Programming

### Commands

Besides the usual thermostat commands, the device has:

- **Use Room Average** and **Use Thermostat Reading**: turn the averaging on or off.
- **Leave Out Room** and **Count Room**: take a room sensor out of the average, or put it back. Pick the sensor by room.
- **Clear Manual Override**: end a change made by hand.
- The last five actions above, for use in programming.

### Events

- **Thermostat Offline**, **Thermostat Online**, **Changed While Offline**, **Not Accepting Writes**
- **Manual Override Started**, **Manual Override Cleared**, **Another Writer**, **Settings Changed At Thermostat**
- **Sensor Stale**, **Sensor Recovered**, **No Fresh Sensors**, **Sensor Source Missing**, **Offset At Clamp**
- **Identity In Doubt**, **Same Thermostat As Another Device**, **Started From Old State**, **Firmware Or API Version Changed**

The averaged temperature, the thermostat's own reading, the offset and the number of working sensors are also variables.

## Troubleshooting

| What you see | What to do |
|---|---|
| Found Thermostats is empty | Check that the Local API is on at the thermostat, and that the thermostat and the controller are on the same network. Typing the address works when discovery is blocked. |
| Status says offline | Check the thermostat's Wi-Fi and that its Local API is still on. The driver keeps looking and reconnects by itself. |
| Status says "too few sensors" | No room sensor has a recent reading. Check the sensors in the ecobee driver. Until they return, the thermostat runs on its own reading. |
| The wall shows other numbers than the app | Normal while rooms are averaged. Extras > Setpoints shows both. |
| The setpoints keep changing back | Something else is controlling the thermostat: its own schedule, the Daikin app's away or geofencing, or another driver. Turn it off, then press Resume Offset Writes. |
| A room has no thermostat in the app | Connect the thermostat to the room (Setup, step 5), then refresh Navigators. |
| A Driver Version ending in `-dev` | A development build is installed. Ask whoever installed it. |
| Something else | Set Debug Mode to On, repeat the problem, read the Lua tab, then set it back to Off. Remove addresses, MAC addresses, device names and room names before you post a log anywhere. |

The equipment decides when to run. An inverter system such as Daikin Fit can keep running at low speed past your target, which is not a fault of the driver.

## Limits

- Room sensors are ecobee sensors. Other temperature sources can be set by hand under Advanced Settings, but that has been tried less.
- The driver cannot see whether the thermostat's own schedule is on, and cannot switch it off.
- Humidity can be read but not set. The Local API has no outdoor temperature, filter or screen lock.
- One device controls one thermostat. Never point two devices at the same one.

## License and project

The source, the design and the issue tracker are on [GitHub](https://github.com/corytron/c4-daikin-local). Report a problem through its issues; for a security problem use its private vulnerability reporting.

Not affiliated with, endorsed by or sponsored by Daikin, Snap One, Control4 or ecobee. Daikin, Daikin One and Daikin Fit are trademarks of Daikin Industries, Ltd. Control4 is a trademark of Snap One, LLC. ecobee is a trademark of ecobee Inc. Licensed under the Apache License 2.0.

<!-- CHANGELOG -->
