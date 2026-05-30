import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme_ext.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/vehicles_provider.dart';
import '../../../services/google_directions_service.dart';
import 'car_route_screen.dart';
import 'journey_result_screen.dart';

enum _Filter { drive, bus, train }

class JourneyOptionsScreen extends ConsumerStatefulWidget {
  final double fromLat, fromLng, toLat, toLng;
  final String fromLabel, toLabel;

  const JourneyOptionsScreen({
    super.key,
    required this.fromLat,
    required this.fromLng,
    required this.toLat,
    required this.toLng,
    required this.fromLabel,
    required this.toLabel,
  });

  @override
  ConsumerState<JourneyOptionsScreen> createState() =>
      _JourneyOptionsScreenState();
}

class _JourneyOptionsScreenState extends ConsumerState<JourneyOptionsScreen> {
  List<JourneyResult>? _allRoutes;
  CarRouteResult? _carRoute;
  bool _loading = true;
  _Filter _filter = _Filter.drive;
  int _offsetMinutes = 0;
  bool _leaveNow = true;

  List<JourneyResult> get _filtered {
    final all = List<JourneyResult>.from(_allRoutes ?? [])
      ..sort((a, b) => a.totalDurationSecs.compareTo(b.totalDurationSecs));
    switch (_filter) {
      case _Filter.bus:
        return all
            .where((r) => r.steps.every((s) =>
                s.mode == StepMode.walking || s.vehicleType == 'BUS'))
            .toList();
      case _Filter.train:
        return all
            .where((r) => r.steps.any((s) =>
                s.mode == StepMode.transit &&
                (s.vehicleType == 'HEAVY_RAIL' ||
                    s.vehicleType == 'TRAM' ||
                    s.vehicleType == 'SUBWAY')))
            .toList();
      case _Filter.drive:
        return [];
    }
  }

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() => _loading = true);
    final depTime = _leaveNow
        ? null
        : DateTime.now().add(Duration(minutes: _offsetMinutes));

    // Fire both requests in parallel
    final transitFuture = GoogleDirectionsService.getTransitDirections(
      fromLat: widget.fromLat,
      fromLng: widget.fromLng,
      toLat: widget.toLat,
      toLng: widget.toLng,
      departureTime: depTime,
    );
    final carFuture = GoogleDirectionsService.getCarRoute(
      fromLat: widget.fromLat,
      fromLng: widget.fromLng,
      toLat: widget.toLat,
      toLng: widget.toLng,
    );

    final transitRoutes = await transitFuture;
    final carRoute = await carFuture;

    if (!mounted) return;
    setState(() {
      _allRoutes = transitRoutes;
      _carRoute = carRoute;
      _loading = false;
    });
  }

  void _setLeaveNow() {
    setState(() {
      _leaveNow = true;
      _offsetMinutes = 0;
    });
    _fetch();
  }

  void _adjustOffset(int delta) {
    final next = (_offsetMinutes + delta).clamp(0, 12 * 60);
    if (next == _offsetMinutes && _leaveNow == false) return;
    setState(() {
      _leaveNow = false;
      _offsetMinutes = next;
    });
    _fetch();
  }

  String get _timeLabel {
    if (_leaveNow) return 'Now';
    if (_offsetMinutes < 60) return '+$_offsetMinutes min';
    final h = _offsetMinutes ~/ 60;
    final m = _offsetMinutes % 60;
    return m == 0 ? '+${h}h' : '+${h}h ${m}m';
  }

  // Returns live vehicles within ~400 m of the origin, filtered by type.
  List<VehiclePosition> _nearbyLive(List<VehiclePosition> all) {
    const maxDistM = 400.0;
    final want = _filter == _Filter.bus
        ? {RouteType.bus}
        : {RouteType.dart, RouteType.rail, RouteType.luasRed, RouteType.luasGreen};

    return all.where((v) {
      if (!want.contains(v.routeType)) return false;
      final dLat = (v.latitude - widget.fromLat) * 111320;
      final dLng = (v.longitude - widget.fromLng) * 78846;
      return math.sqrt(dLat * dLat + dLng * dLng) <= maxDistM;
    }).toList();
  }

  static int _distM(double fromLat, double fromLng, VehiclePosition v) {
    final dLat = (v.latitude - fromLat) * 111320;
    final dLng = (v.longitude - fromLng) * 78846;
    return math.sqrt(dLat * dLat + dLng * dLng).round();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final vehicles =
        ref.watch(vehiclesProvider).valueOrNull ?? const [];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.toLabel,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              'From ${widget.fromLabel}',
              style: TextStyle(fontSize: 11, color: context.textSecondary),
            ),
          ],
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Departure time bar ─────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                GestureDetector(
                  onTap: _setLeaveNow,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 9),
                    decoration: BoxDecoration(
                      color: _leaveNow
                          ? context.primaryColor
                          : context.cardColor,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: _leaveNow
                            ? context.primaryColor
                            : context.borderColor,
                      ),
                    ),
                    child: Text(
                      'Leave now',
                      style: TextStyle(
                        color:
                            _leaveNow ? Colors.white : context.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),

                const SizedBox(width: 10),

                GestureDetector(
                  onTap: _fetch,
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: context.cardColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: context.borderColor),
                    ),
                    child: Icon(Icons.refresh_rounded,
                        size: 18, color: context.textSecondary),
                  ),
                ),

                const Spacer(),

                Container(
                  decoration: BoxDecoration(
                    color: context.cardColor,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: context.borderColor),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _StepBtn(
                        icon: Icons.chevron_left_rounded,
                        onTap: () => _adjustOffset(-15),
                        enabled: !_leaveNow && _offsetMinutes > 0,
                        color: context.textSecondary,
                      ),
                      Padding(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          _timeLabel,
                          style: TextStyle(
                            color: context.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      _StepBtn(
                        icon: Icons.chevron_right_rounded,
                        onTap: () => _adjustOffset(15),
                        enabled: true,
                        color: context.textSecondary,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Filter tabs ────────────────────────────────────────────────────
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(
              children: [
                _FilterTab(
                  icon: Icons.directions_car_rounded,
                  label: 'Fastest Route',
                  selected: _filter == _Filter.drive,
                  onTap: () => setState(() => _filter = _Filter.drive),
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _FilterTab(
                  icon: Icons.directions_bus_rounded,
                  label: 'Bus',
                  selected: _filter == _Filter.bus,
                  onTap: () => setState(() => _filter = _Filter.bus),
                  isDark: isDark,
                ),
                const SizedBox(width: 8),
                _FilterTab(
                  icon: Icons.train_rounded,
                  label: 'Train / Luas',
                  selected: _filter == _Filter.train,
                  onTap: () => setState(() => _filter = _Filter.train),
                  isDark: isDark,
                ),
              ],
            ),
          ),

          const Divider(height: 1),

          // ── Content ────────────────────────────────────────────────────────
          Expanded(
            child: _loading
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircularProgressIndicator(
                            color: context.primaryColor, strokeWidth: 2),
                        const SizedBox(height: 16),
                        Text('Finding routes…',
                            style: TextStyle(
                                color: context.textSecondary, fontSize: 14)),
                      ],
                    ),
                  )
                : _filter == _Filter.drive
                    ? _buildDriveView(context)
                    : _filtered.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.directions_off_rounded,
                                    size: 48,
                                    color: context.textSecondary),
                                const SizedBox(height: 16),
                                Text(
                                  'No routes found.',
                                  style: TextStyle(
                                      color: context.textSecondary,
                                      fontSize: 14),
                                ),
                              ],
                            ),
                          )
                        : _buildTransitList(context, vehicles),
          ),
        ],
      ),
    );
  }

  Widget _buildTransitList(
      BuildContext context, List<VehiclePosition> allVehicles) {
    final nearby = _nearbyLive(allVehicles);
    final routes = _filtered;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        // ── Live vehicles nearby ─────────────────────────────────────────
        if (nearby.isNotEmpty) ...[
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: const BoxDecoration(
                  color: Color(0xFFE53935),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'LIVE NEAR YOU',
                style: TextStyle(
                  color: context.textSecondary,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: nearby.map((v) {
                final distM = _distM(widget.fromLat, widget.fromLng, v);
                final distLabel =
                    distM < 100 ? '<100m' : '~${(distM / 100).round() * 100}m';
                final parts = v.routeId.trim().split(RegExp(r'\s+'));
                final label = parts.length >= 2 ? parts[1] : parts[0];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: v.routeType.color,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(v.routeType.icon,
                            size: 14, color: Colors.white),
                        const SizedBox(width: 6),
                        Text(
                          label,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          distLabel,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: context.borderColor),
          const SizedBox(height: 12),
        ],

        // ── Scheduled routes label ────────────────────────────────────────
        Text(
          'NEXT SCHEDULED',
          style: TextStyle(
            color: context.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.8,
          ),
        ),
        const SizedBox(height: 10),

        // ── Scheduled route cards ─────────────────────────────────────────
        if (routes.isEmpty)
          Center(
            child: Padding(
              padding: const EdgeInsets.only(top: 32),
              child: Column(
                children: [
                  Icon(Icons.directions_off_rounded,
                      size: 48, color: context.textSecondary),
                  const SizedBox(height: 16),
                  Text('No routes found.',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 14)),
                ],
              ),
            ),
          )
        else
          ...routes.asMap().entries.map((e) {
            final i = e.key;
            return Padding(
              padding: EdgeInsets.only(bottom: i < routes.length - 1 ? 10 : 0),
              child: _RouteCard(
                route: e.value,
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => JourneyResultScreen(
                      fromLat: widget.fromLat,
                      fromLng: widget.fromLng,
                      toLat: widget.toLat,
                      toLng: widget.toLng,
                      fromLabel: widget.fromLabel,
                      toLabel: widget.toLabel,
                      preloaded: e.value,
                    ),
                  ),
                ),
              ),
            );
          }),
      ],
    );
  }

  Widget _buildDriveView(BuildContext context) {
    if (_carRoute == null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.directions_car_rounded,
                size: 48, color: context.textSecondary),
            const SizedBox(height: 16),
            Text('Car route unavailable.',
                style:
                    TextStyle(color: context.textSecondary, fontSize: 14)),
          ],
        ),
      );
    }

    final car = _carRoute!;

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Tappable drive card → opens map
          Material(
            color: context.cardColor,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => CarRouteScreen(
                    fromLat: widget.fromLat,
                    fromLng: widget.fromLng,
                    toLat: widget.toLat,
                    toLng: widget.toLng,
                    fromLabel: widget.fromLabel,
                    toLabel: widget.toLabel,
                    route: car,
                  ),
                ),
              ),
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: context.borderColor),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFF4CAF50).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(Icons.directions_car_rounded,
                          color: Color(0xFF4CAF50), size: 28),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            car.durationText,
                            style: TextStyle(
                              color: context.textPrimary,
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            car.distanceText,
                            style: TextStyle(
                                color: context.textSecondary, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF4CAF50),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Text(
                            'Fastest Route',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Tap to view map',
                          style: TextStyle(
                              color: context.textSecondary, fontSize: 11),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 20),

          // Comparison: fastest transit
          if ((_allRoutes ?? []).isNotEmpty) ...[
            Text(
              'vs. transit',
              style: TextStyle(
                  color: context.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Builder(builder: (ctx) {
              final fastest = (List<JourneyResult>.from(_allRoutes!))
                ..sort((a, b) =>
                    a.totalDurationSecs.compareTo(b.totalDurationSecs));
              final best = fastest.first;
              final transitMins = best.totalDurationSecs ~/ 60;
              final carMins = car.durationSecs ~/ 60;
              final diff = transitMins - carMins;
              return Material(
                color: context.cardColor,
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: context.borderColor),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.directions_transit_rounded,
                          color: context.textSecondary, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Fastest transit: ${best.totalDurationText}',
                          style: TextStyle(
                              color: context.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (diff > 0)
                        Text(
                          '+$diff min slower',
                          style: const TextStyle(
                              color: Color(0xFFE57373),
                              fontSize: 12,
                              fontWeight: FontWeight.w600),
                        )
                      else if (diff < 0)
                        Text(
                          '${-diff} min faster',
                          style: const TextStyle(
                              color: Color(0xFF66BB6A),
                              fontSize: 12,
                              fontWeight: FontWeight.w600),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}

// ── Stepper button ─────────────────────────────────────────────────────────────

class _StepBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final bool enabled;
  final Color color;

  const _StepBtn(
      {required this.icon,
      required this.onTap,
      required this.enabled,
      required this.color});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Icon(icon,
            size: 22,
            color: enabled ? color : color.withValues(alpha: 0.3)),
      ),
    );
  }
}

// ── Filter tab ─────────────────────────────────────────────────────────────────

class _FilterTab extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final bool isDark;

  const _FilterTab({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? context.primaryColor.withValues(alpha: 0.15)
              : context.cardColor,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: selected ? context.primaryColor : context.borderColor,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon,
                size: 15,
                color: selected
                    ? context.primaryColor
                    : context.textSecondary),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: selected
                    ? context.primaryColor
                    : context.textSecondary,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Route card ─────────────────────────────────────────────────────────────────

class _RouteCard extends StatelessWidget {
  final JourneyResult route;
  final VoidCallback onTap;

  const _RouteCard({required this.route, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final chips = route.modeChips;
    final countdown = route.departureCountdown;

    return Material(
      color: context.cardColor,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: context.borderColor),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Times + duration
                    Row(
                      children: [
                        if (route.departureTime != null &&
                            route.arrivalTime != null) ...[
                          Text(
                            route.departureTime!,
                            style: TextStyle(
                              color: context.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 5),
                            child: Text('→',
                                style: TextStyle(
                                    color: context.textSecondary,
                                    fontSize: 14)),
                          ),
                          Text(
                            route.arrivalTime!,
                            style: TextStyle(
                              color: context.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                        const Spacer(),
                        Text(
                          route.totalDurationText,
                          style: TextStyle(
                            color: context.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),

                    // Departure countdown
                    if (countdown != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        'Departs $countdown',
                        style: TextStyle(
                          color: countdown == 'Now' || countdown.startsWith('in 1')
                              ? const Color(0xFF66BB6A)
                              : context.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],

                    const SizedBox(height: 10),

                    // Mode chips
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (int i = 0; i < chips.length; i++) ...[
                            if (i > 0)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 4),
                                child: Icon(Icons.chevron_right_rounded,
                                    size: 14,
                                    color: context.textSecondary),
                              ),
                            _ModeChip(
                                label: chips[i].label,
                                isWalk: chips[i].isWalk),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded,
                  color: Colors.grey.shade400, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Mode chip ──────────────────────────────────────────────────────────────────

class _ModeChip extends StatelessWidget {
  final String label;
  final bool isWalk;

  const _ModeChip({required this.label, required this.isWalk});

  @override
  Widget build(BuildContext context) {
    if (isWalk) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: context.isDark
              ? const Color(0xFF3A3A3A)
              : const Color(0xFFEEEEEE),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.directions_walk_rounded,
                size: 14,
                color:
                    context.isDark ? Colors.white70 : Colors.black54),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: context.isDark ? Colors.white70 : Colors.black54,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFFFC107),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.directions_bus_rounded,
              size: 14, color: Colors.black87),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.black87,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
