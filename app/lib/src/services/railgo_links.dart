import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:raillog/src/services/train_service.dart';
import 'package:url_launcher/url_launcher.dart';

/// 打开 RailGo 的车站页：优先原生 scheme，失败时退回网页。
Future<void> openRailGoStation(BuildContext context, String name) async {
  final codes = await TrainService.initializeStationCodes();
  if (!context.mounted) return;
  final code = codes[name.trim()];
  if (code == null || code.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('未找到$name的车站代码')));
    return;
  }
  final encoded = Uri.encodeQueryComponent(code);
  await _openRailGoLinks(
    context,
    appUri: Uri.parse('railgo://pages/station/result?keyword=$encoded'),
    webUri: Uri.parse('https://railgo.dev/station/result?telecode=$encoded'),
  );
}

/// 车次页网页地址，带查询日期（yyyyMMdd）。
Uri railGoTrainWebUri(String name, DateTime date) {
  final encoded = Uri.encodeQueryComponent(name.trim());
  return Uri.parse(
    'https://railgo.dev/#/train/result?keyword=$encoded'
    '&date=${_railGoDateKey(date)}',
  );
}

String _railGoDateKey(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year$month$day';
}

/// 打开 RailGo 的车次页：优先原生 scheme，失败时退回网页。
Future<void> openRailGoTrain(
  BuildContext context,
  String name, {
  DateTime? date,
}) async {
  final encoded = Uri.encodeQueryComponent(name.trim());
  await _openRailGoLinks(
    context,
    appUri: Uri.parse('railgo://pages/train/trainResult?keyword=$encoded'),
    webUri: railGoTrainWebUri(name, date ?? DateTime.now()),
  );
}

Future<void> _openRailGoLinks(
  BuildContext context, {
  required Uri appUri,
  required Uri webUri,
}) async {
  var opened = false;
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      opened = await launchUrl(appUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened) {
    try {
      opened = await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('无法打开 RailGo 链接')));
  }
}
