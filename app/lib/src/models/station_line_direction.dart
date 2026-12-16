class StationLineDirection {
  const StationLineDirection({
    required this.routeName,
    required this.directionLabel,
    required this.towardEnd,
    required this.key,
  });

  final String routeName;

  /// 本方向的终点站名，例如「上海虹桥」「昆明南」。
  final String directionLabel;

  /// true 表示沿线路站序向末站（directionLabel）方向，false 表示向首站方向。
  final bool towardEnd;

  final String key;

  String get label => '$routeName $directionLabel方向';
}

String stationLineDirectionKey(String routeName, bool towardEnd) =>
    '$routeName|${towardEnd ? 'end' : 'start'}';
