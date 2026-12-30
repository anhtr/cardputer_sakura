// ESP-NOW Lab's other end, on a Cheap Yellow Display: it finds the Cardputer,
// answers its messages, shows its texts, and tells it when the BOOT button is
// pressed. What it answers is in node.h; the screen is in screen.h. ADR 0052.
//
// BOOT: a short press sends "pressed" to the Cardputer. Held for 2 s, it tries the
// next kind of screen, for a picture that is blank, garbled or in wrong colors.
// The choice is kept. The answers go on whatever the screen shows.
//
// The LED: blue while it looks for the Cardputer, green while it has it.
#include <Arduino.h>
#include <Preferences.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_timer.h>
#include <esp_wifi.h>

#include "node.h"
#include "screen.h"

namespace {

constexpr uint8_t kEveryone[6] = {255, 255, 255, 255, 255, 255};

// A received message on its way from the Wi-Fi task to the one that answers.
struct Item {
    lab::Rx rx;
    uint8_t data[1470];
};
QueueHandle_t s_queue;
SemaphoreHandle_t s_mutex;  // s_node: the answering task and the screen

wifi_phy_mode_t modeOf(uint8_t rate) {
    if (rate >= 0x10) return WIFI_PHY_MODE_HT20;
    return rate <= 0x07 ? WIFI_PHY_MODE_11B : WIFI_PHY_MODE_11G;
}

class EspRadio : public lab::Radio {
public:
    void send(const uint8_t *to, const uint8_t *data, size_t len, uint8_t rate) override {
        if (!to) to = kEveryone;
        if (rate > 0x17 || rate == 0x04) rate = 0;
        if (!esp_now_is_peer_exist(to)) {
            esp_now_peer_num_t n;
            // Only ever the Cardputer and everyone; another Cardputer takes its place.
            if (esp_now_get_peer_num(&n) == ESP_OK && n.total_num >= 10) {
                esp_now_peer_info_t old;
                if (esp_now_fetch_peer(true, &old) == ESP_OK) esp_now_del_peer(old.peer_addr);
            }
            esp_now_peer_info_t p = {};
            memcpy(p.peer_addr, to, 6);
            p.ifidx = WIFI_IF_STA;
            if (esp_now_add_peer(&p) != ESP_OK) return;
        }
        if (memcmp(to, lastTo_, 6) || rate != lastRate_) {
            esp_now_rate_config_t cfg = {};
            cfg.phymode = modeOf(rate);
            cfg.rate    = (wifi_phy_rate_t)rate;
            esp_now_set_peer_rate_config(to, &cfg);
            memcpy(lastTo_, to, 6);
            lastRate_ = rate;
        }
        esp_now_send(to, data, len);
    }
    void setChannel(int channel) override { esp_wifi_set_channel((uint8_t)channel, WIFI_SECOND_CHAN_NONE); }
    uint32_t micros() override { return (uint32_t)esp_timer_get_time(); }
    size_t longest() override { return longest_; }

