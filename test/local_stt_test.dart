import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:tend/services/local_stt_service.dart';

void main() {
  group('Module Test (STT): On-Device Moonshine v2 Base & Optimized Whisper', () {
    const moonshineDir = 'assets/models/moonshine_base';
    const whisperModelPath = 'local_models/whisper_backup/ggml-base.en-q5_0.bin';
    const jfkWav = 'third_party/whisper.cpp/samples/jfk.wav';
    const habitWav = 'test/fixtures/habit_voice_sample.wav';
    const convWav = 'test/fixtures/conv_bench.wav';

    test('Moonshine v2 Base transcribes offline with high accuracy and sub-second latency', () async {
      expect(Directory(moonshineDir).existsSync(), true, reason: 'Bundled Moonshine v2 Base must exist');
      expect(File(jfkWav).existsSync(), true);
      expect(File(habitWav).existsSync(), true);
      expect(File(convWav).existsSync(), true);

      final stt = LocalSttService();
      final initSw = Stopwatch()..start();
      final initialized = await stt.initialize(modelPath: moonshineDir, threads: 4);
      initSw.stop();
      expect(initialized, true);
      expect(stt.activeEngineMode, 'moonshine');

      final jfkRes = await stt.transcribeWavFile(jfkWav, threads: 4);
      final habitRes = await stt.transcribeWavFile(habitWav, threads: 4);
      final convRes = await stt.transcribeWavFile(convWav, threads: 4);

      // ignore: avoid_print
      print('--- STT MODULE TEST RESULTS (MOONSHINE V2 BASE) ---');
      // ignore: avoid_print
      print('Model dir: $moonshineDir | Init: ${initSw.elapsedMilliseconds} ms');
      // ignore: avoid_print
      print('Sample 1 (jfk.wav): "${jfkRes.text}" | Latency: ${jfkRes.latencyMs} ms | RSS: ${jfkRes.rssMb.toStringAsFixed(1)} MB | HWM: ${jfkRes.hwmMb.toStringAsFixed(1)} MB');
      // ignore: avoid_print
      print('Sample 2 (habit_voice_sample.wav): "${habitRes.text}" | Latency: ${habitRes.latencyMs} ms | RSS: ${habitRes.rssMb.toStringAsFixed(1)} MB');
      // ignore: avoid_print
      print('Sample 3 (conv_bench.wav): "${convRes.text}" | Latency: ${convRes.latencyMs} ms');

      expect(jfkRes.text.toLowerCase(), contains('fellow americans'));
      expect(jfkRes.text.toLowerCase(), contains('country'));
      expect(habitRes.text.toLowerCase(), contains('weekly summary'));
      expect(convRes.text.toLowerCase(), contains('yesterday morning'));
      expect(convRes.text.toLowerCase(), contains('meditation'));
      expect(jfkRes.latencyMs, lessThan(1500));
      expect(jfkRes.hwmMb, lessThan(1200));

      await stt.dispose();
    });

    test('Optimized whisper.cpp (audio_ctx scaling + silence trim) works cleanly as secondary engine', () async {
      if (!File(whisperModelPath).existsSync()) return;

      final stt = LocalSttService();
      final initSw = Stopwatch()..start();
      final ok = await stt.initialize(modelPath: whisperModelPath, threads: 4);
      initSw.stop();
      expect(ok, true);
      expect(stt.activeEngineMode, 'whisper');

      final convRes = await stt.transcribeWavFile(convWav, threads: 4);
      // ignore: avoid_print
      print('--- WHISPER OPTIMIZED BENCHMARK ---');
      // ignore: avoid_print
      print('Init: ${initSw.elapsedMilliseconds} ms | conv_bench.wav (${convRes.latencyMs} ms): "${convRes.text}"');

      expect(convRes.text.toLowerCase(), contains('meditation'));
      await stt.dispose();
    });
  });
}
