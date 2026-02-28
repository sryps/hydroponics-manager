# Hydroponic Dosing Controller

Automated pH and nutrient management for a hydroponic system. Reads sensor data, decides when to dose, and controls peristaltic pumps to keep the reservoir in range.

**Status: work in progress**

## Hardware

- **FT232H** — USB-to-I2C/GPIO bridge (connects everything to a PC)
- **ADS1115** — 16-bit I2C ADC (reads analog sensor voltages)
- **pH probe** — analog pH sensor on ADS1115 channel A0
- **Peristaltic dosing pumps** — pH-up, pH-down, and nutrient concentrate
- **LEDs** — red/green/blue status indicators on FT232H GPIO pins D4-D6

## Wiring

<table>
<tr>
<td><img src="docs/wiring.png" alt="Schematic" width="400"></td>
<td><img src="docs/breadboard.png" alt="Breadboard" width="400"></td>
</tr>
<tr>
<td align="center">Schematic</td>
<td align="center">Breadboard</td>
</tr>
</table>

## How it works

1. FT232H reads the pH probe voltage via the ADS1115 over I2C
2. Two-point calibration converts raw voltage to pH
3. If pH or nutrient levels are out of range, the appropriate peristaltic pump is activated
4. Nutrients are always dosed before pH (nutrients shift pH, so adjusting pH first would just get undone)
5. After each dose, the system waits for mixing before re-checking levels

## Files

```
ph.py                 Main pH monitoring script (reads sensor, controls LEDs)
tests/blink.py        LED blink test for verifying FT232H GPIO wiring
calibration.json      Stored two-point calibration (ph_offset, v_offset, slope)
docs/                 Wiring diagrams (FT232H → ADS1115 schematic + breadboard)
specs/                Quint formal specification (state machine, safety invariants, tests)
```

## Usage

Calibrate with two known pH solutions (one high, one low):

```
python3 ph.py --calibrate
```

Run the monitor:

```
python3 ph.py
```

## What's done

- FT232H + ADS1115 I2C wiring and communication
- pH sensor reading and voltage-to-pH conversion
- Two-point calibration with persistence
- LED status indicators (blue=acidic, green=OK, red=alkaline)
- Formal spec covering the full dosing control loop with safety properties

## What's left

- Peristaltic pump control (GPIO relay switching)
- Nutrient/PPM sensor integration (TDS/EC probe on second ADC channel)
- Dosing loop implementation (dose → wait → re-check → repeat)
- Safety limits in code (max doses per interval, daily caps, sensor fault detection)
