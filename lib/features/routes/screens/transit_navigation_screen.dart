import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' as geo;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../services/google_directions_service.dart';

// Navigation phase — drives the top instruction card style
enum _Phase {
  walkingToStop,   // walking toward a transit boarding point
  atStop,          // within ~80m of boarding stop, ready to board
  onTransit,       // inside a bus/train
  getOffSoon,      // within ~200m of exit stop
  walkingToEnd,    // final walk to destination
}

class TransitNavigationScreen extends StatefulWidget {
  final JourneyResult journey;
  final String fromLabel, toLabel;

  const TransitNavigationScreen({
    super.key,
    required this.journey,
    required this.fromLabel,
    required this.toLabel,
  });

  @override
  State<TransitNavigationScreen> createState() =>
      _TransitNavigationScreenState();
}

class _TransitNavigationScreenState extends State<TransitNavigationScreen> {
  MapboxMap? _map;
  PolylineAnnotationManager? _lineManager;
  PointAnnotationManager? _pinManager;

  StreamSubscription<geo.Position>? _posStream;
  bool _tracking = false;
  bool _permDenied = false;

  int _currentStepIndex = 0;
  _Phase _phase = _Phase.walkingToStop;
  DateTime? _journeyStart;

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
    final pts = widget.journey.polylinePoints;
    if (pts.isNotEmpty) {
      await _lineManager!.create(PolylineAnnotationOptions(
        geometry: LineString(
            coordinates: pts.map((p) => Position(p.$2, p.$1)).toList()),
        lineColor: AppColors.primary.toARGB32(),
        lineWidth: 5.0,
        lineOpacity: 0.9,
      ));
    }
    if (pts.length >= 2) {
      final fromB = await _makePin(AppColors.primary);
      final toB = await _makePin(const Color(0xFFE53935));
      await _pinManager?.create(PointAnnotationOptions(
        geometry: Point(coordinates: Position(pts.first.$2, pts.first.$1)),
        image: fromB, iconSize: 1.0, iconAnchor: IconAnchor.CENTER,
      ));
      await _pinManager?.create(PointAnnotationOptions(
        geometry: Point(coordinates: Position(pts.last.$2, pts.last.$1)),
        image: toB, iconSize: 1.0, iconAnchor: IconAnchor.CENTER,
      ));
    }
    await _fitCamera();
  }

  Future<void> _fitCamera() async {
    final pts = widget.journey.polylinePoints;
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
      pitch: 0, bearing: 0,
    ));
  }

  // ── Tracking ──────────────────────────────────────────────────────────────

  Future<void> _startTracking() async {
    var perm = await geo.Geolocator.checkPermission();
    if (perm == geo.LocationPermission.denied) {
      perm = await geo.Geolocator.requestPermission();
    }
    if (perm == geo.LocationPermission.denied ||
        perm == geo.LocationPermission.deniedForever) {
      if (mounted) setState(() => _permDenied = true);
      return;
    }

    setState(() {
      _tracking = true;
      _currentStepIndex = 0;
      _journeyStart = DateTime.now();
      _phase = _initialPhase();
    });

    // Google Maps–style: snap to current position and zoom in immediately
    try {
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
            accuracy: geo.LocationAccuracy.high),
      );
      if (mounted) {
        _detectStep(pos.latitude, pos.longitude);
        await _map?.flyTo(
          CameraOptions(
            center: Point(
                coordinates: Position(pos.longitude, pos.latitude)),
            bearing: pos.heading >= 0 ? pos.heading : 0,
            pitch: 40.0,
            zoom: 16.5,
          ),
          MapAnimationOptions(duration: 1800, startDelay: 0),
        );
      }
    } catch (_) {}

    _posStream = geo.Geolocator.getPositionStream(
      locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high, distanceFilter: 5),
    ).listen(_onGpsUpdate, onError: (_) {});
  }

  void _stopTracking() {
    _posStream?.cancel();
    _posStream = null;
    setState(() {
      _tracking = false;
      _journeyStart = null;
    });
    _fitCamera();
  }

  _Phase _initialPhase() {
    final steps = widget.journey.steps;
    if (steps.isEmpty) return _Phase.walkingToEnd;
    if (steps.first.mode == StepMode.walking) return _Phase.walkingToStop;
    return _Phase.atStop;
  }

  void _onGpsUpdate(geo.Position pos) {
    if (!mounted || !_tracking) return;
    _map?.flyTo(
      CameraOptions(
        center: Point(coordinates: Position(pos.longitude, pos.latitude)),
        bearing: pos.heading >= 0 ? pos.heading : 0,
        pitch: 40.0,
        zoom: 16.5,
      ),
      MapAnimationOptions(duration: 900, startDelay: 0),
    );
    _detectStep(pos.latitude, pos.longitude);
  }

  /// Core logic — computes which step we're on and which phase we're in,
  /// purely from GPS distance to each stop's known coordinates.
  void _detectStep(double lat, double lng) {
    final steps = widget.journey.steps;
    if (steps.isEmpty) return;

    int newIndex = _currentStepIndex;
    _Phase newPhase = _phase;

    final curStep = steps[_currentStepIndex];

    // ── Walking step ─────────────────────────────────────────────────────
    if (curStep.mode == StepMode.walking) {
      // Find the next transit step to get its departure stop coords
      final nextTransit = _nextTransitFrom(_currentStepIndex + 1);

      if (nextTransit != null &&
          nextTransit.departureLat != null &&
          nextTransit.departureLng != null) {
        final dToStop = _distM(lat, lng,
            nextTransit.departureLat!, nextTransit.departureLng!);

        if (dToStop < 80) {
          // Arrived at stop — advance to the transit step
          newIndex = steps.indexOf(nextTransit);
          newPhase = _Phase.atStop;
        } else {
          newPhase = _Phase.walkingToStop;
        }
      } else {
        // Final walk — no more transit after this
        newPhase = _Phase.walkingToEnd;
      }
    }

    // ── Transit step ─────────────────────────────────────────────────────
    else if (curStep.mode == StepMode.transit) {
      final atStop = curStep.departureLat != null &&
          _distM(lat, lng, curStep.departureLat!, curStep.departureLng!) < 80;

      final nearArrival = curStep.arrivalLat != null &&
          _distM(lat, lng, curStep.arrivalLat!, curStep.arrivalLng!) < 200;

      final passedArrival = curStep.arrivalLat != null &&
          _distM(lat, lng, curStep.arrivalLat!, curStep.arrivalLng!) < 60;

      if (passedArrival) {
        // Off the vehicle — advance to the next step
        if (_currentStepIndex + 1 < steps.length) {
          newIndex = _currentStepIndex + 1;
          final next = steps[newIndex];
          if (next.mode == StepMode.walking) {
            final afterNext = _nextTransitFrom(newIndex + 1);
            newPhase = afterNext != null
                ? _Phase.walkingToStop
                : _Phase.walkingToEnd;
          } else {
            newPhase = _Phase.atStop;
          }
        }
      } else if (nearArrival) {
        newPhase = _Phase.getOffSoon;
      } else if (atStop) {
        newPhase = _Phase.atStop;
      } else {
        newPhase = _Phase.onTransit;
      }
    }

    if (newIndex != _currentStepIndex || newPhase != _phase) {
      setState(() {
        _currentStepIndex = newIndex;
        _phase = newPhase;
      });
    }
  }

  JourneyStep? _nextTransitFrom(int fromIndex) {
    final steps = widget.journey.steps;
    for (int i = fromIndex; i < steps.length; i++) {
      if (steps[i].mode == StepMode.transit) return steps[i];
    }
    return null;
  }

  static double _distM(double lat1, double lng1, double lat2, double lng2) {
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

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final padding = MediaQuery.of(context).padding;
    final steps = widget.journey.steps;
    final curStep = steps.isNotEmpty && _currentStepIndex < steps.length
        ? steps[_currentStepIndex]
        : null;
    final nextStep = _currentStepIndex + 1 < steps.length
        ? steps[_currentStepIndex + 1]
        : null;

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: MapWidget(
              key: ValueKey('tn_${widget.journey.departureTime}'),
              onMapCreated: _onMapCreated,
              // ignore: deprecated_member_use
              cameraOptions: CameraOptions(
                center: Point(
                  coordinates: Position(
                    widget.journey.polylinePoints.isNotEmpty
                        ? widget.journey.polylinePoints.first.$2
                        : -6.26,
                    widget.journey.polylinePoints.isNotEmpty
                        ? widget.journey.polylinePoints.first.$1
                        : 53.33,
                  ),
                ),
                zoom: 12.0,
              ),
              styleUri: MapboxStyles.STANDARD,
            ),
          ),

          // Back / stop button
          Positioned(
            top: padding.top + 8,
            left: 8,
            child: Material(
              color: _tracking ? const Color(0xFFE53935) : context.cardColor,
              borderRadius: BorderRadius.circular(50),
              elevation: 5,
              shadowColor: Colors.black38,
              child: InkWell(
                borderRadius: BorderRadius.circular(50),
                onTap:
                    _tracking ? _stopTracking : () => Navigator.pop(context),
                child: Padding(
                  padding: const EdgeInsets.all(11),
                  child: Icon(
                    _tracking
                        ? Icons.close_rounded
                        : Icons.arrow_back_ios_new_rounded,
                    size: 18,
                    color: _tracking ? Colors.white : context.textPrimary,
                  ),
                ),
              ),
            ),
          ),

          // Top instruction card (only while navigating)
          if (_tracking && curStep != null)
            Positioned(
              top: padding.top + 8,
              left: 54,
              right: 12,
              child: _InstructionCard(
                step: curStep,
                phase: _phase,
                nextTransit: _nextTransitFrom(_currentStepIndex + 1),
              ),
            ),

          // Destination header (preview mode)
          if (!_tracking)
            Positioned(
              top: padding.top + 8,
              left: 54,
              right: 12,
              child: Material(
                color: context.cardColor,
                borderRadius: BorderRadius.circular(14),
                elevation: 5,
                shadowColor: Colors.black26,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        widget.toLabel,
                        style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${widget.journey.totalDurationText}  ·  ${widget.journey.totalDistanceText}',
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Bottom panel
          Positioned(
            bottom: 0, left: 0, right: 0,
            child: Container(
              decoration: BoxDecoration(
                color: context.cardColor,
                borderRadius:
                    const BorderRadius.vertical(top: Radius.circular(22)),
                boxShadow: [
                  BoxShadow(
                      blurRadius: 24,
                      color: Colors.black.withValues(alpha: 0.15))
                ],
              ),
              child: _tracking
                  ? _ActiveHUD(
                      journey: widget.journey,
                      currentStepIndex: _currentStepIndex,
                      phase: _phase,
                      nextStep: nextStep,
                      journeyStart: _journeyStart,
                      safeBottom: padding.bottom,
                    )
                  : _StartPanel(
                      journey: widget.journey,
                      permDenied: _permDenied,
                      onStart: _startTracking,
                      safeBottom: padding.bottom,
                    ),
            ),
          ),
        ],
      ),
    );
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
    const r = 6371.0;
    final dLat = (maxLat - minLat) * math.pi / 180;
    final dLng = (maxLng - minLng) * math.pi / 180;
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(minLat * math.pi / 180) *
            math.cos(maxLat * math.pi / 180) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final d = r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    if (d < 1) return 13.5;
    if (d < 3) return 12.5;
    if (d < 6) return 11.5;
    if (d < 12) return 10.5;
    return 9.5;
  }
}

