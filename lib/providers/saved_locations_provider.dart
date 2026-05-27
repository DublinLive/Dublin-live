import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kKey = 'saved_locations';

enum LocationSlot { home, work }

class SavedLocation {
  final String id; // 'home' | 'work' | custom uuid
  final String label;
  final String address;
  final double lat;
  final double lng;

  const SavedLocation({
    required this.id,
    required this.label,
    required this.address,
    required this.lat,
    required this.lng,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'address': address,
        'lat': lat,
        'lng': lng,
      };

  factory SavedLocation.fromJson(Map<String, dynamic> j) => SavedLocation(
        id: j['id'] as String,
        label: j['label'] as String,
        address: j['address'] as String,
        lat: (j['lat'] as num).toDouble(),
        lng: (j['lng'] as num).toDouble(),
      );

  SavedLocation copyWith({String? label, String? address, double? lat, double? lng}) =>
      SavedLocation(
        id: id,
        label: label ?? this.label,
        address: address ?? this.address,
        lat: lat ?? this.lat,
        lng: lng ?? this.lng,
      );
}

final savedLocationsProvider =
    StateNotifierProvider<SavedLocationsNotifier, List<SavedLocation>>(
  (ref) => SavedLocationsNotifier(),
);

class SavedLocationsNotifier extends StateNotifier<List<SavedLocation>> {
  SavedLocationsNotifier() : super(const []) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_kKey) ?? [];
    state = raw.map((s) => SavedLocation.fromJson(jsonDecode(s) as Map<String, dynamic>)).toList();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kKey, state.map((l) => jsonEncode(l.toJson())).toList());
  }

  SavedLocation? get home =>
      state.where((l) => l.id == 'home').firstOrNull;

  SavedLocation? get work =>
      state.where((l) => l.id == 'work').firstOrNull;

  List<SavedLocation> get custom =>
      state.where((l) => l.id != 'home' && l.id != 'work').toList();

  Future<void> setSlot(LocationSlot slot, SavedLocation location) async {
    final id = slot == LocationSlot.home ? 'home' : 'work';
    final next = [...state.where((l) => l.id != id), SavedLocation(
      id: id,
      label: slot == LocationSlot.home ? 'Home' : 'Work',
      address: location.address,
      lat: location.lat,
      lng: location.lng,
    )];
    state = next;
    await _persist();
  }

  Future<void> removeSlot(LocationSlot slot) async {
    final id = slot == LocationSlot.home ? 'home' : 'work';
    state = state.where((l) => l.id != id).toList();
    await _persist();
  }

  Future<void> addCustom(SavedLocation location) async {
    state = [...state, location];
    await _persist();
  }

  Future<void> remove(String id) async {
    state = state.where((l) => l.id != id).toList();
    await _persist();
  }
}
