import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _kBalance = 'leap_balance';
const _kThreshold = 'leap_threshold';
const _kUpdatedAt = 'leap_updated_at';

class LeapCardState {
  final double? balance;
  final double alertThreshold;
  final DateTime? updatedAt;

  const LeapCardState({
    this.balance,
    this.alertThreshold = 5.0,
    this.updatedAt,
  });

  bool get isLow => balance != null && balance! < alertThreshold;
  bool get hasBalance => balance != null;

  LeapCardState copyWith({
    double? balance,
    double? alertThreshold,
    DateTime? updatedAt,
  }) =>
      LeapCardState(
        balance: balance ?? this.balance,
        alertThreshold: alertThreshold ?? this.alertThreshold,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

final leapCardProvider =
    StateNotifierProvider<LeapCardNotifier, LeapCardState>(
  (ref) => LeapCardNotifier(),
);

class LeapCardNotifier extends StateNotifier<LeapCardState> {
  LeapCardNotifier() : super(const LeapCardState()) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final balance = prefs.getDouble(_kBalance);
    final threshold = prefs.getDouble(_kThreshold) ?? 5.0;
    final ms = prefs.getInt(_kUpdatedAt);
    state = LeapCardState(
      balance: balance,
      alertThreshold: threshold,
      updatedAt: ms != null ? DateTime.fromMillisecondsSinceEpoch(ms) : null,
    );
  }

  Future<void> setBalance(double value) async {
    final now = DateTime.now();
    state = state.copyWith(balance: value, updatedAt: now);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kBalance, value);
    await prefs.setInt(_kUpdatedAt, now.millisecondsSinceEpoch);
  }

  Future<void> setThreshold(double value) async {
    state = state.copyWith(alertThreshold: value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kThreshold, value);
  }

  Future<void> clear() async {
    state = const LeapCardState();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kBalance);
    await prefs.remove(_kUpdatedAt);
  }
}
