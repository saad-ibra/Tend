import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum LocalModelKind {
  llm,
  stt,
}

enum SttEngineType {
  moonshine,
  whisper,
}

class ModelDownloadFile {
  final String relativePath;
  final String url;
  final int expectedBytes;

  const ModelDownloadFile({
    required this.relativePath,
    required this.url,
    required this.expectedBytes,
  });
}

class LocalModelSpec {
  final String id;
  final String name;
  final String family;
  final String quantization;
  final String badge;
  final String summary;
  final String ramGuidance;
  final LocalModelKind kind;
  final SttEngineType? sttEngineType;
  final bool isDefault;
  final bool isBundledAsset;
  final List<ModelDownloadFile> files;

  const LocalModelSpec({
    required this.id,
    required this.name,
    required this.family,
    required this.quantization,
    required this.badge,
    required this.summary,
    required this.ramGuidance,
    required this.kind,
    this.sttEngineType,
    this.isDefault = false,
    this.isBundledAsset = false,
    required this.files,
  });

  int get totalExpectedBytes =>
      files.fold(0, (sum, f) => sum + f.expectedBytes);

  double get sizeMb => totalExpectedBytes / (1024 * 1024);

  String get sizeLabel {
    final mb = sizeMb;
    if (mb >= 1024) {
      return '${(mb / 1024).toStringAsFixed(2)} GB';
    }
    return '${mb.toStringAsFixed(0)} MB';
  }
}

class ModelDownloadProgress {
  final String modelId;
  final int downloadedBytes;
  final int totalBytes;
  final double mbPerSec;

  const ModelDownloadProgress({
    required this.modelId,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.mbPerSec,
  });

  double get fraction =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
}

/// Curated catalog & in-app downloader for mobile-optimized local LLM (.gguf)
/// and Speech-to-Text (.ort / .bin) models stored strictly inside app-local directories.
class ModelCatalogService extends ChangeNotifier {
  static final ModelCatalogService shared = ModelCatalogService();
  static const MethodChannel _systemChannel = MethodChannel('com.tend.tend/system');
  static const String prefLlmPathKey = 'tend_local_llm_path';
  static const String prefSttIdKey = 'tend_local_stt_model_id';

  static const String defaultLlmId = 'smollm2-1.7b';
  static const String defaultSttId = 'moonshine-v2-base';

