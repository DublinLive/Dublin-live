import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/vehicles_provider.dart';
import 'journey_options_screen.dart';

class RoutesScreen extends ConsumerStatefulWidget {
  const RoutesScreen({super.key});

  @override
  ConsumerState<RoutesScreen> createState() => _RoutesScreenState();
}

class _RoutesScreenState extends ConsumerState<RoutesScreen> {
  // From
  geo.Position? _currentPosition;
  bool _locating = true;
  final _fromController = TextEditingController();
  _Place? _fromPlace;
  bool _fromIsGps = true;

  // To
  final _toController = TextEditingController();
  _Place? _toPlace;

  // Autocomplete search
  Timer? _debounce;
  List<_Place> _suggestions = [];
  bool _searching = false;
  bool _activeSearchIsFrom = false;

  // Recent journeys
  List<_RecentTrip> _recent = [];

  // Browse filter state
  final Set<RouteType> _browseFilter =
      RouteType.values.toSet()..remove(RouteType.unknown);
  final _routeSearchCtrl = TextEditingController();
  String _routeQuery = '';

  @override
  void initState() {
    super.initState();
    _fetchLocation();
    _loadRecent();
    _fromController.addListener(
        () => _onChanged(_fromController.text, isFrom: true));
    _toController.addListener(
        () => _onChanged(_toController.text, isFrom: false));
    _routeSearchCtrl.addListener(
        () => setState(() => _routeQuery = _routeSearchCtrl.text.trim().toLowerCase()));
  }

  @override
  void dispose() {
    _fromController.dispose();
    _toController.dispose();
    _routeSearchCtrl.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  // ── GPS ───────────────────────────────────────────────────────────────────

  Future<void> _fetchLocation() async {
    try {
      var perm = await geo.Geolocator.checkPermission();
      if (perm == geo.LocationPermission.denied) {
        perm = await geo.Geolocator.requestPermission();
      }
      if (perm == geo.LocationPermission.deniedForever) {
        if (mounted) setState(() => _locating = false);
        return;
      }
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings:
            const geo.LocationSettings(accuracy: geo.LocationAccuracy.high),
      );
      if (mounted) setState(() { _currentPosition = pos; _locating = false; });
    } catch (_) {
      if (mounted) setState(() => _locating = false);
    }
  }

  // ── Journey planner search ────────────────────────────────────────────────

  void _onChanged(String q, {required bool isFrom}) {
    if (isFrom) {
      _fromIsGps = false;
      _fromPlace = null;
    } else {
      _toPlace = null;
    }
    _debounce?.cancel();
    if (q.trim().length < 2) {
      setState(() => _suggestions = []);
      return;
    }
    _activeSearchIsFrom = isFrom;
    final normalized = _normalizeEircode(q.trim());
    _debounce = Timer(const Duration(milliseconds: 350), () => _geocode(normalized));
  }

  // Eircode: 1 letter + 2 digits + optional space + 4 alphanumeric chars
  // "D08KOT9" or "D08 KOT9" → "D08 KOT9"
  static String _normalizeEircode(String q) {
    final clean = q.replaceAll(' ', '');
    final m = RegExp(r'^([A-Za-z]\d{2})([A-Za-z0-9]{4})$').firstMatch(clean);
    if (m != null) return '${m.group(1)!.toUpperCase()} ${m.group(2)!.toUpperCase()}';
    return q;
  }

  static bool _isEircode(String q) =>
      RegExp(r'^[A-Za-z]\d{2}\s[A-Za-z0-9]{4}$').hasMatch(q.trim());

  Future<void> _geocode(String q) async {
    setState(() => _searching = true);
    try {
      if (_isEircode(q)) {
        await _geocodeEircodeWithHere(q);
      } else {
        await _geocodeWithMapbox(q);
      }
    } catch (_) {
      if (mounted) setState(() { _suggestions = []; _searching = false; });
    }
  }

