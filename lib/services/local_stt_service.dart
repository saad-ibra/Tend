import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'local_llm_service.dart';
import 'model_catalog_service.dart';
import 'native_ai_bindings.dart';
import 'user_profile_service.dart';

class SttTranscriptionResult {
  final String text;
  final String rawText;
  final int latencyMs;
  final int refinementLatencyMs;
  final bool refinedByLlm;
  final String engineLabel;
  final int rssBytes;
  final int hwmBytes;

  const SttTranscriptionResult({
    required this.text,
    String? rawText,
    required this.latencyMs,
    this.refinementLatencyMs = 0,
    this.refinedByLlm = false,
    this.engineLabel = 'Moonshine v2 Base',
    required this.rssBytes,
    required this.hwmBytes,
  }) : rawText = rawText ?? text;

  double get rssMb => rssBytes > 0 ? rssBytes / (1024 * 1024) : 0.0;
  double get hwmMb => hwmBytes > 0 ? hwmBytes / (1024 * 1024) : 0.0;
}

class _SttWorkerRequest {
  final String type;
  final String? engineMode; // 'moonshine' | 'whisper'
  final String? modelPath;
  final String? wavPath;
  final int threads;
  final String? sherpaLibDir;
  final SendPort replyPort;

  const _SttWorkerRequest({
    required this.type,
    this.engineMode,
    this.modelPath,
    this.wavPath,
    this.threads = 4,
    this.sherpaLibDir,
    required this.replyPort,
  });
}

/// 100% on-device Speech-to-Text engine.
/// Defaults to Moonshine v2 Base ONNX (.ort) via sherpa_onnx (~5x faster than Whisper
/// on mobile CPUs with variable-length attention and native punctuation), while
/// preserving whisper.cpp (GGML with VAD silence trimming & dynamic audio_ctx)
/// for selectable downloadable Whisper models in Profile.
class LocalSttService {
  static final LocalSttService shared = LocalSttService();
  static const String moonshineAssetDir = 'assets/models/moonshine_base';
  static const List<String> _moonshineBaseFiles = [
    'encoder_model.ort',
    'decoder_model_merged.ort',
    'tokens.txt',
  ];
  static const MethodChannel _audioChannel = MethodChannel('com.tend.tend/audio');
  static const EventChannel _audioLevelChannel = EventChannel('com.tend.tend/audio_level');

  final LocalLlmService? llmService;

  LocalSttService({this.llmService});

  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  String? _loadedModelPath;
  String _activeModelId = ModelCatalogService.defaultSttId;
  String _activeEngineLabel = 'Moonshine v2 Base';
  String _activeEngineMode = 'moonshine';
  bool _isInitialized = false;
  bool _isRecording = false;
  StreamSubscription<dynamic>? _levelSub;

  bool get isInitialized => _isInitialized;
  bool get isRecording => _isRecording;
  String? get loadedModelPath => _loadedModelPath;
  String get activeModelId => _activeModelId;
  String get activeEngineLabel => _activeEngineLabel;
  String get activeEngineMode => _activeEngineMode;

  static String? _findSherpaMacLibDir() {
    if (!Platform.isMacOS) return null;
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    final pubHosted = Directory('$home/.pub-cache/hosted/pub.dev');
    if (!pubHosted.existsSync()) return null;
    try {
      for (final entry in pubHosted.listSync()) {
        if (entry is Directory &&
            entry.path.contains('sherpa_onnx_macos-')) {
          final macDir = Directory('${entry.path}/macos');
          if (macDir.existsSync()) return macDir.path;
        }
      }
    } catch (_) {}
    return null;
  }

