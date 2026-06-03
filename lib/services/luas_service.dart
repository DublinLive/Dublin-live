import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/vehicle_position.dart';

/// Fetches live Luas tram positions using the RPA forecasting API.
/// Since there is no GPS position endpoint, tram positions are derived from
/// the per-stop arrival forecasts: a tram with dueMins ≤ 5 at a stop is
/// placed at that stop's GPS coordinates.
///
/// Deduplication: the same physical tram appears at adjacent stops with
/// different dueMins values. We assign each tram a stable slot-based ID
/// (estimated arrival minute at the terminal, bucketed to 10-min windows)
/// and keep only the stop where dueMins is smallest (tram is closest).
class LuasService {
  LuasService._();
  static final LuasService instance = LuasService._();

  static const _baseUrl = 'https://luasforecasts.rpa.ie/xml/get.ashx';

  // Average time between consecutive stops (used to estimate terminal arrival).
  static const _avgStopIntervalMins = 2.5;

  // Only show trams that are within this many minutes of a stop.
  static const _maxDueMins = 5;

  List<VehiclePosition>? _lastGood;

  Future<List<VehiclePosition>> fetchPositions() async {
    try {
      final futures = _allStops.map(_fetchStop).toList();
      final results = await Future.wait(futures, eagerError: false);

      // Keep only the best (minimum dueMins) position per vehicleId.
      final best = <String, ({VehiclePosition pos, int dueMins})>{};
      for (final candidates in results) {
        for (final c in candidates) {
          final ex = best[c.pos.vehicleId];
          if (ex == null || c.dueMins < ex.dueMins) {
            best[c.pos.vehicleId] = c;
          }
        }
      }

      final positions = best.values.map((c) => c.pos).toList();
      debugPrint('[Luas] ${positions.length} trams visible');
      if (positions.isNotEmpty) _lastGood = positions;
      return positions.isNotEmpty ? positions : (_lastGood ?? []);
    } catch (e) {
      debugPrint('[Luas] Fetch failed: $e');
      return _lastGood ?? [];
    }
  }

  Future<List<({VehiclePosition pos, int dueMins})>> _fetchStop(
      _LuasStop stop) async {
    try {
      final response = await http
          .get(Uri.parse('$_baseUrl?action=forecast&stop=${stop.code}&encrypt=false'))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return [];
      return _parseStop(response.body, stop);
    } catch (_) {
      return [];
    }
  }

  List<({VehiclePosition pos, int dueMins})> _parseStop(
      String xml, _LuasStop stop) {
    final result = <({VehiclePosition pos, int dueMins})>[];
    final now = DateTime.now();
    final nowMins = now.hour * 60 + now.minute;

    final dirRe = RegExp(
      r'<direction name="([^"]+)">(.*?)</direction>',
      dotAll: true,
    );
    final tramRe = RegExp(r'<tram dueMins="(\d+)" destination="([^"]+)"');

    for (final dirMatch in dirRe.allMatches(xml)) {
      final dirName = dirMatch.group(1)!;
      final isInbound = dirName == 'Inbound';
      final dirChar = isInbound ? 'I' : 'O';

      final isRed = stop.redIdx >= 0;
      final lineChar = isRed ? 'R' : 'G';
      final stops = isRed ? _redStops : _greenStops;
      final idx = isRed ? stop.redIdx : stop.greenIdx;
      final stopsToTerminal =
          isInbound ? idx : (stops.length - 1 - idx);

      for (final t in tramRe.allMatches(dirMatch.group(2)!)) {
        final dueMins = int.parse(t.group(1)!);
        if (dueMins > _maxDueMins) continue;

        final destination = t.group(2)!;

        // Stable ID: bucket estimated terminal-arrival minute into 10-min slots.
        final estTerminal =
            nowMins + dueMins + stopsToTerminal * _avgStopIntervalMins;
        final slot = (estTerminal / 10).floor();
        final vehicleId = 'LUAS-$lineChar-$dirChar-$slot';

        // routeId determines color+icon; vehicleLabel shown in bottom sheet.
        final routeId = isRed ? 'RED' : 'GREEN';
        final label = dueMins == 0
            ? '→ $destination · At stop'
            : '→ $destination · ${dueMins}m';

        // Bearing: direction of travel toward the adjacent stop.
        final nextIdx = isInbound ? idx - 1 : idx + 1;
        double? bearing;
        if (nextIdx >= 0 && nextIdx < stops.length) {
          final next = stops[nextIdx];
          bearing = _bearing(stop.lat, stop.lng, next.lat, next.lng);
        }

        result.add((
          pos: VehiclePosition(
            vehicleId: vehicleId,
            vehicleLabel: label,
            routeId: routeId,
            latitude: stop.lat,
            longitude: stop.lng,
            bearing: bearing,
          ),
          dueMins: dueMins,
        ));
      }
    }
    return result;
  }

