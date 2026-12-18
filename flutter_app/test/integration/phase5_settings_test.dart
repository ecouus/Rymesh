import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rymesh_app/api/client.dart';

void main() {
  final url = Platform.environment['RYMESH_TEST_URL'];
  final ticket = Platform.environment['RYMESH_TEST_TICKET_FILE'];
  test(
    'isolated console settings and sealed device transfers',
    () async {
      expect(url, 'http://127.0.0.1:18899');
      final api = RymeshApi(url!);
      addTearDown(api.close);
      await api.loginWithTicket((await File(ticket!).readAsString()).trim());
      final settings = await api.settings();
      final maximum = settings['config']['max_concurrent'] as int;
      await api.updateSettings({'max_concurrent': maximum});
      await api.sshHosts();
      final key = await api.generateSshKey(
        'phase5-test-${DateTime.now().microsecondsSinceEpoch}',
      );
      final keyId = key['key']['id'] as String;
      addTearDown(() => api.deleteSshKey(keyId));
      await api.renameSshKey(keyId, 'Phase 5 generated fixture');
      expect(
        (await api.sshKeys()).any(
          (key) =>
              key['id'] == keyId && key['name'] == 'Phase 5 generated fixture',
        ),
        isTrue,
      );
      final device = await api.createDevice({
        'name': 'Phase 5 fixture',
        'ssh_host': 'phase5-fixture.invalid',
        'ssh_port': 1,
        'ssh_user': 'fixture',
        'password': 'phase5-test-fixture',
        'password_auth': true,
      });
      final id = device['device']['id'] as String;
      addTearDown(() => api.deleteDevice(id));
      // Missing IDs and an unpinned fixture are rejected before any dial or update.
      const missing = 'phase5-no-such-device';
      await expectLater(api.testDevice(missing), throwsA(_http('设备不存在')));
      await expectLater(
        api.trustDevice(missing, 'fixture'),
        throwsA(_http('设备不存在')),
      );
      await expectLater(
        api.installDeviceKey(id, 'fixture'),
        throwsA(_http('请先确认服务器的主机指纹')),
      );
      final events = await api.deployDevice(id).toList();
      expect(events, [containsPair('event', 'failed')]);
      expect(events.single['error'], '请先测试连接并确认主机指纹');
      await expectLater(
        api.maintainAgent(
          'phase5-invalid-agent',
          node: 'local',
          restart: false,
        ),
        throwsA(_http('未知 Agent')),
      );
      await expectLater(
        api.importSshKey('/phase5-fixture', 'fixture'),
        throwsA(_http('只能导入 ~/.ssh 里的密钥')),
      );
      await api.updateDevice(id, {'name': 'Phase 5 transfer fixture'});
      final file = await api.exportVault([id]);
      expect(file['filename'], endsWith('.rymesh'));
      expect(
        await api.importVault(
          code: file['code'] as String,
          bundle: file['bundle'] as String,
        ),
        contains('updated'),
      );
      final qr = await api.exportVault([id], code: '2345-6789-ABCD-EFGH');
      expect(qr['qr_svg'], contains('<svg'));
      expect((await api.devices()).any((device) => device.id == id), isTrue);
    },
    skip: url == null || ticket == null,
    timeout: const Timeout(Duration(seconds: 120)),
  );
}

Matcher _http(String message) =>
    isA<HttpException>().having((error) => error.message, 'message', message);
