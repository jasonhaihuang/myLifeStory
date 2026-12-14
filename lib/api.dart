import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

/// 后端地址和口令在编译时传入：
/// flutter build apk --dart-define=API_BASE=https://xxx.workers.dev --dart-define=APP_TOKEN=xxx
class Api {
  static const baseUrl = String.fromEnvironment('API_BASE', defaultValue: 'http://10.0.2.2:8787');
  static const token = String.fromEnvironment('APP_TOKEN', defaultValue: '');

  static final _client = http.Client();

  static Map<String, String> get _headers => {'x-app-token': token};

  /// 录音 -> 文字
  static Future<String> transcribe(String path) async {
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl/transcribe'))
      ..headers.addAll(_headers)
      ..files.add(await http.MultipartFile.fromPath('file', path));
    final res = await http.Response.fromStream(await _client.send(req))
        .timeout(const Duration(seconds: 60));
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) throw ApiError(data['error']?.toString() ?? '转写失败');
    return (data['text'] as String? ?? '').trim();
  }

  /// 采访者的下一句话，一边生成一边返回（流式），第一句很快出来
  static Stream<String> nextQuestion(StorySession s) => _stream('/chat', {
        'narrator': s.narrator,
        'stage': s.stage.name,
        'answersInStage': s.answersInStage,
        'messages': s.messages.map((m) => {'role': m.role, 'text': m.text}).toList(),
      });

  /// 写成故事，同样流式返回
  static Stream<String> writeStory(StorySession s) => _stream('/story', {
        'narrator': s.narrator,
        'messages': s.messages.map((m) => {'role': m.role, 'text': m.text}).toList(),
      });

  static Stream<String> _stream(String path, Map<String, dynamic> body) async* {
    final req = http.Request('POST', Uri.parse('$baseUrl$path'))
      ..headers.addAll({..._headers, 'content-type': 'application/json'})
      ..body = jsonEncode(body);
    final res = await _client.send(req).timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) {
      final text = await res.stream.bytesToString();
      String msg = '请求失败（${res.statusCode}）';
      try {
        msg = (jsonDecode(text) as Map)['error']?.toString() ?? msg;
      } catch (_) {}
      throw ApiError(msg);
    }
    yield* res.stream.transform(utf8.decoder);
  }
}

class ApiError implements Exception {
  final String message;
  ApiError(this.message);
  @override
  String toString() => message;
}