// ── Top instruction card ──────────────────────────────────────────────────────

class _InstructionCard extends StatelessWidget {
  final JourneyStep step;
  final _Phase phase;
  final JourneyStep? nextTransit;

  const _InstructionCard(
      {required this.step, required this.phase, required this.nextTransit});

  @override
  Widget build(BuildContext context) {
    switch (phase) {
      case _Phase.walkingToStop:
        return _card(
          color: const Color(0xFF37474F),
          icon: Icons.directions_walk_rounded,
          label: nextTransit?.departureStop != null
              ? 'Walk to ${nextTransit!.departureStop}'
              : step.instruction,
          sub: '${step.durationText}  ·  ${step.distanceText}',
          trailing: step.distanceText,
        );

      case _Phase.walkingToEnd:
        return _card(
          color: const Color(0xFF37474F),
          icon: Icons.directions_walk_rounded,
          label: 'Head to destination',
          sub: '${step.durationText}  ·  ${step.distanceText}',
          trailing: step.distanceText,
        );

      case _Phase.atStop:
        final transit = step.mode == StepMode.transit ? step : nextTransit;
        return _card(
          color: _vehicleColor(transit?.vehicleType ?? 'BUS'),
          iconWidget: transit?.lineName != null
              ? Text(transit!.lineName!,
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 14))
              : Icon(
                  _vehicleIcon(transit?.vehicleType ?? 'BUS'),
                  color: Colors.white,
                  size: 22),
          label: 'Board ${transit?.lineName ?? ''} at ${transit?.departureStop ?? ''}',
          sub: transit?.departureTime != null
              ? 'Departs ${transit!.departureTime}'
              : 'Ready to board',
          trailing: transit?.departureTime,
          trailingColor: Colors.white,
        );

      case _Phase.onTransit:
        return _card(
          color: _vehicleColor(step.vehicleType ?? 'BUS'),
          iconWidget: step.lineName != null
              ? Text(step.lineName!,
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 14))
              : Icon(_vehicleIcon(step.vehicleType ?? 'BUS'),
                  color: Colors.white, size: 22),
          label: 'Riding ${step.lineName ?? ''}  →  ${step.arrivalStop ?? ''}',
          sub: '${step.numStops ?? 0} stop${(step.numStops ?? 1) == 1 ? '' : 's'}  ·  ${step.durationText}',
          trailing: step.arrivalTime,
        );

