#include <Arduino.h>
#include <Adafruit_GFX.h>
#include <Adafruit_ILI9341.h>

#include "ami_config.h"
#include "ami_data.h"
#include "ami_display.h"
#include "ami_can_decoder.h"
#if !AMI_DEMO_MODE && !AMI_SIM_OBD_MODE
#include <driver/twai.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#endif

// Wokwi ILI9341 için ESP32'nin varsayılan hardware SPI hatları kullanılır.
// Gerçek 7-inch AMOLED seçilince panele özel sürücü/pin planı gerekir.
Adafruit_ILI9341 panel(AMI_TFT_CS_PIN, AMI_TFT_DC_PIN);
AmiDisplay display(panel);
AmiCanDecoder canDecoder;
AmiData vehicle;
uint32_t lastRenderMs = 0;
uint16_t demoSpeedKph = 0;
uint8_t demoBatteryPercent = 78;

#if AMI_DEMO_MODE
static void updateDemoData(uint32_t nowMs) {
  vehicle.speedKph = demoSpeedKph;
  vehicle.batteryPercent = demoBatteryPercent;
  vehicle.rangeKm = (demoBatteryPercent * 7) / 10;  // Yalnızca demo tahmini.
  vehicle.odometerKm = 1234;
  vehicle.gear = Gear::Drive;
  vehicle.ready = true;
  vehicle.charging = false;
  vehicle.valid = true;
  vehicle.speedValid = vehicle.batteryValid = vehicle.rangeValid = true;
  vehicle.odometerValid = vehicle.gearValid = true;
  vehicle.lastUpdateMs = nowMs;
}
#endif

#if AMI_SIM_OBD_MODE
static void updateSimulatedObd(uint32_t nowMs) {
  const uint16_t speed = static_cast<uint16_t>(analogRead(AMI_SIM_SPEED_PIN) * 120UL / 1023);
  const uint8_t battery = static_cast<uint8_t>(analogRead(AMI_SIM_BATTERY_PIN) * 100UL / 1023);
  const uint8_t range = battery * 7 / 10;

  // Pot readings are encoded as sample CAN frames, then passed through the
  // same decoder used by the real OBD/CAN mode.
  uint8_t gearFrame[8] = {range, 1, 4, 0, 0, 0, 0, 0}; // Drive + READY
  uint8_t batteryFrame[8] = {0, 0, 0, 0, 0, battery, 0, 0};
  const uint32_t odometerTenthsKm = 123450; // Fixed virtual odometer: 12,345 km
  uint8_t motionFrame[8] = {
      0, 0, 0, 0,
      static_cast<uint8_t>(odometerTenthsKm),
      static_cast<uint8_t>(odometerTenthsKm >> 8),
      static_cast<uint8_t>(odometerTenthsKm >> 16),
      static_cast<uint8_t>(speed)};
  canDecoder.decode(0x713, gearFrame, sizeof(gearFrame), nowMs, vehicle);
  canDecoder.decode(0x580, batteryFrame, sizeof(batteryFrame), nowMs, vehicle);
  canDecoder.decode(0x581, motionFrame, sizeof(motionFrame), nowMs, vehicle);
}
#elif !AMI_DEMO_MODE
static bool startCanListenOnly() {
  twai_general_config_t general = TWAI_GENERAL_CONFIG_DEFAULT(
      static_cast<gpio_num_t>(AMI_CAN_TX_PIN),
      static_cast<gpio_num_t>(AMI_CAN_RX_PIN), TWAI_MODE_LISTEN_ONLY);
  general.tx_queue_len = 0;
  general.rx_queue_len = 32;
  const twai_timing_config_t timing = TWAI_TIMING_CONFIG_500KBITS();
  const twai_filter_config_t filter = TWAI_FILTER_CONFIG_ACCEPT_ALL();
  if (twai_driver_install(&general, &timing, &filter) != ESP_OK) return false;
  return twai_start() == ESP_OK;
}

static void readCan(uint32_t nowMs) {
  twai_message_t frame{};
  while (twai_receive(&frame, 0) == ESP_OK) {
    if (!frame.extd && !frame.rtr) {
      canDecoder.decode(frame.identifier, frame.data, frame.data_length_code,
                        nowMs, vehicle);
    }
  }
  canDecoder.expire(nowMs, vehicle);
}
#endif

void setup() {
  Serial.begin(115200);
#if AMI_DEMO_MODE
#elif AMI_SIM_OBD_MODE
  pinMode(AMI_SIM_SPEED_PIN, INPUT);
  pinMode(AMI_SIM_BATTERY_PIN, INPUT);
  analogReadResolution(10);
#endif
  panel.begin();
  panel.setRotation(1);  // Yatay UI; fiziksel hedef 7 inç 1024 x 600.
  display.begin();
#if AMI_DEMO_MODE
  updateDemoData(millis());
#elif AMI_SIM_OBD_MODE
  updateSimulatedObd(millis());
#endif
  display.render(vehicle, AMI_DEMO_MODE);  // Açılışta beklemeden ilk görüntüyü çiz.
#if AMI_DEMO_MODE
  Serial.println("Static demo mode; no CAN input.");
#elif AMI_SIM_OBD_MODE
  Serial.println("Virtual OBD mode: knobs generate synthetic CAN frames for the Ami decoder.");
#else
  if (startCanListenOnly()) Serial.println("CAN listen-only started at 500 kbit/s.");
  else Serial.println("CAN start failed; check transceiver, pins, and ESP32 TWAI support.");
#endif
}

void loop() {
  const uint32_t nowMs = millis();
#if AMI_DEMO_MODE
  updateDemoData(nowMs);
#elif AMI_SIM_OBD_MODE
  updateSimulatedObd(nowMs);
#else
  readCan(nowMs);
#endif
  if (nowMs - lastRenderMs >= 100) {
    display.render(vehicle, AMI_DEMO_MODE);
    lastRenderMs = nowMs;
  }
}
