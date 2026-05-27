import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kKey = 'favourite_routes';

final favouritesProvider =
    StateNotifierProvider<FavouritesNotifier, Set<String>>(
  (ref) => FavouritesNotifier(),
);

class FavouritesNotifier extends StateNotifier<Set<String>> {
  FavouritesNotifier() : super(const {}) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = (prefs.getStringList(_kKey) ?? []).toSet();
  }

  Future<void> toggle(String routeId) async {
    final next = {...state};
    if (!next.remove(routeId)) next.add(routeId);
    state = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kKey, state.toList());
  }
}
