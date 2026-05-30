import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/bus_stop.dart';

class StopsService {
  StopsService._();
  static final StopsService instance = StopsService._();

  static const _endpoint = 'https://overpass-api.de/api/interpreter';
  static const _radiusMetres = 700;

  // Cache rounded to ~55 m grid so tiny pans reuse results
  final Map<String, List<BusStop>> _cache = {};

  String _cacheKey(double lat, double lng) =>
      '${(lat * 200).round()}_${(lng * 200).round()}';

  Future<List<BusStop>> fetchNearby(double lat, double lng) async {
    final key = _cacheKey(lat, lng);
    if (_cache.containsKey(key)) return _cache[key]!;

    const r = _radiusMetres;
    final query = '''
[out:json][timeout:15];
(
  node["highway"="bus_stop"](around:$r,$lat,$lng);
  node["public_transport"="platform"](around:$r,$lat,$lng);
  node["public_transport"="stop_position"]["bus"="yes"](around:$r,$lat,$lng);
  node["railway"="tram_stop"](around:$r,$lat,$lng);
  node["railway"="station"](around:$r,$lat,$lng);
);
out body;
''';

    try {
      final response = await http.post(
        Uri.parse(_endpoint),
        body: {'data': query},
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) return [];

      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final elements = (json['elements'] as List).cast<Map<String, dynamic>>();

      final seen = <String>{};
      final stops = <BusStop>[];

      for (final e in elements) {
        final id = e['id'].toString();
        if (seen.contains(id)) continue;
        seen.add(id);

        final tags = (e['tags'] as Map<String, dynamic>?) ?? {};
        final name = (tags['name'] as String?)?.trim() ??
            (tags['ref'] as String?)?.trim() ??
            'Stop';
        final routeRef = tags['route_ref'] as String? ?? '';
        final routes = routeRef.isEmpty
            ? <String>[]
            : routeRef
                .split(RegExp(r'[,;|]'))
                .map((r) => r.trim())
                .where((r) => r.isNotEmpty)
                .toList();

        stops.add(BusStop(
          id: id,
          name: name,
          lat: (e['lat'] as num).toDouble(),
          lng: (e['lon'] as num).toDouble(),
          routes: routes,
        ));
      }

      _cache[key] = stops;
      debugPrint('[Stops] ${stops.length} stops near $lat,$lng');
      return stops;
    } catch (e) {
      debugPrint('[Stops] Error: $e');
      return [];
    }
  }

  void clearCache() => _cache.clear();
}
