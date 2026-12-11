import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'native_ai_bindings.dart';

class TranscriptRefinementResult {
  final String text;
  final String rawText;
  final int latencyMs;
  final bool usedLlm;
  final int rssBytes;
  final int hwmBytes;

  const TranscriptRefinementResult({
    required this.text,
    required this.rawText,
    required this.latencyMs,
    required this.usedLlm,
    required this.rssBytes,
    required this.hwmBytes,
  });

  double get rssMb => rssBytes > 0 ? rssBytes / (1024 * 1024) : 0.0;
  double get hwmMb => hwmBytes > 0 ? hwmBytes / (1024 * 1024) : 0.0;
}

class LlmInferenceResult {
  final String text;
  final int tokensGenerated;
  final int latencyMs;
  final int rssBytes;
  final int hwmBytes;

  const LlmInferenceResult({
    required this.text,
    required this.tokensGenerated,
    required this.latencyMs,
    required this.rssBytes,
    required this.hwmBytes,
  });

  double get tokensPerSecond =>
      latencyMs > 0 ? tokensGenerated / (latencyMs / 1000.0) : 0.0;
  double get rssMb => rssBytes > 0 ? rssBytes / (1024 * 1024) : 0.0;
  double get hwmMb => hwmBytes > 0 ? hwmBytes / (1024 * 1024) : 0.0;
}

class _LlmWorkerRequest {
  final String type;
  final String? modelPath;
  final int nCtx;
  final int nThreads;
  final String? systemPrompt;
  final String? userPrompt;
  final String? grammar;
  final int maxTokens;
  final double temperature;
  final SendPort replyPort;

  const _LlmWorkerRequest({
    required this.type,
    this.modelPath,
    this.nCtx = 1024,
    this.nThreads = 4,
    this.systemPrompt,
    this.userPrompt,
    this.grammar,
    this.maxTokens = 220,
    this.temperature = 0.2,
    required this.replyPort,
  });
}

/// 100% on-device quantized LLM inference service backed by llama.cpp (Q4_K_M GGUF).
/// Zero outbound network connections or external API dependencies.
class LocalLlmService {
  static final LocalLlmService shared = LocalLlmService();
  static const MethodChannel _systemChannel = MethodChannel('com.tend.tend/system');
  static const String preferredModelFilename = 'SmolLM2-1.7B-Instruct-Q4_K_M.gguf';

  /// Tight JSON GBNF grammar for transcript post-editing: {"transcript": "..."}.
  static const String transcriptJsonGbnf = r'''
root   ::= "{" ws "\"transcript\"" ws ":" ws string "}" ws
string ::= "\"" ( [^"\\\x7F\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4}) )* "\"" ws
ws     ::= ([ \t\n] ws)?
''';

  static const Set<String> _fillerWords = {
    'um',
    'uh',
    'uhh',
    'umm',
    'ah',
    'ahh',
    'er',
    'erm',
    'hmm',
    'hm',
    'like',
    'basically',
    'literally',
    'actually',
    'so',
    'well',
    'you',
    'know',
    'i',
    'mean',
    'sort',
    'kind',
    'of',
  };

  /// Standard JSON GBNF grammar guaranteeing syntactically valid JSON object outputs.
  static const String jsonObjectGbnf = r'''
root   ::= object
value  ::= object | array | string | number | ("true" | "false" | "null") ws

object ::= "{" ws ( string ":" ws value ("," ws string ":" ws value)* )? "}" ws
array  ::= "[" ws ( value ("," ws value)* )? "]" ws
string ::= "\"" ( [^"\\\x7F\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4}) )* "\"" ws
number ::= ("-"? ([0-9] | [1-9] [0-9]*)) ("." [0-9]+)? ([eE] [-+]? [0-9]+)? ws
ws     ::= ([ \t\n] ws)?
''';

  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  String? _loadedModelPath;
  String _modelDesc = 'On-Device Quantized GGUF';
  bool _isInitialized = false;

  bool get isInitialized => _isInitialized;
  String? get loadedModelPath => _loadedModelPath;
  String get modelDescription => _modelDesc;

