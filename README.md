# Topolino Connect

Fiat Topolino ve Citroën Ami için BM+ adaptörüyle pasif CAN izleme, araç göstergesi, GPS rota kaydı ve Android’den iOS’a veri aktarımı sağlayan uygulama projesi. ESP32 + MCP2515 firmware’i ayrı depoda geliştirilir.

## Uygulamalar

| Uygulama | Kaynak | Kullanım |
|---|---|---|
| Android Gateway | [`AndroidGateway/`](AndroidGateway/README.md) | vLinker BM+ BLE üzerinden pasif CAN izleme, tam ekran gösterge, rota kaydı ve isteğe bağlı iOS aktarımı |
| Mac CAN Monitor | [`MacApp/`](MacApp/README.md) | vLinker BM+ BLE ile CAN izleme ve güç dengesi görünümü |
| iOS test portu | [`MyCitroenPort/`](MyCitroenPort/README.md) | Android rölesindeki canlı ve son BM+ verileri, rota geçmişi, şarj ve verimlilik ekranları, widget ve Watch |
| Swift ortak paket | [`Sources/`](Sources/) | CAN çerçeve çözümleme ve CAN çerçeve çözümleme ve BM+ yardımcı kodları |
| ESP32 firmware | [servicemensch/TopolinoInfoDisplay](https://github.com/servicemensch/TopolinoInfoDisplay) | Ayrı ESP32 + MCP2515 firmware deposu |

Proje yapısı ve veri akışı için [`docs/PROJECT_MAP.md`](docs/PROJECT_MAP.md), yerel kurulum için [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md), yayın öncesi için [`docs/RELEASE_CHECKLIST.md`](docs/RELEASE_CHECKLIST.md) dosyalarına bak.

İlk kurulum, kablolama, uygulamaların kullanımı ve sorun giderme için **[görselli kullanıcı kılavuzunu](docs/USER_GUIDE.md)** aç.

## Hızlı başlangıç

### Android

`AndroidGateway/` klasörünü Android Studio’da aç veya orada `./gradlew testDebugUnitTest lintDebug assembleDebug` çalıştır. Uygulamada **BM+ pasif izlemeyi başlat** ile vLinker BM+ adaptörünü tara. Android göstergeyi, CAN ölçümlerini ve GPS rota kaydını sunar. İsteğe bağlı röle iOS’a canlı ve son BM+ verisini yollar. Ayrıntı: [`AndroidGateway/README.md`](AndroidGateway/README.md).

### Mac

Swift ortak kodunu `swift test` ile doğrula. CAN monitörünü derleme ve seri port gereksinimleri için [Mac geliştirme notlarına](docs/DEVELOPMENT.md#mac-can-monitor) bak. Mac uygulaması BM+ bağlantısını ve güç dengesini izler. Android göstergesi hız, güç, menzil ve GPS rota izini görüntüler. iOS veriyi Android rölesinden alır.

### iOS test portu

`MyCitroenPort/MyCitroenPort.xcodeproj` Xcode ile açılır. Bu hedef Android rölesinden araç ölçümlerini ve rota geçmişini alır, bağlantı kesilince röledeki son BM+ örneğini gösterebilir.

## CAN çözümleme güveni

Android ve Swift CAN çözücüleri `0x580`, `0x581`, `0x582`, `0x593`, `0x594`, `0x713`, `0x714` kimliklerinden alan çıkarır. Bazı bit eşleşmeleri adaydır; doğrulanmamış alanlar kesin sinyal gibi gösterilmemelidir. Kanıt ve sınırlamalar [`docs/protocol_hypotheses.md`](docs/protocol_hypotheses.md) içinde açıklanır.

## Git ve veri güvenliği

`.gitignore` derleme klasörlerini, imzalı/paketlenmiş uygulamaları, ham BLE/CAN yakalamalarını, GPS yolculuk kayıtlarını, yerel yapılandırmaları ve iç içe upstream `.git` metadata’sını dışarıda tutar. Ham araç kayıtları VIN/cihaz/GPS benzeri tanımlayıcılar içerebilir; önce kişisel veriyi ayıklamadan eklemeyin. Yayın APK/IPA/bin dosyalarını Git geçmişine eklemek yerine sürümlü GitHub Release’e koyun.
