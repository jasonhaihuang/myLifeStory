import 'package:flutter/material.dart';

import '../api.dart';
import '../main.dart';
import '../services/speaker.dart';

/// 朗读设置：开关、语速、换声音（点一下就试听）
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _sp = Speaker.instance;
  List<Voice>? _voices;
  String? _error;

  static const _sample = '您好，今天想陪您聊聊过去的事。您小时候住在哪儿呀？';
  static const _speeds = {'慢一点': 0.85, '正常': 0.95, '快一点': 1.08};

  @override
  void initState() {
    super.initState();
    _sp.init().then((_) => mounted ? setState(() {}) : null);
    _load();
  }

  @override
  void dispose() {
    _sp.stop();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final v = await Api.voices();
      v.sort((a, b) => (a.gender == 'female' ? 0 : 1).compareTo(b.gender == 'female' ? 0 : 1));
      if (mounted) setState(() => _voices = v);
    } catch (e) {
      if (mounted) setState(() => _error = '声音列表没拿到：$e');
    }
  }

  Future<void> _try() async {
    await _sp.stop();
    _sp.say(_sample, force: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('声音设置')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SwitchListTile(
              value: _sp.enabled,
              onChanged: (v) async {
                await _sp.setEnabled(v);
                setState(() {});
              },
              title: const Text('把问题读出来', style: TextStyle(fontSize: 20)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('语速', style: TextStyle(fontSize: 18, color: AppColors.inkSoft)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 10,
                children: [
                  for (final e in _speeds.entries)
                    ChoiceChip(
                      label: Text(e.key, style: const TextStyle(fontSize: 18)),
                      selected: (_sp.speed - e.value).abs() < 0.02,
                      onSelected: (_) async {
                        await _sp.setSpeed(e.value);
                        setState(() {});
                        _try();
                      },
                    ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 24, 16, 8),
              child: Text('声音（点一下试听）', style: TextStyle(fontSize: 18, color: AppColors.inkSoft)),
            ),
            if (_voices == null && _error == null)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
            if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
            for (final v in _voices ?? <Voice>[])
              ListTile(
                leading: Icon(
                  _sp.voice == v.id ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: AppColors.accent,
                ),
                title: Text('${v.id}  ${v.genderLabel}', style: const TextStyle(fontSize: 19)),
                subtitle: v.description.isEmpty ? null : Text(v.description, style: const TextStyle(fontSize: 15)),
                trailing: const Icon(Icons.volume_up_rounded),
                onTap: () async {
                  await _sp.setVoice(v.id);
                  setState(() {});
                  _try();
                },
              ),
          ],
        ),
      ),
    );
  }
}
