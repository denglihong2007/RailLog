import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 打开 RailLog 淘宝店铺：优先唤起淘宝 App，失败后回退到网页版。
Future<void> openTaobaoShop(BuildContext context) async {
  final webUri = Uri.parse('https://m.tb.cn/h.8XSxU6t54xTo7tM');
  final appUri = Uri.parse(
    'taobao://shop.m.taobao.com/shop/shop_index.htm?shop_id=587947567',
  );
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
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('无法打开购买链接')));
  }
}
