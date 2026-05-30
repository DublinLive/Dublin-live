import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';

class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key});

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  // Origin
  geo.Position? _origin;
  bool _locating = true;

  // Destination
  final _destFocus = FocusNode();
  final _destController = TextEditingController();
  _Place? _destination;

  // Time
  DateTime _leaveAt = DateTime.now();
  bool _leaveNow = true;

  // Search
  Timer? _debounce;
  List<_Place> _suggestions = [];
  bool _searching = false;
  bool _showSuggestions = false;

  // Recent trips
  List<_Trip> _recentTrips = [];

  @override
  void initState() {
    super.initState();
    _fetchLocation();
    _loadRecentTrips();
    _destController.addListener(_onDestChanged);
  }

  @override
  void dispose() {
    _destController.dispose();
    _destFocus.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  // ── Location ───────────────────────────────────────────────────────────────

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
        locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high),
      );
      if (mounted) setState(() { _origin = pos; _locating = false; });
    } catch (_) {
      if (mounted) setState(() => _locating = false);
    }
  }

  // ── Destination search ─────────────────────────────────────────────────────

  void _onDestChanged() {
    final q = _destController.text.trim();
    if (q.isEmpty) {
      setState(() {
        _suggestions = [];
        _destination = null;
        _showSuggestions = false;
      });
      return;
    }
    setState(() { _destination = null; _showSuggestions = true; });
    _debounce?.cancel();
    if (q.length < 2) return;
    final normalized = _normalizeEircode(q);
    _debounce =
        Timer(const Duration(milliseconds: 350), () => _geocode(normalized));
  }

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
    if (key.isEmpty || key == 'YOUR_KEY_HERE') return _geocodeWithMapbox(q);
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
      '?access_token=$token'
      '&country=ie'
      '&bbox=-6.8,53.0,-5.8,53.8'
      '&limit=6'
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

  void _selectDestination(_Place place) {
    setState(() {
      _destination = place;
      _suggestions = [];
      _showSuggestions = false;
      _destController.text = place.shortName;
    });
    FocusScope.of(context).unfocus();
  }

  // ── Swap ───────────────────────────────────────────────────────────────────

  void _swap() {
    if (_destination == null) return;
    final dest = _destination!;
    setState(() {
      _destination = null;
      _destController.text = 'My location';
    });
    // Simple: just clear and set dest text to "My location"
    // The origin is always GPS for now
    _destController.clear();
    _destController.text = dest.shortName;
  }

  // ── Time ───────────────────────────────────────────────────────────────────

  void _adjustTime(int minutes) {
    setState(() {
      _leaveNow = false;
      _leaveAt = (_leaveNow ? DateTime.now() : _leaveAt)
          .add(Duration(minutes: minutes));
      if (_leaveAt.isBefore(DateTime.now())) {
        _leaveAt = DateTime.now();
        _leaveNow = true;
      }
    });
  }

  void _setLeaveNow() =>
      setState(() { _leaveAt = DateTime.now(); _leaveNow = true; });

  // ── Recent trips ───────────────────────────────────────────────────────────

  static const _tripsKey = 'recent_trips_v2';

  Future<void> _loadRecentTrips() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_tripsKey) ?? [];
    if (mounted) {
      setState(() {
        _recentTrips = raw
            .map((s) =>
                _Trip.fromJson(jsonDecode(s) as Map<String, dynamic>))
            .toList();
      });
    }
  }

  Future<void> _saveTrip(_Place dest) async {
    final trip = _Trip(
      destLabel: dest.shortName,
      destFull: dest.name,
      destLat: dest.lat,
      destLng: dest.lng,
      savedAt: DateTime.now(),
    );
    final updated = [
      trip,
      ..._recentTrips.where((t) => t.destFull != dest.name),
    ].take(8).toList();
    setState(() => _recentTrips = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _tripsKey,
        updated.map((t) => jsonEncode(t.toJson())).toList());
  }

  Future<void> _deleteTrip(int index) async {
    final updated = [..._recentTrips]..removeAt(index);
    setState(() => _recentTrips = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
        _tripsKey,
        updated.map((t) => jsonEncode(t.toJson())).toList());
  }

  // ── Open in Maps ──────────────────────────────────────────────────────────

  Future<void> _openInMaps({double? dLat, double? dLng}) async {
    if (_origin == null) return;
    final oLat = _origin!.latitude;
    final oLng = _origin!.longitude;
    final destLat = dLat ?? _destination?.lat;
    final destLng = dLng ?? _destination?.lng;
    if (destLat == null || destLng == null) return;

    if (_destination != null && dLat == null) await _saveTrip(_destination!);

    final Uri uri;
    if (Platform.isIOS) {
      uri = Uri.parse(
          'maps://?dirflg=r&saddr=$oLat,$oLng&daddr=$destLat,$destLng');
    } else {
      uri = Uri.parse(
        'https://www.google.com/maps/dir/?api=1'
        '&origin=$oLat,$oLng'
        '&destination=$destLat,$destLng'
        '&travelmode=transit',
      );
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canGo = _origin != null && _destination != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Plan')),
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        behavior: HitTestBehavior.translucent,
        child: Column(
          children: [
            // ── Input card ───────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Container(
                decoration: BoxDecoration(
                  color: context.cardColor,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: context.borderColor),
                ),
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
                child: Column(
                  children: [
                    // Origin field
                    Container(
                      decoration: BoxDecoration(
                        color: context.borderColor,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                      child: Row(
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: const BoxDecoration(
                              color: AppColors.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'My location',
                              style: TextStyle(
                                color: _locating
                                    ? context.textSecondary
                                    : AppColors.primary,
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          if (_locating)
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.primary),
                            ),
                        ],
                      ),
                    ),

                    // Three dots + swap
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const SizedBox(width: 5),
                          Column(
                            children: [
                              _Dot(),
                              _Dot(),
                              _Dot(),
                            ],
                          ),
                          const Spacer(),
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

                    // Destination field
                    Container(
                      decoration: BoxDecoration(
                        color: context.borderColor,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 4),
                      child: Row(
                        children: [
                          Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: _destination != null
                                  ? context.textPrimary
                                  : Colors.transparent,
                              border: Border.all(
                                  color: context.textSecondary,
                                  width: 1.5),
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextField(
                              controller: _destController,
                              focusNode: _destFocus,
                              style: TextStyle(
                                  color: context.textPrimary,
                                  fontSize: 15),
                              decoration: InputDecoration(
                                hintText: 'Set destination',
                                hintStyle: TextStyle(
                                    color: context.textSecondary,
                                    fontSize: 15),
                                border: InputBorder.none,
                                isDense: true,
                                contentPadding:
                                    const EdgeInsets.symmetric(vertical: 10),
                                suffixIcon: _searching
                                    ? const Padding(
                                        padding: EdgeInsets.all(10),
                                        child: SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: AppColors.primary),
                                        ),
                                      )
                                    : _destController.text.isNotEmpty
                                        ? IconButton(
                                            icon: Icon(Icons.clear,
                                                color: context.textSecondary,
                                                size: 18),
                                            onPressed: () {
                                              _destController.clear();
                                              setState(() {
                                                _destination = null;
                                                _suggestions = [];
                                                _showSuggestions = false;
                                              });
                                            },
                                          )
                                        : null,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // ── Leave now / time bar ─────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(
                children: [
                  GestureDetector(
                    onTap: _setLeaveNow,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 10),
                      decoration: BoxDecoration(
                        color: _leaveNow
                            ? AppColors.primary
                            : context.cardColor,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _leaveNow
                              ? AppColors.primary
                              : context.borderColor,
                        ),
                      ),
                      child: Text(
                        'Leave now',
                        style: TextStyle(
                          color: _leaveNow
                              ? Colors.white
                              : context.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    decoration: BoxDecoration(
                      color: context.cardColor,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: context.borderColor),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _TimeArrow(
                            icon: Icons.chevron_left_rounded,
                            onTap: () => _adjustTime(-15)),
                        Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(
                            _leaveNow
                                ? 'Now'
                                : _formatDiff(_leaveAt),
                            style: TextStyle(
                              color: context.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        _TimeArrow(
                            icon: Icons.chevron_right_rounded,
                            onTap: () => _adjustTime(15)),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // ── Get directions (when dest selected) ──────────────────────
            if (canGo)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _openInMaps,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.directions_rounded, size: 20),
                    label: const Text('Get Directions',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),

            const SizedBox(height: 8),

            // ── Suggestions OR recent trips ──────────────────────────────
            Expanded(
              child: _showSuggestions
                  ? _SuggestionsList(
                      results: _suggestions,
                      isLoading: _searching,
                      onSelect: _selectDestination,
                    )
                  : _RecentTrips(
                      trips: _recentTrips,
                      onTap: (trip) => _openInMaps(
                          dLat: trip.destLat, dLng: trip.destLng),
                      onDelete: _deleteTrip,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDiff(DateTime t) {
    final diff = t.difference(DateTime.now()).inMinutes;
    if (diff <= 0) return 'Now';
    if (diff < 60) return '+$diff min';
    final h = diff ~/ 60;
    final m = diff % 60;
    return m == 0 ? '+${h}h' : '+${h}h ${m}m';
  }
}

// ── Dot connector ─────────────────────────────────────────────────────────────

class _Dot extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 3,
      height: 3,
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: BoxDecoration(
        color: context.textSecondary,
        shape: BoxShape.circle,
      ),
    );
  }
}

// ── Suggestions list ──────────────────────────────────────────────────────────

class _SuggestionsList extends StatelessWidget {
  final List<_Place> results;
  final bool isLoading;
  final ValueChanged<_Place> onSelect;

  const _SuggestionsList({
    required this.results,
    required this.isLoading,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    if (isLoading && results.isEmpty) {
      return Center(
        child: CircularProgressIndicator(
            color: context.primaryColor, strokeWidth: 2),
      );
    }
    if (results.isEmpty) {
      return Center(
        child: Text('No results found',
            style: TextStyle(color: context.textSecondary)),
      );
    }
    return ListView.separated(
      itemCount: results.length,
      separatorBuilder: (_, _i) =>
          Divider(color: context.borderColor, height: 1, indent: 52),
      itemBuilder: (_, i) {
        final p = results[i];
        final parts = p.name.split(',');
        return ListTile(
          leading: Icon(Icons.location_on_outlined,
              color: context.textSecondary, size: 20),
          title: Text(parts.first.trim(),
              style: TextStyle(
                  color: context.textPrimary, fontSize: 14)),
          subtitle: parts.length > 1
              ? Text(
                  parts.sublist(1).join(',').trim(),
                  style: TextStyle(
                      color: context.textSecondary, fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )
              : null,
          onTap: () => onSelect(p),
        );
      },
    );
  }
}

// ── Recent trips ──────────────────────────────────────────────────────────────

class _RecentTrips extends StatelessWidget {
  final List<_Trip> trips;
  final ValueChanged<_Trip> onTap;
  final ValueChanged<int> onDelete;

  const _RecentTrips({
    required this.trips,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    if (trips.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.history_rounded,
                size: 44, color: context.textSecondary),
            const SizedBox(height: 12),
            Text('Your recent trips will appear here',
                style: TextStyle(
                    color: context.textSecondary, fontSize: 14)),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Text(
            'Recent trips',
            style: TextStyle(
              color: context.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: trips.length,
            itemBuilder: (_, i) {
              final trip = trips[i];
              return Dismissible(
                key: ValueKey('trip_${trip.destFull}_$i'),
                direction: DismissDirection.endToStart,
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 24),
                  color: const Color(0xFFE53935),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Icon(Icons.delete_outline_rounded,
                          color: Colors.white, size: 20),
                      SizedBox(width: 6),
                      Text('Delete',
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 14)),
                    ],
                  ),
                ),
                onDismissed: (_) => onDelete(i),
                child: _TripCard(trip: trip, onTap: () => onTap(trip)),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TripCard extends StatelessWidget {
  final _Trip trip;
  final VoidCallback onTap;

  const _TripCard({required this.trip, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.borderColor),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'My location → ${trip.destLabel}',
                    style: TextStyle(
                      color: context.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  // Direction chip
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: context.borderColor,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.directions_transit_rounded,
                            size: 14, color: AppColors.primary),
                        const SizedBox(width: 6),
                        Text(
                          trip.destLabel,
                          style: TextStyle(
                              color: context.textSecondary,
                              fontSize: 12),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                color: context.textSecondary, size: 20),
          ],
        ),
      ),
    );
  }
}

// ── Time arrow button ─────────────────────────────────────────────────────────

class _TimeArrow extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  const _TimeArrow({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Icon(icon, color: context.textSecondary, size: 22),
      ),
    );
  }
}

// ── Data models ───────────────────────────────────────────────────────────────

class _Place {
  final String name;
  final String shortName;
  final double lat, lng;
  const _Place(
      {required this.name,
      required this.shortName,
      required this.lat,
      required this.lng});
}

class _Trip {
  final String destLabel;
  final String destFull;
  final double destLat, destLng;
  final DateTime savedAt;

  const _Trip({
    required this.destLabel,
    required this.destFull,
    required this.destLat,
    required this.destLng,
    required this.savedAt,
  });

  Map<String, dynamic> toJson() => {
        'destLabel': destLabel,
        'destFull': destFull,
        'destLat': destLat,
        'destLng': destLng,
        'savedAt': savedAt.toIso8601String(),
      };

  factory _Trip.fromJson(Map<String, dynamic> j) => _Trip(
        destLabel: j['destLabel'] as String,
        destFull: j['destFull'] as String,
        destLat: (j['destLat'] as num).toDouble(),
        destLng: (j['destLng'] as num).toDouble(),
        savedAt: DateTime.parse(j['savedAt'] as String),
      );
}
