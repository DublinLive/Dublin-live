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

      // Label: "D601 · Northbound" or just the train code
      final label = direction.isNotEmpty ? '$code · $direction' : code;

      // Extract delay from PublicMessage, e.g. "DART|D601|12:43|...|2 mins late"
      String? extraLabel;
      if (message.toLowerCase().contains('late')) {
        final parts = message.split('|');
        final delayPart = parts.lastWhere(
          (p) => p.toLowerCase().contains('min'),
          orElse: () => '',
        );
        if (delayPart.isNotEmpty) extraLabel = delayPart.trim();
      }

      result.add(VehiclePosition(
        vehicleId: 'DART-$code',
        vehicleLabel: extraLabel != null ? '$label ($extraLabel)' : label,
        routeId: 'DART',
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
}
