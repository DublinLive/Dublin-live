import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:http/http.dart' as http;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../../core/constants/app_constants.dart';
import '../../../models/bus_stop.dart';
import '../../../models/route_type.dart';
import '../../../models/vehicle_position.dart';
import '../../../providers/map_route_filter_provider.dart';
import '../../../providers/notification_prefs_provider.dart';
import '../../../providers/vehicles_provider.dart';
import '../../../services/notification_service.dart';
import '../../../services/stops_service.dart';
import '../widgets/filter_bar.dart';
import '../widgets/stop_bottom_sheet.dart';
import '../widgets/vehicle_bottom_sheet.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  MapboxMap? _mapboxMap;
  PointAnnotationManager? _annotationManager;   // vehicles
  PointAnnotationManager? _avatarAnnotationManager; // user avatar (on top)
  CircleAnnotationManager? _stopAnnotationManager;

  Set<RouteType> _activeFilters =
      RouteType.values.toSet()..remove(RouteType.unknown);
  List<VehiclePosition>? _pendingVehicles;
  Brightness? _lastBrightness;

  final Map<String, VehiclePosition> _annotationToVehicle = {};
  final Map<String, PointAnnotation> _vehicleAnnotations = {};
  final Map<String, _LerpSegment> _snapshots = {};
  final Map<String, (double, double)> _currentAnimPos = {};
  final Map<String, BusStop> _annotationToStop = {};

  // ignore: prefer_final_fields
  List<Position> _dartTrack = _dartPositions;

  Timer? _animTimer;
  Timer? _cameraDebounce;

  bool _updating = false;
  bool _fetchingStops = false;

  final Map<String, bool> _imageCache = {};

  // User avatar
  PointAnnotation? _userAvatar;
  StreamSubscription<geo.Position>? _locationSub;
  geo.Position? _lastUserPos;

  // Proximity notification dedup: key = "routeLabel_stopId", value = last fired time
  final Map<String, DateTime> _proximityNotified = {};

  // Neighbourhood chip shown at top of map
  String _currentArea = '';

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<List<VehiclePosition>>>(
      vehiclesProvider,
      (_, next) => next.whenData(_updateMarkers),
    );

    // Re-filter markers when route watch changes
    ref.listen<String?>(mapRouteFilterProvider, (_, __) {
      final vehicles = ref.read(vehiclesProvider).valueOrNull;
      if (vehicles != null) _updateMarkers(vehicles);
    });


    final vehiclesAsync = ref.watch(vehiclesProvider);

    final brightness = Theme.of(context).brightness;
    if (_lastBrightness != null && _lastBrightness != brightness) {
      _mapboxMap?.loadStyleURI(MapboxStyles.STANDARD).then((_) async {
        final preset = brightness == Brightness.dark ? 'night' : 'day';
        await _mapboxMap?.style.setStyleImportConfigProperty(
            'basemap', 'lightPreset', preset);
        await _mapboxMap?.style.setStyleImportConfigProperty(
            'basemap', 'showPointOfInterestLabels', false);

        _stopAnnotationManager = await _mapboxMap!.annotations
            .createCircleAnnotationManager();
        _stopAnnotationManager!.addOnCircleAnnotationClickListener(
          _CircleClickListener((ann) {
            final stop = _annotationToStop[ann.id];
            if (stop != null && mounted) _showStopSheet(stop);
          }),
        );
        _annotationToStop.clear();

        _annotationManager = await _mapboxMap!.annotations
            .createPointAnnotationManager();
        _vehicleAnnotations.clear();
        _annotationToVehicle.clear();
        _imageCache.clear();

        // Avatar manager goes on top of vehicles
        _avatarAnnotationManager = await _mapboxMap!.annotations
            .createPointAnnotationManager();
        _userAvatar = null;
        if (_lastUserPos != null) {
          await _placeAvatar(_lastUserPos!.latitude, _lastUserPos!.longitude);
        }

        final vehicles = ref.read(vehiclesProvider).valueOrNull;
        if (vehicles != null) _updateMarkers(vehicles);
      });
    }
    _lastBrightness = brightness;
    final watchedRouteId = ref.watch(mapRouteFilterProvider);
    final watchedLabel = watchedRouteId != null
        ? _routeDisplayLabel(watchedRouteId)
        : null;

    return Scaffold(
      body: Stack(
        children: [
          MapWidget(
            key: const ValueKey('dublinLiveMap'),
            onMapCreated: _onMapCreated,
            onMapIdleListener: _onMapIdle,
            // ignore: deprecated_member_use
            cameraOptions: CameraOptions(
              center: Point(
                coordinates:
                    Position(AppConstants.dublinLng, AppConstants.dublinLat),
              ),
              zoom: AppConstants.defaultZoom,
            ),
            styleUri: MapboxStyles.STANDARD,
          ),

          // ── Overlaid UI ───────────────────────────────────────────────────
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

                // "Watching Route X" banner
                if (watchedLabel != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1565C0),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.remove_red_eye_rounded,
                                  color: Colors.white, size: 14),
                              const SizedBox(width: 6),
                              Text(
                                'Tracking $watchedLabel',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 8),
                              GestureDetector(
                                onTap: () => ref
                                    .read(mapRouteFilterProvider.notifier)
                                    .state = null,
                                child: const Icon(Icons.close_rounded,
                                    color: Colors.white70, size: 14),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                // Neighbourhood chip — Snapchat-style area name
                if (_currentArea.isNotEmpty)
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: _AreaChip(name: _currentArea),
                  ),
              ],
            ),
          ),

          // FABs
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
                const SizedBox(height: 10),
                _MapFab(
                  icon: Icons.place_rounded,
                  tooltip: 'Nearby stops',
                  onPressed: _showNearbyStops,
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
    _cameraDebounce?.cancel();
    _locationSub?.cancel();
    super.dispose();
  }

  // ── Map lifecycle ───────────────────────────────────────────────────────────

  Future<void> _onMapCreated(MapboxMap controller) async {
    _mapboxMap = controller;

    // Apply dark/light preset on the Standard style
    final brightness = Theme.of(context).brightness;
    final preset = brightness == Brightness.dark ? 'night' : 'day';
    await controller.style.setStyleImportConfigProperty(
        'basemap', 'lightPreset', preset);

    // Hide Mapbox Standard POI icons (restaurants, venues, etc.)
    // so they don't appear as peach/orange blobs over our transport markers.
    await controller.style.setStyleImportConfigProperty(
        'basemap', 'showPointOfInterestLabels', false);

    // Hide the default Mapbox puck — we draw our own avatar annotation
    await controller.location.updateSettings(
      LocationComponentSettings(enabled: false),
    );

    _stopAnnotationManager =
        await controller.annotations.createCircleAnnotationManager();
    _stopAnnotationManager!.addOnCircleAnnotationClickListener(
      _CircleClickListener((ann) {
        final stop = _annotationToStop[ann.id];
        if (stop != null && mounted) _showStopSheet(stop);
      }),
    );

    _annotationManager =
        await controller.annotations.createPointAnnotationManager();

    // Avatar is on top of everything
    _avatarAnnotationManager =
        await controller.annotations.createPointAnnotationManager();

    _animTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _animTick());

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

    // Start tracking user position for the avatar
    _startAvatarTracking();

    if (_pendingVehicles != null) {
      await _updateMarkers(_pendingVehicles!);
      _pendingVehicles = null;
    }
  }

  // ── User avatar ─────────────────────────────────────────────────────────────

  Future<void> _startAvatarTracking() async {
    try {
      final permission = await geo.Geolocator.requestPermission();
      if (permission == geo.LocationPermission.denied ||
          permission == geo.LocationPermission.deniedForever) return;

      // Place avatar at initial position immediately
      try {
        final pos = await geo.Geolocator.getCurrentPosition(
          locationSettings: const geo.LocationSettings(
              accuracy: geo.LocationAccuracy.high),
        );
        _lastUserPos = pos;
        await _placeAvatar(pos.latitude, pos.longitude);
      } catch (_) {}

      // Keep updating as user moves
      _locationSub = geo.Geolocator.getPositionStream(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
          distanceFilter: 15,
        ),
      ).listen((pos) {
        _lastUserPos = pos;
        _placeAvatar(pos.latitude, pos.longitude);
        _checkProximityAlerts(pos.latitude, pos.longitude);
      });
    } catch (_) {}
  }

  Future<void> _placeAvatar(double lat, double lng) async {
    if (_avatarAnnotationManager == null || _mapboxMap == null) return;
    try {
      if (_userAvatar == null) {
        // Upload avatar image once
        final bytes = await _renderAvatarImage();
        try {
          await _mapboxMap!.style.addStyleImage(
            'user-avatar',
            3.0,
            MbxImage(data: bytes, width: 80, height: 94),
            false,
            [],
            [],
            null,
          );
        } catch (_) {} // already added — ignore

        _userAvatar = await _avatarAnnotationManager!.create(
          PointAnnotationOptions(
            geometry: Point(coordinates: Position(lng, lat)),
            iconImage: 'user-avatar',
            iconSize: 1.0,
            iconAnchor: IconAnchor.BOTTOM,
          ),
        );
      } else {
        _userAvatar!.geometry = Point(coordinates: Position(lng, lat));
        await _avatarAnnotationManager!.update(_userAvatar!);
      }
    } catch (_) {}
  }

  /// Renders an 80×94 Snapchat-style avatar bubble:
  /// blue circle with person icon + white ring + downward tail.
  static Future<Uint8List> _renderAvatarImage() async {
    const w = 80.0;
    const h = 94.0;
    const cx = w / 2;
    const cy = 38.0;       // centre of the circle
    const radius = 32.0;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, w, h));

    // Drop shadow
    canvas.drawCircle(
      const Offset(cx, cy + 4),
      radius + 6,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );

    // White ring (border)
    canvas.drawCircle(
      const Offset(cx, cy),
      radius + 4,
      Paint()..color = Colors.white,
    );

    // Blue fill + person silhouette — clipped to circle
    canvas.save();
    canvas.clipPath(
      Path()..addOval(Rect.fromCircle(
          center: const Offset(cx, cy), radius: radius)),
    );
    canvas.drawPaint(Paint()..color = const Color(0xFF4A90D9));
    // Head
    canvas.drawCircle(const Offset(cx, cy - 9), 11, Paint()..color = Colors.white);
    // Shoulders / body (ellipse peeking from bottom of circle)
    canvas.drawOval(
      Rect.fromCenter(
          center: const Offset(cx, cy + 21), width: 34, height: 26),
      Paint()..color = Colors.white,
    );
    canvas.restore();

    // White tail (downward triangle)
    canvas.drawPath(
      Path()
        ..moveTo(cx - 10, cy + radius - 1)
        ..lineTo(cx + 10, cy + radius - 1)
        ..lineTo(cx, h - 2)
        ..close(),
      Paint()..color = Colors.white,
    );

    // Blue inner tail
    canvas.drawPath(
      Path()
        ..moveTo(cx - 5, cy + radius + 3)
        ..lineTo(cx + 5, cy + radius + 3)
        ..lineTo(cx, h - 8)
        ..close(),
      Paint()..color = const Color(0xFF4A90D9),
    );

    final picture = recorder.endRecording();
    final img = await picture.toImage(w.toInt(), h.toInt());
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    return bd!.buffer.asUint8List();
  }

  // ── Neighbourhood name ──────────────────────────────────────────────────────

  Future<void> _fetchAreaName(double lat, double lng) async {
    try {
      final token = dotenv.env['MAPBOX_ACCESS_TOKEN'] ?? '';
      if (token.isEmpty) return;
      final uri = Uri.parse(
        'https://api.mapbox.com/geocoding/v5/mapbox.places/'
        '$lng,$lat.json?types=neighborhood,locality,place,district'
        '&language=en&limit=1&access_token=$token',
      );
      final response =
          await http.get(uri).timeout(const Duration(seconds: 5));
      if (response.statusCode != 200 || !mounted) return;
      final json = jsonDecode(response.body) as Map<String, dynamic>;
      final features = (json['features'] as List?) ?? [];
      if (features.isEmpty) return;
      final name =
          (features.first as Map<String, dynamic>)['text'] as String? ?? '';
      if (name.isNotEmpty) setState(() => _currentArea = name);
    } catch (_) {}
  }

  // ── Stop markers ────────────────────────────────────────────────────────────

  void _onMapIdle(MapIdleEventData _) {
    _cameraDebounce?.cancel();
    _cameraDebounce =
        Timer(const Duration(milliseconds: 700), () async {
      final camera = await _mapboxMap?.getCameraState();
      if (camera == null || !mounted) return;
      final lat = (camera.center.coordinates[1] as num).toDouble();
      final lng = (camera.center.coordinates[0] as num).toDouble();

      // Neighbourhood name — update on every idle
      _fetchAreaName(lat, lng);

      // Bus stop markers — only visible at street level
      if (camera.zoom < 13.5) {
        _clearStopMarkers();
      } else {
        await _fetchAndRenderStops(lat, lng);
      }
    });
  }

  Future<void> _fetchAndRenderStops(double lat, double lng) async {
    if (_stopAnnotationManager == null || _fetchingStops) return;
    _fetchingStops = true;
    try {
      final stops = await StopsService.instance.fetchNearby(lat, lng);
      if (!mounted || _stopAnnotationManager == null) return;

      _annotationToStop.clear();
      await _stopAnnotationManager!.deleteAll();
      if (stops.isEmpty) return;

      final created = await _stopAnnotationManager!.createMulti(
        stops
            .map((s) => CircleAnnotationOptions(
                  geometry: Point(coordinates: Position(s.lng, s.lat)),
                  circleRadius: 5.5,
                  circleColor: Colors.white.toARGB32(),
                  circleStrokeWidth: 2.5,
                  circleStrokeColor: const Color(0xFF4A90D9).toARGB32(),
                  circleOpacity: 0.92,
                ))
            .toList(),
      );

      for (var i = 0; i < created.length; i++) {
        final ann = created[i];
        if (ann == null) continue;
        _annotationToStop[ann.id] = stops[i];
      }
    } finally {
      _fetchingStops = false;
    }
  }

  void _clearStopMarkers() {
    _annotationToStop.clear();
    _stopAnnotationManager?.deleteAll();
  }

  void _showStopSheet(BusStop stop) {
    if (!mounted) return;
    final vehicles = ref.read(vehiclesProvider).valueOrNull ?? [];
    final nearby = _vehiclesNearStop(stop, vehicles);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => StopBottomSheet(stop: stop, nearbyVehicles: nearby),
    );
  }

  // ── Route display label (e.g. "1 E1 a 0" → "E1") ──────────────────────────

  static String _routeDisplayLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    return parts.length >= 2 ? parts[1] : parts[0];
  }

  // ── Proximity notification ──────────────────────────────────────────────────
  // Fires when user is within 20 m of a stop AND a notification-enabled
  // vehicle is within 300 m of that same stop (bus is almost here).

  void _checkProximityAlerts(double userLat, double userLng) {
    final enabledLabels = ref.read(notificationPrefsProvider);
    if (enabledLabels.isEmpty) return;
    if (_annotationToStop.isEmpty) return;

    final now = DateTime.now();

    for (final stop in _annotationToStop.values) {
      final dUserToStop =
          _stopDistM(userLat, userLng, stop.lat, stop.lng);
      if (dUserToStop > 20) continue; // user not at this stop

      for (final vehicle in _annotationToVehicle.values) {
        final label = _routeDisplayLabel(vehicle.routeId);
        if (!enabledLabels.contains(label)) continue;

        final animPos = _currentAnimPos[vehicle.vehicleId];
        if (animPos == null) continue;

        final dVehicleToStop =
            _stopDistM(animPos.$1, animPos.$2, stop.lat, stop.lng);
        if (dVehicleToStop > 300) continue; // bus too far away

        final key = '${label}_${stop.id}';
        final lastFired = _proximityNotified[key];
        if (lastFired != null &&
            now.difference(lastFired).inMinutes < 10) {
          continue;
        }

        _proximityNotified[key] = now;
        NotificationService.instance.showArrivalAlert(
          routeLabel: label,
          stopName: stop.name,
        );
      }
    }
  }

  void _showNearbyStops() {
    final pos = _lastUserPos;
    if (pos == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enable location to see nearby stops')),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _NearbyStopsSheet(
        userLat: pos.latitude,
        userLng: pos.longitude,
        onStopTap: (stop) {
          _mapboxMap?.flyTo(
            CameraOptions(
              center: Point(coordinates: Position(stop.lng, stop.lat)),
              zoom: 16.0,
            ),
            MapAnimationOptions(duration: 800),
          );
          _showStopSheet(stop);
        },
      ),
    );
  }

  List<VehiclePosition> _vehiclesNearStop(
      BusStop stop, List<VehiclePosition> vehicles) {
    const maxDistM = 600.0;
    final pairs = vehicles
        .where((v) => _activeFilters.contains(v.routeType))
        .map((v) {
          final d = _stopDistM(stop.lat, stop.lng, v.latitude, v.longitude);
          return (v, d);
        })
        .where((p) => p.$2 <= maxDistM)
        .toList()
      ..sort((a, b) => a.$2.compareTo(b.$2));
    return pairs.take(4).map((p) => p.$1).toList();
  }

  static double _stopDistM(
      double lat1, double lng1, double lat2, double lng2) {
    final dLat = (lat2 - lat1) * 111320;
    final dLng = (lng2 - lng1) * 78846;
    return math.sqrt(dLat * dLat + dLng * dLng);
  }

  // ── Vehicle markers ─────────────────────────────────────────────────────────

  Future<void> _updateMarkers(List<VehiclePosition> vehicles) async {
    if (_annotationManager == null) {
      _pendingVehicles = vehicles;
      return;
    }
    if (_updating) {
      // A filter change or new data arrived while a refresh was running.
      // Store it so the finally block re-applies it with the latest filters.
      _pendingVehicles = vehicles;
      return;
    }
    _pendingVehicles = null; // we're processing now — clear stale queue
    _updating = true;

    try {
      final watchedId = ref.read(mapRouteFilterProvider);
      final filtered = vehicles
          .where((v) => _activeFilters.contains(v.routeType))
          .where((v) => watchedId == null || v.routeId == watchedId)
          .toList();

      _annotationToVehicle.clear();
      _vehicleAnnotations.clear();
      final activeIds = filtered.map((v) => v.vehicleId).toSet();
      _snapshots.removeWhere((id, _) => !activeIds.contains(id));

      await _annotationManager!.deleteAll();
      if (filtered.isEmpty) return;

      final uniqueKeys = filtered.map((v) => '${v.routeId}_${v.routeType.name}').toSet();
      await Future.wait(
        uniqueKeys.map((k) {
          final v = filtered.firstWhere(
              (v) => '${v.routeId}_${v.routeType.name}' == k);
          return _ensureImage(v);
        }),
      );

      final created = await _annotationManager!.createMulti(
        filtered.map((v) {
          final prev = _currentAnimPos[v.vehicleId];
          final startLat = prev?.$1 ?? v.latitude;
          final startLng = prev?.$2 ?? v.longitude;
          final isMoving = (v.speedMps ?? 0) > 0.5;
          final isBus = v.routeType != RouteType.dart &&
              v.routeType != RouteType.rail &&
              v.routeType != RouteType.luasRed &&
              v.routeType != RouteType.luasGreen;
          final rawBearing = isBus
              ? 0.0
              : (v.bearing ??
                  _computeBearing(
                      startLat, startLng, v.latitude, v.longitude));
          // Side-view icon nose points RIGHT (east). Subtract 90° so the nose
          // faces the actual direction of travel on the map.
          final initBearing =
              isBus ? 0.0 : (rawBearing - 90 + 360) % 360;
          return PointAnnotationOptions(
            geometry: Point(coordinates: Position(startLng, startLat)),
            iconImage: '${v.routeId}_${v.routeType.name}',
            iconSize: isBus
                ? (isMoving ? 1.5 : 1.2)
                : (isMoving ? 1.0 : 0.75),
            iconOpacity: isMoving ? 1.0 : 0.6,
            iconRotate: initBearing,
            iconAnchor: isBus ? IconAnchor.BOTTOM : IconAnchor.CENTER,
          );
        }).toList(),
      );

      for (var i = 0; i < created.length; i++) {
        final annotation = created[i];
        if (annotation == null) continue;
        final vehicle = filtered[i];

        _annotationToVehicle[annotation.id] = vehicle;
        _vehicleAnnotations[vehicle.vehicleId] = annotation;

        final prev = _currentAnimPos[vehicle.vehicleId];
        final fromLat2 = prev?.$1 ?? vehicle.latitude;
        final fromLng2 = prev?.$2 ?? vehicle.longitude;
        final dLat = vehicle.latitude - fromLat2;
        final dLng = vehicle.longitude - fromLng2;
        final movedSq = dLat * dLat + dLng * dLng;
        final existingSeg = _snapshots[vehicle.vehicleId];

        if (vehicle.routeType != RouteType.dart &&
            vehicle.routeType != RouteType.rail) {
          _currentAnimPos[vehicle.vehicleId] =
              (vehicle.latitude, vehicle.longitude);
          continue;
        }
        if (movedSq < 0.000000018 && existingSeg != null) continue;

        final computedBearing = vehicle.bearing ??
            _computeBearing(
                fromLat2, fromLng2, vehicle.latitude, vehicle.longitude);
        _snapshots[vehicle.vehicleId] = _LerpSegment(
          fromLat: fromLat2,
          fromLng: fromLng2,
          toLat: vehicle.latitude,
          toLng: vehicle.longitude,
          routeType: vehicle.routeType,
          startTime: DateTime.now(),
          durationMs: 15000,
          bearing: computedBearing,
        );
      }
    } finally {
      _updating = false;
      // Re-run if a filter change (or new poll) arrived while we were busy.
      final pending = _pendingVehicles;
      if (pending != null) {
        _pendingVehicles = null;
        unawaited(_updateMarkers(pending));
      }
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
      if (rawT >= 1.0) continue;

      final t = rawT.clamp(0.0, 1.0);
      final ease = t * t * (3.0 - 2.0 * t);

      double lat = seg.fromLat + (seg.toLat - seg.fromLat) * ease;
      double lng = seg.fromLng + (seg.toLng - seg.fromLng) * ease;

      if (seg.routeType == RouteType.dart) {
        (lat, lng) = _snapToPolyline(lat, lng, _dartTrack);
      }

      _currentAnimPos[entry.key] = (lat, lng);
      annotation.geometry = Point(coordinates: Position(lng, lat));
      annotation.iconRotate = (seg.bearing - 90 + 360) % 360;
      updates.add(_annotationManager!.update(annotation).catchError((_) {}));
    }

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
        MbxImage(data: bytes, width: 88, height: 88),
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

  static Future<Uint8List> _renderBadge(String routeId, RouteType type) async {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    final isTrain = type == RouteType.dart ||
        type == RouteType.rail ||
        type == RouteType.luasRed ||
        type == RouteType.luasGreen;
    // Train labels are destination names — cap at 4 chars to fit narrow body
    final maxLen = isTrain ? 4 : 6;
    final label = raw.length > maxLen ? raw.substring(0, maxLen) : raw;
    final fontSize =
        label.length <= 2 ? 22.0 : label.length <= 4 ? 18.0 : 14.0;

    const w = 88.0;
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

  // ── Bus badge ───────────────────────────────────────────────────────────────
  // Map-pin teardrop shape. Anchor is BOTTOM so the tip points to the vehicle.
  // Pins do not rotate — direction is not shown (route number is the key info).

  static void _paintBusBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    final cx = w / 2;

    // Pin geometry
    const circleR  = 26.0;   // radius of the round head
    const circleCY = 30.0;   // Y centre of the head
    const tipY     = 82.0;   // bottom tip (canvas anchor point)
    const tailHW   = 12.0;   // half-width of tail where it leaves the circle

    // ── Tail triangle (drawn first so circle overlaps the seam) ─────────────
    final tailPath = Path()
      ..moveTo(cx, tipY)
      ..lineTo(cx - tailHW, circleCY + circleR - 5)
      ..lineTo(cx + tailHW, circleCY + circleR - 5)
      ..close();

    // Shadow (tail + circle combined)
    final shadowPath = Path()
      ..addOval(Rect.fromCircle(
          center: Offset(cx + 3, circleCY + 4), radius: circleR))
      ..moveTo(cx + 3, tipY + 4)
      ..lineTo(cx + 3 - tailHW, circleCY + circleR - 1)
      ..lineTo(cx + 3 + tailHW, circleCY + circleR - 1)
      ..close();
    canvas.drawPath(
      shadowPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.32)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );

    // Tail fill
    canvas.drawPath(tailPath, Paint()..color = c);

    // ── Circle head ──────────────────────────────────────────────────────────
    // Dark border ring
    canvas.drawCircle(Offset(cx, circleCY), circleR + 2,
        Paint()..color = dark);
    // Main colour fill
    canvas.drawCircle(Offset(cx, circleCY), circleR,
        Paint()..color = c);

    // Subtle top-left highlight for depth
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, circleCY), radius: circleR - 5),
      -math.pi * 1.15,
      math.pi * 0.55,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.28)
        ..strokeWidth = 4
        ..style = PaintingStyle.stroke,
    );

    // ── Inner white circle ───────────────────────────────────────────────────
    canvas.drawCircle(Offset(cx, circleCY), circleR - 7,
        Paint()..color = Colors.white);

    // ── Route number ─────────────────────────────────────────────────────────
    final innerR = circleR - 7;
    final routeFontSize = label.length <= 2
        ? 17.0
        : label.length <= 3
            ? 14.0
            : 11.0;
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: dark,
          fontSize: routeFontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
          letterSpacing: label.length <= 2 ? 0.8 : 0.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: innerR * 2 - 4);
    tp.paint(canvas,
        Offset(cx - tp.width / 2, circleCY - tp.height / 2));
  }

  // ── Train badge ─────────────────────────────────────────────────────────────

  // ── Train / Tram badge ───────────────────────────────────────────────────────
  // Side-view icon, nose pointing RIGHT in the canvas.
  // In _updateMarkers the bearing is offset by −90° so the nose always faces
  // the direction of travel on the map.

  static void _paintTrainBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    final light = Color.lerp(c, Colors.white, 0.42)!;
    _paintSideViewVehicle(
      canvas, w, h, c, light, dark, label,
      wheelCount: 4,
      hasPantograph: true,
    );
  }

  static void _paintTramBadge(Canvas canvas, double w, double h,
      Color c, Color dark, String label, double fontSize) {
    final light = Color.lerp(c, Colors.white, 0.42)!;
    _paintSideViewVehicle(
      canvas, w, h, c, light, dark, label,
      wheelCount: 3,
      hasPantograph: true,
    );
  }

  // Shared side-view vehicle renderer.
  // Layout (88×88 canvas, nose points RIGHT = east):
  //   pantograph arms   y ≈ 6–20
  //   body              y = 22–60,  x = 4–84
  //   undercarriage     y = 60–76
  static void _paintSideViewVehicle(
    Canvas canvas,
    double w,
    double h,
    Color body,      // main body colour
    Color light,     // lighter shade for passenger band
    Color dark,      // darker shade for cab + wheels
    String label, {
    required int wheelCount,
    required bool hasPantograph,
  }) {
    // ── Pantograph ────────────────────────────────────────────────────────────
    if (hasPantograph) {
      final pp = Paint()
        ..color = light
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      // Two V-shaped arms meeting at contact wire
      canvas.drawLine(const Offset(48, 22), const Offset(54, 8), pp);
      canvas.drawLine(const Offset(62, 22), const Offset(54, 8), pp);
      // Contact wire (horizontal bar at top)
      canvas.drawLine(const Offset(44, 8), const Offset(64, 8), pp);
    }

    // ── Body path: streamlined right nose, flat left rear ─────────────────────
    final bodyPath = Path()
      ..moveTo(6, 22)
      ..lineTo(64, 22)
      ..quadraticBezierTo(84, 22, 84, 41)   // nose top curve
      ..quadraticBezierTo(84, 60, 64, 60)   // nose bottom curve
      ..lineTo(6, 60)
      ..lineTo(4, 56)
      ..lineTo(4, 26)
      ..close();

    // Shadow
    canvas.drawPath(
      bodyPath.shift(const Offset(3, 4)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.3)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );

    // Body fill (lighter passenger band colour)
    canvas.drawPath(bodyPath, Paint()..color = light);

    // ── Dark roof + floor strips ───────────────────────────────────────────────
    canvas.drawRect(
      const Rect.fromLTRB(4, 22, 84, 31),
      Paint()..color = body,
    );
    canvas.drawRect(
      const Rect.fromLTRB(4, 52, 84, 60),
      Paint()..color = body,
    );

    // ── Cab (dark front section, right side) ──────────────────────────────────
    final cabPath = Path()
      ..moveTo(64, 22)
      ..quadraticBezierTo(84, 22, 84, 41)
      ..quadraticBezierTo(84, 60, 64, 60)
      ..lineTo(64, 22);
    canvas.drawPath(cabPath, Paint()..color = dark);

    // Front window (inside nose)
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(66, 28, 81, 54),
        const Radius.circular(4),
      ),
      Paint()..color = const Color(0xFFBEE3F8).withValues(alpha: 0.88),
    );
    // Glass glare
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(67, 29, 73, 37),
        const Radius.circular(2),
      ),
      Paint()..color = Colors.white.withValues(alpha: 0.5),
    );

    // ── Passenger windows (evenly spaced along body) ──────────────────────────
    const winH = 16.0;
    const winW = 11.0;
    const winY = 33.0;
    for (int i = 0; i < 4; i++) {
      final x = 8.0 + i * 14.0;
      if (x + winW > 63) break;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(x, winY, x + winW, winY + winH),
          const Radius.circular(3),
        ),
        Paint()..color = dark.withValues(alpha: 0.75),
      );
    }

    // ── Destination label (in light passenger band) ───────────────────────────
    final lFontSize = label.length <= 2 ? 11.0 : 9.0;
    final tp = TextPainter(
      text: TextSpan(
        text: label,
        style: TextStyle(
          color: dark,
          fontSize: lFontSize,
          fontWeight: FontWeight.w900,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 50);
    tp.paint(canvas, Offset(34 - tp.width / 2, 41 - tp.height / 2));

    // ── Undercarriage bar ─────────────────────────────────────────────────────
    canvas.drawRect(
      const Rect.fromLTRB(4, 60, 84, 65),
      Paint()..color = dark,
    );

    // ── Wheels (semicircles below undercarriage) ──────────────────────────────
    final spacing = 74.0 / wheelCount;
    for (int i = 0; i < wheelCount; i++) {
      final cx_ = 8.0 + i * spacing + spacing / 2;
      canvas.drawArc(
        Rect.fromCenter(center: Offset(cx_, 66), width: 18, height: 18),
        0,
        math.pi,
        true,
        Paint()..color = dark,
      );
      // Axle highlight
      canvas.drawCircle(
        Offset(cx_, 66),
        3.5,
        Paint()..color = Colors.white.withValues(alpha: 0.25),
      );
    }

    // ── Rear light (left edge) ────────────────────────────────────────────────
    canvas.drawRect(
      const Rect.fromLTRB(4, 28, 7, 38),
      Paint()..color = const Color(0xFFFF3333),
    );
    canvas.drawRect(
      const Rect.fromLTRB(4, 44, 7, 54),
      Paint()..color = const Color(0xFFFF3333),
    );
  }

  // ── My location ─────────────────────────────────────────────────────────────

  Future<void> _goToMyLocation() async {
    if (_mapboxMap == null) return;
    try {
      final permission = await geo.Geolocator.requestPermission();
      if (permission == geo.LocationPermission.denied ||
          permission == geo.LocationPermission.deniedForever) return;

      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high),
      );
      await _mapboxMap!.flyTo(
        CameraOptions(
          center: Point(coordinates: Position(pos.longitude, pos.latitude)),
          zoom: 15.0,
        ),
        MapAnimationOptions(duration: 1200),
      );
    } catch (_) {}
  }

  // ── Bearing ─────────────────────────────────────────────────────────────────

  static double _computeBearing(
      double fromLat, double fromLng, double toLat, double toLng) {
    final dLat = toLat - fromLat;
    final dLng = (toLng - fromLng) * math.cos(fromLat * math.pi / 180.0);
    if (dLat == 0 && dLng == 0) return 0.0;
    final angle = math.atan2(dLng, dLat) * (180.0 / math.pi);
    return (angle + 360.0) % 360.0;
  }

  // ── Track snap ──────────────────────────────────────────────────────────────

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

