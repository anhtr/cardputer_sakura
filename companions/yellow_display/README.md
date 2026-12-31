# ESP-NOW Lab's other end, for a Cheap Yellow Display

This program makes a 2.8" Cheap Yellow Display answer the Cardputer's **ESP-NOW Lab** app
([ADR 0052](../../docs/adr/0052-esp-now-for-apps.md)). It is for the yellow display, not for the Cardputer.

It is made for Elegoo's display ("ESP32-32E", also sold as E32R28T) and the first kind (ESP32-2432S028R). Both have the same pins
for the screen.

## Put it on the display

**It replaces the program that is on the display now.** To be able to go back, save that one first (step 2).

You need a computer and a USB cable that carries data. Some of these displays get no power from a USB-C to USB-C cable: then take one
with the big USB-A plug.

1. Download `yellow-display-full.bin` from the newest release of this repo.
2. To save the old program (needs Python; takes a few minutes), plug the display in, find its port (Windows: Device Manager >
   Ports, "CH340"), and run:

   ```
   python -m pip install --user esptool
   python -m esptool --chip esp32 --port COM5 read_flash 0 0x400000 old-display.bin
   ```

3. In Chrome or Edge, open <https://espressif.github.io/esptool-js/>, click **Connect** and pick the port.
4. Set Flash Address to `0x0`, choose `yellow-display-full.bin`, and click **Program**.
5. Press the display's reset button (RST or EN), or unplug it and plug it in again.

If it doesn't connect, hold **BOOT** on the display while you click Connect. If no port shows up, Windows needs the CH340 driver from
the maker of that chip, WCH.

**Back to the old program:** the same steps 3 to 5 with `old-display.bin`.

Never do this with the Cardputer plugged in: writing this file to it would erase its launcher.

## Use it

1. The display says "Looking, channel ..." and its light is blue.
2. Open ESP-NOW Lab on the Cardputer. After a few seconds the display says "On channel 1", and its light is green.
3. Press `p` on the Cardputer for pings, `g` for the speed, and Tab for the other pages.

**The picture is blank, garbled, or in wrong colors?** There are two kinds of screens, and some show their colors inverted. Hold **BOOT**
for 2 seconds to try the next of the four settings. It remembers the one you leave it on. The Cardputer gets its answers whatever the
screen shows.

A short press on **BOOT** shows up on the Cardputer.

Several displays can be on at the same time: `n` on the Cardputer goes from one to the next. Each shows the end of its address in
its corner, as the Cardputer does.

## Build it

`./build.sh` (needs PlatformIO); the result is `.build/yellow-display-full.bin`. GitHub builds it with every push.

`src/node.h` is what it answers, without any hardware, and the place where the messages are written down. `src/main.cpp` is the radio, the
button and the light, `src/screen.h` the kinds of screens. For another board with an ESP32, change the pins in `screen.h`.
