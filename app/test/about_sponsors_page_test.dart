import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:raillog/src/pages/about_page.dart';
import 'package:raillog/src/pages/home_page.dart';
import 'package:raillog/src/services/api_client.dart';
import 'package:raillog/src/theme/app_theme.dart';

const _contributorJson = [
  {
    'id': '1',
    'name': '星星不闪包退包换',
    'amount': 125.94,
    'since': '2026-08-17',
    'userId': '6bde47272cca430a838e58f789aeb471',
    'avatarUrl': null,
  },
  {
    'id': '2',
    'name': '枫糖',
    'amount': 89.32,
    'since': '2026-07-31',
    'userId': '4955d259-5799-4771-af39-83011a36223d',
    'avatarUrl': null,
  },
  {
    'id': '3',
    'name': '晨晨酱',
    'amount': 66.99,
    'since': '2026-10-03',
    'userId': 'a0074e0204114d9e90b79c2e3aaeb73e',
    'avatarUrl': null,
  },
  {'id': '4', 'name': '冰镇杨梅汁儿', 'amount': 50, 'since': null, 'avatarUrl': null},
  {
    'id': '5',
    'name': '爱发电用户_9a6ec',
    'amount': 39.96,
    'since': '2026-08-07',
    'avatarUrl': null,
  },
  {
    'id': '6',
    'name': '爱发电用户_en6h',
    'amount': 19.98,
    'since': '2025-08-30',
    'avatarUrl': null,
  },
  {
    'id': '7',
    'name': '车迷小黄',
    'amount': 9.99,
    'since': '2025-03-14',
    'avatarUrl': null,
  },
  {
    'id': '8',
    'name': '依神Sh1on',
    'amount': 9.99,
    'since': '2026-07-30',
    'userId': '1d3f416b4eac4945897454de5be38b56',
    'avatarUrl': null,
  },
  {
    'id': '9',
    'name': '武汉东站客运值班员',
    'amount': 9.99,
    'since': '2026-08-06',
    'avatarUrl': null,
  },
  {
    'id': '10',
    'name': '爱发电用户_VPwv',
    'amount': 9.99,
    'since': '2026-08-10',
    'avatarUrl': null,
  },
  {
    'id': '11',
    'name': '爱发电用户_9ec4e',
    'amount': 9.99,
    'since': '2026-10-09',
    'avatarUrl': null,
  },
  {
    'id': '12',
    'name': 'Eson',
    'amount': 9.99,
    'since': '2026-12-05',
    'userId': '0e38252eb82040dc9335a9ce9d6ca762',
    'avatarUrl': null,
  },
  {
    'id': '13',
    'name': '爱发电用户_vtDT',
    'amount': 9.99,
    'since': null,
    'avatarUrl': null,
  },
];

class _ContributorsAdapter implements HttpClientAdapter {
  _ContributorsAdapter(this.body);

  final String body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    body,
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}

Future<void> _pumpAbout(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.build(
        ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      home: const AboutPage(),
      onGenerateRoute: (settings) {
        const prefix = '/users/';
        final name = settings.name;
        if (name == null || !name.startsWith(prefix)) return null;
        final userId = Uri.decodeComponent(name.substring(prefix.length));
        return MaterialPageRoute<void>(
          builder: (_) => PublicUserPage(userId: userId),
          settings: settings,
        );
      },
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'RailLog',
      packageName: 'com.deliho.raillog',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    ApiClient.instance.dio.httpClientAdapter = _ContributorsAdapter(
      jsonEncode(_contributorJson),
    );
  });

  testWidgets('资金赞助者按累计金额排行', (tester) async {
    await _pumpAbout(tester);

    await tester.scrollUntilVisible(
      find.text('资金赞助者'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('资金赞助者'));
    await tester.pumpAndSettle();

    expect(find.text('星星不闪包退包换'), findsOneWidget);
    expect(find.text('¥125.94'), findsOneWidget);
    expect(find.text('枫糖'), findsOneWidget);
    expect(find.text('¥89.32'), findsOneWidget);
    expect(find.text('冰镇杨梅汁儿'), findsOneWidget);
    expect(find.text('¥50.00'), findsOneWidget);
    expect(find.text('爱发电用户_en6h'), findsOneWidget);
    expect(find.text('车迷小黄'), findsOneWidget);
    expect(find.text('武汉东站客运值班员'), findsOneWidget);
    expect(find.text('Eson'), findsOneWidget);
    expect(find.text('爱发电用户_vtDT'), findsOneWidget);
    expect(find.text('¥9.99'), findsNWidgets(7));
    expect(find.text('自 2026-12-05 起支持'), findsOneWidget);
    expect(find.text('2 笔'), findsNothing);
    expect(find.text('其他支持者'), findsNothing);

    // 七位 9.99 元并列第 7。
    expect(find.text('7'), findsNWidgets(7));
    // 没有头像地址时退回姓名首字。
    expect(find.text('星'), findsOneWidget);

    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(top('星星不闪包退包换'), lessThan(top('枫糖')));
    expect(top('枫糖'), lessThan(top('晨晨酱')));
    expect(top('晨晨酱'), lessThan(top('冰镇杨梅汁儿')));
    expect(top('冰镇杨梅汁儿'), lessThan(top('爱发电用户_9a6ec')));
    expect(top('爱发电用户_9a6ec'), lessThan(top('爱发电用户_en6h')));
    expect(top('爱发电用户_en6h'), lessThan(top('车迷小黄')));
    expect(top('车迷小黄'), lessThan(top('Eson')));
    expect(top('Eson'), lessThan(top('爱发电用户_vtDT')));

    // 没有用户 ID 的赞助者不可点击。
    await tester.tap(find.text('冰镇杨梅汁儿'));
    await tester.pumpAndSettle();
    expect(find.byType(PublicUserPage), findsNothing);

    // 有用户 ID 的赞助者进入公开主页。
    await tester.tap(find.text('枫糖'));
    await tester.pumpAndSettle();
    expect(find.byType(PublicUserPage), findsOneWidget);
  });
}