  static void _workerEntry(SendPort mainSendPort) {
    final receivePort = ReceivePort();
    mainSendPort.send(receivePort.sendPort);

    NativeAiBindings? bindings;
    ffi.Pointer<ffi.Void> llamaHandle = ffi.nullptr;

    receivePort.listen((dynamic message) {
      if (message is! _LlmWorkerRequest) return;

      try {
        if (message.type == 'init') {
          bindings ??= NativeAiBindings.load();
          if (llamaHandle != ffi.nullptr) {
            bindings!.llamaFree(llamaHandle);
            llamaHandle = ffi.nullptr;
          }
          final ptr = bindings!.llamaInit(
            message.modelPath!,
            nCtx: message.nCtx,
            nThreads: message.nThreads,
          );
          if (ptr == ffi.nullptr) {
            message.replyPort.send({
              'ok': false,
              'error': 'Failed to initialize llama_context for ${message.modelPath}',
            });
          } else {
            llamaHandle = ptr;
            final desc = bindings!.llamaModelDesc(llamaHandle);
            message.replyPort.send({
              'ok': true,
              'desc': desc,
              'rssBytes': bindings!.getProcessRssBytes(),
              'hwmBytes': bindings!.getProcessHwmBytes(),
            });
          }
        } else if (message.type == 'generate') {
          if (bindings == null || llamaHandle == ffi.nullptr) {
            message.replyPort.send({'ok': false, 'error': 'Local LLM not initialized'});
            return;
          }
          final sw = Stopwatch()..start();
          final res = bindings!.llamaGenerate(
            llamaHandle,
            systemPrompt: message.systemPrompt ?? '',
            userPrompt: message.userPrompt ?? '',
            grammar: message.grammar,
            maxTokens: message.maxTokens,
            temperature: message.temperature,
          );
          sw.stop();
          message.replyPort.send({
            'ok': true,
            'text': res.text,
            'tokensGenerated': res.tokensGenerated,
            'latencyMs': sw.elapsedMilliseconds,
            'rssBytes': bindings!.getProcessRssBytes(),
            'hwmBytes': bindings!.getProcessHwmBytes(),
          });
        } else if (message.type == 'dispose') {
          if (bindings != null && llamaHandle != ffi.nullptr) {
            bindings!.llamaFree(llamaHandle);
            llamaHandle = ffi.nullptr;
          }
          message.replyPort.send({'ok': true});
          receivePort.close();
        }
      } catch (e) {
        message.replyPort.send({'ok': false, 'error': e.toString()});
      }
    });
  }

  Future<void> _ensureWorkerStarted() async {
    if (_workerSendPort != null) return;
    final handshake = ReceivePort();
    _workerIsolate = await Isolate.spawn(_workerEntry, handshake.sendPort);
    _workerSendPort = await handshake.first as SendPort;
  }

