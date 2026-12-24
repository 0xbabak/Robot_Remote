import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/task.dart';
import '../storage/record_store.dart';
import '../analysis/motion.dart';

/// Builds a printable test report (Turkish) and returns the file.
Future<File> buildPdfReport(TestRecord r, IntegrityStatus status) async {
  final base = pw.Font.ttf(await rootBundle.load('assets/fonts/roboto-regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/roboto-bold.ttf'));
  final doc = pw.Document(title: 'Test raporu ${r.id}', author: 'Robot İzleme');
  final df = DateFormat('dd.MM.yyyy HH:mm:ss', 'tr_TR');
  const passColor = PdfColor.fromInt(0xFF2E7D32), failColor = PdfColor.fromInt(0xFFC62828);

  PdfPoint? pt(Map<String, dynamic> e, String k) =>
      e[k] == null ? null : PdfPoint((e['t'] as num).toDouble(), (e[k] as num).toDouble());
  final tilt = [for (final e in r.telemetry) pt(e, 'tilt')].whereType<PdfPoint>().toList();
  final path = [
    for (final row in r.track)
      if (row.length >= 3 && row[1] != null && row[2] != null) PdfPoint(row[1]!.toDouble(), row[2]!.toDouble())
  ];
  final st = r.stationFloor;
  final radius = (r.data['settings']?['stationRadiusM'] as num?)?.toDouble() ?? 0.15;

  pw.Widget kv(String k, String v) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.SizedBox(width: 150, child: pw.Text(k, style: const pw.TextStyle(color: PdfColors.grey700))),
          pw.Expanded(child: pw.Text(v)),
        ]),
      );

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(32),
    theme: pw.ThemeData.withFont(base: base, bold: bold).copyWith(
      defaultTextStyle: pw.TextStyle(font: base, fontSize: 9.5),
    ),
    header: (ctx) => pw.Container(
      alignment: pw.Alignment.centerLeft,
      margin: const pw.EdgeInsets.only(bottom: 8),
      child: pw.Text('İki Tekerlekli Ev İçi Hasta Destek Robotu · Mobil görsel ölçüm ve değerlendirme raporu',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600)),
    ),
    footer: (ctx) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
      pw.Text('Kayıt ${r.id} · SHA-256 ${r.hash.substring(0, 16)}…',
          style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600)),
      pw.Text('Sayfa ${ctx.pageNumber}/${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 7.5, color: PdfColors.grey600)),
    ]),
    build: (ctx) => [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text('${r.task.title} (${r.task.module})', style: pw.TextStyle(font: bold, fontSize: 18)),
            pw.SizedBox(height: 2),
            pw.Text('Başarı ölçütü: ${r.task.metric}'),
            if (r.expected != null) pw.Text('Verilen komut: ${r.expected!.label}'),
          ]),
        ),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: pw.BoxDecoration(color: r.passed ? passColor : failColor, borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Text(r.passed ? 'GEÇTİ' : 'KALDI', style: pw.TextStyle(font: bold, fontSize: 20, color: PdfColors.white)),
        ),
      ]),
      pw.SizedBox(height: 10),
      kv('Test başlangıcı', df.format(r.startedAt)),
      kv('Ölçülen süre', '${r.durationS.toStringAsFixed(2)} sn'),
      kv('Bitiş nedeni', r.endReason),
      kv('Bağlantı', '${(r.data['link'] as Map?)?['kind'] ?? '-'} · ${(r.data['link'] as Map?)?['endpoint'] ?? ''}'),
      pw.SizedBox(height: 12),
      pw.Text('Değerlendirme ölçütleri', style: pw.TextStyle(font: bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      pw.TableHelper.fromTextArray(
        headers: ['Ölçüt', 'Ölçülen', 'Sonuç'],
        data: [
          for (final c in r.criteria)
            [c.label + (c.required ? '' : ' (bilgi)'), c.detail, c.passed ? 'GEÇTİ' : (c.required ? 'KALDI' : '—')],
        ],
        headerStyle: pw.TextStyle(font: bold, color: PdfColors.white),
        headerDecoration: const pw.BoxDecoration(color: PdfColors.blueGrey800),
        cellAlignments: {2: pw.Alignment.center},
        columnWidths: {0: const pw.FlexColumnWidth(3), 1: const pw.FlexColumnWidth(4), 2: const pw.FlexColumnWidth(1.2)},
      ),
      pw.SizedBox(height: 12),
      pw.Text('Ölçülen değerler', style: pw.TextStyle(font: bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      for (final m in r.metrics) kv(m.key, m.value),
      if (tilt.length >= 2 || path.length >= 2) ...[
        pw.SizedBox(height: 12),
        pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          if (tilt.length >= 2)
            pw.Expanded(
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('Eğim açısı (°) – zaman', style: pw.TextStyle(font: bold)),
                pw.SizedBox(height: 4),
                _lineChart(tilt, symmetric: true, color: PdfColors.deepOrange),
              ]),
            ),
          if (tilt.length >= 2 && path.length >= 2) pw.SizedBox(width: 12),
          if (path.length >= 2)
            pw.Expanded(
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text('Kamera izi – üstten görünüm (m)', style: pw.TextStyle(font: bold)),
                pw.SizedBox(height: 4),
                _trajectory(path, st == null ? null : PdfPoint(st.dx, st.dy), radius),
              ]),
            ),
        ]),
      ],
      if (r.events.isNotEmpty) ...[
        pw.SizedBox(height: 12),
        pw.Text('Hareket olayları (kameradan)', style: pw.TextStyle(font: bold, fontSize: 12)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: ['t (sn)', 'Durum', 'Yön'],
          data: [
            for (final e in r.events)
              [
                (e['t'] as num).toStringAsFixed(2),
                eventLabel(e),
                eventDirLabel(e),
              ],
          ],
          headerStyle: pw.TextStyle(font: bold),
          cellStyle: const pw.TextStyle(fontSize: 8.5),
        ),
      ],
      if (r.telemetry.isNotEmpty) ...[
        pw.SizedBox(height: 12),
        pw.Text('Robottan alınan durum bilgisi (1 Hz)', style: pw.TextStyle(font: bold, fontSize: 12)),
        pw.SizedBox(height: 4),
        pw.TableHelper.fromTextArray(
          headers: ['t (sn)', 'Pil (%)', 'Şarj', 'Eğim (°)'],
          data: [
            for (final e in r.telemetry)
              [
                (e['t'] as num).toStringAsFixed(2),
                e['bat']?.toString() ?? '-',
                e['chg'] == true ? 'VAR' : 'yok',
                e['tilt']?.toString() ?? '-',
              ],
          ],
          headerStyle: pw.TextStyle(font: bold),
          cellStyle: const pw.TextStyle(fontSize: 8),
        ),
      ],
      pw.SizedBox(height: 14),
      pw.Text('Bütünlük', style: pw.TextStyle(font: bold, fontSize: 12)),
      pw.SizedBox(height: 4),
      kv('Doğrulama', status.label),
      kv('Kayıt özeti (SHA-256)', r.hash),
      kv('Önceki kayıt özeti', r.prevHash),
      if (r.videoFile != null) kv('Test videosu', '${r.videoFile} (${((r.videoBytes ?? 0) / 1e6).toStringAsFixed(1)} MB)'),
      if (r.videoSha256 != null) kv('Video özeti (SHA-256)', r.videoSha256!),
      pw.SizedBox(height: 4),
      pw.Text(
        'Sonuç, test bitiminde uygulama tarafından otomatik hesaplanmış ve kayıt anında mühürlenmiştir. Kayıt özeti; '
        'ölçütleri, ölçülen değerleri, kamera izini, zaman damgalı telemetri günlüğünü, test videosunun özetini ve bir önceki kaydın özetini kapsar. '
        'Bu değerlerden herhangi biri sonradan değiştirilirse uygulama kaydı "değiştirilmiş" olarak gösterir.',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
      ),
    ],
  ));

  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}/rapor_${r.id}.pdf');
  await f.writeAsBytes(await doc.save());
  return f;
}

