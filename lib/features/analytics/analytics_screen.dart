import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/analytics_repo.dart';
import '../../domain/dates.dart';
import '../../domain/analytics.dart';
import '../../domain/planning.dart';
import '../../domain/strength.dart';
import '../common.dart';
import '../../providers.dart';
import '../../data/database.dart';
import 'analytics_charts.dart';
import '../report/report_actions.dart';
import 'package:trainlog/i18n.dart';

enum AnalyticsPeriod {
  cycle('Мезоцикл'),
  m3('3 мес'),
  m6('6 мес'),
  m12('12 мес'),
  all('Всё время');

  const AnalyticsPeriod(this._label);
  final String _label;
  String get label => tr(_label);
}

class AnalyticsRange {
  const AnalyticsRange(this.from, this.to);
  final String? from;
  final String? to;

  @override
  bool operator ==(Object other) => other is AnalyticsRange && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

final _statsProvider = StreamProvider.family<List<ExerciseStatView>, AnalyticsRange>(
    (ref, r) => ref.watch(analyticsRepoProvider).watchExerciseStats(fromYmd: r.from, toYmd: r.to));

final _volumeProvider = StreamProvider.family<List<WeeklyMuscleVolumeRow>, AnalyticsRange>(
    (ref, r) => ref.watch(analyticsRepoProvider).watchMuscleVolume(fromYmd: r.from, toYmd: r.to));

final _skippedProvider = StreamProvider.family<List<SkippedSetsRow>, AnalyticsRange>(
    (ref, r) => ref.watch(analyticsRepoProvider).watchSkippedSets(fromYmd: r.from, toYmd: r.to));

/// Пропущенные тренировки активной программы; пересчитываются при изменении журнала.
final _missedProvider = FutureProvider.autoDispose.family<List<MissedWorkout>, int>((ref, programId) {
  ref.watch(historyProvider);
  return ref.watch(analyticsRepoProvider).missedWorkouts(programId, today());
});

/// Плановые подходы на группы мышц за неделю активной программы.
final _plannedVolumeProvider = FutureProvider.autoDispose.family<Map<int, double>, (int, String)>(
    (ref, key) => ref.watch(analyticsRepoProvider).plannedMuscleSets(key.$1, key.$2));

const chartPalette = [
  Color(0xFFEF233C),
  Color(0xFFD9822B),
  Color(0xFF1F9E8A),
  Color(0xFF3F6FD8),
  Color(0xFFB0408F),
  Color(0xFF7A8B1F),
  Color(0xFF8E5BD9),
];

/// Аналитика по темам: сила, объём, выполнение плана, вес тела.
/// Сверху — сводка периода, в каждой вкладке — вывод одной фразой, график и расшифровка.
class AnalyticsScreen extends ConsumerStatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  ConsumerState<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends ConsumerState<AnalyticsScreen> {
  AnalyticsPeriod _period = AnalyticsPeriod.cycle;
  Set<int>? _selected;
  int? _dipsExerciseId;
  int? _muscleId;
  String? _volumeWeek;

  AnalyticsRange _range() {
    final now = today();
    switch (_period) {
      case AnalyticsPeriod.cycle:
        final p = ref.watch(activeProgramProvider).value;
        if (p == null) return AnalyticsRange(ymd(addDays(weekStart(now), -7 * 12)), null);
        final start = weekStart(parseYmd(p.startDate));
        return AnalyticsRange(ymd(start), ymd(addDays(start, 7 * p.weeksCount - 1)));
      case AnalyticsPeriod.m3:
        return AnalyticsRange(ymd(weekStart(addDays(now, -91))), null);
      case AnalyticsPeriod.m6:
        return AnalyticsRange(ymd(weekStart(addDays(now, -182))), null);
      case AnalyticsPeriod.m12:
        return AnalyticsRange(ymd(weekStart(addDays(now, -365))), null);
      case AnalyticsPeriod.all:
        return const AnalyticsRange(null, null);
    }
  }

