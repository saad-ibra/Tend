import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../controllers/checkin_controller.dart';
import '../controllers/coach_controller.dart';
import '../controllers/habit_controller.dart';
import '../models/habit.dart';
import '../services/gemini_coach_service.dart';
import '../services/local_stt_service.dart';
import '../services/model_catalog_service.dart';
import '../services/native_ai_bindings.dart';
import '../services/user_profile_service.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import 'checkin_history_screen.dart';

class ProfileScreen extends StatefulWidget {
  final HabitController habitController;
  final CheckInController? checkInController;
  final CoachController? coachController;

  const ProfileScreen({
    super.key,
    required this.habitController,
    this.checkInController,
    this.coachController,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final TextEditingController _modelPathController = TextEditingController();
  AiProvider _selectedProvider = AiProvider.localLlm;
  bool _isLoadingModel = false;
  String? _switchingModelId;
  final Map<String, bool> _installedById = {};
  double _rssMb = 0.0;
  double _hwmMb = 0.0;
  double _availDeviceRamMb = 0.0;

  static const _providerPrefKey = 'tend_ai_provider';
  static const _modelPathPrefKey = 'tend_local_llm_path';
  static const MethodChannel _systemChannel = MethodChannel('com.tend.tend/system');

  @override
  void initState() {
    super.initState();
    widget.habitController.addListener(_refresh);
    widget.checkInController?.addListener(_refresh);
    widget.coachController?.addListener(_refresh);
    ModelCatalogService.shared.addListener(_refresh);
    UserProfileService.shared.addListener(_refresh);
    _loadSavedSettings();
  }

  Future<void> _loadSavedSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final savedPath = prefs.getString(_modelPathPrefKey) ?? '';
    final providerStr = prefs.getString(_providerPrefKey) ?? 'localLlm';

    final provider = providerStr == 'onDeviceHeuristic'
        ? AiProvider.onDeviceHeuristic
        : AiProvider.localLlm;

    await Future.wait([
      _refreshMemoryStats(),
      _refreshModelAvailability(),
    ]);

    if (mounted) {
      setState(() {
        _modelPathController.text =
            savedPath.isNotEmpty ? savedPath : (widget.coachController?.coachService.localLlmService.loadedModelPath ?? '');
        _selectedProvider = provider;
      });
    }
  }

  Future<void> _refreshModelAvailability() async {
    final map = <String, bool>{};
    for (final spec in [
      ...ModelCatalogService.llmCatalog,
      ...ModelCatalogService.sttCatalog,
    ]) {
      map[spec.id] = await ModelCatalogService.shared.isModelAvailableLocally(spec);
    }
    if (mounted) {
      setState(() {
        _installedById
          ..clear()
          ..addAll(map);
      });
    }
  }

  Future<void> _refreshMemoryStats() async {
    try {
      if (Platform.isAndroid) {
        final stats = await _systemChannel.invokeMapMethod<String, dynamic>('getMemoryStats');
        if (stats != null && mounted) {
          setState(() {
            _rssMb = ((stats['rssBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
            _hwmMb = ((stats['hwmBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
            _availDeviceRamMb = ((stats['availDeviceRamBytes'] as num?)?.toDouble() ?? 0.0) / (1024 * 1024);
          });
          return;
        }
      }
      final bindings = NativeAiBindings.load();
      if (mounted) {
        setState(() {
          _rssMb = bindings.getProcessRssBytes() / (1024 * 1024);
          _hwmMb = bindings.getProcessHwmBytes() / (1024 * 1024);
        });
      }
    } catch (_) {}
  }

  Future<void> _initializeLocalModels() async {
    setState(() => _isLoadingModel = true);
    final prefs = await SharedPreferences.getInstance();
    final customPath = _modelPathController.text.trim();
    await prefs.setString(_modelPathPrefKey, customPath);

    bool sttOk = false;
    bool llmOk = false;
    try {
      sttOk = await LocalSttService.shared.initialize();
    } catch (_) {}

    try {
      llmOk = await widget.coachController?.coachService.initializeLocalEngine(
            explicitModelPath: customPath.isNotEmpty ? customPath : null,
          ) ??
          false;
    } catch (_) {}

    await _refreshMemoryStats();

    if (mounted) {
      setState(() {
        _isLoadingModel = false;
        final loadedPath = widget.coachController?.coachService.localLlmService.loadedModelPath;
        if (loadedPath != null) {
          _modelPathController.text = loadedPath;
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            llmOk
                ? 'On-device AI ready: whisper.cpp (${sttOk ? 'OK' : 'N/A'}) + llama.cpp GGUF (${_rssMb.toStringAsFixed(0)} MB RSS)'
                : 'STT ${sttOk ? 'ready' : 'unavailable'}. Place a .gguf model in app files/models/ for live LLM.',
          ),
          backgroundColor: llmOk ? AppColors.primary : AppColors.espresso,
        ),
      );
    }
  }

  Future<void> _changeProvider(AiProvider provider) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_providerPrefKey, provider.name);
    widget.coachController?.coachService.setProvider(provider);
    setState(() => _selectedProvider = provider);
  }

  @override
  void dispose() {
    _modelPathController.dispose();
    UserProfileService.shared.removeListener(_refresh);
    ModelCatalogService.shared.removeListener(_refresh);
    widget.coachController?.removeListener(_refresh);
    widget.checkInController?.removeListener(_refresh);
    widget.habitController.removeListener(_refresh);
    super.dispose();
  }

  Future<void> _editDisplayName() async {
    final nameCtrl = TextEditingController(
      text: UserProfileService.shared.hasCustomName
          ? UserProfileService.shared.displayName
          : '',
    );
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceContainerLowest,
        title: Text('Display Name', style: AppTypography.headlineSm()),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(
            hintText: 'Enter your preferred name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('Cancel', style: AppTypography.labelMd(color: AppColors.outline)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(nameCtrl.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryContainer,
              foregroundColor: Colors.white,
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (updated != null && updated.isNotEmpty) {
      await UserProfileService.shared.setUserName(updated);
    }
  }

  Future<void> _handleDownloadModel(LocalModelSpec spec) async {
    try {
      final path = await ModelCatalogService.shared.downloadModel(spec);
      await _refreshModelAvailability();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${spec.name} downloaded. Tap Use to activate.'),
          backgroundColor: AppColors.primary,
          action: SnackBarAction(
            label: 'Activate',
            textColor: Colors.white,
            onPressed: () => _handleActivateModel(spec, explicitPath: path),
          ),
        ),
      );
    } catch (e) {
      await _refreshModelAvailability();
      if (!mounted) return;
      final raw = e.toString();
      if (!raw.contains('cancelled')) {
        final friendly = ModelCatalogService.formatDownloadError(e);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${spec.name}: $friendly'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Future<void> _handleActivateModel(
    LocalModelSpec spec, {
    String? explicitPath,
  }) async {
    setState(() => _switchingModelId = spec.id);
    try {
      if (spec.kind == LocalModelKind.llm) {
        final path = explicitPath ??
            await ModelCatalogService.shared.resolveInstalledPrimaryPath(spec);
        if (path == null) {
          throw StateError('${spec.name} not found on disk.');
        }
        await ModelCatalogService.shared.saveActiveLlmPath(path);
        _modelPathController.text = path;
        final ok = await widget.coachController?.coachService
                .initializeLocalEngine(explicitModelPath: path) ??
            false;
        await _changeProvider(AiProvider.localLlm);
        await _refreshMemoryStats();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? 'Activated ${spec.name} (${_rssMb.toStringAsFixed(0)} MB RSS)'
                    : 'Could not initialize ${spec.name}',
              ),
              backgroundColor: ok ? AppColors.primary : AppColors.error,
            ),
          );
        }
      } else {
        final ok = await LocalSttService.shared.switchModel(spec);
        await _refreshMemoryStats();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? 'Switched speech recognizer to ${spec.name}'
                    : 'Could not load ${spec.name}',
              ),
              backgroundColor: ok ? AppColors.primary : AppColors.error,
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Activation failed: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _switchingModelId = null);
    }
  }

  Future<void> _handleDeleteModel(LocalModelSpec spec) async {
    final deleted = await ModelCatalogService.shared.deleteLocalModel(spec);
    await _refreshModelAvailability();
    if (mounted && deleted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Removed local files for ${spec.name}')),
      );
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final archivedHabits = widget.habitController.archivedHabits;
    final activeHabitsCount = widget.habitController.activeHabits.length;
    final checkInsCount = widget.checkInController?.totalCheckInsCount ?? 0;
    final checkInStreak = widget.checkInController?.checkInStreak ?? 0;

    return Scaffold(
      backgroundColor: AppColors.surface,
      appBar: AppBar(
        title: Text('Profile & Ledger', style: AppTypography.headlineMd()),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: AppColors.onSurface),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        physics: const BouncingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // User Header
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.borderSubtle),
              ),
              child: Row(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: const BoxDecoration(
                      color: AppColors.primary,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text(
                        UserProfileService.shared.initials,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                UserProfileService.shared.displayName,
                                style: AppTypography.headlineSm(color: AppColors.onSurface),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              onTap: _editDisplayName,
                              borderRadius: BorderRadius.circular(8),
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(
                                  Icons.edit_outlined,
                                  size: 16,
                                  color: AppColors.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Mindful Ground • Daily Practitioner',
                          style: AppTypography.bodySm(color: AppColors.outline),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Statistics Strip
            Row(
              children: [
                Expanded(
                  child: _buildMetricCard(
                    title: 'Active Rhythms',
                    value: '$activeHabitsCount',
                    color: AppColors.primaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildMetricCard(
                    title: 'Archived',
                    value: '${archivedHabits.length}',
                    color: AppColors.secondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _buildMetricCard(
                    title: 'Check-in Streak',
                    value: '$checkInStreak d',
                    color: AppColors.tertiary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),

            // Daily Mood & Energy Ledger Section
            if (widget.checkInController != null) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Inner Weather & Mood',
                    style: AppTypography.headlineMd(color: AppColors.onSurface),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => CheckInHistoryScreen(
                            controller: widget.checkInController!,
                          ),
                        ),
                      );
                    },
                    icon: const Icon(Icons.insights_outlined, size: 16),
                    label: const Text('View Trends'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Track patterns across emotional quality, energy reserves, and daily rhythms',
                style: AppTypography.bodySm(color: AppColors.outline),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.borderSubtle),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Logged Check-ins', style: AppTypography.labelSm(color: AppColors.outline)),
                          const SizedBox(height: 4),
                          Text('$checkInsCount total', style: AppTypography.headlineSm()),
                        ],
                      ),
                    ),
                    Container(width: 1, height: 36, color: AppColors.borderSubtle),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Average Mood', style: AppTypography.labelSm(color: AppColors.outline)),
                          const SizedBox(height: 4),
                          Text(
                            checkInsCount > 0 ? '${widget.checkInController!.averageMood}/5' : '—',
                            style: AppTypography.headlineSm(color: AppColors.primary),
                          ),
                        ],
                      ),
                    ),
                    Container(width: 1, height: 36, color: AppColors.borderSubtle),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Average Energy', style: AppTypography.labelSm(color: AppColors.outline)),
                          const SizedBox(height: 4),
                          Text(
                            checkInsCount > 0 ? '${widget.checkInController!.averageEnergy}/5' : '—',
                            style: AppTypography.headlineSm(color: AppColors.secondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
            ],

            // On-Device AI & Model Hub
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'On-Device AI & Model Hub',
                  style: AppTypography.headlineMd(color: AppColors.onSurface),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.secondaryContainer.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.shield_outlined, size: 12, color: AppColors.onSecondaryContainer),
                      const SizedBox(width: 4),
                      Text(
                        'Local Inference',
                        style: AppTypography.labelSm(color: AppColors.onSecondaryContainer),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Voice audio, transcripts, and AI coaching run 100% locally on your device. Internet is used only when you choose to download open-source models below.',
              style: AppTypography.bodySm(color: AppColors.outline),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Active Inference Mode',
                    style: AppTypography.labelMd(color: AppColors.onSurface),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        label: Text(
                          widget.coachController?.coachService.isLocalLlmLoaded == true
                              ? widget.coachController!.coachService.activeModelLabel
                              : 'On-Device GGUF LLM',
                        ),
                        selected: _selectedProvider == AiProvider.localLlm,
                        onSelected: (val) {
                          if (val) _changeProvider(AiProvider.localLlm);
                        },
                        selectedColor: AppColors.primary,
                        labelStyle: TextStyle(
                          color: _selectedProvider == AiProvider.localLlm
                              ? Colors.white
                              : AppColors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                      ChoiceChip(
                        label: const Text('Deterministic Heuristic'),
                        selected: _selectedProvider == AiProvider.onDeviceHeuristic,
                        onSelected: (val) {
                          if (val) _changeProvider(AiProvider.onDeviceHeuristic);
                        },
                        selectedColor: AppColors.primary,
                        labelStyle: TextStyle(
                          color: _selectedProvider == AiProvider.onDeviceHeuristic
                              ? Colors.white
                              : AppColors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 24, color: AppColors.borderSubtle),
                  Text(
                    'Runtime Status & Memory Telemetry',
                    style: AppTypography.labelMd(color: AppColors.onSurface),
                  ),
                  const SizedBox(height: 8),
                  _buildStatusRow(
                    'STT Engine',
                    '${LocalSttService.shared.activeEngineLabel} (${LocalSttService.shared.isInitialized ? 'Loaded' : 'Ready'})',
                  ),
                  const SizedBox(height: 4),
                  _buildStatusRow(
                    'LLM Engine',
                    (widget.coachController?.coachService.isLocalLlmLoaded ?? false)
                        ? '${widget.coachController!.coachService.activeModelLabel} (Loaded)'
                        : 'Awaiting local .gguf model load',
                  ),
                  const SizedBox(height: 4),
                  _buildStatusRow(
                    'Process Memory',
                    'RSS: ${_rssMb > 0 ? '${_rssMb.toStringAsFixed(1)} MB' : '—'} • Peak: ${_hwmMb > 0 ? '${_hwmMb.toStringAsFixed(1)} MB' : '—'}${_availDeviceRamMb > 0 ? ' • Free RAM: ${_availDeviceRamMb.toStringAsFixed(0)} MB' : ''}',
                  ),
                  const Divider(height: 24, color: AppColors.borderSubtle),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    activeTrackColor: AppColors.primary,
                    title: Text(
                      'Polish Voice Transcripts with LLM',
                      style: AppTypography.labelMd(color: AppColors.onSurface),
                    ),
                    subtitle: Text(
                      UserProfileService.shared.refineTranscriptWithLlm
                          ? 'Enabled: sends initial STT text to your selected local LLM (${widget.coachController?.coachService.isLocalLlmLoaded == true ? widget.coachController!.coachService.activeModelLabel : 'choose/download a model below'}).'
                          : 'Off (Default): uses direct fast Moonshine/Whisper transcript with zero extra LLM delay.',
                      style: AppTypography.bodySm(color: AppColors.outline).copyWith(fontSize: 11.5),
                    ),
                    value: UserProfileService.shared.refineTranscriptWithLlm,
                    onChanged: (enabled) async {
                      final messenger = ScaffoldMessenger.of(context);
                      final hasLlm =
                          widget.coachController?.coachService.isLocalLlmLoaded ?? false;
                      await UserProfileService.shared.setRefineTranscriptWithLlm(enabled);
                      if (enabled && !hasLlm) {
                        messenger.showSnackBar(
                          const SnackBar(
                            content: Text(
                              'LLM transcript polish enabled. Download & activate any GGUF model below if not already loaded.',
                            ),
                          ),
                        );
                      }
                    },
                  ),
                  const Divider(height: 20, color: AppColors.borderSubtle),
                  Text(
                    'Downloadable Mobile LLMs (GGUF Q4_K_M)',
                    style: AppTypography.labelMd(color: AppColors.onSurface),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Choose speed vs. reasoning depth. SmolLM2-1.7B is set as default.',
                    style: AppTypography.bodySm(color: AppColors.outline),
                  ),
                  const SizedBox(height: 10),
                  ...ModelCatalogService.llmCatalog.map(_buildModelCatalogCard),
                  const Divider(height: 24, color: AppColors.borderSubtle),
                  Text(
                    'On-Device Speech-to-Text Models',
                    style: AppTypography.labelMd(color: AppColors.onSurface),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Moonshine v2 Base is bundled for ultra-fast offline speech capture.',
                    style: AppTypography.bodySm(color: AppColors.outline),
                  ),
                  const SizedBox(height: 10),
                  ...ModelCatalogService.sttCatalog.map(_buildModelCatalogCard),
                  const SizedBox(height: 8),
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        'Advanced Custom Model Path',
                        style: AppTypography.labelSm(color: AppColors.outline),
                      ),
                      children: [
                        TextField(
                          controller: _modelPathController,
                          style: AppTypography.bodySm(color: AppColors.onSurface),
                          decoration: InputDecoration(
                            labelText: 'Local GGUF Model Path (Optional override)',
                            labelStyle: AppTypography.bodySm(color: AppColors.outline),
                            hintText: '/storage/emulated/0/Android/data/com.tend.tend/files/models/...',
                            hintStyle: AppTypography.bodySm(color: AppColors.outline),
                            filled: true,
                            fillColor: AppColors.surfaceContainer,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          height: 40,
                          child: ElevatedButton.icon(
                            onPressed: _isLoadingModel ? null : _initializeLocalModels,
                            icon: _isLoadingModel
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                  )
                                : const Icon(Icons.memory, size: 16),
                            label: Text(_isLoadingModel ? 'Loading Engines...' : 'Initialize & Verify Local Engines'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primaryContainer,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              elevation: 0,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 28),

            // Dedicated Archived Rhythms Section
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Archived Rhythms',
                  style: AppTypography.headlineMd(color: AppColors.onSurface),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${archivedHabits.length} stored',
                    style: AppTypography.labelSm(color: AppColors.onSurfaceVariant),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Habits paused from your daily view with history intact',
              style: AppTypography.bodySm(color: AppColors.outline),
            ),
            const SizedBox(height: 12),

            if (archivedHabits.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.borderSubtle),
                ),
                child: Center(
                  child: Column(
                    children: [
                      const Icon(Icons.archive_outlined, size: 28, color: AppColors.outline),
                      const SizedBox(height: 8),
                      Text(
                        'No archived rhythms',
                        style: AppTypography.bodyMd(color: AppColors.onSurfaceVariant),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Rhythms you archive will be preserved here.',
                        style: AppTypography.bodySm(color: AppColors.outline),
                      ),
                    ],
                  ),
                ),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: archivedHabits.length,
                separatorBuilder: (context, index) => const SizedBox(height: 10),
                itemBuilder: (context, index) {
                  final habit = archivedHabits[index];
                  return _buildArchivedHabitCard(habit);
                },
              ),
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _buildModelCatalogCard(LocalModelSpec spec) {
    final progress = ModelCatalogService.shared.progressFor(spec.id);
    final isDownloading = progress != null;
    final isInstalled = _installedById[spec.id] ?? spec.isBundledAsset;
    final isSwitching = _switchingModelId == spec.id;

    bool isActive = false;
    if (spec.kind == LocalModelKind.llm) {
      final loadedPath =
          widget.coachController?.coachService.localLlmService.loadedModelPath ??
              '';
      isActive = (widget.coachController?.coachService.isLocalLlmLoaded ?? false) &&
          loadedPath.endsWith(spec.files.first.relativePath);
    } else {
      isActive = LocalSttService.shared.activeModelId == spec.id;
    }
    final errorMsg = ModelCatalogService.shared.errorFor(spec.id);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isActive
            ? AppColors.secondaryContainer.withValues(alpha: 0.28)
            : AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isActive ? AppColors.primary : AppColors.borderSubtle,
          width: isActive ? 1.3 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            spec.name,
                            style: AppTypography.labelMd(color: AppColors.onSurface),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: spec.isDefault
                                ? AppColors.primary.withValues(alpha: 0.14)
                                : AppColors.surfaceContainer,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            spec.badge,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: spec.isDefault
                                  ? AppColors.primary
                                  : AppColors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${spec.quantization} • ${spec.sizeLabel} • ${spec.ramGuidance}',
                      style: AppTypography.bodySm(color: AppColors.outline)
                          .copyWith(fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (isActive)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Active',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              else if (isDownloading)
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18, color: AppColors.error),
                  tooltip: 'Cancel download',
                  onPressed: () => ModelCatalogService.shared.cancelDownload(spec.id),
                )
              else if (isInstalled)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      onPressed: isSwitching ? null : () => _handleActivateModel(spec),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.primary,
                        side: const BorderSide(color: AppColors.primary),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        minimumSize: Size.zero,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: isSwitching
                          ? const SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(strokeWidth: 1.8),
                            )
                          : const Text('Use', style: TextStyle(fontSize: 12)),
                    ),
                    if (!spec.isBundledAsset) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 18,
                          color: AppColors.outline,
                        ),
                        tooltip: 'Delete model files',
                        onPressed: () => _handleDeleteModel(spec),
                      ),
                    ],
                  ],
                )
              else
                ElevatedButton.icon(
                  onPressed: () => _handleDownloadModel(spec),
                  icon: const Icon(Icons.download_rounded, size: 14),
                  label: const Text('Download', style: TextStyle(fontSize: 11.5)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primaryContainer,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: Size.zero,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            spec.summary,
            style: AppTypography.bodySm(color: AppColors.onSurfaceVariant)
                .copyWith(fontSize: 11.5),
          ),
          if (isDownloading) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress.fraction > 0 ? progress.fraction : null,
                minHeight: 5,
                color: AppColors.primary,
                backgroundColor: AppColors.surfaceContainer,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${(progress.fraction * 100).toStringAsFixed(0)}% • ${(progress.downloadedBytes / (1024 * 1024)).toStringAsFixed(1)} / ${(progress.totalBytes / (1024 * 1024)).toStringAsFixed(0)} MB (${progress.mbPerSec.toStringAsFixed(1)} MB/s)',
              style: AppTypography.bodySm(color: AppColors.primary)
                  .copyWith(fontSize: 10.5),
            ),
          ],
          if (!isDownloading && errorMsg != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: AppColors.error.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.error.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.error_outline, size: 15, color: AppColors.error),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      errorMsg,
                      style: AppTypography.bodySm(color: AppColors.error)
                          .copyWith(fontSize: 11),
                    ),
                  ),
                  InkWell(
                    onTap: () => ModelCatalogService.shared.clearError(spec.id),
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(Icons.close, size: 14, color: AppColors.error),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatusRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 108,
          child: Text(
            label,
            style: AppTypography.labelSm(color: AppColors.outline),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: AppTypography.bodySm(color: AppColors.onSurface),
          ),
        ),
      ],
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: AppTypography.headlineLg(color: color),
          ),
          const SizedBox(height: 2),
          Text(
            title,
            style: AppTypography.labelSm(color: AppColors.outline),
          ),
        ],
      ),
    );
  }

  Color _parseColor(String hex) {
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('FF$clean', radix: 16));
    } catch (_) {
      return AppColors.primary;
    }
  }

  Widget _buildArchivedHabitCard(Habit habit) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 38,
            decoration: BoxDecoration(
              color: _parseColor(habit.colorHex).withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  habit.title,
                  style: AppTypography.headlineSm(color: AppColors.onSurface),
                ),
                if (habit.description != null && habit.description!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    habit.description!,
                    style: AppTypography.bodySm(color: AppColors.outline),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            icon: const Icon(Icons.unarchive_outlined, size: 20, color: AppColors.primary),
            tooltip: 'Restore rhythm',
            onPressed: () {
              widget.habitController.unarchiveHabit(habit.id);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Restored rhythm: ${habit.title}'),
                  duration: const Duration(seconds: 2),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 20, color: AppColors.outline),
            tooltip: 'Delete permanently',
            onPressed: () => _confirmDelete(habit),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(Habit habit) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.surfaceContainerLowest,
        title: Text('Delete Permanently?', style: AppTypography.headlineSm(color: AppColors.error)),
        content: Text(
          'Permanently remove "${habit.title}"? Historical logs will be deleted.',
          style: AppTypography.bodySm(color: AppColors.onSurfaceVariant),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text('Cancel', style: AppTypography.labelMd(color: AppColors.outline)),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              widget.habitController.deleteHabit(habit.id);
            },
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Delete', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }
}
