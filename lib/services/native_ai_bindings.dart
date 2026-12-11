import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';

// C function typedefs matching native/tend_ai_common.h, tend_whisper_bridge.h, tend_llama_bridge.h
typedef _WhisperInitNative = ffi.Pointer<ffi.Void> Function(ffi.Pointer<Utf8> modelPath);
typedef _WhisperInitDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<Utf8> modelPath);

typedef _WhisperTranscribePcmNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<ffi.Float> samples,
  ffi.Int32 nSamples,
  ffi.Int32 nThreads,
  ffi.Pointer<Utf8> outBuf,
  ffi.Int32 outBufSize,
);
typedef _WhisperTranscribePcmDart = int Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<ffi.Float> samples,
  int nSamples,
  int nThreads,
  ffi.Pointer<Utf8> outBuf,
  int outBufSize,
);

typedef _WhisperTranscribeWavNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> wavPath,
  ffi.Int32 nThreads,
  ffi.Pointer<Utf8> outBuf,
  ffi.Int32 outBufSize,
);
typedef _WhisperTranscribeWavDart = int Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> wavPath,
  int nThreads,
  ffi.Pointer<Utf8> outBuf,
  int outBufSize,
);

typedef _WhisperFreeNative = ffi.Void Function(ffi.Pointer<ffi.Void> handle);
typedef _WhisperFreeDart = void Function(ffi.Pointer<ffi.Void> handle);

typedef _LlamaInitNative = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<Utf8> modelPath,
  ffi.Int32 nCtx,
  ffi.Int32 nThreads,
);
typedef _LlamaInitDart = ffi.Pointer<ffi.Void> Function(
  ffi.Pointer<Utf8> modelPath,
  int nCtx,
  int nThreads,
);

typedef _LlamaGenerateNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> systemPrompt,
  ffi.Pointer<Utf8> userPrompt,
  ffi.Pointer<Utf8> grammarStr,
  ffi.Int32 maxTokens,
  ffi.Float temperature,
  ffi.Pointer<Utf8> outBuf,
  ffi.Int32 outBufSize,
  ffi.Pointer<ffi.Int32> outTokensGenerated,
);
typedef _LlamaGenerateDart = int Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> systemPrompt,
  ffi.Pointer<Utf8> userPrompt,
  ffi.Pointer<Utf8> grammarStr,
  int maxTokens,
  double temperature,
  ffi.Pointer<Utf8> outBuf,
  int outBufSize,
  ffi.Pointer<ffi.Int32> outTokensGenerated,
);

typedef _LlamaModelDescNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> outBuf,
  ffi.Int32 outBufSize,
);
typedef _LlamaModelDescDart = int Function(
  ffi.Pointer<ffi.Void> handle,
  ffi.Pointer<Utf8> outBuf,
  int outBufSize,
);

typedef _LlamaFreeNative = ffi.Void Function(ffi.Pointer<ffi.Void> handle);
typedef _LlamaFreeDart = void Function(ffi.Pointer<ffi.Void> handle);

typedef _GetMemBytesNative = ffi.Int64 Function();
typedef _GetMemBytesDart = int Function();

/// FFI bindings to the native C++ libtend_ai shared library (whisper.cpp + llama.cpp).
class NativeAiBindings {
  final ffi.DynamicLibrary _lib;

  late final _WhisperInitDart _whisperInit;
  late final _WhisperTranscribePcmDart _whisperTranscribePcm;
  late final _WhisperTranscribeWavDart _whisperTranscribeWav;
  late final _WhisperFreeDart _whisperFree;

  late final _LlamaInitDart _llamaInit;
  late final _LlamaGenerateDart _llamaGenerate;
  late final _LlamaModelDescDart _llamaModelDesc;
  late final _LlamaFreeDart _llamaFree;

  late final _GetMemBytesDart _getProcessRssBytes;
  late final _GetMemBytesDart _getProcessHwmBytes;

  NativeAiBindings._(this._lib) {
    _whisperInit = _lib.lookupFunction<_WhisperInitNative, _WhisperInitDart>('tend_whisper_init');
    _whisperTranscribePcm =
        _lib.lookupFunction<_WhisperTranscribePcmNative, _WhisperTranscribePcmDart>('tend_whisper_transcribe_pcm');
    _whisperTranscribeWav =
        _lib.lookupFunction<_WhisperTranscribeWavNative, _WhisperTranscribeWavDart>('tend_whisper_transcribe_wav');
    _whisperFree = _lib.lookupFunction<_WhisperFreeNative, _WhisperFreeDart>('tend_whisper_free');

    _llamaInit = _lib.lookupFunction<_LlamaInitNative, _LlamaInitDart>('tend_llama_init');
    _llamaGenerate = _lib.lookupFunction<_LlamaGenerateNative, _LlamaGenerateDart>('tend_llama_generate');
    _llamaModelDesc = _lib.lookupFunction<_LlamaModelDescNative, _LlamaModelDescDart>('tend_llama_model_desc');
    _llamaFree = _lib.lookupFunction<_LlamaFreeNative, _LlamaFreeDart>('tend_llama_free');

    _getProcessRssBytes =
        _lib.lookupFunction<_GetMemBytesNative, _GetMemBytesDart>('tend_get_process_rss_bytes');
    _getProcessHwmBytes =
        _lib.lookupFunction<_GetMemBytesNative, _GetMemBytesDart>('tend_get_process_hwm_bytes');
  }

  static NativeAiBindings? _cached;

