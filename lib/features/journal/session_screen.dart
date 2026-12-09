import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../data/database.dart';
import '../../data/journal_repo.dart';
import '../../data/rules_repo.dart';
import '../../domain/dates.dart';
import '../../domain/planning.dart';
import '../../domain/strength.dart';
import '../../providers.dart';
import '../../services/notifications.dart';
import '../common.dart';
import '../motion.dart';
import '../recommendations/recommendations.dart';
import '../reference/exercises_screen.dart';
import '../ruler_picker.dart';
import 'package:trainlog/i18n.dart';

const defaultRestSec = 120;

/// Экран тренировки: подходы с предзаполнением из плана, статусы, таймер отдыха.
/// Этот же экран используется для правки прошлых сессий.
class SessionScreen extends ConsumerWidget {
  const SessionScreen({super.key, required this.sessionId});
  final int sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider(sessionId)).value;
    final journal = ref.read(journalRepoProvider);
    if (session == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));
    }
    final inProgress = session.status == 'in_progress';
    final step = ref.watch(settingsProvider).value?.weightRoundingKg ?? 2.5;

    Future<void> finish() async {
      final list = ref.read(sessionExercisesProvider(sessionId)).value ?? const <SessionExerciseView>[];
      final pending = list.expand((e) => e.sets).where((s) => s.reps == null && s.status == null).length;
      if (pending > 0 &&
          !await confirm(context, tr('Завершить тренировку?'),
              message: tr('Невыполненных подходов: {0}. Они будут отмечены как пропущенные.', [pending]), ok: tr('Завершить'))) {
        return;
      }
      for (final s in list.expand((e) => e.sets).where((s) => s.reps == null && s.status == null)) {
        await journal.skipSet(s.id);
      }
      await journal.finishSession(sessionId);
      await NotificationService.instance.cancelWorkout();
      // Движок правил — после пересчёта аналитики.
      await ref.read(rulesRepoProvider).onSessionCompleted(sessionId);
      ref.read(restTimerProvider.notifier).stop();
      if (!context.mounted) return;
      final done = await journal.session(sessionId);
      if (!context.mounted) return;
      toast(context, tr('Тренировка завершена · {0}', [formatDuration(((done.finishedAt ?? 0) - done.startedAt) ~/ 1000)]));
      Navigator.of(context).pop();
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('${inProgress ? tr('Тренировка') : tr('Сессия')} · ${ruDate(parseYmd(session.date))}'),
        actions: [
          IconButton(
            tooltip: tr('Заметка к тренировке'),
            icon: Icon(session.note == null ? Icons.sticky_note_2_outlined : Icons.sticky_note_2),
            onPressed: () async {
              final t = await askText(context, tr('Заметка к тренировке'), initial: session.note ?? '', maxLines: 4);
              if (t != null) await journal.setSessionNote(sessionId, t);
            },
          ),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'add') {
                final exId = await pickExercise(context);
                if (exId != null) await journal.addExerciseToSession(sessionId, exId);
              } else if (v == 'delete') {
                if (await confirm(context, tr('Удалить тренировку?'), message: tr('Все подходы этой сессии будут удалены.'))) {
                  await journal.deleteSession(sessionId);
                  await NotificationService.instance.cancelWorkout();
                  ref.read(restTimerProvider.notifier).stop();
                  if (context.mounted) Navigator.of(context).pop();
                }
              }
            },
            itemBuilder: (c) => [
              PopupMenuItem(value: 'add', child: Text(tr('Добавить упражнение'))),
              PopupMenuItem(value: 'delete', child: Text(tr('Удалить тренировку'))),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (inProgress) const _KeepScreenOn(),
          if (inProgress && ref.watch(workoutNotificationProvider))
            _LockScreenStatus(
              exercises: ref.watch(sessionExercisesProvider(sessionId)).value ?? const <SessionExerciseView>[],
            ),
          const RestTimerBar(),
          _SessionProgressBar(
            session: session,
            exercises: ref.watch(sessionExercisesProvider(sessionId)).value ?? const <SessionExerciseView>[],
          ),
          Expanded(
            child: AsyncView(
              value: ref.watch(sessionExercisesProvider(sessionId)),
              builder: (list) {
                if (list.isEmpty) {
                  return Center(
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.add),
                      label: Text(tr('Добавить упражнение')),
                      onPressed: () async {
                        final exId = await pickExercise(context);
                        if (exId != null) await journal.addExerciseToSession(sessionId, exId);
                      },
                    ),
                  );
                }
                return ListView(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
                  children: [
                    if (session.note != null)
                      Padding(padding: const EdgeInsets.all(8), child: Text(tr('Заметка: {0}', [session.note]))),
                    for (final r in ref.watch(newRecommendationsProvider).value ?? const <RecommendationView>[])
                      if (list.any((e) => e.plan?.programDayExerciseId == r.rec.programDayExerciseId))
                        RecommendationCard(r),
                    for (final (i, e) in list.indexed)
                      Appear(
                        key: ValueKey(e.se.id),
                        index: i,
                        child: _ExerciseCard(view: e, step: step, timerEnabled: inProgress),
                      ),
                  ],
                );
              },
            ),
          ),
          if (inProgress)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton(onPressed: finish, child: Text(tr('Завершить тренировку'))),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Держит на экране блокировки уведомление «следующий подход» и отсчёт отдыха.
