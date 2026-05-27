import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/poi.dart';
import '../services/overpass_service.dart';

class PoiState {
  final List<Poi> pois;
  final bool showGrocery;
  final bool showFuel;
  final bool loading;

  const PoiState({
    this.pois = const [],
    this.showGrocery = false,
    this.showFuel = false,
    this.loading = false,
  });

  bool get anyActive => showGrocery || showFuel;

  List<Poi> get visible => pois.where((p) {
        if (p.type == PoiType.grocery && showGrocery) return true;
        if (p.type == PoiType.fuel && showFuel) return true;
        return false;
      }).toList();

  PoiState copyWith({
    List<Poi>? pois,
    bool? showGrocery,
    bool? showFuel,
    bool? loading,
  }) =>
      PoiState(
        pois: pois ?? this.pois,
        showGrocery: showGrocery ?? this.showGrocery,
        showFuel: showFuel ?? this.showFuel,
        loading: loading ?? this.loading,
      );
}

final poiProvider = StateNotifierProvider<PoiNotifier, PoiState>(
  (ref) => PoiNotifier(),
);

class PoiNotifier extends StateNotifier<PoiState> {
  PoiNotifier() : super(const PoiState());

  Future<void> toggleGrocery(double lat, double lng) async {
    final next = !state.showGrocery;
    state = state.copyWith(showGrocery: next);
    if (next) await _fetch(lat, lng);
  }

  Future<void> toggleFuel(double lat, double lng) async {
    final next = !state.showFuel;
    state = state.copyWith(showFuel: next);
    if (next) await _fetch(lat, lng);
  }

  Future<void> refreshIfActive(double lat, double lng) async {
    if (state.anyActive) await _fetch(lat, lng);
  }

  Future<void> _fetch(double lat, double lng) async {
    state = state.copyWith(loading: true);
    final pois = await OverpassService.instance.fetchNearby(lat, lng);
    state = state.copyWith(pois: pois, loading: false);
  }

  void reset() {
    state = const PoiState();
    OverpassService.instance.clearCache();
  }
}