  static const List<LocalModelSpec> llmCatalog = [
    LocalModelSpec(
      id: 'smollm2-1.7b',
      name: 'SmolLM2 1.7B Instruct',
      family: 'HuggingFaceTB',
      quantization: 'Q4_K_M',
      badge: 'Default',
      summary: 'Balanced coaching tone, reliable JSON formatting, ~1.3–1.9 GB RAM.',
      ramGuidance: '6 GB+ RAM',
      kind: LocalModelKind.llm,
      isDefault: true,
      files: [
        ModelDownloadFile(
          relativePath: 'SmolLM2-1.7B-Instruct-Q4_K_M.gguf',
          url:
              'https://huggingface.co/bartowski/SmolLM2-1.7B-Instruct-GGUF/resolve/main/SmolLM2-1.7B-Instruct-Q4_K_M.gguf',
          expectedBytes: 1055609824,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'qwen3-1.7b',
      name: 'Qwen3 1.7B',
      family: 'Alibaba Qwen',
      quantization: 'Q4_K_M',
      badge: 'Best Reasoning',
      summary: 'Top reasoning, nuance & instruction following in sub-2B class.',
      ramGuidance: '6 GB+ RAM',
      kind: LocalModelKind.llm,
      files: [
        ModelDownloadFile(
          relativePath: 'Qwen3-1.7B-Q4_K_M.gguf',
          url:
              'https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf',
          expectedBytes: 1107409472,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'gemma-3-1b',
      name: 'Gemma 3 1B Instruct',
      family: 'Google DeepMind',
      quantization: 'Q4_K_M',
      badge: 'Lightweight Pick',
      summary: 'Compact, articulate 1B model with quick response latency.',
      ramGuidance: '4 GB+ RAM',
      kind: LocalModelKind.llm,
      files: [
        ModelDownloadFile(
          relativePath: 'gemma-3-1b-it-Q4_K_M.gguf',
          url:
              'https://huggingface.co/unsloth/gemma-3-1b-it-GGUF/resolve/main/gemma-3-1b-it-Q4_K_M.gguf',
          expectedBytes: 806058272,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'llama-3.2-1b',
      name: 'Llama 3.2 1B Instruct',
      family: 'Meta AI',
      quantization: 'Q4_K_M',
      badge: 'Fast Mobile',
      summary: 'Snappy 1B conversational edge model with strong stability.',
      ramGuidance: '4 GB+ RAM',
      kind: LocalModelKind.llm,
      files: [
        ModelDownloadFile(
          relativePath: 'Llama-3.2-1B-Instruct-Q4_K_M.gguf',
          url:
              'https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/main/Llama-3.2-1B-Instruct-Q4_K_M.gguf',
          expectedBytes: 807694464,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'qwen3-0.6b',
      name: 'Qwen3 0.6B',
      family: 'Alibaba Qwen',
      quantization: 'Q4_K_M',
      badge: 'Ultra-Fast',
      summary: 'Sub-400 MB footprint; fastest mobile replies & lowest RAM.',
      ramGuidance: '3 GB+ RAM',
      kind: LocalModelKind.llm,
      files: [
        ModelDownloadFile(
          relativePath: 'Qwen3-0.6B-Q4_K_M.gguf',
          url:
              'https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
          expectedBytes: 396705472,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'qwen2.5-1.5b',
      name: 'Qwen2.5 1.5B Instruct',
      family: 'Alibaba Qwen',
      quantization: 'Q4_K_M',
      badge: 'All-Rounder',
      summary: 'Consistent structured JSON outputs & calm coaching tone.',
      ramGuidance: '6 GB+ RAM',
      kind: LocalModelKind.llm,
      files: [
        ModelDownloadFile(
          relativePath: 'Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',
          url:
              'https://huggingface.co/bartowski/Qwen2.5-1.5B-Instruct-GGUF/resolve/main/Qwen2.5-1.5B-Instruct-Q4_K_M.gguf',
          expectedBytes: 986048768,
        ),
      ],
    ),
  ];

  static const List<LocalModelSpec> sttCatalog = [
    LocalModelSpec(
      id: 'moonshine-v2-base',
      name: 'Moonshine v2 Base EN',
      family: 'Useful Sensors (ONNX)',
      quantization: 'Quantized INT8',
      badge: 'Default • Bundled',
      summary: '5x faster than Whisper on mobile with crisp punctuation.',
      ramGuidance: '~180 MB RAM',
      kind: LocalModelKind.stt,
      sttEngineType: SttEngineType.moonshine,
      isDefault: true,
      isBundledAsset: true,
      files: [
        ModelDownloadFile(
          relativePath: 'stt/moonshine_base/encoder_model.ort',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-base-en-quantized-2026-02-27/resolve/main/encoder_model.ort',
          expectedBytes: 31331312,
        ),
        ModelDownloadFile(
          relativePath: 'stt/moonshine_base/decoder_model_merged.ort',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-base-en-quantized-2026-02-27/resolve/main/decoder_model_merged.ort',
          expectedBytes: 109515658,
        ),
        ModelDownloadFile(
          relativePath: 'stt/moonshine_base/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-base-en-quantized-2026-02-27/resolve/main/tokens.txt',
          expectedBytes: 549541,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'moonshine-v2-tiny',
      name: 'Moonshine v2 Tiny EN',
      family: 'Useful Sensors (ONNX)',
      quantization: 'Quantized INT8',
      badge: 'Ultra-Compact',
      summary: 'Lightweight 42 MB real-time ASR for ultra-fast dictation.',
      ramGuidance: '~110 MB RAM',
      kind: LocalModelKind.stt,
      sttEngineType: SttEngineType.moonshine,
      files: [
        ModelDownloadFile(
          relativePath: 'stt/moonshine_tiny/encoder_model.ort',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27/resolve/main/encoder_model.ort',
          expectedBytes: 13300000,
        ),
        ModelDownloadFile(
          relativePath: 'stt/moonshine_tiny/decoder_model_merged.ort',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27/resolve/main/decoder_model_merged.ort',
          expectedBytes: 30400000,
        ),
        ModelDownloadFile(
          relativePath: 'stt/moonshine_tiny/tokens.txt',
          url:
              'https://huggingface.co/csukuangfj2/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27/resolve/main/tokens.txt',
          expectedBytes: 549541,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'whisper-small-q5',
      name: 'Whisper Small EN (q5_1)',
      family: 'whisper.cpp (GGML)',
      quantization: 'Q5_1',
      badge: 'High Accuracy',
      summary: 'Larger OpenAI Whisper Small with VAD trim & audio_ctx tuning.',
      ramGuidance: '~480 MB RAM',
      kind: LocalModelKind.stt,
      sttEngineType: SttEngineType.whisper,
      files: [
        ModelDownloadFile(
          relativePath: 'stt/whisper/ggml-small.en-q5_1.bin',
          url:
              'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q5_1.bin',
          expectedBytes: 190098681,
        ),
      ],
    ),
    LocalModelSpec(
      id: 'whisper-base-en',
      name: 'Whisper Base EN (f16)',
      family: 'whisper.cpp (GGML)',
      quantization: 'FP16',
      badge: 'Classic Whisper',
      summary: 'Unquantized Whisper Base English with dynamic audio_ctx.',
      ramGuidance: '~350 MB RAM',
      kind: LocalModelKind.stt,
      sttEngineType: SttEngineType.whisper,
      files: [
        ModelDownloadFile(
          relativePath: 'stt/whisper/ggml-base.en.bin',
          url:
              'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin',
          expectedBytes: 147964211,
        ),
      ],
    ),
  ];

  final Map<String, ModelDownloadProgress> _activeDownloads = {};
  final Map<String, HttpClient> _activeClients = {};
  final Map<String, String> _downloadErrors = {};
  final Set<String> _cancelledIds = {};

  Map<String, ModelDownloadProgress> get activeDownloads =>
      Map.unmodifiable(_activeDownloads);

  bool isDownloading(String modelId) => _activeDownloads.containsKey(modelId);

  ModelDownloadProgress? progressFor(String modelId) =>
      _activeDownloads[modelId];

  String? errorFor(String modelId) => _downloadErrors[modelId];

  void clearError(String modelId) {
    if (_downloadErrors.remove(modelId) != null) {
      notifyListeners();
    }
  }

  static String formatDownloadError(Object error) {
    final raw = error.toString();
    final lower = raw.toLowerCase();
    if (lower.contains('failed host lookup') ||
        lower.contains('no address associated with hostname') ||
        lower.contains('network is unreachable') ||
        lower.contains('software caused connection abort') ||
        lower.contains('socketexception')) {
      return 'No internet connection. Turn on Wi-Fi or mobile data and retry.';
    }
    if (lower.contains('timed out') || lower.contains('timeoutexception')) {
      return 'Connection timed out while downloading model. Tap Download to resume.';
    }
    if (lower.contains('no space left') || lower.contains('enospc')) {
      return 'Not enough free device storage to save this model.';
    }
    if (lower.contains('http 401') || lower.contains('http 403')) {
      return 'Model host rejected the request ($raw).';
    }
    if (lower.contains('http 404')) {
      return 'Model file was not found on host ($raw).';
    }
    return raw.replaceFirst(RegExp(r'^(Exception|StateError|HttpException):\s*'), '');
  }

  static LocalModelSpec? findById(String id) {
    for (final m in [...llmCatalog, ...sttCatalog]) {
      if (m.id == id) return m;
    }
    return null;
  }

  /// Resolves all candidate directories where local model weights may live.
  Future<List<String>> getCandidateModelDirectories() async {
    final dirs = <String>[];
    if (Platform.isAndroid) {
      try {
        final nativeDirs =
            await _systemChannel.invokeListMethod<String>('getModelDirectories');
        if (nativeDirs != null) {
          dirs.addAll(nativeDirs);
        }
      } catch (_) {}
      dirs.addAll([
        '/storage/emulated/0/Android/data/com.tend.tend/files/models',
        '/data/user/0/com.tend.tend/files/models',
      ]);
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      dirs.add('${docs.path}/models');
    } catch (_) {}
    dirs.add('${Directory.current.path}/local_models');
    return dirs.toSet().toList();
  }

  /// Picks the preferred writable base directory for downloading models.
  Future<String> getWritableModelBaseDir() async {
    if (Platform.isAndroid) {
      try {
        final nativeDirs =
            await _systemChannel.invokeListMethod<String>('getModelDirectories');
        if (nativeDirs != null && nativeDirs.isNotEmpty) {
          // Prefer app external files dir (last entry) if writable, fallback to internal filesDir.
          final ordered = nativeDirs.reversed.toList();
          for (final dirPath in ordered) {
            try {
              final d = Directory(dirPath);
              await d.create(recursive: true);
              final probe = File('$dirPath/.write_probe');
              await probe.writeAsString('ok');
              await probe.delete();
              return dirPath;
            } catch (_) {}
          }
        }
      } catch (_) {}
    }
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/models');
      await dir.create(recursive: true);
      return dir.path;
    } catch (_) {
      final dir = Directory('${Directory.current.path}/local_models');
      await dir.create(recursive: true);
      return dir.path;
    }
  }

  /// Returns true if all files for [spec] exist locally on disk (or it is bundled in APK assets).
  Future<bool> isModelAvailableLocally(LocalModelSpec spec) async {
    if (spec.isBundledAsset) return true;
    final resolved = await resolveInstalledPrimaryPath(spec);
    return resolved != null;
  }

  /// Resolves the installed local path for [spec] across candidate directories, or null if absent.
  /// For multi-file Moonshine models, returns the parent directory containing all `.ort` files.
  Future<String?> resolveInstalledPrimaryPath(LocalModelSpec spec) async {
    final dirs = await getCandidateModelDirectories();
    for (final base in dirs) {
      bool allExist = true;
      for (final fileSpec in spec.files) {
        final f = File('$base/${fileSpec.relativePath}');
        if (!f.existsSync() || f.lengthSync() < 128) {
          allExist = false;
          break;
        }
      }
      if (allExist) {
        final firstFile = File('$base/${spec.files.first.relativePath}');
        if (spec.sttEngineType == SttEngineType.moonshine) {
          return firstFile.parent.path;
        }
        return firstFile.path;
      }
    }
    return null;
  }

  Future<String?> getSavedLlmPath() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(prefLlmPathKey);
  }

  Future<void> saveActiveLlmPath(String path) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefLlmPathKey, path);
  }

  Future<String> getSavedSttModelId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(prefSttIdKey) ?? defaultSttId;
  }

  Future<void> saveActiveSttModelId(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefSttIdKey, id);
  }

  /// Downloads [spec] into app-local model storage with live byte-level progress
  /// and HTTP Range resume support.
  Future<String> downloadModel(LocalModelSpec spec) async {
    if (_activeDownloads.containsKey(spec.id)) {
      throw StateError('${spec.name} is already downloading.');
    }

    _cancelledIds.remove(spec.id);
    _downloadErrors.remove(spec.id);
    final baseDir = await getWritableModelBaseDir();
    final totalExpected = spec.totalExpectedBytes;
    int cumulativeBytes = 0;

    _activeDownloads[spec.id] = ModelDownloadProgress(
      modelId: spec.id,
      downloadedBytes: 0,
      totalBytes: totalExpected,
      mbPerSec: 0.0,
    );
    notifyListeners();

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 25)
      ..idleTimeout = const Duration(seconds: 30)
      ..autoUncompress = false;
    _activeClients[spec.id] = client;

    try {
      final overallSw = Stopwatch()..start();

      for (final fileSpec in spec.files) {
        if (_cancelledIds.contains(spec.id)) {
          throw StateError('Download cancelled by user');
        }

        final destFile = File('$baseDir/${fileSpec.relativePath}');
        await destFile.parent.create(recursive: true);

        if (destFile.existsSync() &&
            destFile.lengthSync() >= (fileSpec.expectedBytes * 0.90).floor()) {
          cumulativeBytes += destFile.lengthSync();
          continue;
        }

        final tempFile = File('${destFile.path}.part');
        int existingPartBytes = 0;
        if (tempFile.existsSync()) {
          existingPartBytes = tempFile.lengthSync();
        }

        final request = await client.getUrl(Uri.parse(fileSpec.url));
        request.followRedirects = true;
        request.maxRedirects = 8;
        request.headers.set(HttpHeaders.userAgentHeader, 'Tend-OnDevice-App/2.1');
        if (existingPartBytes > 0) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existingPartBytes-');
        }

        final response = await request.close();
        if (response.statusCode == 416 && existingPartBytes > 0) {
          // Range invalid or already complete — restart cleanly
          await tempFile.delete();
          existingPartBytes = 0;
          final retryReq = await client.getUrl(Uri.parse(fileSpec.url));
          retryReq.followRedirects = true;
          retryReq.maxRedirects = 8;
          retryReq.headers.set(HttpHeaders.userAgentHeader, 'Tend-OnDevice-App/2.1');
          final retryResp = await retryReq.close();
          if (retryResp.statusCode < 200 || retryResp.statusCode >= 400) {
            throw HttpException(
              'HTTP ${retryResp.statusCode} while downloading ${fileSpec.relativePath}',
            );
          }
          cumulativeBytes += await _streamResponseToFile(
            specId: spec.id,
            response: retryResp,
            tempFile: tempFile,
            append: false,
            initialOffsetBytes: cumulativeBytes,
            totalExpected: totalExpected,
            overallSw: overallSw,
          );
        } else {
          if (response.statusCode < 200 || response.statusCode >= 400) {
            throw HttpException(
              'HTTP ${response.statusCode} while downloading ${fileSpec.relativePath}',
            );
          }
          final isResume = response.statusCode == 206 && existingPartBytes > 0;
          if (!isResume && existingPartBytes > 0) {
            await tempFile.delete();
            existingPartBytes = 0;
          }
          cumulativeBytes += existingPartBytes;
          cumulativeBytes += await _streamResponseToFile(
            specId: spec.id,
            response: response,
            tempFile: tempFile,
            append: isResume,
            initialOffsetBytes: cumulativeBytes,
            totalExpected: totalExpected,
            overallSw: overallSw,
          );
        }

        if (tempFile.lengthSync() < 128) {
          await tempFile.delete();
          throw StateError('Downloaded file ${fileSpec.relativePath} was empty');
        }

        if (destFile.existsSync()) {
          await destFile.delete();
        }
        await tempFile.rename(destFile.path);
      }

      if (spec.sttEngineType == SttEngineType.moonshine) {
        return File('$baseDir/${spec.files.first.relativePath}').parent.path;
      }
      return '$baseDir/${spec.files.first.relativePath}';
    } catch (e) {
      if (!_cancelledIds.contains(spec.id) &&
          !e.toString().contains('cancelled')) {
        _downloadErrors[spec.id] = formatDownloadError(e);
      }
      rethrow;
    } finally {
      _activeDownloads.remove(spec.id);
      _activeClients.remove(spec.id);
      _cancelledIds.remove(spec.id);
      try {
        client.close(force: true);
      } catch (_) {}
      notifyListeners();
    }
  }

  Future<int> _streamResponseToFile({
    required String specId,
    required HttpClientResponse response,
    required File tempFile,
    required bool append,
    required int initialOffsetBytes,
    required int totalExpected,
    required Stopwatch overallSw,
  }) async {
    final sink = tempFile.openWrite(
      mode: append ? FileMode.append : FileMode.write,
    );
    int writtenHere = 0;
    int lastUiNotifyMs = 0;

    try {
      await for (final chunk in response) {
        if (_cancelledIds.contains(specId)) {
          throw StateError('Download cancelled by user');
        }
        sink.add(chunk);
        writtenHere += chunk.length;

        final nowMs = overallSw.elapsedMilliseconds;
        if (nowMs - lastUiNotifyMs >= 160) {
          lastUiNotifyMs = nowMs;
          final totalDone = initialOffsetBytes + writtenHere;
          final secs = nowMs > 0 ? nowMs / 1000.0 : 0.1;
          final speed = (writtenHere / (1024 * 1024)) / secs;
          _activeDownloads[specId] = ModelDownloadProgress(
            modelId: specId,
            downloadedBytes: totalDone,
            totalBytes: totalExpected > totalDone ? totalExpected : totalDone,
            mbPerSec: speed,
          );
          notifyListeners();
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return writtenHere;
  }

  void cancelDownload(String modelId) {
    _cancelledIds.add(modelId);
    final client = _activeClients.remove(modelId);
    try {
      client?.close(force: true);
    } catch (_) {}
    _activeDownloads.remove(modelId);
    notifyListeners();
  }

  Future<bool> deleteLocalModel(LocalModelSpec spec) async {
    if (spec.isBundledAsset) return false;
    final dirs = await getCandidateModelDirectories();
    bool deleted = false;
    for (final base in dirs) {
      for (final fileSpec in spec.files) {
        final f = File('$base/${fileSpec.relativePath}');
        if (f.existsSync()) {
          await f.delete();
          deleted = true;
        }
        final part = File('${f.path}.part');
        if (part.existsSync()) {
          await part.delete();
        }
      }
    }
    notifyListeners();
    return deleted;
  }
}
