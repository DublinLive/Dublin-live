import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../services/google_directions_service.dart';
import 'transit_navigation_screen.dart';

class JourneyResultScreen extends StatefulWidget {
  final double fromLat, fromLng, toLat, toLng;
  final String fromLabel, toLabel;
  // When provided, skip the API call and use this result directly.
  final JourneyResult? preloaded;

  const JourneyResultScreen({
    super.key,
    required this.fromLat,
    required this.fromLng,
    required this.toLat,
    required this.toLng,
    required this.fromLabel,
    required this.toLabel,
    this.preloaded,
  });

  @override
  State<JourneyResultScreen> createState() => _JourneyResultScreenState();
}

class _JourneyResultScreenState extends State<JourneyResultScreen> {
  MapboxMap? _map;
  PointAnnotationManager? _pinManager;
  PolylineAnnotationManager? _lineManager;

  JourneyResult? _journey;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.preloaded != null) {
      _journey = widget.preloaded;
      _loading = false;
    }
  }

  // ── Map ───────────────────────────────────────────────────────────────────

  Future<void> _onMapCreated(MapboxMap controller) async {
    _map = controller;

    final preset = context.isDark ? 'night' : 'day';
    await controller.style.setStyleImportConfigProperty(
        'basemap', 'lightPreset', preset);

    await controller.location.updateSettings(
      LocationComponentSettings(enabled: true, pulsingEnabled: true),
    );
    _lineManager =
        await controller.annotations.createPolylineAnnotationManager();
    _pinManager =
        await controller.annotations.createPointAnnotationManager();

    await _drawPlaceholder();

    if (_journey != null) await _drawOnMap(_journey!);
  }

  Future<void> _drawPlaceholder() async {
    await _lineManager?.create(PolylineAnnotationOptions(
      geometry: LineString(coordinates: [
        Position(widget.fromLng, widget.fromLat),
        Position(widget.toLng, widget.toLat),
      ]),
      lineColor: Colors.grey.toARGB32(),
      lineWidth: 2.0,
      lineOpacity: 0.5,
    ));
    await _addPins();
  }

  Future<void> _drawOnMap(JourneyResult journey) async {
    if (_lineManager == null) return;
    await _lineManager!.deleteAll();

    if (journey.polylinePoints.isNotEmpty) {
      await _lineManager!.create(PolylineAnnotationOptions(
        geometry: LineString(
          coordinates: journey.polylinePoints
              .map((p) => Position(p.$2, p.$1))
              .toList(),
        ),
        lineColor: AppColors.primary.toARGB32(),
        lineWidth: 4.0,
        lineOpacity: 0.9,
      ));
    }
    await _addPins();

    if (journey.polylinePoints.isNotEmpty && _map != null) {
      final lats = journey.polylinePoints.map((p) => p.$1);
      final lngs = journey.polylinePoints.map((p) => p.$2);
      final minLat = lats.reduce(math.min);
      final maxLat = lats.reduce(math.max);
      final minLng = lngs.reduce(math.min);
      final maxLng = lngs.reduce(math.max);
      await _map!.setCamera(CameraOptions(
        center: Point(
            coordinates: Position(
                (minLng + maxLng) / 2, (minLat + maxLat) / 2)),
        zoom: _zoomFor(minLat, minLng, maxLat, maxLng),
      ));
    }
  }

  Future<void> _addPins() async {
    if (_pinManager == null) return;
    await _pinManager!.deleteAll();
    final fromBytes = await _makePin(AppColors.primary);
    final toBytes = await _makePin(const Color(0xFFE53935));
    await _pinManager!.create(PointAnnotationOptions(
      geometry: Point(
          coordinates: Position(widget.fromLng, widget.fromLat)),
      image: fromBytes,
      iconSize: 1.0,
      iconAnchor: IconAnchor.CENTER,
    ));
    await _pinManager!.create(PointAnnotationOptions(
      geometry:
          Point(coordinates: Position(widget.toLng, widget.toLat)),
      image: toBytes,
      iconSize: 1.0,
      iconAnchor: IconAnchor.CENTER,
    ));
  }

  Future<Uint8List> _makePin(Color color) async {
    const s = 40.0;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawCircle(Offset(s / 2, s / 2), s / 2 - 2,
        Paint()..color = color);
    canvas.drawCircle(Offset(s / 2, s / 2), s / 2 - 7,
        Paint()..color = Colors.white);
    canvas.drawCircle(Offset(s / 2, s / 2), s / 2 - 12,
        Paint()..color = color);
    final img = await rec
        .endRecording()
        .toImage(s.toInt(), s.toInt());
    return (await img.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    const mapStyle = MapboxStyles.STANDARD;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.toLabel,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            Text('From ${widget.fromLabel}',
                style: TextStyle(
                    fontSize: 11, color: context.textSecondary)),
          ],
        ),
      ),
      body: Column(
        children: [
          // ── Map ────────────────────────────────────────────────────────
          SizedBox(
            height: 240,
            child: MapWidget(
              key: ValueKey('jr_${widget.fromLat}_${widget.toLat}'),
              onMapCreated: _onMapCreated,
              // ignore: deprecated_member_use
              cameraOptions: CameraOptions(
                center: Point(
                  coordinates: Position(
                    (widget.fromLng + widget.toLng) / 2,
                    (widget.fromLat + widget.toLat) / 2,
                  ),
                ),
                zoom: _zoomForDist(widget.fromLat, widget.fromLng,
                    widget.toLat, widget.toLng),
              ),
              styleUri: mapStyle,
            ),
          ),

          // ── Journey content ─────────────────────────────────────────────
          Expanded(
            child: _loading
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CircularProgressIndicator(
                            color: context.primaryColor, strokeWidth: 2),
                        const SizedBox(height: 16),
                        Text('Finding the best route…',
                            style: TextStyle(
                                color: context.textSecondary,
                                fontSize: 14)),
                      ],
                    ),
                  )
                : _error != null
                    ? _ErrorView(message: _error!)
                    : _JourneyView(
                        journey: _journey!,
                        fromLabel: widget.fromLabel,
                        toLabel: widget.toLabel,
                      ),
          ),
        ],
      ),
    );
  }

  static double _zoomForDist(
      double lat1, double lng1, double lat2, double lng2) {
    final d = _distKm(lat1, lng1, lat2, lng2);
    if (d < 1) return 14.0;
    if (d < 3) return 13.0;
    if (d < 6) return 12.0;
    if (d < 12) return 11.0;
    return 10.0;
  }

  static double _zoomFor(
      double minLat, double minLng, double maxLat, double maxLng) {
    return _zoomForDist(minLat, minLng, maxLat, maxLng) - 0.5;
  }

  static double _distKm(
      double lat1, double lng1, double lat2, double lng2) {
    const r = 6371.0;
    final dLat = _rad(lat2 - lat1);
    final dLng = _rad(lng2 - lng1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_rad(lat1)) *
            math.cos(_rad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  static double _rad(double d) => d * math.pi / 180;
}

// ── Journey view ──────────────────────────────────────────────────────────────

class _JourneyView extends StatelessWidget {
  final JourneyResult journey;
  final String fromLabel;
  final String toLabel;
  const _JourneyView({required this.journey, required this.fromLabel, required this.toLabel});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        // Summary banner
        Container(
          margin: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: context.primaryColor.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: context.primaryColor.withValues(alpha: 0.3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        journey.totalDurationText,
                        style: TextStyle(
                          color: context.textPrimary,
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        journey.totalDistanceText,
                        style: TextStyle(
                            color: context.textSecondary, fontSize: 13),
                      ),
                    ],
                  ),
                  const Spacer(),
                  if (journey.departureTime != null &&
                      journey.arrivalTime != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${journey.departureTime} → ${journey.arrivalTime}',
                          style: TextStyle(
                            color: context.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text('Depart now',
                            style: TextStyle(
                                color: context.textSecondary,
                                fontSize: 12)),
                      ],
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => TransitNavigationScreen(
                        journey: journey,
                        fromLabel: fromLabel,
                        toLabel: toLabel,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.navigation_rounded,
                      color: Colors.white, size: 18),
                  label: const Text(
                    'Start Journey',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                ),
              ),
            ],
          ),
        ),

        // Mode summary chips
        _ModeSummaryRow(steps: journey.steps),

        // Step-by-step
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            'STEP BY STEP',
            style: TextStyle(
              color: context.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
        ),

        ...journey.steps.asMap().entries.map((e) => _StepCard(
              step: e.value,
              isLast: e.key == journey.steps.length - 1,
            )),
      ],
    );
  }
}

