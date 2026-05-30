import 'dart:convert';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;

class GoogleDirectionsService {
  static const _hereTransitBase =
      'https://transit.router.hereapi.com/v8/routes';

  static Future<List<JourneyResult>> getTransitDirections({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
    DateTime? departureTime,
  }) async {
    final key = dotenv.env['HERE_API_KEY'] ?? '';
    if (key.isEmpty || key == 'YOUR_KEY_HERE') return [];

    final timeParam = departureTime != null
        ? '&departureTime=${Uri.encodeComponent(departureTime.toUtc().toIso8601String())}'
        : '';

    final uri = Uri.parse(
      '$_hereTransitBase?origin=$fromLat,$fromLng'
      '&destination=$toLat,$toLng'
      '&return=polyline,travelSummary,actions'
      '&alternatives=5'
      '$timeParam'
      '&apiKey=$key',
    );

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) return [];

      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final routes =
          (body['routes'] as List?)?.cast<Map<String, dynamic>>();
      if (routes == null || routes.isEmpty) return [];

      final results = <JourneyResult>[];
      for (final route in routes) {
        final result = _parseRoute(route);
        if (result != null) results.add(result);
      }
      return results;
    } catch (e) {
      // ignore: avoid_print
      print('[HERE transit] EXCEPTION: $e');
      return [];
    }
  }

  static JourneyResult? _parseRoute(Map<String, dynamic> route) {
    try {
      final sections =
          (route['sections'] as List).cast<Map<String, dynamic>>();

      int totalDuration = 0;
      int totalDistance = 0;
      final steps = <JourneyStep>[];
      final allPoints = <(double, double)>[];

      for (final section in sections) {
        final summary =
            section['travelSummary'] as Map<String, dynamic>?;
        final durationSecs =
            (summary?['duration'] as num?)?.toInt() ?? 0;
        final distanceM = (summary?['length'] as num?)?.toInt() ?? 0;
        totalDuration += durationSecs;
        totalDistance += distanceM;

        final polylineStr = section['polyline'] as String? ?? '';
        allPoints.addAll(_decodeHerePolyline(polylineStr));

        final type = section['type'] as String? ?? 'pedestrian';

        if (type == 'transit') {
          final transport =
              section['transport'] as Map<String, dynamic>? ?? {};
          final dep =
              section['departure'] as Map<String, dynamic>? ?? {};
          final arr =
              section['arrival'] as Map<String, dynamic>? ?? {};
          final depPlace =
              dep['place'] as Map<String, dynamic>? ?? {};
          final arrPlace =
              arr['place'] as Map<String, dynamic>? ?? {};

          final mode = transport['mode'] as String? ?? 'bus';
          final lineName = (transport['shortName'] as String?) ??
              (transport['name'] as String?) ??
              '';
          final vehicleType = _mapVehicleType(mode);
          final departureStop = depPlace['name'] as String? ?? '';
          final arrivalStop = arrPlace['name'] as String? ?? '';
          final intermediateStops =
              section['intermediateStops'] as List?;
          final numStops = (intermediateStops?.length ?? 0) + 1;
          final depTime = _formatTime(dep['time'] as String?);
          final arrTime = _formatTime(arr['time'] as String?);

          // Parse stop coordinates so navigation can use GPS proximity
          final depLoc = depPlace['location'] as Map<String, dynamic>?;
          final arrLoc = arrPlace['location'] as Map<String, dynamic>?;
          final depLat = (depLoc?['lat'] as num?)?.toDouble();
          final depLng = (depLoc?['lng'] as num?)?.toDouble();
          final arrLat = (arrLoc?['lat'] as num?)?.toDouble();
          final arrLng = (arrLoc?['lng'] as num?)?.toDouble();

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
            departureLat: depLat,
            departureLng: depLng,
            arrivalLat: arrLat,
            arrivalLng: arrLng,
          ));
        } else {
          final actions = (section['actions'] as List?)
              ?.cast<Map<String, dynamic>>();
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

      final rawDepStr =
          (sections.first['departure'] as Map?)?['time'] as String?;
      final rawArrStr =
          (sections.last['arrival'] as Map?)?['time'] as String?;
      DateTime? departureDt;
      try {
        if (rawDepStr != null) {
          departureDt = DateTime.parse(rawDepStr).toLocal();
        }
      } catch (_) {}

      return JourneyResult(
        totalDurationSecs: totalDuration,
        totalDistanceM: totalDistance,
        steps: steps,
        polylinePoints: allPoints,
        departureTime: _formatTime(rawDepStr),
        arrivalTime: _formatTime(rawArrStr),
        departureDt: departureDt,
      );
    } catch (_) {
      return null;
    }
  }

  static String _mapVehicleType(String mode) {
    switch (mode) {
      case 'lightRail':
      case 'tram':
        return 'TRAM';
      case 'rail':
      case 'train':
      case 'urbanRail':
      case 'commuterTrain':
      case 'regionalRail':
      case 'intercityTrain':
      case 'highSpeedTrain':
        return 'HEAVY_RAIL';
      case 'subway':
        return 'SUBWAY';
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

  static Future<CarRouteResult?> getCarRoute({
    required double fromLat,
    required double fromLng,
    required double toLat,
    required double toLng,
  }) async {
    final key = dotenv.env['HERE_API_KEY'] ?? '';
    if (key.isEmpty || key == 'YOUR_KEY_HERE') return null;

    final uri = Uri.parse(
      'https://router.hereapi.com/v8/routes'
      '?origin=$fromLat,$fromLng'
      '&destination=$toLat,$toLng'
      '&transportMode=car'
      '&return=summary,polyline,actions'
      '&apiKey=$key',
    );

    try {
      final resp = await http.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final routes =
          (body['routes'] as List?)?.cast<Map<String, dynamic>>();
      if (routes == null || routes.isEmpty) return null;

      final allPoints = <(double, double)>[];
      final maneuvers = <CarManeuver>[];
      int totalDuration = 0, totalDistance = 0;
      int cumulativeDist = 0;

      final sections =
          (routes.first['sections'] as List?)?.cast<Map<String, dynamic>>();
      if (sections == null || sections.isEmpty) return null;

      for (final section in sections) {
        final summary = (section['summary'] ??
            section['travelSummary']) as Map<String, dynamic>?;
        if (summary != null) {
          totalDuration += (summary['duration'] as num?)?.toInt() ?? 0;
          totalDistance += (summary['length'] as num?)?.toInt() ?? 0;
        }
        final polylineStr = section['polyline'] as String? ?? '';
        allPoints.addAll(_decodeHerePolyline(polylineStr));

        final actions =
            (section['actions'] as List?)?.cast<Map<String, dynamic>>();
        if (actions != null) {
          for (final action in actions) {
            final instr = action['instruction'] as String? ?? '';
            if (instr.isNotEmpty) {
              maneuvers.add(CarManeuver(
                  instruction: instr, cumulativeDistM: cumulativeDist));
            }
            cumulativeDist += (action['length'] as num?)?.toInt() ?? 0;
          }
        } else {
          cumulativeDist += (summary?['length'] as num?)?.toInt() ?? 0;
        }
      }

      if (totalDuration == 0) return null;
      return CarRouteResult(
        durationSecs: totalDuration,
        distanceM: totalDistance,
        polylinePoints: allPoints,
        maneuvers: maneuvers,
      );
    } catch (e) {
      // ignore: avoid_print
      print('[HERE car] EXCEPTION: $e');
      return null;
    }
  }

  // ── HERE Flexible Polyline decoder (used only by getCarRoute) ──────────────

  static const _hereAlphabet =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

  static List<(double lat, double lng)> _decodeHerePolyline(String encoded) {
    if (encoded.isEmpty) return [];
    int i = 0;

    int readVarint() {
      int result = 0, shift = 0;
      while (i < encoded.length) {
        final c = _hereAlphabet.indexOf(encoded[i++]);
        if (c < 0) break;
        result |= (c & 0x1F) << shift;
        shift += 5;
        if ((c & 0x20) == 0) break;
      }
      return result;
    }

    final version = readVarint();
    if (version != 1) return [];
    final headerValue = readVarint();
    final precision = headerValue & 0xF;
    final thirdDim = (headerValue >> 4) & 0x7;
    double factor = 1.0;
    for (int p = 0; p < precision; p++) {
      factor *= 10.0;
    }

    final result = <(double, double)>[];
    int lastLat = 0, lastLng = 0;
    while (i < encoded.length) {
      final latRaw = readVarint();
      lastLat += (latRaw & 1) != 0 ? ~(latRaw >> 1) : latRaw >> 1;
      final lngRaw = readVarint();
      lastLng += (lngRaw & 1) != 0 ? ~(lngRaw >> 1) : lngRaw >> 1;
      if (thirdDim != 0) readVarint();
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
  final DateTime? departureDt;

  const JourneyResult({
    required this.totalDurationSecs,
    required this.totalDistanceM,
    required this.steps,
    required this.polylinePoints,
    this.departureTime,
    this.arrivalTime,
    this.departureDt,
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

  /// "in 5 min", "in 2h 30min", or null when departure has passed.
  String? get departureCountdown {
    if (departureDt == null) return null;
    final diff = departureDt!.difference(DateTime.now());
    if (diff.isNegative) return null;
    final mins = diff.inMinutes;
    if (mins < 1) return 'Now';
    if (mins < 60) return 'in $mins min';
    final h = mins ~/ 60;
    final m = mins % 60;
    return m == 0 ? 'in ${h}h' : 'in ${h}h ${m}m';
  }

  // Returns chips for the route summary row: (label, isWalk)
  List<({String label, bool isWalk})> get modeChips {
    final chips = <({String label, bool isWalk})>[];
    for (final s in steps) {
      if (s.mode == StepMode.walking) {
        final mins = s.durationSecs ~/ 60;
        if (mins > 0) chips.add((label: '$mins min', isWalk: true));
      } else {
        chips.add((label: s.lineName ?? '?', isWalk: false));
      }
    }
    return chips;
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
  // Stop coordinates — used for GPS-based step detection
  final double? departureLat;
  final double? departureLng;
  final double? arrivalLat;
  final double? arrivalLng;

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
    this.departureLat,
    this.departureLng,
    this.arrivalLat,
    this.arrivalLng,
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

class CarManeuver {
  final String instruction;
  final int cumulativeDistM;

  const CarManeuver({
    required this.instruction,
    required this.cumulativeDistM,
  });
}

class CarRouteResult {
  final int durationSecs;
  final int distanceM;
  final List<(double lat, double lng)> polylinePoints;
  final List<CarManeuver> maneuvers;

  const CarRouteResult({
    required this.durationSecs,
    required this.distanceM,
    required this.polylinePoints,
    this.maneuvers = const [],
  });

  String get durationText {
    final m = durationSecs ~/ 60;
    if (m < 60) return '$m min';
    return '${m ~/ 60}h ${m % 60}m';
  }

  String get distanceText {
    if (distanceM < 1000) return '${distanceM}m';
    return '${(distanceM / 1000).toStringAsFixed(1)} km';
  }
}
