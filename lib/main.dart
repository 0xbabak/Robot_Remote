import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'link/robot_link.dart';
import 'models/calibration.dart';
import 'models/settings.dart';
import 'storage/record_store.dart';
import 'ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  await initializeDateFormatting('tr_TR');
  final prefs = await SharedPreferences.getInstance();
  final records = RecordStore();
  await records.init();
  final settings = SettingsStore(prefs);
  final calibration = CalibrationStore(prefs);
  final link = RobotLink(prefs)..applySettings(settings.value);
  settings.addListener(() => link.applySettings(settings.value));
  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: settings),
      ChangeNotifierProvider.value(value: calibration),
      ChangeNotifierProvider.value(value: link),
      ChangeNotifierProvider.value(value: records),
    ],
    child: const RobotMonitorApp(),
  ));
}

class RobotMonitorApp extends StatelessWidget {
  const RobotMonitorApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF1B6E8F));
    return MaterialApp(
      title: 'Robot İzleme',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFF5F7F9),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        appBarTheme: const AppBarTheme(backgroundColor: Color(0xFFF5F7F9), scrolledUnderElevation: 0),
      ),
      home: const AppShell(),
    );
  }
}
