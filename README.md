# Robot İzleme — Mobil Uygulama (Modül D)

İki Tekerlekli Ev İçi Hasta Destek Robotu için mobil izleme, manuel kontrol ve test değerlendirme uygulaması (Flutter, Android/iOS).

## Ekranlar

| Sekme | İçerik |
|---|---|
| **Panel** | Robotun anlık durumu (dengede / hareket / dönüş / toparlanma / devrildi), pil, şarj, eğim göstergesi, mesafe sensörü, 38 kHz IR istasyon işareti, IMU yönü, ilaç kutusu |
| **Kontrol** | Basılı tutunca sürme (ileri, geri, sola, sağa), büyük **DUR** tuşu, **İstasyona git** (otonom şarj) |
| **Testler** | Şartnamedeki 4 test, otomatik değerlendirme, değiştirilemez kayıtlar, PDF rapor |

Sağ üstteki bağlantı etiketinden robota bağlanılır: **Wi-Fi** (WebSocket veya TCP), **Bluetooth LE** (Nordic UART / HM-10) veya donanımsız deneme için **Simülatör**.

## Robot ↔ Uygulama protokolü

Her mesaj tek satır JSON'dur ve `\n` ile biter.

**Uygulama → robot**

```
{"t":"ping","seq":17}            her saniye (1 Hz)
{"t":"cmd","c":"fwd"}            fwd | back | left | right | stop | dock
{"t":"test","ev":"start","task":"charging"}   bilgi amaçlı, yok sayılabilir
```

Manuel sürüşte komut, tuş basılı tutulduğu sürece 200 ms'de bir tekrarlanır. **Robot 500 ms boyunca komut almazsa kendiliğinden durmalıdır.** Bu güvenlik kuralıdır. `dock` alındığında robot istasyonu IR ile bulup kendisi yerleşir.

**Robot → uygulama** (her ping'e yanıt olarak; hareket ölçümü için tercihen 5 Hz, şarj durumu değişince hemen)

```
{"t":"tel","seq":17,"bat":82,"chg":0,"tilt":-2.4,"dist":143.5,"ir":2,"yaw":12.5,"mot":"fwd","box":1}
```

| Alan | Anlamı | Zorunlu |
|---|---|---|
| `bat` | Pil, % | evet |
| `chg` | Şarj devresinin CHG/STAT çıkışı (0/1) | evet |
| `tilt` | Gövde eğimi, derece (0 = dik) | evet |
| `dist` | Mesafe sensörü, cm (öne bakan; duvara/istasyona uzaklık) | yön, mesafe ve şarj testleri için |
| `ir` | 38 kHz alıcı: 0 = yok, 1 = sol, 2 = orta, 4 = sağ (toplanabilir) | şarj testi için |
| `yaw` | IMU yön açısı, derece, sola dönüş + | dönüş testleri için |
| `box` | Kutu yük sensörü (0/1) | bütünleşik görev için |
| `mot`, `v`, `dock`, `seq`, `ms` | Robotun hareketi, voltaj, yerleşme, ping no, çalışma süresi | hayır |

Çok basit yazılımlar için `bat=82;chg=0;tilt=-2.4;dist=143` biçimi de kabul edilir.

## Testler nasıl değerlendirilir

Hareket, robotun gönderdiği sensör verisinden ölçülür:

- **İleri/geri hareket ve kat edilen mesafe:** mesafe sensörü okumasının değişimi (dönüş sırasındaki ve ani sıçrayan okumalar sayılmaz).
- **Dönüş:** IMU yaw değişimi.
- **Toparlanma / devrilme:** eğim açısı.
- **İstasyon:** IR işareti ve mesafe sensörü (≤ ayarlardaki istasyon mesafesi).

| Test | Geçme koşulu |
|---|---|
| Statik Denge | 30 sn devrilmeden dengede kalma |
| Robot Yönlendirmesi | Seçilen komut yönünde 0,8–1,2 m (dönüşlerde 60–120°) |
| Şarj Etme | Şarjsız başlar, IR ile istasyonu bulur, yerleşmeden sonra ≤ 5 sn içinde CHG |
| Bütünleşik Görev | Kutu düşmez, ≥ 5 sn bekleme, ≥ 0,8 m yol, istasyonda ≤ 5 sn içinde şarj |

Tüm testlerde ek olarak: devrilme olmamalı ve kablosuz bağlantı 2 sn'den uzun kopmamalıdır.

"Testi Başlat"a basılan an başlangıç zaman damgasıdır. Test kendiliğinden biter (30 sn doldu, robot durdu, şarj başladı, kutu düştü) ya da "Testi Bitir" ile bitirilir. İptal edilen testler de **KALDI** olarak kaydedilir.

**Kayıt bütünlüğü:** Her kayıt, ölçütleri, ölçümleri, zaman damgalı telemetri günlüğünü ve bir önceki kaydın özetini içeren bir SHA-256 özetiyle mühürlenir. Bir kayıt elle değiştirilir veya silinirse uygulama bunu "değiştirilmiş" / "zincir bozuk" olarak gösterir.

## Geliştirme

```
flutter pub get
flutter test          # değerlendirme mantığı birim testleri
flutter run
```

Kod yapısı: `lib/link` (bağlantı + simülatör), `lib/analysis` (sensörden hareket tespiti), `lib/eval` (geçti/kaldı kuralları), `lib/storage` (mühürlü kayıtlar), `lib/report` (PDF), `lib/ui` (ekranlar).
