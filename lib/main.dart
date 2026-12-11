import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'controllers/checkin_controller.dart';
import 'controllers/coach_controller.dart';
import 'controllers/feed_controller.dart';
import 'controllers/habit_controller.dart';
import 'controllers/network_controller.dart';
import 'repositories/local_checkin_repository.dart';
import 'repositories/local_coach_repository.dart';
import 'repositories/local_feed_repository.dart';
import 'repositories/local_habit_repository.dart';
import 'repositories/local_network_repository.dart';
import 'screens/coach_screen.dart';
import 'screens/days_screen.dart';
import 'screens/feed_screen.dart';
import 'screens/home_screen.dart';
import 'screens/network_screen.dart';
import 'screens/profile_screen.dart';
import 'services/gemini_coach_service.dart';
import 'services/local_stt_service.dart';
import 'services/user_profile_service.dart';
import 'theme/app_theme.dart';
import 'widgets/app_header.dart';
import 'widgets/tend_bottom_nav_bar.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await UserProfileService.shared.load();
  runApp(const TendApp());
}

class TendApp extends StatelessWidget {
  final HabitController? habitController;
  final CheckInController? checkInController;
  final CoachController? coachController;
  final FeedController? feedController;
  final NetworkController? networkController;

  const TendApp({
    super.key,
    this.habitController,
    this.checkInController,
    this.coachController,
    this.feedController,
    this.networkController,
  });

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tend',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      home: MainScaffold(
        habitController: habitController,
        checkInController: checkInController,
        coachController: coachController,
        feedController: feedController,
        networkController: networkController,
      ),
    );
  }
}

class MainScaffold extends StatefulWidget {
  final HabitController? habitController;
  final CheckInController? checkInController;
  final CoachController? coachController;
  final FeedController? feedController;
  final NetworkController? networkController;

  const MainScaffold({
    super.key,
    this.habitController,
    this.checkInController,
    this.coachController,
    this.feedController,
    this.networkController,
  });

  @override
  State<MainScaffold> createState() => _MainScaffoldState();
}

class _MainScaffoldState extends State<MainScaffold> {
  int _currentIndex = 0;
  late final HabitController _habitController;
  late final CheckInController _checkInController;
  late final CoachController _coachController;
  late final FeedController _feedController;
  late final NetworkController _networkController;
  final TextEditingController _nameController = TextEditingController();

  @override
  void initState() {
    super.initState();
    UserProfileService.shared.addListener(_onProfileChange);
    if (!UserProfileService.shared.isLoaded) {
      UserProfileService.shared.load();
    }

    _habitController = widget.habitController ??
        HabitController(repository: LocalHabitRepository());
    _habitController.load();

    _checkInController = widget.checkInController ??
        CheckInController(repository: LocalCheckInRepository());
    _checkInController.loadCheckIns();

    _coachController = widget.coachController ??
        CoachController(
          repository: LocalCoachRepository(),
          coachService: GeminiCoachService(),
          habitController: _habitController,
          checkInController: _checkInController,
        );
    _coachController.loadConversation();
    _initOfflineEngines();

    _feedController = widget.feedController ??
        FeedController(repository: LocalFeedRepository());
    _feedController.loadArticles();

    _networkController = widget.networkController ??
        NetworkController(repository: LocalNetworkRepository());
    _networkController.loadCircles();
  }

  void _onProfileChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    UserProfileService.shared.removeListener(_onProfileChange);
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _initOfflineEngines() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedProvider = prefs.getString('tend_ai_provider');
      if (savedProvider == 'onDeviceHeuristic') {
        _coachController.coachService.setProvider(AiProvider.onDeviceHeuristic);
      } else {
        _coachController.coachService.setProvider(AiProvider.localLlm);
      }
      final savedModelPath = prefs.getString('tend_local_llm_path');
      // Initialize local LLM and Whisper STT silently on device (zero network)
      await _coachController.coachService.initializeLocalEngine(
        explicitModelPath: savedModelPath,
      );
      await LocalSttService.shared.initialize();
    } catch (_) {
      // Safe fallback in test or headless environments without native lib
    }
  }

  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfileScreen(
          habitController: _habitController,
          checkInController: _checkInController,
          coachController: _coachController,
        ),
      ),
    );
  }

  bool _isOpeningCoach = false;

  void _openCoach() {
    if (_isOpeningCoach) return;
    _isOpeningCoach = true;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CoachScreen(
          controller: _coachController,
          onOpenProfile: _openProfile,
        ),
      ),
    ).then((_) {
      if (mounted) {
        _isOpeningCoach = false;
      }
    });
  }

  Future<void> _submitName({bool skip = false}) async {
    final chosen = skip ? 'Friend' : _nameController.text.trim();
    if (!skip && chosen.isEmpty) return;
    await UserProfileService.shared.setUserName(chosen);
  }

  @override
  Widget build(BuildContext context) {
    final profile = UserProfileService.shared;
    if (!profile.isLoaded) {
      return const Scaffold(
        backgroundColor: Color(0xFFF6F1EA),
        body: SizedBox.shrink(),
      );
    }

    final screens = [
      HomeScreen(
        controller: _habitController,
        checkInController: _checkInController,
      ),
      FeedScreen(
        controller: _feedController,
        coachController: _coachController,
        onOpenProfile: _openProfile,
      ),
      NetworkScreen(
        controller: _networkController,
      ),
      DaysScreen(
        checkInController: _checkInController,
        habitController: _habitController,
      ),
    ];

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 350),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: !profile.hasCustomName
          ? _buildWelcomeNameScreen(context)
          : Scaffold(
              key: const ValueKey('main_scaffold'),
              appBar: AppHeader(
                onSearchTap: () {},
                onProfileTap: _openProfile,
              ),
              body: IndexedStack(
                index: _currentIndex,
                children: screens,
              ),
              bottomNavigationBar: TendBottomNavBar(
                currentIndex: _currentIndex,
                onTabSelected: (index) {
                  setState(() {
                    _currentIndex = index;
                  });
                },
                onVoiceTap: _openCoach,
              ),
            ),
    );
  }

  Widget _buildWelcomeNameScreen(BuildContext context) {
    return Scaffold(
      key: const ValueKey('welcome_name_screen'),
      backgroundColor: const Color(0xFFF6F1EA),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Image.asset(
                    'assets/images/logo.png',
                    height: 52,
                    errorBuilder: (_, _, _) => const Icon(
                      Icons.spa_outlined,
                      size: 48,
                      color: Color(0xFF6B4E37),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'Welcome to Tend',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                          fontFamily: 'Newsreader',
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'A quiet space for daily rhythms. What name should we greet you with?',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: const Color(0xFF7B6F63),
                        ),
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: _nameController,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _submitName(),
                    textAlign: TextAlign.center,
                    decoration: InputDecoration(
                      hintText: 'Enter your first name',
                      filled: true,
                      fillColor: Colors.white,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Color(0xFFE5DDD3)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: const BorderSide(color: Color(0xFFE5DDD3)),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: _nameController.text.trim().isEmpty
                          ? null
                          : () => _submitName(),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF6B4E37),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        elevation: 0,
                      ),
                      child: const Text(
                        'Begin my rhythm',
                        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => _submitName(skip: true),
                    child: const Text(
                      'Skip for now',
                      style: TextStyle(color: Color(0xFF7B6F63)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
