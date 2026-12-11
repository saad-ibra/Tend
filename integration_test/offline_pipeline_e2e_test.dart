import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tend/main.dart' as app;
import 'package:tend/services/local_llm_service.dart';
import 'package:tend/services/local_stt_service.dart';
import 'package:tend/widgets/tend_voice_button.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('E2E Offline Pipeline (Airplane Mode): WAV -> whisper.cpp -> llama.cpp -> UI',
      (WidgetTester tester) async {
    debugPrint('[E2E] Step 1: Launching TendApp offline...');
    app.main();
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    if (find.text('Welcome to Tend').evaluate().isNotEmpty) {
      debugPrint('[E2E] Step 1b: Completing first-launch name onboarding...');
      await tester.enterText(find.byType(TextField), 'Saad');
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('Begin my rhythm'));
      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
    }

    debugPrint('[E2E] Step 2: Navigating to CoachScreen via center button...');
    expect(find.byType(TendVoiceButton), findsWidgets);
    await tester.tap(find.byType(TendVoiceButton).first);
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('Ask your coach anything about your habits...'), findsOneWidget);

    debugPrint('[E2E] Step 3: Initializing Moonshine v2 Base STT...');
    final stt = LocalSttService.shared;
    final sttInitSw = Stopwatch()..start();
    final sttOk = await stt.initialize();
    sttInitSw.stop();
    expect(sttOk, true);

    const deviceWavCandidates = [
      '/storage/emulated/0/Android/data/com.tend.tend/files/habit_voice_sample.wav',
      '/data/user/0/com.tend.tend/files/habit_voice_sample.wav',
    ];
    final wavPath = deviceWavCandidates.firstWhere(
      (p) => File(p).existsSync(),
      orElse: () => throw StateError('No pushed WAV fixture found on device'),
    );

    debugPrint('[E2E] Step 4: Transcribing WAV offline ($wavPath) + LLM transcript cleanup...');
    final sttRes = await stt.transcribeWavFile(wavPath, threads: 4, refineWithLlm: true);
    debugPrint('[E2E] Raw Whisper (${sttRes.latencyMs} ms): "${sttRes.rawText}"');
    debugPrint('[E2E] Refined by LLM=${sttRes.refinedByLlm} (${sttRes.refinementLatencyMs} ms): "${sttRes.text}"');
    expect(sttRes.text.trim().isNotEmpty, true);
    expect(sttRes.refinedByLlm, true, reason: 'Initial transcript should be polished by local LLM');

    debugPrint('[E2E] Step 5: Sending STT transcript to local llama.cpp Coach...');
    final inputField = find.byType(TextField);
    await tester.enterText(inputField, sttRes.text);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pump(const Duration(milliseconds: 200));

    final llmSw = Stopwatch()..start();
    bool renderedReply = false;
    for (int i = 0; i < 180; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      if (LocalLlmService.shared.isInitialized &&
          find.textContaining('LLM ').evaluate().isNotEmpty &&
          find.text('Coach is reflecting...').evaluate().isEmpty) {
        renderedReply = true;
        break;
      }
    }
    llmSw.stop();
    debugPrint('[E2E] Step 6: Coach LLM reply rendered=$renderedReply in ${llmSw.elapsedMilliseconds} ms');
    expect(renderedReply, true, reason: 'Coach should finish local LLM generation and render reply');

    const sysChannel = MethodChannel('com.tend.tend/system');
    final memStats = await sysChannel.invokeMapMethod<String, dynamic>('getMemoryStats');
    final rssMb = ((memStats?['rssBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
    final hwmMb = ((memStats?['hwmBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
    final availMb = ((memStats?['availDeviceRamBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
    final abi = memStats?['abi'] ?? 'unknown';

    final replyBubbles = tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
    final renderedCoachReply = replyBubbles.isNotEmpty ? (replyBubbles.last.data ?? '') : '';

    debugPrint('=== ANDROID E2E OFFLINE PIPELINE RESULTS ===');
    debugPrint('Device ABI: $abi | Avail Device RAM: ${availMb.toStringAsFixed(0)} MB');
    debugPrint('STT Init: ${sttInitSw.elapsedMilliseconds} ms | STT Transcribe: ${sttRes.latencyMs} ms | LLM Refine: ${sttRes.refinementLatencyMs} ms (usedLlm=${sttRes.refinedByLlm})');
    debugPrint('Raw Transcript: "${sttRes.rawText}"');
    debugPrint('Cleaned Transcript: "${sttRes.text}"');
    debugPrint('LLM End-to-End Latency: ${llmSw.elapsedMilliseconds} ms');
    debugPrint('Coach Reply Rendered: "$renderedCoachReply"');
    debugPrint('Process Peak HWM: ${hwmMb.toStringAsFixed(1)} MB | Current RSS: ${rssMb.toStringAsFixed(1)} MB');

    expect(hwmMb, lessThan(2560.0));
  });
}
