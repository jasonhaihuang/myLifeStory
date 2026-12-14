import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'models.dart';

/// 后端地址和口令在编译时传入：
/// flutter build apk --dart-define=API_BASE=https://xxx.workers.dev --dart-define=APP_TOKEN=xxx
class Api {
  static const baseUrl = String.fromEnvironment('API_BASE', defaultValue: 'http://10.0.2.2:8787');
  static const token = String.fromEnvironment('APP_TOKEN', defaultValue: '');

  static final _client = http.Client();

  static Map<String, String> get _headers => {'x-app-token': token};

  /// 录音文件 -> 文字（实时转写不可用时的后备）
  static Future<String> transcribe(String path) async {
    final req = http.MultipartRequest('POST', Uri.parse('$baseUrl/transcribe'))
      ..headers.addAll(_headers)
      ..files.add(await http.MultipartFile.fromPath('file', path));
    final res = await http.Response.fromStream(await _client.send(req)).timeout(const Duration(seconds: 90));
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) throw ApiError(data['error']?.toString() ?? '转写失败');
    return (data['text'] as String? ?? '').trim();
  }

  /// 实时转写用的临时 key（几分钟有效）
  static Future<({String key, String model})> realtimeKey() async {
    final data = await _postJson('/rt-key', {});
    return (key: data['api_key'] as String, model: data['model'] as String? ?? 'stt-rt-v6');
  }

  /// 把一句话读成自然人声，返回 mp3
  static Future<Uint8List> tts(String text, {String? voice, double speed = 0.95}) async {
    final res = await _client
        .post(
          Uri.parse('$baseUrl/tts'),
          headers: {..._headers, 'content-type': 'application/json'},
          body: jsonEncode({'text': text, 'voice': voice, 'speed': speed}),
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw ApiError('朗读失败（${res.statusCode}）');
    return res.bodyBytes;
  }

  static Future<List<Voice>> voices() async {
    final data = await _postJson('/voices', {});
    return (data['voices'] as List? ?? [])
        .map((e) => Voice(
              id: e['id'] as String,
              gender: e['gender'] as String? ?? '',
              description: e['description'] as String? ?? '',
            ))
        .toList();
  }

  /// 采访者的下一句话，一边生成一边返回（流式）
  static Stream<String> nextQuestion(StorySession s) => _stream('/chat', {
        'narrator': s.narrator,
        'stage': s.stage.name,
        'answersInStage': s.answersInStage,
        'messages': s.messages.map((m) => m.toApi()).toList(),
      });

  /// 商量“加入想象”的改写方向
  static Stream<String> plan(StorySession s, List<ChatMessage> plan) => _stream('/plan', {
        'narrator': s.narrator,
        'messages': s.messages.map((m) => m.toApi()).toList(),
        'plan': plan.map((m) => m.toApi()).toList(),
      });

  /// 写故事：polish 只按原意润色；imagine 按商量好的方向改写
  static Stream<String> writeStory(StorySession s, StoryKind kind, {List<ChatMessage> plan = const []}) =>
      _stream('/story', {
        'narrator': s.narrator,
        'mode': kind == StoryKind.imagine ? 'imagine' : 'polish',
        'messages': s.messages.map((m) => m.toApi()).toList(),
        'plan': plan.map((m) => m.toApi()).toList(),
      });

  static Future<Map<String, dynamic>> _postJson(String path, Map<String, dynamic> body) async {
    final res = await _client
        .post(
          Uri.parse('$baseUrl$path'),
          headers: {..._headers, 'content-type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 20));
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode != 200) throw ApiError(data['error']?.toString() ?? '请求失败（${res.statusCode}）');
    return data;
  }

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

class Voice {
  final String id;
  final String gender;
  final String description;
  Voice({required this.id, required this.gender, required this.description});

  String get genderLabel => switch (gender) { 'female' => '女声', 'male' => '男声', _ => '' };
}

class ApiError implements Exception {
  final String message;
  ApiError(this.message);
  @override
  String toString() => message;
}
