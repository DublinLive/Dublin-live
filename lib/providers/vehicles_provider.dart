import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_constants.dart';
import '../models/vehicle_position.dart';
import '../services/gtfs/gtfs_rt_service.dart';
import '../services/irish_rail_service.dart';
import '../services/luas_service.dart';

final vehiclesProvider =
    AsyncNotifierProvider<VehiclesNotifier, List<VehiclePosition>>(
  VehiclesNotifier.new,
);

class VehiclesNotifier extends AsyncNotifier<List<VehiclePosition>> {
  // Buses respect TFI's rate limit; DART + rail on Irish Rail's 30s cycle;
  // Luas uses the RPA forecasting API (refreshed every 45s to be conservative).
  Timer? _busTimer;
  Timer? _dartTimer;
  Timer? _railTimer;
  Timer? _luasTimer;

  List<VehiclePosition> _lastBuses = [];
  List<VehiclePosition> _lastDart = [];
  List<VehiclePosition> _lastRail = [];
  List<VehiclePosition> _lastLuas = [];

  @override
  Future<List<VehiclePosition>> build() async {
    ref.onDispose(() {
      _busTimer?.cancel();
      _dartTimer?.cancel();
      _railTimer?.cancel();
      _luasTimer?.cancel();
    });

    // Return empty immediately so the app shows without waiting for network.
    _fetchInitial();

    _busTimer = Timer.periodic(
      AppConstants.gtfsRefreshInterval,
      (_) => _refreshBuses(),
    );
    _dartTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _refreshDart(),
    );
    _railTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _refreshRail(),
    );
    _luasTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshLuas(),
    );

    return [];
  }

  Future<void> _fetchInitial() async {
    try {
      final results = await Future.wait([
        GtfsRtService.instance.fetchVehiclePositions(),
        IrishRailService.instance.fetchDartPositions(),
        IrishRailService.instance.fetchRailPositions(),
        LuasService.instance.fetchPositions(),
      ]);
      _lastBuses = results[0];
      _lastDart = results[1];
      _lastRail = results[2];
      _lastLuas = results[3];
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

  Future<void> _refreshRail() async {
    try {
      _lastRail = await IrishRailService.instance.fetchRailPositions();
      state = AsyncData(_merged());
    } catch (_) {}
  }

  Future<void> _refreshLuas() async {
    try {
      _lastLuas = await LuasService.instance.fetchPositions();
      state = AsyncData(_merged());
    } catch (_) {}
  }

  Future<void> refresh() async {
    final results = await Future.wait([
      GtfsRtService.instance.fetchVehiclePositions(),
      IrishRailService.instance.fetchDartPositions(),
      IrishRailService.instance.fetchRailPositions(),
      LuasService.instance.fetchPositions(),
    ]);
    _lastBuses = results[0];
    _lastDart = results[1];
    _lastRail = results[2];
    _lastLuas = results[3];
    state = AsyncData(_merged());
  }

  List<VehiclePosition> _merged() {
    final seen = <String>{};
    final merged = <VehiclePosition>[];
    for (final v in [..._lastBuses, ..._lastDart, ..._lastRail, ..._lastLuas]) {
      if (seen.add(v.vehicleId)) merged.add(v);
    }
    return merged;
  }
}
