import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../models/coach_action.dart';
import '../models/coach_message.dart';
import '../models/habit.dart';
import 'local_llm_service.dart';
import 'model_catalog_service.dart';

enum AiProvider {
  localLlm,
  onDeviceHeuristic,
}

class GeminiCoachService {
  final LocalLlmService localLlmService;

  AiProvider activeProvider = AiProvider.localLlm;
  String? lastError;
  String _lastUsedModel = 'SmolLM2-1.7B (Local)';
  int lastLatencyMs = 0;
  int lastTokensGenerated = 0;
  double lastRssMb = 0.0;
  double lastHwmMb = 0.0;
  bool _attemptedAutoInit = false;

  GeminiCoachService({
    LocalLlmService? localLlmService,
    this.activeProvider = AiProvider.localLlm,
  }) : localLlmService = localLlmService ?? LocalLlmService.shared;

  String get activeModelLabel => _lastUsedModel;
  bool get isLocalLlmLoaded => localLlmService.isInitialized;
  bool get isOfflinePrivacyVerified => true;

  void setProvider(AiProvider provider) {
    activeProvider = provider;
  }

  void clearError() {
    lastError = null;
  }

  Future<bool> initializeLocalEngine({String? explicitModelPath}) async {
    try {
      final ok = await localLlmService.initialize(
        modelPath: explicitModelPath,
        nCtx: 1024,
        nThreads: 4,
      );
      if (ok) {
        _lastUsedModel = _friendlyLlmLabel(localLlmService.loadedModelPath);
        lastError = null;
      } else {
        _lastUsedModel = 'On-Device Heuristic';
      }
      _attemptedAutoInit = true;
      return ok;
    } catch (e) {
      _attemptedAutoInit = true;
      lastError = 'Local LLM load notice: $e';
      _lastUsedModel = 'On-Device Heuristic';
      return false;
    }
  }

  static String _friendlyLlmLabel(String? path) {
    if (path != null && path.isNotEmpty) {
      final fileName = path.split(RegExp(r'[/\\]')).last;
      for (final spec in ModelCatalogService.llmCatalog) {
        if (spec.files.any((f) => f.relativePath == fileName)) {
          return '${spec.name} (${spec.quantization})';
        }
      }
      return fileName;
    }
    return 'Local GGUF Model';
  }

  static Map<String, dynamic>? cleanAndParseJson(String raw) {
    String clean = raw.trim();
    if (clean.startsWith('```json')) {
      clean = clean.substring(7);
    } else if (clean.startsWith('```')) {
      clean = clean.substring(3);
    }
    if (clean.endsWith('```')) {
      clean = clean.substring(0, clean.length - 3);
    }
    clean = clean.trim();

    final firstBrace = clean.indexOf('{');
    final lastBrace = clean.lastIndexOf('}');
    if (firstBrace != -1 && lastBrace != -1 && lastBrace >= firstBrace) {
      clean = clean.substring(firstBrace, lastBrace + 1);
    }

    try {
      return jsonDecode(clean) as Map<String, dynamic>;
    } catch (e) {
      try {
        final sanitized = clean.replaceAll(RegExp(r',\s*([}\]])'), r'$1');
        return jsonDecode(sanitized) as Map<String, dynamic>;
      } catch (_) {
        debugPrint('Error parsing JSON from local LLM: $e\nRaw was: $raw');
        return null;
      }
    }
  }

  Future<CoachMessage> generateAdvice({
    required String userPrompt,
    required Map<String, dynamic> contextData,
  }) async {
    lastError = null;

    if (activeProvider == AiProvider.localLlm) {
      if (!localLlmService.isInitialized && !_attemptedAutoInit) {
        await initializeLocalEngine();
      }

      if (localLlmService.isInitialized) {
        final localReply = await _runLocalLlmInference(
          userPrompt: userPrompt,
          contextData: contextData,
        );
        if (localReply != null) {
          return localReply;
        }
      }
    }

    // Strictly offline on-device deterministic fallback (zero network requests)
    _lastUsedModel = 'On-Device Heuristic';
    final sw = Stopwatch()..start();
    final fallback = _generateDeterministicAnalysis(
      userPrompt: userPrompt,
      contextData: contextData,
    );
    sw.stop();
    lastLatencyMs = sw.elapsedMilliseconds;
    lastTokensGenerated = 0;
    return fallback;
  }

