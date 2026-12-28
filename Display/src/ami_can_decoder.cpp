#include "ami_can_decoder.h"

bool AmiCanDecoder::decode(uint32_t id, const uint8_t *data, uint8_t length,
                           uint32_t nowMs, AmiData &out) {
  if (!data) return false;
  switch (id) {
    case 0x713: {
      if (length < 4) return false;
      out.rangeKm = data[0] & 0x7F;
      out.rangeValid = true;
      rangeAt_ = nowMs;
      const uint8_t code = (data[0] >> 7) | ((data[1] & 1) << 1);
      if (code <= 2) {
        out.gear = code == 0 ? Gear::Reverse : code == 1 ? Gear::Neutral : Gear::Drive;
        out.gearValid = true;
        gearAt_ = nowMs;
      }
      out.ready = (data[2] & 0x04) != 0;
      break;
    }
    case 0x580:
      if (length < 6 || data[5] > 100) return false;
      out.batteryPercent = data[5];
      out.batteryValid = true;
      batteryAt_ = nowMs;
      break;
    case 0x581:
      if (length < 8) return false;
      out.odometerKm = (static_cast<uint32_t>(data[6]) << 16 |
                        static_cast<uint32_t>(data[5]) << 8 | data[4]) / 10;
      out.speedKph = data[7];
      out.odometerValid = out.speedValid = true;
      odometerAt_ = speedAt_ = nowMs;
      break;
    default:
      return false;
  }
  out.valid = out.speedValid || out.batteryValid || out.rangeValid ||
              out.odometerValid || out.gearValid;
  out.lastUpdateMs = nowMs;
  return true;
}

void AmiCanDecoder::expire(uint32_t nowMs, AmiData &out) {
  constexpr uint32_t LIVE_MS = 2000, HELD_MS = 10000;
  if (out.speedValid && nowMs - speedAt_ > LIVE_MS) out.speedValid = false;
  if (out.gearValid && nowMs - gearAt_ > LIVE_MS) {
    out.gearValid = false;
    out.gear = Gear::Unknown;
    out.ready = false;
  }
  if (out.batteryValid && nowMs - batteryAt_ > HELD_MS) out.batteryValid = false;
  if (out.rangeValid && nowMs - rangeAt_ > HELD_MS) out.rangeValid = false;
  if (out.odometerValid && nowMs - odometerAt_ > HELD_MS) out.odometerValid = false;
  out.valid = out.speedValid || out.batteryValid || out.rangeValid ||
              out.odometerValid || out.gearValid;
}