/// Сам ничего не рисует; обновляет уведомление, когда меняются подходы или таймер.
class _LockScreenStatus extends ConsumerStatefulWidget {
  const _LockScreenStatus({required this.exercises});
  final List<SessionExerciseView> exercises;

  @override
  ConsumerState<_LockScreenStatus> createState() => _LockScreenStatusState();
}

class _LockScreenStatusState extends ConsumerState<_LockScreenStatus> {
  String? _shown;
  Timer? _restOver;

  @override
  void initState() {
    super.initState();
    NotificationService.instance.requestPermission();
  }

  @override
  void dispose() {
    _restOver?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timerEnd = ref.watch(restTimerProvider);
    final restEnd = timerEnd != null && timerEnd.isAfter(DateTime.now()) ? timerEnd : null;
    final resting = restEnd != null;
    final next = nextSet([
      for (final e in widget.exercises)
        (
          name: trName(e.exercise.name),
          sets: [
            for (final s in [...e.sets]..sort((a, b) => a.setNo.compareTo(b.setNo)))
              (
                isWarmup: s.isWarmup,
                closed: s.reps != null || s.status == 'skipped',
                weightKg: s.plannedWeightKg,
                reps: s.plannedReps,
              ),
          ],
        ),
    ]);
    if (widget.exercises.isEmpty) return const SizedBox.shrink();

    final String title, body;
    if (next == null) {
      title = tr('Все подходы выполнены');
      body = tr('Откройте приложение, чтобы завершить тренировку');
    } else {
      final target = next.reps == null
          ? ''
          : (next.weightKg == null ? tr('{0} повт.', [next.reps]) : tr('{0} кг × {1}', [formatKg(next.weightKg), next.reps]));
      title = resting ? tr('Отдых · дальше {0}', [next.exercise]) : next.exercise;
      body = [tr('Подход {0} из {1}', [next.setNo, next.setsTotal]), if (target.isNotEmpty) target].join(' · ');
    }
    final signature = '$title|$body|${restEnd?.millisecondsSinceEpoch ?? 0}';
    if (signature != _shown) {
      _shown = signature;
      NotificationService.instance.showWorkout(title: title, body: body, restEnd: restEnd);
      // Когда отдых закончится, уведомление нужно перерисовать без отсчёта.
      _restOver?.cancel();
      if (restEnd != null) {
        _restOver = Timer(restEnd.difference(DateTime.now()) + const Duration(seconds: 1), () {
          if (mounted) setState(() {});
        });
      }
    }
    return const SizedBox.shrink();
  }
}

/// Ход тренировки: полоса выполненных рабочих подходов, время и тоннаж.
class _SessionProgressBar extends StatefulWidget {
  const _SessionProgressBar({required this.session, required this.exercises});
  final WorkoutSession session;
  final List<SessionExerciseView> exercises;

  @override
  State<_SessionProgressBar> createState() => _SessionProgressBarState();
}