  static void _workerEntry(SendPort mainSendPort) {
    final receivePort = ReceivePort();
    mainSendPort.send(receivePort.sendPort);

    NativeAiBindings? bindings;
    ffi.Pointer<ffi.Void> whisperHandle = ffi.nullptr;
    sherpa_onnx.OfflineRecognizer? moonshineRecognizer;
    bool sherpaBindingsReady = false;
    String activeMode = 'moonshine';

    void releaseActiveEngines() {
      if (moonshineRecognizer != null) {
        try {
          moonshineRecognizer!.free();
        } catch (_) {}
        moonshineRecognizer = null;
      }
      if (bindings != null && whisperHandle != ffi.nullptr) {
        try {
          bindings!.whisperFree(whisperHandle);
        } catch (_) {}
        whisperHandle = ffi.nullptr;
      }
    }

    int readRss() {
      try {
        bindings ??= NativeAiBindings.load();
        return bindings!.getProcessRssBytes();
      } catch (_) {
        return 0;
      }
    }

    int readHwm() {
      try {
        bindings ??= NativeAiBindings.load();
        return bindings!.getProcessHwmBytes();
      } catch (_) {
        return 0;
      }
    }

    receivePort.listen((dynamic message) {
      if (message is! _SttWorkerRequest) return;

      try {
        if (message.type == 'init') {
          releaseActiveEngines();
          final mode = message.engineMode ?? 'moonshine';
          final modelPath = message.modelPath!;

          if (mode == 'whisper') {
            bindings ??= NativeAiBindings.load();
            final ptr = bindings!.whisperInit(modelPath);
            if (ptr == ffi.nullptr) {
              message.replyPort.send({
                'ok': false,
                'error': 'Failed to load Whisper model at $modelPath',
              });
              return;
            }
            whisperHandle = ptr;
            activeMode = 'whisper';
            message.replyPort.send({'ok': true, 'mode': 'whisper'});
          } else {
            if (!sherpaBindingsReady) {
              sherpa_onnx.initBindings(message.sherpaLibDir);
              sherpaBindingsReady = true;
            }
            final dir = modelPath;
            final encV2 = File('$dir/encoder_model.ort');
            final decV2 = File('$dir/decoder_model_merged.ort');
            final tokensFile = File('$dir/tokens.txt');

            sherpa_onnx.OfflineMoonshineModelConfig moonshineCfg;
            if (encV2.existsSync() && decV2.existsSync()) {
              moonshineCfg = sherpa_onnx.OfflineMoonshineModelConfig(
                encoder: encV2.path,
                mergedDecoder: decV2.path,
              );
            } else {
              moonshineCfg = sherpa_onnx.OfflineMoonshineModelConfig(
                preprocessor: '$dir/preprocess.onnx',
                encoder: '$dir/encode.int8.onnx',
                uncachedDecoder: '$dir/uncached_decode.int8.onnx',
                cachedDecoder: '$dir/cached_decode.int8.onnx',
              );
            }

            final config = sherpa_onnx.OfflineRecognizerConfig(
              model: sherpa_onnx.OfflineModelConfig(
                moonshine: moonshineCfg,
                tokens: tokensFile.path,
                numThreads: message.threads,
                debug: false,
              ),
            );
            moonshineRecognizer = sherpa_onnx.OfflineRecognizer(config);
            activeMode = 'moonshine';
            message.replyPort.send({'ok': true, 'mode': 'moonshine'});
          }
        } else if (message.type == 'transcribe_wav') {
          final sw = Stopwatch()..start();
          String decodedText = '';

          if (activeMode == 'whisper') {
            if (bindings == null || whisperHandle == ffi.nullptr) {
              message.replyPort.send({
                'ok': false,
                'error': 'Whisper engine not initialized',
              });
              return;
            }
            decodedText = bindings!.whisperTranscribeWav(
              whisperHandle,
              message.wavPath!,
              threads: message.threads,
            );
          } else {
            if (moonshineRecognizer == null) {
              message.replyPort.send({
                'ok': false,
                'error': 'Moonshine recognizer not initialized',
              });
              return;
            }
            final wave = sherpa_onnx.readWave(message.wavPath!);
            final trimmedSamples = _trimWaveSilence(wave.samples, wave.sampleRate);
            final stream = moonshineRecognizer!.createStream();
            try {
              stream.acceptWaveform(
                samples: trimmedSamples,
                sampleRate: wave.sampleRate,
              );
              moonshineRecognizer!.decode(stream);
              final res = moonshineRecognizer!.getResult(stream);
              decodedText = res.text.trim();
            } finally {
              stream.free();
            }
          }

          sw.stop();
          message.replyPort.send({
            'ok': true,
            'text': decodedText,
            'latencyMs': sw.elapsedMilliseconds,
            'rssBytes': readRss(),
            'hwmBytes': readHwm(),
          });
        } else if (message.type == 'dispose') {
          releaseActiveEngines();
          message.replyPort.send({'ok': true});
          receivePort.close();
        }
      } catch (e) {
        message.replyPort.send({'ok': false, 'error': e.toString()});
      }
    });
  }

