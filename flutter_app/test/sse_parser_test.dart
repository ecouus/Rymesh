import 'package:flutter_test/flutter_test.dart';
import 'package:rymesh_app/api/sse_parser.dart';

void main() {
  test('parses frames split across chunks and ignores heartbeat', () {
    final frames = parseSseChunks([
      'id: 4\nevent: message\ndata: {"seq":',
      '4,\n',
      'data: "kind":"assistant"}\n\n: ping\n\nevent: hello\ndata: {}\n\n',
    ]);
    expect(frames, hasLength(2));
    expect(frames.first.id, '4');
    expect(frames.first.event, 'message');
    expect(frames.last.event, 'hello');
  });
}
