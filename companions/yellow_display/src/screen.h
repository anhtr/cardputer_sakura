// The screen of a 2.8" Cheap Yellow Display. All of them have the same pins, but
// not the same screen chip: most have an ILI9341 (Elegoo's too, an ILI9341V),
// some an ST7789, and some of each show their colors inverted. So all four are
// here. The chip is asked once, and the button goes on to the next one if the
// guess was wrong.
//
// Pins: https://www.lcdwiki.com/2.8inch_ESP32-32E_Display (Elegoo's) and
// https://github.com/witnessmenow/ESP32-Cheap-Yellow-Display (the first one).
// Two pins differ: IO4 is the red LED on the first one and turns Elegoo's
// loudspeaker amplifier on; Elegoo's red LED is IO22. High is off for both, and
// red is not used here.
#pragma once
#define LGFX_USE_V1
#include <LovyanGFX.hpp>

constexpr int kPinIo4   = 4;
constexpr int kPinGreen = 16, kPinBlue = 17;  // LEDs, low is on
constexpr int kPinBoot  = 0;                  // the BOOT button, low is pressed
constexpr int kScreens  = 4;
constexpr const char *kScreenNames[kScreens] = {"ILI9341", "ILI9341, inverted", "ST7789", "ST7789, inverted"};

class Screen : public lgfx::LGFX_Device {
public:
    // The number of the screen chip that answers: 0 or 2. An ILI9341 answers 0 to
    // command 04h, an ST7789 85h (LovyanGFX tells them apart the same way).
    int guess() {
        setUp(0);
        init_without_reset();
        uint32_t id = panel_.i.readCommand(0x04, 0, 1);
        return (id & 0xFF) == 0x85 ? 2 : 0;
    }

    void use(int which) {
        setUp(which);
        init();
        setRotation(1);
        setBrightness(180);
        fillScreen(TFT_BLACK);
    }

private:
    void setUp(int which) {
        bool st = which >= 2;
        lgfx::Panel_LCD &p = st ? (lgfx::Panel_LCD &)panel_.s : (lgfx::Panel_LCD &)panel_.i;
        auto b = bus_.config();
        b.spi_host    = HSPI_HOST;
        b.spi_mode    = 0;
        b.freq_write  = 40000000;
        b.freq_read   = 16000000;
        b.pin_sclk    = 14;
        b.pin_mosi    = 13;
        b.pin_miso    = 12;
        b.pin_dc      = 2;
        b.dma_channel = SPI_DMA_CH_AUTO;
        bus_.config(b);
        p.setBus(&bus_);
        auto c = p.config();
        c.pin_cs       = 15;
        c.pin_rst      = -1;  // with the ESP32's own
        c.pin_busy     = -1;
        c.panel_width  = 240;
        c.panel_height = 320;
        c.invert       = which & 1;
        c.readable     = true;
        c.dummy_read_bits = 1;
        c.bus_shared   = false;
        p.config(c);
        auto l = light_.config();
        l.pin_bl      = 21;
        l.freq        = 12000;
        l.pwm_channel = 7;
        light_.config(l);
        p.setLight(&light_);
        setPanel(&p);
    }

    struct {
        lgfx::Panel_ILI9341 i;
        lgfx::Panel_ST7789 s;
    } panel_;
    lgfx::Bus_SPI bus_;
    lgfx::Light_PWM light_;
};