  Future<CoachMessage?> _runLocalLlmInference({
    required String userPrompt,
    required Map<String, dynamic> contextData,
  }) async {
    try {
      final compactContext = _buildCompactContext(contextData);

      const systemPrompt = '''
You are Tend, a calm mindful habit coach (wabi-sabi philosophy).
Reply ONLY as a JSON object matching:
{
  "message": "Concise, warm 1-2 paragraph advice grounded in the user's metrics.",
  "weekly_summary": {
    "completion_rate": "XX%",
    "highlight": "Observed strength",
    "growth_area": "Gentle focus area"
  },
  "suggested_action": {
    "type": "create_habit" or "none",
    "title": "Short habit title if type is create_habit",
    "description": "Under 50 chars",
    "frequency_type": "daily",
    "reason": "Brief grounded reason"
  }
}''';

      final formattedUser =
          'Habits Context: $compactContext\nUser Question: $userPrompt';

      final result = await localLlmService.generate(
        systemPrompt: systemPrompt,
        userPrompt: formattedUser,
        grammar: LocalLlmService.jsonObjectGbnf,
        maxTokens: 220,
        temperature: 0.2,
      );

      _lastUsedModel = _friendlyLlmLabel(localLlmService.loadedModelPath);
      lastLatencyMs = result.latencyMs;
      lastTokensGenerated = result.tokensGenerated;
      lastRssMb = result.rssMb;
      lastHwmMb = result.hwmMb;

      final parsed = cleanAndParseJson(result.text);
      if (parsed != null && (parsed['message'] as String? ?? '').trim().isNotEmpty) {
        return _buildMessageFromJson(parsed);
      }

      if (result.text.trim().isNotEmpty) {
        return CoachMessage(
          id: 'coach_${DateTime.now().millisecondsSinceEpoch}',
          sender: CoachSender.coach,
          text: result.text.trim(),
          timestamp: DateTime.now(),
        );
      }
      return null;
    } catch (e) {
      lastError = 'Local LLM inference error: $e';
      debugPrint(lastError);
      return null;
    }
  }

  String _buildCompactContext(Map<String, dynamic> contextData) {
    final habits = ((contextData['active_habits'] as List<dynamic>?) ?? [])
        .take(5)
        .map((h) {
      final map = h as Map<String, dynamic>;
      return '${map['title']}(streak=${map['current_streak'] ?? 0})';
    }).join(', ');

    final pct = contextData['weekly_completion_percentage'] ?? 0;
    final topStreak = contextData['top_streak'] ?? 0;
    final mood = contextData['today_mood'] ?? 'Steady';
    final energy = contextData['today_energy'] ?? 'Gentle';

    return jsonEncode({
      'habits': habits.isEmpty ? 'none' : habits,
      'weekly_pct': '$pct%',
      'top_streak': topStreak,
      'mood': mood,
      'energy': energy,
    });
  }

  CoachMessage _buildMessageFromJson(Map<String, dynamic> json) {
    final now = DateTime.now();
    final messageText =
        json['message'] as String? ?? 'Here are my observations based on your rhythm data.';
    final weeklySummary = json['weekly_summary'] is Map<String, dynamic>
        ? json['weekly_summary'] as Map<String, dynamic>
        : null;

    CoachAction? action;
    final actionJson = json['suggested_action'];
    if (actionJson is Map<String, dynamic>) {
      final typeStr = actionJson['type'] as String? ?? 'none';
      if (typeStr == 'create_habit' ||
          typeStr == 'modify_habit' ||
          typeStr == 'createHabit' ||
          typeStr == 'modifyHabit') {
        action = CoachAction.fromJson(actionJson);
      }
    }

    return CoachMessage(
      id: 'coach_${now.millisecondsSinceEpoch}',
      sender: CoachSender.coach,
      text: messageText,
      timestamp: now,
      action: action,
      metricsSummary: weeklySummary,
    );
  }

