import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trainlog/data/app_state.dart';
import 'package:trainlog/domain/rest_timer.dart';
import 'package:trainlog/providers.dart';

void main() {
  final now = DateTime(2026, 12, 9, 18, 0, 0);

  test('таймер отдыха: запись и восстановление', () {
    final s = RestTimerSnapshot(end: now.add(const Duration(seconds: 90)), totalSec: 120);
    final back = RestTimerSnapshot.decode(s.encode(), now)!;
    expect(back.end, s.end);
    expect(back.totalSec, 120);
  });

  test('таймер отдыха: устаревший и испорченный не восстанавливаются', () {
    final old = RestTimerSnapshot(end: now.subtract(const Duration(minutes: 11)), totalSec: 120).encode();
    expect(RestTimerSnapshot.decode(old, now), isNull);
    final recent = RestTimerSnapshot(end: now.subtract(const Duration(minutes: 2)), totalSec: 120).encode();
    expect(RestTimerSnapshot.decode(recent, now), isNotNull); // «Отдых окончен» ещё показывается
    expect(RestTimerSnapshot.decode(null, now), isNull);
    expect(RestTimerSnapshot.decode('abc', now), isNull);
    expect(RestTimerSnapshot.decode('1,0', now), isNull);
    final future = RestTimerSnapshot(end: now.add(const Duration(hours: 5)), totalSec: 120).encode();
    expect(RestTimerSnapshot.decode(future, now), isNull);
  });

  test('таймер отдыха сохраняется в служебное состояние и переживает новый контейнер', () async {
    final state = MemoryAppState();
    final c1 = ProviderContainer(overrides: [appStateProvider.overrideWithValue(state)]);
    c1.read(restTimerProvider.notifier).start(90);
    final end = c1.read(restTimerProvider)!;
    await Future<void>.delayed(Duration.zero);
    final raw = await state.get(stateRestTimer);
    expect(raw, isNotNull);
    c1.dispose();

    // «Перезапуск»: новый контейнер получает таймер так же, как в main().
    final restored = RestTimerSnapshot.decode(raw, DateTime.now());
    final c2 = ProviderContainer(overrides: [
      appStateProvider.overrideWithValue(state),
      initialRestTimerProvider.overrideWithValue(restored),
    ]);
    final restoredEnd = c2.read(restTimerProvider)!;
    expect(restoredEnd.millisecondsSinceEpoch, end.millisecondsSinceEpoch);
    expect(c2.read(restTimerProvider.notifier).totalSec, 90);

    c2.read(restTimerProvider.notifier).extend(30);
    expect(c2.read(restTimerProvider.notifier).totalSec, 120);
    expect(c2.read(restTimerProvider)!.difference(restoredEnd).inMilliseconds, 30000);

    c2.read(restTimerProvider.notifier).stop();
    await Future<void>.delayed(Duration.zero);
    expect(await state.get(stateRestTimer), isNull);
    c2.dispose();
  });
}
