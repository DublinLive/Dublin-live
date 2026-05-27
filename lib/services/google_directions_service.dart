import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

class GoogleDirectionsService {
  static const _base = 'https://transit.router.hereapi.com/v8/routes';

  static Future<JourneyResult?> getTransitDirections({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
  }) async {
    final key = dotenv.env['HERE_API_KEY'] ?? '';
    // ignore: avoid_print
    print('[HERE] key=${key.isEmpty ? "EMPTY" : key.substring(0, 8)}...');
    if (key.isEmpty || key == 'YOUR_KEY_HERE') return null;

    final uri = Uri.parse(
      '$_base?origin=$fromLat,$fromLng'
      '&destination=$toLat,$toLng'
      '&return=polyline,travelSummary,actions'
      '&apiKey=$key',
    );

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 15));
      // ignore: avoid_print
      print('[HERE] status=${resp.statusCode} body=${resp.body.substring(0, resp.body.length.clamp(0, 300))}');
      if (resp.statusCode != 200) return null;

      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final routes = (body['routes'] as List?)?.cast<Map<String, dynamic>>();
      if (routes == null || routes.isEmpty) return null;

      final route = routes.first;
      final sections =
          (route['sections'] as List).cast<Map<String, dynamic>>();

      int totalDuration = 0;
      int totalDistance = 0;
      final steps = <JourneyStep>[];
      final allPoints = <(double, double)>[];

      for (final section in sections) {
        final summary =
            section['travelSummary'] as Map<String, dynamic>?;
        final durationSecs = (summary?['duration'] as num?)?.toInt() ?? 0;
        final distanceM = (summary?['length'] as num?)?.toInt() ?? 0;
        totalDuration += durationSecs;
        totalDistance += distanceM;

        final polylineStr = section['polyline'] as String? ?? '';
        allPoints.addAll(_decodeHerePolyline(polylineStr));

        final type = section['type'] as String? ?? 'pedestrian';

        if (type == 'transit') {
          final transport =
              section['transport'] as Map<String, dynamic>? ?? {};
          final dep = section['departure'] as Map<String, dynamic>? ?? {};
          final arr = section['arrival'] as Map<String, dynamic>? ?? {};
          final depPlace = dep['place'] as Map<String, dynamic>? ?? {};
          final arrPlace = arr['place'] as Map<String, dynamic>? ?? {};

          final mode = transport['mode'] as String? ?? 'bus';
          final lineName = (transport['shortName'] as String?) ??
              (transport['name'] as String?) ??
              '';
          final vehicleType = _mapVehicleType(mode);
          final departureStop = depPlace['name'] as String? ?? '';
          final arrivalStop = arrPlace['name'] as String? ?? '';
          final intermediateStops = section['intermediateStops'] as List?;
          final numStops = (intermediateStops?.length ?? 0) + 1;
          final depTime = _formatTime(dep['time'] as String?);
          final arrTime = _formatTime(arr['time'] as String?);

          steps.add(JourneyStep(
            mode: StepMode.transit,
            durationSecs: durationSecs,
            distanceM: distanceM,
            instruction: 'Take $lineName',
            lineName: lineName,
            vehicleType: vehicleType,
            departureStop: departureStop,
            arrivalStop: arrivalStop,
            numStops: numStops,
            departureTime: depTime,
            arrivalTime: arrTime,
          ));
        } else {
          final actions =
              (section['actions'] as List?)?.cast<Map<String, dynamic>>();
          final instruction = (actions?.isNotEmpty == true)
              ? (actions!.first['instruction'] as String? ?? 'Walk')
              : 'Walk';

          steps.add(JourneyStep(
            mode: StepMode.walking,
            durationSecs: durationSecs,
            distanceM: distanceM,
            instruction: instruction,
          ));
        }
      }

      final depTime = _formatTime(
          ((sections.first['departure'] as Map?)?['time'] as String?));
      final arrTime = _formatTime(
          ((sections.last['arrival'] as Map?)?['time'] as String?));

      return JourneyResult(
        totalDurationSecs: totalDuration,
        totalDistanceM: totalDistance,
        steps: steps,
        polylinePoints: allPoints,
        departureTime: depTime,
        arrivalTime: arrTime,
      );
    } catch (_) {
      return null;
    }
  }

  static String _mapVehicleType(String mode) {
    switch (mode) {
      case 'lightRail':
        return 'TRAM';
      case 'subway':
        return 'SUBWAY';
      case 'regionalRail':
      case 'intercityTrain':
      case 'highSpeedTrain':
        return 'HEAVY_RAIL';
      default:
        return 'BUS';
    }
  }

  static String? _formatTime(String? iso) {
    if (iso == null) return null;
    try {
      final dt = DateTime.parse(iso).toLocal();
      final h = dt.hour > 12
          ? dt.hour - 12
          : (dt.hour == 0 ? 12 : dt.hour);
      final min = dt.minute.toString().padLeft(2, '0');
      final period = dt.hour >= 12 ? 'PM' : 'AM';
      return '$h:$min $period';
    } catch (_) {
      return null;
    }
  }

  // ── HERE Flexible Polyline decoder ─────────────────────────────────────────

  static const _hereAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

  static List<(double lat, double lng)> _decodeHerePolyline(String encoded) {
    if (encoded.isEmpty) return [];

    int i = 0;
    int header = 0, shift = 0, c;

    // Decode header varint
    do {
      c = _hereAlphabet.indexOf(encoded[i++]);
      header |= (c & 0x1F) << shift;
      shift += 5;
    } while ((c & 0x20) != 0 && i < encoded.length);

    final precision = (header >> 3) & 0xF;
    final thirdDim = (header >> 7) & 0x7;
    final factor = math.pow(10, precision).toDouble();

    final result = <(double, double)>[];
    int lastLat = 0, lastLng = 0;

    while (i < encoded.length) {
      int val = 0;
      shift = 0;
      do {
        c = _hereAlphabet.indexOf(encoded[i++]);
        val |= (c & 0x1F) << shift;
        shift += 5;
      } while ((c & 0x20) != 0 && i < encoded.length);
      lastLat += (val & 1) != 0 ? ~(val >> 1) : val >> 1;

      val = 0;
      shift = 0;
      do {
        c = _hereAlphabet.indexOf(encoded[i++]);
        val |= (c & 0x1F) << shift;
        shift += 5;
      } while ((c & 0x20) != 0 && i < encoded.length);
      lastLng += (val & 1) != 0 ? ~(val >> 1) : val >> 1;

      if (thirdDim != 0 && i < encoded.length) {
        val = 0;
        shift = 0;
        do {
          c = _hereAlphabet.indexOf(encoded[i++]);
          val |= (c & 0x1F) << shift;
          shift += 5;
        } while ((c & 0x20) != 0 && i < encoded.length);
      }

      result.add((lastLat / factor, lastLng / factor));
    }

    return result;
  }
}

