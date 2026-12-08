import 'package:material_ui/material_ui.dart';

/// The four tests listed in section 5.2 of the specification.
enum TaskType { staticBalance, direction, charging, integrated }

/// Expected motion for the "Robot Yönlendirmesi" test.
enum ExpectedMove { forward, backward, left, right }

extension TaskTypeInfo on TaskType {
  String get title => switch (this) {
        TaskType.staticBalance => 'Statik Denge',
        TaskType.direction => 'Robot Yönlendirmesi',
        TaskType.charging => 'Şarj Etme',
        TaskType.integrated => 'Bütünleşik Görev',
      };

  String get module => switch (this) {
        TaskType.staticBalance => 'Modül A',
        TaskType.direction => 'Modül B',
        TaskType.charging => 'Modül C',
        TaskType.integrated => 'Modül E',
      };

  String get metric => switch (this) {
        TaskType.staticBalance => '30 sn dengede kalmak',
        TaskType.direction => 'Doğru yön ve kat edilen mesafe (0,8–1,2 m)',
        TaskType.charging => 'Şarj başlangıcının yerleşmeden sonra 5 sn içinde tespit edilmesi',
        TaskType.integrated => 'İlaç kutusunun başarılı biçimde taşınması ve şarjın başlaması',
      };

  String get description => switch (this) {
        TaskType.staticBalance => 'Robot yerinde dengede bekler. 30 sn dolunca test kendiliğinden biter.',
        TaskType.direction => 'Eldivenle tek komut verilir. Robot durup 2 sn beklediğinde test biter. '
            'Mesafe sensörü önündeki duvara bakacak şekilde başlatın.',
        TaskType.charging => 'Robot istasyonu 38 kHz IR ile bulur ve kendisi yerleşir. '
            'Şarj, yerleşmeden sonra 5 sn içinde başlamalıdır.',
        TaskType.integrated => 'Kutuyla başlar → hedefe gider → 5 sn bekler → istasyona yerleşir → şarj başlar.',
      };

  IconData get icon => switch (this) {
        TaskType.staticBalance => Icons.accessibility_new,
        TaskType.direction => Icons.open_with,
        TaskType.charging => Icons.battery_charging_full,
        TaskType.integrated => Icons.medication,
      };

  /// Hard upper limit on test length.
  double get timeoutS => switch (this) {
        TaskType.staticBalance => 60,
        TaskType.direction => 60,
        TaskType.charging => 120,
        TaskType.integrated => 300,
      };
}

extension ExpectedMoveInfo on ExpectedMove {
  String get label => switch (this) {
        ExpectedMove.forward => 'İleri',
        ExpectedMove.backward => 'Geri',
        ExpectedMove.left => 'Sola dön',
        ExpectedMove.right => 'Sağa dön',
      };

  bool get isTurn => this == ExpectedMove.left || this == ExpectedMove.right;

  IconData get icon => switch (this) {
        ExpectedMove.forward => Icons.arrow_upward,
        ExpectedMove.backward => Icons.arrow_downward,
        ExpectedMove.left => Icons.turn_left,
        ExpectedMove.right => Icons.turn_right,
      };
}