      case _Phase.getOffSoon:
        return _card(
          color: const Color(0xFFE65100),
          icon: Icons.warning_amber_rounded,
          label: 'Get off at next stop',
          sub: step.arrivalStop ?? '',
          trailing: '🚨',
        );
    }
  }

  Widget _card({
    required Color color,
    IconData? icon,
    Widget? iconWidget,
    required String label,
    required String sub,
    String? trailing,
    Color? trailingColor,
  }) {
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(16),
      elevation: 10,
      shadowColor: Colors.black38,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: iconWidget ??
                    Icon(icon ?? Icons.directions_walk_rounded,
                        color: Colors.white, size: 22),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(sub,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(trailing,
                    style: TextStyle(
                      color: trailingColor ?? Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    )),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── Start panel ───────────────────────────────────────────────────────────────

class _StartPanel extends StatelessWidget {
  final JourneyResult journey;
  final bool permDenied;
  final VoidCallback onStart;
  final double safeBottom;

  const _StartPanel({
    required this.journey,
    required this.permDenied,
    required this.onStart,
    required this.safeBottom,
  });

  @override
  Widget build(BuildContext context) {
    final steps = journey.steps;
    final transitSteps =
        steps.where((s) => s.mode == StepMode.transit).toList();
    final firstWalk =
        steps.isNotEmpty && steps.first.mode == StepMode.walking
            ? steps.first
            : null;
    final firstTransit = transitSteps.isNotEmpty ? transitSteps.first : null;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, safeBottom + 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 36, height: 4,
            decoration: BoxDecoration(
              color: context.borderColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 16),

          // Duration + time row
          Row(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(journey.totalDurationText,
                      style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 28,
                          fontWeight: FontWeight.w800)),
                  Text(journey.totalDistanceText,
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 13)),
                ],
              ),
              const Spacer(),
              if (journey.departureTime != null && journey.arrivalTime != null)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text('${journey.departureTime} → ${journey.arrivalTime}',
                        style: TextStyle(
                            color: context.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600)),
                    Text('Depart now',
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 12)),
                  ],
                ),
            ],
          ),

          // Journey preview (first walk + all transit lines)
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.isDark
                  ? const Color(0xFF1E1E1E)
                  : const Color(0xFFF5F5F5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                if (firstWalk != null)
                  _PreviewRow(
                    icon: Icons.directions_walk_rounded,
                    color: context.textSecondary,
                    title: firstTransit?.departureStop != null
                        ? 'Walk to ${firstTransit!.departureStop}'
                        : firstWalk.instruction,
                    subtitle:
                        '${firstWalk.durationText}  ·  ${firstWalk.distanceText}',
                    trailing: null,
                  ),
                for (int i = 0; i < transitSteps.length; i++) ...[
                  if (firstWalk != null || i > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 11),
                      child: Row(children: [
                        Container(
                            width: 2, height: 14,
                            color: _vehicleColor(
                                transitSteps[i].vehicleType ?? 'BUS')
                                .withValues(alpha: 0.35)),
                      ]),
                    ),
                  _PreviewRow(
                    icon: _vehicleIcon(transitSteps[i].vehicleType ?? 'BUS'),
                    color: _vehicleColor(transitSteps[i].vehicleType ?? 'BUS'),
                    title: 'Take ${transitSteps[i].lineName ?? ''} at ${transitSteps[i].departureStop ?? ''}',
                    subtitle: '${transitSteps[i].numStops ?? 0} stops → ${transitSteps[i].arrivalStop ?? ''}',
                    trailing: transitSteps[i].departureTime,
                    trailingColor:
                        _vehicleColor(transitSteps[i].vehicleType ?? 'BUS'),
                  ),
                  // Transfer note between transit legs
                  if (i < transitSteps.length - 1)
                    Padding(
                      padding:
                          const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                      child: Row(
                        children: [
                          const SizedBox(width: 34),
                          Icon(Icons.swap_horiz_rounded,
                              size: 14, color: context.textSecondary),
                          const SizedBox(width: 6),
                          Text(
                            'Change at ${transitSteps[i].arrivalStop ?? ''}',
                            style: TextStyle(
                                color: context.textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),

          if (permDenied)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text('Location permission denied. Enable in Settings.',
                  style: TextStyle(
                      color: context.textSecondary, fontSize: 12),
                  textAlign: TextAlign.center),
            ),

          const SizedBox(height: 14),

          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: onStart,
              icon: const Icon(Icons.navigation_rounded,
                  color: Colors.white, size: 20),
              label: const Text('Start Journey',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700)),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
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

class _PreviewRow extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title, subtitle;
  final String? trailing;
  final Color? trailingColor;

  const _PreviewRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.trailingColor,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 13, color: color),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      color: context.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              Text(subtitle,
                  style:
                      TextStyle(color: context.textSecondary, fontSize: 11)),
            ],
          ),
        ),
        if (trailing != null)
          Text(trailing!,
              style: TextStyle(
                  color: trailingColor ?? context.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w700)),
      ],
    );
  }
}

