import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:rymesh_app/api/client.dart';

void main() {
  final url = Platform.environment['RYMESH_TEST_URL'];
  final ticketFile = Platform.environment['RYMESH_TEST_TICKET_FILE'];
  test(
    'browser gets the app notice and the native client can sign in',
    () async {
      expect(url, 'http://127.0.0.1:18899');
      final root = Uri.parse(url!);
      final response = await http.get(root, headers: {'Accept-Language': 'en'});
      expect(response.statusCode, 200);
      expect(response.headers['content-type'], startsWith('text/html'));
      expect(response.headers['set-cookie'], isNull);
      expect(response.body, contains('Rymesh'));
      expect(response.body, isNot(contains('<script')));
      expect(
        response.body,
        anyOf(
          contains('Open this in the Rymesh app.'),
          contains('请在 Rymesh 应用中打开。'),
        ),
      );
      final retiredAsset = await http.get(root.resolve('/app.js'));
      expect(retiredAsset.statusCode, 404);

      final api = RymeshApi(url);
      addTearDown(api.close);
      await api.loginWithTicket(
        (await File(ticketFile!).readAsString()).trim(),
      );
      expect((await api.bootstrap()).csrf, isNotEmpty);
    },
    skip: url == null || ticketFile == null,
  );
}
