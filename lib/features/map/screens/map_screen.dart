import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../../core/constants/app_constants.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/vehicles_provider.dart';
import '../widgets/filter_bar.dart';
import '../widgets/vehicle_bottom_sheet.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapboxMap? _mapboxMap;
  PointAnnotationManager? _annotationManager;
  Set<RouteType> _activeFilters =
      RouteType.values.toSet()..remove(RouteType.unknown);
  List<VehiclePosition>? _pendingVehicles;
  Brightness? _lastBrightness;

  final Map<String, VehiclePosition> _annotationToVehicle = {};

  // vehicleId → live annotation for in-place position updates
  final Map<String, PointAnnotation> _vehicleAnnotations = {};

  // vehicleId → lerp segment between consecutive real GPS fixes
  final Map<String, _LerpSegment> _snapshots = {};

  // vehicleId → last rendered (lat, lng) — start point for next lerp
  final Map<String, (double, double)> _currentAnimPos = {};

  // Mutable: overwritten when OSM shapes arrive; starts from embedded waypoints.
  // ignore: prefer_final_fields
  List<Position> _dartTrack = _dartPositions;

  // 1-second animation tick
  Timer? _animTimer;

  // Prevents concurrent _updateMarkers calls from interleaving
  bool _updating = false;

  // Camera centre used for nearest-150 culling — updated on map idle without
  // triggering a full marker redraw.
  double _cameraCenterLat = AppConstants.dublinLat;
  double _cameraCenterLng = AppConstants.dublinLng;

  // Cache so we only render + upload each unique route badge once per session
  final Map<String, bool> _imageCache = {};

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<VehiclePosition>>>(
      vehiclesProvider,
      (_, next) => next.whenData(_updateMarkers),
    );

    final vehiclesAsync = ref.watch(vehiclesProvider);

    // Switch Mapbox style when app theme changes
    final brightness = Theme.of(context).brightness;
    if (_lastBrightness != null && _lastBrightness != brightness) {
      final style =
          brightness == Brightness.dark ? MapboxStyles.DARK : MapboxStyles.LIGHT;
      _mapboxMap?.loadStyleURI(style).then((_) async {
        _annotationManager = await _mapboxMap!.annotations
            .createPointAnnotationManager();
        _vehicleAnnotations.clear();
        _annotationToVehicle.clear();
        _imageCache.clear();
        final vehicles = ref.read(vehiclesProvider).valueOrNull;
        if (vehicles != null) _updateMarkers(vehicles);
      });
    }
    _lastBrightness = brightness;

    return Scaffold(
      body: Stack(
        children: [
          MapWidget(
            key: const ValueKey('dublinLiveMap'),
            onMapCreated: _onMapCreated,
            onMapIdleListener: (_) async {
              // Update culling centre without wiping and recreating all markers.
              final cam = await _mapboxMap?.getCameraState();
              if (cam != null) {
                _cameraCenterLat = (cam.center.coordinates[1] as num).toDouble();
                _cameraCenterLng = (cam.center.coordinates[0] as num).toDouble();
              }
            },
            // ignore: deprecated_member_use
            cameraOptions: CameraOptions(
              center: Point(
                coordinates:
                    Position(AppConstants.dublinLng, AppConstants.dublinLat),
              ),
              zoom: AppConstants.defaultZoom,
            ),
            styleUri: brightness == Brightness.dark
                ? MapboxStyles.DARK
                : MapboxStyles.LIGHT,
          ),

          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                FilterBar(
                  activeFilters: _activeFilters,
                  onFilterChanged: (filters) {
                    setState(() => _activeFilters = filters);
                    vehiclesAsync.whenData(_updateMarkers);
                  },
                ),
              ],
            ),
          ),

          Positioned(
            right: 16,
            bottom: 24,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MapFab(
                  icon: Icons.my_location,
                  tooltip: 'My location',
                  onPressed: _goToMyLocation,
                ),
                const SizedBox(height: 10),
                _MapFab(
                  icon: Icons.refresh,
                  tooltip: 'Refresh',
                  onPressed: () =>
                      ref.read(vehiclesProvider.notifier).refresh(),
                ),
              ],
            ),
          ),

          Positioned(
            left: 16,
            bottom: 24,
            child: _VehicleCountBadge(
                vehiclesAsync: vehiclesAsync, filters: _activeFilters),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _animTimer?.cancel();
    super.dispose();
  }

  // ── Map lifecycle ───────────────────────────────────────────────────────────

  Future<void> _onMapCreated(MapboxMap controller) async {
    _mapboxMap = controller;

    await controller.location.updateSettings(
      LocationComponentSettings(
        enabled: true,
        pulsingEnabled: true,
        puckBearingEnabled: true,
      ),
    );

    _annotationManager =
        await controller.annotations.createPointAnnotationManager();

    // Dead-reckoning: smoothly move markers between real API updates
    _animTimer = Timer.periodic(const Duration(seconds: 1), (_) => _animTick());

    _annotationManager!.addOnPointAnnotationClickListener(
      _PointClickListener((annotation) {
        final vehicle = _annotationToVehicle[annotation.id];
        if (vehicle != null && mounted) {
          showModalBottomSheet(
            context: context,
            backgroundColor: Colors.transparent,
            isScrollControlled: true,
            builder: (_) => VehicleBottomSheet(vehicle: vehicle),
          );
        }
      }),
    );

    if (_pendingVehicles != null) {
      await _updateMarkers(_pendingVehicles!);
      _pendingVehicles = null;
    }
  }



  // ── Markers ─────────────────────────────────────────────────────────────────

  Future<void> _updateMarkers(List<VehiclePosition> vehicles) async {
    if (_annotationManager == null) {
      _pendingVehicles = vehicles;
      return;
    }
    if (_updating) return;
    _updating = true;

    try {
    final filtered = vehicles
        .where((v) => _activeFilters.contains(v.routeType))
        .toList();

    // Clear tracking maps BEFORE the async deleteAll so _animTick cannot
    // call update() on stale annotations during the await gap and re-add
    // vehicles that were just filtered out.
    _annotationToVehicle.clear();
    _vehicleAnnotations.clear();
    final activeIds = filtered.map((v) => v.vehicleId).toSet();
    _snapshots.removeWhere((id, _) => !activeIds.contains(id));

    await _annotationManager!.deleteAll();

    if (filtered.isEmpty) return;

    // Only render the 150 vehicles nearest the cached camera centre.
    // The centre is updated lazily on map idle without forcing a redraw.
    final centerLat = _cameraCenterLat;
    final centerLng = _cameraCenterLng;
    filtered.sort((a, b) {
      final da = (a.latitude - centerLat) * (a.latitude - centerLat) +
          (a.longitude - centerLng) * (a.longitude - centerLng);
      final db = (b.latitude - centerLat) * (b.latitude - centerLat) +
          (b.longitude - centerLng) * (b.longitude - centerLng);
      return da.compareTo(db);
    });
    final visible = filtered.take(150).toList();

    // Pre-upload badge images for every unique route (cached after first time)
    final uniqueKeys = <String>{};
    for (final v in visible) {
      uniqueKeys.add('${v.routeId}_${v.routeType.name}');
    }
    await Future.wait(
      uniqueKeys.map((k) {
        final v = visible.firstWhere(
            (v) => '${v.routeId}_${v.routeType.name}' == k);
        return _ensureImage(v);
      }),
    );

    final created = await _annotationManager!.createMulti(
      visible.map((v) {
        // Start at last animated position to avoid a visible jump on refresh
        final prev = _currentAnimPos[v.vehicleId];
        final startLat = prev?.$1 ?? v.latitude;
        final startLng = prev?.$2 ?? v.longitude;
        final isMoving = (v.speedMps ?? 0) > 0.5;
        final initBearing = v.bearing ??
            _computeBearing(startLat, startLng, v.latitude, v.longitude);
        return PointAnnotationOptions(
          geometry: Point(coordinates: Position(startLng, startLat)),
          iconImage: '${v.routeId}_${v.routeType.name}',
          iconSize: isMoving ? 1.0 : 0.75,
          iconOpacity: isMoving ? 1.0 : 0.55,
          iconRotate: initBearing,
        );
      }).toList(),
    );

    for (var i = 0; i < created.length; i++) {
      final annotation = created[i];
      if (annotation == null) continue;
      final vehicle = visible[i];

      _annotationToVehicle[annotation.id] = vehicle;
      _vehicleAnnotations[vehicle.vehicleId] = annotation;

      // Create a lerp segment to glide from the last animated position to the
      // new real GPS fix. Skip if the vehicle hasn't moved meaningfully (GPS
      // jitter ~15 m) so stationary buses don't twitch.
      final prev = _currentAnimPos[vehicle.vehicleId];
      final fromLat2 = prev?.$1 ?? vehicle.latitude;
      final fromLng2 = prev?.$2 ?? vehicle.longitude;
      final dLat = vehicle.latitude - fromLat2;
      final dLng = vehicle.longitude - fromLng2;
      final movedSq = dLat * dLat + dLng * dLng;
      // ~0.000000018 ≈ (0.000135°)² ≈ 15 m at Dublin's latitude
      final existingSeg = _snapshots[vehicle.vehicleId];
      if (movedSq < 0.000000018 && existingSeg != null) continue;

      final computedBearing = vehicle.bearing ??
          _computeBearing(fromLat2, fromLng2, vehicle.latitude, vehicle.longitude);
      _snapshots[vehicle.vehicleId] = _LerpSegment(
        fromLat: fromLat2,
        fromLng: fromLng2,
        toLat: vehicle.latitude,
        toLng: vehicle.longitude,
        routeType: vehicle.routeType,
        startTime: DateTime.now(),
        durationMs: vehicle.routeType == RouteType.dart ? 15000 : 60000,
        bearing: computedBearing,
      );
    }
    } finally {
      _updating = false;
    }
  }

  // ── Lerp animation ──────────────────────────────────────────────────────────

  Future<void> _animTick() async {
    if (_annotationManager == null || _snapshots.isEmpty) return;
    final now = DateTime.now();
    final updates = <Future<void>>[];

    for (final entry in _snapshots.entries) {
      final annotation = _vehicleAnnotations[entry.key];
      if (annotation == null) continue;

      final seg = entry.value;
      final rawT = now.difference(seg.startTime).inMilliseconds /
          seg.durationMs.toDouble();
      final t = rawT.clamp(0.0, 1.0);

      // Smoothstep: ease-in-out — feels like real acceleration/braking
      final ease = t * t * (3.0 - 2.0 * t);

      double lat = seg.fromLat + (seg.toLat - seg.fromLat) * ease;
      double lng = seg.fromLng + (seg.toLng - seg.fromLng) * ease;

      // Snap DART trains onto the coastal track so they never drift off the
      // blue route line between consecutive GPS fixes.
      if (seg.routeType == RouteType.dart) {
        (lat, lng) = _snapToPolyline(lat, lng, _dartTrack);
      }

      _currentAnimPos[entry.key] = (lat, lng);
      annotation.geometry = Point(coordinates: Position(lng, lat));
      annotation.iconRotate = seg.bearing;
      updates.add(
        _annotationManager!.update(annotation).catchError((_) {}),
      );
    }

    // Fire all platform-channel update calls in parallel — eliminates the
    // sequential round-trip bottleneck that caused jank with many trains.
    if (updates.isNotEmpty) await Future.wait(updates);
  }

  // ── Badge image generation ──────────────────────────────────────────────────

  Future<void> _ensureImage(VehiclePosition v) async {
    final key = '${v.routeId}_${v.routeType.name}';
    if (_imageCache.containsKey(key)) return;

    try {
      final bytes = await _renderBadge(v.routeId, v.routeType);
      final isBus = v.routeType != RouteType.dart &&
          v.routeType != RouteType.rail &&
          v.routeType != RouteType.luasRed &&
          v.routeType != RouteType.luasGreen;
      await _mapboxMap!.style.addStyleImage(
        key,
        2.0,
        MbxImage(data: bytes, width: isBus ? 88 : 120, height: 88),
        false,
        [],
        [],
        null,
      );
      _imageCache[key] = true;
    } catch (e) {
      debugPrint('[Map] Badge image failed for $key: $e');
    }
  }

  /// Renders a vehicle badge image. Bus = 88×88 directional arrow;
  /// train/tram = 120×88 side-view.
  static Future<Uint8List> _renderBadge(
      String routeId, RouteType type) async {
    // Parse TFI route ID format: "{operator} {route_number} {dir} {access}"
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    final label = raw.length > 6 ? raw.substring(0, 6) : raw;
    final fontSize = label.length <= 2 ? 22.0 : label.length <= 4 ? 18.0 : 14.0;

    final isBus = type != RouteType.dart &&
        type != RouteType.rail &&
        type != RouteType.luasRed &&
        type != RouteType.luasGreen;
    final w = isBus ? 88.0 : 120.0;
    const h = 88.0;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

    final c = type.color;
    final dark = Color.lerp(c, const Color(0xFF000000), 0.45)!;

    switch (type) {
      case RouteType.dart:
      case RouteType.rail:
        _paintTrainBadge(canvas, w, h, c, dark, label, fontSize);
      case RouteType.luasRed:
      case RouteType.luasGreen:
        _paintTramBadge(canvas, w, h, c, dark, label, fontSize);
      default:
        _paintBusBadge(canvas, w, h, c, dark, label, fontSize);
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(w.toInt(), h.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  }

  // ── Bus badge — directional arrowhead ──────────────────────────────────────
  // Canvas: 88×88. The arrow tip points UP (= forward direction of travel).
  // Mapbox rotates the whole image by iconRotate = vehicle bearing, so the
  // arrow always points in the direction the bus is moving.

  static void _paintBusBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    final cx = w / 2;

    // Layout constants (tuned for 88×88)
    const tipY = 2.0;      // arrow tip y (top of image = forward)
    const arrHW = 16.0;    // half-width of arrowhead base
    const arrBaseY = 28.0; // y where arrowhead meets the body
    const bL = 6.0, bR = 82.0;  // body left / right
    const bT = arrBaseY, bB = 84.0;
    const rad = 14.0;       // corner radius

    // Unified arrowhead-tombstone path (clockwise from tip)
    Path arrowPath() => Path()
      ..moveTo(cx, tipY)
      ..lineTo(cx + arrHW, arrBaseY)
      ..lineTo(bR - rad, bT)
      ..arcToPoint(Offset(bR, bT + rad), radius: const Radius.circular(rad))
      ..lineTo(bR, bB - rad)
      ..arcToPoint(Offset(bR - rad, bB), radius: const Radius.circular(rad))
      ..lineTo(bL + rad, bB)
      ..arcToPoint(Offset(bL, bB - rad), radius: const Radius.circular(rad))
      ..lineTo(bL, bT + rad)
      ..arcToPoint(Offset(bL + rad, bT), radius: const Radius.circular(rad))
      ..lineTo(cx - arrHW, arrBaseY)
      ..close();

    // ── Drop shadow ─────────────────────────────────────────────────────────
    canvas.drawPath(
      arrowPath(),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    // ── Body fill ──────────────────────────────────────────────────────────
    canvas.drawPath(arrowPath(), Paint()..color = c);

    // ── Gloss sheen (top of body, below arrowhead) ─────────────────────────
    canvas.drawRect(
      Rect.fromLTWH(bL + 2, bT + 2, bR - bL - 4, 14),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x26FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Rect.fromLTWH(bL, bT, bR - bL, 16)),
    );

    // ── Route number centred in the body ──────────────────────────────────
    const bodyCentreY = (bT + bB) / 2;
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: Colors.white,
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
          letterSpacing: label.length <= 2 ? 1.2 : 0.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: bR - bL - 8);
    tp.paint(canvas,
        Offset(cx - tp.width / 2, bodyCentreY - tp.height / 2));
  }

  // ── Train / DART badge ──────────────────────────────────────────────────────

  static void _paintTrainBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    // Shadow
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(3, 8, w - 6, 57), const Radius.circular(8)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    // Body
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(2, 6, w - 4, 55), const Radius.circular(8)),
      Paint()..color = c,
    );

    // Dark lower band
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(2, 41, w - 4, 20), const Radius.circular(6)),
      Paint()..color = dark,
    );

    // White accent stripe
    canvas.drawRect(
      Rect.fromLTWH(2, 37, w - 4, 6),
      Paint()..color = Colors.white.withValues(alpha: 0.28),
    );

    // Window strip
    canvas.drawRect(
      const Rect.fromLTWH(14, 11, 102, 22),
      Paint()..color = Colors.white.withValues(alpha: 0.88),
    );

    // 4 windows
    for (int i = 0; i < 4; i++) {
      final x = 15.0 + i * 25.0;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x + 1, 13, 20, 16), const Radius.circular(3)),
        Paint()..color = const Color(0xFF9FCCE8),
      );
    }

    // Front cab window
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          const Rect.fromLTWH(3, 10, 10, 25), const Radius.circular(2)),
      Paint()..color = const Color(0xFF9FCCE8),
    );

    // Headlight
    canvas.drawCircle(
        const Offset(6, 44), 4, Paint()..color = const Color(0xFFFFEE55));

    // Route number
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: Colors.white,
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 96);
    tp.paint(canvas, Offset(14 + (100 - tp.width) / 2, 44));

    // Bogies
    _paintMapBogie(canvas, 24, 76, 22, 9);
    _paintMapBogie(canvas, w - 24, 76, 22, 9);
  }

  // ── Tram / Luas badge ───────────────────────────────────────────────────────

  static void _paintTramBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    // Shadow
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(2, 9, w - 4, 54), const Radius.circular(12)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.35)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );

    // Sleek body
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(2, 7, w - 4, 52), const Radius.circular(12)),
      Paint()..color = c,
    );

    // Dark lower band
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromLTWH(2, 40, w - 4, 19), const Radius.circular(8)),
      Paint()..color = dark,
    );

    // Window strip
    canvas.drawRect(
      const Rect.fromLTWH(8, 11, 104, 24),
      Paint()..color = Colors.white.withValues(alpha: 0.88),
    );

    // 5 windows
    for (int i = 0; i < 5; i++) {
      final x = 9.0 + i * 20.4;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x + 1, 13, 17, 17), const Radius.circular(2)),
        Paint()..color = const Color(0xFF9FCCE8),
      );
    }

    // Pantograph
    final pp = Paint()
      ..color = const Color(0xFF888888)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    canvas.drawLine(const Offset(60, 5), const Offset(48, 1), pp);
    canvas.drawLine(const Offset(60, 5), const Offset(72, 1), pp);
    canvas.drawLine(const Offset(48, 1), const Offset(72, 1), pp);

    // Route number
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: Colors.white,
          fontSize: fontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 100);
    tp.paint(canvas, Offset((w - tp.width) / 2, 43));

    // Bogies
    _paintMapBogie(canvas, 24, 75, 20, 8);
    _paintMapBogie(canvas, w - 24, 75, 20, 8);
  }

  // ── Bogie helper (used by train / tram badges) ─────────────────────────────

  static void _paintMapBogie(
      Canvas canvas, double cx, double cy, double bw, double r) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, cy), width: bw, height: r * 0.5),
          Radius.circular(r * 0.1)),
      Paint()..color = const Color(0xFF333333),
    );
    for (final dx in [-bw * 0.28, bw * 0.28]) {
      canvas.drawCircle(Offset(cx + dx, cy), r * 0.55,
          Paint()..color = const Color(0xFF1A1A1A));
      canvas.drawCircle(Offset(cx + dx, cy), r * 0.28,
          Paint()..color = const Color(0xFF999999));
    }
  }

  // ── My location ─────────────────────────────────────────────────────────────

  Future<void> _goToMyLocation() async {
    if (_mapboxMap == null) return;
    try {
      final permission = await geo.Geolocator.requestPermission();
      if (permission == geo.LocationPermission.denied ||
          permission == geo.LocationPermission.deniedForever) { return; }

      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high),
      );
      await _mapboxMap!.flyTo(
        CameraOptions(
          center:
              Point(coordinates: Position(pos.longitude, pos.latitude)),
          zoom: 15.0,
        ),
        MapAnimationOptions(duration: 1200),
      );
    } catch (_) {}
  }

  // ── Bearing ─────────────────────────────────────────────────────────────────

  /// Equirectangular bearing from A → B, degrees clockwise from north.
  /// Accurate enough for Dublin-scale distances.
  static double _computeBearing(
      double fromLat, double fromLng, double toLat, double toLng) {
    final dLat = toLat - fromLat;
    final dLng = (toLng - fromLng) * math.cos(fromLat * math.pi / 180.0);
    if (dLat == 0 && dLng == 0) return 0.0;
    final angle = math.atan2(dLng, dLat) * (180.0 / math.pi);
    return (angle + 360.0) % 360.0;
  }

  // ── Track snap ──────────────────────────────────────────────────────────────

  /// Projects (lat, lng) onto the nearest segment of [poly] (GeoJSON lng/lat order).
  static (double lat, double lng) _snapToPolyline(
      double lat, double lng, List<Position> poly) {
    if (poly.length < 2) return (lat, lng);

    double bestDist = double.infinity;
    double bestLat = lat, bestLng = lng;

    for (int i = 0; i < poly.length - 1; i++) {
      final aLng = (poly[i][0] as num).toDouble();
      final aLat = (poly[i][1] as num).toDouble();
      final bLng = (poly[i + 1][0] as num).toDouble();
      final bLat = (poly[i + 1][1] as num).toDouble();

      final dx = bLng - aLng;
      final dy = bLat - aLat;
      final t = (dx == 0 && dy == 0)
          ? 0.0
          : ((lng - aLng) * dx + (lat - aLat) * dy) / (dx * dx + dy * dy);
      final tc = t.clamp(0.0, 1.0);

      final cLng = aLng + tc * dx;
      final cLat = aLat + tc * dy;
      final d = (cLat - lat) * (cLat - lat) + (cLng - lng) * (cLng - lng);

      if (d < bestDist) {
        bestDist = d;
        bestLat = cLat;
        bestLng = cLng;
      }
    }
    return (bestLat, bestLng);
  }
}

