import 'package:flutter/material.dart';

/// Signature "live" indicator for Dublin Live.
///
/// A small dot with a soft expanding ring — use it anywhere data is
/// real-time: vehicle rows, stop sheets, alert headers, map overlays.
/// Respects the user's reduced-motion accessibility setting.
class LivePulse extends StatefulWidget {
  final Color color;
  final double size;

  const LivePulse({
    super.key,
    this.color = const Color(0xFF2BD576),
    this.size = 9,
  });

  @override
  State<LivePulse> createState() => _LivePulseState();
}

class _LivePulseState extends State<LivePulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;

    final dot = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        color: widget.color,
        shape: BoxShape.circle,
      ),
    );

    if (reduceMotion) return dot;

    return SizedBox(
      width: widget.size * 2.6,
      height: widget.size * 2.6,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeOut.transform(_controller.value);
          return Stack(
            alignment: Alignment.center,
            children: [
              Container(
                width: widget.size * (1 + 1.6 * t),
                height: widget.size * (1 + 1.6 * t),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.color.withValues(alpha: (1 - t) * 0.35),
                ),
              ),
              dot,
            ],
          );
        },
      ),
    );
  }
}

/// "LIVE" pill with the pulse — drop into sheet headers and app bars.
class LiveBadge extends StatelessWidget {
  final Color color;

  const LiveBadge({super.key, this.color = const Color(0xFF2BD576)});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 3, 10, 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LivePulse(color: color, size: 7),
          const SizedBox(width: 4),
          Text(
            'LIVE',
            style: TextStyle(
              color: color,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}