class _SessionProgressBarState extends State<_SessionProgressBar> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Время идёт только у незавершённой тренировки; раз в 20 с достаточно для минут.
    _ticker = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted && widget.session.status == 'in_progress') setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = sessionProgress([for (final e in widget.exercises) for (final s in e.sets) setBrief(s)]);
    if (p.total == 0) return const SizedBox.shrink();
    final s = widget.session;
    final endMs = s.finishedAt ?? DateTime.now().millisecondsSinceEpoch;
    final seconds = ((endMs - s.startedAt) ~/ 1000).clamp(0, 24 * 3600).toInt();
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(tr('Подходы {0} из {1}', [p.closed, p.total]), style: t.titleSmall),
              const Spacer(),
              Icon(Icons.schedule, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(formatDuration(seconds), style: t.bodyMedium),
              if (p.tonnageKg > 0) ...[
                const SizedBox(width: 12),
                Icon(Icons.fitness_center, size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 4),
                Text(formatTonnage(p.tonnageKg), style: t.bodyMedium),
              ],
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: p.share),
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
              builder: (context, v, _) => LinearProgressIndicator(
                value: v,
                minHeight: 8,
                color: p.complete ? const Color(0xFF2E9E4F) : scheme.primary,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Не даёт экрану гаснуть, пока открыта незавершённая тренировка.
class _KeepScreenOn extends StatefulWidget {
  const _KeepScreenOn();

  @override
  State<_KeepScreenOn> createState() => _KeepScreenOnState();
}

class _KeepScreenOnState extends State<_KeepScreenOn> {
  @override
  void initState() {
    super.initState();
    WakelockPlus.enable().catchError((_) {});
  }

  @override
  void dispose() {
    WakelockPlus.disable().catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _ExerciseCard extends ConsumerWidget {
  const _ExerciseCard({required this.view, required this.step, required this.timerEnabled});
  final SessionExerciseView view;
  final double step;
  final bool timerEnabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final journal = ref.read(journalRepoProvider);
    final plan = view.plan;
    final sets = [...view.sets]..sort((a, b) {
        if (a.isWarmup != b.isWarmup) return a.isWarmup ? -1 : 1;
        return a.setNo.compareTo(b.setNo);
      });
    var workNo = 0;

    void startRest() {
      if (timerEnabled) ref.read(restTimerProvider.notifier).start(view.restSec ?? defaultRestSec);
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: StatusDot(view.status, size: 16)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(trName(view.exercise.name), style: Theme.of(context).textTheme.titleMedium),
                      if (plan != null)
                        Text(
                          tr('План: {0} × {1}–{2} · {3} кг · RIR {4}', [plan.sets, plan.repsMin, plan.repsMax, formatKg(plan.weightKg), plan.targetRir]),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (view.previous case final prev?)
                        Text(
                          tr('Прошлый раз ({0}): {1}', [ruDate(prev.date).substring(0, 5), prev.summary]),
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: Theme.of(context).colorScheme.primary),
                        ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) async {
                    switch (v) {
                      case 'set':
                        await journal.addSet(view.se.id);
                      case 'warmup':
                        await journal.addSet(view.se.id, warmup: true);
                      case 'remove':
                        if (await confirm(context, tr('Убрать упражнение из тренировки?'))) {
                          await journal.removeSessionExercise(view.se.id);
                        }
                    }
                  },
                  itemBuilder: (c) => [
                    PopupMenuItem(value: 'set', child: Text(tr('Добавить подход'))),
                    PopupMenuItem(value: 'warmup', child: Text(tr('Добавить разминочный подход'))),
                    PopupMenuItem(value: 'remove', child: Text(tr('Убрать упражнение'))),
                  ],
                ),
              ],
            ),
            for (final s in sets)
              _SetRow(
                set: s,
                label: s.isWarmup ? tr('Р') : '${++workNo}',
                isRecord: s.id == view.recordSetId,
                targetRir: plan?.targetRir,
                onPlanned: () async {
                  HapticFeedback.mediumImpact();
                  final record = await journal.completeAsPlanned(s.id, targetRir: plan?.targetRir);
                  startRest();
                  if (!context.mounted) return;
                  if (record != null) {
                    showRecordCelebration(context, trName(view.exercise.name), record);
                  } else {
                    // Быстрая отмена случайного нажатия: подход возвращается в «не выполнен».
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(
                        duration: const Duration(seconds: 4),
                        // Со кнопкой действия SnackBar по умолчанию не исчезает сам и закрывает «Завершить».
                        persist: false,
                        content: Text(tr('{0}: подход отмечен по плану', [trName(view.exercise.name)])),
                        action: SnackBarAction(
                          label: tr('Отменить'),
                          onPressed: () {
                            journal.resetSet(s.id);
                            if (timerEnabled) ref.read(restTimerProvider.notifier).stop();
                          },
                        ),
                      ));
                  }
                },
                onEdit: () async {
                  final saved = await showModalBottomSheet<SetSaveResult>(
                    context: context,
                    isScrollControlled: true,
                    showDragHandle: true,
                    builder: (_) => SetEditor(set: s, step: step, targetRir: plan?.targetRir, previous: _previous(sets, s)),
                  );
                  if (saved == null) return;
                  if (!saved.warmup) startRest();
                  if (saved.record != null && context.mounted) {
                    showRecordCelebration(context, trName(view.exercise.name), saved.record!);
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  /// Последний выполненный подход перед данным — для подстановки значений в свободной тренировке.
  static SetLog? _previous(List<SetLog> sets, SetLog current) {
    SetLog? prev;
    for (final s in sets) {
      if (s.id == current.id) break;
      if (s.reps != null) prev = s;
    }
    return prev;
  }
}

class _SetRow extends StatelessWidget {
  const _SetRow({
    required this.set,
    required this.label,
    required this.targetRir,
    required this.onPlanned,
    required this.onEdit,
    this.isRecord = false,
  });
  final SetLog set;
  final bool isRecord;
  final String label;
  final int? targetRir;
  final VoidCallback onPlanned;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final status = SetStatus.fromDb(set.status);
    final done = set.reps != null;
    final skipped = status == SetStatus.skipped;
    final hasPlan = set.plannedReps != null;
    final t = Theme.of(context).textTheme;

    final String main;
    if (done) {
      main = tr('{0} кг × {1}{2}', [formatKg(set.weightKg), set.reps, set.rir != null ? ' · RIR ${set.rir}' : '']);
    } else if (skipped) {
      main = tr('Пропущен');
    } else if (hasPlan) {
      main = tr('{0} кг × {1}', [formatKg(set.plannedWeightKg), set.plannedReps]);
    } else {
      main = set.isWarmup ? tr('Разминочный подход') : tr('Подход без плана');
    }

    return InkWell(
      onTap: onEdit,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              child: Text(label, textAlign: TextAlign.center, style: t.titleMedium),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
              width: done ? 8 : 6,
              height: 40,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                color: done && set.isWarmup ? Theme.of(context).colorScheme.outline : statusColor(status, context),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    layoutBuilder: (current, previous) =>
                        Stack(alignment: Alignment.centerLeft, children: [...previous, if (current != null) current]),
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                          position: Tween(begin: const Offset(0, 0.4), end: Offset.zero).animate(a), child: child),
                    ),
                    child: Text(main,
                        key: ValueKey(main),
                        style: done ? t.titleMedium : t.titleMedium?.copyWith(color: Theme.of(context).hintColor)),
                  ),
                  if (done && (status != null || set.weightReduced || set.note != null || set.isWarmup || isRecord))
                    Row(
                      children: [
                        if (status != null && !set.isWarmup)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(_statusIcon(status), size: 14, color: statusColor(status, context)),
                          ),
                        Flexible(
                          child: Text(
                            [
                              if (isRecord) tr('рекорд 1ПМ {0} кг', [formatKg((set.e1rmKg! * 10).round() / 10)]),
                              if (set.isWarmup) tr('разминка'),
                              if (status != null) status.label.toLowerCase(),
                              if (set.weightReduced) tr('вес снижен'),
                              if (set.note != null) set.note!,
                            ].join(' · '),
                            style: t.bodySmall,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            if (!done && !skipped && hasPlan)
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: onPlanned,
                  icon: const Icon(Icons.check),
                  label: Text(tr('По плану')),
                ),
              )
            else if (!done && !skipped)
              SizedBox(height: 48, child: FilledButton.tonal(onPressed: onEdit, child: Text(tr('Ввести'))))
            else ...[
              AnimatedScale(
                scale: isRecord ? 1 : 0,
                duration: const Duration(milliseconds: 400),
                curve: Curves.elasticOut,
                child: const Icon(Icons.emoji_events, color: Color(0xFFF2B01E)),
              ),
              IconButton(onPressed: onEdit, icon: const Icon(Icons.edit_outlined)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Итог сохранения подхода в редакторе.
class SetSaveResult {
  const SetSaveResult({required this.warmup, this.record});
  final bool warmup;

  /// Новый расчётный 1ПМ, если подход побил рекорд упражнения.
  final double? record;
}

/// Редактор подхода с крупными кнопками ± (ввод одной рукой).
class SetEditor extends ConsumerStatefulWidget {
  const SetEditor({super.key, required this.set, required this.step, this.targetRir, this.previous});
  final SetLog set;
  final double step;
  final int? targetRir;
  final SetLog? previous;

  @override
  ConsumerState<SetEditor> createState() => _SetEditorState();
}

class _SetEditorState extends ConsumerState<SetEditor> {
  late double _weight;
  late int _reps;
  int? _rir;
  late bool _warmup;
  late final TextEditingController _note;

  @override
  void initState() {
    super.initState();
    final s = widget.set;
    final p = widget.previous;
    _weight = s.weightKg ?? s.plannedWeightKg ?? p?.weightKg ?? 0;
    _reps = s.reps ?? s.plannedReps ?? p?.reps ?? 8;
    _rir = s.reps != null ? s.rir : (s.isWarmup ? null : widget.targetRir);
    _warmup = s.isWarmup;
    _note = TextEditingController(text: s.note ?? '');
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final record = await ref.read(journalRepoProvider).saveSet(
          widget.set.id,
          weightKg: _weight,
          reps: _reps,
          rir: _warmup ? null : _rir,
          isWarmup: _warmup,
          note: _note.text,
        );
    if (mounted) Navigator.of(context).pop(SetSaveResult(warmup: _warmup, record: record));
  }

  @override
  Widget build(BuildContext context) {
    final journal = ref.read(journalRepoProvider);
    final s = widget.set;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (s.plannedReps != null)
              Text(tr('План: {0} кг × {1}', [formatKg(s.plannedWeightKg), s.plannedReps]), style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 8),
            _Stepper(
              label: tr('Вес, кг'),
              value: formatKg(_weight),
              onMinus: () => setState(() => _weight = (_weight - widget.step).clamp(0, 1000).toDouble()),
              onPlus: () => setState(() => _weight = (_weight + widget.step).clamp(0, 1000).toDouble()),
              onTapValue: () async {
                final v = await askWeight(context, tr('Вес, кг'), initialKg: _weight);
                if (v != null && v >= 0) setState(() => _weight = v);
              },
            ),
            RulerPicker(
              value: _weight,
              step: widget.step,
              max: 500,
              majorEvery: 4,
              label: formatKg,
              onChanged: (v) => setState(() => _weight = v),
            ),
            const SizedBox(height: 8),
            _Stepper(
              label: tr('Повторы'),
              value: '$_reps',
              onMinus: () => setState(() => _reps = (_reps - 1).clamp(0, 100)),
              onPlus: () => setState(() => _reps = (_reps + 1).clamp(0, 100)),
              onTapValue: () async {
                final v = await askNumber(context, tr('Повторы'), initial: _reps.toDouble(), integer: true);
                if (v != null && v >= 0) setState(() => _reps = v.round());
              },
            ),
            RulerPicker(
              value: _reps.toDouble(),
              step: 1,
              max: 50,
              majorEvery: 5,
              label: (v) => v.round().toString(),
              onChanged: (v) => setState(() => _reps = v.round()),
            ),
            const SizedBox(height: 8),
            if (!_warmup && s.plannedReps != null) _StatusPreview(set: s, weightKg: _weight, reps: _reps),
            if (!_warmup) ...[
              Align(alignment: Alignment.centerLeft, child: Text(tr('RIR — повторов в запасе'), style: Theme.of(context).textTheme.labelLarge)),
              const SizedBox(height: 4),
              Row(
                children: [
                  for (var r = 0; r <= 5; r++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: ChoiceChip(
                          label: SizedBox(width: double.infinity, child: Text('$r', textAlign: TextAlign.center)),
                          selected: _rir == r,
                          showCheckmark: false,
                          onSelected: (on) => setState(() => _rir = on ? r : null),
                        ),
                      ),
                    ),
                ],
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Разминочный подход')),
              subtitle: Text(tr('Не идёт в аналитику')),
              value: _warmup,
              onChanged: (v) => setState(() => _warmup = v),
            ),
            TextField(controller: _note, decoration: InputDecoration(labelText: tr('Заметка к подходу'), isDense: true)),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 56,
              child: FilledButton(onPressed: _save, child: Text(tr('Сохранить подход'))),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: () async {
                    await journal.skipSet(s.id);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: Text(tr('Пропустить')),
                ),
                if (s.reps != null || s.status != null)
                  TextButton(
                    onPressed: () async {
                      await journal.resetSet(s.id);
                      if (context.mounted) Navigator.of(context).pop();
                    },
                    child: Text(tr('Сбросить')),
                  ),
                TextButton(
                  onPressed: () async {
                    await journal.deleteSet(s.id);
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  child: Text(tr('Удалить подход')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Каким будет статус подхода с введёнными весом и повторами. Сниженный вес
/// пересчитывается в повторы на плановом весе, поэтому вес 0 не даёт «выполнено».
class _StatusPreview extends StatelessWidget {
  const _StatusPreview({required this.set, required this.weightKg, required this.reps});
  final SetLog set;
  final double weightKg;
  final int reps;

  @override
  Widget build(BuildContext context) {
    final status = setStatus(
      plannedRepsMin: set.plannedReps,
      actualReps: reps,
      plannedWeightKg: set.plannedWeightKg,
      actualWeightKg: weightKg,
    );
    if (status == null) return const SizedBox.shrink();
    final reduced = isWeightReduced(set.plannedWeightKg, weightKg);
    final color = statusColor(status, context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(
          children: [
            Icon(_statusIcon(status), color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                reduced
                    ? tr('Засчитается: {0} — вес ниже плана', [status.label.toLowerCase()])
                    : tr('Засчитается: {0}', [status.label.toLowerCase()]),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Значок статуса: цвет — не единственный носитель информации.
IconData _statusIcon(SetStatus s) => switch (s) {
      SetStatus.done => Icons.check_circle,
      SetStatus.minorMiss => Icons.check_circle_outline,
      SetStatus.partial => Icons.adjust,
      SetStatus.failed => Icons.cancel,
      SetStatus.skipped => Icons.remove_circle_outline,
    };

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.value,
    required this.onMinus,
    required this.onPlus,
    required this.onTapValue,
  });
  final String label;
  final String value;
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  final VoidCallback onTapValue;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 72, height: 64, child: FilledButton.tonal(onPressed: onMinus, child: const Icon(Icons.remove, size: 32))),
        Expanded(
          child: InkWell(
            onTap: onTapValue,
            child: Column(
              children: [
                Text(label, style: Theme.of(context).textTheme.labelMedium),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 120),
                  transitionBuilder: (child, a) => ScaleTransition(scale: Tween(begin: 0.85, end: 1.0).animate(a), child: child),
                  child: Text(value, key: ValueKey(value), style: Theme.of(context).textTheme.headlineMedium),
                ),
              ],
            ),
          ),
        ),
        SizedBox(width: 72, height: 64, child: FilledButton.tonal(onPressed: onPlus, child: const Icon(Icons.add, size: 32))),
      ],
    );
  }
}

/// Полоса таймера отдыха. Отсчёт идёт от момента окончания, поэтому переживает сворачивание приложения.
class RestTimerBar extends ConsumerStatefulWidget {
  const RestTimerBar({super.key});

  @override
  ConsumerState<RestTimerBar> createState() => _RestTimerBarState();
}

class _RestTimerBarState extends ConsumerState<RestTimerBar> {
  Timer? _ticker;
  bool _signaled = false;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted && ref.read(restTimerProvider) != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final end = ref.watch(restTimerProvider);
    ref.listen(restTimerProvider, (_, _) => _signaled = false);
    if (end == null) return const SizedBox.shrink();
    final left = end.difference(DateTime.now()).inSeconds;
    final over = left <= 0;
    if (over && !_signaled) {
      _signaled = true;
      HapticFeedback.vibrate();
    }
    final scheme = Theme.of(context).colorScheme;
    final shown = over ? 0 : left;
    final total = ref.read(restTimerProvider.notifier).totalSec;
    return Material(
      color: over ? scheme.tertiaryContainer : scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: over
                  ? const Icon(Icons.notifications_active)
                  : TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: total <= 0 ? 0 : (left / total).clamp(0, 1).toDouble()),
                      duration: const Duration(milliseconds: 500),
                      builder: (context, v, _) => CircularProgressIndicator(
                        value: v,
                        strokeWidth: 4,
                        backgroundColor: scheme.onSecondaryContainer.withValues(alpha: 0.15),
                      ),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                over
                    ? tr('Отдых окончен')
                    : tr('Отдых: {0}:{1}', [shown ~/ 60, (shown % 60).toString().padLeft(2, '0')]),
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            if (!over)
              TextButton(
                onPressed: () => ref.read(restTimerProvider.notifier).extend(30),
                child: Text(tr('+30 с')),
              ),
            TextButton(onPressed: () => ref.read(restTimerProvider.notifier).stop(), child: Text(over ? tr('Закрыть') : tr('Стоп'))),
          ],
        ),
      ),
    );
  }
}
