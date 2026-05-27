import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/supabase/auth_service.dart';

/// Emits the current [User] whenever auth state changes (null = signed out).
final authStateProvider = StreamProvider<User?>((ref) {
  return AuthService.instance.authStateChanges.map((event) => event.session?.user);
});

/// Convenience provider — true when a user is signed in.
final isLoggedInProvider = Provider<bool>((ref) {
  return ref.watch(authStateProvider).valueOrNull != null;
});