// ── Data classes ────────────────────────────────────────────────────────────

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
  final double fromLat, fromLng, toLat, toLng;
  final RouteType routeType;
  final DateTime startTime;
  final int durationMs;
  final double bearing;
}

// ── DART track geometry ─────────────────────────────────────────────────────

// ignore: prefer_final_fields
// ALL station coordinates from OpenStreetMap node data (queried May 2026).
// GeoJSON order: [longitude, latitude].
// Intermediate waypoints added at each curve so snap-to-polyline stays on rail.
final List<Position> _dartPositions = [
  // ── Malahide branch (north terminus → Howth Junction) ─────────────────────
  Position(-6.1566, 53.4507), // Malahide
  Position(-6.1553, 53.4340),
  Position(-6.1513, 53.4177), // Portmarnock
  Position(-6.1510, 53.4100),
  Position(-6.1489, 53.4027), // Clongriffin
  Position(-6.1505, 53.3972),
  Position(-6.1525, 53.3955),
  Position(-6.1558, 53.3913), // Howth Junction & Donaghmede

  // ── Howth spur (Howth Junction → Howth, going east) ───────────────────────
  // Bayside and Sutton are on this spur, NOT on the Malahide branch.
  Position(-6.1468, 53.3918),
  Position(-6.1368, 53.3915), // Bayside
  Position(-6.1250, 53.3920),
  Position(-6.1161, 53.3920), // Sutton
  Position(-6.1045, 53.3908),
  Position(-6.0890, 53.3895),
  Position(-6.0744, 53.3891), // Howth

  // ── Main south trunk (Howth Junction → Dublin city) ───────────────────────
  Position(-6.1558, 53.3913), // Howth Junction (re-entered on south trunk)
  Position(-6.1630, 53.3878),
  Position(-6.1693, 53.3845),
  Position(-6.1761, 53.3816), // Raheny
  Position(-6.1840, 53.3793),
  Position(-6.1924, 53.3784), // Harmonstown
  Position(-6.1990, 53.3762),
  Position(-6.2049, 53.3728), // Killester
  Position(-6.2110, 53.3699),
  Position(-6.2175, 53.3674),
  Position(-6.2269, 53.3631), // Clontarf Road
  Position(-6.2335, 53.3601),
  Position(-6.2390, 53.3572),
  Position(-6.2440, 53.3548),
  Position(-6.2471, 53.3527), // Dublin Connolly
  Position(-6.2509, 53.3497),
  Position(-6.2543, 53.3471), // Tara Street
  Position(-6.2525, 53.3443),
  Position(-6.2485, 53.3433), // Dublin Pearse

  // ── South coastal swing ───────────────────────────────────────────────────
  Position(-6.2453, 53.3415),
  Position(-6.2420, 53.3402),
  Position(-6.2382, 53.3398), // Grand Canal Dock
  Position(-6.2350, 53.3380),
  Position(-6.2310, 53.3360),
  Position(-6.2287, 53.3338), // Lansdowne Road
  Position(-6.2255, 53.3318),
  Position(-6.2210, 53.3279), // Sandymount
  Position(-6.2116, 53.3208), // Sydney Parade
  Position(-6.2060, 53.3175),
  Position(-6.2010, 53.3145),
  Position(-6.1952, 53.3100), // Booterstown
  Position(-6.1880, 53.3072),
  Position(-6.1820, 53.3056),
  Position(-6.1787, 53.3028), // Blackrock
  Position(-6.1735, 53.3015),
  Position(-6.1690, 53.3010),
  Position(-6.1652, 53.2992), // Seapoint
  Position(-6.1600, 53.2975),
  Position(-6.1524, 53.2954), // Salthill & Monkstown
  Position(-6.1470, 53.2952),
  Position(-6.1420, 53.2950),
  Position(-6.1347, 53.2950), // Dún Laoghaire (Mallin)
  Position(-6.1310, 53.2935),
  Position(-6.1272, 53.2880), // Sandycove & Glasthule
  Position(-6.1240, 53.2845),
  Position(-6.1231, 53.2812), // Glenageary
  Position(-6.1145, 53.2780),
  Position(-6.1034, 53.2757), // Dalkey
  Position(-6.1020, 53.2710),
  Position(-6.1040, 53.2650),
  Position(-6.1080, 53.2590),
  Position(-6.1130, 53.2554), // Killiney
  Position(-6.1145, 53.2500),
  Position(-6.1160, 53.2440),
  Position(-6.1170, 53.2367), // Shankill
  Position(-6.1168, 53.2280),
  Position(-6.1165, 53.2200),
  Position(-6.1130, 53.2130),
  Position(-6.1006, 53.2044), // Bray Daly
  // ── Bray → Greystones (coastal cliff section) ─────────────────────────────
  Position(-6.0990, 53.1990),
  Position(-6.0975, 53.1930),
  Position(-6.0940, 53.1870),
  Position(-6.0890, 53.1800),
  Position(-6.0820, 53.1720),
  Position(-6.0740, 53.1640),
  Position(-6.0680, 53.1570),
  Position(-6.0640, 53.1500),
  Position(-6.0610, 53.1440), // Greystones
];

