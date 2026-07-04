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
import '../../../providers/alerts_provider.dart';
import '../../../providers/map_route_filter_provider.dart';
import '../../../providers/notification_prefs_provider.dart';
import '../../../providers/saved_locations_provider.dart';
import '../../../providers/vehicles_provider.dart';
import '../../../services/notification_service.dart';
import '../../../services/stops_service.dart';
import '../../routes/screens/journey_result_screen.dart';
import '../widgets/filter_bar.dart';
import '../widgets/search_sheet.dart';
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
  final Map<String, double> _currentBearing = {};
  final Map<String, BusStop> _annotationToStop = {};

  // ignore: prefer_final_fields
  List<Position> _dartTrack = _dartPositions;
  // ignore: prefer_final_fields
  List<Position> _luasRedTrack = _luasRedPositions;
  // ignore: prefer_final_fields
  List<Position> _luasGreenTrack = _luasGreenPositions;

  Timer? _animTimer;
  Timer? _cameraDebounce;

  // Padded viewport bounds — vehicle markers outside this box skip the
  // per-tick glide update (still repositioned instantly on the next poll),
  // so animating a full city-wide fleet stays cheap regardless of zoom.
  double? _visSwLat, _visSwLng, _visNeLat, _visNeLng;

  bool _updating = false;
  bool _fetchingStops = false;
  bool _alertsDismissed = false;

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
        // Bus badges are dense enough to always overlap at city zoom — never
        // let Mapbox's label collision system hide a vehicle for it.
        unawaited(_annotationManager!.setIconAllowOverlap(true));
        unawaited(_annotationManager!.setTextAllowOverlap(true));
        unawaited(_annotationManager!.setIconIgnorePlacement(true));
        unawaited(_annotationManager!.setTextIgnorePlacement(true));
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

                // Disruption alerts banner
                if (!_alertsDismissed)
                  Consumer(
                    builder: (ctx, ref, _) {
                      final alerts = ref.watch(alertsProvider).valueOrNull;
                      if (alerts == null) return const SizedBox.shrink();
                      final delayed = alerts
                          .where((a) => a.maxDelaySeconds >= 120)
                          .toList();
                      if (delayed.isEmpty) return const SizedBox.shrink();
                      final worst = delayed.first;
                      return GestureDetector(
                        onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) => const _AlertsPageWrapper()),
                        ),
                        child: Container(
                          margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: const Color(0xFFB71C1C),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded,
                                  color: Colors.white, size: 15),
                              const SizedBox(width: 7),
                              Expanded(
                                child: Text(
                                  '${delayed.length} route${delayed.length > 1 ? 's' : ''} delayed · ${worst.displayLabel} +${worst.maxDelayLabel}',
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600),
                                ),
                              ),
                              GestureDetector(
                                onTap: () =>
                                    setState(() => _alertsDismissed = true),
                                child: const Icon(Icons.close_rounded,
                                    color: Colors.white70, size: 14),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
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
                  icon: Icons.search_rounded,
                  tooltip: 'Search',
                  onPressed: _showSearch,
                ),
                const SizedBox(height: 10),
                _MapFab(
                  icon: Icons.home_rounded,
                  tooltip: 'Take me home',
                  onPressed: _goHome,
                ),
                const SizedBox(height: 10),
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
    unawaited(_annotationManager!.setIconAllowOverlap(true));
    unawaited(_annotationManager!.setTextAllowOverlap(true));
    unawaited(_annotationManager!.setIconIgnorePlacement(true));
    unawaited(_annotationManager!.setTextIgnorePlacement(true));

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

      final bounds = await _mapboxMap?.coordinateBoundsForCamera(
        CameraOptions(center: camera.center, zoom: camera.zoom),
      );
      if (bounds != null) {
        final swLat = (bounds.southwest.coordinates[1] as num).toDouble();
        final swLng = (bounds.southwest.coordinates[0] as num).toDouble();
        final neLat = (bounds.northeast.coordinates[1] as num).toDouble();
        final neLng = (bounds.northeast.coordinates[0] as num).toDouble();
        final padLat = (neLat - swLat) * 0.5;
        final padLng = (neLng - swLng) * 0.5;
        _visSwLat = swLat - padLat;
        _visNeLat = neLat + padLat;
        _visSwLng = swLng - padLng;
        _visNeLng = neLng + padLng;
      }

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

  void _showSearch() {
    final vehicles = ref.read(vehiclesProvider).valueOrNull ?? [];
    final stops = _annotationToStop.values.toList();
    showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Search',
      barrierColor: Colors.black87,
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: (ctx, anim, _, child) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, -0.04),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
          child: child,
        ),
      ),
      pageBuilder: (ctx, _, __) => SearchSheet(
        vehicles: vehicles,
        stops: stops,
        onRouteSelected: (routeId, lat, lng) {
          ref.read(mapRouteFilterProvider.notifier).state = routeId;
          _mapboxMap?.flyTo(
            CameraOptions(
              center: Point(coordinates: Position(lng, lat)),
              zoom: 14.0,
            ),
            MapAnimationOptions(duration: 900),
          );
        },
        onFlyTo: (lat, lng) {
          _mapboxMap?.flyTo(
            CameraOptions(
              center: Point(coordinates: Position(lng, lat)),
              zoom: 16.0,
            ),
            MapAnimationOptions(duration: 900),
          );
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

      final uniqueKeys = filtered.map(_iconKey).toSet();
      await Future.wait(
        uniqueKeys.map((k) {
          final v = filtered.firstWhere((v) => _iconKey(v) == k);
          return _ensureImage(v);
        }),
      );

      final created = await _annotationManager!.createMulti(
        filtered.map((v) {
          final prev = _currentAnimPos[v.vehicleId];
          final startLat = prev?.$1 ?? v.latitude;
          final startLng = prev?.$2 ?? v.longitude;
          final isLuas = v.routeType == RouteType.luasRed ||
              v.routeType == RouteType.luasGreen;
          // Luas trams don't report speed — treat them as always moving.
          final isMoving = isLuas || (v.speedMps ?? 0) > 0.5;
          final isBus = v.routeType != RouteType.dart &&
              v.routeType != RouteType.rail &&
              !isLuas;
          final rawBearing = _currentBearing[v.vehicleId] ??
              (v.bearing ??
                  _computeBearing(
                      startLat, startLng, v.latitude, v.longitude));
          // Train/tram icons are drawn nose-RIGHT (east), so offset by −90°
          // to face the direction of travel. The bus wedge is drawn
          // pointing straight up (north), so it needs no offset.
          final initBearing =
              isBus ? rawBearing % 360 : (rawBearing - 90 + 360) % 360;
          return PointAnnotationOptions(
            geometry: Point(coordinates: Position(startLng, startLat)),
            iconImage: _iconKey(v),
            iconSize: isBus
                ? (isMoving ? 1.3 : 1.05)
                : (isMoving ? 1.0 : 0.75),
            iconOpacity: isMoving ? 1.0 : 0.6,
            iconRotate: initBearing,
            iconAnchor: IconAnchor.CENTER,
            textField: isBus ? _busLabel(v.routeId) : null,
            textSize: isBus ? 13.0 : null,
            textColor: isBus ? const Color(0xFF1B1B1B).toARGB32() : null,
            textAnchor: isBus ? TextAnchor.CENTER : null,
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

        if (movedSq < 0.000000018 && existingSeg != null) continue;

        final computedBearing = vehicle.bearing ??
            _computeBearing(
                fromLat2, fromLng2, vehicle.latitude, vehicle.longitude);
        // Luas positions jump stop-to-stop every 45s — use a longer lerp
        // so the tram glides smoothly rather than snapping.
        final dur = (vehicle.routeType == RouteType.luasRed ||
                vehicle.routeType == RouteType.luasGreen)
            ? 40000
            : 15000;
        _snapshots[vehicle.vehicleId] = _LerpSegment(
          fromLat: fromLat2,
          fromLng: fromLng2,
          toLat: vehicle.latitude,
          toLng: vehicle.longitude,
          routeType: vehicle.routeType,
          startTime: DateTime.now(),
          durationMs: dur,
          fromBearing: _currentBearing[vehicle.vehicleId] ?? computedBearing,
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
      final elapsedMs = now.difference(seg.startTime).inMilliseconds;
      final rawT = elapsedMs / seg.durationMs.toDouble();

      double lat, lng;
      double bearingT; // 0..1 progress toward the segment's target heading

      if (rawT < 1.0) {
        // Smoothstep lerp between last known positions
        final ease = rawT * rawT * (3.0 - 2.0 * rawT);
        lat = seg.fromLat + (seg.toLat - seg.fromLat) * ease;
        lng = seg.fromLng + (seg.toLng - seg.fromLng) * ease;
        bearingT = ease;
      } else {
        // Lerp finished — dead-reckon forward at same speed so train doesn't
        // freeze. Capped at 45s of extrapolation to avoid wandering too far.
        final extraSecs =
            math.min((elapsedMs - seg.durationMs) / 1000.0, 45.0);
        final durationSecs = seg.durationMs / 1000.0;
        final dLat = seg.toLat - seg.fromLat;
        final dLng = seg.toLng - seg.fromLng;
        final dist = math.sqrt(dLat * dLat + dLng * dLng);
        if (dist < 1e-9) continue; // stationary — skip
        final speed = dist / durationSecs; // degrees per second
        lat = seg.toLat + (dLat / dist) * speed * extraSecs;
        lng = seg.toLng + (dLng / dist) * speed * extraSecs;
        bearingT = 1.0;
      }

      if (seg.routeType == RouteType.dart) {
        (lat, lng) = _snapToPolyline(lat, lng, _dartTrack);
      } else if (seg.routeType == RouteType.luasRed) {
        (lat, lng) = _snapToPolyline(lat, lng, _luasRedTrack);
      } else if (seg.routeType == RouteType.luasGreen) {
        (lat, lng) = _snapToPolyline(lat, lng, _luasGreenTrack);
      }

      _currentAnimPos[entry.key] = (lat, lng);
      // Shortest-path angle lerp so a heading change (e.g. 350°→10°) sweeps
      // the short way around instead of spinning through 340°.
      final bearing = _lerpAngleDeg(seg.fromBearing, seg.bearing, bearingT);
      _currentBearing[entry.key] = bearing;

      // With a city-wide fleet (1000+ buses), a per-vehicle platform call
      // every tick for markers no one can see is wasted work — skip those
      // and let the next poll snap them straight to their real position.
      final swLat = _visSwLat, neLat = _visNeLat;
      final swLng = _visSwLng, neLng = _visNeLng;
      if (swLat != null &&
          (lat < swLat || lat > neLat! || lng < swLng! || lng > neLng!)) {
        continue;
      }

      annotation.geometry = Point(coordinates: Position(lng, lat));
      // Train/tram icons are drawn nose-RIGHT (east) so they need a −90°
      // offset; the bus wedge is drawn pointing straight up (north) already.
      final rotateOffset = seg.routeType == RouteType.bus ? 0.0 : 90.0;
      annotation.iconRotate = (bearing - rotateOffset + 360) % 360;
      updates.add(_annotationManager!.update(annotation).catchError((_) {}));
    }

    if (updates.isNotEmpty) await Future.wait(updates);
  }

  // Shortest-path interpolation between two compass bearings (0–360°).
  static double _lerpAngleDeg(double a, double b, double t) {
    var diff = (b - a) % 360;
    if (diff > 180) diff -= 360;
    if (diff < -180) diff += 360;
    final result = (a + diff * t) % 360;
    return result < 0 ? result + 360 : result;
  }

  // ── Badge image generation ──────────────────────────────────────────────────

  // All buses share one directional icon (route number is a separate text
  // layer) — every other vehicle type keeps its own per-route badge image.
  static String _iconKey(VehiclePosition v) => v.routeType == RouteType.bus
      ? 'bus_directional'
      : '${v.routeId}_${v.routeType.name}';

  static String _busLabel(String routeId) {
    final parts = routeId.trim().split(RegExp(r'\s+'));
    final raw = parts.length >= 2 ? parts[1] : parts[0];
    return raw.length > 6 ? raw.substring(0, 6) : raw;
  }

  Future<void> _ensureImage(VehiclePosition v) async {
    final key = _iconKey(v);
    if (_imageCache.containsKey(key)) return;

    try {
      final bytes = await _renderBadge(v.routeId, v.routeType);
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
        _paintBusBadge(canvas, w, h, c, dark);
    }


    final picture = recorder.endRecording();
    final image = await picture.toImage(w.toInt(), h.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  }

  // ── Bus badge ───────────────────────────────────────────────────────────────
  // A "puck" with a wedge/nose on top, drawn pointing straight up (north) in
  // this canvas. Anchor is CENTER, so rotating iconRotate spins the wedge to
  // face the direction of travel. The route number is a separate Mapbox text
  // layer (not baked into this image) so it stays upright while the icon
  // rotates underneath it.

  static void _paintBusBadge(Canvas canvas, double w, double h,
      Color c, Color dark) {
    final cx = w / 2;
    final cy = h / 2;

    const r = 24.0; // circle radius
    const noseH = 15.0; // wedge height above the circle
    const noseHW = 11.0; // wedge half-width at its base

    final noseBaseY = cy - r + 6;
    final noseTipY = cy - r - noseH;
    final nosePath = Path()
      ..moveTo(cx, noseTipY)
      ..lineTo(cx - noseHW, noseBaseY)
      ..lineTo(cx + noseHW, noseBaseY)
      ..close();

    // Shadow (nose + circle combined)
    final shadowPath = Path()
      ..addOval(Rect.fromCircle(center: Offset(cx + 2, cy + 3), radius: r))
      ..moveTo(cx + 2, noseTipY + 3)
      ..lineTo(cx + 2 - noseHW, noseBaseY + 3)
      ..lineTo(cx + 2 + noseHW, noseBaseY + 3)
      ..close();
    canvas.drawPath(
      shadowPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.30)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );

    // Nose fill
    canvas.drawPath(nosePath, Paint()..color = c);

    // ── Circle body ────────────────────────────────────────────────────────
    canvas.drawCircle(Offset(cx, cy), r + 2, Paint()..color = dark);
    canvas.drawCircle(Offset(cx, cy), r, Paint()..color = c);

    // Subtle top-left highlight for depth
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, cy), radius: r - 5),
      -math.pi * 1.15,
      math.pi * 0.55,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.28)
        ..strokeWidth = 4
        ..style = PaintingStyle.stroke,
    );

    // Inner white disc — the route number text layer sits on top of this
    canvas.drawCircle(Offset(cx, cy), r - 7, Paint()..color = Colors.white);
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

  // ── Take me home ────────────────────────────────────────────────────────────

  Future<void> _goHome() async {
    final home = ref.read(savedLocationsProvider.notifier).home;
    if (home == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Set your home address in the Saved tab first'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final permission = await geo.Geolocator.requestPermission();
    if (permission == geo.LocationPermission.denied ||
        permission == geo.LocationPermission.deniedForever) return;
    if (!mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(children: [
          SizedBox(
            width: 16, height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          ),
          SizedBox(width: 12),
          Text('Getting your location…'),
        ]),
        duration: Duration(seconds: 15),
      ),
    );

    try {
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high),
      ).timeout(const Duration(seconds: 8));
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => JourneyResultScreen(
            fromLat: pos.latitude,
            fromLng: pos.longitude,
            toLat: home.lat,
            toLng: home.lng,
            fromLabel: 'My Location',
            toLabel: home.label,
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not get your location. Try again.')),
      );
    }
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

// ── Alerts page wrapper ─────────────────────────────────────────────────────
// Thin scaffold so we can push AlertsScreen from the map without importing
// it directly (avoids circular dependency with the shell router).

class _AlertsPageWrapper extends StatelessWidget {
  const _AlertsPageWrapper();

  @override
  Widget build(BuildContext context) {
    // Lazy import to keep map_screen.dart clean
    return Navigator(
      onGenerateRoute: (_) => MaterialPageRoute(
        builder: (_) => const _AlertsScreenEmbed(),
      ),
    );
  }
}

// Inline minimal alerts screen so we don't need a router push
class _AlertsScreenEmbed extends ConsumerWidget {
  const _AlertsScreenEmbed();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alertsAsync = ref.watch(alertsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Service Alerts'),
        leading: BackButton(onPressed: () => Navigator.of(context).pop()),
      ),
      body: alertsAsync.when(
        data: (alerts) {
          final delayed = alerts.where((a) => a.maxDelaySeconds >= 60).toList();
          final onTime = alerts.where((a) => a.maxDelaySeconds < 60).toList();
          if (alerts.isEmpty) {
            return const Center(child: Text('No alerts at the moment'));
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (delayed.isNotEmpty) ...[
                const _AlertSection(title: 'Disruptions', icon: Icons.warning_amber_rounded),
                ...delayed.map((a) => _AlertBanner(alert: a)),
                const SizedBox(height: 8),
              ],
              if (onTime.isNotEmpty) ...[
                const _AlertSection(title: 'Good Service', icon: Icons.check_circle_outline),
                ...onTime.map((a) => _AlertBanner(alert: a)),
              ],
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load alerts')),
      ),
    );
  }
}

class _AlertSection extends StatelessWidget {
  final String title;
  final IconData icon;
  const _AlertSection({required this.title, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Row(children: [
        Icon(icon, size: 13, color: Colors.white54),
        const SizedBox(width: 6),
        Text(title.toUpperCase(),
            style: const TextStyle(
                color: Colors.white54, fontSize: 11,
                fontWeight: FontWeight.w700, letterSpacing: 0.8)),
      ]),
    );
  }
}

class _AlertBanner extends StatelessWidget {
  final dynamic alert;
  const _AlertBanner({required this.alert});

  @override
  Widget build(BuildContext context) {
    final isDelayed = alert.maxDelaySeconds >= 60;
    final color = isDelayed ? const Color(0xFFE53935) : const Color(0xFF43A047);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: color, width: 4)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: alert.type.color,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(alert.displayLabel,
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              isDelayed
                  ? '${alert.affectedTrips} of ${alert.totalTrips} trips · +${alert.maxDelayLabel}'
                  : '${alert.totalTrips} trips · On time',
              style: TextStyle(
                  color: isDelayed ? Colors.white : Colors.white70,
                  fontSize: 13),
            ),
          ),
        ],
      ),
    );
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
    required this.fromBearing,
    required this.bearing,
  });
  final double fromLat, fromLng, toLat, toLng;
  final RouteType routeType;
  final DateTime startTime;
  final int durationMs;
  final double fromBearing; // heading at segment start
  final double bearing; // target heading to rotate toward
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


