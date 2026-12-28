#pragma once

#include <Adafruit_ILI9341.h>
#include "ami_data.h"

class AmiDisplay {
 public:
  explicit AmiDisplay(Adafruit_ILI9341 &screen) : screen_(screen) {}
  void begin();
  void render(const AmiData &data, bool demoMode);

 private:
  Adafruit_ILI9341 &screen_;
  bool initialized_ = false;
  bool lastValid_ = false;
  bool lastReady_ = false;
  bool lastCharging_ = false;
  bool hasRenderedStatus_ = false;
  bool hasRenderedGear_ = false;
  bool lastSpeedValid_ = false;
  bool lastBatteryValid_ = false;
  bool lastRangeValid_ = false;
  bool lastOdometerValid_ = false;
  uint16_t lastSpeed_ = 0xFFFF;
  uint8_t lastBattery_ = 0xFF;
  uint16_t lastRange_ = 0xFFFF;
  uint32_t lastOdometer_ = 0xFFFFFFFF;
  Gear lastGear_ = Gear::Unknown;
};