  Future<void> _geocodeEircodeWithHere(String q) async {
    final key = dotenv.env['HERE_API_KEY'] ?? '';
    if (key.isEmpty || key == 'YOUR_KEY_HERE') {
      return _geocodeWithMapbox(q);
    }
    final uri = Uri.parse(
      'https://geocode.search.hereapi.com/v1/geocode'
      '?q=${Uri.encodeComponent(q)}'
      '&in=countryCode:IRL'
      '&limit=5'
      '&apiKey=$key',
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 8));
    if (!mounted) return;
    if (resp.statusCode == 200) {
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final items = (body['items'] as List?)?.cast<Map<String, dynamic>>() ?? [];
      if (items.isEmpty) return _geocodeWithMapbox(q);
      setState(() {
        _suggestions = items.map((item) {
          final pos = item['position'] as Map<String, dynamic>;
          final addr = item['address'] as Map<String, dynamic>?;
          final label = addr?['label'] as String? ?? item['title'] as String? ?? q;
          final short = (item['title'] as String?) ?? label.split(',').first;
          return _Place(
            name: label,
            shortName: short,
            lat: (pos['lat'] as num).toDouble(),
            lng: (pos['lng'] as num).toDouble(),
          );
        }).toList();
        _searching = false;
      });
    } else {
      await _geocodeWithMapbox(q);
    }
  }

  Future<void> _geocodeWithMapbox(String q) async {
    final token = dotenv.env['MAPBOX_ACCESS_TOKEN'] ?? '';
    final uri = Uri.parse(
      'https://api.mapbox.com/geocoding/v5/mapbox.places/'
      '${Uri.encodeComponent(q)}.json'
      '?access_token=$token&country=ie'
      '&bbox=-6.8,53.0,-5.8,53.8&limit=6'
      '&types=address,place,poi,postcode',
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 8));
    if (!mounted) return;
    if (resp.statusCode == 200) {
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final features = (body['features'] as List).cast<Map<String, dynamic>>();
      setState(() {
        _suggestions = features.map((f) {
          final c = (f['center'] as List).cast<num>();
          return _Place(
            name: f['place_name'] as String,
            shortName: (f['text'] as String?) ??
                (f['place_name'] as String).split(',').first,
            lat: c[1].toDouble(),
            lng: c[0].toDouble(),
          );
        }).toList();
        _searching = false;
      });
    } else {
      setState(() { _suggestions = []; _searching = false; });
    }
  }

  void _selectPlace(_Place place) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (_activeSearchIsFrom) {
        _fromPlace = place;
        _fromIsGps = false;
        _fromController.text = place.shortName;
      } else {
        _toPlace = place;
        _toController.text = place.shortName;
      }
      _suggestions = [];
    });
  }

  void _resetFrom() {
    setState(() {
      _fromIsGps = true;
      _fromPlace = null;
      _fromController.clear();
      _suggestions = [];
    });
  }

  void _swap() {
    final oldTo = _toPlace;
    final oldFrom = _fromPlace;
    setState(() {
      if (oldTo != null) {
        _fromPlace = oldTo;
        _fromIsGps = false;
        _fromController.text = oldTo.shortName;
      } else {
        _fromIsGps = true;
        _fromPlace = null;
        _fromController.clear();
      }
      _toPlace = oldFrom ??
          (_currentPosition != null
              ? _Place(
                  name: 'My location',
                  shortName: 'My location',
                  lat: _currentPosition!.latitude,
                  lng: _currentPosition!.longitude,
                )
              : null);
      if (_toPlace != null) _toController.text = _toPlace!.shortName;
      _suggestions = [];
    });
  }

  // ── Recent journeys ───────────────────────────────────────────────────────

  static const _key = 'route_planner_recent';

  Future<void> _loadRecent() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_key) ?? [];
    if (mounted) {
      setState(() {
        _recent = raw
            .map((s) =>
                _RecentTrip.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
      });
    }
  }

  Future<void> _saveRecent(_Place from, _Place to) async {
    final trip = _RecentTrip(
      fromLabel: from.shortName,
      toLabel: to.shortName,
      toLat: to.lat,
      toLng: to.lng,
      fromLat: from.lat,
      fromLng: from.lng,
    );
    final updated = [
      trip,
      ..._recent.where(
          (t) => t.fromLabel != trip.fromLabel || t.toLabel != trip.toLabel),
    ].take(6).toList();
    setState(() => _recent = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _key, updated.map((t) => jsonEncode(t.toJson())).toList());
  }

  Future<void> _deleteRecent(int i) async {
    final updated = [..._recent]..removeAt(i);
    setState(() => _recent = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _key, updated.map((t) => jsonEncode(t.toJson())).toList());
  }

  // ── Get Directions ────────────────────────────────────────────────────────

  Future<void> _getDirections() async {
    final double oLat, oLng;
    if (_fromIsGps && _currentPosition != null) {
      oLat = _currentPosition!.latitude;
      oLng = _currentPosition!.longitude;
    } else if (_fromPlace != null) {
      oLat = _fromPlace!.lat;
      oLng = _fromPlace!.lng;
    } else {
      return;
    }
    if (_toPlace == null) return;

    final fromLabel =
        _fromIsGps ? 'My location' : (_fromPlace?.shortName ?? 'Origin');
    final fromPlace =
        _Place(name: fromLabel, shortName: fromLabel, lat: oLat, lng: oLng);
    await _saveRecent(fromPlace, _toPlace!);
    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => JourneyOptionsScreen(
          fromLat: oLat,
          fromLng: oLng,
          toLat: _toPlace!.lat,
          toLng: _toPlace!.lng,
          fromLabel: fromLabel,
          toLabel: _toPlace!.shortName,
        ),
      ),
    );
  }

  bool get _canSearch {
    final hasFrom =
        _fromIsGps ? _currentPosition != null : _fromPlace != null;
    return hasFrom && _toPlace != null;
  }

  // ── Browse helpers ────────────────────────────────────────────────────────

  // Extract human-readable route number from GTFS route_id.
  // TFI format: "{operator} {route_number} {dir} {accessibility}"
  // e.g. "1 46A c a" → "46A", "03C 120 e a" → "120", "DART" → "DART"
  static String _displayLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final label = parts.length >= 2 ? parts[1] : parts[0];
    return label.length > 6 ? label.substring(0, 6) : label;
  }

  static int _typeOrder(RouteType t) => switch (t) {
        RouteType.dart => 0,
        RouteType.luasGreen => 1,
        RouteType.luasRed => 2,
        RouteType.rail => 3,
        _ => 4,
      };

  static int _routeNum(String label) {
    final m = RegExp(r'\d+').firstMatch(label);
    return m != null ? int.parse(m.group(0)!) : 9999;
  }

  List<_RouteInfo> _buildRouteList(List<VehiclePosition> vehicles) {
    final map = <String, _RouteInfo>{};
    for (final v in vehicles) {
      final label = _displayLabel(v.routeId);
      final key = '${label}_${v.routeType.name}';
      final isMoving = (v.speedMps ?? 0) > 0.5;
      if (map.containsKey(key)) {
        final r = map[key]!;
        map[key] = _RouteInfo(
          routeId: r.routeId,
          label: r.label,
          type: r.type,
          total: r.total + 1,
          moving: r.moving + (isMoving ? 1 : 0),
        );
      } else {
        map[key] = _RouteInfo(
          routeId: v.routeId,
          label: label,
          type: v.routeType,
          total: 1,
          moving: isMoving ? 1 : 0,
        );
      }
    }

    var list = map.values
        .where((r) => _browseFilter.contains(r.type))
        .where((r) =>
            _routeQuery.isEmpty ||
            r.label.toLowerCase().contains(_routeQuery))
        .toList();

    list.sort((a, b) {
      final tA = _typeOrder(a.type);
      final tB = _typeOrder(b.type);
      if (tA != tB) return tA.compareTo(tB);
      return _routeNum(a.label).compareTo(_routeNum(b.label));
    });

    return list;
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final vehiclesAsync = ref.watch(vehiclesProvider);
    final showSuggestions = _suggestions.isNotEmpty || _searching;

    return Scaffold(
      appBar: AppBar(title: const Text('Routes')),
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        behavior: HitTestBehavior.translucent,
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            // ── Journey planner card ─────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Material(
                  color: context.cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: context.borderColor),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _SearchField(
                        controller: _fromController,
                        hint: _fromIsGps
                            ? (_locating ? 'Getting location…' : 'My location')
                            : 'From',
                        icon: Icons.circle,
                        iconColor: AppColors.primary,
                        iconSize: 12,
                        isGps: _fromIsGps,
                        isLoading: _fromIsGps && _locating,
                        showClear: !_fromIsGps,
                        onClear: _resetFrom,
                        onTap: () {
                          if (_fromIsGps) {
                            setState(() => _fromIsGps = false);
                            _fromController.clear();
                          }
                          setState(() => _activeSearchIsFrom = true);
                        },
                        onChanged: (v) => _onChanged(v, isFrom: true),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Stack(
                          alignment: Alignment.centerRight,
                          children: [
                            Divider(
                                color: context.borderColor,
                                height: 1,
                                indent: 40),
                            Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const SizedBox(width: 40),
                                  GestureDetector(
                                    onTap: _swap,
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        color: context.borderColor,
                                        shape: BoxShape.circle,
                                      ),
                                      child: Icon(Icons.swap_vert_rounded,
                                          size: 18,
                                          color: context.textSecondary),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      _SearchField(
                        controller: _toController,
                        hint: 'Where to?',
                        icon: Icons.square_rounded,
                        iconColor: _toPlace != null
                            ? context.textPrimary
                            : context.textSecondary,
                        iconSize: 12,
                        showClear: _toController.text.isNotEmpty,
                        onClear: () {
                          _toController.clear();
                          setState(() {
                            _toPlace = null;
                            _suggestions = [];
                          });
                        },
                        onTap: () =>
                            setState(() => _activeSearchIsFrom = false),
                        onChanged: (v) => _onChanged(v, isFrom: false),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // ── Get Directions button ────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _canSearch ? _getDirections : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      disabledBackgroundColor:
                          AppColors.primary.withValues(alpha: 0.3),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon:
                        const Icon(Icons.directions_transit_rounded, size: 20),
                    label: const Text('Get Directions',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ),

            const SliverToBoxAdapter(child: SizedBox(height: 20)),

            // ── Autocomplete suggestions ─────────────────────────────────
            if (showSuggestions) ...[
              if (_searching && _suggestions.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: Center(
                      child: CircularProgressIndicator(
                          color: context.primaryColor, strokeWidth: 2),
                    ),
                  ),
                )
              else
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (_, i) {
                      if (i.isOdd) {
                        return Divider(
                            color: context.borderColor,
                            height: 1,
                            indent: 52);
                      }
                      final p = _suggestions[i ~/ 2];
                      final parts = p.name.split(',');
                      return ListTile(
                        leading: Icon(Icons.location_on_outlined,
                            color: context.textSecondary, size: 20),
                        title: Text(parts.first.trim(),
                            style: TextStyle(
                                color: context.textPrimary, fontSize: 14)),
                        subtitle: parts.length > 1
                            ? Text(parts.sublist(1).join(',').trim(),
                                style: TextStyle(
                                    color: context.textSecondary,
                                    fontSize: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis)
                            : null,
                        onTap: () => _selectPlace(p),
                      );
                    },
                    childCount: _suggestions.length * 2 - 1,
                  ),
                ),
            ] else ...[
              // ── Recent journeys ────────────────────────────────────────
              if (_recent.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        Text('RECENT JOURNEYS',
                            style: TextStyle(
                                color: context.textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8)),
                      ],
                    ),
                  ),
                ),
                SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (_, i) {
                      final trip = _recent[i];
                      return Dismissible(
                        key: ValueKey('rr_${trip.fromLabel}_${trip.toLabel}_$i'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 24),
                          color: const Color(0xFFE53935),
                          child: const Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Icon(Icons.delete_outline_rounded,
                                  color: Colors.white, size: 18),
                              SizedBox(width: 6),
                              Text('Delete',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13)),
                            ],
                          ),
                        ),
                        onDismissed: (_) => _deleteRecent(i),
                        child: ListTile(
                          dense: true,
                          onTap: () {
                            final oLat =
                                _currentPosition?.latitude ?? trip.fromLat;
                            final oLng =
                                _currentPosition?.longitude ?? trip.fromLng;
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => JourneyOptionsScreen(
                                  fromLat: oLat,
                                  fromLng: oLng,
                                  toLat: trip.toLat,
                                  toLng: trip.toLng,
                                  fromLabel: _currentPosition != null
                                      ? 'My location'
                                      : trip.fromLabel,
                                  toLabel: trip.toLabel,
                                ),
                              ),
                            );
                          },
                          leading: Icon(Icons.history_rounded,
                              color: context.textSecondary, size: 18),
                          title: Text(
                            '${trip.fromLabel} → ${trip.toLabel}',
                            style: TextStyle(
                                color: context.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Icon(Icons.chevron_right_rounded,
                              color: context.textSecondary, size: 18),
                        ),
                      );
                    },
                    childCount: _recent.length,
                  ),
                ),
                SliverToBoxAdapter(
                  child: Divider(
                      color: context.borderColor, height: 1, indent: 16),
                ),
                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],

              // ── Live Routes header ─────────────────────────────────────
              SliverToBoxAdapter(
                child: vehiclesAsync.when(
                  data: (vehicles) {
                    final routes = _buildRouteList(vehicles);
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Row(
                        children: [
                          Text('LIVE ROUTES',
                              style: TextStyle(
                                  color: context.textSecondary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8)),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${routes.length}',
                              style: TextStyle(
                                  color: context.primaryColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700),
                            ),
                          ),
                          const Spacer(),
                          // Live pulse dot
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFF4CAF50),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text('Live',
                              style: TextStyle(
                                  color: context.textSecondary,
                                  fontSize: 11)),
                        ],
                      ),
                    );
                  },
                  loading: () => Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Text('LIVE ROUTES',
                        style: TextStyle(
                            color: context.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.8)),
                  ),
                  error: (_, _) => const SizedBox.shrink(),
                ),
              ),

              // ── Filter chips ───────────────────────────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: RouteType.values
                          .where((t) => t != RouteType.unknown)
                          .map((type) {
                        final active = _browseFilter.contains(type);
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GestureDetector(
                            onTap: () => setState(() {
                              if (active && _browseFilter.length > 1) {
                                _browseFilter.remove(type);
                              } else {
                                _browseFilter.add(type);
                              }
                            }),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 7),
                              decoration: BoxDecoration(
                                color: active
                                    ? type.color.withValues(alpha: 0.15)
                                    : context.cardColor,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: active
                                      ? type.color
                                      : context.borderColor,
                                  width: active ? 1.5 : 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(type.icon,
                                      size: 13,
                                      color: active
                                          ? type.color
                                          : context.textSecondary),
                                  const SizedBox(width: 5),
                                  Text(
                                    type.label,
                                    style: TextStyle(
                                      color: active
                                          ? type.color
                                          : context.textSecondary,
                                      fontSize: 12,
                                      fontWeight: active
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ),

              // ── Route search box ───────────────────────────────────────
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: Material(
                    color: context.cardColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: context.borderColor),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: TextField(
                      controller: _routeSearchCtrl,
                      style:
                          TextStyle(color: context.textPrimary, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Search route number…',
                        hintStyle: TextStyle(
                            color: context.textSecondary, fontSize: 14),
                        prefixIcon: Icon(Icons.search_rounded,
                            color: context.textSecondary, size: 20),
                        suffixIcon: _routeQuery.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.clear,
                                    color: context.textSecondary, size: 18),
                                onPressed: () {
                                  _routeSearchCtrl.clear();
                                  setState(() => _routeQuery = '');
                                },
                              )
                            : null,
                        border: InputBorder.none,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 13),
                      ),
                    ),
                  ),
                ),
              ),

              // ── Route list ─────────────────────────────────────────────
              vehiclesAsync.when(
                data: (vehicles) {
                  final routes = _buildRouteList(vehicles);
                  if (routes.isEmpty) {
                    return SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 48),
                        child: Column(
                          children: [
                            Icon(Icons.directions_bus_outlined,
                                size: 44, color: context.textSecondary),
                            const SizedBox(height: 12),
                            Text('No routes match your filter',
                                style: TextStyle(
                                    color: context.textSecondary,
                                    fontSize: 14)),
                          ],
                        ),
                      ),
                    );
                  }
                  return SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (_, i) => _RouteRow(
                          route: routes[i],
                          onTap: () => context.push(
                              '/routes/${Uri.encodeComponent(routes[i].routeId)}'),
                        ),
                        childCount: routes.length,
                      ),
                    ),
                  );
                },
                loading: () => SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 48),
                    child: Center(
                      child: CircularProgressIndicator(
                          color: context.primaryColor, strokeWidth: 2),
                    ),
                  ),
                ),
                error: (_, _) => SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 48),
                    child: Center(
                      child: Text('Could not load routes',
                          style: TextStyle(color: context.textSecondary)),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Route row card ────────────────────────────────────────────────────────────

class _RouteRow extends StatelessWidget {
  final _RouteInfo route;
  final VoidCallback onTap;
  const _RouteRow({required this.route, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final movingPct =
        route.total > 0 ? route.moving / route.total : 0.0;
    final statusColor = movingPct >= 0.6
        ? const Color(0xFF4CAF50)
        : movingPct >= 0.2
            ? const Color(0xFFFF9800)
            : const Color(0xFF9E9E9E);

    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.borderColor),
        ),
        child: Row(
          children: [
            // Route badge
            Container(
              width: 52,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: route.type.color,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                route.label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                  letterSpacing: -0.3,
                ),
                maxLines: 1,
                overflow: TextOverflow.clip,
              ),
            ),
            const SizedBox(width: 14),

            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${route.type.label} · Route ${route.label}',
                    style: TextStyle(
                      color: context.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: statusColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${route.total} vehicle${route.total == 1 ? '' : 's'}',
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 12),
                      ),
                      if (route.moving > 0) ...[
                        Text(
                          '  ·  ${route.moving} moving',
                          style: TextStyle(
                              color: context.textSecondary, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),

            // Vehicle count bubble + chevron
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: route.type.color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${route.total}',
                    style: TextStyle(
                      color: route.type.color,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Icon(Icons.chevron_right_rounded,
                    color: context.textSecondary, size: 18),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Search field ──────────────────────────────────────────────────────────────

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final Color iconColor;
  final double iconSize;
  final bool isGps;
  final bool isLoading;
  final bool showClear;
  final VoidCallback? onClear;
  final VoidCallback? onTap;
  final ValueChanged<String> onChanged;

  const _SearchField({
    required this.controller,
    required this.hint,
    required this.icon,
    required this.iconColor,
    required this.iconSize,
    this.isGps = false,
    this.isLoading = false,
    this.showClear = false,
    this.onClear,
    this.onTap,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Icon(icon, color: iconColor, size: iconSize),
            const SizedBox(width: 12),
            Expanded(
              child: isGps
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      child: Text(
                        hint,
                        style: TextStyle(
                          color: isLoading
                              ? context.textSecondary
                              : AppColors.primary,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    )
                  : TextField(
                      controller: controller,
                      onChanged: onChanged,
                      onTap: onTap,
                      style:
                          TextStyle(color: context.textPrimary, fontSize: 15),
                      decoration: InputDecoration(
                        hintText: hint,
                        hintStyle: TextStyle(
                            color: context.textSecondary, fontSize: 15),
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
            ),
            if (isLoading)
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: context.primaryColor),
              )
            else if (showClear && onClear != null)
              GestureDetector(
                onTap: onClear,
                child: Icon(Icons.close_rounded,
                    color: context.textSecondary, size: 18),
              ),
          ],
        ),
      ),
    );
  }
}

// ── Models ────────────────────────────────────────────────────────────────────

class _RouteInfo {
  final String routeId;
  final String label;
  final RouteType type;
  final int total;
  final int moving;

  const _RouteInfo({
    required this.routeId,
    required this.label,
    required this.type,
    required this.total,
    required this.moving,
  });
}

class _Place {
  final String name, shortName;
  final double lat, lng;
  const _Place(
      {required this.name,
      required this.shortName,
      required this.lat,
      required this.lng});
}

class _RecentTrip {
  final String fromLabel, toLabel;
  final double fromLat, fromLng, toLat, toLng;

  const _RecentTrip({
    required this.fromLabel,
    required this.toLabel,
    required this.fromLat,
    required this.fromLng,
    required this.toLat,
    required this.toLng,
  });

  Map<String, dynamic> toJson() => {
        'fromLabel': fromLabel,
        'toLabel': toLabel,
        'fromLat': fromLat,
        'fromLng': fromLng,
        'toLat': toLat,
        'toLng': toLng,
      };

  factory _RecentTrip.fromJson(Map<String, dynamic> j) => _RecentTrip(
        fromLabel: j['fromLabel'] as String,
        toLabel: j['toLabel'] as String,
        fromLat: (j['fromLat'] as num).toDouble(),
        fromLng: (j['fromLng'] as num).toDouble(),
        toLat: (j['toLat'] as num).toDouble(),
        toLng: (j['toLng'] as num).toDouble(),
      );
}