// ── Lerp animation segment ──────────────────────────────────────────────────

class _LerpSegment {
  const _LerpSegment({
    required this.fromLat,
    required this.fromLng,
    required this.toLat,
    required this.toLng,
    required this.routeType,
    required this.startTime,
    required this.durationMs,
    required this.bearing,
  });

  final double fromLat; // animated position when this segment started
  final double fromLng;
  final double toLat;   // real GPS fix to reach
  final double toLng;
  final RouteType routeType;
  final DateTime startTime;
  final int durationMs; // 15 000 for DART, 60 000 for buses
  final double bearing; // degrees clockwise from north — used for iconRotate
}

// ── DART track geometry (fallback; upgraded from OSM when available) ────────
//
// Waypoints follow the coastal alignment: Malahide & Howth in the north down
// through the city and along Dublin Bay to Greystones. GeoJSON order: [lng, lat].
// Intermediate points added at significant curves to reduce snap error.

// ignore: prefer_final_fields — intentionally mutable; upgraded from OSM shapes when available
final List<Position> _dartPositions = [
  // ── Malahide branch (north terminus → Howth Junction) ──────────────────────
  Position(-6.1548, 53.4506), // Malahide
  Position(-6.1452, 53.4396),
  Position(-6.1386, 53.4187), // Portmarnock
  Position(-6.1430, 53.4072),
  Position(-6.1478, 53.4001), // Clongriffin
  Position(-6.1520, 53.3975),
  Position(-6.1565, 53.3959), // Bayside
  Position(-6.1602, 53.3941),
  Position(-6.1624, 53.3929), // Sutton
  Position(-6.1578, 53.3902),
  Position(-6.1559, 53.3884), // Howth Junction & Donaghmede

  // ── Howth branch (spur east from HJ) ───────────────────────────────────────
  // Not part of the main coastal alignment; DART trains on this spur will still
  // snap to it via the nearest-segment search.
  Position(-6.1383, 53.3891),
  Position(-6.1205, 53.3878),
  Position(-6.0920, 53.3869),
  Position(-6.0692, 53.3868), // Howth

  // ── Main south trunk from HJ to Connolly ──────────────────────────────────
  Position(-6.1559, 53.3884), // back at Howth Junction
  Position(-6.1673, 53.3840),
  Position(-6.1836, 53.3792), // Raheny
  Position(-6.1945, 53.3757),
  Position(-6.2012, 53.3731), // Harmonstown
  Position(-6.2085, 53.3712),
  Position(-6.2128, 53.3693), // Killester
  Position(-6.2195, 53.3661),
  Position(-6.2242, 53.3630), // Clontarf Road
  Position(-6.2349, 53.3578),
  Position(-6.2484, 53.3523), // Dublin Connolly

  // ── City centre ───────────────────────────────────────────────────────────
  Position(-6.2546, 53.3477), // Tara Street
  Position(-6.2525, 53.3432), // Dublin Pearse

  // ── South coastal swing ───────────────────────────────────────────────────
  Position(-6.2456, 53.3412),
  Position(-6.2399, 53.3395), // Grand Canal Dock
  Position(-6.2330, 53.3362),
  Position(-6.2274, 53.3330), // Lansdowne Road
  Position(-6.2218, 53.3292),
  Position(-6.2178, 53.3257), // Sandymount
  Position(-6.2163, 53.3226),
  Position(-6.2152, 53.3195), // Sydney Parade
  Position(-6.2155, 53.3155),
  Position(-6.2157, 53.3118), // Booterstown
  Position(-6.2092, 53.3080),
  Position(-6.1980, 53.3052),
  Position(-6.1784, 53.3018), // Blackrock
  Position(-6.1680, 53.2975),
  Position(-6.1595, 53.2924), // Seapoint
  Position(-6.1496, 53.2851), // Salthill & Monkstown
  Position(-6.1410, 53.2820),
  Position(-6.1336, 53.2793), // Dún Laoghaire
  Position(-6.1250, 53.2795),
  Position(-6.1159, 53.2807), // Sandycove & Glasthule
  Position(-6.1070, 53.2780),
  Position(-6.1038, 53.2762), // Glenageary
  Position(-6.1018, 53.2740),
  Position(-6.1014, 53.2719), // Dalkey
  Position(-6.1030, 53.2660),
  Position(-6.1064, 53.2597), // Killiney
  Position(-6.1088, 53.2490),
  Position(-6.1115, 53.2388), // Shankill
  Position(-6.1118, 53.2210),
  Position(-6.1122, 53.2030), // Bray
  Position(-6.0950, 53.1790),
  Position(-6.0760, 53.1600),
  Position(-6.0633, 53.1435), // Greystones
];

