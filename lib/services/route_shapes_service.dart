import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

/// Fetches accurate transit route geometries from OpenStreetMap (Overpass API).
///
/// Draw hardcoded fallback shapes immediately, then call [fetchAll] in the
/// background to upgrade to OSM track-level accuracy.
class RouteShapesService {
  RouteShapesService._();
  static final RouteShapesService instance = RouteShapesService._();

  static const _api = 'https://overpass-api.de/api/interpreter';

  // Shapes rarely change — cache for the session lifetime.
  Map<String, List<Position>>? _cache;

  /// Returns a map with keys: 'dart', 'howthBranch', 'luasGreen',
  /// 'luasRed', 'luasRedSaggart'. Missing keys mean fetch failed; caller
  /// should fall back to hardcoded positions.
  Future<Map<String, List<Position>>> fetchAll() async {
    if (_cache != null) return _cache!;

    try {
      // Single Overpass query: all tram routes in Dublin + DART rail routes.
      // Bounding box (south, west, north, east) covers full Dublin network.
      const query = r'''
[out:json][timeout:28];
(
  relation["route"="tram"](53.1,-6.60,53.45,-6.05);
  relation["route"="rail"]["name"~"DART"](52.9,-6.60,53.60,-5.90);
);
out geom;
''';

      debugPrint('[RouteShapes] Fetching OSM shapes…');
      final response = await http.post(
        Uri.parse(_api),
        headers: {'Content-Type': 'application/x-www-form-urlencoded'},
        body: 'data=${Uri.encodeComponent(query)}',
      ).timeout(const Duration(seconds: 32));

      if (response.statusCode != 200) {
        debugPrint('[RouteShapes] Overpass returned ${response.statusCode}');
        return {};
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final elements =
          (data['elements'] as List).cast<Map<String, dynamic>>();

      debugPrint('[RouteShapes] Got ${elements.length} relations');

      final result = <String, List<Position>>{};

      // ── Classify relations by name ──────────────────────────────────────
      final trams = elements
          .where((e) => e['tags']?['route'] == 'tram')
          .toList();
      final rails = elements
          .where((e) => e['tags']?['route'] == 'rail')
          .toList();

      // Luas Green — any tram relation whose name contains "Green"
      final greenRels = trams.where((e) {
        final n = (e['tags']?['name'] ?? '') as String;
        return n.toLowerCase().contains('green');
      }).toList();
      if (greenRels.isNotEmpty) {
        final pts = _longestChain(greenRels);
        if (pts.isNotEmpty) result['luasGreen'] = pts;
      }

      // Luas Red — trunk (Tallaght ↔ The Point)
      final redRels = trams.where((e) {
        final n = (e['tags']?['name'] ?? '') as String;
        final nl = n.toLowerCase();
        // Include "Red" relations but exclude Saggart-only ones
        return nl.contains('red') && !nl.contains('saggart');
      }).toList();
      if (redRels.isNotEmpty) {
        final pts = _longestChain(redRels);
        if (pts.isNotEmpty) result['luasRed'] = pts;
      }

      // Luas Red — Saggart branch
      final saggartRels = trams.where((e) {
        final n = (e['tags']?['name'] ?? '') as String;
        return n.toLowerCase().contains('saggart');
      }).toList();
      if (saggartRels.isNotEmpty) {
        final pts = _longestChain(saggartRels);
        if (pts.isNotEmpty) result['luasRedSaggart'] = pts;
      }

      // DART main line (exclude Howth-only relations)
      final dartMain = rails.where((e) {
        final n = (e['tags']?['name'] ?? '') as String;
        return !n.toLowerCase().contains('howth');
      }).toList();
      if (dartMain.isNotEmpty) {
        final pts = _longestChain(dartMain);
        if (pts.isNotEmpty) result['dart'] = pts;
      }

      // DART Howth branch
      final howthRels = rails.where((e) {
        final n = (e['tags']?['name'] ?? '') as String;
        return n.toLowerCase().contains('howth');
      }).toList();
      if (howthRels.isNotEmpty) {
        final pts = _longestChain(howthRels);
        if (pts.isNotEmpty) result['howthBranch'] = pts;
      }

      debugPrint('[RouteShapes] Result: '
          '${result.map((k, v) => MapEntry(k, '${v.length} pts'))}');

      _cache = result;
      return result;
    } catch (e) {
      debugPrint('[RouteShapes] Fetch failed: $e');
      return {};
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  /// From a list of OSM relations, chains the one with the most way members.
  List<Position> _longestChain(List<Map<String, dynamic>> relations) {
    Map<String, dynamic>? best;
    int bestCount = 0;
    for (final rel in relations) {
      final members =
          (rel['members'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      final count =
          members.where((m) => m['type'] == 'way').length;
      if (count > bestCount) {
        bestCount = count;
        best = rel;
      }
    }
    return best == null ? [] : _chainRelation(best);
  }

  /// Converts an OSM relation's way members into an ordered list of positions.
  List<Position> _chainRelation(Map<String, dynamic> relation) {
    final members =
        (relation['members'] as List?)?.cast<Map<String, dynamic>>() ?? [];

    final segs = members
        .where((m) {
          final type = m['type'] as String?;
          final role = m['role'] as String? ?? '';
          final geom = m['geometry'];
          // Keep route ways only — exclude platforms and stop markers
          return type == 'way' &&
              role != 'platform' &&
              role != 'stop' &&
              geom != null;
        })
        .map((m) {
          final geom = (m['geometry'] as List).cast<Map<String, dynamic>>();
          return geom
              .map((g) => Position(
                    (g['lon'] as num).toDouble(),
                    (g['lat'] as num).toDouble(),
                  ))
              .toList();
        })
        .where((s) => s.length >= 2)
        .toList();

    return _chainWays(segs);
  }

  /// Stitches way segments end-to-end, reversing where needed.
  List<Position> _chainWays(List<List<Position>> segs) {
    if (segs.isEmpty) return [];

    final chain = List<Position>.from(segs.first);

    for (int i = 1; i < segs.length; i++) {
      final seg = segs[i];
      if (seg.isEmpty) continue;

      final tail = chain.last;
      final dStart = _dist2(tail, seg.first);
      final dEnd = _dist2(tail, seg.last);

      if (dStart <= dEnd) {
        // Append forward, skipping duplicate start node if coincident
        chain.addAll(dStart < 1e-12 ? seg.skip(1) : seg);
      } else {
        // Append reversed, skipping duplicate end node if coincident
        final rev = seg.reversed.toList();
        chain.addAll(dEnd < 1e-12 ? rev.skip(1) : rev);
      }
    }

    return chain;
  }

  // Squared angular distance — sufficient for near/far comparison.
  double _dist2(Position a, Position b) {
    final d0 = (a[0] as num).toDouble() - (b[0] as num).toDouble();
    final d1 = (a[1] as num).toDouble() - (b[1] as num).toDouble();
    return d0 * d0 + d1 * d1;
  }
}
