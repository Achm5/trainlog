/// Порядок в списках: по алфавиту и по группам мышц «сверху вниз». Чистые функции.
library;

/// Ключ сравнения для алфавитного порядка: регистр не важен, «ё» стоит вместе с «е»
/// (побайтовый порядок SQLite ставит «Ё» после «Я»).
String sortKey(String s) => s.trim().toLowerCase().replaceAll('ё', 'е');

int compareAlpha(String a, String b) {
  final c = sortKey(a).compareTo(sortKey(b));
  return c != 0 ? c : a.compareTo(b);
}

/// Группы мышц справочника в порядке «сверху вниз» по телу: от шеи к голени.
const anatomicalOrder = <String>[
  'Трапеции',
  'Передняя дельта',
  'Средняя дельта',
  'Задняя дельта',
  'Грудь',
  'Спина',
  'Разгибатели спины',
  'Бицепс',
  'Трицепс',
  'Предплечья',
  'Пресс',
  'Ягодицы',
  'Квадрицепсы',
  'Бицепс бедра',
  'Икры',
];

/// Место группы мышц сверху вниз; свои группы пользователя — после справочных.
int anatomicalRank(String name) {
  final i = anatomicalOrder.indexOf(name.trim());
  return i < 0 ? anatomicalOrder.length : i;
}

/// Сравнение групп мышц сверху вниз; свои группы — по алфавиту ([shown] — название на экране).
int compareAnatomical(String a, String b, {String Function(String)? shown}) {
  final r = anatomicalRank(a).compareTo(anatomicalRank(b));
  if (r != 0) return r;
  final f = shown ?? (s) => s;
  return compareAlpha(f(a), f(b));
}

/// Основная группа упражнения — с наибольшей долей (при равенстве — выше по телу).
/// [shares]: название группы → доля. null, если групп нет.
String? primaryMuscle(Map<String, double> shares) {
  String? best;
  for (final e in shares.entries) {
    if (best == null) {
      best = e.key;
      continue;
    }
    final d = e.value - shares[best]!;
    if (d > 1e-9 || (d.abs() <= 1e-9 && anatomicalRank(e.key) < anatomicalRank(best))) best = e.key;
  }
  return best;
}
