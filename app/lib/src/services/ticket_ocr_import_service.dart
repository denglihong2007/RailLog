import 'dart:typed_data';

import 'package:raillog/src/models/ticket_12306_order.dart';
import 'package:raillog/src/services/train_ticket_ocr_models.dart';
import 'package:raillog/src/services/train_ticket_ocr_service.dart';

/// 一张待识别的车票图片。
class TicketImageFile {
  const TicketImageFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// 一次多图识别的结果。失败的图片只记录原因，不影响其他图片。
class TicketOcrImportBatch {
  const TicketOcrImportBatch({
    required this.orders,
    required this.imageCount,
    required this.failures,
  });

  final List<Ticket12306Order> orders;
  final int imageCount;
  final List<String> failures;
}

class TicketOcrImportService {
  TicketOcrImportService({TrainTicketOcrService? ocrService})
    : _ocr = ocrService ?? TrainTicketOcrService();

  final TrainTicketOcrService _ocr;

  /// 逐张识别，避免一次并发过多请求；结果按乘车时间倒序，与邮件导入一致。
  Future<TicketOcrImportBatch> importImages(
    List<TicketImageFile> images,
    TrainTicketOcrConfig config, {
    void Function(int current, int total)? onProgress,
  }) async {
    final orders = <Ticket12306Order>[];
    final failures = <String>[];
    for (var index = 0; index < images.length; index++) {
      final image = images[index];
      onProgress?.call(index + 1, images.length);
      final label = image.name.isEmpty ? '第 ${index + 1} 张图片' : image.name;
      try {
        final ticket = await _ocr.recognize(image.bytes, config);
        orders.add(orderFromOcr(ticket, index: index));
      } on TrainTicketOcrException catch (error) {
        failures.add('$label：${error.message}');
      } catch (error) {
        failures.add('$label：$error');
      }
    }
    orders.sort((a, b) => b.startTime.compareTo(a.startTime));
    return TicketOcrImportBatch(
      orders: orders,
      imageCount: images.length,
      failures: failures,
    );
  }

  /// 把识别结果装进导入框架共用的车票模型；识别不出的字段留空。
  static Ticket12306Order orderFromOcr(
    TrainTicketOcrResult ticket, {
    required int index,
  }) {
    final trainCode = ticket.trainNumber.replaceFirst(RegExp(r'\s*次$'), '');
    final startTime = ticket.departureTime;
    return Ticket12306Order(
      id: 'ocr-$index',
      sequenceNo: '',
      startTime: startTime,
      arriveTime: null,
      trainCode: trainCode,
      fromStation: ticket.fromStation,
      toStation: ticket.toStation,
      distance: 0,
      passengerName: '',
      seatType: ticket.seatType ?? '',
      coachName: '',
      seatName: ticket.seatNumber ?? '',
      price: ticket.price ?? 0,
      // 车票识别本身不是车票状态；留空避免写入备注或在卡片上显示多余标签。
      statusText: '',
      dedupKeyOverride:
          'ocr|$index|$trainCode|${startTime.toIso8601String()}|'
          '${ticket.fromStation}|${ticket.toStation}',
    );
  }
}
