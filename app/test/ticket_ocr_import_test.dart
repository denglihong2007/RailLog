import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/services/aliyun_train_ticket_ocr_service.dart';
import 'package:raillog/src/services/baidu_train_ticket_ocr_service.dart';
import 'package:raillog/src/services/ticket_ocr_import_service.dart';
import 'package:raillog/src/services/train_ticket_ocr_models.dart';
import 'package:raillog/src/services/train_ticket_ocr_service.dart';

void main() {
  final config = TrainTicketOcrConfig(
    provider: TrainTicketOcrProvider.baidu,
    baidu: const BaiduOcrCredentials(apiKey: 'key', secretKey: 'secret'),
    aliyun: const AliyunOcrCredentials(accessKeyId: '', accessKeySecret: ''),
  );

  test('识别结果装入车票模型并保留票面字段', () {
    final order = TicketOcrImportService.orderFromOcr(
      TrainTicketOcrResult(
        trainNumber: 'G1次',
        fromStation: '北京南',
        toStation: '上海虹桥',
        departureTime: DateTime(2026, 5, 1, 8),
        seatType: '二等座',
        seatNumber: '5车3C',
        price: 70,
      ),
      index: 0,
    );

    expect(order.trainCode, 'G1');
    expect(order.fromStation, '北京南');
    expect(order.toStation, '上海虹桥');
    expect(order.startTime, DateTime(2026, 5, 1, 8));
    expect(order.seatDisplay, '二等座 5车3C');
    expect(order.price, 70);
    expect(order.statusText, '');
    expect(order.canImport, isTrue);
  });

  test('同一车次的不同图片不会被去重键合并', () {
    final ticket = TrainTicketOcrResult(
      trainNumber: 'G1',
      fromStation: '北京南',
      toStation: '上海虹桥',
      departureTime: DateTime(2026, 5, 1, 8),
      seatType: '二等座',
      seatNumber: null,
      price: null,
    );

    final first = TicketOcrImportService.orderFromOcr(ticket, index: 0);
    final second = TicketOcrImportService.orderFromOcr(ticket, index: 1);

    expect(first.dedupKey, isNot(second.dedupKey));
  });

  test('单张识别失败不影响其他图片', () async {
    final service = TicketOcrImportService(ocrService: _FakeOcrService());
    final progress = <String>[];

    final batch = await service.importImages(
      [
        TicketImageFile(name: 'ok.jpg', bytes: Uint8List.fromList([1])),
        TicketImageFile(name: 'bad.jpg', bytes: Uint8List.fromList([0])),
      ],
      config,
      onProgress: (current, total) => progress.add('$current/$total'),
    );

    expect(batch.imageCount, 2);
    expect(batch.orders, hasLength(1));
    expect(batch.orders.single.trainCode, 'G1');
    expect(batch.failures, ['bad.jpg：未识别到火车票信息']);
    expect(progress, ['1/2', '2/2']);
  });
}

class _FakeOcrService extends TrainTicketOcrService {
  @override
  Future<TrainTicketOcrResult> recognize(
    Uint8List imageBytes,
    TrainTicketOcrConfig config,
  ) async {
    if (imageBytes.first == 0) {
      throw const TrainTicketOcrException('未识别到火车票信息');
    }
    return TrainTicketOcrResult(
      trainNumber: 'G1',
      fromStation: '北京南',
      toStation: '上海虹桥',
      departureTime: DateTime(2026, 5, 1, 8),
      seatType: '二等座',
      seatNumber: '5车3C',
      price: 70,
    );
  }
}
