#!/usr/bin/env bash
# Builds the yellow display's program into one file to flash at 0x0:
#   companions/yellow_display/.build/yellow-display-full.bin
# Needs PlatformIO.
set -euo pipefail
cd "$(dirname "$0")"
pio="${PIO:-pio}"
"$pio" run -e yellow_display
mkdir -p .build
# The platform puts bootloader, partition table and program into one image.
cp .pio/build/yellow_display/firmware.factory.bin .build/yellow-display-full.bin
ls -l .build
