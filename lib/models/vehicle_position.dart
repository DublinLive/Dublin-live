import 'route_type.dart';

class VehiclePosition {
  final String vehicleId;
  final String? vehicleLabel;
  final String routeId;
  final String? tripId;
  final double latitude;
  final double longitude;
  final double? bearing;
  final double? speedMps;
  final DateTime fetchedAt;

  VehiclePosition({
    required this.vehicleId,
    this.vehicleLabel,
    required this.routeId,
    this.tripId,
    required this.latitude,
    required this.longitude,
    this.bearing,
    this.speedMps,
    DateTime? fetchedAt,
  }) : fetchedAt = fetchedAt ?? DateTime.now();

  RouteType get routeType => RouteType.fromRouteId(routeId);

  String get displayName => vehicleLabel?.isNotEmpty == true ? vehicleLabel! : routeId;

  double? get speedKmh => speedMps != null ? speedMps! * 3.6 : null;
}
