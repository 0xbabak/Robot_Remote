import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/calibration.dart';
import '../../models/task.dart';
import '../../storage/record_store.dart';
import '../widgets/common.dart';
import 'calibration_screen.dart';
import 'records_screen.dart';
import 'result_screen.dart';
import 'test_run_screen.dart';

class TestsTab extends StatelessWidget {
  const TestsTab({super.key});

  Future<void> _confirmClear(BuildContext context) async {
    final store = context.read<RecordStore>();
    final n = store.records.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        icon: const Icon(Icons.delete_forever, color: failColor),
        title: const Text('Tüm kayıtlar silinsin mi?'),
        content: Text('$n test kaydı ve videoları kalıcı olarak silinir. Bu işlem geri alınamaz.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: failColor),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Hepsini sil'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await store.clearAll();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$n kayıt silindi')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final records = context.watch<RecordStore>().records;
    final cal = context.watch<CalibrationStore>().value;
    final calOk = cal.hasStation;
    final df = DateFormat('dd.MM HH:mm', 'tr_TR');

    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
        child: Text('Bir test seçin. Sonuç otomatik değerlendirilir ve değiştirilemez olarak kaydedilir.',
            style: t.textTheme.bodyMedium),
      ),
      Card(
        color: calOk ? null : Colors.orange.shade50,
        child: ListTile(
          leading: Icon(Icons.videocam_outlined, color: calOk ? passColor : Colors.orange),
          title: const Text('Kamera kurulumu (QR)'),
          subtitle: Text(calOk
              ? 'QR ${(cal.qrSizeM * 100).toStringAsFixed(1)} cm · istasyon kayıtlı'
                  '${cal.hasDock ? ' · şarj konumu kayıtlı' : ''}'
              : 'Telefonu robotun yanına sabitleyin ve QR kodlarını tanıtın'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const CalibrationScreen())),
        ),
      ),
      for (final task in TaskType.values)
        Card(
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TestRunScreen(task: task))),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(color: t.colorScheme.primaryContainer, borderRadius: BorderRadius.circular(12)),
                  child: Icon(task.icon, color: t.colorScheme.onPrimaryContainer),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(task.title, style: t.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(task.metric, style: t.textTheme.bodySmall),
                  ]),
                ),
                Text(task.module, style: t.textTheme.labelSmall),
                const Icon(Icons.chevron_right),
              ]),
            ),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 8, 4),
        child: Row(children: [
          Text('Son sonuçlar', style: t.textTheme.titleMedium),
          const Spacer(),
          if (records.isNotEmpty) ...[
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: failColor),
              onPressed: () => _confirmClear(context),
              icon: const Icon(Icons.delete_sweep_outlined, size: 18),
              label: const Text('Temizle'),
            ),
            TextButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RecordsScreen())),
              child: Text('Tümü (${records.length})'),
            ),
          ],
        ]),
      ),
      if (records.isEmpty)
        Padding(
          padding: const EdgeInsets.all(20),
          child: Text('Henüz test yapılmadı.', style: t.textTheme.bodyMedium, textAlign: TextAlign.center),
        ),
      for (final r in records.take(5))
        Card(
          child: ListTile(
            leading: Icon(r.task.icon),
            title: Text(r.task.title),
            subtitle: Text('${df.format(r.startedAt)} · ${r.durationS.toStringAsFixed(1)} sn'),
            trailing: VerdictBadge(passed: r.passed),
            onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ResultScreen(record: r))),
          ),
        ),
    ]);
  }
}
