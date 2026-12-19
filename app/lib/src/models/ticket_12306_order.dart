class Ticket12306Order {
  const Ticket12306Order({
    required this.id,
    required this.sequenceNo,
    required this.startTime,
    required this.arriveTime,
    required this.trainCode,
    required this.fromStation,
    required this.toStation,
    required this.distance,
    required this.passengerName,
    required this.seatType,
    required this.coachName,
    required this.seatName,
    required this.price,
    required this.statusText,
    this.dedupKeyOverride,
  });

  final String id;
  final String sequenceNo;
  final DateTime startTime;
  final DateTime? arriveTime;
  final String trainCode;
  final String fromStation;
  final String toStation;
  final double distance;
  final String passengerName;
  final String seatType;
  final String coachName;
  final String seatName;
  final double price;
  final String statusText;

  /// 来源本身提供唯一键时使用它；车票识别没有旅客姓名等字段，需要按图片区分。
  final String? dedupKeyOverride;

  /// 跨来源（订单 / 电子发票）识别同一张车票的稳定键。
  String get dedupKey =>
      dedupKeyOverride ??
      [
        trainCode,
        fromStation,
        toStation,
        startTime.toIso8601String(),
        passengerName,
        coachName,
        seatName,
      ].join('|');

  String get seatDisplay {
    final number = [if (coachName.isNotEmpty) '$coachName车', seatName].join();
    return [seatType, number].where((part) => part.isNotEmpty).join(' ');
  }

  String? get seatNumber {
    final importedSeatName = coachName == '99' ? '不对号入座' : seatName;
    final value = [
      if (coachName.isNotEmpty) '$coachName车',
      importedSeatName,
    ].join();
    return value.isEmpty ? null : value;
  }

  /// 退票、改签、变更到站后的原票都不能再作为乘车行程。
  ///
  /// 这里认「已改签」而不是「改签」：邮件主题里的「改签」指的是改签后的
  /// 新车票，那几张票是要导入的；12306 订单接口返回的「已改签」才是被
  /// 改签作废的原票。
  bool get canImport => !const [
    '退票',
    '已改签',
    '变更到站',
    // 红字发票是退票/冲红凭证，不是乘车行程。
    '红字',
  ].any((keyword) => statusText.contains(keyword));
}
