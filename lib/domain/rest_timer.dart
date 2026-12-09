/// Сохранение таймера отдыха между экранами и перезапусками приложения. Чистые функции.
library;

/// Состояние таймера: момент окончания и полная длительность (для кольца прогресса).
class RestTimerSnapshot {
  const RestTimerSnapshot({required this.end, required this.totalSec});
  final DateTime end;
  final int totalSec;

  String encode() => '${end.millisecondsSinceEpoch},$totalSec';

  /// Сколько после окончания отдыха таймер ещё показывается («Отдых окончен»).
  static const keepAfterEnd = Duration(minutes: 10);

  /// Восстанавливает таймер из строки. Устаревший (закончился больше [keepAfterEnd] назад)
  /// или испорченный — null.
  static RestTimerSnapshot? decode(String? raw, DateTime now) {
    if (raw == null) return null;
    final parts = raw.split(',');
    if (parts.length != 2) return null;
    final endMs = int.tryParse(parts[0]);
    final total = int.tryParse(parts[1]);
    if (endMs == null || total == null || total <= 0) return null;
    final end = DateTime.fromMillisecondsSinceEpoch(endMs);
    if (now.difference(end) > keepAfterEnd) return null;
    // Защита от сбитых часов: конец дальше, чем полная длительность от «сейчас», — мусор.
    if (end.difference(now) > Duration(seconds: total + 60)) return null;
    return RestTimerSnapshot(end: end, totalSec: total);
  }
}
