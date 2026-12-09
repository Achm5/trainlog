import 'package:drift/drift.dart';

import '../domain/dates.dart';
import '../domain/overtraining.dart';
import 'database.dart';

/// Чтение недельных агрегатов для графиков.
class AnalyticsRepo {
  AnalyticsRepo(this.db);
  final AppDatabase db;

  /// Недельная статистика упражнений начиная с недели [fromYmd] (null — за всё время).
  Stream<List<ExerciseStatView>> watchExerciseStats({String? fromYmd, String? toYmd}) {
    final q = db.select(db.weeklyExerciseStats).join([
      innerJoin(db.exercises, db.exercises.id.equalsExp(db.weeklyExerciseStats.exerciseId)),
    ])
      ..orderBy([OrderingTerm.asc(db.weeklyExerciseStats.weekStart)]);
    if (fromYmd != null) q.where(db.weeklyExerciseStats.weekStart.isBiggerOrEqualValue(fromYmd));
    if (toYmd != null) q.where(db.weeklyExerciseStats.weekStart.isSmallerOrEqualValue(toYmd));
    return q.watch().map((rows) =>
        [for (final r in rows) ExerciseStatView(r.readTable(db.weeklyExerciseStats), r.readTable(db.exercises))]);
  }

  /// Недельный объём по группам мышц.
  Stream<List<WeeklyMuscleVolumeRow>> watchMuscleVolume({String? fromYmd, String? toYmd}) {
    final q = db.select(db.weeklyMuscleVolume)..orderBy([(v) => OrderingTerm.asc(v.weekStart)]);
    if (fromYmd != null) q.where((v) => v.weekStart.isBiggerOrEqualValue(fromYmd));
    if (toYmd != null) q.where((v) => v.weekStart.isSmallerOrEqualValue(toYmd));
    return q.watch();
  }

  /// Пропущенные рабочие подходы плана в завершённых тренировках: по неделям и упражнениям.
  /// Разминка и подходы свободных тренировок (без плана) не считаются.
  Stream<List<SkippedSetsRow>> watchSkippedSets({String? fromYmd, String? toYmd}) {
    final q = db.select(db.setLogs).join([
      innerJoin(db.sessionExercises, db.sessionExercises.id.equalsExp(db.setLogs.sessionExerciseId)),
      innerJoin(db.workoutSessions, db.workoutSessions.id.equalsExp(db.sessionExercises.sessionId)),
      innerJoin(db.exercises, db.exercises.id.equalsExp(db.sessionExercises.exerciseId)),
    ])
      ..where(db.workoutSessions.status.equals('completed') &
          db.setLogs.status.equals('skipped') &
          db.setLogs.isWarmup.equals(false) &
          db.setLogs.plannedReps.isNotNull());
    if (fromYmd != null) q.where(db.workoutSessions.date.isBiggerOrEqualValue(fromYmd));
    if (toYmd != null) q.where(db.workoutSessions.date.isSmallerOrEqualValue(ymd(addDays(parseYmd(toYmd), 6))));
    return q.watch().map((rows) {
      final byKey = <(String, int), SkippedSetsRow>{};
      for (final r in rows) {
        final ws = ymd(weekStart(parseYmd(r.readTable(db.workoutSessions).date)));
        if (toYmd != null && ws.compareTo(toYmd) > 0) continue;
        final ex = r.readTable(db.exercises);
        final row = byKey.putIfAbsent((ws, ex.id), () => SkippedSetsRow(weekStart: ws, exercise: ex));
        row.sets++;
      }
      return byKey.values.toList()..sort((a, b) => a.weekStart.compareTo(b.weekStart));
    });
  }

  /// Тренировки плана, которые не провели: в закончившихся неделях программы [programId]
  /// нет завершённой сессии на день. Подходы — плановые подходы этого дня в той неделе.
  Future<List<MissedWorkout>> missedWorkouts(int programId, DateTime todayDay) async {
    final weeks = await (db.select(db.programWeeks)..where((w) => w.programId.equals(programId))).get();
    final days = await (db.select(db.programDays)..where((d) => d.programId.equals(programId))).get();
    final sessions = await (db.select(db.workoutSessions)
          ..where((s) => s.status.equals('completed') & s.programDayId.isNotNull() & s.programWeekId.isNotNull()))
        .get();
    final done = {for (final s in sessions) (s.programWeekId!, s.programDayId!)};
    final plans = await (db.select(db.exerciseWeekPlans).join([
      innerJoin(db.programDayExercises,
          db.programDayExercises.id.equalsExp(db.exerciseWeekPlans.programDayExerciseId)),
    ])).get();
    final setsOf = <(int, int), int>{};
    for (final r in plans) {
      final key = (r.readTable(db.exerciseWeekPlans).programWeekId, r.readTable(db.programDayExercises).programDayId);
      setsOf[key] = (setsOf[key] ?? 0) + r.readTable(db.exerciseWeekPlans).sets;
    }
    final out = <MissedWorkout>[];
    for (final w in weeks) {
      for (final d in days) {
        // Тренировку дня можно провести в любой день недели, поэтому считаются только прошедшие недели.
        if (addDays(parseYmd(w.startDate), 7).isAfter(todayDay)) continue;
        if (done.contains((w.id, d.id))) continue;
        final sets = setsOf[(w.id, d.id)] ?? 0;
        if (sets == 0) continue;
        out.add(MissedWorkout(weekStart: w.startDate, weekNo: w.weekNo, weekday: d.weekday, sets: sets));
      }
    }
    out.sort((a, b) => a.weekStart != b.weekStart ? a.weekStart.compareTo(b.weekStart) : a.weekday.compareTo(b.weekday));
    return out;
  }

