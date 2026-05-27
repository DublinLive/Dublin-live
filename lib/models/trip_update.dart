import 'package:flutter/material.dart';

import 'route_type.dart';

enum AlertLevel { onTime, minor, major, severe }

extension AlertLevelExt on AlertLevel {
  Color get color => switch (this) {
        AlertLevel.onTime => const Color(0xFF4CAF50),
        AlertLevel.minor => const Color(0xFFFF9800),
        AlertLevel.major => const Color(0xFFF44336),
        AlertLevel.severe => const Color(0xFF9C27B0),
      };

  String get label => switch (this) {
        AlertLevel.onTime => 'On Time',
        AlertLevel.minor => 'Minor Delay',
        AlertLevel.major => 'Major Delay',
        AlertLevel.severe => 'Severe Delay',
      };

  IconData get icon => switch (this) {
        AlertLevel.onTime => Icons.check_circle,
        AlertLevel.minor => Icons.schedule,
        AlertLevel.major => Icons.warning_amber_rounded,
        AlertLevel.severe => Icons.cancel,
      };
}

class TripUpdate {
  final String routeId;
  final String tripId;
  final int delaySeconds;

  const TripUpdate({
    required this.routeId,
    required this.tripId,
    required this.delaySeconds,
  });
}

class RouteAlert {
  final String routeId;
  final RouteType type;
  final int maxDelaySeconds;
  final int affectedTrips;
  final int totalTrips;

  const RouteAlert({
    required this.routeId,
    required this.type,
    required this.maxDelaySeconds,
    required this.affectedTrips,
    required this.totalTrips,
  });

  /// Human-readable route number extracted from TFI format "operator route dir access".
  String get displayLabel {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    return raw.length > 6 ? raw.substring(0, 6) : raw;
  }

  AlertLevel get level {
    if (maxDelaySeconds < 60) return AlertLevel.onTime;
    if (maxDelaySeconds < 300) return AlertLevel.minor;
    if (maxDelaySeconds < 900) return AlertLevel.major;
    return AlertLevel.severe;
  }

  String get maxDelayLabel {
    if (maxDelaySeconds < 60) return 'On time';
    final mins = (maxDelaySeconds / 60).round();
    return '+$mins min';
  }
}
