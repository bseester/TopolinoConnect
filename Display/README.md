# Citroën Ami 2025 dokunmatik LCD gösterge projesi

## Amaç

Orijinal göstergeyi fiziksel olarak değiştirebilecek, araç verilerini dokunmatik LCD'de sunan bir ünite geliştirmek. Bu klasör ilk aşamada araştırma ve masaüstü prototipi için altyapıdır. Orijinal gösterge soketinin pin dizilimi ve araç veriyolu davranışı doğrulanmadan araca takılacak adaptör tasarımı tamamlanmış sayılmaz.

## Mevcut bulgular

- Citroën kullanıcı kılavuzu gösterge alanlarını hız, sürüş konumu, batarya doluluğu, menzil/şarj süresi ve kilometre sayacı olarak tarif ediyor.
- [AMI-Display açık kaynak projesi](https://github.com/flrahe/AMI-Display) Citroën Ami / Opel Rocks-e CAN verilerini okuyup hız, vites konumu, SOC, menzil ve odometreyi gösterebiliyor. Proje OBD soketinden CAN dinliyor; gösterge soketine doğrudan takılan bir yedek gösterge değil.
- Bu nedenle yazılım/veri çözümleme araştırmasında bu proje temel alınabilir; 2025 modelin gösterge soket pinleri ayrıca teyit edilmeli.
- Çevrimiçi yedek parça kataloglarında Ami gösterge grubu `9838058680` OEM referansıyla listeleniyor. Kataloglar ekran camının ölçüsünü vermiyor; 2025 aracındaki parçayla referans uyumluluğu da siparişten önce doğrulanmalı.

## Mimari

1. **Masaüstü prototipi:** Mikrodenetleyici + CAN arayüzü + LCD dokunmatik. CAN verisini yalnız dinle; önce örnek/kayıt verisiyle ekranı geliştir.
2. **Araçta okuma:** Uygun yalıtımlı CAN arayüzüyle, öncelikle OBD bağlantısından dinleme. Hız, SOC, vites ve menzil alanlarını doğrula. Kontrol mesajı gönderme.
3. **Orijinal soket adaptörü:** Soket gövdesi, pin numaraları, besleme ve CAN hatları araç üzerinde ölçüm ve güvenilir dokümanla doğrulandıktan sonra tak-çıkar ara kablo tasarla. Orijinal tesisatı kesme.
4. **Yedek ünite:** Görünen ekran açıklığını ve gövde/PCB boşluğunu orijinal gösterge sökülmeden ölç; aynı görünen alanı kaplayan paneli seç. Uyarı lambalarının görünürlüğü, açılışta kendi kendine test, veri kaybında güvenli ekran ve düşük güç davranışını değerlendir.

## Kod altyapısı

PlatformIO/Arduino ESP32 projesi üç çalışma ortamı sunar: `ami_display_dev` Wokwi için potansiyometrelerden sanal 0x713/0x580/0x581 CAN mesajı üretir; `ami_display_obd` gerçek TWAI CAN hattını listen-only modda dinler; `ami_display_demo` sabit arayüz demosudur. Sanal mesajlar gerçek araç modundaki aynı decoder'a gider. CAN eşlemeleri yayımlanmış [AMI-Display koduna](https://github.com/flrahe/AMI-Display/blob/main/src/main.cpp) dayanır ve 2025 modelde henüz doğrulanmadı. Fiziksel ekran hedefi Waveshare ESP32-S3-Touch-LCD-7B: 7 inç, 1024×600, renkli IPS LCD ve kapasitif dokunmatik. Wokwi'deki ILI9341 yalnızca 2.8 inç LCD önizlemesidir; RGB/LVGL dokunmatik sürücüsü fiziksel hedef için henüz projeye bağlanmadı.

Projeyi VS Code + PlatformIO ile açıp Wokwi için `ami_display_dev`, gerçek CAN alıcısı denemesi için `ami_display_obd` ortamını seç. Wokwi potansiyometreleri hızı 0–120 km/h, bataryayı 0–100% arasında ayarlar; değerler simüle CAN decoder'ından geçer. Mevcut gerçek OBD firmware'i eski ESP32 DevKit pinlerine göredir. Yeni arayüz kartlı tasarımdır. Dokunma işlevi yalnızca seçilen GT911 donanım sürücüsü projeye eklendiğinde aktif olur.

Sanal devre için kökte `diagram.json` ve `wokwi.toml` hazır. PlatformIO'da `ami_display_dev` ortamını derle; Wokwi ekranında hız ve batarya potansiyometrelerini sürükleyerek değerleri değiştir. Ardından `diagram.json` dosyasını açıp **Wokwi: Start Simulator** komutunu çalıştır. Wokwi derleme yapmaz; firmware önce PlatformIO ile oluşturulmalı.

## Başlangıç ekranı

- Büyük hız değeri ve km/h
- Batarya yüzdesi ve grafik çubuk
- D / N / R / bilinmiyor vites göstergesi
- Kalan menzil
- ODO
- CAN verisi kaybolduğunda belirgin `VERİ YOK` ibaresi

Uyarı lambaları ve kritik ikazlar, orijinal göstergedeki işlevleri doğrulanmadan gizlenmemeli. Hedef ekran, gösterge grubunun dış plastik çerçevesi kadar değil, orijinal ekrandaki görünür alan kadar olmalı. İnternette 2025 Ami gösterge camının kesin ölçüsü bulunamadı; 1.3 inç modül bu hedef için uygun değil ve yalnızca breadboard/arayüz denemesinde işe yarar. Ölçümden sonra 3.5–5 inç sınıfında panel araştırılabilir; bu ölçüler şu aşamada doğrulanmış Ami ölçüsü değil.

## Donanım seçenekleri

Masaüstü UI denemesi Wokwi'deki ESP32 DevKit + ILI9341 LCD ile yapılır. Fiziksel geliştirme paneli ekran ve ESP32-S3'ü tek kartta birleştirir, dokunmatik için GT911 kullanır; kartta CAN bağlantısı da bulunur. Araç soketi bağlantısı ve güç koruması ayrıca tasarlanmalıdır.

## Maliyet tahmini (Türkiye, 19.10.2026)

Fiyatlar yaklaşık çevrimiçi perakende aralıklarıdır; kargo, gümrük ve stok farkı dahil değildir. Soket adaptörü ve kutu için fiyat, araç üzerindeki parça numarası belirlenmeden varsayımsaldır.

| Kalem | Adet | Tahmini TL | Not |
|---|---:|---:|---|
| ESP32 geliştirme kartı | 1 | 450–900 | ESP32-S3 seçilirse CAN denetleyicisi özelliklerini kontrol et |
| 1.3 inç 128×64 I2C OLED (opsiyonel) | 1 | 200–500 | Yalnızca ilk yazılım/arayüz masaüstü denemesi |
| 7 inç 1024×600 LCD dokunmatik ESP32-S3 kartı | 1 | **Fiyat belirlenecek** | Waveshare ESP32-S3-Touch-LCD-7B hedef model; Türkiye fiyatı ve stok ayrıca kontrol edilmeli |
| CAN arayüzü | 1 | 300–1.200 | Tercihen izole; MCP2515 modül ucuz olsa da nihai araç kurulumu için önermiyoruz |
| Otomotive uygun 12 V → 5 V besleme ve koruma | 1 | 300–900 | Sadece araçtan beslenecek sürümde |
| Kablo, sigorta, prototip kartı, konnektörler | 1 set | 250–700 | Bench prototip ve bağlantı sarfı |
| Sokete takılan eşleşen konnektör/ara kablo | 1 | 500–1.500+ | Pin ve parça numarası bulununca kesinleşir |
| Özel ön panel/kasa ve sabitleme | 1 | 300–1.000 | Basit 3D baskı varsayımı |
| **Masaüstü küçük ekran prototipi** |  | **1.200–3.000** | Yalnızca yazılım/CAN denemesi; gösterge ölçüsünde panel hariç |
| **7 inç dokunmatik prototip** |  | **Ekran kartı fiyatı hariç: 2.100–6.200** | Panel kartı eklendiğinde maliyet güncellenecek |
| **Araçta tak-çıkar prototip** |  | **Ekran kartı/konnektör fiyatı bekleniyor** | Soket adapteri ve korumalı güç seçildikten sonra hesaplanacak |

Fiyat referansları: [ESP32 kartları](https://www.akakce.com/elektronik-kart/en-ucuz-esp32-esp-32s-wifi-bluetooth-dual-mode-gelistirme-karti-fiyati%2C1255409239.html), [Ami gösterge OEM referansı](https://www.b-parts.com/auto-parts/electrical-and-electronic/instrument-cluster-citroen-ami-9a_-2020-30431341), [MCP2515 CAN modülü örneği](https://www.akakce.com/elektronik-devre-elemani/en-ucuz-robotistan-robotistan-mcp2515-canbus-spi-haberlesme-modulu-fiyati%2C1106097484.html), [12 V–5 V dönüştürücü örneği](https://www.motorobit.com/dc-dc-12vtan-5va-3a-voltaj-dusurucu-usb-cikisli).

## İlerleme kapıları

- [ ] 2025 Ami gösterge parça numarasını ve soket fotoğrafını bul
- [ ] Soket pin numaralarını ve 12 V/şase/CAN hatlarını doğrula
- [ ] CAN mesajlarını salt-okuma biçiminde kaydet ve alanlarla eşleştir
- [ ] Masaüstü OLED arayüzünü örnek verilerle hazırla
- [ ] Sokete zarar vermeyen ara kabloyu çiz ve tezgâhta doğrula
- [ ] Araçta önce yalnız okuma yap; orijinal göstergeyi devreden çıkarmadan karşılaştır
- [ ] Uyarı lambaları ve tüm temel değerler doğrulanmadan orijinal ekranı sökme
