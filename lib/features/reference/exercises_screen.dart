import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/reference_repo.dart';
import '../../domain/sorting.dart';
import '../../data/database.dart';
import '../../providers.dart';
import '../common.dart';
import 'package:trainlog/i18n.dart';

/// Справочник упражнений с фильтрами: группа мышц, оборудование, тип.
/// В режиме выбора ([pickMode]) нажатие возвращает id упражнения.
class ExercisesScreen extends ConsumerStatefulWidget {
  const ExercisesScreen({super.key, this.pickMode = false});
  final bool pickMode;

  @override
  ConsumerState<ExercisesScreen> createState() => _ExercisesScreenState();
}

class _ExercisesScreenState extends ConsumerState<ExercisesScreen> {
  String _query = '';
  int? _muscleId;
  int? _equipmentId;
  String? _kind;
  bool _archived = false;

  /// Порядок списка: по алфавиту или по основной группе мышц сверху вниз.
  bool _byMuscle = false;

  @override
  void initState() {
    super.initState();
    ref.read(appStateProvider).get(stateExerciseSort).then((v) {
      if (mounted && v == 'muscle') setState(() => _byMuscle = true);
    });
  }

  void _setSort(bool byMuscle) {
    setState(() => _byMuscle = byMuscle);
    ref.read(appStateProvider).set(stateExerciseSort, byMuscle ? 'muscle' : 'alpha');
  }

