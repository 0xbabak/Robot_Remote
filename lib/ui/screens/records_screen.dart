import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/task.dart';
import '../../storage/record_store.dart';
import '../widgets/common.dart';
import 'result_screen.dart';

class RecordsScreen extends StatefulWidget {
  const RecordsScreen({super.key});

  @override
  State<RecordsScreen> createState() => _RecordsScreenState();
}

class _RecordsScreenState extends State<RecordsScreen> {
  TaskType? _filter;
  bool _verifying = false;

  Future<void> _verifyAll() async {
    setState(() => _verifying = true);
    final store = context.read<RecordStore>();
    await store.reload();
    if (!mounted) return;
    setState(() => _verifying = false);
    final bad = store.records.where((r) => !store.statusOf(r.id).isOk).length;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(bad == 0
          ? '${store.records.length} kaydın tamamı doğrulandı, zincir sağlam.'
          : '$bad kayıtta bütünlük sorunu bulundu!'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<RecordStore>();
    final all = store.records;
    final list = _filter == null ? all : all.where((r) => r.task == _filter).toList();
    final df = DateFormat('dd.MM.yyyy HH:mm', 'tr_TR');
    final passed = list.where((r) => r.passed).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Test kayıtları'),
        actions: [
          IconButton(
            tooltip: 'Tüm kayıtları doğrula',
            icon: _verifying
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.verified_user),
            onPressed: _verifying ? null : _verifyAll,
          ),
        ],
      ),
      body: Column(children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(children: [
            ChoiceChip(label: const Text('Tümü'), selected: _filter == null, onSelected: (_) => setState(() => _filter = null)),
            for (final t in TaskType.values) ...[
              const SizedBox(width: 6),
              ChoiceChip(label: Text(t.title), selected: _filter == t, onSelected: (_) => setState(() => _filter = t)),
            ],
          ]),
        ),
        if (list.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(children: [
              Text('${list.length} test · $passed geçti · ${list.length - passed} kaldı',
                  style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        Expanded(
          child: list.isEmpty
              ? const Center(child: Text('Henüz kayıt yok'))
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final r = list[i];
                    final st = store.statusOf(r.id);
                    return Card(
                      child: ListTile(
                        leading: Icon(r.task.icon, color: Theme.of(context).colorScheme.primary),
                        title: Text(
                            '${r.task.title}${r.expected != null ? ' · ${r.expected!.label}' : ''}'),
                        subtitle: Text('${df.format(r.startedAt)} · ${r.durationS.toStringAsFixed(1)} sn\n${r.endReason}'),
                        isThreeLine: true,
                        trailing: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          VerdictBadge(passed: r.passed),
                          const SizedBox(height: 4),
                          Icon(st.isOk ? Icons.verified : Icons.gpp_bad, size: 16, color: st.isOk ? passColor : failColor),
                        ]),
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ResultScreen(record: r))),
                      ),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
