import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tend/controllers/checkin_controller.dart';
import 'package:tend/controllers/coach_controller.dart';
import 'package:tend/controllers/habit_controller.dart';
import 'package:tend/models/coach_message.dart';
import 'package:tend/repositories/local_checkin_repository.dart';
import 'package:tend/repositories/local_coach_repository.dart';
import 'package:tend/repositories/local_habit_repository.dart';
import 'package:tend/screens/coach_screen.dart';
import 'package:tend/services/gemini_coach_service.dart';
import 'package:tend/services/local_stt_service.dart';
import 'package:tend/services/model_catalog_service.dart';
import 'package:tend/services/user_profile_service.dart';
import 'package:tend/widgets/tend_live_waveform.dart';

class _FakeVoiceSttService extends LocalSttService {
  int startCount = 0;
  int stopCount = 0;
  int cancelCount = 0;

  @override
  bool get isInitialized => true;

  @override
  String get activeEngineLabel => 'Moonshine v2 Base';

  @override
  Future<bool> initialize({String? modelPath, String? modelId, int threads = 4}) async => true;

  @override
  Future<bool> startRecording({ValueChanged<double>? onSoundLevel}) async {
    startCount++;
    onSoundLevel?.call(0.55);
    return true;
  }

  @override
  Future<void> cancelRecording() async {
    cancelCount++;
  }

  @override
  Future<SttTranscriptionResult> stopAndTranscribe({
    int threads = 4,
    bool? refineWithLlm,
    VoidCallback? onRefining,
  }) async {
    stopCount++;
    onRefining?.call();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    return const SttTranscriptionResult(
      text: 'Summarize my morning habits cleanly.',
      rawText: 'um summarize my morning habits cleanly',
      latencyMs: 180,
      refinementLatencyMs: 90,
      refinedByLlm: true,
      engineLabel: 'Moonshine v2 Base',
      rssBytes: 256 * 1024 * 1024,
      hwmBytes: 300 * 1024 * 1024,
    );
  }
}