  bool _match(ExerciseView v) {
    final e = v.exercise;
    if (_query.isNotEmpty &&
        !e.name.toLowerCase().contains(_query.toLowerCase()) &&
        !trName(e.name).toLowerCase().contains(_query.toLowerCase())) {
      return false;
    }
    if (_kind != null && e.kind != _kind) return false;
    if (_equipmentId != null && e.equipmentId != _equipmentId) return false;
    if (_muscleId != null && !v.muscles.any((m) => m.muscleGroupId == _muscleId)) return false;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final exercises = ref.watch(exercisesProvider(_archived));
    final muscles = ref.watch(muscleGroupsProvider).value ?? const [];
    final equipment = ref.watch(equipmentProvider).value ?? const [];
    final muscleNames = {for (final m in muscles) m.id: trName(m.name)};

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pickMode ? tr('Выбор упражнения') : tr('Упражнения')),
        actions: [
          PopupMenuButton<bool>(
            tooltip: tr('Порядок списка'),
            icon: const Icon(Icons.sort),
            initialValue: _byMuscle,
            onSelected: _setSort,
            itemBuilder: (c) => [
              CheckedPopupMenuItem(value: false, checked: !_byMuscle, child: Text(tr('По алфавиту'))),
              CheckedPopupMenuItem(value: true, checked: _byMuscle, child: Text(tr('По группам мышц'))),
            ],
          ),
          if (!widget.pickMode)
            IconButton(
              tooltip: _archived ? tr('Скрыть архивные') : tr('Показать архивные'),
              icon: Icon(_archived ? Icons.inventory_2 : Icons.inventory_2_outlined),
              onPressed: () => setState(() => _archived = !_archived),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/exercise/new'),
        icon: const Icon(Icons.add),
        label: Text(tr('Своё упражнение')),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              decoration: InputDecoration(prefixIcon: Icon(Icons.search), hintText: tr('Поиск по названию'), isDense: true),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                _FilterMenu<int>(
                  label: tr('Группа мышц'),
                  value: _muscleId,
                  items: {for (final m in muscles) m.id: trName(m.name)},
                  onChanged: (v) => setState(() => _muscleId = v),
                ),
                const SizedBox(width: 8),
                _FilterMenu<int>(
                  label: tr('Оборудование'),
                  value: _equipmentId,
                  items: {for (final e in equipment) e.id: trName(e.name)},
                  onChanged: (v) => setState(() => _equipmentId = v),
                ),
                const SizedBox(width: 8),
                _FilterMenu<String>(
                  label: tr('Тип'),
                  value: _kind,
                  items: {'compound': tr('Базовое'), 'isolation': tr('Изолирующее')},
                  onChanged: (v) => setState(() => _kind = v),
                ),
              ],
            ),
          ),
          Expanded(
            child: AsyncView(
              value: exercises,
              builder: (list) {
                final items = list.where(_match).toList();
                if (items.isEmpty) return Center(child: Text(tr('Ничего не найдено')));
                final rows = _byMuscle ? _grouped(items, muscles) : [for (final v in items) _Row.item(v)];
                return ListView.builder(
                  padding: const EdgeInsets.only(bottom: 88),
                  itemCount: rows.length,
                  itemBuilder: (c, i) {
                    final r = rows[i];
                    if (r.header != null) return _SectionHeader(r.header!, count: r.count);
                    final v = r.item!;
                    final e = v.exercise;
                    final ms = [...v.muscles]..sort((a, b) => b.share.compareTo(a.share));
                    return ListTile(
                      title: Text(trName(e.name) + (e.isArchived ? tr(' (в архиве)') : '')),
                      subtitle: Text([
                        e.kind == 'compound' ? tr('Базовое') : tr('Изолирующее'),
                        ms.map((m) => '${muscleNames[m.muscleGroupId] ?? ''} ${m.share.toString().replaceAll('.', decSep)}').join(', '),
                      ].join(' · ')),
                      trailing: widget.pickMode
                          ? const Icon(Icons.add_circle_outline)
                          : (e.baseExerciseId != null ? const Icon(Icons.subdirectory_arrow_right, size: 18) : null),
                      onTap: () => widget.pickMode ? Navigator.of(context).pop(e.id) : context.push('/exercise/${e.id}'),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Строка списка: заголовок группы мышц или упражнение.
class _Row {
  const _Row.header(this.header, this.count) : item = null;
  const _Row.item(this.item)
      : header = null,
        count = 0;
  final String? header;
  final int count;
  final ExerciseView? item;
}

/// Упражнения по основной группе мышц (наибольшая доля); группы сверху вниз, внутри — по алфавиту.
List<_Row> _grouped(List<ExerciseView> items, List<MuscleGroup> muscles) {
  final nameOf = {for (final m in muscles) m.id: m.name};
  final byGroup = <String, List<ExerciseView>>{};
  for (final v in items) {
    final primary = primaryMuscle({
      for (final m in v.muscles)
        if (nameOf[m.muscleGroupId] != null) nameOf[m.muscleGroupId]!: m.share,
    });
    byGroup.putIfAbsent(primary ?? '', () => []).add(v);
  }
  final keys = byGroup.keys.toList()
    ..sort((a, b) {
      if (a.isEmpty != b.isEmpty) return a.isEmpty ? 1 : -1;
      return compareAnatomical(a, b, shown: trName);
    });
  return [
    for (final k in keys) ...[
      _Row.header(k.isEmpty ? tr('Без группы мышц') : trName(k), byGroup[k]!.length),
      for (final v in byGroup[k]!) _Row.item(v),
    ],
  ];
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.text, {required this.count});
  final String text;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surfaceContainerLow,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Expanded(
            child: Text(text.toUpperCase(),
                style: Theme.of(context).textTheme.labelLarge?.copyWith(color: scheme.primary, letterSpacing: 0.6)),
          ),
          Text('$count', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _FilterMenu<T> extends StatelessWidget {
  const _FilterMenu({required this.label, required this.value, required this.items, required this.onChanged});
  final String label;
  final T? value;
  final Map<T, String> items;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T?>(
      onSelected: onChanged,
      itemBuilder: (c) => [
        PopupMenuItem<T?>(value: null, child: Text(tr('Все · {0}', [label]))),
        for (final e in items.entries) PopupMenuItem<T?>(value: e.key, child: Text(e.value)),
      ],
      child: Chip(
        label: Text(value == null ? label : items[value] ?? label),
        avatar: Icon(value == null ? Icons.filter_list : Icons.check, size: 18),
      ),
    );
  }
}

/// Открывает справочник в режиме выбора и возвращает id упражнения.
Future<int?> pickExercise(BuildContext context) => Navigator.of(context)
    .push<int>(MaterialPageRoute(builder: (_) => const ExercisesScreen(pickMode: true)));