  String _pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1).replaceAll('.', decSep)}%';

  @override
  Widget build(BuildContext context) {
    final range = _range();
    final rows = ref.watch(_statsProvider(range)).value ?? const <ExerciseStatView>[];
    final volume = ref.watch(_volumeProvider(range)).value ?? const <WeeklyMuscleVolumeRow>[];
    final weights = ref.watch(weightsProvider(range.from)).value ?? const <BodyWeightLog>[];
    final groups = ref.watch(muscleGroupsProvider).value ?? const <MuscleGroup>[];
    final history = ref.watch(historyProvider).value ?? const [];
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;

    // ---- Сила ----
    final withE1rm = rows.where((r) => r.stat.bestE1rmKg != null).toList();
    final counts = <int, int>{};
    final names = <int, String>{};
    final compound = <int>{};
    final series = <int, List<ExerciseStatView>>{};
    for (final r in withE1rm) {
      counts[r.exercise.id] = (counts[r.exercise.id] ?? 0) + 1;
      names[r.exercise.id] = trName(r.exercise.name);
      if (r.exercise.kind == 'compound') compound.add(r.exercise.id);
      series.putIfAbsent(r.exercise.id, () => []).add(r);
    }
    final ids = counts.keys.toList()
      ..sort((a, b) {
        final ca = compound.contains(a) ? 0 : 1, cb = compound.contains(b) ? 0 : 1;
        if (ca != cb) return ca - cb;
        return counts[b]!.compareTo(counts[a]!);
      });
    final selected = (_selected ?? ids.take(3).toSet()).where(ids.contains).toSet();
    final colorOf = {for (var i = 0; i < ids.length; i++) ids[i]: chartPalette[i % chartPalette.length]};
    // Рост за период: последний 1ПМ к первому.
    double? growth(int id) {
      final s = series[id]!;
      final first = s.first.stat.bestE1rmKg!, last = s.last.stat.bestE1rmKg!;
      return s.length < 2 || first <= 0 ? null : (last - first) / first * 100;
    }

    final growing = [for (final id in ids) if ((growth(id) ?? 0) > 0.5) id];
    final falling = [for (final id in ids) if ((growth(id) ?? 0) < -0.5) id];
    int? bestId;
    for (final id in ids) {
      final g = growth(id);
      if (g != null && (bestId == null || g > growth(bestId)!)) bestId = id;
    }

    // ---- План ----
    final skippedRows = ref.watch(_skippedProvider(range)).value ?? const <SkippedSetsRow>[];
    final activeProgram = ref.watch(activeProgramProvider).value;
    final missedAll = activeProgram == null
        ? const <MissedWorkout>[]
        : ref.watch(_missedProvider(activeProgram.id)).value ?? const <MissedWorkout>[];
    final missed = [
      for (final m in missedAll)
        if ((range.from == null || m.weekStart.compareTo(range.from!) >= 0) &&
            (range.to == null || m.weekStart.compareTo(range.to!) <= 0))
          m,
    ];
    var done = 0, partial = 0, failed = 0;
    for (final r in rows) {
      done += r.stat.setsDone;
      partial += r.stat.setsPartial;
      failed += r.stat.setsFailed;
    }
    final skipped = skippedRows.fold<int>(0, (a, r) => a + r.sets);
    final adherence = PlanAdherence(done: done, partial: partial, failed: failed, skipped: skipped);
    final totalSets = adherence.total;
    final donePct = adherence.donePct;

    // ---- Сводка ----
    final sessions = history
        .where((h) =>
            h.session.status == 'completed' &&
            (range.from == null || h.session.date.compareTo(range.from!) >= 0) &&
            (range.to == null || h.session.date.compareTo(range.to!) <= 0))
        .length;
    final weightDelta = weights.length < 2
        ? null
        : (weights.last.trendKg ?? weights.last.weightKg) - (weights.first.trendKg ?? weights.first.weightKg);

    Widget empty(String text) =>
        Padding(padding: const EdgeInsets.all(32), child: Text(text, textAlign: TextAlign.center));

    Widget headline(String text, {IconData icon = Icons.insights, Color? color}) => Card(
          color: scheme.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(icon, color: color ?? scheme.primary),
                const SizedBox(width: 12),
                Expanded(child: Text(text, style: t.titleSmall)),
              ],
            ),
          ),
        );

    Widget legend(List<(Color, String)> items) => Wrap(
          spacing: 14,
          runSpacing: 4,
          children: [
            for (final (c, label) in items)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  Text(label, style: t.bodySmall),
                ],
              ),
          ],
        );

    // ================= Вкладка «Сила» =================
    Widget strengthTab() {
      if (withE1rm.isEmpty) {
        return empty(tr('За выбранный период нет завершённых тренировок. Графики появятся после первой сессии.'));
      }
      final dipId = ids.contains(_dipsExerciseId) ? _dipsExerciseId! : (selected.isEmpty ? ids.first : selected.first);
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          headline(
            growing.isEmpty && falling.isEmpty
                ? tr('Сила без заметных изменений за период.')
                : tr('Растут: {0} из {1} упражнений'
                    '{2}.'
                    '{3}', [growing.length, ids.length, falling.isEmpty ? '' : tr(', снижаются: {0}', [falling.length]), bestId == null || (growth(bestId) ?? 0) <= 0 ? '' : tr(' Лучший рост — {0} ({1}).', [names[bestId], _pct(growth(bestId)!)])]),
            icon: falling.length > growing.length ? Icons.trending_down : Icons.trending_up,
            color: falling.length > growing.length ? colorBad : colorGood,
          ),
          const SizedBox(height: 8),
          Text(tr('Расчётный максимум (1ПМ) по неделям, кг'), style: t.titleMedium),
          Text(tr('Линия вверх — становитесь сильнее. Серые полосы — недели разгрузки.'), style: t.bodySmall),
          const SizedBox(height: 8),
          SizedBox(
            height: 260,
            child: E1rmChart(rows: withE1rm.where((r) => selected.contains(r.exercise.id)).toList(), colorOf: colorOf),
          ),
          const SizedBox(height: 12),
          Text(tr('Упражнения — нажмите, чтобы показать на графике'), style: t.bodySmall),
          for (final id in ids)
            Builder(builder: (context) {
              final last = series[id]!.last.stat;
              final g = growth(id);
              final on = selected.contains(id);
              return ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(on ? Icons.check_circle : Icons.circle_outlined, color: on ? colorOf[id] : scheme.outline),
                title: Text(names[id]!),
                subtitle: Text(tr('{0} кг'
                    '{1}', [formatKg((last.bestE1rmKg! * 10).round() / 10), last.e1rmDeltaPct == null ? '' : tr(' · к прошлой неделе {0}', [_pct(last.e1rmDeltaPct!)])])),
                trailing: g == null
                    ? null
                    : Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: (g < -0.5 ? colorBad : (g > 0.5 ? colorGood : scheme.outline)).withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(_pct(g),
                            style: t.labelLarge
                                ?.copyWith(color: g < -0.5 ? colorBad : (g > 0.5 ? colorGood : scheme.onSurface))),
                      ),
                onTap: () => setState(() {
                  final s = {...selected};
                  on ? s.remove(id) : s.add(id);
                  _selected = s;
                  _dipsExerciseId = id;
                }),
              );
            }),
          const Divider(height: 28),
          Text(tr('Изменение за неделю: {0}', [names[dipId]]), style: t.titleMedium),
          Text(tr('Столбец вверх (зелёный) — 1ПМ вырос к прошлой неделе, вниз (красный) — просел, %.'), style: t.bodySmall),
          const SizedBox(height: 8),
          SizedBox(height: 180, child: DipsChart(rows: series[dipId]!)),
        ],
      );
    }

    // ================= Вкладка «Объём» =================
    Widget volumeTab() {
      if (volume.isEmpty || groups.isEmpty) {
        return empty(tr('Нет данных об объёме за период. Они появятся после завершённой тренировки.'));
      }
      final weeks = continuousWeeks(rows.map((r) => r.stat.weekStart));
      final volumeWeeks = volume.map((v) => v.weekStart).toSet().toList()..sort();
      final shownWeek = volumeWeeks.contains(_volumeWeek) ? _volumeWeek! : volumeWeeks.last;
      final byGroup = {for (final v in volume.where((v) => v.weekStart == shownWeek)) v.muscleGroupId: v};
      final planned = activeProgram == null
          ? const <int, double>{}
          : ref.watch(_plannedVolumeProvider((activeProgram.id, shownWeek))).value ?? const <int, double>{};
      final current = shownWeek == ymd(weekStart(today()));
      // Группы без факта и без плана не показываем, чтобы список не был длинным и пустым.
      final shownGroups = [
        for (final g in groups)
          if ((byGroup[g.id]?.sets ?? 0) > 0 || (planned[g.id] ?? 0) > 0) g,
      ];
      var low = 0, ok = 0, high = 0;
      for (final g in shownGroups) {
        final sets = byGroup[g.id]?.sets ?? 0;
        if (sets < g.targetSetsMin) {
          low++;
        } else if (sets > g.targetSetsMax) {
          high++;
        } else {
          ok++;
        }
      }
      final plannedTotal = planned.values.fold<double>(0, (a, b) => a + b);
      final factTotal = [for (final g in shownGroups) byGroup[g.id]?.sets ?? 0.0].fold<double>(0, (a, b) => a + b);
      final group = groups.firstWhere((g) => g.id == _muscleId, orElse: () => shownGroups.firstOrNull ?? groups.first);
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          headline(
            [
              tr('Неделя с {0}: в целевом коридоре {1} из {2} групп, '
                  'ниже — {3}, выше — {4}.', [ruDate(parseYmd(shownWeek)), ok, shownGroups.length, low, high]),
              if (plannedTotal > 0)
                tr('По плану {0} подходов, сделано {1}.', [formatNum(plannedTotal), formatNum(factTotal)]),
              if (current) tr('Неделя ещё идёт.'),
            ].join(' '),
            icon: Icons.stacked_bar_chart,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: Text(tr('Рабочие подходы за неделю по группам мышц'), style: t.titleMedium)),
              if (volumeWeeks.length > 1)
                DropdownButton<String>(
                  value: shownWeek,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final w in volumeWeeks.reversed)
                      DropdownMenuItem(value: w, child: Text(tr('с {0}', [ruDate(parseYmd(w)).substring(0, 5)]))),
                  ],
                  onChanged: (w) => setState(() => _volumeWeek = w),
                ),
            ],
          ),
          Text(
              planned.isEmpty
                  ? tr('Светлая зона — целевой коридор. Нажмите на группу, чтобы увидеть её динамику.')
                  : tr('Светлая зона — целевой коридор, вертикальная метка — план недели. Нажмите на группу, чтобы увидеть её динамику.'),
              style: t.bodySmall),
          const SizedBox(height: 4),
          for (final g in shownGroups)
            _VolumeRow(
              group: g,
              sets: byGroup[g.id]?.sets ?? 0,
              planned: planned[g.id],
              selected: g.id == group.id,
              onTap: () => setState(() => _muscleId = g.id),
            ),
          const SizedBox(height: 4),
          legend([
            (colorGood, tr('в коридоре')),
            (colorWarn, tr('ниже цели')),
            (colorBad, tr('выше цели')),
            if (planned.isNotEmpty) (scheme.onSurface, tr('план')),
          ]),
          const Divider(height: 28),
          Text(tr('{0}: подходы по неделям', [trName(group.name)]), style: t.titleMedium),
          Text(tr('Пунктир — коридор {0}–{1} подходов.', [group.targetSetsMin, group.targetSetsMax]), style: t.bodySmall),
          const SizedBox(height: 8),
          SizedBox(
            height: 180,
            child: VolumeChart(
                rows: volume.where((v) => v.muscleGroupId == group.id).toList(), group: group, allWeeks: weeks),
          ),
        ],
      );
    }

    // ================= Вкладка «План» =================
    Widget planTab() {
      if (totalSets == 0 && missed.isEmpty) {
        return empty(tr('Нет подходов по плану за период. Свободные тренировки сюда не попадают.'));
      }
      String share(int n) => totalSets == 0 ? '0%' : '${(n / totalSets * 100).round()}%';
      final skippedByExercise = <int, (String, int)>{};
      for (final r in skippedRows) {
        final prev = skippedByExercise[r.exercise.id];
        skippedByExercise[r.exercise.id] = (trName(r.exercise.name), (prev?.$2 ?? 0) + r.sets);
      }
      final skippedList = skippedByExercise.values.toList()..sort((a, b) => b.$2.compareTo(a.$2));
      final missedSets = missed.fold<int>(0, (a, m) => a + m.sets);
      final skipColor = statusColor(SetStatus.skipped, context);
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (totalSets > 0) ...[
            headline(
              tr('Выполнено {0} подходов плана из {1} ({2}); частично — {3}, провал — {4}, пропущено — {5}.',
                  [done, totalSets, share(done), partial, failed, skipped]),
              icon: Icons.fact_check_outlined,
              color: donePct! >= 80 ? colorGood : (donePct >= 60 ? colorWarn : colorBad),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 18,
                child: Row(
                  children: [
                    if (done > 0) Expanded(flex: done, child: Container(color: colorGood)),
                    if (partial > 0) Expanded(flex: partial, child: Container(color: colorWarn)),
                    if (failed > 0) Expanded(flex: failed, child: Container(color: colorBad)),
                    if (skipped > 0) Expanded(flex: skipped, child: Container(color: skipColor)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            legend([
              (colorGood, tr('выполнено: {0}', [done])),
              (colorWarn, tr('частично (недобор 3–5): {0}', [partial])),
              (colorBad, tr('провал (недобор 6+): {0}', [failed])),
              (skipColor, tr('пропущено: {0}', [skipped])),
            ]),
          ],
          if (skippedList.isNotEmpty || missed.isNotEmpty) ...[
            const Divider(height: 28),
            Text(tr('Пропущенные подходы'), style: t.titleMedium),
            Text(tr('Подходы, отмеченные пропущенными или не сделанные до завершения тренировки.'), style: t.bodySmall),
            const SizedBox(height: 4),
            if (skippedList.isEmpty)
              Padding(padding: const EdgeInsets.all(8), child: Text(tr('В проведённых тренировках пропусков нет.'))),
            for (final (name, n) in skippedList.take(8))
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(Icons.remove_circle_outline, color: skipColor),
                title: Text(name),
                trailing: Text(tr('{0} подх.', [n]), style: t.titleSmall),
              ),
            if (missed.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(tr('Пропущенные тренировки: {0} ({1} подх. плана)', [missed.length, missedSets]), style: t.titleSmall),
              for (final m in missed.reversed.take(8))
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                  leading: Icon(Icons.event_busy, color: skipColor),
                  title: Text(tr('Неделя {0} · {1}', [m.weekNo, weekdayFull[m.weekday - 1]])),
                  subtitle: Text(tr('с {0}', [ruDate(parseYmd(m.weekStart))])),
                  trailing: Text(tr('{0} подх.', [m.sets]), style: t.titleSmall),
                ),
            ],
          ],
          if (totalSets > 0) ...[
            const Divider(height: 28),
            Text(tr('Доля подходов по статусам по неделям, %'), style: t.titleMedium),
            Text(tr('Чем больше зелёного, тем точнее план попадает в ваши силы. Серое — пропуски.'), style: t.bodySmall),
            const SizedBox(height: 8),
            SizedBox(height: 200, child: AdherenceChart(rows: rows, skipped: skippedRows)),
          ],
        ],
      );
    }

    // ================= Вкладка «Вес» =================
    Widget weightTab() {
      if (weights.length < 2) {
        return empty(tr('Запишите вес хотя бы два раза на вкладке «Питание» — здесь появится график с трендом.'));
      }
      final last = weights.last;
      final trend = last.trendKg ?? last.weightKg;
      final d = weightDelta!;
      return ListView(
        padding: const EdgeInsets.all(12),
        children: [
          headline(
            d.abs() < 0.2
                ? tr('Вес стабилен: тренд {0} кг.', [formatKg1(trend)])
                : tr('Тренд веса {0} на '
                    '{1} кг за период и сейчас '
                    '{2} кг.', [d > 0 ? tr('вырос') : tr('снизился'), formatKg1(d.abs()), formatKg1(trend)]),
            icon: Icons.monitor_weight_outlined,
          ),
          const SizedBox(height: 8),
          Text(tr('Вес тела, кг'), style: t.titleMedium),
          Text(tr('Точки — взвешивания, линия — сглаженный тренд без суточных колебаний.'), style: t.bodySmall),
          const SizedBox(height: 8),
          SizedBox(height: 240, child: WeightChart(logs: weights)),
          const SizedBox(height: 8),
          Text(tr('Последнее взвешивание: {0} кг ({1}). '
              'Взвешиваний за период: {2}.', [formatKg(last.weightKg), ruDate(parseYmd(last.date)), weights.length])),
        ],
      );
    }

    Widget tile(String label, String value, {Color? color, IconData? icon}) => Expanded(
          child: Card(
            margin: const EdgeInsets.all(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: t.labelSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (icon != null) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(icon, size: 18, color: color)),
                      Flexible(child: Text(value, style: t.titleLarge?.copyWith(color: color), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );

    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr('Аналитика')),
          actions: [
            if (ref.watch(activeProgramProvider).value case final p?)
              IconButton(
                tooltip: tr('PDF-отчёт за мезоцикл'),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                onPressed: () => exportMesocycleReport(context, ref, p.id),
              ),
          ],
        ),
        body: Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SegmentedButton<AnalyticsPeriod>(
                showSelectedIcon: false,
                segments: [for (final p in AnalyticsPeriod.values) ButtonSegment(value: p, label: Text(p.label))],
                selected: {_period},
                onSelectionChanged: (s) => setState(() => _period = s.first),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
              child: Row(
                children: [
                  tile(tr('Тренировок'), '$sessions'),
                  tile(tr('План'), donePct == null ? '—' : '${donePct.round()}%',
                      color: donePct == null ? null : (donePct >= 80 ? colorGood : (donePct >= 60 ? colorWarn : colorBad))),
                  tile(tr('Сила растёт'), ids.isEmpty ? '—' : '${growing.length}/${ids.length}',
                      icon: ids.isEmpty ? null : Icons.trending_up, color: growing.isEmpty ? null : colorGood),
                  tile(tr('Вес'), weightDelta == null
                      ? '—'
                      : '${weightDelta >= 0 ? '+' : '−'}${formatKg1(weightDelta.abs())}'),
                ],
              ),
            ),
            TabBar(tabs: [Tab(text: tr('Сила')), Tab(text: tr('Объём')), Tab(text: tr('План')), Tab(text: tr('Вес'))]),
            Expanded(child: TabBarView(children: [strengthTab(), volumeTab(), planTab(), weightTab()])),
          ],
        ),
      ),
    );
  }
}

