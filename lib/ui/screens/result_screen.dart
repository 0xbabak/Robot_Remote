import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../models/task.dart';
import '../../report/pdf_report.dart';
import '../../storage/record_store.dart';
import '../../analysis/motion.dart';
import '../../models/settings.dart';
import '../widgets/common.dart';
import '../widgets/trajectory_plot.dart';
import 'video_screen.dart';

/// Read-only view of a sealed test record.
class ResultScreen extends StatefulWidget {
  const ResultScreen({super.key, required this.record, this.justFinished = false});
  final TestRecord record;
  final bool justFinished;

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  IntegrityStatus? _status;
  bool _sharing = false;

  TestRecord get r => widget.record;

  @override
  void initState() {
    super.initState();
    _verify();
  }

  Future<void> _verify() async {
    final store = context.read<RecordStore>();
    final s = await store.verify(r);
    final chain = store.statusOf(r.id);
    if (mounted) setState(() => _status = s.isOk ? chain : s);
  }

  Future<void> _sharePdf() async {
    setState(() => _sharing = true);
    try {
      final f = await buildPdfReport(r, _status ?? IntegrityStatus.ok);
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/pdf')], subject: 'Test raporu ${r.id}'));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Rapor oluşturulamadı: $e')));
    }
    if (mounted) setState(() => _sharing = false);
  }

  Future<void> _shareRaw() async {
    final store = context.read<RecordStore>();
    await SharePlus.instance.share(ShareParams(files: [XFile(store.jsonFile(r).path, mimeType: 'application/json')], subject: 'Test kaydı ${r.id}'));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final df = DateFormat('dd MMMM yyyy, HH:mm:ss', 'tr_TR');
    final tilts = [for (final e in r.telemetry) if (e['tilt'] != null) (e['tilt'] as num).toDouble()];
    final store = context.read<RecordStore>();
    final video = store.videoOf(r);
    final radius = (r.data['settings']?['stationRadiusM'] as num?)?.toDouble() ?? context.read<SettingsStore>().value.stationRadiusM;
    final path = [
      for (final row in r.track)
        if (row.length >= 3 && row[1] != null && row[2] != null) Offset(row[1]!.toDouble(), row[2]!.toDouble())
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.justFinished ? 'Test sonucu' : 'Kayıt ${r.id.split('_').first}'),
        actions: [
          IconButton(tooltip: 'Ham kaydı paylaş (JSON)', icon: const Icon(Icons.data_object), onPressed: _shareRaw),
          IconButton(
            tooltip: 'PDF rapor',
            icon: _sharing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.picture_as_pdf),
            onPressed: _sharing ? null : _sharePdf,
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.only(bottom: 24), children: [
        Card(
          color: (r.passed ? passColor : failColor).withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Row(children: [
                Icon(r.task.icon, size: 36, color: t.colorScheme.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(r.task.title, style: t.textTheme.titleLarge),
                    Text('${r.task.module}${r.expected != null ? ' · Komut: ${r.expected!.label}' : ''}'),
                  ]),
                ),
                VerdictBadge(passed: r.passed, big: true),
              ]),
              const Divider(height: 24),
              _kv('Başlangıç', df.format(r.startedAt)),
              _kv('Ölçülen süre', '${r.durationS.toStringAsFixed(2)} sn'),
              _kv('Bitiş', r.endReason),
              Row(children: [
                Icon(
                  _status == null ? Icons.hourglass_empty : (_status!.isOk ? Icons.verified : Icons.gpp_bad),
                  size: 18,
                  color: _status == null ? null : (_status!.isOk ? passColor : failColor),
                ),
                const SizedBox(width: 6),
                Text(_status?.label ?? 'Doğrulanıyor…',
                    style: TextStyle(color: _status?.isOk == false ? failColor : null, fontWeight: FontWeight.w600)),
                const Spacer(),
                const Text('Kayıt değiştirilemez', style: TextStyle(fontSize: 12)),
              ]),
            ]),
          ),
        ),
        _section('Değerlendirme', [
          for (final c in r.criteria)
            ListTile(
              dense: true,
              leading: Icon(
                c.passed ? Icons.check_circle : (c.required ? Icons.cancel : Icons.info_outline),
                color: c.passed ? passColor : (c.required ? failColor : Colors.orange),
              ),
              title: Text(c.label + (c.required ? '' : ' (bilgi)')),
              subtitle: Text(c.detail),
            ),
        ]),
        if (video != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.play_circle_fill, size: 36),
              title: const Text('Test videosu'),
              subtitle: Text(r.videoBytes == null ? 'Kamera kaydı' : '${(r.videoBytes! / 1e6).toStringAsFixed(1)} MB · özeti mühürlü'),
              trailing: IconButton(
                tooltip: 'Videoyu paylaş',
                icon: const Icon(Icons.share),
                onPressed: () => SharePlus.instance
                    .share(ShareParams(files: [XFile(video.path, mimeType: 'video/mp4')], subject: 'Test videosu ${r.id}')),
              ),
              onTap: () => Navigator.push(
                  context, MaterialPageRoute(builder: (_) => VideoScreen(file: video, title: '${r.task.title} · video'))),
            ),
          ),
        if (path.length >= 2)
          _section('Kamera izi (üstten görünüm)', [
            Padding(
              padding: const EdgeInsets.all(12),
              child: TrajectoryPlot(points: path, station: r.stationFloor, stationRadiusM: radius),
            ),
          ]),
        if (tilts.length >= 2)
          _section('Eğim (°)', [
            Padding(padding: const EdgeInsets.all(12), child: Sparkline(values: tilts, height: 80)),
          ]),
        _section('Ölçülen değerler', [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(children: [for (final m in r.metrics) _kv(m.key, m.value)]),
          ),
        ]),
        if (r.events.isNotEmpty)
          _section('Hareket olayları', [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(children: [
                for (final e in r.events)
                  _kv(
                    '${(e['t'] as num).toStringAsFixed(2)} sn',
                    eventLabel(e) + (eventDirLabel(e).isEmpty ? '' : ' · ${eventDirLabel(e)}'),
                  ),
              ]),
            ),
          ]),
        _section('Bütünlük', [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Sonuç test bitiminde otomatik hesaplanıp mühürlendi. Kayıt, zaman damgalı tüm ölçümleri içerir.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _kv('Kayıt özeti', r.hash, mono: true),
              _kv('Önceki özet', r.prevHash, mono: true),
              if (r.videoSha256 != null) _kv('Video özeti', r.videoSha256!, mono: true),
            ]),
          ),
        ]),
        if (widget.justFinished)
          Padding(
            padding: const EdgeInsets.all(16),
            child: FilledButton.icon(
              icon: const Icon(Icons.home),
              label: const Text('Ana ekrana dön'),
              onPressed: () => Navigator.popUntil(context, (route) => route.isFirst),
            ),
          ),
      ]),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          ...children,
        ]),
      );

  Widget _kv(String k, String v, {bool mono = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 140, child: Text(k, style: Theme.of(context).textTheme.bodySmall)),
          Expanded(
            child: SelectableText(v,
                style: mono
                    ? const TextStyle(fontFamily: 'monospace', fontSize: 11)
                    : const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ]),
      );
}
