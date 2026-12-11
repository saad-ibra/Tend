import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tend/services/local_llm_service.dart';

void main() {
  group('Module Test (LLM): On-Device llama.cpp (Q4_K_M)', () {
    const modelPath = 'local_models/SmolLM2-1.7B-Instruct-Q4_K_M.gguf';

    test('Generates tokens offline from prompt and maintains stable memory across turns', () async {
      expect(File(modelPath).existsSync(), true, reason: 'Quantized Q4_K_M GGUF model must exist');

      final llm = LocalLlmService();
      final initSw = Stopwatch()..start();
      final ok = await llm.initialize(modelPath: modelPath, nCtx: 1024, nThreads: 4);
      initSw.stop();
      expect(ok, true);

      // Turn 1: Habit coaching JSON-oriented prompt with GBNF JSON grammar constraint
      const systemPrompt =
          'You are Tend, a calm mindful habit coach. Respond concisely in valid JSON with keys "message" and "suggestion".';
      final turn1 = await llm.generate(
        systemPrompt: systemPrompt,
        userPrompt:
            'My morning meditation streak is 5 days and weekly completion is 80%. Give a brief encouraging observation.',
        grammar: LocalLlmService.jsonObjectGbnf,
        maxTokens: 200,
        temperature: 0.2,
      );

      // Turn 2: Second turn
      final turn2 = await llm.generate(
        systemPrompt: systemPrompt,
        userPrompt: 'Suggest one 5-minute evening wind-down habit concisely.',
        grammar: LocalLlmService.jsonObjectGbnf,
        maxTokens: 200,
        temperature: 0.2,
      );

      // Turn 3: Third turn to verify post-warmup steady-state memory stability
      final turn3 = await llm.generate(
        systemPrompt: systemPrompt,
        userPrompt: 'What should I do on low-energy weekdays?',
        grammar: LocalLlmService.jsonObjectGbnf,
        maxTokens: 200,
        temperature: 0.2,
      );

      final parsed1 = jsonDecode(turn1.text) as Map<String, dynamic>;
      final parsed2 = jsonDecode(turn2.text) as Map<String, dynamic>;
      final parsed3 = jsonDecode(turn3.text) as Map<String, dynamic>;
      final steadyStateRssGrowthMb = turn3.rssMb - turn2.rssMb;
      final steadyStateHwmGrowthMb = turn3.hwmMb - turn2.hwmMb;

      // ignore: avoid_print
      print('--- LLM MODULE TEST RESULTS ---');
      // ignore: avoid_print
      print('Model: $modelPath (${(File(modelPath).lengthSync() / (1024 * 1024)).toStringAsFixed(1)} MB) [${llm.modelDescription}]');
      // ignore: avoid_print
      print('Init time: ${initSw.elapsedMilliseconds} ms');
      // ignore: avoid_print
      print('Turn 1: ${turn1.tokensGenerated} tokens in ${turn1.latencyMs} ms (${turn1.tokensPerSecond.toStringAsFixed(1)} tok/s) | RSS: ${turn1.rssMb.toStringAsFixed(1)} MB | HWM: ${turn1.hwmMb.toStringAsFixed(1)} MB');
      // ignore: avoid_print
      print('Turn 1 JSON: $parsed1');
      // ignore: avoid_print
      print('Turn 2: ${turn2.tokensGenerated} tokens in ${turn2.latencyMs} ms (${turn2.tokensPerSecond.toStringAsFixed(1)} tok/s) | RSS: ${turn2.rssMb.toStringAsFixed(1)} MB | HWM: ${turn2.hwmMb.toStringAsFixed(1)} MB');
      // ignore: avoid_print
      print('Turn 2 JSON: $parsed2');
      // ignore: avoid_print
      print('Turn 3: ${turn3.tokensGenerated} tokens in ${turn3.latencyMs} ms (${turn3.tokensPerSecond.toStringAsFixed(1)} tok/s) | RSS: ${turn3.rssMb.toStringAsFixed(1)} MB | HWM: ${turn3.hwmMb.toStringAsFixed(1)} MB');
      // ignore: avoid_print
      print('Turn 3 JSON: $parsed3');
      // ignore: avoid_print
      print('Steady-State RSS Growth (Turn 2 -> Turn 3): ${steadyStateRssGrowthMb.toStringAsFixed(2)} MB | Peak HWM Growth (Turn 2 -> Turn 3): ${steadyStateHwmGrowthMb.toStringAsFixed(2)} MB');

      expect(turn1.tokensGenerated, greaterThan(5));
      expect(parsed1['message'], isA<String>());
      expect(turn2.tokensGenerated, greaterThan(5));
      expect(parsed2['message'], isA<String>());
      expect(turn3.tokensGenerated, greaterThan(5));
      expect(parsed3['message'], isA<String>());

      // Strict peak memory constraint: safely under 2.5 GB (2560 MB)
      expect(turn3.hwmMb, lessThan(2560.0));
      // Steady-state peak HWM stability across turns (KV cache cleared every turn; mmap RSS fluctuates with OS cache)
      expect(steadyStateHwmGrowthMb, lessThan(50.0));
      expect(turn3.rssMb, lessThanOrEqualTo(turn3.hwmMb + 1.0));

      await llm.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('refineTranscript removes fillers and fixes grammar with minor edits only', () async {
      expect(File(modelPath).existsSync(), true, reason: 'Quantized Q4_K_M GGUF model must exist');

      final llm = LocalLlmService();
      final ok = await llm.initialize(modelPath: modelPath, nCtx: 1024, nThreads: 4);
      expect(ok, true);

      const messy1 =
          'um so yesterday i uh went for a walk you know and like felt way calmer basically';
      const messy2 =
          'uh i basically missed my morning meditation today ah because i woke up late i mean it happens';

      final res1 = await llm.refineTranscript(messy1);
      final res2 = await llm.refineTranscript(messy2);

      // ignore: avoid_print
      print('--- LLM TRANSCRIPT REFINEMENT RESULTS ---');
      // ignore: avoid_print
      print('Sample 1 (${res1.latencyMs} ms, usedLlm=${res1.usedLlm}): "${res1.rawText}" -> "${res1.text}"');
      // ignore: avoid_print
      print('Sample 2 (${res2.latencyMs} ms, usedLlm=${res2.usedLlm}): "${res2.rawText}" -> "${res2.text}"');

      expect(res1.usedLlm, true);
      expect(res1.text.toLowerCase(), isNot(contains(' um ')));
      expect(res1.text.toLowerCase(), isNot(contains(' uh ')));
      expect(res1.text.toLowerCase(), contains('walk'));
      expect(res1.text.toLowerCase(), contains('calmer'));

      expect(res2.usedLlm, true);
      expect(res2.text.toLowerCase(), contains('missed'));
      expect(res2.text.toLowerCase(), contains('meditation'));

      await llm.dispose();
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('Faithfulness guardrail rejects off-topic rewrites and deterministic cleanup strips fillers', () {
      expect(
        LocalLlmService.isFaithfulTranscriptEdit(
          'um yesterday i went for a run you know and felt great',
          'Yesterday I went for a run and felt great.',
        ),
        true,
      );
      expect(
        LocalLlmService.isFaithfulTranscriptEdit(
          'um i missed my run today because it rained',
          'Sure! Here are three tips to stay motivated when it rains outside.',
        ),
        false,
      );
      expect(
        LocalLlmService.cleanFillersDeterministically(
          'um so yesterday i uh went to the park you know',
        ),
        'So yesterday I went to the park.',
      );
    });
  });
}
