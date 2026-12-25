import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../eval/evaluator.dart';
import '../../models/settings.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<SettingsStore>();
    final s = store.value;
    final t = Theme.of(context);

    Widget slider(String title, String unit, double value, double min, double max, int div, ValueChanged<double> on,
            {int decimals = 0, String? help}) =>
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text(title, style: t.textTheme.titleSmall)),
              Text('${value.toStringAsFixed(decimals)} $unit', style: const TextStyle(fontWeight: FontWeight.bold)),
            ]),
            if (help != null) Text(help, style: t.textTheme.bodySmall),
            Slider(value: value.clamp(min, max), min: min, max: max, divisions: div, onChanged: on),
          ]),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Ayarlar')),
      body: ListView(padding: const EdgeInsets.only(bottom: 32), children: [
        Card(
          child: Column(children: [
            slider('Devrilme açısı', '°', s.fallAngleDeg, 20, 80, 60, (v) => store.update(s.copyWith(fallAngleDeg: v)),
                help: 'Bu açıyı aşan eğim devrilme sayılır.'),
            slider('Toparlanma eşiği', '°', s.recoverAngleDeg, 3, 20, 17,
                (v) => store.update(s.copyWith(recoverAngleDeg: v)),
                help: 'Bu açının üstünde robot "toparlanıyor" gösterilir.'),
            slider('İstasyona yakınlık', 'cm', s.stationRadiusM * 100, 5, 40, 35,
                (v) => store.update(s.copyWith(stationRadiusM: v / 100)),
                help: 'Robotun üstündeki işaretçi, istasyonun üstündeki işaretçiye yatayda bu kadar yakın olup 2 sn '
                    'hareketsiz kalırsa robot istasyona kenetlenmiş sayılır. Robot şarjdayken iki işaretçi arasındaki '
                    'mesafeden biraz büyük seçin.'),
            slider('Hareket eşiği (kamera)', 'cm/s', s.moveSpeedMps * 100, 2, 20, 18,
                (v) => store.update(s.copyWith(moveSpeedMps: v / 100))),
            slider('Dönüş eşiği (kamera)', '°/s', s.turnRateDps, 5, 60, 55, (v) => store.update(s.copyWith(turnRateDps: v))),
            SwitchListTile(
              title: const Text('Testi videoya kaydet'),
              subtitle: const Text('Test boyunca kamera görüntüsü kayda eklenir ve özeti (SHA-256) mühürlenir.'),
              value: s.recordVideo,
              onChanged: (v) => store.update(s.copyWith(recordVideo: v)),
            ),
            SwitchListTile(
              title: const Text('Yüksek çözünürlük'),
              subtitle: const Text('Kameranın en yüksek çözünürlüğü (normalde 1080p). Küçük işaretçiler uzaktan daha iyi okunur; telefon yavaşlarsa kapatın.'),
              value: s.highResolution,
              onChanged: (v) => store.update(s.copyWith(highResolution: v)),
            ),
            TextButton(onPressed: () => store.update(const AppSettings()), child: const Text('Varsayılanlara dön')),
          ]),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Şartname sınırları (sabit)', style: t.textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                '• Statik denge: ${Spec.staticBalanceS.toInt()} sn\n'
                '• Yönlendirme: ${Spec.minDistanceM}–${Spec.maxDistanceM} m\n'
                '• Şarj: yerleşmeden sonra ≤ ${Spec.chargeDeadlineS.toInt()} sn\n'
                '• Bütünleşik görevde bekleme: ≥ ${Spec.integratedWaitS.toInt()} sn\n'
                '• İletişim: 1 Hz, kesinti ≤ ${Spec.maxLinkGapS.toInt()} sn',
                style: t.textTheme.bodyMedium,
              ),
            ]),
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Robot iletişim protokolü', style: t.textTheme.titleMedium),
              const SizedBox(height: 8),
              const SelectableText(
                'Uygulama → robot\n'
                '{"t":"ping","seq":17}          her saniye\n'
                '{"t":"cmd","c":"fwd"}          fwd|back|left|right (basılı tutulurken)\n'
                '{"t":"test","ev":"start",...}  bilgi amaçlı\n\n'
                'Robot → uygulama (her ping için, en az 1 Hz)\n'
                '{"t":"tel","seq":17,"bat":82,"chg":0,"tilt":-2.4}\n\n'
                'bat:  pil seviyesi (%)\n'
                'chg:  şarj oluyor mu (0/1)\n'
                'tilt: eğim açısı (°)\n'
                'Hareket, yön, mesafe, konum ve eğim test sırasında\n'
                'telefon kamerasıyla (ArUco işaretçisi) ölçülür.\n'
                'Her mesaj tek satır JSON, sonunda \\n.\n'
                'Ayrı bir dur komutu yoktur: komut 500 ms gelmezse\nrobot kendisi durmalıdır.',
                style: TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