/// Строка объёма группы мышц: столбик подходов на фоне целевого коридора.
class _VolumeRow extends StatelessWidget {
  const _VolumeRow({required this.group, required this.sets, required this.selected, required this.onTap, this.planned});
  final MuscleGroup group;
  final double sets;
  final double? planned;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final scaleMax = [group.targetSetsMax * 1.3, sets * 1.05, (planned ?? 0) * 1.05, 1.0].reduce((a, b) => a > b ? a : b);
    final color = sets < group.targetSetsMin ? colorWarn : (sets > group.targetSetsMax ? colorBad : colorGood);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? scheme.surfaceContainerHigh : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            SizedBox(width: 104, child: Text(trName(group.name), style: t.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
            Expanded(
              child: LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth;
                double x(num v) => (v / scaleMax).clamp(0, 1).toDouble() * w;
                return SizedBox(
                  height: 16,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Container(
                          decoration: BoxDecoration(
                              color: scheme.onSurface.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(4)),
                        ),
                      ),
                      Positioned(
                        left: x(group.targetSetsMin),
                        width: x(group.targetSetsMax) - x(group.targetSetsMin),
                        top: 0,
                        bottom: 0,
                        child: Container(color: scheme.onSurface.withValues(alpha: 0.16)),
                      ),
                      Positioned(
                        left: 0,
                        top: 3,
                        bottom: 3,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 450),
                          curve: Curves.easeOutCubic,
                          width: x(sets),
                          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
                        ),
                      ),
                      if (planned != null && planned! > 0)
                        Positioned(
                          left: (x(planned!) - 1.5).clamp(0, w - 3).toDouble(),
                          top: 0,
                          bottom: 0,
                          width: 3,
                          child: Container(
                            decoration: BoxDecoration(color: scheme.onSurface, borderRadius: BorderRadius.circular(2)),
                          ),
                        ),
                    ],
                  ),
                );
              }),
            ),
            SizedBox(
              width: 64,
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(text: formatNum(sets), style: t.titleSmall?.copyWith(color: color)),
                  if (planned != null && planned! > 0)
                    TextSpan(text: ' / ${formatNum(planned!)}', style: t.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ]),
                textAlign: TextAlign.right,
                maxLines: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Линейный график 1ПМ: ось X — недели, линия на упражнение, разгрузочные недели затенены.
