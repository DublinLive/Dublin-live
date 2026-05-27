import 'package:flutter/material.dart';
import '../core/constants/app_colors.dart';

enum RouteType {
  bus,
  dart,
  rail,
  luasRed,
  luasGreen,
  unknown;

  String get label => switch (this) {
        RouteType.bus => 'Bus',
        RouteType.dart => 'DART',
        RouteType.rail => 'Rail',
        RouteType.luasRed => 'Luas Red',
        RouteType.luasGreen => 'Luas Green',
        RouteType.unknown => 'Other',
      };

  Color get color => switch (this) {
        RouteType.bus => AppColors.busColor,
        RouteType.dart => AppColors.dartColor,
        RouteType.rail => AppColors.railColor,
        RouteType.luasRed => AppColors.luasRedColor,
        RouteType.luasGreen => AppColors.luasGreenColor,
        RouteType.unknown => Colors.grey,
      };

  IconData get icon => switch (this) {
        RouteType.bus => Icons.directions_bus,
        RouteType.dart => Icons.train,
        RouteType.rail => Icons.directions_railway,
        RouteType.luasRed => Icons.tram,
        RouteType.luasGreen => Icons.tram,
        RouteType.unknown => Icons.directions_transit,
      };

  String get emoji => switch (this) {
        RouteType.bus => '🚌',
        RouteType.dart => '🚆',
        RouteType.rail => '🚂',
        RouteType.luasRed => '🚃',
        RouteType.luasGreen => '🚃',
        RouteType.unknown => '🚐',
      };

  double get typicalMaxSpeedKmh => switch (this) {
        RouteType.dart => 120.0,
        RouteType.rail => 160.0,
        RouteType.luasRed => 70.0,
        RouteType.luasGreen => 70.0,
        RouteType.bus => 80.0,
        RouteType.unknown => 80.0,
      };

  static RouteType fromRouteId(String routeId) {
    final id = routeId.toUpperCase();
    if (id.startsWith('DART') || id.contains(':DART')) return RouteType.dart;
    if (id.startsWith('GREEN') || id.contains('LUAS:GREEN') || id == 'LUAS:G') {
      return RouteType.luasGreen;
    }
    if (id.startsWith('RED') || id.contains('LUAS:RED') || id == 'LUAS:R') {
      return RouteType.luasRed;
    }
    if (id.startsWith('IE:') ||
        id.startsWith('RAIL') ||
        id.startsWith('EER') ||
        id.startsWith('EC')) {
      return RouteType.rail;
    }
    return RouteType.bus;
  }
}
