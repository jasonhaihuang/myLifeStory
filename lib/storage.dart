import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// 每说一句就存一次，聊到一半退出也不会丢。
class Storage {
  static const _key = 'sessions_v1';

  static Future<List<StorySession>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return [];
    final list = (jsonDecode(raw) as List)
        .map((e) => StorySession.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  static Future<void> save(StorySession s) async {
    s.updatedAt = DateTime.now();
    final all = await loadAll();
    final i = all.indexWhere((e) => e.id == s.id);
    if (i >= 0) {
      all[i] = s;
    } else {
      all.insert(0, s);
    }
    await _write(all);
  }

  static Future<void> delete(String id) async {
    final all = await loadAll();
    for (final s in all.where((e) => e.id == id)) {
      // 一起删掉这本故事的录音文件
      for (final p in [...s.messages.map((m) => m.audioPath), s.pendingAudio, ...s.unheardAudio]) {
        if (p != null) {
          try {
            File(p).deleteSync();
          } catch (_) {}
        }
      }
    }
    all.removeWhere((e) => e.id == id);
    await _write(all);
  }

  static Future<void> _write(List<StorySession> all) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(all.map((e) => e.toJson()).toList()));
  }
}
