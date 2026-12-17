import 'dart:convert';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/railway_bureau.dart';
import 'package:raillog/src/models/seat_selection.dart';
import 'package:raillog/src/models/train_model_parser.dart';
import 'package:raillog/src/models/via_route_segment.dart';
import 'package:raillog/src/services/trip_excel_export_service.dart';
import 'package:raillog/src/services/trip_excel_import_prompt_service.dart';
import 'package:raillog/src/services/trip_excel_import_service.dart';
import 'package:raillog/src/widgets/trip_details/trip_form_common.dart';

void main() {
  group('TripExcelImportPromptService', () {
    final prompt = TripExcelImportPromptService.build();

    test('mentions every supported column by its exact name', () {
      for (final header in TripExcelImportService.supportedHeaders) {
        expect(prompt, contains(header), reason: '提示词缺少列名：$header');
      }
    });

    test('calls out every required column', () {
      for (final header in TripExcelImportService.requiredHeaders) {
        expect(prompt, contains(header), reason: '提示词缺少必填列：$header');
      }
    });

    test('states the workbook rules the importer enforces', () {
      expect(prompt, contains('.xlsx'));
      expect(prompt, contains('行程'));
      expect(prompt, contains('yyyy-MM-dd HH:mm:ss'));
      expect(prompt, contains('正整数'));
      expect(prompt, contains('铁路行程'));
      expect(prompt, contains('非铁路行程'));
      expect(prompt, contains('JSON'));
    });

    test('lists every seat type from the app dropdown', () {
      for (final type in SeatOptions.types) {
        expect(prompt, contains(type), reason: '提示词缺少席别选项：$type');
      }
    });

    test('lists every company from the app dropdown', () {
      final segments = railwayBureauSegments.values.expand((value) => value);
      for (final segment in segments) {
        expect(prompt, contains(segment), reason: '提示词缺少承运单位选项：$segment');
      }
    });

    test('seat number examples parse back into the app seat editor', () {
      for (final sample in const [
        '8车12F号',
        '8车12号下铺',
        '8车无座',
        '8车不对号入座',
        '加8车12号',
      ]) {
        expect(prompt, contains(sample), reason: '提示词缺少座位号示例：$sample');
        final seat = parseTripSeat('二等座', sample);
        expect(seat.seatMode, isNot('其它'), reason: sample);
        expect(seat.customSeatNumber, isEmpty, reason: sample);
      }
    });

    test('rolling stock examples parse into the app train model parser', () {
      const cases = {
        'CR400AF-2035': (TrainCategory.emu, 'CR400AF', '2035'),
        'CRH380B 5623': (TrainCategory.emu, 'CRH380B', '5623'),
        'YW25G 678901': (TrainCategory.coach, '25G', '678901'),
        'HXD3D 0001': (TrainCategory.locomotive, 'HXD3D', '0001'),
      };
      for (final entry in cases.entries) {
        expect(prompt, contains(entry.key), reason: '提示词缺少车型示例：${entry.key}');
        final parsed = TrainModelParser.parse(entry.key).single;
        expect(parsed.category, entry.value.$1, reason: entry.key);
        expect(parsed.model, entry.value.$2, reason: entry.key);
        expect(parsed.numbers.single, entry.value.$3, reason: entry.key);
      }
    });

    test('the example via-route JSON decodes like an export file', () {
      final match = RegExp(
        r'\[\{"routeName".*?\}\]',
        dotAll: true,
      ).firstMatch(prompt);
      expect(match, isNotNull, reason: '提示词里应有一份经由线路示例');

      final decoded = jsonDecode(match!.group(0)!) as List<dynamic>;
      final segments = decoded
          .map((item) => ViaRouteSegment.fromJson(item as Map<String, dynamic>))
          .toList();

      expect(segments, hasLength(1));
      expect(segments.single.routeName, '京沪高速铁路');
      expect(segments.single.fromStation, '北京南');
      expect(segments.single.toStation, '上海虹桥');
      expect(segments.single.mileageKm, 1318);
      expect(
        validateViaRouteSegments(
          segments,
          startStation: segments.single.fromStation,
          endStation: segments.single.toStation,
        ),
        isNull,
      );
    });

    test(
      'a workbook built exactly as the prompt describes imports cleanly',
      () {
        final exampleJson = RegExp(
          r'\[\{"routeName".*?\}\]',
          dotAll: true,
        ).firstMatch(prompt)!.group(0)!;
        final values = <String, CellValue>{
          '本地记录号': IntCellValue(88),
          '行程编号': TextCellValue('#1'),
          '行程类型': TextCellValue('铁路行程'),
          '车次/班次': TextCellValue('G1'),
          '出发站': TextCellValue('北京南'),
          '到达站': TextCellValue('上海虹桥'),
          '录入时间': TextCellValue('2026-08-01 21:00:00'),
          '出发时间': TextCellValue('2026-08-02 07:00:00'),
          '到达时间': TextCellValue('2026-08-02 11:36:00'),
          '车型': TextCellValue('CR400AF-2035'),
          '承运单位': TextCellValue('上局上海段'),
          '里程(km)': DoubleCellValue(1318),
          '乘坐时长': TextCellValue('4时36分'),
          '席别': TextCellValue('二等座'),
          '座位号': TextCellValue('8车12F号'),
          '票价(元)': DoubleCellValue(662),
          '经由线路(JSON)': TextCellValue(exampleJson),
          '备注': TextCellValue('示例'),
          '分组': TextCellValue('京沪往返'),
          // 轨记导出的文件才有这一列；AI 整理的表格留空即可，导入时按新增处理。
          '客户端 ID': TextCellValue(''),
        };

        final workbook = Excel.createExcel();
        final sheet = workbook['行程'];
        sheet.appendRow(
          TripExcelExportService.headers.map(TextCellValue.new).toList(),
        );
        sheet.appendRow([
          for (final header in TripExcelExportService.headers) values[header]!,
        ]);

        final trips = TripExcelImportService.parseWorkbook(
          Uint8List.fromList(workbook.save()!),
        );

        final trip = trips.single;
        expect(trip.id, 88);
        expect(trip.isRailTrip, isTrue);
        expect(trip.trainNumber, 'G1');
        expect(trip.fromStation, '北京南');
        expect(trip.toStation, '上海虹桥');
        expect(trip.createdAt, DateTime(2026, 8, 1, 21));
        expect(trip.departureTime, DateTime(2026, 8, 2, 7));
        expect(trip.arrivalTime, DateTime(2026, 8, 2, 11, 36));
        expect(trip.rollingStock, 'CR400AF-2035');
        expect(trip.companyName, '上局上海段');
        expect(trip.mileageKm, 1318);
        expect(trip.seatType, '二等座');
        expect(trip.seatNumber, '8车12F号');
        expect(trip.price, 662);
        expect(trip.viaRouteSegments.single.routeName, '京沪高速铁路');
        expect(trip.notes, '示例');
        expect(trip.groupName, '京沪往返');
        // 示例值本身要落在 App 的内置选项里，AI 照抄才不会出界。
        expect(SeatOptions.types, contains(trip.seatType));
        expect(railwayBureauForCompany(trip.companyName), '上海局');
        expect(parseTripSeat(trip.seatType, trip.seatNumber).seatMode, '席位');
      },
    );
  });
}