  CoachMessage _generateDeterministicAnalysis({
    required String userPrompt,
    required Map<String, dynamic> contextData,
  }) {
    final now = DateTime.now();
    final activeHabits = (contextData['active_habits'] as List<dynamic>?) ?? [];
    final weeklyAdherence = contextData['weekly_completion_percentage'] as num? ?? 0;
    final currentStreak = contextData['top_streak'] as num? ?? 0;
    final recentMood = contextData['today_mood'] as String? ?? 'Steady';
    final recentEnergy = contextData['today_energy'] as String? ?? 'Gentle';

    final lower = userPrompt.toLowerCase();
    String message = '';
    Map<String, dynamic>? weeklySummary;
    CoachAction? suggestedAction;

    if (lower.contains('week') || lower.contains('summary') || lower.contains('progress')) {
      final habitCount = activeHabits.length;
      message =
          'Looking across your rhythm ledger for the past 7 days, your overall completion rate is $weeklyAdherence% across $habitCount active rhythms.\n\n'
          'Your longest continuous rhythm streak currently stands at $currentStreak days. Today your inner climate was checked in as $recentMood with $recentEnergy energy.\n\n'
          'Remember: tending to a habit is not about perfection, but returning to center when life creates turbulence.';

      weeklySummary = {
        'completion_rate': '$weeklyAdherence%',
        'highlight': currentStreak > 0
            ? '$currentStreak-day streak active'
            : 'Steady rhythm foundation',
        'growth_area': weeklyAdherence < 70 ? 'Midweek consistency' : 'Sustaining evening rest',
      };

      if (habitCount < 3) {
        suggestedAction = CoachAction(
          id: 'sug_${now.millisecondsSinceEpoch}',
          type: CoachActionType.createHabit,
          title: 'Evening stillness',
          description: '5 minutes of quiet breathwork before sleep',
          frequencyType: HabitFrequencyType.daily,
          targetWeekdays: const [1, 2, 3, 4, 5, 6, 7],
          colorHex: '#55614E',
          reason:
              'Adding an evening unwinding anchor complements your morning rhythms and nurtures restful sleep.',
        );
      }
    } else if (lower.contains('new') ||
        lower.contains('suggest') ||
        lower.contains('create') ||
        lower.contains('routine')) {
      message =
          'Based on your current patterns and $recentEnergy energy level, I recommend anchoring a light, restorative practice rather than adding heavy tasks.\n\n'
          'A sustainable rhythm should feel small enough that missing it feels harder than doing it.';

      suggestedAction = CoachAction(
        id: 'sug_${now.millisecondsSinceEpoch}',
        type: CoachActionType.createHabit,
        title: 'Midday breath',
        description: '3 conscious deep breaths between tasks',
        frequencyType: HabitFrequencyType.weekdays,
        targetWeekdays: const [1, 2, 3, 4, 5],
        colorHex: '#744127',
        reason:
            'A short workday anchor helps release accumulated screen tension and resets cognitive focus.',
      );
    } else if (lower.contains('struggle') ||
        lower.contains('miss') ||
        lower.contains('fail') ||
        lower.contains('hard') ||
        lower.contains('why')) {
      message =
          'When a rhythm falls off, it is rarely a failure of will — it is almost always friction in the transition or an oversized expectation.\n\n'
          'Check your daily context: on days when your energy is $recentEnergy, high-friction habits naturally feel overwhelming. Shrink the habit scope to a 2-minute version on low-energy days.';

      if (activeHabits.isNotEmpty) {
        final first = activeHabits.first as Map<String, dynamic>;
        suggestedAction = CoachAction(
          id: 'sug_${now.millisecondsSinceEpoch}',
          type: CoachActionType.modifyHabit,
          targetHabitId: first['id'] as String?,
          title: first['title'] as String? ?? 'Rhythm',
          description: 'Scaled to 2 mindful minutes',
          frequencyType: HabitFrequencyType.daily,
          targetWeekdays: const [1, 2, 3, 4, 5, 6, 7],
          colorHex: first['color_hex'] as String? ?? '#744127',
          reason:
              'Reducing the scope prevents broken streaks and preserves mental momentum on low-energy days.',
        );
      }
    } else {
      message =
          'I have reviewed your active rhythms and consistency ledger. You currently maintain ${activeHabits.length} daily rhythms with a $weeklyAdherence% completion rate.\n\n'
          'What part of your daily flow would you like to explore together? We can review weekly consistency, adjust an existing habit, or explore adding a focused new rhythm.';
    }

    return CoachMessage(
      id: 'coach_${now.millisecondsSinceEpoch}',
      sender: CoachSender.coach,
      text: message,
      timestamp: now,
      action: suggestedAction,
      metricsSummary: weeklySummary,
    );
  }
}
