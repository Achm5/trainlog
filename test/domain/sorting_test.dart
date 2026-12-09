import 'package:flutter_test/flutter_test.dart';
import 'package:trainlog/data/database.dart';
import 'package:trainlog/domain/sorting.dart';

void main() {
  test('алфавит: регистр не важен, ё рядом с е', () {
    final names = ['ягодичный мост', 'Ёлочка', 'Армейский жим', 'жим лёжа', 'Жим ногами', 'Бег'];
    names.sort(compareAlpha);
    expect(names, ['Армейский жим', 'Бег', 'Ёлочка', 'жим лёжа', 'Жим ногами', 'ягодичный мост']);
  });

  test('группы мышц сверху вниз, свои — в конце по алфавиту', () {
    final groups = ['Икры', 'Грудь', 'Моя группа', 'Трапеции', 'Квадрицепсы', 'Бицепс', 'Абдукторы'];
    groups.sort(compareAnatomical);
    expect(groups, ['Трапеции', 'Грудь', 'Бицепс', 'Квадрицепсы', 'Икры', 'Абдукторы', 'Моя группа']);
  });

  test('все группы мышц справочника есть в порядке «сверху вниз»', () async {
    final db = AppDatabase.memory();
    final names = [for (final m in await db.select(db.muscleGroups).get()) m.name];
    expect(names.where((n) => !anatomicalOrder.contains(n)), isEmpty);
    expect(anatomicalOrder.toSet(), hasLength(anatomicalOrder.length));
    await db.close();
  });

  test('основная группа упражнения — с наибольшей долей', () {
    expect(primaryMuscle({'Трицепс': 0.5, 'Грудь': 1.0, 'Передняя дельта': 0.5}), 'Грудь');
    expect(primaryMuscle({'Ягодицы': 1.0, 'Квадрицепсы': 1.0}), 'Ягодицы');
    expect(primaryMuscle({}), isNull);
  });
}
