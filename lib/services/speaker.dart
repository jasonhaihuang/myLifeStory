import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';

/// 朗读：用云端自然人声（Soniox，温暖语气）一句一句读；
/// 下一句在读上一句时就提前准备好，网络不行时退回手机自带的声音。
class Speaker {
  Speaker._();
  static final instance = Speaker._();

  final _player = AudioPlayer();
  final _fallback = FlutterTts();
  final _queue = <_Line>[];
  bool _running = false;
  int _gen = 0;
  bool _ready = false;

  String? voice;
  double speed = 0.95;
  bool enabled = true;

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    await _fallback.setLanguage('zh-CN');
    await _fallback.setSpeechRate(0.5);
    await _fallback.awaitSpeakCompletion(true);
    try {
      final p = await SharedPreferences.getInstance();
      voice = p.getString('voice');
      speed = p.getDouble('speed') ?? 0.95;
      enabled = p.getBool('ttsOn') ?? true;
    } catch (_) {}
    if (voice == null) {
      // 第一次用：自动挑一个女声
      try {
        final list = await Api.voices();
        final pick = list.where((v) => v.gender == 'female').firstOrNull ?? list.firstOrNull;
        if (pick != null) await setVoice(pick.id);
      } catch (_) {}
    }
  }

  Future<void> setVoice(String id) async {
    voice = id;
    final p = await SharedPreferences.getInstance();
    await p.setString('voice', id);
  }

  Future<void> setSpeed(double v) async {
    speed = v;
    final p = await SharedPreferences.getInstance();
    await p.setDouble('speed', v);
  }

  Future<void> setEnabled(bool v) async {
    enabled = v;
    if (!v) await stop();
    final p = await SharedPreferences.getInstance();
    await p.setBool('ttsOn', v);
  }

  /// 排队读一句（马上开始准备声音）
  void say(String text, {bool force = false}) {
    final t = text.trim();
    if ((!enabled && !force) || t.isEmpty) return;
    _queue.add(_Line(t, _fetch(t)));
    _run();
  }

  Future<Uint8List?> _fetch(String text) async {
    try {
      return await Api.tts(text, voice: voice, speed: speed);
    } catch (_) {
      return null;
    }
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    final gen = _gen;
    while (_queue.isNotEmpty && gen == _gen) {
      final line = _queue.removeAt(0);
      final bytes = await line.audio;
      if (gen != _gen) break;
      if (bytes != null && bytes.isNotEmpty) {
        final done = _player.onPlayerStateChanged
            .firstWhere((s) => s == PlayerState.completed || s == PlayerState.stopped)
            .timeout(const Duration(minutes: 2), onTimeout: () => PlayerState.stopped);
        try {
          await _player.play(BytesSource(bytes));
          await done;
        } catch (_) {
          await _fallback.speak(line.text);
        }
      } else {
        await _fallback.speak(line.text);
      }
    }
    if (gen == _gen) _running = false;
  }

  Future<void> stop() async {
    _gen++;
    _queue.clear();
    _running = false;
    try {
      await _player.stop();
    } catch (_) {}
    await _fallback.stop();
  }
}

class _Line {
  final String text;
  final Future<Uint8List?> audio;
  _Line(this.text, this.audio);
}