void main() {
  setUp(() {
    UserProfileService.shared.resetForTest();
    SharedPreferences.setMockInitialValues({});
  });

  group('ModelCatalogService Tests', () {
    test('LLM catalog has default SmolLM2 plus top curated mobile options', () {
      const llms = ModelCatalogService.llmCatalog;
      expect(llms.length, greaterThanOrEqualTo(5));
      final defaults = llms.where((m) => m.isDefault).toList();
      expect(defaults.length, 1);
      expect(defaults.first.id, ModelCatalogService.defaultLlmId);

      final ids = llms.map((m) => m.id).toSet();
      expect(ids, containsAll(['smollm2-1.7b', 'qwen3-1.7b', 'gemma-3-1b', 'llama-3.2-1b', 'qwen3-0.6b']));
      for (final m in llms) {
        expect(m.files, isNotEmpty);
        expect(m.files.first.url, startsWith('https://huggingface.co/'));
      }
    });

    test('STT catalog defaults to bundled Moonshine v2 Base with optional Whisper/Tiny choices', () {
      const stts = ModelCatalogService.sttCatalog;
      expect(stts.length, greaterThanOrEqualTo(3));
      final bundled = stts.where((m) => m.isBundledAsset).toList();
      expect(bundled.length, 1);
      expect(bundled.first.id, ModelCatalogService.defaultSttId);
    });
  });

  group('CoachScreen Voice Waveform & Send-While-Recording Tests', () {
    testWidgets('Tapping Send while recording stops mic, shows waveform beforehand, and sends transcript',
        (WidgetTester tester) async {
      final habitRepo = LocalHabitRepository();
      final habitCtrl = HabitController(repository: habitRepo);
      await habitCtrl.load();

      final checkInCtrl = CheckInController(repository: LocalCheckInRepository());
      await checkInCtrl.loadCheckIns();

      final coachService = GeminiCoachService(activeProvider: AiProvider.onDeviceHeuristic);
      final coachCtrl = CoachController(
        repository: LocalCoachRepository(),
        coachService: coachService,
        habitController: habitCtrl,
        checkInController: checkInCtrl,
      );

      final fakeStt = _FakeVoiceSttService();

      await tester.pumpWidget(
        MaterialApp(
          home: CoachScreen(
            controller: coachCtrl,
            sttService: fakeStt,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // 1. Tap mic to start recording -> waveform appears
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));

      expect(fakeStt.startCount, 1);
      expect(find.byType(TendLiveWaveform), findsOneWidget);
      expect(find.byType(TendPulsingDot), findsOneWidget);

      // 2. Tap Send arrow WHILE recording -> stops, transcribes, sends!
      await tester.tap(find.byTooltip('Stop & send now'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));

      expect(fakeStt.stopCount, 1);
      expect(find.byType(TendLiveWaveform), findsNothing);
      expect(
        coachCtrl.messages.any((CoachMessage m) =>
            m.sender == CoachSender.user &&
            m.text.contains('Summarize my morning habits cleanly.')),
        true,
      );

      // 3. Start recording again and tap Cancel -> discards cleanly
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(TendLiveWaveform), findsOneWidget);

      await tester.tap(find.byTooltip('Cancel recording'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(fakeStt.cancelCount, 1);
      expect(find.byType(TendLiveWaveform), findsNothing);
    });

    testWidgets('CoachScreen text field expands vertically for multi-line messages',
        (WidgetTester tester) async {
      final habitCtrl = HabitController(repository: LocalHabitRepository());
      await habitCtrl.load();
      final checkInCtrl = CheckInController(repository: LocalCheckInRepository());
      await checkInCtrl.loadCheckIns();
      final coachCtrl = CoachController(
        repository: LocalCoachRepository(),
        coachService: GeminiCoachService(activeProvider: AiProvider.onDeviceHeuristic),
        habitController: habitCtrl,
        checkInController: checkInCtrl,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CoachScreen(
            controller: coachCtrl,
            sttService: _FakeVoiceSttService(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final tfFinder = find.byType(TextField);
      final singleLineHeight = tester.getSize(tfFinder).height;

      await tester.enterText(
        tfFinder,
        'Line one of my habit reflection.\nLine two explaining why evening journaling helps.\nLine three asking for a gentle plan.',
      );
      await tester.pump(const Duration(milliseconds: 200));

      final multiLineHeight = tester.getSize(tfFinder).height;
      expect(multiLineHeight, greaterThan(singleLineHeight));
      final tf = tester.widget<TextField>(tfFinder);
      expect(tf.minLines, 1);
      expect(tf.maxLines, 6);
    });
  });

  group('UserProfileService Settings & Greeting Tests', () {
    test('Direct transcript is default (refineTranscriptWithLlm = false) and settings persist',
        () async {
      await UserProfileService.shared.load();
      expect(UserProfileService.shared.refineTranscriptWithLlm, false);
      expect(UserProfileService.shared.hasCustomName, false);
      expect(UserProfileService.shared.greetingFor(DateTime(2026, 1, 1, 9)), 'Good morning, Friend');
      expect(UserProfileService.shared.greetingFor(DateTime(2026, 1, 1, 14)), 'Good afternoon, Friend');
      expect(UserProfileService.shared.greetingFor(DateTime(2026, 1, 1, 20)), 'Good evening, Friend');

      await UserProfileService.shared.setUserName('Amina Khan');
      await UserProfileService.shared.setRefineTranscriptWithLlm(true);
      expect(UserProfileService.shared.displayName, 'Amina Khan');
      expect(UserProfileService.shared.firstName, 'Amina');
      expect(UserProfileService.shared.initials, 'AK');
      expect(UserProfileService.shared.greetingFor(DateTime(2026, 1, 1, 9)), 'Good morning, Amina');
      expect(UserProfileService.shared.refineTranscriptWithLlm, true);
    });
  });
}