  /// Loads `libtend_ai` for Android, Linux, or macOS host tests.
  static NativeAiBindings load({String? overridePath}) {
    if (_cached != null && overridePath == null) return _cached!;

    if (overridePath != null) {
      return NativeAiBindings._(ffi.DynamicLibrary.open(overridePath));
    }

    if (Platform.isAndroid || Platform.isLinux) {
      if (Platform.isAndroid) {
        _cached = NativeAiBindings._(ffi.DynamicLibrary.open('libtend_ai.so'));
        return _cached!;
      }
      final linuxPath = '${Directory.current.path}/build/native_host/libtend_ai.so';
      _cached = NativeAiBindings._(ffi.DynamicLibrary.open(linuxPath));
      return _cached!;
    }

    if (Platform.isMacOS) {
      final envPath = Platform.environment['TEND_NATIVE_LIB'];
      final candidates = [
        if (envPath != null && envPath.isNotEmpty) envPath,
        '${Directory.current.path}/build/native_host/libtend_ai.dylib',
        'libtend_ai.dylib',
      ];
      for (final path in candidates) {
        if (File(path).existsSync()) {
          _cached = NativeAiBindings._(ffi.DynamicLibrary.open(path));
          return _cached!;
        }
      }
      throw StateError('Could not locate libtend_ai.dylib in: ${candidates.join(', ')}');
    }

    throw UnsupportedError('Platform ${Platform.operatingSystem} is not supported for native AI bindings.');
  }

  int getProcessRssBytes() => _getProcessRssBytes();
  int getProcessHwmBytes() => _getProcessHwmBytes();

  ffi.Pointer<ffi.Void> whisperInit(String modelPath) {
    final cPath = modelPath.toNativeUtf8();
    try {
      return _whisperInit(cPath);
    } finally {
      calloc.free(cPath);
    }
  }

  String whisperTranscribeWav(
    ffi.Pointer<ffi.Void> handle,
    String wavPath, {
    int threads = 4,
    int maxOutBytes = 32768,
  }) {
    final cPath = wavPath.toNativeUtf8();
    final outBuf = calloc<ffi.Uint8>(maxOutBytes).cast<Utf8>();
    try {
      final rc = _whisperTranscribeWav(handle, cPath, threads, outBuf, maxOutBytes);
      if (rc < 0) {
        throw StateError('whisper_transcribe_wav failed with error code $rc');
      }
      return outBuf.toDartString(length: rc);
    } finally {
      calloc.free(cPath);
      calloc.free(outBuf);
    }
  }

  String whisperTranscribePcm(
    ffi.Pointer<ffi.Void> handle,
    Float32List samples, {
    int threads = 4,
    int maxOutBytes = 32768,
  }) {
    final sampleBuf = calloc<ffi.Float>(samples.length);
    final outBuf = calloc<ffi.Uint8>(maxOutBytes).cast<Utf8>();
    try {
      sampleBuf.asTypedList(samples.length).setAll(0, samples);
      final rc = _whisperTranscribePcm(handle, sampleBuf, samples.length, threads, outBuf, maxOutBytes);
      if (rc < 0) {
        throw StateError('whisper_transcribe_pcm failed with error code $rc');
      }
      return outBuf.toDartString(length: rc);
    } finally {
      calloc.free(sampleBuf);
      calloc.free(outBuf);
    }
  }

  void whisperFree(ffi.Pointer<ffi.Void> handle) {
    if (handle != ffi.nullptr) {
      _whisperFree(handle);
    }
  }

  ffi.Pointer<ffi.Void> llamaInit(
    String modelPath, {
    int nCtx = 1024,
    int nThreads = 4,
  }) {
    final cPath = modelPath.toNativeUtf8();
    try {
      return _llamaInit(cPath, nCtx, nThreads);
    } finally {
      calloc.free(cPath);
    }
  }

  ({String text, int tokensGenerated}) llamaGenerate(
    ffi.Pointer<ffi.Void> handle, {
    required String systemPrompt,
    required String userPrompt,
    String? grammar,
    int maxTokens = 256,
    double temperature = 0.2,
    int maxOutBytes = 65536,
  }) {
    final cSys = systemPrompt.toNativeUtf8();
    final cUser = userPrompt.toNativeUtf8();
    final cGrammar = (grammar != null && grammar.isNotEmpty)
        ? grammar.toNativeUtf8()
        : ffi.nullptr;
    final outBuf = calloc<ffi.Uint8>(maxOutBytes).cast<Utf8>();
    final outTokens = calloc<ffi.Int32>(1);
    try {
      final rc = _llamaGenerate(
        handle,
        cSys,
        cUser,
        cGrammar,
        maxTokens,
        temperature,
        outBuf,
        maxOutBytes,
        outTokens,
      );
      if (rc < 0) {
        throw StateError('llama_generate failed with error code $rc');
      }
      return (
        text: outBuf.toDartString(length: rc),
        tokensGenerated: outTokens.value,
      );
    } finally {
      calloc.free(cSys);
      calloc.free(cUser);
      if (cGrammar != ffi.nullptr) calloc.free(cGrammar);
      calloc.free(outBuf);
      calloc.free(outTokens);
    }
  }

  String llamaModelDesc(ffi.Pointer<ffi.Void> handle) {
    const bufLen = 512;
    final outBuf = calloc<ffi.Uint8>(bufLen).cast<Utf8>();
    try {
      final rc = _llamaModelDesc(handle, outBuf, bufLen);
      if (rc <= 0) return 'Unknown GGUF';
      return outBuf.toDartString();
    } finally {
      calloc.free(outBuf);
    }
  }

  void llamaFree(ffi.Pointer<ffi.Void> handle) {
    if (handle != ffi.nullptr) {
      _llamaFree(handle);
    }
  }
}
