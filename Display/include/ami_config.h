#pragma once

// Varsayılan masaüstü prototipi; gerçek araç modu ayrı PlatformIO ortamında.
#ifndef AMI_DEMO_MODE
#define AMI_DEMO_MODE 1
#endif
#ifndef AMI_SIM_OBD_MODE
#define AMI_SIM_OBD_MODE 0
#endif

// Fiziksel hedef: 7 inç yatay kapasitif dokunmatik LCD, 1024x600.
// Wokwi önizlemesi hâlâ 2.8 inç ILI9341 LCD kullanır.
#define AMI_DISPLAY_WIDTH 1024
#define AMI_DISPLAY_HEIGHT 600
#define AMI_TFT_CS_PIN 5
#define AMI_TFT_DC_PIN 2

// Wokwi virtual OBD controls: analog knobs generate synthetic CAN frames.
#define AMI_SIM_SPEED_PIN 34
#define AMI_SIM_BATTERY_PIN 35

// ESP32 TWAI pinleri; denetleyici listen-only çalışır.
#define AMI_CAN_RX_PIN 27
#define AMI_CAN_TX_PIN 14
#define AMI_CAN_BITRATE 500000

