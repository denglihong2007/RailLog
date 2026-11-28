import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/trip_excel_import_prompt_service.dart';
import 'package:raillog/src/widgets/excel_import_action.dart';

void main() {
  testWidgets('copies the AI prompt and confirms it in place', (tester) async {
    final clipboard = <String, Object?>{};
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.addAll((call.arguments as Map).cast<String, Object?>());
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: ExcelImportGuide())),
      ),
    );

    expect(find.text('复制 AI 提示词'), findsOneWidget);
    await tester.tap(find.text('复制 AI 提示词'));
    await tester.pump();

    expect(clipboard['text'], TripExcelImportPromptService.build());
    expect(find.text('已复制，粘贴给 AI 助手'), findsOneWidget);
  });
}
