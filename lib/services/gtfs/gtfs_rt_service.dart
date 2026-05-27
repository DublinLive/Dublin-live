import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

import '../../core/constants/app_constants.dart';
import '../../models/vehicle_position.dart';
import 'gtfs_rt_parser.dart';

class GtfsRtService {
  GtfsRtService._();
  static final GtfsRtService instance = GtfsRtService._();

  String get _apiKey => dotenv.env['TFI_API_KEY'] ?? '';
  List<VehiclePosition>? _lastGoodResult;

  /// Fetches live vehicle positions from the TFI GTFS-RT feed.
  /// On 429/error, returns the last successful result (or mock if none yet).
  Future<List<VehiclePosition>> fetchVehiclePositions() async {
    if (_apiKey.isEmpty) return _mockVehicles();

    try {
      final uri = Uri.parse('${AppConstants.tfiBaseUrl}/Vehicles');
      final response = await http.get(
        uri,
        headers: {'x-api-key': _apiKey},
      ).timeout(const Duration(seconds: 6));

      if (response.statusCode == 429) {
        debugPrint('[TFI] Rate limited — using cached data');
        return _lastGoodResult ?? _mockVehicles();
      }
      if (response.statusCode != 200) {
        debugPrint('[TFI] Error ${response.statusCode}: ${response.body}');
        throw Exception('TFI API ${response.statusCode}');
      }

      debugPrint('[TFI] Response: ${response.bodyBytes.length} bytes');
      final vehicles = GtfsRtParser.parse(Uint8List.fromList(response.bodyBytes));
      debugPrint('[TFI] Parsed ${vehicles.length} vehicles');

      // Log unique route IDs so we can see exactly what operators are present
      final uniqueRoutes = vehicles.map((v) => v.routeId).toSet().toList()..sort();
      debugPrint('[TFI] Unique routeIds (${uniqueRoutes.length}): '
          '${uniqueRoutes.take(30).join(', ')}');

      _lastGoodResult = vehicles;
      return vehicles;
    } catch (e) {
      debugPrint('[TFI] Falling back to cached/mock data. Error: $e');
      return _lastGoodResult ?? _mockVehicles();
    }
  }

  // Mock vehicles spread around Dublin for development / when no API key exists.
  List<VehiclePosition> _mockVehicles() => [
        VehiclePosition(
          vehicleId: 'BUS-001', routeId: '46A',
          latitude: 53.3352, longitude: -6.2635, bearing: 180,
        ),
        VehiclePosition(
          vehicleId: 'BUS-002', routeId: '15',
          latitude: 53.3398, longitude: -6.2516, bearing: 45,
        ),
        VehiclePosition(
          vehicleId: 'BUS-003', routeId: '39A',
          latitude: 53.3465, longitude: -6.2794, bearing: 90,
        ),
        VehiclePosition(
          vehicleId: 'BUS-004', routeId: '747',
          latitude: 53.3609, longitude: -6.2532, bearing: 270,
        ),
        VehiclePosition(
          vehicleId: 'DART-001', routeId: 'DART',
          latitude: 53.3336, longitude: -6.2488, bearing: 0,
        ),
        VehiclePosition(
          vehicleId: 'DART-002', routeId: 'DART',
          vehicleLabel: 'DART 22',
          latitude: 53.2943, longitude: -6.1343, bearing: 350,
        ),
        VehiclePosition(
          vehicleId: 'RAIL-001', routeId: 'IE:CORK',
          vehicleLabel: 'Cork Express',
          latitude: 53.3417, longitude: -6.2687, bearing: 180,
        ),
        VehiclePosition(
          vehicleId: 'LUAS-G-001', routeId: 'GREEN',
          vehicleLabel: 'Luas 5001',
          latitude: 53.3366, longitude: -6.2571, bearing: 160,
        ),
        VehiclePosition(
          vehicleId: 'LUAS-G-002', routeId: 'GREEN',
          vehicleLabel: 'Luas 5002',
          latitude: 53.3218, longitude: -6.2431, bearing: 340,
        ),
        VehiclePosition(
          vehicleId: 'LUAS-R-001', routeId: 'RED',
          vehicleLabel: 'Luas 3001',
          latitude: 53.3469, longitude: -6.2734, bearing: 90,
        ),
        VehiclePosition(
          vehicleId: 'LUAS-R-002', routeId: 'RED',
          vehicleLabel: 'Luas 3002',
          latitude: 53.3391, longitude: -6.3121, bearing: 270,
        ),
      ];
}