  /// Trims leading and trailing low-energy silence beyond 200ms padding
  /// so Moonshine/Whisper never waste cycles or hallucinate on empty mic tails.
  static Float32List _trimWaveSilence(Float32List samples, int sampleRate) {
    if (sampleRate <= 0 || samples.length <= sampleRate) {
      return samples;
    }
    final win = (sampleRate * 0.02).round().clamp(160, 640); // 20ms
    final pad = (sampleRate * 0.22).round(); // 220ms
    int firstActive = -1;
    int lastActive = -1;

    for (int off = 0; off + win <= samples.length; off += win) {
      double maxAbs = 0.0;
      for (int j = 0; j < win; j++) {
        final v = samples[off + j].abs();
        if (v > maxAbs) maxAbs = v;
      }
      if (maxAbs >= 0.012) {
        if (firstActive < 0) firstActive = off;
        lastActive = off + win;
      }
    }

    if (firstActive >= 0 && lastActive > firstActive) {
      final start = (firstActive - pad).clamp(0, samples.length - 1);
      final end = (lastActive + pad).clamp(start + 1, samples.length);
      if (end - start >= (sampleRate * 0.25).round()) {
        return Float32List.sublistView(samples, start, end);
      }
    }
    return samples;
  }

  Future<void> _ensureWorkerStarted() async {
    if (_workerSendPort != null) return;
    final handshake = ReceivePort();
    _workerIsolate = await Isolate.spawn(_workerEntry, handshake.sendPort);
    _workerSendPort = await handshake.first as SendPort;
  }

  /// Extracts bundled Moonshine v2 Base .ort assets once on mobile runtimes,
  /// or returns the repo asset folder directly during desktop host tests.
  Future<String> _ensureBundledMoonshineDir() async {
    final repoAssetDir = Directory(moonshineAssetDir);
    if (repoAssetDir.existsSync() &&
        File('${repoAssetDir.path}/encoder_model.ort').existsSync()) {
      return repoAssetDir.path;
    }

    final supportDir = await getApplicationSupportDirectory();
    final targetDir = Directory('${supportDir.path}/models/moonshine_base');
    if (!targetDir.existsSync()) {
      targetDir.createSync(recursive: true);
    }

    for (final fileName in _moonshineBaseFiles) {
      final outFile = File('${targetDir.path}/$fileName');
      if (!outFile.existsSync() || outFile.lengthSync() < 1024) {
        final byteData = await rootBundle.load('$moonshineAssetDir/$fileName');
        final bytes = byteData.buffer
            .asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
        await outFile.writeAsBytes(bytes, flush: true);
      }
    }
    return targetDir.path;
  }

