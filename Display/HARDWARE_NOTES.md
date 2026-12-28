# Donanım bağlantı notları

## Ekran hedefi: 7 inç dokunmatik LCD

Fiziksel hedefi **Waveshare ESP32-S3-Touch-LCD-7B** olarak belirledim: 7 inç 1024×600 renkli LCD, ST7701 ekran denetleyicisi ve GT911 kapasitif dokunmatik denetleyici tek geliştirme kartında. Bu kart, eski ESP32 DevKit + SPI ILI9341 devresinin yerine geçer; RGB ekranı mevcut TFT sürücüsüyle doğrudan çalıştırılamaz. Üretici örnekleri panel ve dokunmatiği `ESP32_Display_Panel`/LVGL ile başlatıyor. Bu projedeki mevcut Wokwi/ILI9341 sürücüsü şimdilik yalnızca görsel önizleme içindir; kartın RGB/LVGL sürücüsü ve GT911 dokunma olaylarının bağlanması ayrıca gereklidir.

## Şimdiki masaüstü denemesi

PlatformIO / Wokwi UI prototipi ESP32 DevKit + ILI9341 240×320 renkli LCD-TFT'dir. Simülatörde TFT bağlantısı:

| ILI9341 | ESP32 |
|---|---|
| VCC | 5V |
| GND | GND |
| CS | GPIO 5 |
| D/C | GPIO 2 |
| MOSI | GPIO 23 |
| SCK | GPIO 18 |

Bu simülasyon parçası 2.8 inç TFT LCD'dir; kapasitif dokunmatik girişi yoktur. Wokwi yalnızca arayüz ve buton davranışını gösterir. Wokwi modeli 5 V ile beslenmeli; RST ucu simülasyonda kullanılmadığı için bağlanmıyor. Fiziksel panel hedefi yukarıdaki 7 inç LCD dokunmatik karttır.

Wokwi devresinde iki potansiyometre vardır: **Virtual OBD Speed** hızı 0–120 km/h, **Virtual OBD Battery** bataryayı 0–100% arasında ayarlar. Düğmeyi fareyle sürükle veya potansiyometre seçiliyken ok tuşları/Page Up/Page Down kullan. Firmware bu değerlerden 0x713, 0x580 ve 0x581 sanal CAN mesajlarını oluşturup gerçek Ami CAN çözücüsüne verir. Menzil batarya yüzdesinden yaklaşık türetilir; gerçek araç menzil hesabı değildir.

Ekran siyah kalırsa önce PlatformIO `Build` işlemini yeniden çalıştır; sonra Wokwi'de simülasyonu durdurup yeniden başlat. Firmware yolu ancak başarılı derlemeden sonra oluşur. Seri monitörde başlangıç satırının görünmesi ESP32 kodunun çalıştığını doğrular. Fiziksel Waveshare panel henüz firmware ekran sürücüsüne bağlanmadı.

## Ami CAN alıcısı (deneysel)

`ami_display_obd` PlatformIO ortamı ESP32'nin TWAI denetleyicisini 500 kbit/s, listen-only modunda başlatır. ESP32'nin TWAI pinleri CAN hattına doğrudan bağlanamaz; RX/TX ile CAN-H/CAN-L arasında uygun CAN transceiver gerekir. Araç tarafında OBD-II standard pinleri 6 (CAN-H), 14 (CAN-L), 5 (sinyal şasesi) olarak belgelenmiştir; bu pin yerleşimini ve aracın kullandığı veriyolunu bağlantıdan önce ölçerek teyit et. OBD pin 16'daki araç beslemesini ESP32 pinlerine bağlama.

Çözücü, [AMI-Display açık kaynak kodunda](https://github.com/flrahe/AMI-Display/blob/main/src/main.cpp) yayımlanan 0x713, 0x580 ve 0x581 eşlemelerini uygular. Bu, 2025 Ami üzerinde doğrulanmış bir protokol kaydı değildir; gerçek araçta karşılaştırmadan gösterge olarak kullanma. Wokwi ortamı `ami_display_dev` ile sanal CAN mesajları üretir. `ami_display_obd` gerçek TWAI/CAN dinleme modu olarak kalır.

İlk denemede orijinal gösterge takılı kalsın; yalnızca uygun transceiver üzerinden dinle ve önce tezgâh kaydıyla eşlemeleri doğrula. CAN listen-only modda yazılım mesajı yollamaz. Nihai donanımda OEM gösterge soketine ara kablo hedefleniyor; pinout kesinleşmeden bağlantı çizimi yapılmamalı ve tesisat kesilmemeli.

## Büyük ekran sürücüsü

`AmiDisplay` çizim katmanı `Adafruit_GFX` arayüzüne bağlıdır. Orijinal gösterge iç açıklığı ölçülünce, seçilen panel için uyumlu GFX sürücüsü/adaptör ve çözünürlük `ami_config.h` içinde seçilecek. Panel ölçüsü, kontrolcü modeli ve arayüzü belli olmadan nihai ekran kartı seçilmemeli.