// ── Mode summary row ──────────────────────────────────────────────────────────

class _ModeSummaryRow extends StatelessWidget {
  final List<JourneyStep> steps;
  const _ModeSummaryRow({required this.steps});

  @override
  Widget build(BuildContext context) {
    final transit =
        steps.where((s) => s.mode == StepMode.transit).toList();
    final walkMins = steps
            .where((s) => s.mode == StepMode.walking)
            .fold(0, (sum, s) => sum + s.durationSecs) ~/
        60;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          if (walkMins > 0)
            _ModeChip(
              icon: Icons.directions_walk_rounded,
              label: 'Walk $walkMins min',
              color: context.textSecondary,
            ),
          ...transit.map((s) => _ModeChip(
                icon: _vehicleIcon(s.vehicleType ?? 'BUS'),
                label: s.lineName ?? s.vehicleType ?? 'Transit',
                color: _vehicleColor(s.vehicleType ?? 'BUS'),
              )),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _ModeChip(
      {required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  color: color,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

// ── Step card ─────────────────────────────────────────────────────────────────

class _StepCard extends StatelessWidget {
  final JourneyStep step;
  final bool isLast;
  const _StepCard({required this.step, required this.isLast});

  @override
  Widget build(BuildContext context) {
    if (step.mode == StepMode.walking) {
      return _WalkStep(step: step, isLast: isLast);
    } else {
      return _TransitStep(step: step, isLast: isLast);
    }
  }
}

class _WalkStep extends StatelessWidget {
  final JourneyStep step;
  final bool isLast;
  const _WalkStep({required this.step, required this.isLast});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Timeline
            Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: context.cardColor,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.borderColor),
                  ),
                  child: Icon(Icons.directions_walk_rounded,
                      size: 16, color: context.textSecondary),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                        width: 2, color: context.borderColor),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            // Content
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(step.instruction,
                        style: TextStyle(
                            color: context.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text(
                      'Walk · ${step.durationText} · ${step.distanceText}',
                      style: TextStyle(
                          color: context.textSecondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TransitStep extends StatelessWidget {
  final JourneyStep step;
  final bool isLast;
  const _TransitStep({required this.step, required this.isLast});

  @override
  Widget build(BuildContext context) {
    final color = _vehicleColor(step.vehicleType ?? 'BUS');
    final icon = _vehicleIcon(step.vehicleType ?? 'BUS');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Timeline
            Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, size: 16, color: Colors.white),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(width: 2, color: color.withValues(alpha: 0.4)),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            // Content
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 16),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: color.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              step.lineName ?? '',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _vehicleLabel(step.vehicleType ?? 'BUS'),
                              style: TextStyle(
                                  color: color,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (step.departureTime != null)
                            Text(
                              step.departureTime!,
                              style: TextStyle(
                                  color: context.textSecondary,
                                  fontSize: 12),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _StopRow(
                        name: step.departureStop ?? '',
                        isStart: true,
                        color: color,
                      ),
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Row(
                          children: [
                            Container(
                                width: 2,
                                height: 20,
                                color:
                                    color.withValues(alpha: 0.4)),
                            const SizedBox(width: 8),
                            Text(
                              '${step.numStops ?? 0} stop${(step.numStops ?? 0) == 1 ? '' : 's'} · ${step.durationText}',
                              style: TextStyle(
                                  color: context.textSecondary,
                                  fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      _StopRow(
                        name: step.arrivalStop ?? '',
                        isStart: false,
                        color: color,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StopRow extends StatelessWidget {
  final String name;
  final bool isStart;
  final Color color;
  const _StopRow(
      {required this.name, required this.isStart, required this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: isStart ? color : Colors.transparent,
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 2),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            name,
            style: TextStyle(
              color: context.textPrimary,
              fontSize: 13,
              fontWeight:
                  isStart ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ],
    );
  }
}

// ── Error view ────────────────────────────────────────────────────────────────

class _ErrorView extends StatelessWidget {
  final String message;
  const _ErrorView({required this.message});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.directions_off_rounded,
                size: 48, color: context.textSecondary),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: context.textSecondary, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

IconData _vehicleIcon(String type) {
  switch (type.toUpperCase()) {
    case 'TRAM':
    case 'METRO_RAIL':
      return Icons.tram_rounded;
    case 'HEAVY_RAIL':
    case 'COMMUTER_TRAIN':
    case 'HIGH_SPEED_TRAIN':
      return Icons.train_rounded;
    case 'SUBWAY':
      return Icons.subway_rounded;
    default:
      return Icons.directions_bus_rounded;
  }
}

Color _vehicleColor(String type) {
  switch (type.toUpperCase()) {
    case 'TRAM':
    case 'METRO_RAIL':
      return const Color(0xFF4CAF50);
    case 'HEAVY_RAIL':
    case 'COMMUTER_TRAIN':
    case 'HIGH_SPEED_TRAIN':
      return const Color(0xFF2196F3);
    default:
      return const Color(0xFFFF6D00);
  }
}

String _vehicleLabel(String type) {
  switch (type.toUpperCase()) {
    case 'TRAM':
    case 'METRO_RAIL':
      return 'Luas';
    case 'HEAVY_RAIL':
    case 'COMMUTER_TRAIN':
      return 'DART / Rail';
    default:
      return 'Bus';
  }
}
