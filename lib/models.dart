enum Stage { warmup, childhood, school, work, family, crossroads }

extension StageInfo on Stage {
  String get label => const ['暖场', '童年', '读书', '工作', '成家', '如果那年'][index];
  bool get isLast => this == Stage.crossroads;
  Stage get next => isLast ? this : Stage.values[index + 1];

  static Stage fromKey(String? key) =>
      Stage.values.firstWhere((s) => s.name == key, orElse: () => Stage.warmup);
}

class ChatMessage {
  final String role; // 'user' 讲述人 / 'assistant' 采访者
  final String text;
  final Stage stage;
  final DateTime time;

  ChatMessage({required this.role, required this.text, required this.stage, DateTime? time})
      : time = time ?? DateTime.now();

  bool get isUser => role == 'user';

  Map<String, dynamic> toJson() =>
      {'role': role, 'text': text, 'stage': stage.name, 'time': time.toIso8601String()};

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: j['role'] as String,
        text: j['text'] as String,
        stage: StageInfo.fromKey(j['stage'] as String?),
        time: DateTime.tryParse(j['time'] as String? ?? ''),
      );
}

class StorySession {
  final String id;
  String narrator; // 讲述人称呼，比如“爸爸”“王阿姨”
  Stage stage;
  bool interviewDone;
  final List<ChatMessage> messages;
  String? story;
  String? pendingAudio; // 转写失败时保留的录音，方便重试，不丢
  DateTime updatedAt;

  StorySession({
    required this.id,
    required this.narrator,
    this.stage = Stage.warmup,
    this.interviewDone = false,
    List<ChatMessage>? messages,
    this.story,
    this.pendingAudio,
    DateTime? updatedAt,
  })  : messages = messages ?? [],
        updatedAt = updatedAt ?? DateTime.now();

  int get answersInStage => messages.where((m) => m.isUser && m.stage == stage).length;
  int get userAnswers => messages.where((m) => m.isUser).length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'narrator': narrator,
        'stage': stage.name,
        'interviewDone': interviewDone,
        'messages': messages.map((m) => m.toJson()).toList(),
        'story': story,
        'pendingAudio': pendingAudio,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory StorySession.fromJson(Map<String, dynamic> j) => StorySession(
        id: j['id'] as String,
        narrator: j['narrator'] as String? ?? '',
        stage: StageInfo.fromKey(j['stage'] as String?),
        interviewDone: j['interviewDone'] as bool? ?? false,
        messages: (j['messages'] as List? ?? [])
            .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        story: j['story'] as String?,
        pendingAudio: j['pendingAudio'] as String?,
        updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? ''),
      );
}
