import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

import '../../core/constants/app_constants.dart';
import '../../models/route_type.dart';
import '../../models/trip_update.dart';
import 'gtfs_rt_trip_parser.dart';

class GtfsRtAlertsService {
  GtfsRtAlertsService._();
  static final GtfsRtAlertsService instance = GtfsRtAlertsService._();

  String get _apiKey => dotenv.env['TFI_API_KEY'] ?? '';
  List<RouteAlert>? _lastGoodResult;

  Future<List<RouteAlert>> fetchRouteAlerts() async {
    if (_apiKey.isEmpty) return _mockAlerts();

    try {
      final uri = Uri.parse('${AppConstants.tfiBaseUrl}/TripUpdates');
      final response = await http.get(
        uri,
        headers: {'x-api-key': _apiKey},
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode == 429) {
        debugPrint('[TFI TripUpdates] Rate limited — using cached data');
        return _lastGoodResult ?? _mockAlerts();
      }
      if (response.statusCode != 200) {
        debugPrint('[TFI TripUpdates] Error ${response.statusCode}');
        throw Exception('TFI TripUpdates ${response.statusCode}');
      }

      debugPrint('[TFI TripUpdates] ${response.bodyBytes.length} bytes');
      final updates = GtfsRtTripParser.parse(
        Uint8List.fromList(response.bodyBytes),
      );
      debugPrint('[TFI TripUpdates] Parsed ${updates.length} trip updates');
      final alerts = _aggregate(updates);
      _lastGoodResult = alerts;
      return alerts;
    } catch (e) {
      debugPrint('[TFI TripUpdates] Falling back to cached/mock. Error: $e');
      return _lastGoodResult ?? _mockAlerts();
    }
  }

  List<RouteAlert> _aggregate(List<TripUpdate> updates) {
    final map = <String, List<TripUpdate>>{};
    for (final u in updates) {
      if (u.routeId.isEmpty) continue;
      map.putIfAbsent(u.routeId, () => []).add(u);
    }

    final alerts = map.entries.map((e) {
      final trips = e.value;
      final maxDelay =
          trips.fold(0, (m, t) => t.delaySeconds > m ? t.delaySeconds : m);
      final affected = trips.where((t) => t.delaySeconds > 60).length;
      return RouteAlert(
        routeId: e.key,
        type: RouteType.fromRouteId(e.key),
        maxDelaySeconds: maxDelay,
        affectedTrips: affected,
        totalTrips: trips.length,
      );
    }).toList()
      ..sort((a, b) => b.maxDelaySeconds.compareTo(a.maxDelaySeconds));

    return alerts;
  }

  List<RouteAlert> _mockAlerts() => [
        RouteAlert(
          routeId: '46A',
          type: RouteType.bus,
          maxDelaySeconds: 480,
          affectedTrips: 3,
          totalTrips: 8,
        ),
        RouteAlert(
          routeId: '39A',
          type: RouteType.bus,
          maxDelaySeconds: 240,
          affectedTrips: 2,
          totalTrips: 6,
        ),
        RouteAlert(
          routeId: '15',
          type: RouteType.bus,
          maxDelaySeconds: 120,
          affectedTrips: 1,
          totalTrips: 5,
        ),
        RouteAlert(
          routeId: '747',
          type: RouteType.bus,
          maxDelaySeconds: 60,
          affectedTrips: 1,
          totalTrips: 3,
        ),
        RouteAlert(
          routeId: 'DART',
          type: RouteType.dart,
          maxDelaySeconds: 0,
          affectedTrips: 0,
          totalTrips: 12,
        ),
        RouteAlert(
          routeId: 'GREEN',
          type: RouteType.luasGreen,
          maxDelaySeconds: 0,
          affectedTrips: 0,
          totalTrips: 8,
        ),
      ];
}
