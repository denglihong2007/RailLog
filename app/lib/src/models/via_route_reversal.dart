import 'via_route_segment.dart';

/// 第 [current] 段的发站是否从上一段 [previous] 的终到站原路折返（换向）。
///
/// 折返不一定退回到上一段的起点，所以不能只看「首尾同名」：判据是折返后的第一站
/// 此前已经走过。给了站序（[previousStations]、[currentStations] 是两条线路逐站的
/// 站名，按行车方向排好）时按站序确认：折返后的第一站就是上一段来时的前一站。
///
/// 查不到站序（线路库里没有这些站、手动线路或读库失败）时只认「原路退回上一段的
/// 起点」——A→B 之后紧接 B→A。不能退回到「线路名相同 + 首尾相接」：那只是「同一
/// 条线被拆成了多段」，按相邻站逐段记录的行程（米轨、早期录入的数据都是这样，
/// 一条线能拆出十几段）会让每一站都被当成折返站。真正折返但只退回中途的走法，
/// 等站序读出来后按站序确认。
bool isReversalDeparture({
  required ViaRouteSegment previous,
  required ViaRouteSegment current,
  List<String>? previousStations,
  List<String>? currentStations,
}) {
  if (!_sameStation(previous.toStation, current.fromStation)) return false;
  if (previousStations != null &&
      previousStations.length >= 2 &&
      currentStations != null &&
      currentStations.length >= 2) {
    return _sameStation(
      previousStations[previousStations.length - 2],
      currentStations[1],
    );
  }
  return previous.routeName.trim() == current.routeName.trim() &&
      current.routeName.trim().isNotEmpty &&
      _sameStation(previous.fromStation, current.toStation);
}

bool _sameStation(String first, String second) {
  final normalizedFirst = first.trim();
  final normalizedSecond = second.trim();
  if (normalizedFirst == normalizedSecond) return true;
  return normalizedFirst.replaceFirst(RegExp(r'站$'), '') ==
      normalizedSecond.replaceFirst(RegExp(r'站$'), '');
}
