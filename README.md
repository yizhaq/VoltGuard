<h1 align="center">VoltGuard</h1>

<p align="center">A LiPo battery widget for <b>FrSky ETHOS</b>: voltage, percentage and minimum, readable at a glance even in a small cell.</p>

<p align="center"><a href="VoltGuard.zip?raw=true"><b>⬇️ Download (beta)</b></a></p>

![VoltGuard](images/banner.png)

> **Beta.** Made for the Tandem X18RS with ETHOS 26.2.1 (800x480). Other radios and versions are untested.

## Features

- **Slim battery icon** with a large voltage, the percentage and the minimum voltage
- **Steady readout:** a change of one or two tenths is shown only if it lasts 2.5 seconds
- **Voice alerts** at 70%, 35% and 15% (landing). Each one is read once; the landing alert beeps three times first
- **Quiet start**: nothing is read at power-up, model change or battery connection. Only thresholds crossed later are read; a battery already at the landing level gets the three beeps only
- **Voltage on demand:** press SJ to hear it, one reading per press; hold 3 seconds to reset the minimum
- **ADC2** is the default voltage sensor
- **1S to 14S** LiPo, with ratio and offset calibration
- **NO RX** in red when telemetry is lost

## Screenshots

Taken in the ETHOS simulator, not photos of a radio.

![States](images/states.png)

![Layouts](images/layouts.png)

![Settings](images/settings.png)

## Install

1. Download `VoltGuard.zip`, extract it and copy the `VoltGuard` folder to `scripts/` on the radio.
2. Restart the radio.
3. Add the **VoltGuard** widget to any screen cell.
4. Open the widget settings and set the cell count.

## Settings

| Setting | Default | What it does |
|---|---|---|
| Voltage Sensor | ADC2 | The telemetry sensor to show |
| Cells | 6S | Number of cells |
| Ratio | 100.0% | Voltage correction factor |
| Offset | 0.00 V | Voltage correction offset |
| Show Min Voltage | On | Lowest voltage seen |
| Enable Alerts | On | Voice alerts |
| First Alert | 70% | One voltage readout |
| Second Alert | 35% | Readout, orange blinking |
| Landing Alert | 15% | Three beeps and a readout, red blinking |
| Read Voltage Switch | SJ | Short press to hear the voltage (read on release), hold 3 s to reset the minimum |

The percentage is linear from 3.50 V (0%) to 4.20 V (100%) per cell. It is an estimate, and voltage sags under load.

**Reset the minimum:** hold SJ for 3 seconds. You hear a beep, and no voltage readout.

## Reporting problems

Open an issue and include your radio model, ETHOS version, a photo of the screen and what you did before it happened.

## Safety

This widget is a display aid. It does not replace the radio's own low voltage alarms and failsafe settings. Check the readings against a meter before relying on them, and test on the bench with the propeller removed.

Unofficial community script, not affiliated with FrSky.
