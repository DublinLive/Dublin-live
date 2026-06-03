import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/vehicle_position.dart';

/// Fetches live train positions from the Irish Rail open XML API.
/// No API key required. Updates every ~30s on Irish Rail's side.
class IrishRailService {
  IrishRailService._();
  static final IrishRailService instance = IrishRailService._();

  static const _dartUrl =
      'https://api.irishrail.ie/realtime/realtime.asmx'
      '/getCurrentTrainsXML_WithTrainType?TrainType=D';

  static const _suburbanUrl =
      'https://api.irishrail.ie/realtime/realtime.asmx'
      '/getCurrentTrainsXML_WithTrainType?TrainType=S';

  static const _mainlineUrl =
      'https://api.irishrail.ie/realtime/realtime.asmx'
      '/getCurrentTrainsXML_WithTrainType?TrainType=M';

  List<VehiclePosition>? _lastGoodDart;
  List<VehiclePosition>? _lastGoodRail;

  Future<List<VehiclePosition>> fetchDartPositions() async {
    try {
      final response = await http
          .get(Uri.parse(_dartUrl))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode != 200) {
        debugPrint('[IrishRail] DART error ${response.statusCode}');
        return _lastGoodDart ?? [];
      }

      final trains = _parseXml(response.body, isRail: false);
      debugPrint('[IrishRail] Parsed ${trains.length} DART trains');
      if (trains.isNotEmpty) _lastGoodDart = trains;
      return trains.isNotEmpty ? trains : (_lastGoodDart ?? []);
    } catch (e) {
      debugPrint('[IrishRail] DART fetch failed: $e');
      return _lastGoodDart ?? [];
    }
  }

  /// Fetches both Suburban (commuter) and Mainline (intercity) trains.
  Future<List<VehiclePosition>> fetchRailPositions() async {
    try {
      final responses = await Future.wait([
        http.get(Uri.parse(_suburbanUrl)).timeout(const Duration(seconds: 8)),
        http.get(Uri.parse(_mainlineUrl)).timeout(const Duration(seconds: 8)),
      ]);

      final trains = <VehiclePosition>[];
      for (final response in responses) {
        if (response.statusCode == 200) {
          trains.addAll(_parseXml(response.body, isRail: true));
        } else {
          debugPrint('[IrishRail] Rail error ${response.statusCode}');
        }
      }

      debugPrint('[IrishRail] Parsed ${trains.length} rail trains');
      if (trains.isNotEmpty) _lastGoodRail = trains;
      return trains.isNotEmpty ? trains : (_lastGoodRail ?? []);
    } catch (e) {
      debugPrint('[IrishRail] Rail fetch failed: $e');
      return _lastGoodRail ?? [];
    }
  }

  List<VehiclePosition> _parseXml(String xml, {required bool isRail}) {
    final result = <VehiclePosition>[];
    final blockRe = RegExp(
      r'<objTrainPositions>(.*?)</objTrainPositions>',
      dotAll: true,
    );

    for (final m in blockRe.allMatches(xml)) {
      final block = m.group(1)!;

      final status = _field(block, 'TrainStatus');
      if (status != 'R') continue; // Only running trains

      final latStr = _field(block, 'TrainLatitude');
      final lngStr = _field(block, 'TrainLongitude');
      if (latStr == null || lngStr == null) continue;

      final lat = double.tryParse(latStr);
      final lng = double.tryParse(lngStr);
      if (lat == null || lng == null) continue;

      // Sanity-check: must be in Ireland
      if (lat < 51.0 || lat > 55.5 || lng < -11.0 || lng > -5.0) continue;

      final code = _field(block, 'TrainCode') ?? (isRail ? 'RAIL' : 'DART');
      final direction = _field(block, 'Direction') ?? '';
      final message = _field(block, 'PublicMessage') ?? '';

      // Derive a rough bearing from direction string
      double? bearing;
      final dir = direction.toLowerCase();
      if (dir.contains('north')) { bearing = 0; }
      else if (dir.contains('south')) { bearing = 180; }
      else if (dir.contains('east')) { bearing = 90; }
      else if (dir.contains('west')) { bearing = 270; }

      // PublicMessage format: "{code}\n{time} - {origin} to {dest} ({delay})\n{status}"
      final destination = _extractDestination(message);
      final delayText = _extractDelay(message);

      // routeId prefix determines RouteType:
      //   "DART ..."  → RouteType.dart  (fromRouteId checks startsWith('DART'))
      //   "RAIL ..."  → RouteType.rail  (fromRouteId checks startsWith('RAIL'))
      // Space-separated so _renderBadge's parts[1] extracts the destination label.
      final routeId = isRail
          ? (destination != null ? 'RAIL $destination' : 'RAIL')
          : (destination != null ? 'DART $destination' : 'DART');

      final vehicleId = isRail ? 'RAIL-$code' : 'DART-$code';

      final baseLabel = destination != null
          ? '$code → $destination'
          : direction.isNotEmpty
              ? '$code · $direction'
              : code;

      result.add(VehiclePosition(
        vehicleId: vehicleId,
        vehicleLabel: delayText != null ? '$baseLabel ($delayText)' : baseLabel,
        routeId: routeId,
        latitude: lat,
        longitude: lng,
        bearing: bearing,
      ));
    }

    return result;
  }

  String? _field(String block, String tag) {
    final re = RegExp('<$tag>(.*?)</$tag>', dotAll: true);
    return re.firstMatch(block)?.group(1)?.trim();
  }

  // PublicMessage format: "{code}\n{HH:MM} - {Origin} to {Destination} ({delay})\n{status}"
  // e.g. "E928\n14:01 - Greystones to Howth (0 mins late)\nArrived Woodbrook..."
  String? _extractDestination(String message) {
    if (message.isEmpty) return null;
    final m = RegExp(
      r'\bto\s+([A-Za-z][A-Za-z\s\-]+?)(?=\s*\(|\n|$)',
    ).firstMatch(message);
    if (m == null) return null;
    final dest = m.group(1)?.trim() ?? '';
    if (dest.length < 2 || dest.length > 30) return null;
    return dest;
  }

  String? _extractDelay(String message) {
    final m = RegExp(
      r'(\d+)\s*mins?\s*late',
      caseSensitive: false,
    ).firstMatch(message);
    if (m == null) return null;
    final mins = m.group(1) ?? '';
    return mins == '0' ? null : '$mins mins late';
  }
}