// ── Active HUD ────────────────────────────────────────────────────────────────

class _ActiveHUD extends StatelessWidget {
  final JourneyResult journey;
  final int currentStepIndex;
  final _Phase phase;
  final JourneyStep? nextStep;
  final DateTime? journeyStart;
  final double safeBottom;

  const _ActiveHUD({
    required this.journey,
    required this.currentStepIndex,
    required this.phase,
    required this.nextStep,
    required this.journeyStart,
    required this.safeBottom,
  });

  @override
  Widget build(BuildContext context) {
    final elapsed = journeyStart != null
        ? DateTime.now().difference(journeyStart!).inSeconds
        : 0;
    final remaining = (journey.totalDurationSecs - elapsed)
        .clamp(0, journey.totalDurationSecs);
    final eta = DateTime.now().add(Duration(seconds: remaining));
    final etaH =
        eta.hour > 12 ? eta.hour - 12 : (eta.hour == 0 ? 12 : eta.hour);
    final etaMin = eta.minute.toString().padLeft(2, '0');
    final period = eta.hour >= 12 ? 'PM' : 'AM';
    final remMins = remaining ~/ 60;
    final steps = journey.steps;

    // Find if we're near a transfer point
    final curStep = currentStepIndex < steps.length
        ? steps[currentStepIndex]
        : null;
    final isTransfer = nextStep != null &&
        nextStep!.mode == StepMode.transit &&
        curStep?.mode == StepMode.transit;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 14, 20, safeBottom + 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Step dots
          _StepDots(steps: steps, currentIndex: currentStepIndex),
          const SizedBox(height: 14),

          // Time + ETA
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    remMins < 60
                        ? '$remMins min'
                        : '${remMins ~/ 60}h ${remMins % 60}m',
                    style: TextStyle(
                        color: context.textPrimary,
                        fontSize: 28,
                        fontWeight: FontWeight.w800),
                  ),
                  Text('Arriving $etaH:$etaMin $period',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 12)),
                ],
              ),
              const Spacer(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Step ${currentStepIndex + 1} of ${steps.length}',
                      style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w700)),
                  if (journey.arrivalTime != null)
                    Text('Arrives ${journey.arrivalTime}',
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 11)),
                ],
              ),
            ],
          ),

          // Transfer alert
          if (isTransfer) ...[
            const SizedBox(height: 10),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: const Color(0xFFFF6D00).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: const Color(0xFFFF6D00).withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.swap_horiz_rounded,
                      size: 18, color: Color(0xFFFF6D00)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Transfer at ${curStep?.arrivalStop ?? ''} — board ${nextStep!.lineName ?? ''} at ${nextStep!.departureTime ?? ''}',
                      style: const TextStyle(
                          color: Color(0xFFFF6D00),
                          fontSize: 12,
                          fontWeight: FontWeight.w600),
                      maxLines: 2,
                    ),
                  ),
                ],
              ),
            ),
          ]

          // Next step preview (non-transfer)
          else if (nextStep != null && !isTransfer) ...[
            const SizedBox(height: 10),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: context.isDark
                    ? const Color(0xFF1E1E1E)
                    : const Color(0xFFF5F5F5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(
                    nextStep!.mode == StepMode.transit
                        ? _vehicleIcon(nextStep!.vehicleType ?? 'BUS')
                        : Icons.directions_walk_rounded,
                    size: 15,
                    color: nextStep!.mode == StepMode.transit
                        ? _vehicleColor(nextStep!.vehicleType ?? 'BUS')
                        : context.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      nextStep!.mode == StepMode.transit
                          ? 'Next: ${nextStep!.lineName ?? ''} from ${nextStep!.departureStop ?? ''}'
                          : 'Next: Walk ${nextStep!.durationText}',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (nextStep!.mode == StepMode.transit &&
                      nextStep!.departureTime != null)
                    Text(nextStep!.departureTime!,
                        style: TextStyle(
                            color: _vehicleColor(
                                nextStep!.vehicleType ?? 'BUS'),
                            fontSize: 12,
                            fontWeight: FontWeight.w700)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Step progress dots ────────────────────────────────────────────────────────

class _StepDots extends StatelessWidget {
  final List<JourneyStep> steps;
  final int currentIndex;
  const _StepDots({required this.steps, required this.currentIndex});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (int i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(
                height: 2,
                color: i <= currentIndex
                    ? _dotColor(steps[i - 1])
                    : context.borderColor,
              ),
            ),
          _Dot(
              step: steps[i],
              active: i == currentIndex,
              done: i < currentIndex),
        ],
      ],
    );
  }

  static Color _dotColor(JourneyStep s) => s.mode == StepMode.transit
      ? _vehicleColor(s.vehicleType ?? 'BUS')
      : const Color(0xFF607D8B);
}

