import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:web_socket_channel/io.dart';

import '../api.dart';

class RecordingResult {
  final String path; // 保存好的 wav 录音
  final int durationMs;
  final String text; // 实时转写出来的文字（可能为空）
  final bool liveOk; // 实时转写是否全程正常
  RecordingResult({required this.path, required this.durationMs, required this.text, required this.liveOk});
}

/// 边录边转写：录音同时送到 Soniox 实时接口，文字一边说一边出来；
/// 同时在手机上存一份 wav，实时转写失败时可以录完再整理，录音也能回放。
class LiveRecorder {
  static const _sampleRate = 16000;

  final _rec = AudioRecorder();
  IOWebSocketChannel? _ws;
  StreamSubscription<Uint8List>? _audioSub;
  StreamSubscription<dynamic>? _wsSub;
  final _pcm = BytesBuilder(copy: false);
  final _pending = <Uint8List>[];
  bool _wsOk = false;
  Completer<void>? _finished;
  DateTime? _startedAt;
  int _session = 0;

  /// 音量 0~1，给界面做动画
  final level = ValueNotifier<double>(0);

  /// 已确定的文字
  final finalText = ValueNotifier<String>('');

  /// 还在识别中的文字（会变）
  final partialText = ValueNotifier<String>('');

  /// 实时转写出问题时的提示（录音本身不受影响）
  final liveError = ValueNotifier<String?>(null);

  Future<bool> hasPermission() => _rec.hasPermission();

  Future<void> start() async {
    _session++;
    _pcm.clear();
    _pending.clear();
    _wsOk = false;
    level.value = 0;
    finalText.value = '';
    partialText.value = '';
    liveError.value = null;
    _startedAt = DateTime.now();

    final stream = await _rec.startStream(
      const RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: _sampleRate, numChannels: 1),
    );
    _audioSub = stream.listen((chunk) {
      _pcm.add(chunk);
      level.value = _level(chunk);
      if (_wsOk) {
        _ws?.sink.add(chunk);
      } else {
        _pending.add(chunk);
      }
    });
    unawaited(_connect(_session));
  }

  Future<void> _connect(int session) async {
    try {
      final k = await Api.realtimeKey();
      final ch = IOWebSocketChannel.connect(
        Uri.parse('wss://stt-rt.soniox.com/transcribe-websocket'),
        headers: {'Authorization': 'Bearer ${k.key}'},
        connectTimeout: const Duration(seconds: 8),
      );
      await ch.ready;
      if (session != _session) {
        ch.sink.close();
        return;
      }
      ch.sink.add(jsonEncode({
        'model': k.model,
        'audio_format': 'pcm_s16le',
        'sample_rate': _sampleRate,
        'num_channels': 1,
        'language_hints': ['zh', 'en'],
      }));
      _ws = ch;
      _finished = Completer<void>();
      _wsSub = ch.stream.listen(
        _onMessage,
        onError: (Object e) {
          liveError.value = '实时转写中断了，录完后会自动整理文字';
          _wsOk = false;
          _complete();
        },
        onDone: _complete,
      );
      // 连上之前录到的声音先补发
      for (final c in _pending) {
        ch.sink.add(c);
      }
      _pending.clear();
      _wsOk = true;
    } catch (e) {
      if (session == _session) liveError.value = '实时转写没连上，录完后会自动整理文字';
    }
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return;
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg['error_message'] != null || msg['error_code'] != null) {
      liveError.value = '实时转写出错，录完后会自动整理文字';
      _wsOk = false;
      _complete();
      return;
    }
    final tokens = (msg['tokens'] as List?) ?? const [];
    final fin = StringBuffer(finalText.value);
    final part = StringBuffer();
    for (final t in tokens) {
      final text = (t as Map)['text'] as String? ?? '';
      if (text.startsWith('<') && text.endsWith('>')) continue; // 控制标记，比如 <end>
      if (t['is_final'] == true) {
        fin.write(text);
      } else {
        part.write(text);
      }
    }
    finalText.value = fin.toString();
    partialText.value = part.toString();
    if (msg['finished'] == true) _complete();
  }

  void _complete() {
    final f = _finished;
    if (f != null && !f.isCompleted) f.complete();
  }

  /// 停止录音，保存 wav，等实时转写把最后几个字送回来
  Future<RecordingResult> stop() async {
    _session++;
    await _rec.stop();
    await _audioSub?.cancel();
    _audioSub = null;
    level.value = 0;
    final durationMs = DateTime.now().difference(_startedAt ?? DateTime.now()).inMilliseconds;

    var liveOk = _wsOk;
    if (_wsOk && _ws != null) {
      _ws!.sink.add(''); // 空的文字帧 = 说完了
      await (_finished?.future ?? Future<void>.value()).timeout(const Duration(seconds: 6), onTimeout: () {
        liveOk = false;
      });
    }
    await _closeWs();

    final text = (finalText.value + partialText.value).trim();
    final path = await _saveWav(_pcm.takeBytes());
    return RecordingResult(path: path, durationMs: durationMs, text: text, liveOk: liveOk && liveError.value == null);
  }

  /// 放弃这次录音
  Future<void> cancel() async {
    _session++;
    await _rec.stop();
    await _audioSub?.cancel();
    _audioSub = null;
    _pcm.clear();
    level.value = 0;
    await _closeWs();
  }

  Future<void> _closeWs() async {
    _wsOk = false;
    await _wsSub?.cancel();
    _wsSub = null;
    try {
      await _ws?.sink.close();
    } catch (_) {}
    _ws = null;
  }

  Future<void> dispose() async {
    await cancel();
    await _rec.dispose();
  }

  static double _level(Uint8List chunk) {
    if (chunk.length < 2) return 0;
    final bd = ByteData.sublistView(chunk);
    var sum = 0.0;
    final n = chunk.length ~/ 2;
    for (var i = 0; i < n; i++) {
      final v = bd.getInt16(i * 2, Endian.little);
      sum += v * v;
    }
    final rms = math.sqrt(sum / n);
    return (rms / 6000).clamp(0.0, 1.0);
  }

  static Future<String> _saveWav(Uint8List pcm) async {
    final dir = await getApplicationDocumentsDirectory();
    final folder = Directory('${dir.path}/recordings');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    final path = '${folder.path}/rec_${DateTime.now().millisecondsSinceEpoch}.wav';
    final header = ByteData(44);
    const channels = 1, bits = 16;
    final byteRate = _sampleRate * channels * bits ~/ 8;
    void str(int off, String s) {
      for (var i = 0; i < s.length; i++) {
        header.setUint8(off + i, s.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    header.setUint32(4, 36 + pcm.length, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    header.setUint32(16, 16, Endian.little);
    header.setUint16(20, 1, Endian.little);
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, _sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, channels * bits ~/ 8, Endian.little);
    header.setUint16(34, bits, Endian.little);
    str(36, 'data');
    header.setUint32(40, pcm.length, Endian.little);
    final f = File(path);
    final sink = f.openWrite();
    sink.add(header.buffer.asUint8List());
    sink.add(pcm);
    await sink.close();
    return path;
  }
}