  Future<bool> initialize({
    String? modelPath,
    String? modelId,
    int threads = 4,
  }) async {
    String targetId = modelId ?? ModelCatalogService.defaultSttId;
    if (modelId == null && (modelPath == null || modelPath.isEmpty)) {
      try {
        targetId = await ModelCatalogService.shared.getSavedSttModelId();
      } catch (_) {}
    }
    String engineMode = 'moonshine';
    String engineLabel = 'Moonshine v2 Base';
    String resolvedPath;

    if (modelPath != null && modelPath.isNotEmpty) {
      resolvedPath = modelPath;
      if (modelPath.toLowerCase().endsWith('.bin')) {
        engineMode = 'whisper';
        engineLabel = modelPath.contains('small')
            ? 'Whisper Small q5_1'
            : 'Whisper Base';
      } else {
        engineMode = 'moonshine';
        engineLabel = modelPath.contains('tiny')
            ? 'Moonshine v2 Tiny'
            : 'Moonshine v2 Base';
      }
    } else {
      final spec = ModelCatalogService.findById(targetId);
      if (spec != null && spec.kind == LocalModelKind.stt) {
        engineLabel = spec.name;
        if (spec.isBundledAsset) {
          engineMode = 'moonshine';
          resolvedPath = await _ensureBundledMoonshineDir();
        } else {
          final downloadedPath =
              await ModelCatalogService.shared.resolveInstalledPrimaryPath(spec);
          if (downloadedPath != null) {
            engineMode =
                spec.sttEngineType == SttEngineType.whisper ? 'whisper' : 'moonshine';
            resolvedPath = downloadedPath;
          } else {
            // Fall back cleanly to bundled Moonshine v2 Base if selected model wasn't downloaded
            targetId = ModelCatalogService.defaultSttId;
            engineMode = 'moonshine';
            engineLabel = 'Moonshine v2 Base';
            resolvedPath = await _ensureBundledMoonshineDir();
          }
        }
      } else {
        targetId = ModelCatalogService.defaultSttId;
        engineMode = 'moonshine';
        engineLabel = 'Moonshine v2 Base';
        resolvedPath = await _ensureBundledMoonshineDir();
      }
    }

    if (_isInitialized &&
        _loadedModelPath == resolvedPath &&
        _activeEngineMode == engineMode) {
      return true;
    }

    await _ensureWorkerStarted();

    final reply = ReceivePort();
    _workerSendPort!.send(_SttWorkerRequest(
      type: 'init',
      engineMode: engineMode,
      modelPath: resolvedPath,
      threads: threads,
      sherpaLibDir: _findSherpaMacLibDir(),
      replyPort: reply.sendPort,
    ));

    final res = await reply.first as Map<dynamic, dynamic>;
    if (res['ok'] == true) {
      _loadedModelPath = resolvedPath;
      _activeModelId = targetId;
      _activeEngineMode = engineMode;
      _activeEngineLabel = engineLabel;
      _isInitialized = true;
      return true;
    }
    throw StateError(res['error']?.toString() ?? 'Unknown STT init error');
  }

  Future<bool> switchModel(LocalModelSpec spec) async {
    if (spec.kind != LocalModelKind.stt) return false;
    await ModelCatalogService.shared.saveActiveSttModelId(spec.id);
    return initialize(modelId: spec.id);
  }

