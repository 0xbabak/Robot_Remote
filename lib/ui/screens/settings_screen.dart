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
            slider('İstasyon mesafesi', 'cm', s.dockDistanceCm, 2, 40, 38,
                (v) => store.update(s.copyWith(dockDistanceCm: v)),
                help: 'Mesafe sensörü bu değerin altındaysa robot istasyonda kabul edilir.'),
            slider('Hareket eşiği', 'cm/s', s.moveSpeedCmps, 1, 15, 14,
                (v) => store.update(s.copyWith(moveSpeedCmps: v))),
            slider('Dönüş eşiği', '°/s', s.turnRateDps, 5, 60, 55, (v) => store.update(s.copyWith(turnRateDps: v))),
            SwitchListTile(
              title: const Text('Mesafe sensörü öne bakıyor'),
              subtitle: const Text('Kapalıysa sensör arkaya bakar kabul edilir.'),
              value: s.sensorFacesFront,
              onChanged: (v) => store.update(s.copyWith(sensorFacesFront: v)),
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
                '{"t":"cmd","c":"fwd"}          fwd|back|left|right|stop|dock\n'
                '{"t":"test","ev":"start",...}  bilgi amaçlı\n\n'
                'Robot → uygulama (her ping için; tercihen 5 Hz)\n'
                '{"t":"tel","seq":17,"bat":82,"chg":0,\n'
                ' "tilt":-2.4,"dist":143.5,"ir":2,\n'
                ' "yaw":12.5,"mot":"fwd","box":1}\n\n'
                'dist: mesafe sensörü (cm)\n'
                'ir:   38 kHz alıcı, 0=yok 1=sol 2=orta 4=sağ\n'
                'yaw:  IMU yön açısı (°, sola +)\n'
                'Her mesaj tek satır JSON, sonunda \\n.\n'
                'Manuel komut 500 ms gelmezse robot durmalıdır.',
                style: TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