// ── Luas Red Line track geometry ───────────────────────────────────────────
// OSM relation 3616735. GeoJSON order: [longitude, latitude].
// Every 3rd node kept; snap-to-polyline uses nearest segment.
final List<Position> _luasRedPositions = [
Position(-6.25004, 53.35068),
  Position(-6.25006, 53.35068),
  Position(-6.25030, 53.35031),
  Position(-6.25038, 53.35016),
  Position(-6.25046, 53.35008),
  Position(-6.25052, 53.35003),
  Position(-6.25060, 53.35000),
  Position(-6.25070, 53.34996),
  Position(-6.25084, 53.34994),
  Position(-6.25098, 53.34995),
  Position(-6.25184, 53.35015),
  Position(-6.25202, 53.35018),
  Position(-6.25213, 53.35018),
  Position(-6.25224, 53.35016),
  Position(-6.25234, 53.35011),
  Position(-6.25241, 53.35006),
  Position(-6.25266, 53.34966),
  Position(-6.25272, 53.34962),
  Position(-6.25282, 53.34956),
  Position(-6.25294, 53.34954),
  Position(-6.25326, 53.34952),
  Position(-6.25360, 53.34948),
  Position(-6.25400, 53.34939),
  Position(-6.25466, 53.34920),
  Position(-6.25503, 53.34910),
  Position(-6.25729, 53.34872),
  Position(-6.25759, 53.34867),
  Position(-6.25792, 53.34863),
  Position(-6.25855, 53.34853),
  Position(-6.25942, 53.34839),
  Position(-6.25967, 53.34837),
  Position(-6.25993, 53.34834),
  Position(-6.26034, 53.34830),
  Position(-6.26176, 53.34816),
  Position(-6.26221, 53.34811),
  Position(-6.26325, 53.34798),
  Position(-6.26383, 53.34792),
  Position(-6.26462, 53.34779),
  Position(-6.26523, 53.34770),
  Position(-6.26573, 53.34762),
  Position(-6.26619, 53.34756),
  Position(-6.26751, 53.34737),
  Position(-6.26780, 53.34734),
  Position(-6.26827, 53.34730),
  Position(-6.26867, 53.34725),
  Position(-6.26982, 53.34708),
  Position(-6.27061, 53.34699),
  Position(-6.27141, 53.34690),
  Position(-6.27203, 53.34683),
  Position(-6.27255, 53.34678),
  Position(-6.27278, 53.34678),
  Position(-6.27305, 53.34681),
  Position(-6.27385, 53.34689),
  Position(-6.27491, 53.34704),
  Position(-6.27522, 53.34707),
  Position(-6.27574, 53.34708),
  Position(-6.27689, 53.34708),
  Position(-6.27710, 53.34709),
  Position(-6.27736, 53.34710),
  Position(-6.27803, 53.34714),
  Position(-6.27825, 53.34715),
  Position(-6.27858, 53.34715),
  Position(-6.27883, 53.34713),
  Position(-6.27913, 53.34712),
  Position(-6.27942, 53.34713),
  Position(-6.28003, 53.34716),
  Position(-6.28084, 53.34725),
  Position(-6.28288, 53.34746),
  Position(-6.28313, 53.34749),
  Position(-6.28438, 53.34770),
  Position(-6.28511, 53.34780),
  Position(-6.28633, 53.34784),
  Position(-6.28924, 53.34795),
  Position(-6.28993, 53.34796),
  Position(-6.29074, 53.34793),
  Position(-6.29137, 53.34793),
  Position(-6.29162, 53.34791),
  Position(-6.29174, 53.34786),
  Position(-6.29181, 53.34779),
  Position(-6.29184, 53.34773),
  Position(-6.29184, 53.34765),
  Position(-6.29173, 53.34701),
  Position(-6.29167, 53.34666),
  Position(-6.29164, 53.34637),
  Position(-6.29162, 53.34622),
  Position(-6.29161, 53.34606),
  Position(-6.29156, 53.34578),
  Position(-6.29148, 53.34529),
  Position(-6.29126, 53.34395),
  Position(-6.29117, 53.34350),
  Position(-6.29112, 53.34343),
  Position(-6.29102, 53.34334),
  Position(-6.29098, 53.34326),
  Position(-6.29098, 53.34318),
  Position(-6.29103, 53.34309),
  Position(-6.29116, 53.34301),
  Position(-6.29188, 53.34284),
  Position(-6.29317, 53.34256),
  Position(-6.29338, 53.34250),
  Position(-6.29347, 53.34245),
  Position(-6.29351, 53.34239),
  Position(-6.29353, 53.34233),
  Position(-6.29352, 53.34227),
  Position(-6.29347, 53.34218),
  Position(-6.29319, 53.34172),
  Position(-6.29310, 53.34161),
  Position(-6.29296, 53.34155),
  Position(-6.29287, 53.34153),
  Position(-6.29271, 53.34153),
  Position(-6.29241, 53.34159),
  Position(-6.29229, 53.34160),
  Position(-6.29217, 53.34158),
  Position(-6.29204, 53.34155),
  Position(-6.29195, 53.34150),
  Position(-6.29188, 53.34143),
  Position(-6.29166, 53.34107),
  Position(-6.29149, 53.34082),
  Position(-6.29120, 53.34037),
  Position(-6.29109, 53.34020),
  Position(-6.29080, 53.33975),
  Position(-6.29072, 53.33959),
  Position(-6.29069, 53.33950),
  Position(-6.29068, 53.33939),
  Position(-6.29070, 53.33927),
  Position(-6.29073, 53.33916),
  Position(-6.29079, 53.33905),
  Position(-6.29086, 53.33896),
  Position(-6.29094, 53.33888),
  Position(-6.29105, 53.33879),
  Position(-6.29120, 53.33871),
  Position(-6.29141, 53.33862),
  Position(-6.29168, 53.33854),
  Position(-6.29190, 53.33850),
  Position(-6.29251, 53.33843),
  Position(-6.29393, 53.33828),
  Position(-6.29570, 53.33807),
  Position(-6.29723, 53.33791),
  Position(-6.29798, 53.33783),
  Position(-6.29878, 53.33776),
  Position(-6.29972, 53.33766),
  Position(-6.30131, 53.33748),
  Position(-6.30320, 53.33726),
  Position(-6.30488, 53.33706),
  Position(-6.30533, 53.33699),
  Position(-6.30572, 53.33690),
  Position(-6.30639, 53.33672),
  Position(-6.30658, 53.33669),
  Position(-6.30684, 53.33666),
  Position(-6.30857, 53.33647),
  Position(-6.30960, 53.33635),
  Position(-6.31074, 53.33623),
  Position(-6.31182, 53.33610),
  Position(-6.31301, 53.33596),
  Position(-6.31398, 53.33584),
  Position(-6.31694, 53.33549),
  Position(-6.31856, 53.33532),
  Position(-6.32006, 53.33515),
  Position(-6.32204, 53.33493),
  Position(-6.32406, 53.33469),
  Position(-6.32588, 53.33446),
  Position(-6.32741, 53.33425),
  Position(-6.32802, 53.33416),
  Position(-6.32819, 53.33412),
  Position(-6.32836, 53.33406),
  Position(-6.32847, 53.33399),
  Position(-6.32857, 53.33390),
  Position(-6.32872, 53.33374),
  Position(-6.32917, 53.33314),
  Position(-6.32945, 53.33267),
  Position(-6.32966, 53.33232),
  Position(-6.32988, 53.33200),
  Position(-6.33014, 53.33169),
  Position(-6.33046, 53.33136),
  Position(-6.33098, 53.33090),
  Position(-6.33153, 53.33046),
  Position(-6.33204, 53.33012),
  Position(-6.33283, 53.32973),
  Position(-6.33386, 53.32927),
  Position(-6.33441, 53.32901),
  Position(-6.33501, 53.32879),
  Position(-6.33567, 53.32857),
  Position(-6.33657, 53.32834),
  Position(-6.33729, 53.32818),
  Position(-6.33832, 53.32793),
  Position(-6.33929, 53.32770),
  Position(-6.34044, 53.32742),
  Position(-6.34172, 53.32710),
  Position(-6.34277, 53.32684),
  Position(-6.34355, 53.32662),
  Position(-6.34452, 53.32635),
  Position(-6.34548, 53.32608),
  Position(-6.34642, 53.32580),
  Position(-6.34780, 53.32535),
  Position(-6.34954, 53.32472),
  Position(-6.35094, 53.32422),
  Position(-6.35169, 53.32395),
  Position(-6.35255, 53.32363),
  Position(-6.35347, 53.32330),
  Position(-6.35450, 53.32293),
  Position(-6.35543, 53.32259),
  Position(-6.35681, 53.32209),
  Position(-6.35856, 53.32146),
  Position(-6.36029, 53.32084),
  Position(-6.36203, 53.32022),
  Position(-6.36385, 53.31955),
  Position(-6.36479, 53.31922),
  Position(-6.36529, 53.31908),
  Position(-6.36586, 53.31899),
  Position(-6.36634, 53.31897),
  Position(-6.36699, 53.31897),
  Position(-6.36756, 53.31894),
  Position(-6.36811, 53.31887),
  Position(-6.36841, 53.31881),
  Position(-6.36881, 53.31870),
  Position(-6.36908, 53.31861),
  Position(-6.36943, 53.31844),
  Position(-6.36966, 53.31827),
  Position(-6.36990, 53.31796),
  Position(-6.37005, 53.31774),
  Position(-6.37010, 53.31765),
  Position(-6.37011, 53.31755),
  Position(-6.37007, 53.31744),
  Position(-6.36974, 53.31657),
  Position(-6.36964, 53.31636),
  Position(-6.36951, 53.31622),
  Position(-6.36939, 53.31613),
  Position(-6.36921, 53.31605),
  Position(-6.36846, 53.31586),
  Position(-6.36753, 53.31564),
  Position(-6.36730, 53.31558),
  Position(-6.36710, 53.31551),
  Position(-6.36691, 53.31542),
  Position(-6.36674, 53.31532),
  Position(-6.36660, 53.31520),
  Position(-6.36633, 53.31494),
  Position(-6.36574, 53.31436),
  Position(-6.36546, 53.31409),
  Position(-6.36502, 53.31367),
  Position(-6.36440, 53.31315),
  Position(-6.36380, 53.31271),
  Position(-6.36325, 53.31231),
  Position(-6.36297, 53.31207),
  Position(-6.36268, 53.31179),
  Position(-6.36245, 53.31150),
  Position(-6.36209, 53.31102),
  Position(-6.36180, 53.31065),
  Position(-6.36110, 53.30972),
  Position(-6.36072, 53.30927),
  Position(-6.36031, 53.30884),
  Position(-6.36004, 53.30859),
  Position(-6.35945, 53.30809),
  Position(-6.35919, 53.30787),
  Position(-6.35902, 53.30771),
  Position(-6.35888, 53.30752),
  Position(-6.35881, 53.30738),
  Position(-6.35878, 53.30729),
  Position(-6.35876, 53.30712),
  Position(-6.35876, 53.30700),
  Position(-6.35879, 53.30688),
  Position(-6.35882, 53.30677),
  Position(-6.35887, 53.30667),
  Position(-6.35896, 53.30653),
  Position(-6.35907, 53.30641),
  Position(-6.35927, 53.30624),
  Position(-6.35941, 53.30615),
  Position(-6.35964, 53.30602),
  Position(-6.36036, 53.30569),
  Position(-6.36116, 53.30532),
  Position(-6.36177, 53.30504),
  Position(-6.36234, 53.30479),
  Position(-6.36285, 53.30457),
  Position(-6.36350, 53.30430),
  Position(-6.36420, 53.30404),
  Position(-6.36477, 53.30384),
  Position(-6.36559, 53.30358),
  Position(-6.36687, 53.30317),
  Position(-6.36881, 53.30252),
  Position(-6.37031, 53.30194),
  Position(-6.37168, 53.30132),
  Position(-6.37289, 53.30075),
  Position(-6.37318, 53.30060),
  Position(-6.37328, 53.30052),
  Position(-6.37334, 53.30041),
  Position(-6.37338, 53.30031),
  Position(-6.37346, 53.30021),
  Position(-6.37352, 53.30015),
  Position(-6.37378, 53.29997),
  Position(-6.37427, 53.29964),
  Position(-6.37459, 53.29945),
  Position(-6.37469, 53.29936),
  Position(-6.37477, 53.29927),
  Position(-6.37490, 53.29913),
  Position(-6.37531, 53.29889),
  Position(-6.37576, 53.29861),
  Position(-6.37598, 53.29851),
  Position(-6.37620, 53.29842),
  Position(-6.37641, 53.29833),
  Position(-6.37722, 53.29783),
  Position(-6.37759, 53.29764),
  Position(-6.37781, 53.29754),
  Position(-6.37813, 53.29743),
  Position(-6.37869, 53.29729),
  Position(-6.38119, 53.29675),
  Position(-6.38304, 53.29635),
  Position(-6.38369, 53.29622),
  Position(-6.38399, 53.29612),
  Position(-6.38421, 53.29602),
  Position(-6.38442, 53.29587),
  Position(-6.38453, 53.29576),
  Position(-6.38466, 53.29558),
  Position(-6.38504, 53.29482),
  Position(-6.38510, 53.29467),
  Position(-6.38514, 53.29449),
  Position(-6.38513, 53.29437),
  Position(-6.38510, 53.29422),
  Position(-6.38505, 53.29411),
  Position(-6.38496, 53.29399),
  Position(-6.38463, 53.29370),
  Position(-6.38402, 53.29326),
  Position(-6.38319, 53.29266),
  Position(-6.38243, 53.29211),
  Position(-6.38170, 53.29160),
  Position(-6.38060, 53.29082),
  Position(-6.37998, 53.29034),
  Position(-6.37906, 53.28959),
  Position(-6.37847, 53.28909),
  Position(-6.37811, 53.28871),
  Position(-6.37753, 53.28801),
  Position(-6.37738, 53.28782),
  Position(-6.37725, 53.28771),
  Position(-6.37714, 53.28763),
  Position(-6.37700, 53.28755),
  Position(-6.37683, 53.28747),
  Position(-6.37661, 53.28739),
  Position(-6.37635, 53.28733),
  Position(-6.37614, 53.28731),
  Position(-6.37592, 53.28729),
  Position(-6.37572, 53.28729),
  Position(-6.37551, 53.28731),
  Position(-6.37526, 53.28735),
  Position(-6.37468, 53.28750),
  Position(-6.37425, 53.28763),
  Position(-6.37903, 53.28960),
  Position(-6.36501, 53.30374),
  Position(-6.33350, 53.32940),
  Position(-6.31320, 53.33591),
  Position(-6.29684, 53.33793),
  Position(-6.29162, 53.34643),
  Position(-6.29159, 53.34669),
  Position(-6.29163, 53.34688),
  Position(-6.29168, 53.34691),
  Position(-6.27734, 53.34709),
  Position(-6.25776, 53.34862),
  Position(-6.25111, 53.35000),
];

