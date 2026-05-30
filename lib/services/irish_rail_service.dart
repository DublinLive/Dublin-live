import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/vehicle_position.dart';

/// Fetches live DART train positions from the Irish Rail open XML API.
/// No API key required. Updates every ~30s on Irish Rail's side.
class IrishRailService {
  IrishRailService._();
  static final IrishRailService instance = IrishRailService._();

  static const _dartUrl =
      'https://api.irishrail.ie/realtime/realtime.asmx'
      '/getCurrentTrainsXML_WithTrainType?TrainType=D';

  List<VehiclePosition>? _lastGoodResult;

  Future<List<VehiclePosition>> fetchDartPositions() async {
    try {
      final response = await http
          .get(Uri.parse(_dartUrl))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode != 200) {
        debugPrint('[IrishRail] Error ${response.statusCode}');
        return _lastGoodResult ?? [];
      }

      final trains = _parseXml(response.body);
      debugPrint('[IrishRail] Parsed ${trains.length} DART trains');
      if (trains.isNotEmpty) _lastGoodResult = trains;
      return trains;
    } catch (e) {
      debugPrint('[IrishRail] Fetch failed: $e');
      return _lastGoodResult ?? [];
    }
  }

  List<VehiclePosition> _parseXml(String xml) {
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

      final code = _field(block, 'TrainCode') ?? 'DART';
      final direction = _field(block, 'Direction') ?? '';
      final message = _field(block, 'PublicMessage') ?? '';

      // Derive a rough bearing from direction string
      double? bearing;
      final dir = direction.toLowerCase();
      if (dir.contains('north')) bearing = 0;
      else if (dir.contains('south')) bearing = 180;
      else if (dir.contains('east')) bearing = 90;
      else if (dir.contains('west')) bearing = 270;

      // PublicMessage real format: "{code}\n{time} - {origin} to {dest} ({delay})\n{status}"
      final destination = _extractDestination(message);
      final delayText = _extractDelay(message);

      // routeId includes destination so users can bookmark e.g. "DART Howth"
      final routeId = destination != null ? 'DART $destination' : 'DART';

      // Label: "D601 → Howth" or "D601 · Northbound" or just the code
      final baseLabel = destination != null
          ? '$code → $destination'
          : direction.isNotEmpty
              ? '$code · $direction'
              : code;
      final extraLabel = delayText;

      result.add(VehiclePosition(
        vehicleId: 'DART-$code',
        vehicleLabel: extraLabel != null ? '$baseLabel ($extraLabel)' : baseLabel,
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

  // Real PublicMessage format:
  //   "{code}\n{HH:MM} - {Origin} to {Destination} ({delay})\n{Current status}"
  // e.g. "E928\n14:01 - Greystones to Howth (0 mins late)\nArrived Woodbrook..."
  // Returns the terminal destination station name.
  String? _extractDestination(String message) {
    if (message.isEmpty) return null;
    // Match "to {Destination}" where destination ends at "(" or newline or end
    final m = RegExp(
      r'\bto\s+([A-Za-z][A-Za-z\s\-]+?)(?=\s*\(|\n|$)',
    ).firstMatch(message);
    if (m == null) return null;
    final dest = m.group(1)?.trim() ?? '';
    if (dest.length < 2 || dest.length > 30) return null;
    return dest;
  }

  // Extracts "X mins late" from PublicMessage.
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
