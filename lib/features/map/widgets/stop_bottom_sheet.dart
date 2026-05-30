import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../models/bus_stop.dart';
import '../../../models/vehicle_position.dart';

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
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF1C2128),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Drag handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.white24,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Header
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF4A90D9).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.directions_bus_rounded,
                  color: Color(0xFF4A90D9),
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      stop.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Stop #${stop.id}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          // Route chips
          if (stop.routes.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text(
              'ROUTES',
              style: TextStyle(
                color: Colors.white38,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.0,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: stop.routes
                  .map((r) => Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color:
                              const Color(0xFF4A90D9).withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(0xFF4A90D9)
                                .withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          r,
                          style: const TextStyle(
                            color: Color(0xFF4A90D9),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ))
                  .toList(),
            ),
          ],

          const SizedBox(height: 18),

          // Live vehicles
          const Text(
            'APPROACHING',
            style: TextStyle(
              color: Colors.white38,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.0,
            ),
          ),
          const SizedBox(height: 8),

          if (nearbyVehicles.isEmpty)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                'No live vehicles tracked nearby',
                style: TextStyle(color: Colors.white54, fontSize: 13),
              ),
            )
          else
            ...nearbyVehicles.take(4).map((v) {
              final dist = _distanceM(
                  stop.lat, stop.lng, v.latitude, v.longitude);
              final etaMins = (v.speedMps != null && v.speedMps! > 0.5)
                  ? (dist / v.speedMps! / 60).ceil()
                  : null;
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: v.routeType.color.withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _routeLabel(v.routeId),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${dist < 1000 ? '${dist.round()} m' : '${(dist / 1000).toStringAsFixed(1)} km'} away',
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 13),
                    ),
                    if (etaMins != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color:
                              const Color(0xFF4CAF50).withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '≈ $etaMins min',
                          style: const TextStyle(
                            color: Color(0xFF4CAF50),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }),

          SizedBox(height: MediaQuery.of(context).padding.bottom + 12),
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
    const r = 6371000.0; // Earth radius in metres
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
