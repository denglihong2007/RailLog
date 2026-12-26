import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/partner_advertisement.dart';

void main() {
  test('公告解析跳转链接，空白或缺失时视为无链接', () {
    final config = PartnerAdvertisementConfig.fromJson({
      'hiddenWeight': 5,
      'advertisements': [
        {'partnerId': 'railgo', 'text': '合作应用', 'weight': 10},
      ],
      'announcements': [
        {
          'text': '查看新版更新日志',
          'weight': 10,
          'url': ' https://www.raillog.top/ ',
        },
        {'text': '纯文本公告', 'weight': 5, 'url': '   '},
        {'text': '旧接口公告', 'weight': 5},
      ],
    });

    expect(config.announcements[0].url, 'https://www.raillog.top/');
    expect(config.announcements[1].url, isNull);
    expect(config.announcements[2].url, isNull);
  });
}
