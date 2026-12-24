import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../vision/qr_geometry.dart';

/// A4 sheet with our two QR codes printed at their real size ([sizeM] = black area).
/// Print at 100 % ("actual size"), then measure: the app's distances depend on it.
Future<File> buildQrSheet(double sizeM) async {
  final base = pw.Font.ttf(await rootBundle.load('assets/fonts/roboto-regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/roboto-bold.ttf'));
  final side = sizeM * 100 * PdfPageFormat.cm;
  final quiet = side * 4 / 21; // 4-module white margin around a version-1 code
  final doc = pw.Document(title: 'QR kodlari');

  pw.Widget code(String title, String payload, String where) => pw.Column(children: [
        pw.Container(
          padding: pw.EdgeInsets.all(quiet),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400, width: 0.5)),
          child: pw.BarcodeWidget(
            barcode: pw.Barcode.qrCode(errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium),
            data: payload,
            width: side,
            height: side,
            drawText: false,
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Text(title, style: pw.TextStyle(font: bold, fontSize: 12)),
        pw.Text(where, style: const pw.TextStyle(fontSize: 9)),
        pw.Text(payload, style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
      ]);

  doc.addPage(pw.Page(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(40),
    theme: pw.ThemeData.withFont(base: base, bold: bold),
    build: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Text('Robot izleme QR kodları', style: pw.TextStyle(font: bold, fontSize: 18)),
      pw.SizedBox(height: 6),
      pw.Text(
        'Kod boyutu: ${(sizeM * 100).toStringAsFixed(1)} cm (yalnız siyah kare). Yazdırırken ölçeklendirmeyi kapatın '
        '(“gerçek boyut / %100”) ve basılı kodu cetvelle ölçün; farklıysa ölçtüğünüz değeri uygulamaya girin. '
        'Beyaz kenar boşluğunu kesmeyin.',
        style: const pw.TextStyle(fontSize: 10),
      ),
      pw.SizedBox(height: 30),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceEvenly, crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        code('ROBOT', QrCodes.robot, 'Robotun kameraya bakan yan yüzüne, dik'),
        code('ŞARJ İSTASYONU', QrCodes.station, 'İstasyonun kameraya bakan yüzüne, düz (yatay)'),
      ]),
      pw.SizedBox(height: 30),
      pw.Text(
        'Kodları düz, parlamayan bir yüzeye yapıştırın. İstasyon kodu terazide (eğik değil) olmalıdır; '
        'robotun eğimi bu koda göre ölçülür.',
        style: const pw.TextStyle(fontSize: 10),
      ),
    ]),
  ));

  final dir = await getTemporaryDirectory();
  final f = File('${dir.path}/qr_kodlari.pdf');
  await f.writeAsBytes(await doc.save());
  return f;
}
