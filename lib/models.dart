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
  String text; // 当前文字（用户可以改）
  final String? originalText; // 机器转写的原文，留底
  final Stage stage;
  final DateTime time;
  final String? audioPath; // 这段话的录音（wav）
  final int durationMs;

  ChatMessage({
    required this.role,
    required this.text,
    required this.stage,
    this.originalText,
    this.audioPath,
    this.durationMs = 0,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  bool get isUser => role == 'user';
  bool get edited => originalText != null && originalText != text;

  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        'originalText': originalText,
        'stage': stage.name,
        'time': time.toIso8601String(),
        'audioPath': audioPath,
        'durationMs': durationMs,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> j) => ChatMessage(
        role: j['role'] as String,
        text: j['text'] as String,
        originalText: j['originalText'] as String?,
        stage: StageInfo.fromKey(j['stage'] as String?),
        time: DateTime.tryParse(j['time'] as String? ?? ''),
        audioPath: j['audioPath'] as String?,
        durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toApi() => {'role': role, 'text': text, 'stage': stage.name};
}

/// 故事的一个版本。原稿就是讲述人自己的话（录音文字），每次润色或改写都另存一版，旧版不会被覆盖。
enum StoryKind { polish, imagine, legacy }

extension StoryKindInfo on StoryKind {
  String get label => const ['原意润色', '加入想象', '早期版本'][index];
}

class StoryVersion {
  final String id;
  final StoryKind kind;
  String text;
  final List<ChatMessage> plan; // 加入想象时和编辑商量的记录
  final DateTime createdAt;

  StoryVersion({required this.id, required this.kind, required this.text, List<ChatMessage>? plan, DateTime? createdAt})
      : plan = plan ?? [],
        createdAt = createdAt ?? DateTime.now();

  String get title {
    final first = text.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
    return first.trim();
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind.name,
        'text': text,
        'plan': plan.map((m) => m.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory StoryVersion.fromJson(Map<String, dynamic> j) => StoryVersion(
        id: j['id'] as String,
        kind: StoryKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => StoryKind.polish),
        text: j['text'] as String? ?? '',
        plan: (j['plan'] as List? ?? [])
            .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        createdAt: DateTime.tryParse(j['createdAt'] as String? ?? ''),
      );
}

class StorySession {
  final String id;
  String narrator; // 讲述人称呼，比如“爸爸”“王阿姨”
  Stage stage;
  bool interviewDone;
  final List<ChatMessage> messages;
  final List<StoryVersion> versions;
  String? pendingAudio; // 还没整理成文字的录音，方便重试，不丢
  int pendingDurationMs;
  final List<String> unheardAudio; // 没识别出文字的录音，也保留
  DateTime updatedAt;

  StorySession({
    required this.id,
    required this.narrator,
    this.stage = Stage.warmup,
    this.interviewDone = false,
    List<ChatMessage>? messages,
    List<StoryVersion>? versions,
    this.pendingAudio,
    this.pendingDurationMs = 0,
    List<String>? unheardAudio,
    DateTime? updatedAt,
  })  : messages = messages ?? [],
        unheardAudio = unheardAudio ?? [],
        versions = versions ?? [],
        updatedAt = updatedAt ?? DateTime.now();

  int get answersInStage => messages.where((m) => m.isUser && m.stage == stage).length;
  List<ChatMessage> get answers => messages.where((m) => m.isUser).toList();
  int get userAnswers => answers.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'narrator': narrator,
        'stage': stage.name,
        'interviewDone': interviewDone,
        'messages': messages.map((m) => m.toJson()).toList(),
        'versions': versions.map((v) => v.toJson()).toList(),
        'pendingAudio': pendingAudio,
        'pendingDurationMs': pendingDurationMs,
        'unheardAudio': unheardAudio,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory StorySession.fromJson(Map<String, dynamic> j) {
    final versions = (j['versions'] as List? ?? [])
        .map((e) => StoryVersion.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    // 第一版 App 只存了一个 story 字段，迁移成“早期版本”
    final legacy = j['story'] as String?;
    if (versions.isEmpty && legacy != null && legacy.trim().isNotEmpty) {
      versions.add(StoryVersion(id: 'legacy', kind: StoryKind.legacy, text: legacy));
    }
    return StorySession(
      id: j['id'] as String,
      narrator: j['narrator'] as String? ?? '',
      stage: StageInfo.fromKey(j['stage'] as String?),
      interviewDone: j['interviewDone'] as bool? ?? false,
      messages: (j['messages'] as List? ?? [])
          .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      versions: versions,
      pendingAudio: j['pendingAudio'] as String?,
      pendingDurationMs: (j['pendingDurationMs'] as num?)?.toInt() ?? 0,
      unheardAudio: (j['unheardAudio'] as List? ?? []).cast<String>(),
      updatedAt: DateTime.tryParse(j['updatedAt'] as String? ?? ''),
    );
  }
}
