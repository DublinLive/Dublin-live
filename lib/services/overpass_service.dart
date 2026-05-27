import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/poi.dart';

class OverpassService {
  OverpassService._();
  static final OverpassService instance = OverpassService._();

  static const _endpoint = 'https://overpass-api.de/api/interpreter';
  static const _radiusMetres = 1500;

  // Simple cache: rounded lat/lng → results, so we don't re-fetch on tiny pans
  final Map<String, List<Poi>> _cache = {};

  String _cacheKey(double lat, double lng) =>
      '${(lat * 100).round()}_${(lng * 100).round()}';

  Future<List<Poi>> fetchNearby(double lat, double lng) async {
    final key = _cacheKey(lat, lng);
    if (_cache.containsKey(key)) return _cache[key]!;

    const r = _radiusMetres;
    final query = '''
[out:json][timeout:15];
(
  node["amenity"="fuel"](around:$r,$lat,$lng);
  node["shop"="supermarket"](around:$r,$lat,$lng);
  node["amenity"="supermarket"](around:$r,$lat,$lng);
  node["shop"="convenience"](around:$r,$lat,$lng);
  node["shop"="grocery"](around:$r,$lat,$lng);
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

      final pois = elements.map((e) {
        final tags = (e['tags'] as Map<String, dynamic>?) ?? {};
        final name = tags['name'] as String? ??
            tags['brand'] as String? ??
            'Unknown';
        final amenity = tags['amenity'] as String? ?? '';
        final type = amenity == 'fuel' ? PoiType.fuel : PoiType.grocery;
        return Poi(
          id: e['id'].toString(),
          name: name,
          lat: (e['lat'] as num).toDouble(),
          lng: (e['lon'] as num).toDouble(),
          type: type,
        );
      }).toList();

      _cache[key] = pois;
      debugPrint('[Overpass] ${pois.length} POIs near $lat,$lng');
      return pois;
    } catch (e) {
      debugPrint('[Overpass] Error: $e');
      return [];
    }
  }

  void clearCache() => _cache.clear();
}