class _Dot extends StatelessWidget {
  final JourneyStep step;
  final bool active, done;
  const _Dot({required this.step, required this.active, required this.done});

  @override
  Widget build(BuildContext context) {
    final isTransit = step.mode == StepMode.transit;
    final color = isTransit
        ? _vehicleColor(step.vehicleType ?? 'BUS')
        : const Color(0xFF607D8B);

    if (active) {
      return Container(
        width: 28, height: 28,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Center(
          child: Icon(
            isTransit
                ? _vehicleIcon(step.vehicleType ?? 'BUS')
                : Icons.directions_walk_rounded,
            size: 14, color: Colors.white,
          ),
        ),
      );
    }
    if (done) {
      return Container(
        width: 16, height: 16,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: const Icon(Icons.check_rounded, size: 10, color: Colors.white),
      );
    }
    return Container(
      width: 14, height: 14,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: context.borderColor, width: 2),
      ),
    );
  }
}

// ── Shared helpers ────────────────────────────────────────────────────────────

IconData _vehicleIcon(String type) {
  switch (type.toUpperCase()) {
    case 'TRAM': return Icons.tram_rounded;
    case 'HEAVY_RAIL': return Icons.train_rounded;
    case 'SUBWAY': return Icons.subway_rounded;
    default: return Icons.directions_bus_rounded;
  }
}

Color _vehicleColor(String type) {
  switch (type.toUpperCase()) {
    case 'TRAM': return const Color(0xFF4CAF50);
    case 'HEAVY_RAIL': return const Color(0xFF2196F3);
    default: return const Color(0xFFFF6D00);
  }
}