// ── Models ────────────────────────────────────────────────────────────────────

class JourneyResult {
  final int totalDurationSecs;
  final int totalDistanceM;
  final List<JourneyStep> steps;
  final List<(double lat, double lng)> polylinePoints;
  final String? departureTime;
  final String? arrivalTime;

  const JourneyResult({
    required this.totalDurationSecs,
    required this.totalDistanceM,
    required this.steps,
    required this.polylinePoints,
    this.departureTime,
    this.arrivalTime,
  });

  String get totalDurationText {
    final m = totalDurationSecs ~/ 60;
    if (m < 60) return '$m min';
    return '${m ~/ 60}h ${m % 60}m';
  }

  String get totalDistanceText {
    if (totalDistanceM < 1000) return '${totalDistanceM}m';
    return '${(totalDistanceM / 1000).toStringAsFixed(1)} km';
  }
}

enum StepMode { walking, transit }

class JourneyStep {
  final StepMode mode;
  final int durationSecs;
  final int distanceM;
  final String instruction;

  // Transit-only
  final String? lineName;
  final String? vehicleType;
  final String? departureStop;
  final String? arrivalStop;
  final int? numStops;
  final String? departureTime;
  final String? arrivalTime;

  const JourneyStep({
    required this.mode,
    required this.durationSecs,
    required this.distanceM,
    required this.instruction,
    this.lineName,
    this.vehicleType,
    this.departureStop,
    this.arrivalStop,
    this.numStops,
    this.departureTime,
    this.arrivalTime,
  });

  String get durationText {
    final m = durationSecs ~/ 60;
    if (m == 0) return '1 min';
    if (m < 60) return '$m min';
    return '${m ~/ 60}h ${m % 60}m';
  }

  String get distanceText {
    if (distanceM < 1000) return '${distanceM}m';
    return '${(distanceM / 1000).toStringAsFixed(1)} km';
  }
}
