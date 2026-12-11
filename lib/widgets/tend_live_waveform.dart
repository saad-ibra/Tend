import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Formats a recording duration as m:ss (e.g., 0:04).
String formatVoiceDuration(Duration d) {
  final totalSecs = d.inSeconds;
  final mins = totalSecs ~/ 60;
  final secs = totalSecs % 60;
  return '$mins:${secs.toString().padLeft(2, '0')}';
}

/// Real-time wabi-sabi audio waveform driven by microphone RMS levels.
/// Smoothly shifts recent samples left-to-right at 60fps so users get
/// immediate visual confirmation that their voice is being captured.
class TendLiveWaveform extends StatefulWidget {
  final double amplitude;
  final bool isActive;
  final int barCount;
  final double height;
  final Color activeColor;
  final Color inactiveColor;

  const TendLiveWaveform({
    super.key,
    required this.amplitude,
    this.isActive = true,
    this.barCount = 28,
    this.height = 28,
    this.activeColor = AppColors.primary,
    this.inactiveColor = AppColors.caramelMid,
  });

  @override
  State<TendLiveWaveform> createState() => _TendLiveWaveformState();
}

class _TendLiveWaveformState extends State<TendLiveWaveform>
    with SingleTickerProviderStateMixin {
  late final AnimationController _tickerController;
  late final List<double> _history;
  double _smoothedLevel = 0.08;
  int _lastShiftTick = 0;

  @override
  void initState() {
    super.initState();
    _history = List<double>.filled(widget.barCount, 0.12);
    _tickerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.isActive) {
      _tickerController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant TendLiveWaveform oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !_tickerController.isAnimating) {
      _tickerController.repeat();
    } else if (!widget.isActive && _tickerController.isAnimating) {
      _tickerController.stop();
    }

    // Fast attack, smooth organic release
    final target = widget.amplitude.clamp(0.0, 1.0);
    if (target > _smoothedLevel) {
      _smoothedLevel = _smoothedLevel * 0.35 + target * 0.65;
    } else {
      _smoothedLevel = _smoothedLevel * 0.72 + target * 0.28;
    }
  }

  void _stepWaveform() {
    final nowTick = DateTime.now().millisecondsSinceEpoch ~/ 45;
    if (nowTick == _lastShiftTick) return;
    _lastShiftTick = nowTick;

    // Gentle decay on incoming level between audio events
    _smoothedLevel = (_smoothedLevel * 0.90).clamp(0.06, 1.0);

    for (int i = 0; i < _history.length - 1; i++) {
      _history[i] = _history[i + 1];
    }

    final phase = _tickerController.value * 2 * math.pi;
    final organicRipple = 0.05 * math.sin(phase * 3.0 + nowTick * 0.4).abs();
    final sample = (_smoothedLevel + organicRipple).clamp(0.10, 1.0);
    _history[_history.length - 1] = sample;
  }

  @override
  void dispose() {
    _tickerController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;

    return AnimatedBuilder(
      animation: _tickerController,
      builder: (context, _) {
        if (widget.isActive && !reduceMotion) {
          _stepWaveform();
        }
        return SizedBox(
          height: widget.height,
          width: double.infinity,
          child: CustomPaint(
            painter: _WaveformBarsPainter(
              levels: _history,
              phase: reduceMotion ? 0.0 : _tickerController.value * 2 * math.pi,
              activeColor: widget.activeColor,
              inactiveColor: widget.inactiveColor,
              isActive: widget.isActive,
            ),
          ),
        );
      },
    );
  }
}

class _WaveformBarsPainter extends CustomPainter {
  final List<double> levels;
  final double phase;
  final Color activeColor;
  final Color inactiveColor;
  final bool isActive;

  const _WaveformBarsPainter({
    required this.levels,
    required this.phase,
    required this.activeColor,
    required this.inactiveColor,
    required this.isActive,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (levels.isEmpty || size.width <= 0 || size.height <= 0) return;

    final count = levels.length;
    final slotWidth = size.width / count;
    final barWidth = math.max(2.2, math.min(4.0, slotWidth * 0.56));
    final centerY = size.height / 2;
    final minBarH = math.max(3.5, size.height * 0.16);
    final maxBarH = size.height * 0.92;

    for (int i = 0; i < count; i++) {
      final raw = levels[i];
      // Slight symmetric bell weighting across center + animated micro-wave
      final env = 0.72 + 0.28 * math.sin((i / (count - 1)) * math.pi);
      final micro = isActive ? 0.04 * math.sin(phase * 2 + i * 0.45) : 0.0;
      final level = (raw * env + micro).clamp(0.08, 1.0);
      final barH = (minBarH + (maxBarH - minBarH) * level).clamp(minBarH, maxBarH);

      final x = i * slotWidth + (slotWidth - barWidth) / 2;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(x + barWidth / 2, centerY),
          width: barWidth,
          height: barH,
        ),
        Radius.circular(barWidth / 2),
      );

      final recency = i / (count - 1);
      final paint = Paint()
        ..color = Color.lerp(
          inactiveColor.withValues(alpha: 0.42 + 0.35 * recency),
          activeColor,
          (level * 0.65 + recency * 0.35).clamp(0.0, 1.0),
        )!;
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformBarsPainter oldDelegate) => true;
}

/// Pulsing terracotta/crimson live recording dot for visual clarity.
class TendPulsingDot extends StatefulWidget {
  final Color color;
  final double size;

  const TendPulsingDot({
    super.key,
    this.color = const Color(0xFFB33A2E),
    this.size = 9,
  });

  @override
  State<TendPulsingDot> createState() => _TendPulsingDotState();
}

class _TendPulsingDotState extends State<TendPulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final v = _controller.value;
        return Container(
          width: widget.size + 4,
          height: widget.size + 4,
          alignment: Alignment.center,
          child: Container(
            width: widget.size * (0.82 + 0.25 * v),
            height: widget.size * (0.82 + 0.25 * v),
            decoration: BoxDecoration(
              color: widget.color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: widget.color.withValues(alpha: 0.28 + 0.32 * v),
                  blurRadius: 6 + 4 * v,
                  spreadRadius: 1.5 * v,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