// ── Click listener ──────────────────────────────────────────────────────────

class _PointClickListener extends OnPointAnnotationClickListener {
  final void Function(PointAnnotation) onTap;
  _PointClickListener(this.onTap);

  @override
  void onPointAnnotationClick(PointAnnotation annotation) => onTap(annotation);
}

// ── Helper widgets ──────────────────────────────────────────────────────────

class _MapFab extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _MapFab(
      {required this.icon, required this.tooltip, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton.small(
      heroTag: tooltip,
      tooltip: tooltip,
      backgroundColor: const Color(0xFF1C2128),
      foregroundColor: Colors.white,
      onPressed: onPressed,
      child: Icon(icon, size: 20),
    );
  }
}

class _VehicleCountBadge extends StatelessWidget {
  final AsyncValue<List<VehiclePosition>> vehiclesAsync;
  final Set<RouteType> filters;

  const _VehicleCountBadge(
      {required this.vehiclesAsync, required this.filters});

  @override
  Widget build(BuildContext context) {
    return vehiclesAsync.when(
      data: (vehicles) {
        final count =
            vehicles.where((v) => filters.contains(v.routeType)).length;
        return _Chip(
          label: '$count vehicles live',
          icon: Icons.circle,
          iconColor: const Color(0xFF4CAF50),
        );
      },
      loading: () => const _Chip(label: 'Updating…', icon: Icons.sync),
      error: (_, _) => const _Chip(
        label: 'Offline',
        icon: Icons.wifi_off,
        iconColor: Colors.orange,
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color? iconColor;

  const _Chip({required this.label, required this.icon, this.iconColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xCC1C2128),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: iconColor ?? Colors.white54),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }
}