  /// Searches app-local model directories on disk for a quantized .gguf model (no network).
  Future<String?> discoverLocalModelPath({String? explicitPath}) async {
    if (explicitPath != null && File(explicitPath).existsSync()) {
      return explicitPath;
    }

    final candidateDirs = <String>[
      '${Directory.current.path}/local_models',
    ];
    try {
      final docs = await getApplicationDocumentsDirectory();
      candidateDirs.insert(0, '${docs.path}/models');
    } catch (_) {}

    if (Platform.isAndroid) {
      try {
        final dirs = await _systemChannel.invokeListMethod<String>('getModelDirectories');
        if (dirs != null) {
          candidateDirs.insertAll(0, dirs);
        }
      } catch (_) {}
      candidateDirs.addAll([
        '/storage/emulated/0/Android/data/com.tend.tend/files/models',
        '/data/user/0/com.tend.tend/files/models',
      ]);
    }

    // Prefer exact named GGUF first, then any .gguf present in model directories
    for (final dirPath in candidateDirs) {
      final preferred = File('$dirPath/$preferredModelFilename');
      if (preferred.existsSync()) {
        return preferred.path;
      }
    }

    for (final dirPath in candidateDirs) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync()) {
          if (entity is File && entity.path.toLowerCase().endsWith('.gguf')) {
            return entity.path;
          }
        }
      } catch (_) {}
    }

    return null;
  }

  Future<bool> initialize({
    String? modelPath,
    int nCtx = 1024,
    int nThreads = 4,
  }) async {
    final resolved = await discoverLocalModelPath(explicitPath: modelPath);
    if (resolved == null) {
      return false;
    }
    if (_isInitialized && _loadedModelPath == resolved) {
      return true;
    }

    await _ensureWorkerStarted();

    final reply = ReceivePort();
    _workerSendPort!.send(_LlmWorkerRequest(
      type: 'init',
      modelPath: resolved,
      nCtx: nCtx,
      nThreads: nThreads,
      replyPort: reply.sendPort,
    ));

    final res = await reply.first as Map<dynamic, dynamic>;
    if (res['ok'] == true) {
      _loadedModelPath = resolved;
      _modelDesc = res['desc'] as String? ?? File(resolved).uri.pathSegments.last;
      _isInitialized = true;
      return true;
    }
    throw StateError(res['error']?.toString() ?? 'Local LLM initialization failed');
  }

  Future<LlmInferenceResult> generate({
    required String systemPrompt,
    required String userPrompt,
    String? grammar,
    int maxTokens = 220,
    double temperature = 0.2,
  }) async {
    if (!_isInitialized) {
      final ok = await initialize();
      if (!ok) {
        throw StateError('No local .gguf LLM model found on device.');
      }
    }

    final reply = ReceivePort();
    _workerSendPort!.send(_LlmWorkerRequest(
      type: 'generate',
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      grammar: grammar,
      maxTokens: maxTokens,
      temperature: temperature,
      replyPort: reply.sendPort,
    ));

    final res = await reply.first as Map<dynamic, dynamic>;
    if (res['ok'] != true) {
      throw StateError(res['error']?.toString() ?? 'Local LLM inference failed');
    }

    return LlmInferenceResult(
      text: (res['text'] as String? ?? '').trim(),
      tokensGenerated: (res['tokensGenerated'] as num?)?.toInt() ?? 0,
      latencyMs: (res['latencyMs'] as num?)?.toInt() ?? 0,
      rssBytes: (res['rssBytes'] as num?)?.toInt() ?? 0,
      hwmBytes: (res['hwmBytes'] as num?)?.toInt() ?? 0,
    );
  }

  /// Lightly refines an initial whisper speech transcript via the local LLM:
  /// removes filler words/fluff and fixes grammar & punctuation while preserving
  /// the speaker's original wording and intent. Falls back safely to deterministic
  /// filler cleanup if no local GGUF model is available or if output drifts.
  Future<TranscriptRefinementResult> refineTranscript(String rawTranscript) async {
    final trimmed = rawTranscript.trim();
    if (trimmed.isEmpty) {
      return const TranscriptRefinementResult(
        text: '',
        rawText: '',
        latencyMs: 0,
        usedLlm: false,
        rssBytes: 0,
        hwmBytes: 0,
      );
    }

    final sw = Stopwatch()..start();

    if (!_isInitialized) {
      try {
        await initialize();
      } catch (_) {}
    }

    if (_isInitialized) {
      try {
        final rawWordCount = trimmed.split(RegExp(r'\s+')).length;
        final maxTokens = (rawWordCount * 2 + 28).clamp(48, 220);

        const systemPrompt = '''
Copy-edit speech transcripts using minimal edits:
- Remove fillers/fluff (um, uh, ah, er, like, you know, I mean, basically, literally, sort of).
- Fix capitalization, punctuation, and minor grammar only.
- Keep original words, order, and meaning. Never paraphrase or answer.
Output JSON: {"transcript": "<text>"}''';

        final userPrompt = '''
Raw: "um so yesterday i uh basically went for a walk you know and like felt way calmer literally"
JSON: {"transcript": "Yesterday I went for a walk and felt way calmer."}

Raw: "$trimmed"''';

        final llmRes = await generate(
          systemPrompt: systemPrompt,
          userPrompt: userPrompt,
          grammar: transcriptJsonGbnf,
          maxTokens: maxTokens,
          temperature: 0.0,
        );

        final decoded = _extractTranscriptJson(llmRes.text);
        if (decoded != null && isFaithfulTranscriptEdit(trimmed, decoded)) {
          sw.stop();
          return TranscriptRefinementResult(
            text: decoded,
            rawText: trimmed,
            latencyMs: sw.elapsedMilliseconds,
            usedLlm: true,
            rssBytes: llmRes.rssBytes,
            hwmBytes: llmRes.hwmBytes,
          );
        }
      } catch (_) {
        // Fall back safely to deterministic cleanup below.
      }
    }

    final cleaned = cleanFillersDeterministically(trimmed);
    sw.stop();
    int rss = 0;
    int hwm = 0;
    try {
      final b = NativeAiBindings.load();
      rss = b.getProcessRssBytes();
      hwm = b.getProcessHwmBytes();
    } catch (_) {}
    return TranscriptRefinementResult(
      text: cleaned,
      rawText: trimmed,
      latencyMs: sw.elapsedMilliseconds,
      usedLlm: false,
      rssBytes: rss,
      hwmBytes: hwm,
    );
  }

  static String? _extractTranscriptJson(String raw) {
    final clean = raw.trim();
    final start = clean.indexOf('{');
    final end = clean.lastIndexOf('}');
    if (start == -1 || end == -1 || end < start) return null;
    try {
      final decoded = jsonDecode(clean.substring(start, end + 1));
      if (decoded is Map<String, dynamic>) {
        final t = decoded['transcript']?.toString().trim();
        if (t != null && t.isNotEmpty) return t;
      }
    } catch (_) {}
    return null;
  }

  /// Ensures LLM transcript edits remain minor fixes without hallucinating extra
  /// sentences or replacing the user's meaning.
  static bool isFaithfulTranscriptEdit(String raw, String candidate) {
    final cleanRaw = raw.trim();
    final cleanCandidate = candidate.trim();
    if (cleanRaw.isEmpty || cleanCandidate.isEmpty) return false;

    final rawWords = _extractLowerWords(cleanRaw);
    final candidateWords = _extractLowerWords(cleanCandidate);
    if (candidateWords.isEmpty) return false;

    // Guard against chatbot-style long expansions or answers.
    final maxAllowedWords =
        rawWords.length + 6 > (rawWords.length * 1.45).ceil()
            ? rawWords.length + 6
            : (rawWords.length * 1.45).ceil();
    if (candidateWords.length > maxAllowedWords) return false;

    final meaningfulRaw =
        rawWords.where((w) => !_fillerWords.contains(w)).toList();
    if (meaningfulRaw.isEmpty) {
      return candidateWords.length <= rawWords.length + 3;
    }

    final candidateSet = candidateWords.toSet();
    int matched = 0;
    for (final word in meaningfulRaw) {
      if (candidateSet.contains(word)) {
        matched++;
      } else if (word.length >= 4 &&
          candidateSet.any(
            (cw) => cw.length >= 4 && cw.substring(0, 4) == word.substring(0, 4),
          )) {
        matched++;
      }
    }

    final overlap = matched / meaningfulRaw.length;
    if (meaningfulRaw.length >= 4) {
      return overlap >= 0.50;
    }
    return matched >= 1;
  }

  /// Lightweight rule-based fallback when local GGUF model is unavailable.
  static String cleanFillersDeterministically(String raw) {
    var text = raw.trim();
    if (text.isEmpty) return '';

    // Remove multi-word conversational fillers used as standalone interjections.
    text = text.replaceAll(
      RegExp(
        r'(?:^|(?<=[\s,]))(?:you know|i mean|sort of|kind of)(?:(?=[\s,.!?])|$)',
        caseSensitive: false,
      ),
      ' ',
    );

    // Remove pure hesitation filler tokens.
    text = text.replaceAll(
      RegExp(
        r'\b(?:um+|uh+|er+|erm+|ah+|hmm+|basically|literally)\b[\s,]*',
        caseSensitive: false,
      ),
      ' ',
    );

    // Remove repeated stutters (e.g., "I I went" -> "I went").
    text = text.replaceAllMapped(
      RegExp(r'\b([a-zA-Z]+)\s+\1\b', caseSensitive: false),
      (m) => m.group(1) ?? '',
    );

    // Fix whitespace and orphaned punctuation.
    text = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    text = text.replaceAll(RegExp(r'\s+([,.!?])'), r'$1');
    text = text.replaceAll(RegExp(r'^[,.\s]+'), '').trim();

    if (text.isEmpty) {
      return raw.trim();
    }

    // Fix standalone lowercase 'i'.
    text = text.replaceAll(RegExp(r'\bi\b'), 'I');

    // Capitalize first alphabetic character.
    text = text[0].toUpperCase() + text.substring(1);

    // Ensure terminal punctuation.
    if (!RegExp(r'[.!?]$').hasMatch(text)) {
      text = '$text.';
    }
    return text;
  }

  static List<String> _extractLowerWords(String input) {
    return RegExp(r"[a-zA-Z0-9']+")
        .allMatches(input.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
  }

  Future<void> dispose() async {
    if (_workerSendPort != null) {
      final reply = ReceivePort();
      _workerSendPort!.send(_LlmWorkerRequest(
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
