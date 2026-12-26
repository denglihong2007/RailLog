enum TrainCategory { emu, coach, locomotive }

class TrainModelParseResult {
  const TrainModelParseResult({
    required this.rawSegment,
    required this.category,
    required this.prefix,
    required this.model,
    required this.numbers,
    this.segmentCount = 1,
  });

  final String rawSegment;
  final TrainCategory category;
  final String prefix;
  final String model;
  final List<String> numbers;

  /// 同一编组内该车型被写了多少段（CRH3C+CRH3C 为 2，车号可省略）。
  final int segmentCount;

  String get modelCode => '$prefix$model';

  /// 统计口径的车型代码：统一大写，避免同一车型因大小写写法不同被拆成两种。
  String get statisticsCode =>
      (category == TrainCategory.coach ? model : modelCode).toUpperCase();
}

/// 一次行程中一段完整的列车编组。列车中途改变编组时，各编组之间以“/”
/// 分隔；编组内部的车型仍以“+”分隔。
class TrainModelFormation {
  const TrainModelFormation({required this.segments});

  final List<TrainModelParseResult> segments;
}

class TrainModelParser {
  const TrainModelParser._();

  static const List<String> _sortedPrefixes = [
    'SYZ',
    'SYW',
    'SRZ1',
    'SRZ2',
    'SRZ',
    'SRW',
    'GRW',
    'RZT',
    'RZ1',
    'RZ2',
    'YZ',
    'YW',
    'RZ',
    'RW',
    'XL',
    'UZ',
    'KD',
    'WX',
    'CA',
  ];

  // 'RZ2'/'SRZ2' are also the beginning of standard 25-type coach models
  // (RZ25G, SRZ25K, ...). Such a segment must be split as 'RZ'/'SRZ' + '25x'
  // instead, so a prefix listed here only applies when the segment does not
  // start with its longer counterpart.
  static const Map<String, String> _longerPrefixes = {
    'RZ2': 'RZ25',
    'SRZ2': 'SRZ25',
  };

  /// 解析整条车型录入串。同一编组内的车型以“+”分隔，同一车型的多个车号
  /// 以“&”分隔，不同完整编组之间以“/”分隔。跨编组按车型合并，因此一个
  /// 行程里的同一车型只会出现一次。
  static List<TrainModelParseResult> parse(String? input) {
    final source = input?.trim() ?? '';
    if (source.isEmpty) return const [];

    return _mergeSegments([
      for (final formation in source.split('/')) ...formation.split('+'),
    ]);
  }

  /// 按编组解析，供界面分组展示。编组内部与 [parse] 一样按车型合并去重，
  /// 空编组直接丢弃。
  static List<TrainModelFormation> parseFormations(String? input) {
    final source = input?.trim() ?? '';
    if (source.isEmpty) return const [];

    final formations = <TrainModelFormation>[];
    for (final rawFormation in source.split('/')) {
      final segments = _mergeSegments(rawFormation.split('+'));
      if (segments.isEmpty) continue;
      formations.add(TrainModelFormation(segments: segments));
    }
    return List.unmodifiable(formations);
  }