  static double _bearing(
      double fromLat, double fromLng, double toLat, double toLng) {
    final dLat = toLat - fromLat;
    final dLng =
        (toLng - fromLng) * cos(fromLat * pi / 180);
    if (dLat == 0 && dLng == 0) return 0;
    return (atan2(dLng, dLat) * 180 / pi + 360) % 360;
  }
}

// ── Stop data ───────────────────────────────────────────────────────────────

class _LuasStop {
  const _LuasStop(this.code, this.lat, this.lng,
      {this.redIdx = -1, this.greenIdx = -1});
  final String code;
  final double lat, lng;
  final int redIdx, greenIdx;
}

// Red Line: The Point (index 0) → Saggart / Tallaght branches (last index)
const List<_LuasStop> _redStops = [
  _LuasStop('TPT', 53.34835,    -6.22926,    redIdx: 0),
  _LuasStop('SDK', 53.34882,    -6.23715,    redIdx: 1),
  _LuasStop('MYS', 53.34925,    -6.24339,    redIdx: 2),
  _LuasStop('GDK', 53.34953,    -6.24758,    redIdx: 3),
  _LuasStop('CON', 53.35092,    -6.24994,    redIdx: 4),
  _LuasStop('BUS', 53.35008,    -6.25145,    redIdx: 5),
  _LuasStop('ABB', 53.34859,    -6.25817,    redIdx: 6),
  _LuasStop('JER', 53.34769,    -6.26533,    redIdx: 7),
  _LuasStop('FOU', 53.34686,    -6.27344,    redIdx: 8),
  _LuasStop('SMI', 53.34713,    -6.27773,    redIdx: 9),
  _LuasStop('MUS', 53.34787,    -6.28671,    redIdx: 10),
  _LuasStop('HEU', 53.34665,    -6.29181,    redIdx: 11),
  _LuasStop('JAM', 53.34194,    -6.29336,    redIdx: 12),
  _LuasStop('FAT', 53.33844,    -6.29255,    redIdx: 13),
  _LuasStop('RIA', 53.33791,    -6.29724,    redIdx: 14),
  _LuasStop('SUI', 53.33662,    -6.30721,    redIdx: 15),
  _LuasStop('GOL', 53.33589,    -6.31357,    redIdx: 16),
  _LuasStop('DRI', 53.33536,    -6.31816,    redIdx: 17),
  _LuasStop('BLA', 53.33426,    -6.32739,    redIdx: 18),
  _LuasStop('BLU', 53.32930,    -6.33379,    redIdx: 19),
  _LuasStop('KYL', 53.32666,    -6.34344,    redIdx: 20),
  _LuasStop('RED', 53.31683,    -6.36987,    redIdx: 21),
  _LuasStop('KIN', 53.30369,    -6.36525,    redIdx: 22),
  _LuasStop('BEL', 53.29929,    -6.37489,    redIdx: 23),
  _LuasStop('COO', 53.29351,    -6.38440,    redIdx: 24),
  _LuasStop('HOS', 53.28937,    -6.37885,    redIdx: 25),
  _LuasStop('TAL', 53.28749,    -6.37459,    redIdx: 26),
  _LuasStop('FET', 53.29352,    -6.39555,    redIdx: 27),
  _LuasStop('CVN', 53.29098,    -6.40685,    redIdx: 28),
  _LuasStop('CIT', 53.28783,    -6.41891,    redIdx: 29),
  _LuasStop('FOR', 53.28425,    -6.42460,    redIdx: 30),
  _LuasStop('SAG', 53.28468,    -6.43776,    redIdx: 31),
];

