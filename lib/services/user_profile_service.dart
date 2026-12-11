import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the user's chosen display name and optional voice-processing settings.
class UserProfileService extends ChangeNotifier {
  static final UserProfileService shared = UserProfileService();

  static const String prefUserNameKey = 'tend_user_name';
  static const String prefRefineTranscriptKey = 'tend_refine_transcript_with_llm';

  String? _userName;
  bool _refineTranscriptWithLlm = false;
  bool _isLoaded = false;

  bool get isLoaded => _isLoaded;
  String? get rawUserName => _userName;
  bool get hasCustomName => _userName != null && _userName!.trim().isNotEmpty;
  String get displayName => hasCustomName ? _userName!.trim() : 'Friend';

  String get firstName {
    final parts = displayName.split(RegExp(r'\s+'));
    return parts.firstWhere((p) => p.isNotEmpty, orElse: () => 'Friend');
  }

  String get initials {
    final parts = displayName
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'T';
    if (parts.length == 1) {
      return parts.first.substring(0, 1).toUpperCase();
    }
    return '${parts.first[0]}${parts[1][0]}'.toUpperCase();
  }

  /// Direct STT transcript is the default (fastest). When enabled, initial
  /// STT text is also polished via the user's chosen local LLM.
  bool get refineTranscriptWithLlm => _refineTranscriptWithLlm;

  String greetingFor(DateTime now) {
    final hour = now.hour;
    final prefix = hour < 12
        ? 'Good morning'
        : (hour < 17 ? 'Good afternoon' : 'Good evening');
    return '$prefix, $firstName';
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedName = prefs.getString(prefUserNameKey);
      _userName = (savedName != null && savedName.trim().isNotEmpty)
          ? savedName.trim()
          : null;
      _refineTranscriptWithLlm = prefs.getBool(prefRefineTranscriptKey) ?? false;
    } catch (_) {}
    _isLoaded = true;
    notifyListeners();
  }

  Future<void> setUserName(String name) async {
    final cleaned = name.trim();
    if (cleaned.isEmpty) return;
    _userName = cleaned;
    _isLoaded = true;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefUserNameKey, cleaned);
    } catch (_) {}
  }

  Future<void> setRefineTranscriptWithLlm(bool enabled) async {
    _refineTranscriptWithLlm = enabled;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(prefRefineTranscriptKey, enabled);
    } catch (_) {}
  }

  @visibleForTesting
  void resetForTest() {
    _userName = null;
    _refineTranscriptWithLlm = false;
    _isLoaded = false;
  }
}
