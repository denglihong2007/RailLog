import 'train_schedule_stop.dart';

/// 车次串拆成号对：大写、去掉「次」和空白，再按「/」分开。
///
/// 车次可能记成号对（`D111/D114`），12306 与邮件通常只记其中一个号，
/// 调用方需要按集合比较，不要拼成字符串直接比。
Set<String> normalizeTrainCodes(String value) {
  return value
      .toUpperCase()
      .replaceAll('次', '')
      .split('/')
      .map((code) => code.replaceAll(RegExp(r'\s+'), '').trim())
      .where((code) => code.isNotEmpty)
      .toSet();
}

/// 重复行程的分组键：同一趟车（车次号对排序后一致）、同一天、同一区间。
///
/// 判重只看车次、出发日期和上下车站（去掉结尾「站」），票价与里程不参与。
/// 车次或站名缺失时返回 `null`：没法确认是不是同一趟车，宁可漏判也不误判。
///
/// 导入去重与「清理重复行程」共用这一口径，改这里要同时看过两边。
String? tripDuplicateKey({
  required String trainNumber,
  required String fromStation,
  required String toStation,
  required DateTime departureTime,
}) {
  final codes = normalizeTrainCodes(trainNumber).toList()..sort();
  final from = normalizeStationName(fromStation);
  final to = normalizeStationName(toStation);
  if (codes.isEmpty || from.isEmpty || to.isEmpty) return null;
  final date =
      '${departureTime.year}-${departureTime.month}-${departureTime.day}';
  return '${codes.join('/')}|$date|$from|$to';
}
