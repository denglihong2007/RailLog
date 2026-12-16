/// 来自 12306 `station_name.js` 的车站拼音别名：全拼与首字母缩写。
class StationPinyinAlias {
  const StationPinyinAlias({
    required this.fullPinyin,
    required this.initials,
  });

  final String fullPinyin;
  final String initials;
}

/// 解析站名 → 拼音别名。
///
/// 记录形如 `@zyx|资阳西|ZIE|ziyangxi|zyx|...`：第 4、5 个字段是拼音全拼与
/// 首字母缩写；带 `@` 的第 1 个字段只是索引，不能当缩写用（北京大兴的索引与
/// 北京西相同，缩写却是 bjdx）。
Map<String, StationPinyinAlias> parseStationPinyinAliases(String script) {
  final result = <String, StationPinyinAlias>{};
  for (final entry in script.split('@').skip(1)) {
    final fields = entry.split('|');
    if (fields.length < 5) continue;
    final station = _stripStationSuffix(fields[1].trim());
    final fullPinyin = _normalizePinyin(fields[3]);
    final initials = _normalizePinyin(fields[4]);
    if (station.isNotEmpty && fullPinyin.isNotEmpty) {
      result[station] = StationPinyinAlias(
        fullPinyin: fullPinyin,
        initials: initials,
      );
    }
  }
  return result;
}

/// 搜索输入归一化：忽略大小写与空白。
String normalizeStationSearchText(String value) =>
    value.replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// 车站搜索是否命中：站名包含、拼音全拼前缀或拼音首字母缩写前缀。
bool matchesStationQuery(
  String station,
  String query,
  Map<String, StationPinyinAlias> aliases,
) {
  final normalizedQuery = normalizeStationSearchText(query);
  if (normalizedQuery.isEmpty) return true;
  if (normalizeStationSearchText(station).contains(normalizedQuery)) {
    return true;
  }
  final alias = aliases[_stripStationSuffix(station.trim())];
  if (alias == null) return false;
  return alias.fullPinyin.startsWith(normalizedQuery) ||
      alias.initials.startsWith(normalizedQuery);
}

String _stripStationSuffix(String value) =>
    value.endsWith('站') ? value.substring(0, value.length - 1) : value;

String _normalizePinyin(String value) {
  final buffer = StringBuffer();
  for (final rune in value.toLowerCase().runes) {
    if ((rune >= 0x61 && rune <= 0x7a) || (rune >= 0x30 && rune <= 0x39)) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}
