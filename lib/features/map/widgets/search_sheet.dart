import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../models/bus_stop.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';

/// Full-screen search overlay.
/// Shows matching live routes + nearby stops as the user types.
/// Calls [onRouteSelected] with the routeId to filter the map,
/// or [onFlyTo] with coordinates to move the camera to a stop.
class SearchSheet extends StatefulWidget {
  final List<VehiclePosition> vehicles;
  final List<BusStop> stops;
  final void Function(String routeId, double lat, double lng) onRouteSelected;
  final void Function(double lat, double lng) onFlyTo;

  const SearchSheet({
    super.key,
    required this.vehicles,
    required this.stops,
    required this.onRouteSelected,
    required this.onFlyTo,
  });

  @override
  State<SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<SearchSheet> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  String _query = '';

  // Deduplicated route entries derived from live vehicles
  late final List<_RouteEntry> _allRoutes;

  @override
  void initState() {
    super.initState();
    _allRoutes = _buildRoutes(widget.vehicles);
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  static List<_RouteEntry> _buildRoutes(List<VehiclePosition> vehicles) {
    final seen = <String>{};
    final entries = <_RouteEntry>[];
    for (final v in vehicles) {
      final label = _routeLabel(v.routeId);
      final key = '${label}_${v.routeType.name}';
      if (seen.add(key)) {
        entries.add(_RouteEntry(
          routeId: v.routeId,
          label: label,
          type: v.routeType,
          sampleLat: v.latitude,
          sampleLng: v.longitude,
        ));
      }
    }
    entries.sort((a, b) => a.label.compareTo(b.label));
    return entries;
  }

  static String _routeLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    return parts.length >= 2 ? parts[1] : parts[0];
  }

  List<_RouteEntry> get _matchedRoutes {
    if (_query.isEmpty) return _allRoutes.take(12).toList();
    final q = _query.toLowerCase();
    return _allRoutes
        .where((r) =>
            r.label.toLowerCase().contains(q) ||
            r.type.label.toLowerCase().contains(q))
        .take(12)
        .toList();
  }

  List<BusStop> get _matchedStops {
    if (_query.length < 2) return [];
    final q = _query.toLowerCase();
    return widget.stops
        .where((s) => s.name.toLowerCase().contains(q))
        .take(6)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final routes = _matchedRoutes;
    final stops = _matchedStops;
    final hasResults = routes.isNotEmpty || stops.isNotEmpty;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          // ── Search bar ───────────────────────────────────────────────────
          SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF1C2128),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(left: 14),
                            child: Icon(Icons.search_rounded,
                                color: Colors.white54, size: 20),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _controller,
                              focusNode: _focus,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 16),
                              cursorColor: const Color(0xFF4A90D9),
                              decoration: const InputDecoration(
                                hintText: 'Route number or stop name…',
                                hintStyle: TextStyle(
                                    color: Colors.white38, fontSize: 16),
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 14),
                              ),
                              onChanged: (v) => setState(() => _query = v),
                              textInputAction: TextInputAction.search,
                            ),
                          ),
                          if (_query.isNotEmpty)
                            GestureDetector(
                              onTap: () {
                                _controller.clear();
                                setState(() => _query = '');
                              },
                              child: const Padding(
                                padding: EdgeInsets.only(right: 12),
                                child: Icon(Icons.close_rounded,
                                    color: Colors.white38, size: 18),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.of(context).pop();
                    },
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4),
                      child: Text('Cancel',
                          style: TextStyle(
                              color: Color(0xFF4A90D9),
                              fontSize: 16,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // ── Results ──────────────────────────────────────────────────────
          Expanded(
            child: Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              decoration: BoxDecoration(
                color: const Color(0xFF1C2128),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white12),
              ),
              child: !hasResults
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.search_off_rounded,
                              color: Colors.white24, size: 48),
                          const SizedBox(height: 12),
                          Text(
                            _query.isEmpty
                                ? 'Type a route or stop name'
                                : 'No results for "$_query"',
                            style: const TextStyle(
                                color: Colors.white38, fontSize: 14),
                          ),
                        ],
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      children: [
                        if (routes.isNotEmpty) ...[
                          _SectionHeader(
                              label: _query.isEmpty
                                  ? 'Live Routes'
                                  : 'Routes'),
                          ...routes.map((r) => _RouteRow(
                                entry: r,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  Navigator.of(context).pop();
                                  widget.onRouteSelected(
                                      r.routeId, r.sampleLat, r.sampleLng);
                                },
                              )),
                        ],
                        if (stops.isNotEmpty) ...[
                          _SectionHeader(label: 'Nearby Stops'),
                          ...stops.map((s) => _StopRow(
                                stop: s,
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  Navigator.of(context).pop();
                                  widget.onFlyTo(s.lat, s.lng);
                                },
                              )),
                        ],
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Data class ───────────────────────────────────────────────────────────────

class _RouteEntry {
  final String routeId;
  final String label;
  final RouteType type;
  final double sampleLat, sampleLng;

  const _RouteEntry({
    required this.routeId,
    required this.label,
    required this.type,
    required this.sampleLat,
    required this.sampleLng,
  });
}

// ── Row widgets ──────────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String label;
  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Text(label.toUpperCase(),
          style: const TextStyle(
              color: Colors.white38,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8)),
    );
  }
}

class _RouteRow extends StatelessWidget {
  final _RouteEntry entry;
  final VoidCallback onTap;
  const _RouteRow({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: entry.type.color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(entry.type.icon, color: entry.type.color, size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.label,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700)),
                  Text(entry.type.label,
                      style: const TextStyle(
                          color: Colors.white38, fontSize: 12)),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios_rounded,
                color: Colors.white24, size: 14),
          ],
        ),
      ),
    );
  }
}

class _StopRow extends StatelessWidget {
  final BusStop stop;
  final VoidCallback onTap;
  const _StopRow({required this.stop, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFF4A90D9).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.place_rounded,
                  color: Color(0xFF4A90D9), size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(stop.name,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                  if (stop.routes.isNotEmpty)
                    Text(stop.routes.take(5).join(' · '),
                        style: const TextStyle(
                            color: Colors.white38, fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            const Icon(Icons.arrow_forward_ios_rounded,
                color: Colors.white24, size: 14),
          ],
        ),
      ),
    );
  }
}