class E1rmChart extends StatelessWidget {
  const E1rmChart({super.key, required this.rows, required this.colorOf});
  final List<ExerciseStatView> rows;
  final Map<int, Color> colorOf;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) return Center(child: Text(tr('Выберите упражнение')));
    final origin = rows.map((r) => parseYmd(r.stat.weekStart)).reduce((a, b) => a.isBefore(b) ? a : b);
    double x(String weekStartYmd) => daysBetween(origin, parseYmd(weekStartYmd)) / 7;

    final byExercise = <int, List<FlSpot>>{};
    final deloadXs = <double>{};
    var minY = double.infinity, maxY = 0.0, maxX = 0.0;
    for (final r in rows) {
      final px = x(r.stat.weekStart);
      final py = weightToDisplay(r.stat.bestE1rmKg!);
      byExercise.putIfAbsent(r.exercise.id, () => []).add(FlSpot(px, py));
      if (r.stat.isDeload) deloadXs.add(px);
      if (py < minY) minY = py;
      if (py > maxY) maxY = py;
      if (px > maxX) maxX = px;
    }
    final pad = ((maxY - minY) * 0.15).clamp(2.5, 50).toDouble();
    final scheme = Theme.of(context).colorScheme;
    final labelStep = maxX <= 8 ? 1.0 : (maxX / 6).ceilToDouble();

    return LineChart(
      LineChartData(
        minX: -0.5,
        maxX: maxX + 0.5,
        minY: (minY - pad).floorToDouble(),
        maxY: (maxY + pad).ceilToDouble(),
        rangeAnnotations: RangeAnnotations(
          verticalRangeAnnotations: [
            for (final dx in deloadXs)
              VerticalRangeAnnotation(x1: dx - 0.5, x2: dx + 0.5, color: scheme.onSurface.withValues(alpha: 0.08)),
          ],
        ),
        gridData: const FlGridData(drawVerticalLine: false),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 44,
              getTitlesWidget: (v, meta) => Text(v.round().toString(), style: Theme.of(context).textTheme.labelSmall),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 28,
              interval: labelStep,
              getTitlesWidget: (v, meta) {
                if (v < 0 || v > maxX || v != v.roundToDouble()) return const SizedBox.shrink();
                final d = addDays(origin, (v * 7).round());
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}',
                      style: Theme.of(context).textTheme.labelSmall),
                );
              },
            ),
          ),
        ),
        lineBarsData: [
          for (final e in byExercise.entries)
            LineChartBarData(
              spots: e.value,
              color: colorOf[e.key],
              barWidth: 3,
              dotData: const FlDotData(show: true),
            ),
        ],
      ),
    );
  }
}