  Future<bool> hasMicPermission() async {
    try {
      return await _audioChannel.invokeMethod<bool>('hasPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> requestMicPermission() async {
    try {
      return await _audioChannel.invokeMethod<bool>('requestPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Starts offline hardware microphone capture (VOICE_RECOGNITION DSP + NoiseSuppressor).
  Future<bool> startRecording({ValueChanged<double>? onSoundLevel}) async {
    if (_isRecording) return true;
    final granted = await requestMicPermission();
    if (!granted) return false;

    if (!_isInitialized) {
      await initialize();
    }

    await _levelSub?.cancel();
    if (onSoundLevel != null) {
      _levelSub = _audioLevelChannel.receiveBroadcastStream().listen((dynamic event) {
        if (event is num) {
          onSoundLevel(event.toDouble().clamp(0.0, 1.0));
        }
      });
    }

    await _audioChannel.invokeMethod<String>('startRecording');
    _isRecording = true;
    return true;
  }

  /// Cancels active microphone capture and discards temporary audio without transcribing.
  Future<void> cancelRecording() async {
    _isRecording = false;
    await _levelSub?.cancel();
    _levelSub = null;
    try {
      await _audioChannel.invokeMethod<bool>('cancelRecording');
    } catch (_) {}
  }

  /// Stops microphone capture and transcribes the captured WAV completely offline.
  /// Direct transcription is default (fastest). Passes transcript to the local LLM
  /// for light cleanup only when [refineWithLlm] (or the Settings toggle) is enabled.
  Future<SttTranscriptionResult> stopAndTranscribe({
    int threads = 4,
    bool? refineWithLlm,
    VoidCallback? onRefining,
  }) async {
    final shouldRefine =
        refineWithLlm ?? UserProfileService.shared.refineTranscriptWithLlm;
    final resultMap = await _audioChannel.invokeMethod<Map<dynamic, dynamic>>('stopRecording');
    _isRecording = false;
    await _levelSub?.cancel();
    _levelSub = null;

    final wavPath = resultMap?['wavPath'] as String? ?? '';
    final pcmBytes = (resultMap?['pcmBytes'] as num?)?.toInt() ?? 0;
    if (wavPath.isEmpty || pcmBytes < 3200) {
      int rss = 0;
      int hwm = 0;
      try {
        final b = NativeAiBindings.load();
        rss = b.getProcessRssBytes();
        hwm = b.getProcessHwmBytes();
      } catch (_) {}
      return SttTranscriptionResult(
        text: '',
        latencyMs: 0,
        engineLabel: _activeEngineLabel,
        rssBytes: rss,
        hwmBytes: hwm,
      );
    }

    final result = await transcribeWavFile(
      wavPath,
      threads: threads,
      refineWithLlm: shouldRefine,
      onRefining: onRefining,
    );
    try {
      final f = File(wavPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
    return result;
  }

  /// Transcribes a local 16-bit PCM WAV audio file completely offline in a background isolate.
  /// When [refineWithLlm] is true, sends initial STT text to [LocalLlmService.refineTranscript]
  /// to remove filler words and apply light grammar/punctuation fixes.
  Future<SttTranscriptionResult> transcribeWavFile(
    String wavPath, {
    int threads = 4,
    bool refineWithLlm = false,
    VoidCallback? onRefining,
  }) async {
    if (!File(wavPath).existsSync()) {
      throw ArgumentError('WAV audio file not found at $wavPath');
    }
    if (!_isInitialized) {
      await initialize();
    }

    final reply = ReceivePort();
    _workerSendPort!.send(_SttWorkerRequest(
      type: 'transcribe_wav',
      wavPath: wavPath,
      threads: threads,
      replyPort: reply.sendPort,
    ));

    final res = await reply.first as Map<dynamic, dynamic>;
    if (res['ok'] != true) {
      throw StateError(res['error']?.toString() ?? 'STT transcription failed');
    }

    final rawText = (res['text'] as String? ?? '').trim();
    final sttLatencyMs = (res['latencyMs'] as num?)?.toInt() ?? 0;
    var rssBytes = (res['rssBytes'] as num?)?.toInt() ?? 0;
    var hwmBytes = (res['hwmBytes'] as num?)?.toInt() ?? 0;

    if (!refineWithLlm || rawText.isEmpty) {
      return SttTranscriptionResult(
        text: rawText,
        rawText: rawText,
        latencyMs: sttLatencyMs,
        engineLabel: _activeEngineLabel,
        rssBytes: rssBytes,
        hwmBytes: hwmBytes,
      );
    }

    onRefining?.call();
    final refined =
        await (llmService ?? LocalLlmService.shared).refineTranscript(rawText);
    if (refined.rssBytes > 0) rssBytes = refined.rssBytes;
    if (refined.hwmBytes > hwmBytes) hwmBytes = refined.hwmBytes;

    return SttTranscriptionResult(
      text: refined.text,
      rawText: rawText,
      latencyMs: sttLatencyMs,
      refinementLatencyMs: refined.latencyMs,
      refinedByLlm: refined.usedLlm,
      engineLabel: _activeEngineLabel,
      rssBytes: rssBytes,
      hwmBytes: hwmBytes,
    );
  }

  Future<void> dispose() async {
    await _levelSub?.cancel();
    _levelSub = null;
    if (_workerSendPort != null) {
      final reply = ReceivePort();
      _workerSendPort!.send(_SttWorkerRequest(
        type: 'dispose',
        replyPort: reply.sendPort,
      ));
      await reply.first.timeout(const Duration(seconds: 2), onTimeout: () => null);
      _workerIsolate?.kill(priority: Isolate.immediate);
      _workerIsolate = null;
      _workerSendPort = null;
    }
    _isInitialized = false;
  }
}