pw.Widget _lineChart(List<PdfPoint> pts, {required bool symmetric, required PdfColor color}) {
  return pw.Container(
    height: 150,
    decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400)),
    child: pw.CustomPaint(
      size: const PdfPoint(240, 150),
      painter: (PdfGraphics g, PdfPoint size) {
        final t0 = pts.first.x, t1 = math.max(pts.last.x, t0 + 1);
        var lo = pts.map((p) => p.y).reduce(math.min), hi = pts.map((p) => p.y).reduce(math.max);
        if (symmetric) {
          final lim = math.max(10.0, math.max(lo.abs(), hi.abs()));
          lo = -lim;
          hi = lim;
        }
        if (hi - lo < 1) hi = lo + 1;
        const pad = 8.0;
        PdfPoint m(double t, double v) => PdfPoint(
            pad + (t - t0) / (t1 - t0) * (size.x - 2 * pad), pad + (v - lo) / (hi - lo) * (size.y - 2 * pad));
        if (symmetric) {
          final a = m(t0, 0), b = m(t1, 0);
          g
            ..setStrokeColor(PdfColors.grey500)
            ..setLineWidth(0.5)
            ..moveTo(a.x, a.y)
            ..lineTo(b.x, b.y)
            ..strokePath();
        }
        g
          ..setStrokeColor(color)
          ..setLineWidth(1.2);
        final p0 = m(pts.first.x, pts.first.y);
        g.moveTo(p0.x, p0.y);
        for (final p in pts.skip(1)) {
          final q = m(p.x, p.y);
          g.lineTo(q.x, q.y);
        }
        g.strokePath();
      },
    ),
  );
}

