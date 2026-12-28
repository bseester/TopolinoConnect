#include "ami_display.h"
#include <Fonts/FreeSansBold12pt7b.h>
#include <Fonts/FreeSansBold24pt7b.h>

namespace {
constexpr uint16_t BG = 0x0863;       // MyCitroen deep navy
constexpr uint16_t CARD = 0x11C6;     // layered blue-grey surface
constexpr uint16_t LINE = 0x29A8;
constexpr uint16_t WHITE = 0xFFFF;
constexpr uint16_t MUTED = 0x8C91;
constexpr uint16_t MINT = 0x67B8;     // mint accent used by the reference app
constexpr uint16_t GREEN = 0x67B8;
constexpr uint16_t RED = 0xFD20;
int16_t larger(int16_t a, int16_t b) { return a > b ? a : b; }
}

void AmiDisplay::begin() {
  const int16_t w = screen_.width();
  const int16_t h = screen_.height();
  const int16_t margin = larger(8, w / 36);
  const int16_t gap = larger(6, w / 48);
  const int16_t headerH = larger(34, h / 10);
  const int16_t footerH = larger(30, h / 9);
  const int16_t top = headerH + gap;
  const int16_t bottom = h - footerH - gap;
  const int16_t areaH = bottom - top;
  const int16_t leftW = (w - 2 * margin - gap) * 58 / 100;
  const int16_t rightX = margin + leftW + gap;
  const int16_t rightW = w - margin - rightX;
  const int16_t cardGap = gap;
  const int16_t smallH = (areaH - cardGap) / 2;

  screen_.fillScreen(BG);
  screen_.setTextWrap(false);
  screen_.fillRoundRect(margin, 5, w - 2 * margin, headerH - 6, 9, CARD);
  screen_.setFont(&FreeSansBold12pt7b);
  screen_.setTextColor(WHITE);
  screen_.setCursor(margin + gap, headerH / 2 + 6);
  screen_.print("MY");
  screen_.setFont(nullptr);
  screen_.setTextSize(w < 500 ? 1 : 2);
  screen_.setTextColor(MINT);
  screen_.setCursor(margin + (w < 500 ? 42 : 72), headerH / 2 - 5);
  screen_.print("CITROEN  /  AMI");

  screen_.fillRoundRect(margin, top, leftW, areaH, 12, CARD);
  screen_.drawRoundRect(margin, top, leftW, areaH, 12, LINE);
  screen_.fillRoundRect(rightX, top, rightW, smallH, 12, CARD);
  screen_.drawRoundRect(rightX, top, rightW, smallH, 12, LINE);
  screen_.fillRoundRect(rightX, top + smallH + cardGap, rightW, smallH, 12, CARD);
  screen_.drawRoundRect(rightX, top + smallH + cardGap, rightW, smallH, 12, LINE);

  screen_.fillRoundRect(margin, h - footerH, w - 2 * margin, footerH - 4, 10, CARD);
  screen_.setTextSize(w < 500 ? 1 : 2);
  screen_.setTextColor(MUTED);
  screen_.setCursor(margin + gap, h - footerH / 2 + 3);
  screen_.print("ODO");

  screen_.setTextSize(w < 500 ? 1 : 2);
  screen_.setTextColor(MUTED);
  screen_.setCursor(rightX + gap, top + (w < 500 ? 13 : 23));
  screen_.print("BATARYA");
  screen_.setCursor(rightX + gap, top + smallH + cardGap + (w < 500 ? 13 : 23));
  screen_.print("MENZIL");

  screen_.setTextSize(1);
  screen_.setTextColor(MUTED);
  screen_.setCursor(margin + gap, top + (w < 500 ? 15 : 26));
  screen_.print("HIZ");
  initialized_ = true;
  lastSpeed_ = 0xFFFF;
  lastBattery_ = 0xFF;
  lastRange_ = 0xFFFF;
  lastOdometer_ = 0xFFFFFFFF;
  lastValid_ = false;
  lastReady_ = false;
  lastCharging_ = false;
  hasRenderedStatus_ = false;
  hasRenderedGear_ = false;
  lastSpeedValid_ = false;
  lastBatteryValid_ = false;
  lastRangeValid_ = false;
  lastOdometerValid_ = false;
}

