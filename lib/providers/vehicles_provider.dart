import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_constants.dart';
import '../models/vehicle_position.dart';
import '../services/gtfs/gtfs_rt_service.dart';
import '../services/irish_rail_service.dart';

final vehiclesProvider =
    AsyncNotifierProvider<VehiclesNotifier, List<VehiclePosition>>(
  VehiclesNotifier.new,
);

class VehiclesNotifier extends AsyncNotifier<List<VehiclePosition>> {
  // Buses respect TFI's rate limit; DART can refresh much faster.
  Timer? _busTimer;
  Timer? _dartTimer;

  List<VehiclePosition> _lastBuses = [];
  List<VehiclePosition> _lastDart = [];

  @override
  Future<List<VehiclePosition>> build() async {
    ref.onDispose(() {
      _busTimer?.cancel();
      _dartTimer?.cancel();
    });

    // Return empty immediately so the app shows without waiting for network.
    // Background fetch populates data within a few seconds.
    _fetchInitial();

    _busTimer = Timer.periodic(
      AppConstants.gtfsRefreshInterval,
      (_) => _refreshBuses(),
    );
    _dartTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshDart(),
    );

    return [];
  }

  Future<void> _fetchInitial() async {
    try {
      final results = await Future.wait([
        GtfsRtService.instance.fetchVehiclePositions(),
        IrishRailService.instance.fetchDartPositions(),
      ]);
      _lastBuses = results[0];
      _lastDart = results[1];
      state = AsyncData(_merged());
    } catch (_) {}
  }

  Future<void> _refreshBuses() async {
    try {
      _lastBuses = await GtfsRtService.instance.fetchVehiclePositions();
      state = AsyncData(_merged());
    } catch (_) {}
  }

  Future<void> _refreshDart() async {
    try {
      _lastDart = await IrishRailService.instance.fetchDartPositions();
      state = AsyncData(_merged());
    } catch (_) {}
  }

  Future<void> refresh() async {
    final results = await Future.wait([
      GtfsRtService.instance.fetchVehiclePositions(),
      IrishRailService.instance.fetchDartPositions(),
    ]);
    _lastBuses = results[0];
    _lastDart = results[1];
    state = AsyncData(_merged());
  }

  List<VehiclePosition> _merged() {
    final seen = <String>{};
    final merged = <VehiclePosition>[];
    for (final v in [..._lastBuses, ..._lastDart]) {
      if (seen.add(v.vehicleId)) merged.add(v);
    }
    return merged;
  }
}