// ── Annotation click listeners ──────────────────────────────────────────────

class _PointClickListener extends OnPointAnnotationClickListener {
  final void Function(PointAnnotation) onTap;
  _PointClickListener(this.onTap);
  @override
  void onPointAnnotationClick(PointAnnotation annotation) => onTap(annotation);
}

class _CircleClickListener extends OnCircleAnnotationClickListener {
  final void Function(CircleAnnotation) onTap;
  _CircleClickListener(this.onTap);
  @override
  void onCircleAnnotationClick(CircleAnnotation annotation) => onTap(annotation);
}

// ── Widgets ─────────────────────────────────────────────────────────────────

/// Draggable sheet showing nearby bus stops sorted by walking distance.
class _NearbyStopsSheet extends StatefulWidget {
  final double userLat, userLng;
  final void Function(BusStop) onStopTap;

  const _NearbyStopsSheet({
    required this.userLat,
    required this.userLng,
    required this.onStopTap,
  });

  @override
  State<_NearbyStopsSheet> createState() => _NearbyStopsSheetState();
}

class _NearbyStopsSheetState extends State<_NearbyStopsSheet> {
  List<(BusStop, double)>? _stops;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final stops =
        await StopsService.instance.fetchNearby(widget.userLat, widget.userLng);
    if (!mounted) return;
    final withDist = stops.map((s) {
      final dLat = (s.lat - widget.userLat) * 111320;
      final dLng = (s.lng - widget.userLng) * 78846;
      final d = math.sqrt(dLat * dLat + dLng * dLng);
      return (s, d);
    }).toList()
      ..sort((a, b) => a.$2.compareTo(b.$2));
    setState(() => _stops = withDist);
  }

  @override
  Widget build(BuildContext context) {
    final stops = _stops;
    return DraggableScrollableSheet(
      initialChildSize: 0.55,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      builder: (_, controller) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFF1C2128),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            // Handle
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 8),
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF4A90D9).withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(Icons.place_rounded,
                        color: Color(0xFF4A90D9), size: 20),
                  ),
                  const SizedBox(width: 12),
                  const Text(
                    'Nearby Stops',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  if (stops != null)
                    Text(
                      '${stops.length} found',
                      style: const TextStyle(color: Colors.white38, fontSize: 12),
                    ),
                ],
              ),
            ),
            const Divider(color: Colors.white10, height: 1),
            // Content
            Expanded(
              child: stops == null
                  ? const Center(
                      child: CircularProgressIndicator(color: Color(0xFF4A90D9)),
                    )
                  : stops.isEmpty
                      ? const Center(
                          child: Text('No stops found nearby',
                              style: TextStyle(color: Colors.white54)),
                        )
                      : ListView.separated(
                          controller: controller,
                          itemCount: stops.length,
                          separatorBuilder: (_, __) => const Divider(
                              color: Colors.white10, height: 1, indent: 64),
                          itemBuilder: (_, i) {
                            final (stop, dist) = stops[i];
                            final distLabel = dist < 1000
                                ? '${dist.round()} m'
                                : '${(dist / 1000).toStringAsFixed(1)} km';
                            return ListTile(
                              onTap: () {
                                Navigator.pop(context);
                                widget.onStopTap(stop);
                              },
                              leading: Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: const Color(0xFF4A90D9)
                                      .withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.directions_bus_rounded,
                                    color: Color(0xFF4A90D9), size: 20),
                              ),
                              title: Text(
                                stop.name,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: stop.routes.isEmpty
                                  ? null
                                  : Text(
                                      stop.routes.take(5).join(' · '),
                                      style: const TextStyle(
                                          color: Colors.white38, fontSize: 12),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                              trailing: Text(
                                distLabel,
                                style: const TextStyle(
                                    color: Colors.white54, fontSize: 12),
                              ),
                            );
                          },
                        ),
            ),
            SizedBox(height: MediaQuery.of(context).padding.bottom + 8),
          ],
        ),
      ),
    );
  }
}

/// Snapchat-style floating neighbourhood chip shown below the filter bar.
class _AreaChip extends StatelessWidget {
  final String name;
  const _AreaChip({required this.name});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(color: Color(0x22000000), blurRadius: 12, offset: Offset(0, 3)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.location_on_rounded,
              size: 13, color: Color(0xFF4A90D9)),
          const SizedBox(width: 5),
          Text(
            name,
            style: const TextStyle(
              color: Color(0xFF1C2128),
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _MapFab extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool active;

  const _MapFab(
      {required this.icon,
      required this.tooltip,
      required this.onPressed,
      this.active = false});

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton.small(
      heroTag: tooltip,
      tooltip: tooltip,
      backgroundColor:
          active ? const Color(0xFF4A90D9) : const Color(0xFF1C2128),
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
            iconColor: const Color(0xFF4CAF50));
      },
      loading: () => const _Chip(label: 'Updating…', icon: Icons.sync),
      error: (_, _) => const _Chip(
          label: 'Offline',
          icon: Icons.wifi_off,
          iconColor: Colors.orange),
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
          Text(label,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}

