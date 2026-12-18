import 'dart:convert';

class SseFrame {
  const SseFrame({this.id, this.event = 'message', this.data = ''});
  final String? id;
  final String event, data;
}

class SseParser {
  final StringBuffer _buffer = StringBuffer();
  String? _id;
  String _event = 'message';
  final List<String> _data = [];

  List<SseFrame> add(String chunk) {
    _buffer.write(chunk);
    final text = _buffer.toString();
    final lines = text.split('\n');
    _buffer.clear();
    for (var i = 0; i < lines.length - 1; i++) {
      final line = lines[i].endsWith('\r')
          ? lines[i].substring(0, lines[i].length - 1)
          : lines[i];
      _parseLine(line);
    }
    _buffer.write(lines.last);
    return _frames;
  }

  final List<SseFrame> _frames = [];
  List<SseFrame> takeFrames() {
    final out = List<SseFrame>.from(_frames);
    _frames.clear();
    return out;
  }

  void _parseLine(String line) {
    if (line.isEmpty) {
      if (_data.isNotEmpty) {
        _frames.add(SseFrame(id: _id, event: _event, data: _data.join('\n')));
      }
      _id = null;
      _event = 'message';
      _data.clear();
      return;
    }
    if (line.startsWith(':')) return;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'data') _data.add(value);
    if (field == 'event') _event = value;
    if (field == 'id' && !value.contains('\u0000')) _id = value;
  }
}

List<SseFrame> parseSseChunks(Iterable<String> chunks) {
  final parser = SseParser();
  final result = <SseFrame>[];
  for (final chunk in chunks) {
    parser.add(chunk);
    result.addAll(parser.takeFrames());
  }
  return result;
}

Map<String, dynamic> decodeSseData(SseFrame frame) =>
    Map<String, dynamic>.from(jsonDecode(frame.data) as Map);
