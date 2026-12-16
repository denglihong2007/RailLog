@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/models/station_search.dart';
import 'package:raillog/src/services/train_service.dart';

/// 直接读盘，不走 rootBundle：widget 测试里 rootBundle 会静默挂死。
/// `flutter test` 的工作目录是包根，assets 路径与应用内一致。
void main() {
  Future<String> loadBundledScript() =>
      File('assets/db/station_name.js').readAsString();

  test('内置字典是 12306 的原始脚本格式，没有被改动或截断', () async {
    final script = await loadBundledScript();

    expect(script, startsWith("var station_names ='"));
    expect(script.trimRight(), endsWith("';"));
  });

  test('内置字典能解析出电报码和所属城市', () async {
    final script = await loadBundledScript();
    final codes = TrainService.parseStationCodes(script);
    final cities = TrainService.parseStationCities(script);

    // 线上约 3400 条，明显更少说明副本坏了。
    expect(codes.length, greaterThan(3000));
    expect(cities.length, greaterThan(3000));
    expect(codes['北京南'], 'VNP');
    expect(cities['北京南'], '北京');
    expect(cities['香港西九龙'], '香港');
  });

  test('内置字典能按全拼与首字母缩写搜索车站', () async {
    final script = await loadBundledScript();
    final aliases = parseStationPinyinAliases(script);

    expect(aliases.length, greaterThan(3000));
    expect(aliases['资阳西']?.fullPinyin, 'ziyangxi');
    expect(aliases['资阳西']?.initials, 'zyx');
    expect(matchesStationQuery('资阳西', 'ziyangxi', aliases), isTrue);
    expect(matchesStationQuery('资阳西', ' ZYX ', aliases), isTrue);
    expect(matchesStationQuery('资阳西', 'ziyang', aliases), isTrue);
    expect(matchesStationQuery('资阳西', '资阳', aliases), isTrue);
    expect(matchesStationQuery('资阳西站', 'zyx', aliases), isTrue);
    expect(matchesStationQuery('资阳西', 'bjx', aliases), isFalse);

    // 拼音必须从首字母开始严格匹配，中间片段不能命中。
    expect(matchesStationQuery('资阳西', 'yangxi', aliases), isFalse);
    expect(matchesStationQuery('资阳西', 'yx', aliases), isFalse);
    expect(matchesStationQuery('北京大兴', 'jingdaxing', aliases), isFalse);

    // 北京大兴的 @ 索引与北京西相同，但缩写是 bjdx，不能拿 @ 字段来匹配。
    expect(aliases['北京大兴']?.initials, 'bjdx');
    expect(matchesStationQuery('北京大兴', 'bjx', aliases), isFalse);
    expect(matchesStationQuery('北京大兴', 'bjdx', aliases), isTrue);
  });
}
