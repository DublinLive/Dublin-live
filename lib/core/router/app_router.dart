import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../features/alerts/screens/alerts_screen.dart';
import '../../features/auth/screens/login_screen.dart';
import '../../features/auth/screens/splash_screen.dart';
import '../../features/map/screens/map_screen.dart';
import '../../features/routes/screens/journey_planner_screen.dart';
import '../../features/routes/screens/route_detail_screen.dart';
import '../../features/routes/screens/routes_screen.dart';
import '../../features/saved/screens/saved_screen.dart';
import '../../features/settings/screens/settings_screen.dart';
import '../../features/shell/shell_screen.dart';

final appRouter = GoRouter(
  initialLocation: '/splash',
  routes: [
    GoRoute(
      path: '/splash',
      builder: (context, state) => const SplashScreen(),
    ),
    GoRoute(
      path: '/login',
      builder: (context, state) => const LoginScreen(),
    ),
    StatefulShellRoute.indexedStack(
      builder: (context, state, shell) => ShellScreen(navigationShell: shell),
      branches: [
        // 0 — Live Map
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/map',
              builder: (context, state) => const MapScreen(),
            ),
          ],
        ),
        // 1 — Routes
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/routes',
              builder: (context, state) => const RoutesScreen(),
              routes: [
                GoRoute(
                  path: ':routeId',
                  builder: (context, state) => RouteDetailScreen(
                    routeId: state.pathParameters['routeId']!,
                  ),
                  routes: [
                    GoRoute(
                      path: 'journey',
                      builder: (context, state) => JourneyPlannerScreen(
                        routeId: state.pathParameters['routeId']!,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
        // 2 — Saved
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/saved',
              builder: (context, state) => const SavedScreen(),
            ),
          ],
        ),
        // 3 — Alerts
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/alerts',
              builder: (context, state) => const AlertsScreen(),
            ),
          ],
        ),
        // 4 — Account
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/settings',
              builder: (context, state) => const SettingsScreen(),
            ),
          ],
        ),
      ],
    ),
  ],
  errorBuilder: (context, state) => _ErrorPage(state.error.toString()),
);

class _ErrorPage extends StatelessWidget {
  final String message;
  const _ErrorPage(this.message);

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: Center(child: Text('Page not found: $message')));
  }
}
