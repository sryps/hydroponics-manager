#!/usr/bin/env python3
"""Read pH from an analog pH sensor via ADS1115 ADC connected to FT232H over I2C."""

import json
import os
import sys
import time
from pyftdi.ftdi import Ftdi
from pyftdi.i2c import I2cController

# --- pH range thresholds ---
PH_LOW = 5.0          # Below this = too acidic (blue LED)
PH_HIGH = 6.0         # Above this = too alkaline (red LED)

# --- Calibration ---
CALIBRATION_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "calibration.json")
# Defaults (overridden by calibration.json if it exists)
PH_OFFSET = 7.0
V_OFFSET = 1.5
SLOPE = 0.1714        # Volts per pH unit

# --- GPIO pins (original hardware bit positions) ---
GPIO_D4_RED = 0x10    # D4 — red LED
GPIO_D5_GREEN = 0x20  # D5 — green LED
GPIO_D6_BLUE = 0x40   # D6 — blue LED

# --- ADS1115 constants ---
ADS1115_ADDR = 0x49
ADS1115_REG_CONVERSION = 0x00
ADS1115_REG_CONFIG = 0x01
# Config: OS=1, MUX=100 (AIN0 vs GND), PGA=001 (±4.096V), MODE=1 (single-shot)
#         DR=100 (128 SPS), COMP_MODE=0, COMP_POL=0, COMP_LAT=0, COMP_QUE=11
ADS1115_CONFIG = 0xC383
PGA_RANGE = 4.096     # Full-scale range for PGA=001


def read_voltage():
    """Start a single-shot ADS1115 conversion on AIN0 and return the voltage."""
    config_bytes = ADS1115_CONFIG.to_bytes(2, "big")
    port.write_to(ADS1115_REG_CONFIG, config_bytes)
    time.sleep(0.01)
    raw = port.read_from(ADS1115_REG_CONVERSION, 2)
    value = int.from_bytes(raw, "big", signed=True)
    return value * PGA_RANGE / 32767


def read_voltage_avg(samples=10):
    """Read multiple voltage samples and return the average."""
    readings = []
    for _ in range(samples):
        readings.append(read_voltage())
        time.sleep(0.1)
    return sum(readings) / len(readings)


def voltage_to_ph(voltage):
    """Convert voltage to pH using current calibration."""
    return PH_OFFSET + (V_OFFSET - voltage) / SLOPE



def load_calibration():
    """Load calibration from JSON file if it exists."""
    global PH_OFFSET, V_OFFSET, SLOPE
    if os.path.exists(CALIBRATION_FILE):
        with open(CALIBRATION_FILE) as f:
            cal = json.load(f)
        PH_OFFSET = cal["ph_offset"]
        V_OFFSET = cal["v_offset"]
        SLOPE = cal["slope"]
        print(f"Loaded calibration: offset={PH_OFFSET:.2f} pH at {V_OFFSET:.4f} V, "
              f"slope={SLOPE:.4f} V/pH")
        return True
    return False


def run_calibration():
    """Two-point calibration using two known pH solutions."""
    global PH_OFFSET, V_OFFSET, SLOPE

    print("\n=== Two-Point Calibration ===\n")

    # Point 1
    ph1 = float(input("Enter pH of solution 1: "))
    input(f"Place sensor in pH {ph1} solution, wait for it to settle, then press Enter...")
    print("Sampling (10 readings)...")
    v1 = read_voltage_avg()
    print(f"  pH {ph1} -> {v1:.4f} V")

    # Point 2
    ph2 = float(input("\nEnter pH of solution 2: "))
    input(f"Place sensor in pH {ph2} solution, wait for it to settle, then press Enter...")
    print("Sampling (10 readings)...")
    v2 = read_voltage_avg()
    print(f"  pH {ph2} -> {v2:.4f} V")

    # Calculate slope (V per pH) and offset
    SLOPE = (v1 - v2) / (ph2 - ph1)
    V_OFFSET = v1
    PH_OFFSET = ph1

    with open(CALIBRATION_FILE, "w") as f:
        json.dump({"ph_offset": PH_OFFSET, "v_offset": V_OFFSET, "slope": SLOPE}, f, indent=2)
    print(f"\nCalibration saved to {CALIBRATION_FILE}")


# --- Discover FT232H ---
devices = Ftdi.list_devices("ftdi://ftdi:232h/1")
if not devices:
    print("No FT232H found.")
    sys.exit(1)

dev = devices[0][0]
url = f"ftdi://ftdi:232h:{dev.bus}:{dev.address}/1"
print(f"Found FT232H at {url}")

# --- Configure I2C ---
i2c = I2cController()
i2c.configure(url)

# Scan I2C bus to find connected devices
print("Scanning I2C bus...")
found = []
for addr in range(0x03, 0x78):
    port_scan = i2c.get_port(addr)
    try:
        port_scan.read(0)
        found.append(addr)
    except Exception:
        pass

if found:
    print(f"Found I2C devices at: {', '.join(f'0x{a:02X}' for a in found)}")
else:
    print("No I2C devices found. Check wiring (SDA=D1/D2, SCL=D0).")
    i2c.terminate()
    sys.exit(1)

if ADS1115_ADDR not in found:
    print(f"ADS1115 not found at expected address 0x{ADS1115_ADDR:02X}.")
    print("ADS1115 addresses by ADDR pin: GND=0x48, VDD=0x49, SDA=0x4A, SCL=0x4B")
    ads_addrs = [a for a in found if 0x48 <= a <= 0x4B]
    if ads_addrs:
        ADS1115_ADDR = ads_addrs[0]
        print(f"Using detected ADS1115 at 0x{ADS1115_ADDR:02X}")
    else:
        print("No ADS1115-range address found. Check wiring and ADDR pin.")
        i2c.terminate()
        sys.exit(1)

port = i2c.get_port(ADS1115_ADDR)

# --- Configure GPIO for LEDs ---
gpio = i2c.get_gpio()
gpio.set_direction(GPIO_D4_RED | GPIO_D5_GREEN | GPIO_D6_BLUE,
                   GPIO_D4_RED | GPIO_D5_GREEN | GPIO_D6_BLUE)

# --- Calibration ---
if "--calibrate" in sys.argv:
    run_calibration()
    i2c.terminate()
    sys.exit(0)
elif not load_calibration():
    print("No calibration found. Run calibration first:")
    print("  python3 ph.py --calibrate")
    i2c.terminate()
    sys.exit(1)

# --- Main loop ---
print(f"\nReading pH sensor (range: {PH_LOW}-{PH_HIGH}). Press Ctrl-C to stop.\n")
try:
    while True:
        voltage = read_voltage()
        ph = voltage_to_ph(voltage)
        if ph < PH_LOW:
            gpio.write(GPIO_D6_BLUE)
            status = "LOW (blue)"
        elif ph > PH_HIGH:
            gpio.write(GPIO_D4_RED)
            status = "HIGH (red)"
        else:
            gpio.write(GPIO_D5_GREEN)
            status = "OK (green)"
        print(f"Voltage: {voltage:.4f} V  |  pH: {ph:.2f}  |  {status}")
        time.sleep(1)
except KeyboardInterrupt:
    gpio.write(0x00)
    print("\nStopped.")
finally:
    i2c.terminate()