void AmiDisplay::render(const AmiData &data, bool demoMode) {
  if (!initialized_) begin();
  const int16_t w = screen_.width();
  const int16_t h = screen_.height();
  const int16_t margin = larger(8, w / 36);
  const int16_t gap = larger(6, w / 48);
  const int16_t headerH = larger(34, h / 10);
  const int16_t footerH = larger(30, h / 9);
  const int16_t top = headerH + gap;
  const int16_t bottom = h - footerH - gap;
  const int16_t areaH = bottom - top;
  const int16_t leftW = (w - 2 * margin - gap) * 58 / 100;
  const int16_t rightX = margin + leftW + gap;
  const int16_t rightW = w - margin - rightX;
  const int16_t smallH = (areaH - gap) / 2;
  const uint8_t battery = data.batteryPercent > 100 ? 100 : data.batteryPercent;
  const int16_t valueScale = w < 500 ? 2 : 4;
  const bool validChanged = data.valid != lastValid_;

  if (!hasRenderedStatus_ || validChanged || data.ready != lastReady_ ||
      data.charging != lastCharging_) {
    const uint16_t color = data.ready ? GREEN : (data.charging ? MINT : MUTED);
    screen_.fillRect(w - margin - (w < 500 ? 74 : 150), 6,
                     w < 500 ? 68 : 140, headerH - 8, CARD);
    screen_.setTextSize(w < 500 ? 1 : 2);
    screen_.setTextColor(color);
    screen_.setCursor(w - margin - (w < 500 ? 70 : 140), headerH / 2 - 5);
    screen_.print(data.ready ? "READY" : (data.charging ? "CHARGING" : (data.valid ? "PARKED" : "OFFLINE")));
    lastReady_ = data.ready;
    lastCharging_ = data.charging;
    hasRenderedStatus_ = true;
  }

  if (!hasRenderedGear_ || data.gear != lastGear_ ||
      data.gearValid != (lastGear_ != Gear::Unknown)) {
    const int16_t gx = margin + leftW - (w < 500 ? 30 : 64);
    const int16_t gy = top + (w < 500 ? 8 : 16);
    screen_.fillRoundRect(gx, gy, w < 500 ? 24 : 48, w < 500 ? 24 : 48, 7, BG);
    screen_.setFont(&FreeSansBold12pt7b);
    screen_.setTextSize(w < 500 ? 1 : 2);
    screen_.setTextColor(data.gearValid ? MINT : MUTED);
    screen_.setCursor(gx + (w < 500 ? 8 : 17), gy + (w < 500 ? 17 : 33));
    switch (data.gear) {
      case Gear::Neutral: screen_.print("N"); break;
      case Gear::Drive: screen_.print("D"); break;
      case Gear::Reverse: screen_.print("R"); break;
      default: screen_.print("-"); break;
    }
    screen_.setFont(nullptr);
    lastGear_ = data.gear;
    hasRenderedGear_ = true;
  }

  if (validChanged || data.speedValid != lastSpeedValid_ || data.speedKph != lastSpeed_) {
    const int16_t areaY = top + (w < 500 ? 40 : 78);
    screen_.fillRect(margin + gap, areaY, leftW - 2 * gap, areaH - (areaY - top) - gap, CARD);
    if (data.speedValid) {
      const String speed = String(data.speedKph);
      screen_.setFont(&FreeSansBold24pt7b);
      screen_.setTextSize(valueScale);
      int16_t bx, by;
      uint16_t bw, bh;
      screen_.getTextBounds(speed, 0, 0, &bx, &by, &bw, &bh);
      const int16_t baseline = top + areaH * 3 / 5;
      screen_.setTextColor(WHITE);
      screen_.setCursor(margin + (leftW - bw) / 2, baseline);
      screen_.print(speed);
      screen_.setFont(nullptr);
      screen_.setTextSize(w < 500 ? 1 : 2);
      screen_.setTextColor(MINT);
      screen_.setCursor(margin + gap, bottom - (w < 500 ? 14 : 25));
      screen_.print("km/h");
    } else {
      screen_.setFont(&FreeSansBold12pt7b);
      screen_.setTextColor(RED);
      screen_.setCursor(margin + gap, top + areaH / 2 + 6);
      screen_.print(demoMode ? "DEMO WAIT" : "WAITING FOR CAN");
      screen_.setFont(nullptr);
    }
    lastSpeed_ = data.speedKph;
    lastSpeedValid_ = data.speedValid;
  }
  lastValid_ = data.valid;

  if (data.batteryPercent != lastBattery_ || data.rangeKm != lastRange_ ||
      data.batteryValid != lastBatteryValid_ || data.rangeValid != lastRangeValid_ ||
      lastBattery_ == 0xFF) {
    const int16_t numberSize = w < 500 ? 2 : 3;
    const int16_t batteryY = top + (w < 500 ? 42 : 72);
    const int16_t rangeY = top + smallH + gap + (w < 500 ? 42 : 72);
    screen_.fillRect(rightX + gap, top + (w < 500 ? 22 : 38), rightW - 2 * gap,
                     smallH - (w < 500 ? 25 : 44), CARD);
    screen_.setTextSize(numberSize);
    screen_.setTextColor(data.batteryValid ? WHITE : MUTED);
    screen_.setCursor(rightX + gap, batteryY);
    if (data.batteryValid) screen_.print(battery); else screen_.print("--");
    screen_.setTextSize(w < 500 ? 1 : 2);
    screen_.setTextColor(MINT);
    screen_.print("%");
    if (data.batteryValid) {
      const int16_t barX = rightX + gap;
      const int16_t barY = top + smallH - (w < 500 ? 12 : 18);
      const int16_t barW = rightW - 2 * gap;
      const int16_t barH = w < 500 ? 5 : 9;
      screen_.fillRoundRect(barX, barY, barW, barH, barH / 2, BG);
      screen_.fillRoundRect(barX, barY, barW * battery / 100, barH,
                            barH / 2, GREEN);
    }
    screen_.setTextSize(numberSize);
    screen_.setTextColor(data.rangeValid ? WHITE : MUTED);
    screen_.setCursor(rightX + gap, rangeY);
    if (data.rangeValid) screen_.print(data.rangeKm); else screen_.print("--");
    screen_.setTextSize(w < 500 ? 1 : 2);
    screen_.setTextColor(MINT);
    screen_.print(" km");
    lastBattery_ = data.batteryPercent;
    lastRange_ = data.rangeKm;
    lastBatteryValid_ = data.batteryValid;
    lastRangeValid_ = data.rangeValid;
  }

  if (data.odometerKm != lastOdometer_ || data.odometerValid != lastOdometerValid_) {
    screen_.fillRect(margin + (w < 500 ? 42 : 74), h - footerH + 2,
                     w < 500 ? 76 : 150, footerH - 8, CARD);
    screen_.setTextSize(w < 500 ? 1 : 2);
    screen_.setTextColor(data.odometerValid ? WHITE : MUTED);
    screen_.setCursor(margin + (w < 500 ? 42 : 74), h - footerH / 2 + 3);
    if (data.odometerValid) screen_.print(data.odometerKm); else screen_.print("--");
    screen_.setTextColor(MUTED);
    screen_.print(" km");
    lastOdometer_ = data.odometerKm;
    lastOdometerValid_ = data.odometerValid;
  }
}