    void begin() {
        uint32_t v = 1;
        if (esp_now_get_version(&v) == ESP_OK && v >= 2) longest_ = ESP_NOW_MAX_DATA_LEN_V2;
    }

private:
    uint8_t lastTo_[6] = {};
    uint8_t lastRate_  = 255;
    size_t longest_    = ESP_NOW_MAX_DATA_LEN;
};

EspRadio s_radio;
lab::Node s_node(s_radio);
Screen s_screen;
Preferences s_prefs;
int s_which = 0;
char s_name[8];  // as the Cardputer calls it: the end of its address

void onReceive(const esp_now_recv_info_t *info, const uint8_t *data, int len) {
    static Item it;  // only this task fills it
    if (len < 1 || len > (int)sizeof(it.data)) return;
    it.rx.us = (uint32_t)esp_timer_get_time();
    memcpy(it.rx.from, info->src_addr, 6);
    it.rx.rssi  = (int8_t)info->rx_ctrl->rssi;
    it.rx.noise = (int8_t)info->rx_ctrl->noise_floor;
    it.rx.rate  = info->rx_ctrl->sig_mode ? (uint8_t)(0x10 + info->rx_ctrl->mcs) : (uint8_t)info->rx_ctrl->rate;
    it.rx.len   = (size_t)len;
    memcpy(it.data, data, (size_t)len);
    xQueueSend(s_queue, &it, 0);
}

// Answers at once, whatever the screen is doing.
void answerTask(void *) {
    static Item it;
    while (true) {
        bool got = xQueueReceive(s_queue, &it, pdMS_TO_TICKS(20)) == pdTRUE;
        xSemaphoreTake(s_mutex, portMAX_DELAY);
        if (got) {
            it.rx.data = it.data;
            s_node.receive(it.rx, millis());
        }
        s_node.tick(millis());
        xSemaphoreGive(s_mutex);
    }
}

// One line, padded to `chars` so that it covers what was there. Font0 is 6 x 8.
void line(int x, int y, int size, int chars, uint16_t color, const char *text) {
    char padded[64];
    snprintf(padded, sizeof(padded), "%-*.*s", chars, chars, text);
    s_screen.setTextSize(size);
    s_screen.setTextColor(color, TFT_BLACK);
    s_screen.drawString(padded, x, y);
}

struct View {
    bool linked;
    int channel;
    int8_t rssi;
    uint32_t received, pings, presses, burstCount, burstBytes, burstUs, texts;
    char text[lab::kMaxText + 1];
};

void draw(bool all) {
    static View was;
    View v;
    xSemaphoreTake(s_mutex, portMAX_DELAY);
    v.linked     = s_node.linked;
    v.channel    = s_node.channel;
    v.rssi       = s_node.rssi;
    v.received   = s_node.received;
    v.pings      = s_node.pings;
    v.presses    = s_node.presses;
    v.burstCount = s_node.burstCount;
    v.burstBytes = s_node.burstBytes;
    v.burstUs    = s_node.burstUs;
    v.texts      = s_node.texts;
    memcpy(v.text, s_node.text, sizeof(v.text));
    xSemaphoreGive(s_mutex);

    char b[72];
    if (all) {
        s_screen.fillScreen(TFT_BLACK);
        s_screen.fillRect(0, 0, 320, 22, TFT_NAVY);
        s_screen.setTextSize(2);
        s_screen.setTextColor(TFT_WHITE, TFT_NAVY);
        s_screen.drawString("ESP-NOW LAB", 6, 4);
        s_screen.setTextColor(TFT_YELLOW, TFT_NAVY);
        s_screen.drawRightString(s_name, 314, 4);
        line(6, 218, 1, 51, TFT_DARKGREY, "BOOT: tell the Cardputer. Wrong picture: hold 2 s");
        snprintf(b, sizeof(b), "Screen set to %s", kScreenNames[s_which]);
        line(6, 229, 1, 51, TFT_DARKGREY, b);
    }
    if (all || v.linked != was.linked || (!v.linked && v.channel != was.channel) || (v.linked && v.channel != was.channel)) {
        snprintf(b, sizeof(b), v.linked ? "On channel %d" : "Looking, channel %d", v.channel);
        line(6, 30, 2, 25, v.linked ? TFT_GREEN : TFT_ORANGE, b);
        digitalWrite(kPinGreen, v.linked ? LOW : HIGH);
        digitalWrite(kPinBlue, v.linked ? HIGH : LOW);
    }
    if (all || v.rssi != was.rssi || v.linked != was.linked) {
        if (v.linked) snprintf(b, sizeof(b), "%d dBm", v.rssi);
        else snprintf(b, sizeof(b), "-");
        line(6, 54, 4, 8, TFT_CYAN, b);
        int w = v.linked ? constrain((v.rssi + 95) * 300 / 65, 4, 300) : 0;
        uint16_t c = v.rssi >= -67 ? TFT_GREEN : v.rssi >= -80 ? TFT_YELLOW : TFT_RED;
        s_screen.fillRect(6, 90, w, 8, c);
        s_screen.fillRect(6 + w, 90, 308 - w, 8, TFT_DARKGREY);
    }
    if (all || v.received != was.received || v.pings != was.pings || v.presses != was.presses) {
        snprintf(b, sizeof(b), "Received %lu  Pings %lu  Pressed %lu", (unsigned long)v.received, (unsigned long)v.pings,
                 (unsigned long)v.presses);
        line(6, 106, 1, 51, TFT_LIGHTGREY, b);
    }
    if (all || v.burstCount != was.burstCount) {
        if (v.burstUs) snprintf(b, sizeof(b), "Speed test: %.0f KB/s, %lu messages", v.burstBytes / 1.024 / (v.burstUs / 1000.0),
                                (unsigned long)v.burstCount);
        else snprintf(b, sizeof(b), "Speed test: none yet");
        line(6, 118, 1, 51, TFT_LIGHTGREY, b);
    }
    if (all || v.texts != was.texts) {
        line(6, 138, 1, 51, TFT_DARKGREY, v.texts ? "The Cardputer says:" : "Texts from the Cardputer show here (its TALK page)");
        const char *rest = v.text;
        for (int k = 0; k < 3; k++) {
            int n = (int)strlen(rest);
            if (n > 25)  // break at a space if there is one
                for (n = 25; n > 1 && rest[n] != ' '; n--) {}
            if (n <= 1) n = min((int)strlen(rest), 25);
            snprintf(b, sizeof(b), "%.*s", n, rest);
            line(6, 152 + k * 21, 2, 25, TFT_WHITE, b);
            rest += n;
            while (*rest == ' ') rest++;
        }
    }
    was = v;
}

void button() {
    static bool down = false, held = false;
    static uint32_t since = 0;
    bool now = digitalRead(kPinBoot) == LOW;
    if (now == down) {
        if (down && !held && millis() - since > 2000) {
            held    = true;
            s_which = (s_which + 1) % kScreens;
            s_prefs.putInt("screen", s_which);
            s_screen.use(s_which);
            draw(true);
        }
        return;
    }
    if (millis() - since < 30) return;  // the contact bounces
    down  = now;
    since = millis();
    if (down) {
        held = false;
    } else if (!held) {
        xSemaphoreTake(s_mutex, portMAX_DELAY);
        s_node.press();
        xSemaphoreGive(s_mutex);
    }
}

}  // namespace

