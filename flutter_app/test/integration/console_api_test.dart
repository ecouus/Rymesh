import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rymesh_app/api/client.dart';
import 'package:rymesh_app/api/models.dart';

void main() {
  final url = Platform.environment['RYMESH_TEST_URL'];
  final ticketFile = Platform.environment['RYMESH_TEST_TICKET_FILE'];

  test(
    'isolated console ticket, CSRF, discovery, events and SSE hello',
    () async {
      final api = RymeshApi(url!);
      addTearDown(api.close);
      await api.loginWithTicket(File(ticketFile!).readAsStringSync().trim());
      expect(api.sessionCookie, isNotEmpty);
      expect(await api.authenticate(), isTrue);
      expect(api.csrf, isNotEmpty);

      final listing = await api.nodes();
      final devices = await api.devices();
      expect(
        listing.nodes.where((n) => n.id != 'local').map((n) => n.id),
        unorderedEquals(devices.map((d) => d.id)),
      );
      final node = listing.resolve('local');
      expect(
        node,
        'local',
        reason: 'The fixture must support local conversations',
      );
      await api.useNode(node!);
      final boot = await api.bootstrap(node: node);
      final commands = await api.commands('codex', node: node);
      final models = await api.models('codex', node: node);
      expect(commands, isNotEmpty);
      expect(models, isNotEmpty);
      expect(boot.profiles['codex'], isNotEmpty);
      final session = await api.createSession(
        agent: 'codex',
        cwd: boot.config['default_cwd'] as String,
        node: node,
      );
      expect(session.id, isNotEmpty);
      await api.saveSessionSettings(session.id, {
        'model': '',
        'effort': '',
      }, node: node);
      expect(await api.events(session.id, tail: true, node: node), isEmpty);
      // ignore: avoid_print
      print('RYMESH_CONVERSATION_ID ${session.id}');
      final detail = await api.sessionDetail(session.id, node: node);
      expect(detail.session.id, session.id);
      expect(detail.activity.tasks, isEmpty);
      expect(detail.activity.pendingPermissions, isEmpty);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final permissions = await client.getUrl(
        Uri.parse(url).resolve('/api/permissions?session_id=${session.id}'),
      );
      permissions.headers.set(HttpHeaders.cookieHeader, api.sessionCookie!);
      final pending = await permissions.close();
      expect(pending.statusCode, HttpStatus.ok);
      final payload =
          jsonDecode(await pending.transform(utf8.decoder).join()) as Map;
      expect(payload, contains('permissions'));
      expect(payload['permissions'] ?? [], isEmpty);
      final activity = Completer<SessionActivity>();
      final hello = Completer<Json>();
      final stream = api
          .watch(
            session.id,
            node: node,
            onTasks: (frame) {
              if (!activity.isCompleted) {
                activity.complete(SessionActivity.fromJson(frame));
              }
            },
            onHello: (frame) {
              if (!hello.isCompleted) hello.complete(frame);
            },
          )
          .listen((_) {});
      try {
        final frame = await hello.future.timeout(const Duration(seconds: 10));
        expect(frame['session_id'], session.id);
        expect(frame['last_seq'], 0);
        final snapshot = await activity.future.timeout(
          const Duration(seconds: 10),
        );
        expect(snapshot.sessionStatus, 'idle');
        expect(snapshot.activeTask, isNull);
        expect(snapshot.pendingPermissions, isEmpty);
        final cwd = boot.config['default_cwd'] as String;
        final listing = await api.files(cwd, node: node);
        expect(listing['path'], cwd);
        expect(listing['entries'], isA<List>());
        final testName =
            'rymesh-phase4-${DateTime.now().millisecondsSinceEpoch}.txt';
        final uploaded = await api.uploadFile(
          cwd,
          testName,
          Uint8List.fromList(utf8.encode('phase4')),
          node: node,
        );
        expect(uploaded['name'], testName);
        final bytes = await api.downloadFile('$cwd/$testName', node: node);
        expect(utf8.decode(bytes), 'phase4');
        final renamed = '$testName-renamed';
        await api.renameFile('$cwd/$testName', renamed, node: node);
        await api.deleteFile('$cwd/$renamed', node: node);
        final terminal = await api.createTerminal(cwd, 80, 24, node: node);
        final terminalId = terminal['id'] as String;
        final output = Completer<String>();
        final buffer = StringBuffer();
        final termSub = api.terminalOutput(terminalId, node: node).listen((
          frame,
        ) {
          if (frame['event'] == 'out') {
            buffer.write(
              utf8.decode(
                base64Decode(frame['d'] as String),
                allowMalformed: true,
              ),
            );
            if (!output.isCompleted && buffer.toString().contains('PHASE4')) {
              output.complete(buffer.toString());
            }
          }
        });
        try {
          await api.terminalInput(terminalId, 'printf PHASE4\n', node: node);
          final text = await output.future.timeout(const Duration(seconds: 10));
          expect(text, contains('PHASE4'));
          await api.terminalResize(terminalId, 100, 30, node: node);
          await api.endTerminal(terminalId, node: node);
        } finally {
          await termSub.cancel().timeout(const Duration(seconds: 5));
        }
      } finally {
        await stream.cancel().timeout(const Duration(seconds: 5));
      }
    },
    skip: (url?.isEmpty ?? true) || (ticketFile?.isEmpty ?? true)
        ? 'Set RYMESH_TEST_URL and RYMESH_TEST_TICKET_FILE for the isolated console'
        : false,
  );
}