  static List<TrainModelParseResult> _mergeSegments(
    Iterable<String> rawSegments,
  ) {
    final resultsByKey = <String, TrainModelParseResult>{};
    final orderedKeys = <String>[];
    for (final rawPart in rawSegments) {
      final segment = rawPart.trim();
      if (segment.isEmpty) continue;

      late final TrainCategory category;
      var prefix = '';
      late final String model;
      late final List<String> numbers;

      if (_startsWithIgnoreCase(segment, 'MTR') ||
          _startsWithIgnoreCase(segment, 'CR') ||
          _startsWithIgnoreCase(segment, 'LCR') ||
          _startsWithIgnoreCase(segment, 'CJ')) {
        category = TrainCategory.emu;
        final parsed = _parseEmuSegment(segment);
        model = parsed.$1;
        numbers = parsed.$2;
      } else {
        final parsed = _parseLocoOrCoachSegment(segment);
        category = parsed.$1;
        prefix = parsed.$2;
        model = parsed.$3;
        numbers = parsed.$4;
      }

      final key = '${category.name}_${prefix}_$model'.toLowerCase();
      final existing = resultsByKey[key];
      if (existing == null) {
        resultsByKey[key] = TrainModelParseResult(
          rawSegment: segment,
          category: category,
          prefix: prefix,
          model: model,
          numbers: List.unmodifiable(numbers),
        );
        orderedKeys.add(key);
        continue;
      }

      final mergedNumbers = [...existing.numbers];
      for (final number in numbers) {
        if (!mergedNumbers.any(
          (existingNumber) =>
              existingNumber.toLowerCase() == number.toLowerCase(),
        )) {
          mergedNumbers.add(number);
        }
      }
      resultsByKey[key] = TrainModelParseResult(
        rawSegment: existing.rawSegment,
        category: existing.category,
        prefix: existing.prefix,
        model: existing.model,
        numbers: List.unmodifiable(mergedNumbers),
        segmentCount: existing.segmentCount + 1,
      );
    }
    return List.unmodifiable(orderedKeys.map((key) => resultsByKey[key]!));
  }

  static bool containsEmu(String? input) =>
      parse(input).any((parsed) => parsed.category == TrainCategory.emu);

  static (String, List<String>) _parseEmuSegment(String segment) {
    final lastAmpersand = segment.lastIndexOf('&');
    final searchEnd = lastAmpersand >= 0 ? lastAmpersand : segment.length;
    var numberStart = searchEnd;

    while (numberStart > 0) {
      final character = segment[numberStart - 1];
      if (!_isDigit(character) && character != '&') break;
      numberStart--;
    }

    if (numberStart > 0 && numberStart < segment.length) {
      final separator = segment[numberStart - 1];
      if (separator == '-' || separator == ' ') {
        return (
          segment.substring(0, numberStart - 1),
          _parseNumbers(segment.substring(numberStart)),
        );
      }
    }

    return (segment, const []);
  }

  static (TrainCategory, String, String, List<String>) _parseLocoOrCoachSegment(
    String segment,
  ) {
    final spaceIndex = segment.indexOf(' ');
    final modelPart =
        (spaceIndex >= 0 ? segment.substring(0, spaceIndex) : segment).trim();
    final numberPart =
        (spaceIndex >= 0 ? segment.substring(spaceIndex + 1) : '').trim();
    final numbers = numberPart.isEmpty ? <String>[] : _parseNumbers(numberPart);

    for (final prefix in _sortedPrefixes) {
      if (!_startsWithIgnoreCase(modelPart, prefix)) continue;
      final longerPrefix = _longerPrefixes[prefix];
      if (longerPrefix != null &&
          _startsWithIgnoreCase(modelPart, longerPrefix)) {
        continue;
      }
      return (
        TrainCategory.coach,
        prefix,
        modelPart.substring(prefix.length),
        numbers,
      );
    }

    final category =
        modelPart.toUpperCase().contains('M1') ||
            (_hasTwoContinuousDigits(modelPart) &&
                !modelPart.toUpperCase().contains('DF'))
        ? TrainCategory.coach
        : TrainCategory.locomotive;
    return (category, '', modelPart, numbers);
  }

  static List<String> _parseNumbers(String value) {
    final numbers = <String>[];
    for (final part in value.split('&')) {
      final number = part.trim();
      if (number.isEmpty ||
          numbers.any(
            (existing) => existing.toLowerCase() == number.toLowerCase(),
          )) {
        continue;
      }
      numbers.add(number);
    }
    return numbers;
  }

  static bool _startsWithIgnoreCase(String value, String prefix) {
    if (value.length < prefix.length) return false;
    return value.substring(0, prefix.length).toUpperCase() == prefix;
  }

  static bool _hasTwoContinuousDigits(String value) {
    for (var i = 0; i < value.length - 1; i++) {
      if (_isDigit(value[i]) && _isDigit(value[i + 1])) return true;
    }
    return false;
  }

  static bool _isDigit(String value) {
    final codeUnit = value.codeUnitAt(0);
    return codeUnit >= 0x30 && codeUnit <= 0x39;
  }
}