  /// Плановые подходы на группы мышц за неделю программы, начинающуюся [weekStartYmd]:
  /// Σ подходов упражнения × доля группы. Пусто, если у программы нет такой недели.
  Future<Map<int, double>> plannedMuscleSets(int programId, String weekStartYmd) async {
    final week = await (db.select(db.programWeeks)
          ..where((w) => w.programId.equals(programId) & w.startDate.equals(weekStartYmd)))
        .getSingleOrNull();
    if (week == null) return const {};
    final rows = await (db.select(db.exerciseWeekPlans).join([
      innerJoin(db.programDayExercises,
          db.programDayExercises.id.equalsExp(db.exerciseWeekPlans.programDayExerciseId)),
    ])
          ..where(db.exerciseWeekPlans.programWeekId.equals(week.id)))
        .get();
    final shares = <int, Map<int, double>>{};
    for (final m in await db.select(db.exerciseMuscles).get()) {
      shares.putIfAbsent(m.exerciseId, () => {})[m.muscleGroupId] = m.share;
    }
    final out = <int, double>{};
    for (final r in rows) {
      final sets = r.readTable(db.exerciseWeekPlans).sets;
      final exId = r.readTable(db.programDayExercises).exerciseId;
      (shares[exId] ?? const <int, double>{}).forEach((g, share) => out[g] = (out[g] ?? 0) + sets * share);
    }
    return out;
  }

  /// [count] календарных недель подряд, последняя начинается в [lastWeekStart].
  Future<List<LoadWeek>> loadWeeks(DateTime lastWeekStart, {int count = 8}) async {
    final first = addDays(weekStart(lastWeekStart), -7 * (count - 1));
    final q = db.select(db.weeklyExerciseStats).join([
      innerJoin(db.exercises, db.exercises.id.equalsExp(db.weeklyExerciseStats.exerciseId)),
    ])
      ..where(db.weeklyExerciseStats.weekStart.isBetweenValues(ymd(first), ymd(weekStart(lastWeekStart))));
    final byWeek = <String, List<(WeeklyExerciseStat, Exercise)>>{};
    for (final r in await q.get()) {
      final st = r.readTable(db.weeklyExerciseStats);
      byWeek.putIfAbsent(st.weekStart, () => []).add((st, r.readTable(db.exercises)));
    }
    return [
      for (var i = 0; i < count; i++)
        () {
          final ws = ymd(addDays(first, 7 * i));
          final rows = byWeek[ws] ?? const [];
          var ton = 0.0;
          var done = 0, partial = 0, failed = 0;
          var deload = false;
          final e1rm = <String, double>{};
          for (final (st, ex) in rows) {
            ton += st.tonnageKg;
            done += st.setsDone;
            partial += st.setsPartial;
            failed += st.setsFailed;
            deload = deload || st.isDeload;
            if (st.bestE1rmKg != null) e1rm[ex.name] = st.bestE1rmKg!;
          }
          return LoadWeek(
            weekStart: ws,
            tonnageKg: ton,
            setsDone: done,
            setsPartial: partial,
            setsFailed: failed,
            isDeload: deload,
            e1rmByExercise: e1rm,
          );
        }(),
    ];
  }

  /// Подходы по группам мышц за неделю [weekStartYmd] и их целевые коридоры.
  Future<List<MuscleLoad>> muscleLoad(String weekStartYmd) async {
    final q = db.select(db.weeklyMuscleVolume).join([
      innerJoin(db.muscleGroups, db.muscleGroups.id.equalsExp(db.weeklyMuscleVolume.muscleGroupId)),
    ])
      ..where(db.weeklyMuscleVolume.weekStart.equals(weekStartYmd));
    return [
      for (final r in await q.get())
        MuscleLoad(
          name: r.readTable(db.muscleGroups).name,
          sets: r.readTable(db.weeklyMuscleVolume).sets,
          targetMax: r.readTable(db.muscleGroups).targetSetsMax,
        ),
    ];
  }

  /// Признаки перетренированности по закрытым неделям до недели [anyDay] (не включая её).
  Future<OvertrainingCheck> overtraining(DateTime anyDay) async {
    final lastClosed = addDays(weekStart(anyDay), -7);
    final weeks = await loadWeeks(lastClosed);
    final signals = overtrainingSignals(weeks, await muscleLoad(ymd(lastClosed)));
    return OvertrainingCheck(ymd(lastClosed), signals);
  }
}

class OvertrainingCheck {
  OvertrainingCheck(this.weekStart, this.signals);
  final String weekStart;
  final List<OvertrainingSignal> signals;
  bool get warn => overtrainingWarning(signals);
}

class ExerciseStatView {
  ExerciseStatView(this.stat, this.exercise);
  final WeeklyExerciseStat stat;
  final Exercise exercise;
}

class SkippedSetsRow {
  SkippedSetsRow({required this.weekStart, required this.exercise});
  final String weekStart;
  final Exercise exercise;
  int sets = 0;
}

class MissedWorkout {
  const MissedWorkout({required this.weekStart, required this.weekNo, required this.weekday, required this.sets});
  final String weekStart;
  final int weekNo;
  final int weekday;
  final int sets;
}
