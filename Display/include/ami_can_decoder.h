#pragma once

#include "ami_data.h"

// Bilinmeyen mesajları özellikle çözümlenmiş araç değerleri gibi göstermiyoruz.
// Gerçek CAN ID/byte/ölçek eşlemesi kaydedilmiş Ami verisiyle doğrulanınca ekle.
class AmiCanDecoder {
 public:
  bool decode(uint32_t id, const uint8_t *data, uint8_t length,
              uint32_t nowMs, AmiData &out);
  void expire(uint32_t nowMs, AmiData &out);
 private:
  uint32_t speedAt_ = 0, batteryAt_ = 0, rangeAt_ = 0;
  uint32_t odometerAt_ = 0, gearAt_ = 0;
};

