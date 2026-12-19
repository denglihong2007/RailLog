import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:raillog/src/services/mail_account_settings.dart';
import 'package:raillog/src/services/mail_import_service.dart';

void main() {
  test('IMAP 按 UID 游标分页，每页只取最新的若干封 12306 邮件', () async {
    final firstServer = await _ScriptedImapServer.start([
      _imapScript([
        _searchResponse('A4', [101, 102, 103]),
        _searchResponse('A5', []),
        _searchResponse('A6', []),
        _searchResponse('A7', []),
        _fetchResponse('A8', [
          _literalFetch(
            1,
            102,
            date: 'Tue, 19 May 2026 10:00:00 +0800',
            subject: '12306 ticket notice',
          ),
          _literalFetch(
            2,
            103,
            date: 'Sun, 24 May 2026 10:00:00 +0800',
            subject: '12306 ticket notice',
          ),
        ]),
        'A9 OK bye',
      ]),
    ]);
    final firstConfig = _config(firstServer);

    final firstPage = await const MailImportService().listMessagePage(
      firstConfig,
      pageSize: 2,
    );
    expect(firstPage.messages.map((message) => message.uid), [103, 102]);
    expect(firstPage.nextCursor, 'imap:102');

    final secondServer = await _ScriptedImapServer.start([
      _imapScript([
        _searchResponse('A4', [101, 102, 103]),
        _searchResponse('A5', []),
        _searchResponse('A6', []),
        _searchResponse('A7', []),
        _fetchResponse('A8', [
          _literalFetch(
            1,
            101,
            date: 'Fri, 15 May 2026 10:00:00 +0800',
            subject: '12306 refund notice',
          ),
        ]),
        'A9 OK bye',
      ]),
    ]);
    final secondPage = await const MailImportService().listMessagePage(
      _config(secondServer),
      pageSize: 2,
      cursor: firstPage.nextCursor,
    );
    expect(secondPage.messages.map((message) => message.uid), [101]);
    expect(secondPage.hasMore, isFalse);
  });
}

MailAccountConfig _config(_ScriptedImapServer server) => MailAccountConfig(
  emailAddress: 'user@example.com',
  password: 'secret',
  host: server.host,
  port: server.port,
  protocol: MailProtocol.imap,
  useTls: false,
);

String _imapScript(List<String> commands) {
  final buffer = StringBuffer('* OK IMAP ready\r\n');
  buffer.write('A1 OK logged in\r\n');
  buffer.write('A2 OK\r\n');
  buffer.write('* 3 EXISTS\r\n');
  buffer.write('A3 OK\r\n');
  for (final command in commands) {
    buffer.write(command);
    buffer.write('\r\n');
  }
  return buffer.toString();
}

String _searchResponse(String tag, List<int> uids) =>
    '* SEARCH${uids.isEmpty ? '' : ' ${uids.join(' ')}'}\r\n$tag OK';

String _fetchResponse(String tag, List<String> fetches) =>
    '${fetches.join()}$tag OK';

String _literalFetch(
  int sequence,
  int uid, {
  required String date,
  required String subject,
}) {
  final payload =
      'Date: $date\r\n'
      'From: 12306@rails.com.cn\r\n'
      'Subject: $subject\r\n'
      'Message-ID: <$uid@example.com>\r\n\r\n';
  final length = payload.length;
  return '* $sequence FETCH (UID $uid '
      'INTERNALDATE "12-May-2026 10:00:00 +0800" '
      'BODY[HEADER.FIELDS (DATE FROM SUBJECT MESSAGE-ID)] {$length}\r\n'
      '$payload)\r\n';
}

class _ScriptedImapServer {
  _ScriptedImapServer._(this._server);

  final ServerSocket _server;

  static Future<_ScriptedImapServer> start(List<String> scripts) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    var connection = 0;
    server.listen((socket) {
      final index = connection < scripts.length
          ? connection
          : scripts.length - 1;
      connection++;
      socket.add(latin1.encode(scripts[index]));
      socket.flush().then((_) => socket.close());
    });
    return _ScriptedImapServer._(server);
  }

  String get host => InternetAddress.loopbackIPv4.address;

  int get port => _server.port;
}
