import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme_ext.dart';
import '../../../models/route_type.dart';
import '../../../models/trip_update.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/alerts_provider.dart';

class VehicleBottomSheet extends ConsumerWidget {
  final VehiclePosition vehicle;
  const VehicleBottomSheet({super.key, required this.vehicle});

  /// Extract human-readable route number from TFI format "operator route dir access".
  static String displayLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    return raw.length > 6 ? raw.substring(0, 6) : raw;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final type = vehicle.routeType;
    final label = displayLabel(vehicle.routeId);
    final kmh = vehicle.speedKmh;
    final isMoving = (kmh ?? 0) >= 2;

    // Find matching alert for this route (by display label)
    final alertsAsync = ref.watch(alertsProvider);
    final RouteAlert? alert = alertsAsync.valueOrNull?.firstWhere(
      (a) => displayLabel(a.routeId) == label,
      orElse: () => RouteAlert(
        routeId: vehicle.routeId,
        type: type,
        maxDelaySeconds: 0,
        affectedTrips: 0,
        totalTrips: 0,
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ── Drag handle ──────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Container(
              width: 40, height: 4,
              decoration: BoxDecoration(
                color: context.borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // ── Route banner ─────────────────────────────────────────────
          _RouteBanner(vehicle: vehicle, label: label),

          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Column(
              children: [
                // ── Speed + direction ────────────────────────────────
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _SpeedCard(
                          speed: kmh,
                          isMoving: isMoving,
                          routeType: type,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _DirectionCard(
                          bearing: vehicle.bearing,
                          lat: vehicle.latitude,
                          lng: vehicle.longitude,
                          routeType: type,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // ── Delay + live status strip ────────────────────────
                _LiveStatusRow(vehicle: vehicle, alert: alert, label: label),

                const SizedBox(height: 12),

                // ── Stats row ────────────────────────────────────────
                _StatsRow(vehicle: vehicle),

                const SizedBox(height: 12),

                // ── View all vehicles button ─────────────────────────
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: type.color,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: Icon(type.icon, size: 18),
                    label: Text(
                      'All $label vehicles on map',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15),
                    ),
                    onPressed: () {
                      Navigator.of(context).pop();
                      context.push(
                          '/routes/${Uri.encodeComponent(vehicle.routeId)}');
                    },
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

// ── Route banner ──────────────────────────────────────────────────────────────

class _RouteBanner extends StatelessWidget {
  final VehiclePosition vehicle;
  final String label;
  const _RouteBanner({required this.vehicle, required this.label});

  static const _destinations = {
    'G2': 'Finglas ↔ Brides Glen',
    'G1': 'Finglas ↔ Sandyford',
    '15': 'Clongriffin ↔ Rathfarnham',
    '15A': 'City Centre ↔ Rathfarnham',
    '16': 'City Centre ↔ Ballinteer',
    '27': 'City Centre ↔ Jobstown',
    '38': 'City Centre ↔ Damastown',
    '39A': 'City Centre ↔ Ongar',
    '40': 'Liffey Valley ↔ City Centre',
    '41': 'City Centre ↔ Swords',
    '44': 'City Centre ↔ Enniskerry',
    '46A': 'City Centre ↔ Dún Laoghaire',
    '49': 'City Centre ↔ Tallaght',
    '66': 'City Centre ↔ Maynooth',
    '77A': 'City Centre ↔ Tallaght',
    '84': 'City Centre ↔ Blackrock',
    '102': 'City Centre ↔ Sutton',
    '116': 'City Centre ↔ Bray',
    '130': 'City Centre ↔ Howth',
    '145': 'City Centre ↔ Heuston',
    '747': 'City Centre ↔ Dublin Airport',
    'E1': 'Clongriffin ↔ Brides Glen',
    'E2': 'Clongriffin ↔ Sandyford',
    'H1': 'Hansfield ↔ UCD',
    'H2': 'Hansfield ↔ Brides Glen',
    'H3': 'Blanchardstown ↔ Sandyford',
    'C1': 'Lucan ↔ City Centre',
    'C2': 'Clondalkin ↔ City Centre',
    'C4': 'Citywest ↔ City Centre',
    'S8': 'Saggart ↔ City Centre',
    'DART': 'Malahide / Howth ↔ Greystones',
    'GREEN': "Broombridge ↔ Bride's Glen",
    'RED': 'Saggart / Tallaght ↔ The Point',
  };

  @override
  Widget build(BuildContext context) {
    final type = vehicle.routeType;
    final dest = _destinations[label.toUpperCase()];

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            type.color,
            Color.lerp(type.color, Colors.black, 0.30)!,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FittedBox(
                  alignment: Alignment.centerLeft,
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label.isNotEmpty ? label : '—',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 64,
                      fontWeight: FontWeight.bold,
                      height: 1.0,
                      letterSpacing: -1,
                    ),
                  ),
                ),
                if (dest != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      const Icon(Icons.route, size: 12, color: Colors.white60),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          dest,
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 11),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 16),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Icon(type.icon, color: Colors.white70, size: 26),
              const SizedBox(height: 4),
              Text(type.label,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
              if (vehicle.vehicleLabel?.isNotEmpty == true) ...[
                const SizedBox(height: 2),
                Text(vehicle.vehicleLabel!,
                    style: const TextStyle(
                        color: Colors.white54, fontSize: 11)),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// ── Live status strip ─────────────────────────────────────────────────────────

class _LiveStatusRow extends StatelessWidget {
  final VehiclePosition vehicle;
  final RouteAlert? alert;
  final String label;

  const _LiveStatusRow(
      {required this.vehicle, required this.alert, required this.label});

  static String _areaLabel(double lat, double lng) {
    if (lat > 53.42) return 'North County Dublin';
    if (lat > 53.38) return 'North Dublin';
    if (lat < 53.28) return 'South County Dublin';
    if (lat < 53.32) return 'South Dublin';
    if (lng < -6.35) return 'West Dublin';
    if (lng > -6.18) return 'East Dublin';
    return 'City Centre';
  }

  @override
  Widget build(BuildContext context) {
    final level = alert?.level ?? AlertLevel.onTime;
    final isDelayed = level != AlertLevel.onTime;
    final delayColor = level.color;
    final area = _areaLabel(vehicle.latitude, vehicle.longitude);

    return Row(
      children: [
        // Delay pill
        Expanded(
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: delayColor.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: delayColor.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  isDelayed
                      ? Icons.warning_amber_rounded
                      : Icons.check_circle_outline,
                  size: 16,
                  color: delayColor,
                ),
                const SizedBox(width: 6),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isDelayed
                          ? alert!.maxDelayLabel
                          : 'On Time',
                      style: TextStyle(
                        color: delayColor,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      isDelayed
                          ? '${alert!.affectedTrips} trip${alert!.affectedTrips != 1 ? 's' : ''} affected'
                          : 'No delays reported',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 10),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        const SizedBox(width: 12),

        // Area pill
        Expanded(
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: context.cardColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.borderColor),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.location_on_outlined,
                    size: 16, color: context.textSecondary),
                const SizedBox(width: 6),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        area,
                        style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        'Current area',
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 10),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ── Speed card ────────────────────────────────────────────────────────────────

class _SpeedCard extends StatelessWidget {
  final double? speed;
  final bool isMoving;
  final RouteType routeType;

  const _SpeedCard(
      {required this.speed,
      required this.isMoving,
      required this.routeType});

  Color _speedColor() {
    if (!isMoving || speed == null) return const Color(0xFF9E9E9E);
    final pct = speed! / routeType.typicalMaxSpeedKmh;
    if (pct >= 0.65) return const Color(0xFF4CAF50);
    if (pct >= 0.30) return const Color(0xFF2196F3);
    if (pct >= 0.10) return const Color(0xFFFF9800);
    return const Color(0xFF9E9E9E);
  }

  @override
  Widget build(BuildContext context) {
    final c = _speedColor();
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            isMoving && speed != null ? '${speed!.round()}' : '—',
            style: TextStyle(
              color: c,
              fontSize: 52,
              fontWeight: FontWeight.w900,
              height: 1.0,
            ),
          ),
          Text(
            'km/h',
            style: TextStyle(
                color: c.withValues(alpha: 0.7),
                fontSize: 12,
                fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 8, height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isMoving
                      ? const Color(0xFF4CAF50)
                      : context.textSecondary,
                  boxShadow: isMoving
                      ? [
                          BoxShadow(
                              color:
                                  const Color(0xFF4CAF50).withValues(alpha: 0.5),
                              blurRadius: 5)
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                isMoving ? 'Moving' : 'Stationary',
                style: TextStyle(
                  color: context.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Direction card ────────────────────────────────────────────────────────────

class _DirectionCard extends StatelessWidget {
  final double? bearing;
  final double lat, lng;
  final RouteType routeType;

  const _DirectionCard(
      {required this.bearing,
      required this.lat,
      required this.lng,
      required this.routeType});

  static String _compassText(double b) {
    const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    return dirs[((b + 22.5) / 45).floor() % 8];
  }

  static bool _isInbound(double lat, double lng, double bearing) {
    const cityLat = 53.3498, cityLng = -6.2603;
    final toCity =
        math.atan2(cityLat - lat, cityLng - lng) * 180 / math.pi;
    final diff = ((bearing - toCity) % 360 + 360) % 360;
    return diff < 90 || diff > 270;
  }

  @override
  Widget build(BuildContext context) {
    // When API doesn't send bearing, derive rough inbound/outbound from position
    if (bearing == null) {
      const cityLat = 53.3498, cityLng = -6.2603;
      final distSq = (lat - cityLat) * (lat - cityLat) +
          (lng - cityLng) * (lng - cityLng);
      final nearCity = distSq < 0.0025; // ~5 km radius

      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.borderColor),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              nearCity ? Icons.location_city : Icons.explore_outlined,
              size: 36,
              color: routeType.color.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 8),
            Text(
              nearCity ? 'City Centre' : 'Out of City',
              style: TextStyle(
                color: context.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'No bearing data',
              style: TextStyle(
                  color: context.textSecondary, fontSize: 10),
            ),
          ],
        ),
      );
    }

    final dir = _compassText(bearing!);
    final inbound = _isInbound(lat, lng, bearing!);
    const inboundColor = Color(0xFF42A5F5);
    const outboundColor = Color(0xFFCE93D8);
    final tagColor = inbound ? inboundColor : outboundColor;
    final tagBg = inbound
        ? const Color(0xFF1565C0)
        : const Color(0xFF4A148C);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Transform.rotate(
            angle: bearing! * math.pi / 180,
            child: Icon(Icons.navigation_rounded,
                size: 40, color: routeType.color),
          ),
          const SizedBox(height: 6),
          Text(
            '${bearing!.round()}° $dir',
            style: TextStyle(
              color: context.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: tagBg.withValues(alpha: 0.30),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tagBg.withValues(alpha: 0.55)),
            ),
            child: Text(
              inbound ? '↙ Inbound' : '↗ Outbound',
              style: TextStyle(
                color: tagColor,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Stats row ─────────────────────────────────────────────────────────────────

class _StatsRow extends StatelessWidget {
  final VehiclePosition vehicle;
  const _StatsRow({required this.vehicle});

  static String _ago(DateTime t) {
    final s = DateTime.now().difference(t).inSeconds;
    if (s < 60) return '${s}s ago';
    return '${s ~/ 60}m ago';
  }

  @override
  Widget build(BuildContext context) {
    final fleet = vehicle.vehicleLabel?.isNotEmpty == true
        ? vehicle.vehicleLabel!
        : vehicle.vehicleId.length > 10
            ? vehicle.vehicleId.substring(0, 10)
            : vehicle.vehicleId;
    final bearingStr = vehicle.bearing != null
        ? '${vehicle.bearing!.round()}°'
        : 'N/A';

    return Row(
      children: [
        _StatChip(
            icon: Icons.schedule_rounded,
            label: _ago(vehicle.fetchedAt),
            sublabel: 'Updated'),
        const SizedBox(width: 8),
        _StatChip(
            icon: Icons.directions_bus_rounded,
            label: fleet,
            sublabel: 'Fleet #'),
        const SizedBox(width: 8),
        _StatChip(
            icon: Icons.explore_outlined,
            label: bearingStr,
            sublabel: 'Bearing'),
      ],
    );
  }
}

class _StatChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String sublabel;

  const _StatChip(
      {required this.icon, required this.label, required this.sublabel});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: context.borderColor),
        ),
        child: Column(
          children: [
            Icon(icon, size: 15, color: context.textSecondary),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: context.textPrimary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              sublabel,
              style:
                  TextStyle(color: context.textSecondary, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }
}
