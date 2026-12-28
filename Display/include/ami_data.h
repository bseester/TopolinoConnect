#pragma once

#include <stdint.h>

enum class Gear : uint8_t { Unknown, Neutral, Drive, Reverse };

struct AmiData {
  uint16_t speedKph = 0;
  uint8_t batteryPercent = 0;
  uint16_t rangeKm = 0;
  uint32_t odometerKm = 0;
  Gear gear = Gear::Unknown;
  bool ready = false;
  bool charging = false;
  bool valid = false;
  bool speedValid = false;
  bool batteryValid = false;
  bool rangeValid = false;
  bool odometerValid = false;
  bool gearValid = false;
  uint32_t lastUpdateMs = 0;
};

