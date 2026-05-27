import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/vehicles_provider.dart';

class RouteDetailScreen extends ConsumerWidget {
  final String routeId;
  const RouteDetailScreen({super.key, required this.routeId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vehiclesAsync = ref.watch(vehiclesProvider);

    return vehiclesAsync.when(
      data: (all) {
        final vehicles =
            all.where((v) => v.routeId == routeId).toList();
        final type = vehicles.isNotEmpty
            ? vehicles.first.routeType
            : null;

        return Scaffold(
          appBar: AppBar(
            title: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (type != null) ...[
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: type.color,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      routeId.length > 6
                          ? routeId.substring(0, 6)
                          : routeId,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Text(routeId),
              ],
            ),
          ),
          body: vehicles.isEmpty
              ? const _EmptyState()
              : _VehicleList(vehicles: vehicles, routeId: routeId),
        );
      },
      loading: () => Scaffold(
        appBar: AppBar(title: Text(routeId)),
        body: Center(
          child: CircularProgressIndicator(color: context.primaryColor),
        ),
      ),
      error: (_, __) => Scaffold(
        appBar: AppBar(title: Text(routeId)),
        body: Center(
          child: Text('Could not load vehicles',
              style: TextStyle(color: context.textSecondary)),
        ),
      ),
    );
  }
}

// ── Vehicle list ────────────────────────────────────────────────────────────

class _VehicleList extends StatelessWidget {
  final List<VehiclePosition> vehicles;
  final String routeId;

  const _VehicleList({required this.vehicles, required this.routeId});

  @override
  Widget build(BuildContext context) {
    final sorted = [...vehicles]
      ..sort((a, b) {
        final sa = a.speedKmh ?? 0;
        final sb = b.speedKmh ?? 0;
        return sb.compareTo(sa);
      });

    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _JourneyPlannerCard(routeId: routeId)),
        SliverToBoxAdapter(child: _SummaryCard(vehicles: vehicles)),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          sliver: SliverToBoxAdapter(
            child: Text(
              '${vehicles.length} VEHICLES ACTIVE'.toUpperCase(),
              style: TextStyle(
                color: context.textSecondary,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
              ),
            ),
          ),
        ),
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (_, i) => _VehicleTile(vehicle: sorted[i]),
            childCount: sorted.length,
          ),
        ),
        const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
      ],
    );
  }
}

// ── Summary card ────────────────────────────────────────────────────────────

class _SummaryCard extends StatelessWidget {
  final List<VehiclePosition> vehicles;

  const _SummaryCard({required this.vehicles});

  @override
  Widget build(BuildContext context) {
    final type = vehicles.first.routeType;
    final moving = vehicles.where((v) => (v.speedKmh ?? 0) > 2).length;
    final movingList =
        vehicles.where((v) => (v.speedKmh ?? 0) > 0).toList();
    final avgSpeed = movingList.isEmpty
        ? 0.0
        : movingList.map((v) => v.speedKmh!).reduce((a, b) => a + b) /
            movingList.length;

    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: type.color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: type.color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(type.icon, color: type.color, size: 28),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  type.label,
                  style: TextStyle(
                    color: type.color,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$moving of ${vehicles.length} vehicles moving',
                  style: TextStyle(
                      color: context.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          if (avgSpeed > 0)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${avgSpeed.round()}',
                  style: TextStyle(
                    color: type.color,
                    fontWeight: FontWeight.bold,
                    fontSize: 22,
                  ),
                ),
                Text(
                  'km/h avg',
                  style: TextStyle(
                      color: context.textSecondary, fontSize: 10),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// ── Vehicle tile ────────────────────────────────────────────────────────────

class _VehicleTile extends StatelessWidget {
  final VehiclePosition vehicle;

  const _VehicleTile({required this.vehicle});

  static Color _speedColor(double? kmh, double maxKmh) {
    if (kmh == null || kmh < 1) return const Color(0xFF9E9E9E);
    final pct = kmh / maxKmh;
    if (pct >= 0.65) return const Color(0xFF4CAF50);
    if (pct >= 0.30) return const Color(0xFF2196F3);
    if (pct >= 0.10) return const Color(0xFFFF9800);
    return const Color(0xFF9E9E9E);
  }

  @override
  Widget build(BuildContext context) {
    final speed = vehicle.speedKmh;
    final isMoving = (speed ?? 0) > 2;
    final dir = vehicle.bearing != null
        ? _compassDir(vehicle.bearing!)
        : null;
    final speedColor =
        _speedColor(speed, vehicle.routeType.typicalMaxSpeedKmh);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: context.borderColor),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isMoving
                    ? const Color(0xFF4CAF50)
                    : context.textSecondary,
              ),
            ),
            const SizedBox(width: 12),

            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    vehicle.vehicleLabel?.isNotEmpty == true
                        ? vehicle.vehicleLabel!
                        : vehicle.vehicleId,
                    style: TextStyle(
                      color: context.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${vehicle.latitude.toStringAsFixed(4)}, '
                    '${vehicle.longitude.toStringAsFixed(4)}',
                    style: TextStyle(
                        color: context.textSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),

            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: speedColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: speedColor.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    isMoving && speed != null
                        ? '${speed.round()} km/h'
                        : 'Stationary',
                    style: TextStyle(
                      color: speedColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (dir != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _BearingArrow(bearing: vehicle.bearing!),
                      const SizedBox(width: 3),
                      Text(
                        dir,
                        style: TextStyle(
                            color: context.textSecondary,
                            fontSize: 11),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _compassDir(double bearing) {
    const dirs = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
    return dirs[((bearing + 22.5) / 45).floor() % 8];
  }
}

// ── Bearing arrow ───────────────────────────────────────────────────────────

class _BearingArrow extends StatelessWidget {
  final double bearing;
  const _BearingArrow({required this.bearing});

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: bearing * 3.14159265 / 180,
      child: Icon(
        Icons.navigation,
        size: 11,
        color: context.textSecondary,
      ),
    );
  }
}

// ── Journey planner card ─────────────────────────────────────────────────────

class _JourneyPlannerCard extends StatelessWidget {
  final String routeId;
  const _JourneyPlannerCard({required this.routeId});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: InkWell(
        onTap: () => context.push(
          '/routes/${Uri.encodeComponent(routeId)}/journey',
        ),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.35),
            ),
          ),
          child: Row(
            children: [
              const Icon(Icons.directions_transit_rounded,
                  color: AppColors.primary, size: 22),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Plan a Journey',
                      style: TextStyle(
                        color: context.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'My location → set your destination',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  color: context.textSecondary, size: 20),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Empty state ─────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.directions_bus_outlined,
              size: 56, color: context.textSecondary),
          const SizedBox(height: 16),
          Text(
            'No vehicles active on this route',
            style: TextStyle(color: context.textSecondary, fontSize: 15),
          ),
        ],
      ),
    );
  }
}
