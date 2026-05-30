import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';

class JourneyPlannerScreen extends StatefulWidget {
  final String routeId;
  const JourneyPlannerScreen({super.key, required this.routeId});

  @override
  State<JourneyPlannerScreen> createState() => _JourneyPlannerScreenState();
}

class _JourneyPlannerScreenState extends State<JourneyPlannerScreen> {
  geo.Position? _currentPosition;
  bool _locating = true;
  String? _locationError;

  final _searchController = TextEditingController();
  Timer? _debounce;
  List<_Place> _suggestions = [];
  bool _searching = false;
  _Place? _destination;

  @override
  void initState() {
    super.initState();
    _fetchLocation();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _fetchLocation() async {
    try {
      var permission = await geo.Geolocator.checkPermission();
      if (permission == geo.LocationPermission.denied) {
        permission = await geo.Geolocator.requestPermission();
      }
      if (permission == geo.LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _locationError = 'Location permission denied';
            _locating = false;
          });
        }
        return;
      }
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
        ),
      );
      if (mounted) setState(() { _currentPosition = pos; _locating = false; });
    } catch (_) {
      if (mounted) {
        setState(() { _locationError = 'Could not get location'; _locating = false; });
      }
    }
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    final query = _searchController.text.trim();
    if (query.length < 3) {
      setState(() { _suggestions = []; _destination = null; });
      return;
    }
    final normalized = _normalizeEircode(query);
    _debounce = Timer(
      const Duration(milliseconds: 400),
      () => _geocode(normalized),
    );
  }

  static String _normalizeEircode(String q) {
    final clean = q.replaceAll(' ', '');
    final m = RegExp(r'^([A-Za-z]\d{2})([A-Za-z0-9]{4})$').firstMatch(clean);
    if (m != null) return '${m.group(1)!.toUpperCase()} ${m.group(2)!.toUpperCase()}';
    return q;
  }

  static bool _isEircode(String q) =>
      RegExp(r'^[A-Za-z]\d{2}\s[A-Za-z0-9]{4}$').hasMatch(q.trim());

  Future<void> _geocode(String query) async {
    setState(() => _searching = true);
    try {
      if (_isEircode(query)) {
        await _geocodeEircodeWithHere(query);
      } else {
        await _geocodeWithMapbox(query);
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
          return _Place(
            name: label,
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

  Future<void> _geocodeWithMapbox(String query) async {
    final token = dotenv.env['MAPBOX_ACCESS_TOKEN'] ?? '';
    final uri = Uri.parse(
      'https://api.mapbox.com/geocoding/v5/mapbox.places/'
      '${Uri.encodeComponent(query)}.json'
      '?access_token=$token'
      '&country=ie'
      '&bbox=-6.8,53.0,-5.8,53.8'
      '&limit=5'
      '&types=address,place,poi,postcode',
    );
    final resp = await http.get(uri).timeout(const Duration(seconds: 8));
    if (!mounted) return;
    if (resp.statusCode == 200) {
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final features = (body['features'] as List).cast<Map<String, dynamic>>();
      setState(() {
        _suggestions = features.map((f) {
          final center = (f['center'] as List).cast<num>();
          return _Place(
            name: f['place_name'] as String,
            lat: center[1].toDouble(),
            lng: center[0].toDouble(),
          );
        }).toList();
        _searching = false;
      });
    } else {
      setState(() { _suggestions = []; _searching = false; });
    }
  }

  Future<void> _openInMaps() async {
    if (_currentPosition == null || _destination == null) return;
    final oLat = _currentPosition!.latitude;
    final oLng = _currentPosition!.longitude;
    final dLat = _destination!.lat;
    final dLng = _destination!.lng;

    Uri uri;
    if (Platform.isIOS) {
      uri = Uri.parse(
        'maps://?dirflg=r&saddr=$oLat,$oLng&daddr=$dLat,$dLng',
      );
    } else {
      uri = Uri.parse(
        'https://www.google.com/maps/dir/?api=1'
        '&origin=$oLat,$oLng'
        '&destination=$dLat,$dLng'
        '&travelmode=transit',
      );
    }

    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      // Fall back to Google Maps web
      final fallback = Uri.parse(
        'https://www.google.com/maps/dir/?api=1'
        '&origin=$oLat,$oLng'
        '&destination=$dLat,$dLng'
        '&travelmode=transit',
      );
      await launchUrl(fallback, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Plan Journey · ${widget.routeId}'),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── From row ──────────────────────────────────────────────────────
          _LocationRow(
            icon: Icons.my_location_rounded,
            iconColor: AppColors.primary,
            label: 'FROM',
            child: _locating
                ? _RowText('Getting your location…',
                    color: context.textSecondary)
                : _locationError != null
                    ? _RowText(_locationError!,
                        color: const Color(0xFFEF5350))
                    : _RowText(
                        '${_currentPosition!.latitude.toStringAsFixed(5)}, '
                        '${_currentPosition!.longitude.toStringAsFixed(5)}',
                        color: context.textPrimary,
                      ),
          ),

          // Dotted connector
          Padding(
            padding: const EdgeInsets.only(left: 27),
            child: _DottedLine(color: context.borderColor),
          ),

          // ── To row ────────────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const Icon(Icons.place_rounded,
                    color: Color(0xFFEF5350), size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    style: TextStyle(color: context.textPrimary),
                    decoration: InputDecoration(
                      labelText: 'TO',
                      labelStyle: TextStyle(
                        color: context.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                      ),
                      hintText: 'Enter destination in Dublin…',
                      hintStyle: TextStyle(
                          color: context.textSecondary, fontSize: 14),
                      suffixIcon: _searching
                          ? Padding(
                              padding: const EdgeInsets.all(12),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: context.primaryColor,
                                ),
                              ),
                            )
                          : _searchController.text.isNotEmpty
                              ? IconButton(
                                  icon: Icon(Icons.clear,
                                      color: context.textSecondary),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() {
                                      _suggestions = [];
                                      _destination = null;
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

          const SizedBox(height: 8),

          // ── Body ──────────────────────────────────────────────────────────
          if (_suggestions.isNotEmpty && _destination == null)
            Expanded(
              child: ListView.separated(
                itemCount: _suggestions.length,
                separatorBuilder: (_, _i) => Divider(
                  color: context.borderColor,
                  height: 1,
                  indent: 52,
                ),
                itemBuilder: (_, i) {
                  final place = _suggestions[i];
                  final parts = place.name.split(',');
                  return ListTile(
                    leading: Icon(Icons.location_on_outlined,
                        color: context.textSecondary, size: 20),
                    title: Text(
                      parts.first.trim(),
                      style: TextStyle(
                          color: context.textPrimary, fontSize: 14),
                    ),
                    subtitle: parts.length > 1
                        ? Text(
                            parts.sublist(1).join(',').trim(),
                            style: TextStyle(
                                color: context.textSecondary,
                                fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
                        : null,
                    onTap: () => setState(() {
                      _destination = place;
                      _suggestions = [];
                      _searchController.text = parts.first.trim();
                    }),
                  );
                },
              ),
            )
          else if (_destination != null)
            Expanded(
              child: Column(
                children: [
                  // Journey summary card
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                    child: Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: context.cardColor,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.borderColor),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.directions_transit,
                                color: AppColors.primary, size: 22),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Route ${widget.routeId}',
                                  style: TextStyle(
                                    color: context.textPrimary,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'To: ${_destination!.name.split(',').first}',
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
                  ),

                  const Spacer(),

                  // Open in Maps button
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                    child: SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed:
                            _currentPosition != null ? _openInMaps : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor:
                              AppColors.primary.withValues(alpha: 0.4),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: const Icon(Icons.map_outlined, size: 20),
                        label: const Text(
                          'Open in Maps',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Expanded(
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.search_rounded,
                        size: 48, color: context.textSecondary),
                    const SizedBox(height: 12),
                    Text(
                      'Search for your destination above',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 15),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── Helpers ──────────────────────────────────────────────────────────────────

class _Place {
  final String name;
  final double lat, lng;
  const _Place({required this.name, required this.lat, required this.lng});
}

class _LocationRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String label;
  final Widget child;

  const _LocationRow({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: context.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 2),
              child,
            ],
          ),
        ],
      ),
    );
  }
}

class _RowText extends StatelessWidget {
  final String text;
  final Color color;
  const _RowText(this.text, {required this.color});

  @override
  Widget build(BuildContext context) {
    return Text(text, style: TextStyle(color: color, fontSize: 14));
  }
}

class _DottedLine extends StatelessWidget {
  final Color color;
  const _DottedLine({required this.color});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 16,
      child: CustomPaint(painter: _DottedLinePainter(color: color)),
    );
  }
}

class _DottedLinePainter extends CustomPainter {
  final Color color;
  const _DottedLinePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    const dotSize = 2.0;
    const gap = 4.0;
    double y = 0;
    while (y < size.height) {
      canvas.drawCircle(Offset(0, y), dotSize / 2, paint);
      y += dotSize + gap;
    }
  }

  @override
  bool shouldRepaint(_) => false;
}
