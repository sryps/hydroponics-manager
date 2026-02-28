#!/usr/bin/env python3
"""Blink an LED on FT232H pin D4."""

import sys
import time
from pyftdi.ftdi import Ftdi
from pyftdi.gpio import GpioAsyncController

D4 = 0x10  # D4 is bit 4 (0x10)
D5 = 0x20  # D5 is bit 5 (0x20)

devices = Ftdi.list_devices("ftdi://ftdi:232h/1")
if not devices:
    print("No FT232H found.")
    sys.exit(1)

dev = devices[0][0]
url = f"ftdi://ftdi:232h:{dev.bus}:{dev.address}/1"
print(f"Found FT232H at {url}")

gpio = GpioAsyncController()
gpio.configure(url, direction=D4 | D5)

print("Blinking LEDs on D4. Press Ctrl-C to stop.")
try:
    while True:
        gpio.write(D4)
        time.sleep(0.5)
        gpio.write(D5)
        time.sleep(0.5)
except KeyboardInterrupt:
    gpio.write(0x00)
    gpio.close()
    print("\nStopped.")
