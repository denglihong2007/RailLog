/// 「车次大全」的车次字头分类，规则与 API 端 AchievementEngine 保持一致：
/// G、D、C、S、T、K 自 2026-12-28 起统计；此前乘坐的 T 记作 N，K 与四位数
/// 纯数字记作 V；Z、Y、N、V 统计全部行程。
final DateTime trainLetterRecountCutover = DateTime(2026, 12, 28);

const Set<String> trainLetterCategories = {
  'G',
  'T',
  'K',
  'D',
  'C',
  'S',
  'Z',
  'N',
  'V',
  'Y',
};

/// 与 API 的 TrainNumberClassifier.Normalize 一致：去「次」、空白，
/// 号对只取斜杠前的第一个号，统一大写。
String normalizeTrainNumberForCategory(String? value) {
  if (value == null) return '';
  var normalized = value
      .replaceAll('次', '')
      .replaceAll(' ', '')
      .replaceAll('\t', '')
      .trim()
      .toUpperCase();
  final separator = normalized.indexOf('/');
  if (separator >= 0) normalized = normalized.substring(0, separator);
  return normalized;
}

/// 返回车次所属的「车次大全」字头类别；不属于常见字头时返回 null。
String? trainLetterCategory(String? trainNumber, DateTime departure) {
  final train = normalizeTrainNumberForCategory(trainNumber);
  if (train.isEmpty) return null;
  final recounted = !departure.isBefore(trainLetterRecountCutover);
  if (_isAsciiDigits(train)) {
    return !recounted && train.length == 4 ? 'V' : null;
  }
  final first = train[0];
  if (first == 'Z' || first == 'Y' || first == 'N' || first == 'V') {
    return first;
  }
  if (first == 'T') return recounted ? 'T' : 'N';
  if (first == 'K') return recounted ? 'K' : 'V';
  if (first == 'G' || first == 'D' || first == 'C' || first == 'S') {
    return recounted ? first : null;
  }
  return null;
}

bool _isAsciiDigits(String value) {
  if (value.isEmpty) return false;
  for (final code in value.codeUnits) {
    if (code < 0x30 || code > 0x39) return false;
  }
  return true;
}
