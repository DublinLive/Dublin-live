import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/widgets/live_pulse.dart';
import '../../../models/bus_stop.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';

/// Stop detail sheet — theme-aware (light + dark), livery-coloured route
/// chips, and staggered slide-in arrival rows with animated ETAs.
class StopBottomSheet extends StatelessWidget {
  final BusStop stop;
  final List<VehiclePosition> nearbyVehicles;

  const StopBottomSheet({
    super.key,
    required this.stop,
    required this.nearbyVehicles,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final surface = isDark ? const Color(0xFF161B22) : Colors.white;
    final textPrimary = cs.onSurface;
    final textMuted = cs.onSurface.withValues(alpha: 0.55);
    final hairline = theme.dividerColor.withValues(alpha: isDark ? 0.6 : 1.0);

    // Accent comes from the stop's dominant transit mode.
    final accent = (stop.routes.isNotEmpty
            ? RouteType.fromRouteId(stop.routes.first)
            : RouteType.bus)
        .color;

    final sorted = [...nearbyVehicles]..sort((a, b) =>
        _distanceM(stop.lat, stop.lng, a.latitude, a.longitude).compareTo(
            _distanceM(stop.lat, stop.lng, b.latitude, b.longitude)));

    return Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: hairline)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Drag handle
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: textMuted.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Header
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.directions_bus_rounded,
                    color: accent, size: 23),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stop.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Stop #${stop.id} · ${stop.routes.length} route${stop.routes.length == 1 ? '' : 's'}',
                      style: TextStyle(color: textMuted, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              if (sorted.isNotEmpty) const LiveBadge(),
            ],
          ),

          // Route chips — coloured by transit mode livery
          if (stop.routes.isNotEmpty) ...[
            const SizedBox(height: 16),
            _SectionLabel('Routes', color: textMuted),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: stop.routes.map((r) {
                final mode = RouteType.fromRouteId(r);
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: mode.color.withValues(alpha: isDark ? 0.20 : 0.10),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: mode.color.withValues(alpha: 0.45)),
                  ),
                  child: Text(
                    r,
                    style: TextStyle(
                      color: isDark
                          ? Color.lerp(mode.color, Colors.white, 0.35)
                          : mode.color,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                );
              }).toList(),
            ),
          ],

          const SizedBox(height: 18),

          // Approaching vehicles
          Row(
            children: [
              _SectionLabel('Approaching', color: textMuted),
              if (sorted.isNotEmpty) ...[
                const SizedBox(width: 6),
                Text(
                  '${sorted.length} tracked',
                  style: TextStyle(
                    color: accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),

          if (sorted.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Icon(Icons.radar_rounded, color: textMuted, size: 16),
                  const SizedBox(width: 8),
                  Text(
                    'No live vehicles tracked nearby',
                    style: TextStyle(color: textMuted, fontSize: 13),
                  ),
                ],
              ),
            )
          else
            ...sorted.take(4).toList().asMap().entries.map((entry) {
              final i = entry.key;
              final v = entry.value;
              final dist =
                  _distanceM(stop.lat, stop.lng, v.latitude, v.longitude);
              final etaMins = (v.speedMps != null && v.speedMps! > 0.5)
                  ? (dist / v.speedMps! / 60).ceil()
                  : null;
              return _Staggered(
                index: i,
                child: _ArrivalRow(
                  mode: v.routeType,
                  label: _routeLabel(v.routeId),
                  distance: dist,
                  etaMins: etaMins,
                  textPrimary: textPrimary,
                  textMuted: textMuted,
                  hairline: hairline,
                  isDark: isDark,
                ),
              );
            }),

          SizedBox(height: MediaQuery.of(context).padding.bottom + 14),
        ],
      ),
    );
  }

  static String _routeLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    return raw.length > 5 ? raw.substring(0, 5) : raw;
  }

  /// Approximate surface distance in metres between two lat/lng points.
  static double _distanceM(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLng = (lng2 - lng1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }
}

/// One arrival row: livery pill, distance, animated ETA.
class _ArrivalRow extends StatelessWidget {
  final RouteType mode;
  final String label;
  final double distance;
  final int? etaMins;
  final Color textPrimary;
  final Color textMuted;
  final Color hairline;
  final bool isDark;

  const _ArrivalRow({
    required this.mode,
    required this.label,
    required this.distance,
    required this.etaMins,
    required this.textPrimary,
    required this.textMuted,
    required this.hairline,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: mode.color.withValues(alpha: isDark ? 0.07 : 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: hairline),
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: mode.color,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mode.label,
                  style: TextStyle(
                    color: textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  distance < 1000
                      ? '${distance.round()} m away'
                      : '${(distance / 1000).toStringAsFixed(1)} km away',
                  style: TextStyle(color: textMuted, fontSize: 12),
                ),
              ],
            ),
          ),
          if (etaMins != null)
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: etaMins!.toDouble()),
              duration: const Duration(milliseconds: 700),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${value.round()}',
                    style: TextStyle(
                      color: mode.color,
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                      height: 1.0,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    'min',
                    style: TextStyle(
                      color: textMuted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Slide-up + fade entrance, staggered by row index.
class _Staggered extends StatelessWidget {
  final int index;
  final Widget child;

  const _Staggered({required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) return child;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 320 + index * 90),
      curve: Curves.easeOutCubic,
      builder: (context, t, c) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - t)),
          child: c,
        ),
      ),
      child: child,
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  final Color color;

  const _SectionLabel(this.text, {required this.color});

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        color: color,
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.1,
      ),
    );
  }
}