pw.Widget _trajectory(List<PdfPoint> pts, PdfPoint? station, double radius) {
  return pw.Container(
    height: 150,
    decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400)),
    child: pw.CustomPaint(
      size: const PdfPoint(240, 150),
      painter: (PdfGraphics g, PdfPoint size) {
        final all = [...pts, if (station != null) ...[PdfPoint(station.x - radius, station.y - radius), PdfPoint(station.x + radius, station.y + radius)]];
        final minX = all.map((p) => p.x).reduce(math.min), maxX = all.map((p) => p.x).reduce(math.max);
        final minY = all.map((p) => p.y).reduce(math.min), maxY = all.map((p) => p.y).reduce(math.max);
        final span = math.max(0.5, math.max(maxX - minX, maxY - minY)) * 1.15;
        final cx = (minX + maxX) / 2, cy = (minY + maxY) / 2;
        final side = math.min(size.x, size.y) - 16;
        final ox = (size.x - side) / 2, oy = (size.y - side) / 2;
        PdfPoint m(PdfPoint p) => PdfPoint(ox + (p.x - cx + span / 2) / span * side, oy + (p.y - cy + span / 2) / span * side);
        if (station != null) {
          final c = m(station);
          g
            ..setFillColor(PdfColors.green100)
            ..drawEllipse(c.x, c.y, radius / span * side, radius / span * side)
            ..fillPath();
        }
        g
          ..setStrokeColor(PdfColors.blue800)
          ..setLineWidth(1.2);
        final p0 = m(pts.first);
        g.moveTo(p0.x, p0.y);
        for (final p in pts.skip(1)) {
          final q = m(p);
          g.lineTo(q.x, q.y);
        }
        g.strokePath();
        final a = m(pts.first), b = m(pts.last);
        g
          ..setFillColor(PdfColors.blueGrey)
          ..drawEllipse(a.x, a.y, 3, 3)
          ..fillPath()
          ..setFillColor(PdfColors.deepOrange)
          ..drawEllipse(b.x, b.y, 3, 3)
          ..fillPath();
      },
    ),
  );
}