void setup() {
    Serial.begin(115200);
    for (int pin : {kPinIo4, kPinGreen, kPinBlue}) {
        pinMode(pin, OUTPUT);
        digitalWrite(pin, HIGH);
    }
    pinMode(kPinBoot, INPUT_PULLUP);

    s_queue = xQueueCreate(6, sizeof(Item));
    s_mutex = xSemaphoreCreateMutex();
    WiFi.persistent(false);  // forget nothing, write nothing: it never joins a network
    WiFi.setSleep(WIFI_PS_NONE);  // the receiver stays on
    WiFi.mode(WIFI_STA);
    uint8_t mac[6];
    WiFi.macAddress(mac);
    snprintf(s_name, sizeof(s_name), "%02X%02X", mac[4], mac[5]);
    if (!s_queue || !s_mutex || esp_now_init() != ESP_OK) {
        Serial.println("ESP-NOW did not start; again in 5 s");
        delay(5000);
        ESP.restart();
    }
    s_radio.begin();
    s_node.begin(millis());
    esp_now_register_recv_cb(onReceive);
    xTaskCreatePinnedToCore(answerTask, "answer", 4096, nullptr, 10, nullptr, 0);
    Serial.printf("ESP-NOW Lab's other end, %s\n", s_name);

    s_prefs.begin("lab", false);
    s_which = s_prefs.getInt("screen", -1);
    if (s_which < 0 || s_which >= kScreens) s_which = s_screen.guess();
    Serial.printf("Screen: %s\n", kScreenNames[s_which]);
    s_screen.use(s_which);
    draw(true);
}

void loop() {
    static uint32_t next = 0;
    button();
    if (millis() >= next) {
        next = millis() + 350;  // so nothing on it changes more than three times a second
        draw(false);
    }
    delay(5);
}