// Green Line: Broombridge (index 0) → Brides Glen (last index)
const List<_LuasStop> _greenStops = [
  _LuasStop('BRO', 53.37224,    -6.29768,    greenIdx: 0),
  _LuasStop('CAB', 53.36433,    -6.28197,    greenIdx: 1),
  _LuasStop('PHI', 53.36038,    -6.27888,    greenIdx: 2),
  _LuasStop('GRA', 53.35719,    -6.27734,    greenIdx: 3),
  _LuasStop('BRD', 53.35407,    -6.27376,    greenIdx: 4),
  _LuasStop('DOM', 53.35135,    -6.26554,    greenIdx: 5),
  _LuasStop('PAR', 53.35310,    -6.26050,    greenIdx: 6),
  _LuasStop('OUP', 53.35161,    -6.26103,    greenIdx: 7),
  _LuasStop('OGP', 53.34885,    -6.25988,    greenIdx: 8),
  _LuasStop('MAR', 53.34924,    -6.25774,    greenIdx: 9),
  _LuasStop('WES', 53.34636,    -6.25897,    greenIdx: 10),
  _LuasStop('TRY', 53.34528,    -6.25826,    greenIdx: 11),
  _LuasStop('DAW', 53.34217,    -6.25796,    greenIdx: 12),
  _LuasStop('STS', 53.33907,    -6.26133,    greenIdx: 13),
  _LuasStop('HAR', 53.33336,    -6.26265,    greenIdx: 14),
  _LuasStop('CHA', 53.33067,    -6.25868,    greenIdx: 15),
  _LuasStop('RAN', 53.32643,    -6.25620,    greenIdx: 16),
  _LuasStop('BEE', 53.32082,    -6.25465,    greenIdx: 17),
  _LuasStop('COW', 53.31647,    -6.25345,    greenIdx: 18),
  _LuasStop('MIL', 53.30992,    -6.25173,    greenIdx: 19),
  _LuasStop('WIN', 53.30156,    -6.25071,    greenIdx: 20),
  _LuasStop('DUN', 53.29236,    -6.24512,    greenIdx: 21),
  _LuasStop('BAL', 53.28611,    -6.23677,    greenIdx: 22),
  _LuasStop('KIL', 53.28301,    -6.22389,    greenIdx: 23),
  _LuasStop('STI', 53.27931,    -6.20992,    greenIdx: 24),
  _LuasStop('SAN', 53.27760,    -6.20468,    greenIdx: 25),
  _LuasStop('CPK', 53.27015,    -6.20376,    greenIdx: 26),
  _LuasStop('GLE', 53.26634,    -6.20994,    greenIdx: 27),
  _LuasStop('GAL', 53.26116,    -6.20602,    greenIdx: 28),
  _LuasStop('LEO', 53.25825,    -6.19836,    greenIdx: 29),
  _LuasStop('BAW', 53.25505,    -6.18448,    greenIdx: 30),
  _LuasStop('CCK', 53.25403,    -6.16991,    greenIdx: 31),
  _LuasStop('LAU', 53.25061,    -6.15501,    greenIdx: 32),
  _LuasStop('CHE', 53.24533,    -6.14585,    greenIdx: 33),
  _LuasStop('BRI', 53.24208,    -6.14289,    greenIdx: 34),
];

final List<_LuasStop> _allStops = [..._redStops, ..._greenStops];
