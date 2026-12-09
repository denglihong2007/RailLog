/// 时刻表来源：在线查询，或本地历史数据库。
///
/// 历史数据库按「快照日期」版本化（见 [resolveTimetableVersion]），版本由行程日期自动推导，
/// 所以这里只区分在线/历史，不再逐个列出年份。
enum TimetableSource {
  online('在线'),
  historical('历史数据库');

  const TimetableSource(this.label);

  final String label;

  bool get isOnline => this == TimetableSource.online;
}

/// 在线车次查询还能覆盖的最近天数。
///
/// 12306 的车次检索接口允许查今天往前两天，窗口内（含今天往前 2 天）用在线数据
/// 才不会被悄悄换成今天的车次；更早的行程只能用历史快照。
const int onlineQueryLookbackDays = 2;

/// 按出行日期挑选数据源：在线查询窗口内用在线，更早的日期用历史库。
///
/// 边界按查询方式区分：
/// - 车次查询：[onlineQueryLookbackDays] 天（12306 车次检索允许今天往前两天）；
/// - 站站查询（[stationQuery]）：今天（12306 余票接口只从今天起）。
///
/// 日期是输入、数据库是结果：任何时候都只推导数据源，不改用户选的出行日期。
///
/// 「今天」按中国时区算，与 TrainService.trainQueryDates 对查询日期的处理保持一致。
TimetableSource defaultTimetableSource(
  DateTime travelDate, {
  DateTime? now,
  bool stationQuery = false,
}) {
  final chinaNow = (now ?? DateTime.now()).toUtc().add(
    const Duration(hours: 8),
  );
  final today = DateTime(chinaNow.year, chinaNow.month, chinaNow.day);
  final earliestOnline = stationQuery
      ? today
      : today.subtract(const Duration(days: onlineQueryLookbackDays));
  final date = DateTime(travelDate.year, travelDate.month, travelDate.day);
  return date.isBefore(earliestOnline)
      ? TimetableSource.historical
      : TimetableSource.online;
}
