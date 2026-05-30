import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../../core/theme/app_theme_ext.dart';
import '../../../services/google_directions_service.dart';

class CarRouteScreen extends StatefulWidget {
  final double fromLat, fromLng, toLat, toLng;
  final String fromLabel, toLabel;
  final CarRouteResult route;

  const CarRouteScreen({
    super.key,
    required this.fromLat,
    required this.fromLng,
    required this.toLat,
    required this.toLng,
    required this.fromLabel,
    required this.toLabel,
    required this.route,
  });

  @override
  State<CarRouteScreen> createState() => _CarRouteScreenState();
}

class _CarRouteScreenState extends State<CarRouteScreen> {
  MapboxMap? _map;
  PolylineAnnotationManager? _lineManager;
  PointAnnotationManager? _pinManager;

  bool _navigating = false;
  bool _arrived = false;
  StreamSubscription<geo.Position>? _posStream;

  int _remainingDistM = 0;
  int _remainingTimeSecs = 0;
  CarManeuver? _currentManeuver;
  int _distToManeuverM = 0;

  @override
  void initState() {
    super.initState();
    _remainingDistM = widget.route.distanceM;
    _remainingTimeSecs = widget.route.durationSecs;
  }

  @override
  void dispose() {
    _posStream?.cancel();
    super.dispose();
  }

  // ── Map ───────────────────────────────────────────────────────────────────

  Future<void> _onMapCreated(MapboxMap controller) async {
    _map = controller;
    final preset = context.isDark ? 'night' : 'day';
    await controller.style
        .setStyleImportConfigProperty('basemap', 'lightPreset', preset);
    await controller.location.updateSettings(
      LocationComponentSettings(enabled: true, pulsingEnabled: true),
    );
    _lineManager =
        await controller.annotations.createPolylineAnnotationManager();
    _pinManager =
        await controller.annotations.createPointAnnotationManager();
    await _drawRoute();
  }

  Future<void> _drawRoute() async {
    if (_lineManager == null) return;

    final pts = widget.route.polylinePoints;
    if (pts.isNotEmpty) {
      await _lineManager!.create(PolylineAnnotationOptions(
        geometry: LineString(
          coordinates: pts.map((p) => Position(p.$2, p.$1)).toList(),
        ),
        lineColor: const Color(0xFF4CAF50).toARGB32(),
        lineWidth: 5.0,
        lineOpacity: 0.9,
      ));
    }

    final fromBytes = await _makePin(const Color(0xFF4A90D9));
    final toBytes = await _makePin(const Color(0xFFE53935));
    await _pinManager?.create(PointAnnotationOptions(
      geometry: Point(coordinates: Position(widget.fromLng, widget.fromLat)),
      image: fromBytes,
      iconSize: 1.0,
      iconAnchor: IconAnchor.CENTER,
    ));
    await _pinManager?.create(PointAnnotationOptions(
      geometry: Point(coordinates: Position(widget.toLng, widget.toLat)),
      image: toBytes,
      iconSize: 1.0,
      iconAnchor: IconAnchor.CENTER,
    ));

    await _fitCamera();
  }

  Future<void> _fitCamera() async {
    final pts = widget.route.polylinePoints;
    if (pts.isEmpty || _map == null) return;
    final lats = pts.map((p) => p.$1);
    final lngs = pts.map((p) => p.$2);
    await _map!.setCamera(CameraOptions(
      center: Point(
          coordinates: Position(
              (lngs.reduce(math.min) + lngs.reduce(math.max)) / 2,
              (lats.reduce(math.min) + lats.reduce(math.max)) / 2)),
      zoom: _zoomFor(lats.reduce(math.min), lngs.reduce(math.min),
          lats.reduce(math.max), lngs.reduce(math.max)),
      pitch: 0,
      bearing: 0,
    ));
  }

  // ── Navigation ────────────────────────────────────────────────────────────