// ── Luas Green Line track geometry ─────────────────────────────────────────
// OSM relation 6975501. GeoJSON order: [longitude, latitude].
final List<Position> _luasGreenPositions = [
Position(-6.29814, 53.37238),
  Position(-6.29815, 53.37236),
  Position(-6.29679, 53.37207),
  Position(-6.29285, 53.37123),
  Position(-6.29064, 53.37088),
  Position(-6.28978, 53.37070),
  Position(-6.28920, 53.37050),
  Position(-6.28879, 53.37032),
  Position(-6.28838, 53.37009),
  Position(-6.28636, 53.36882),
  Position(-6.28544, 53.36816),
  Position(-6.28456, 53.36741),
  Position(-6.28374, 53.36658),
  Position(-6.28178, 53.36413),
  Position(-6.27990, 53.36174),
  Position(-6.27890, 53.36043),
  Position(-6.27795, 53.35924),
  Position(-6.27740, 53.35851),
  Position(-6.27732, 53.35831),
  Position(-6.27728, 53.35800),
  Position(-6.27731, 53.35711),
  Position(-6.27731, 53.35664),
  Position(-6.27714, 53.35626),
  Position(-6.27600, 53.35484),
  Position(-6.27554, 53.35428),
  Position(-6.27535, 53.35406),
  Position(-6.27520, 53.35397),
  Position(-6.27501, 53.35391),
  Position(-6.27480, 53.35389),
  Position(-6.27460, 53.35389),
  Position(-6.27445, 53.35392),
  Position(-6.27379, 53.35408),
  Position(-6.27297, 53.35429),
  Position(-6.27232, 53.35444),
  Position(-6.27208, 53.35445),
  Position(-6.27179, 53.35439),
  Position(-6.27117, 53.35412),
  Position(-6.26981, 53.35355),
  Position(-6.26896, 53.35319),
  Position(-6.26847, 53.35299),
  Position(-6.26825, 53.35289),
  Position(-6.26727, 53.35234),
  Position(-6.26639, 53.35184),
  Position(-6.26596, 53.35163),
  Position(-6.26510, 53.35114),
  Position(-6.26495, 53.35108),
  Position(-6.26485, 53.35107),
  Position(-6.26469, 53.35108),
  Position(-6.26439, 53.35120),
  Position(-6.26358, 53.35158),
  Position(-6.26316, 53.35180),
  Position(-6.26281, 53.35199),
  Position(-6.26192, 53.35244),
  Position(-6.26164, 53.35258),
  Position(-6.26155, 53.35261),
  Position(-6.26130, 53.35271),
  Position(-6.26110, 53.35279),
  Position(-6.26047, 53.35308),
  Position(-6.26003, 53.35329),
  Position(-6.25990, 53.35332),
  Position(-6.25974, 53.35332),
  Position(-6.25960, 53.35327),
  Position(-6.25949, 53.35320),
  Position(-6.25911, 53.35238),
  Position(-6.25875, 53.35154),
  Position(-6.25817, 53.35020),
  Position(-6.25776, 53.34918),
  Position(-6.25760, 53.34881),
  Position(-6.25759, 53.34870),
  Position(-6.25759, 53.34866),
  Position(-6.25759, 53.34858),
  Position(-6.25750, 53.34831),
  Position(-6.25740, 53.34799),
  Position(-6.25738, 53.34786),
  Position(-6.25730, 53.34739),
  Position(-6.25727, 53.34723),
  Position(-6.25718, 53.34678),
  Position(-6.25701, 53.34603),
  Position(-6.25699, 53.34588),
  Position(-6.25701, 53.34580),
  Position(-6.25707, 53.34572),
  Position(-6.25715, 53.34566),
  Position(-6.25729, 53.34560),
  Position(-6.25749, 53.34556),
  Position(-6.25798, 53.34544),
  Position(-6.25841, 53.34527),
  Position(-6.25877, 53.34511),
  Position(-6.25902, 53.34498),
  Position(-6.25913, 53.34488),
  Position(-6.25939, 53.34456),
  Position(-6.25941, 53.34448),
  Position(-6.25939, 53.34436),
  Position(-6.25930, 53.34421),
  Position(-6.25919, 53.34402),
  Position(-6.25917, 53.34390),
  Position(-6.25919, 53.34374),
  Position(-6.25925, 53.34351),
  Position(-6.25927, 53.34339),
  Position(-6.25923, 53.34331),
  Position(-6.25914, 53.34325),
  Position(-6.25897, 53.34319),
  Position(-6.25799, 53.34299),
  Position(-6.25790, 53.34296),
  Position(-6.25779, 53.34287),
  Position(-6.25776, 53.34282),
  Position(-6.25776, 53.34275),
  Position(-6.25804, 53.34177),
  Position(-6.25817, 53.34131),
  Position(-6.25848, 53.34024),
  Position(-6.25864, 53.33969),
  Position(-6.25870, 53.33959),
  Position(-6.25875, 53.33955),
  Position(-6.25881, 53.33951),
  Position(-6.25889, 53.33949),
  Position(-6.25895, 53.33947),
  Position(-6.25909, 53.33947),
  Position(-6.25924, 53.33949),
  Position(-6.26026, 53.33976),
  Position(-6.26040, 53.33978),
  Position(-6.26050, 53.33979),
  Position(-6.26058, 53.33978),
  Position(-6.26068, 53.33976),
  Position(-6.26077, 53.33971),
  Position(-6.26084, 53.33965),
  Position(-6.26102, 53.33943),
  Position(-6.26153, 53.33880),
  Position(-6.26200, 53.33819),
  Position(-6.26233, 53.33778),
  Position(-6.26242, 53.33770),
  Position(-6.26255, 53.33760),
  Position(-6.26265, 53.33750),
  Position(-6.26273, 53.33742),
  Position(-6.26282, 53.33728),
  Position(-6.26306, 53.33680),
  Position(-6.26313, 53.33664),
  Position(-6.26318, 53.33643),
  Position(-6.26326, 53.33598),
  Position(-6.26327, 53.33574),
  Position(-6.26324, 53.33544),
  Position(-6.26317, 53.33493),
  Position(-6.26310, 53.33460),
  Position(-6.26289, 53.33409),
  Position(-6.26259, 53.33337),
  Position(-6.26244, 53.33300),
  Position(-6.26239, 53.33293),
  Position(-6.26229, 53.33286),
  Position(-6.26214, 53.33282),
  Position(-6.26180, 53.33282),
  Position(-6.26084, 53.33284),
  Position(-6.26069, 53.33281),
  Position(-6.26060, 53.33279),
  Position(-6.26049, 53.33271),
  Position(-6.26043, 53.33261),
  Position(-6.26036, 53.33237),
  Position(-6.26031, 53.33222),
  Position(-6.26022, 53.33210),
  Position(-6.26011, 53.33201),
  Position(-6.25992, 53.33190),
  Position(-6.25960, 53.33180),
  Position(-6.25941, 53.33174),
  Position(-6.25922, 53.33165),
  Position(-6.25909, 53.33155),
  Position(-6.25900, 53.33139),
  Position(-6.25887, 53.33106),
  Position(-6.25873, 53.33080),
  Position(-6.25855, 53.33055),
  Position(-6.25840, 53.33039),
  Position(-6.25815, 53.33014),
  Position(-6.25784, 53.32983),
  Position(-6.25762, 53.32957),
  Position(-6.25737, 53.32926),
  Position(-6.25721, 53.32903),
  Position(-6.25700, 53.32871),
  Position(-6.25687, 53.32846),
  Position(-6.25677, 53.32824),
  Position(-6.25662, 53.32791),
  Position(-6.25649, 53.32753),
  Position(-6.25641, 53.32724),
  Position(-6.25625, 53.32669),
  Position(-6.25608, 53.32609),
  Position(-6.25569, 53.32470),
  Position(-6.25548, 53.32398),
  Position(-6.25520, 53.32295),
  Position(-6.25493, 53.32197),
  Position(-6.25471, 53.32119),
  Position(-6.25462, 53.32085),
  Position(-6.25439, 53.32002),
  Position(-6.25400, 53.31861),
  Position(-6.25385, 53.31805),
  Position(-6.25361, 53.31720),
  Position(-6.25341, 53.31648),
  Position(-6.25306, 53.31521),
  Position(-6.25284, 53.31441),
  Position(-6.25247, 53.31308),
  Position(-6.25220, 53.31211),
  Position(-6.25195, 53.31122),
  Position(-6.25179, 53.31052),
  Position(-6.25171, 53.30991),
  Position(-6.25154, 53.30874),
  Position(-6.25141, 53.30762),
  Position(-6.25128, 53.30656),
  Position(-6.25115, 53.30545),
  Position(-6.25100, 53.30420),
  Position(-6.25084, 53.30289),
  Position(-6.25071, 53.30179),
  Position(-6.25061, 53.30090),
  Position(-6.25048, 53.29995),
  Position(-6.25035, 53.29931),
  Position(-6.25014, 53.29861),
  Position(-6.24985, 53.29788),
  Position(-6.24927, 53.29677),
  Position(-6.24864, 53.29583),
  Position(-6.24809, 53.29509),
  Position(-6.24744, 53.29433),
  Position(-6.24668, 53.29367),
  Position(-6.24511, 53.29240),
  Position(-6.24431, 53.29179),
  Position(-6.24347, 53.29119),
  Position(-6.24290, 53.29077),
  Position(-6.24159, 53.28974),
  Position(-6.24085, 53.28919),
  Position(-6.23998, 53.28853),
  Position(-6.23896, 53.28774),
  Position(-6.23763, 53.28674),
  Position(-6.23652, 53.28597),
  Position(-6.23612, 53.28574),
  Position(-6.23539, 53.28538),
  Position(-6.23468, 53.28506),
  Position(-6.23395, 53.28478),
  Position(-6.23304, 53.28450),
  Position(-6.23146, 53.28408),
  Position(-6.22995, 53.28376),
  Position(-6.22889, 53.28357),
  Position(-6.22798, 53.28343),
  Position(-6.22668, 53.28326),
  Position(-6.22568, 53.28315),
  Position(-6.22489, 53.28309),
  Position(-6.22330, 53.28298),
  Position(-6.22230, 53.28287),
  Position(-6.22119, 53.28271),
  Position(-6.22015, 53.28252),
  Position(-6.21921, 53.28231),
  Position(-6.21832, 53.28207),
  Position(-6.21706, 53.28168),
  Position(-6.21516, 53.28105),
  Position(-6.21311, 53.28038),
  Position(-6.21166, 53.27989),
  Position(-6.21098, 53.27967),
  Position(-6.21062, 53.27956),
  Position(-6.20868, 53.27895),
  Position(-6.20670, 53.27830),
  Position(-6.20565, 53.27793),
  Position(-6.20492, 53.27768),
  Position(-6.20392, 53.27734),
  Position(-6.20359, 53.27719),
  Position(-6.20346, 53.27706),
  Position(-6.20341, 53.27692),
  Position(-6.20338, 53.27649),
  Position(-6.20335, 53.27622),
  Position(-6.20328, 53.27567),
  Position(-6.20329, 53.27533),
  Position(-6.20342, 53.27492),
  Position(-6.20362, 53.27456),
  Position(-6.20392, 53.27416),
  Position(-6.20397, 53.27402),
  Position(-6.20395, 53.27390),
  Position(-6.20388, 53.27378),
  Position(-6.20370, 53.27365),
  Position(-6.20342, 53.27355),
  Position(-6.20226, 53.27328),
  Position(-6.20140, 53.27307),
  Position(-6.20097, 53.27296),
  Position(-6.20078, 53.27284),
  Position(-6.20066, 53.27269),
  Position(-6.20063, 53.27258),
  Position(-6.20065, 53.27245),
  Position(-6.20072, 53.27234),
  Position(-6.20085, 53.27220),
  Position(-6.20124, 53.27182),
  Position(-6.20150, 53.27161),
  Position(-6.20213, 53.27121),
  Position(-6.20329, 53.27045),
  Position(-6.20411, 53.26991),
  Position(-6.20439, 53.26973),
  Position(-6.20466, 53.26950),
  Position(-6.20486, 53.26927),
  Position(-6.20513, 53.26895),
  Position(-6.20543, 53.26869),
  Position(-6.20582, 53.26847),
  Position(-6.20624, 53.26828),
  Position(-6.20660, 53.26817),
  Position(-6.20714, 53.26806),
  Position(-6.20772, 53.26794),
  Position(-6.20829, 53.26777),
  Position(-6.20868, 53.26759),
  Position(-6.20899, 53.26739),
  Position(-6.20919, 53.26722),
  Position(-6.20942, 53.26696),
  Position(-6.20999, 53.26628),
  Position(-6.21053, 53.26561),
  Position(-6.21070, 53.26528),
  Position(-6.21078, 53.26481),
  Position(-6.21085, 53.26433),
  Position(-6.21090, 53.26390),
  Position(-6.21086, 53.26361),
  Position(-6.21071, 53.26327),
  Position(-6.21034, 53.26286),
  Position(-6.20984, 53.26255),
  Position(-6.20951, 53.26241),
  Position(-6.20864, 53.26210),
  Position(-6.20731, 53.26164),
  Position(-6.20642, 53.26133),
  Position(-6.20550, 53.26100),
  Position(-6.20465, 53.26065),
  Position(-6.20378, 53.26024),
  Position(-6.20274, 53.25986),
  Position(-6.20153, 53.25945),
  Position(-6.19979, 53.25876),
  Position(-6.19885, 53.25842),
  Position(-6.19725, 53.25796),
  Position(-6.19639, 53.25773),
  Position(-6.19495, 53.25739),
  Position(-6.19326, 53.25703),
  Position(-6.19129, 53.25660),
  Position(-6.18977, 53.25627),
  Position(-6.18786, 53.25585),
  Position(-6.18622, 53.25547),
  Position(-6.18516, 53.25522),
  Position(-6.18408, 53.25496),
  Position(-6.18372, 53.25488),
  Position(-6.18328, 53.25480),
  Position(-6.18296, 53.25476),
  Position(-6.18270, 53.25475),
  Position(-6.18235, 53.25475),
  Position(-6.18199, 53.25477),
  Position(-6.18162, 53.25482),
  Position(-6.18138, 53.25487),
  Position(-6.18116, 53.25492),
  Position(-6.18079, 53.25504),
  Position(-6.18037, 53.25522),
  Position(-6.17995, 53.25540),
  Position(-6.17958, 53.25556),
  Position(-6.17920, 53.25570),
  Position(-6.17896, 53.25577),
  Position(-6.17857, 53.25585),
  Position(-6.17818, 53.25590),
  Position(-6.17783, 53.25592),
  Position(-6.17744, 53.25592),
  Position(-6.17698, 53.25588),
  Position(-6.17646, 53.25579),
  Position(-6.17601, 53.25566),
  Position(-6.17518, 53.25539),
  Position(-6.17434, 53.25510),
  Position(-6.17360, 53.25488),
  Position(-6.17289, 53.25470),
  Position(-6.17240, 53.25459),
  Position(-6.17175, 53.25444),
  Position(-6.17084, 53.25425),
  Position(-6.16995, 53.25405),
  Position(-6.16902, 53.25383),
  Position(-6.16788, 53.25358),
  Position(-6.16645, 53.25323),
  Position(-6.16562, 53.25305),
  Position(-6.16493, 53.25293),
  Position(-6.16387, 53.25278),
  Position(-6.16306, 53.25270),
  Position(-6.16165, 53.25265),
  Position(-6.16033, 53.25260),
  Position(-6.15974, 53.25255),
  Position(-6.15901, 53.25237),
  Position(-6.15826, 53.25205),
  Position(-6.15749, 53.25162),
  Position(-6.15700, 53.25139),
  Position(-6.15578, 53.25092),
  Position(-6.15456, 53.25046),
  Position(-6.15394, 53.25022),
  Position(-6.15314, 53.24991),
  Position(-6.15197, 53.24946),
  Position(-6.15113, 53.24914),
  Position(-6.15007, 53.24874),
  Position(-6.14953, 53.24852),
  Position(-6.14917, 53.24837),
  Position(-6.14898, 53.24827),
  Position(-6.14873, 53.24810),
  Position(-6.14852, 53.24791),
  Position(-6.14835, 53.24771),
  Position(-6.14823, 53.24753),
  Position(-6.14816, 53.24734),
  Position(-6.14800, 53.24693),
  Position(-6.14783, 53.24665),
  Position(-6.14765, 53.24645),
  Position(-6.14744, 53.24628),
  Position(-6.14709, 53.24606),
  Position(-6.14655, 53.24576),
  Position(-6.14623, 53.24556),
  Position(-6.14548, 53.24514),
  Position(-6.14481, 53.24469),
  Position(-6.14434, 53.24431),
  Position(-6.14403, 53.24401),
  Position(-6.14369, 53.24362),
  Position(-6.14342, 53.24322),
  Position(-6.14314, 53.24269),
  Position(-6.14302, 53.24242),
  Position(-6.14274, 53.24184),
  Position(-6.14297, 53.24243),
  Position(-6.17039, 53.25418),
  Position(-6.19884, 53.25844),
  Position(-6.20340, 53.27034),
  Position(-6.20438, 53.27747),
  Position(-6.20516, 53.27775),
  Position(-6.20528, 53.27775),
  Position(-6.20441, 53.27746),
  Position(-6.22360, 53.28303),
  Position(-6.23666, 53.28609),
  Position(-6.24482, 53.29222),
  Position(-6.25170, 53.31029),
  Position(-6.25622, 53.32669),
  Position(-6.25867, 53.33077),
  Position(-6.26274, 53.33358),
  Position(-6.25826, 53.34530),
  Position(-6.25857, 53.34518),
  Position(-6.26592, 53.35157),
  Position(-6.27905, 53.36067),
  Position(-6.28211, 53.36463),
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

