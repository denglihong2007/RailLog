import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/pages/import_ticket_ocr_page.dart';
import 'package:raillog/src/services/ticket_ocr_import_service.dart';
import 'package:raillog/src/services/train_ticket_ocr_models.dart';
import 'package:raillog/src/services/train_ticket_ocr_service.dart';
import 'package:raillog/src/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'ticket_ocr_provider': 'baidu',
      'baidu_ocr_api_key': 'api-key',
      'baidu_ocr_secret_key': 'secret-key',
    });
  });

  Future<void> pumpNarrow(WidgetTester tester, Widget page) async {
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.build(
          ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
        ),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('一次选择多张图片，识别后进入统一车票勾选列表', (tester) async {
    final batch = TicketOcrImportBatch(
      orders: [
        TicketOcrImportService.orderFromOcr(
          _ticket(
            trainNumber: 'G1',
            fromStation: '北京南',
            toStation: '上海虹桥',
            departureTime: DateTime(2026, 5, 1, 8),
            seatNumber: '5车3C',
          ),
          index: 0,
        ),
        TicketOcrImportService.orderFromOcr(
          _ticket(
            trainNumber: 'C232',
            fromStation: '安康站',
            toStation: '西安站',
            departureTime: DateTime(2026, 5, 2, 7, 36),
            seatNumber: '2车1A',
          ),
          index: 1,
        ),
      ],
      imageCount: 2,
      failures: const [],
    );

    await pumpNarrow(
      tester,
      ImportTicketOcrPage(
        importer: _FakeTicketOcrImportService(batch),
        pickImages: () async => [
          TicketImageFile(name: 'a.jpg', bytes: Uint8List.fromList([1])),
          TicketImageFile(name: 'b.jpg', bytes: Uint8List.fromList([2])),
        ],
        existingOrderLookup: (_) async => const {},
      ),
    );

    expect(find.text('车票识别'), findsWidgets);
    expect(find.text('选择待导入车票'), findsOneWidget);
    expect(find.text('选择图片'), findsOneWidget);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('暂无可导入车票'), findsOneWidget);

    await tester.tap(find.text('选择图片'));
    await tester.pumpAndSettle();

    expect(find.text('已识别 2 张图片，可导入 2 条行程'), findsOneWidget);
    expect(find.text('G1'), findsOneWidget);
    expect(find.text('北京南 → 上海虹桥'), findsOneWidget);
    expect(find.text('二等座 5车3C'), findsOneWidget);
    expect(find.text('¥70'), findsNWidgets(2));
    expect(find.text('C232'), findsOneWidget);
    expect(find.text('安康站 → 西安站'), findsOneWidget);

    await tester.tap(find.text('G1'));
    await tester.pumpAndSettle();
    expect(find.text('已选择 1 / 2'), findsOneWidget);
    expect(find.text('开始确认'), findsOneWidget);
    expect(find.text('共 1 条待确认'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无法识别的图片单独计数并可在弹窗查看原因', (tester) async {
    final order = TicketOcrImportService.orderFromOcr(
      _ticket(
        trainNumber: 'G1',
        fromStation: '北京南',
        toStation: '上海虹桥',
        departureTime: DateTime(2026, 5, 1, 8),
        seatNumber: '5车3C',
      ),
      index: 0,
    );
    final batch = TicketOcrImportBatch(
      orders: [order],
      imageCount: 2,
      failures: const ['bad.jpg：未识别到火车票信息'],
    );

    await pumpNarrow(
      tester,
      ImportTicketOcrPage(
        importer: _FakeTicketOcrImportService(batch),
        pickImages: () async => [
          TicketImageFile(name: 'ok.jpg', bytes: Uint8List.fromList([1])),
          TicketImageFile(name: 'bad.jpg', bytes: Uint8List.fromList([2])),
        ],
        // 唯一一条已有行程时不自动跳转确认页，留在列表里验证提示。
        existingOrderLookup: (_) async => {order.dedupKey},
      ),
    );

    await tester.tap(find.text('选择图片'));
    await tester.pumpAndSettle();

    expect(find.text('已识别 2 张图片，可导入 1 条行程；1 张图片无法识别'), findsOneWidget);
    expect(find.text('已有行程'), findsOneWidget);
    expect(find.text('查看 1 张无法识别的图片'), findsOneWidget);

    await tester.tap(find.text('查看 1 张无法识别的图片'));
    await tester.pumpAndSettle();
    expect(find.text('无法识别的图片'), findsOneWidget);
    expect(find.text('bad.jpg：未识别到火车票信息'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未配置识别服务时引导去设置', (tester) async {
    SharedPreferences.setMockInitialValues({});

    await pumpNarrow(tester, const ImportTicketOcrPage());

    expect(find.text('尚未配置车票识别服务'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(find.text('选择图片'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

TrainTicketOcrResult _ticket({
  required String trainNumber,
  required String fromStation,
  required String toStation,
  required DateTime departureTime,
  required String seatNumber,
}) {
  return TrainTicketOcrResult(
    trainNumber: trainNumber,
    fromStation: fromStation,
    toStation: toStation,
    departureTime: departureTime,
    seatType: '二等座',
    seatNumber: seatNumber,
    price: 70,
  );
}

class _FakeTicketOcrImportService extends TicketOcrImportService {
  _FakeTicketOcrImportService(this.batch);

  final TicketOcrImportBatch batch;

  @override
  Future<TicketOcrImportBatch> importImages(
    List<TicketImageFile> images,
    TrainTicketOcrConfig config, {
    void Function(int current, int total)? onProgress,
  }) async {
    for (var index = 0; index < images.length; index++) {
      onProgress?.call(index + 1, images.length);
    }
    return batch;
  }
}