  Future<void> _startNavigation() async {
    var perm = await geo.Geolocator.checkPermission();
    if (perm == geo.LocationPermission.denied) {
      perm = await geo.Geolocator.requestPermission();
    }
    if (perm == geo.LocationPermission.denied ||
        perm == geo.LocationPermission.deniedForever) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Location permission required for navigation')));
      }
      return;
    }

    setState(() {
      _navigating = true;
      _arrived = false;
    });

    // Immediately grab position and zoom in like Google Maps / Waze —
    // don't wait for the stream to fire.
    try {
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.bestForNavigation,
        ),
      );
      if (mounted) {
        await _map?.flyTo(
          CameraOptions(
            center: Point(coordinates: Position(pos.longitude, pos.latitude)),
            bearing: pos.heading >= 0 ? pos.heading : 0,
            pitch: 45.0,
            zoom: 16.5,
          ),
          MapAnimationOptions(duration: 1800, startDelay: 0),
        );
        _recalcProgress(pos.latitude, pos.longitude);
      }
    } catch (_) {}

    _posStream = geo.Geolocator.getPositionStream(
      locationSettings: const geo.LocationSettings(
        accuracy: geo.LocationAccuracy.bestForNavigation,
        distanceFilter: 5,
      ),
    ).listen(_onGpsUpdate, onError: (_) {});
  }

  void _stopNavigation() {
    _posStream?.cancel();
    _posStream = null;
    setState(() {
      _navigating = false;
      _arrived = false;
      _remainingDistM = widget.route.distanceM;
      _remainingTimeSecs = widget.route.durationSecs;
      _currentManeuver = null;
    });
    _fitCamera();
  }

  void _onGpsUpdate(geo.Position pos) {
    if (!mounted || !_navigating) return;

    _map?.flyTo(
      CameraOptions(
        center: Point(coordinates: Position(pos.longitude, pos.latitude)),
        bearing: pos.heading >= 0 ? pos.heading : 0,
        pitch: 45.0,
        zoom: 16.5,
      ),
      MapAnimationOptions(duration: 900, startDelay: 0),
    );

    _recalcProgress(pos.latitude, pos.longitude);
  }

  void _recalcProgress(double lat, double lng) {
    final pts = widget.route.polylinePoints;
    if (pts.isEmpty) return;

    double totalM = 0;
    double progressM = 0;
    double bestD = double.infinity;
    double bestProgressM = 0;

    for (int i = 0; i < pts.length - 1; i++) {
      final aLat = pts[i].$1, aLng = pts[i].$2;
      final bLat = pts[i + 1].$1, bLng = pts[i + 1].$2;
      final segM = _haversineM(aLat, aLng, bLat, bLng);

      final dx = bLng - aLng, dy = bLat - aLat;
      double t = 0;
      if (dx != 0 || dy != 0) {
        t = ((lng - aLng) * dx + (lat - aLat) * dy) / (dx * dx + dy * dy);
        t = t.clamp(0.0, 1.0);
      }
      final projLat = aLat + t * dy, projLng = aLng + t * dx;
      final d = _haversineM(lat, lng, projLat, projLng);
      if (d < bestD) {
        bestD = d;
        bestProgressM = progressM + t * segM;
      }
      progressM += segM;
      totalM += segM;
    }

    final remaining = (totalM - bestProgressM).clamp(0.0, totalM);
    final pct = totalM > 0 ? (bestProgressM / totalM).clamp(0.0, 1.0) : 0.0;

    CarManeuver? cur;
    int distToNext = 0;
    for (final m in widget.route.maneuvers) {
      if (m.cumulativeDistM > bestProgressM) {
        cur = m;
        distToNext = (m.cumulativeDistM - bestProgressM).round();
        break;
      }
    }

    if (mounted) {
      setState(() {
        _remainingDistM = remaining.round();
        _remainingTimeSecs =
            ((1.0 - pct) * widget.route.durationSecs).round();
        _currentManeuver = cur;
        _distToManeuverM = distToNext;
        _arrived = remaining < 30;
      });
    }

    if (_arrived) _stopNavigation();
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.of(context).padding;
    return Scaffold(
      body: Stack(
        children: [
          // Full-screen map
          Positioned.fill(
            child: MapWidget(
              key: ValueKey('car_${widget.fromLat}_${widget.toLat}'),
              onMapCreated: _onMapCreated,
              // ignore: deprecated_member_use
              cameraOptions: CameraOptions(
                center: Point(
                  coordinates: Position(
                    (widget.fromLng + widget.toLng) / 2,
                    (widget.fromLat + widget.toLat) / 2,
                  ),
                ),
                zoom: 11.0,
              ),
              styleUri: MapboxStyles.STANDARD,
            ),
          ),

          if (_navigating)
            ..._navOverlay(context, padding)
          else
            ..._previewOverlay(context, padding),
        ],
      ),
    );
  }

  // ── Preview overlay (before navigation starts) ────────────────────────────

  List<Widget> _previewOverlay(BuildContext context, EdgeInsets padding) {
    return [
      Positioned(
        top: padding.top + 8,
        left: 8,
        child: Material(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(50),
          elevation: 4,
          shadowColor: Colors.black26,
          child: InkWell(
            borderRadius: BorderRadius.circular(50),
            onTap: () => Navigator.pop(context),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(Icons.arrow_back_ios_new_rounded,
                  size: 18, color: context.textPrimary),
            ),
          ),
        ),
      ),
      Positioned(
        bottom: 0,
        left: 0,
        right: 0,
        child: _PreviewPanel(
          route: widget.route,
          toLabel: widget.toLabel,
          onStart: _startNavigation,
        ),
      ),
    ];
  }

  // ── Navigation overlay ────────────────────────────────────────────────────

  List<Widget> _navOverlay(BuildContext context, EdgeInsets padding) {
    final maneuver = _currentManeuver;
    final eta = DateTime.now().add(Duration(seconds: _remainingTimeSecs));
    final etaH =
        eta.hour > 12 ? eta.hour - 12 : (eta.hour == 0 ? 12 : eta.hour);
    final etaMin = eta.minute.toString().padLeft(2, '0');
    final period = eta.hour >= 12 ? 'PM' : 'AM';

    return [
      // Instruction banner
      Positioned(
        top: padding.top + 10,
        left: 12,
        right: 12,
        child: Material(
          borderRadius: BorderRadius.circular(18),
          color: const Color(0xFF1565C0),
          elevation: 10,
          shadowColor: Colors.black38,
          child: Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Icon(
                  _maneuverIcon(maneuver?.instruction ?? ''),
                  color: Colors.white,
                  size: 38,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _distLabel(_distToManeuverM),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        maneuver?.instruction ?? 'Continue on route',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),

      // Bottom HUD
      Positioned(
        bottom: 0,
        left: 0,
        right: 0,
        child: Container(
          decoration: BoxDecoration(
            color: context.cardColor,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(22)),
            boxShadow: [
              BoxShadow(
                  blurRadius: 24,
                  color: Colors.black.withValues(alpha: 0.18))
            ],
          ),
          padding: EdgeInsets.fromLTRB(
              20, 18, 20, padding.bottom + 18),
          child: Row(
            children: [
              // Time + ETA
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _timeLabel(_remainingTimeSecs),
                    style: TextStyle(
                      color: context.textPrimary,
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Text(
                    'ETA $etaH:$etaMin $period',
                    style:
                        TextStyle(color: context.textSecondary, fontSize: 12),
                  ),
                ],
              ),

              const Spacer(),

              // Distance
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _distLabel(_remainingDistM),
                    style: TextStyle(
                      color: context.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text('remaining',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 11)),
                ],
              ),

              const SizedBox(width: 16),

              // Stop button
              GestureDetector(
                onTap: _stopNavigation,
                child: Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE53935),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Icon(Icons.close_rounded,
                      color: Colors.white, size: 26),
                ),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  static IconData _maneuverIcon(String instruction) {
    final s = instruction.toLowerCase();
    if (s.contains('u-turn') || s.contains('uturn')) {
      return Icons.u_turn_left_rounded;
    }
    if (s.contains('right')) return Icons.turn_right_rounded;
    if (s.contains('left')) return Icons.turn_left_rounded;
    if (s.contains('arrive') || s.contains('destination')) {
      return Icons.flag_rounded;
    }
    if (s.contains('exit') || s.contains('ramp') || s.contains('merge')) {
      return Icons.fork_right_rounded;
    }
    if (s.contains('roundabout')) return Icons.roundabout_left_rounded;
    return Icons.straight_rounded;
  }

  static String _distLabel(int meters) {
    if (meters < 50) return 'Now';
    if (meters < 1000) return '${(meters ~/ 10) * 10} m';
    return '${(meters / 1000).toStringAsFixed(1)} km';
  }

  static String _timeLabel(int secs) {
    final m = secs ~/ 60;
    if (m < 60) return '$m min';
    return '${m ~/ 60}h ${m % 60}m';
  }

  static double _haversineM(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLng = (lng2 - lng1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  static Future<Uint8List> _makePin(Color color) async {
    const s = 40.0;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawCircle(
        Offset(s / 2, s / 2), s / 2 - 2, Paint()..color = color);
    canvas.drawCircle(
        Offset(s / 2, s / 2), s / 2 - 7, Paint()..color = Colors.white);
    canvas.drawCircle(
        Offset(s / 2, s / 2), s / 2 - 12, Paint()..color = color);
    final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
    return (await img.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
  }

  static double _zoomFor(
      double minLat, double minLng, double maxLat, double maxLng) {
    final d = _distKm(minLat, minLng, maxLat, maxLng);
    if (d < 1) return 13.5;
    if (d < 3) return 12.5;
    if (d < 6) return 11.5;
    if (d < 12) return 10.5;
    return 9.5;
  }

  static double _distKm(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = (lat2 - lat1) * math.pi / 180;
    final dLng = (lng2 - lng1) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(lat1 * math.pi / 180) *
            math.cos(lat2 * math.pi / 180) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }
}

// ── Preview panel ─────────────────────────────────────────────────────────────

class _PreviewPanel extends StatelessWidget {
  final CarRouteResult route;
  final String toLabel;
  final VoidCallback onStart;

  const _PreviewPanel({
    required this.route,
    required this.toLabel,
    required this.onStart,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        boxShadow: [
          BoxShadow(
              blurRadius: 24,
              color: Colors.black.withValues(alpha: 0.15))
        ],
      ),
      padding: EdgeInsets.fromLTRB(
          20, 16, 20, MediaQuery.of(context).padding.bottom + 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Handle
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: context.borderColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 18),

          Row(
            children: [
              Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                  color: const Color(0xFF4CAF50).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.directions_car_rounded,
                    color: Color(0xFF4CAF50), size: 26),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${route.durationText}  ·  ${route.distanceText}',
                      style: TextStyle(
                        color: context.textPrimary,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      toLabel,
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 18),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: onStart,
              icon: const Icon(Icons.navigation_rounded,
                  color: Colors.white, size: 20),
              label: const Text(
                'Start Navigation',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF4CAF50),
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
