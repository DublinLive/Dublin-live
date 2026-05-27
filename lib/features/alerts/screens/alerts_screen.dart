import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../models/route_type.dart';
import '../../../models/trip_update.dart';
import '../../../providers/alerts_provider.dart';

class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({super.key});

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  // null = show all types
  RouteType? _filterType;

  @override
  Widget build(BuildContext context) {
    final alertsAsync = ref.watch(alertsProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Service Alerts'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () => ref.read(alertsProvider.notifier).refresh(),
          ),
        ],
      ),
      body: Column(
        children: [
          _FilterBar(
            selected: _filterType,
            onChanged: (t) => setState(() => _filterType = t),
          ),
          Expanded(
            child: alertsAsync.when(
              data: (alerts) {
                final filtered = _filterType == null
                    ? alerts
                    : alerts.where((a) => a.type == _filterType).toList();
                return _AlertsList(
                  alerts: filtered,
                  allAlerts: alerts,
                  onRefresh: () => ref.read(alertsProvider.notifier).refresh(),
                );
              },
              loading: () => Center(
                child: CircularProgressIndicator(color: context.primaryColor),
              ),
              error: (_, _) => Center(
                child: Text('Could not load service alerts',
                    style: TextStyle(color: context.textSecondary)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Filter bar ──────────────────────────────────────────────────────────────

class _FilterBar extends StatelessWidget {
  final RouteType? selected;
  final ValueChanged<RouteType?> onChanged;

  const _FilterBar({required this.selected, required this.onChanged});

  static const _types = [
    (null, 'All', Icons.apps),
    (RouteType.bus, 'Bus', Icons.directions_bus),
    (RouteType.dart, 'DART', Icons.train),
    (RouteType.luasRed, 'Luas Red', Icons.tram),
    (RouteType.luasGreen, 'Luas Green', Icons.tram),
  ];

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        children: _types.map((entry) {
          final (type, label, icon) = entry;
          final active = selected == type;
          final color = type?.color ?? context.primaryColor;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GestureDetector(
              onTap: () => onChanged(type),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: active ? color : color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                      color: active
                          ? color
                          : color.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Icon(icon,
                        size: 14,
                        color:
                            active ? Colors.white : color),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      style: TextStyle(
                        color: active ? Colors.white : color,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

// ── List ────────────────────────────────────────────────────────────────────

class _AlertsList extends StatelessWidget {
  final List<RouteAlert> alerts;
  final List<RouteAlert> allAlerts; // for summary banner totals
  final Future<void> Function() onRefresh;

  const _AlertsList({
    required this.alerts,
    required this.allAlerts,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final delayed = alerts.where((a) => a.maxDelaySeconds >= 60).toList();
    final onTime = alerts.where((a) => a.maxDelaySeconds < 60).toList();

    return RefreshIndicator(
      color: context.primaryColor,
      onRefresh: onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: _SummaryBanner(
              delayedRoutes:
                  allAlerts.where((a) => a.maxDelaySeconds >= 60).length,
              totalRoutes: allAlerts.length,
            ),
          ),

          if (delayed.isNotEmpty) ...[
            const SliverToBoxAdapter(
              child: _SectionLabel(
                title: 'Disruptions',
                icon: Icons.warning_amber_rounded,
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (_, i) => _AlertCard(alert: delayed[i]),
                childCount: delayed.length,
              ),
            ),
          ],

          if (onTime.isNotEmpty) ...[
            const SliverToBoxAdapter(
              child: _SectionLabel(
                title: 'Good Service',
                icon: Icons.check_circle_outline,
              ),
            ),
            SliverList(
              delegate: SliverChildBuilderDelegate(
                (_, i) => _AlertCard(alert: onTime[i]),
                childCount: onTime.length,
              ),
            ),
          ],

          if (alerts.isEmpty)
            const SliverFillRemaining(child: _EmptyState()),

          const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
        ],
      ),
    );
  }
}

// ── Summary banner ──────────────────────────────────────────────────────────

class _SummaryBanner extends StatelessWidget {
  final int delayedRoutes;
  final int totalRoutes;

  const _SummaryBanner(
      {required this.delayedRoutes, required this.totalRoutes});

  @override
  Widget build(BuildContext context) {
    final hasDelays = delayedRoutes > 0;
    final color =
        hasDelays ? const Color(0xFFE53935) : AppColors.successColor;
    final t = DateTime.now();
    final now =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(
              hasDelays ? Icons.warning_amber_rounded : Icons.check_circle,
              color: color,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasDelays
                      ? '$delayedRoutes route${delayedRoutes > 1 ? 's' : ''} with delays'
                      : 'Good service on all routes',
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Monitoring $totalRoutes routes · Updated $now',
                  style:
                      TextStyle(color: context.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Section label ───────────────────────────────────────────────────────────

class _SectionLabel extends StatelessWidget {
  final String title;
  final IconData icon;

  const _SectionLabel({required this.title, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Row(
        children: [
          Icon(icon, size: 13, color: context.textSecondary),
          const SizedBox(width: 6),
          Text(
            title.toUpperCase(),
            style: TextStyle(
              color: context.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Alert card ──────────────────────────────────────────────────────────────

class _AlertCard extends StatelessWidget {
  final RouteAlert alert;

  const _AlertCard({required this.alert});

  @override
  Widget build(BuildContext context) {
    final level = alert.level;
    final label = alert.displayLabel;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: level.color, width: 4)),
        boxShadow: [
          BoxShadow(
            color: Colors.black
                .withValues(alpha: context.isDark ? 0.2 : 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            // Route badge
            Container(
              width: 54,
              height: 36,
              decoration: BoxDecoration(
                color: alert.type.color,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),

            const SizedBox(width: 12),

            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(alert.type.icon,
                          size: 13, color: context.textSecondary),
                      const SizedBox(width: 5),
                      Text(
                        alert.type.label,
                        style: TextStyle(
                          color: context.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    alert.affectedTrips > 0
                        ? '${alert.affectedTrips} of ${alert.totalTrips} trips delayed'
                        : '${alert.totalTrips} trips · on time',
                    style: TextStyle(
                      color: context.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(width: 8),

            // Delay badge
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: level.color.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: level.color.withValues(alpha: 0.3)),
              ),
              child: Text(
                level == AlertLevel.onTime
                    ? 'On Time'
                    : alert.maxDelayLabel,
                style: TextStyle(
                  color: level.color,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Empty state ─────────────────────────────────────────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.check_circle_outline,
              size: 64, color: AppColors.successColor),
          const SizedBox(height: 16),
          Text(
            'All systems running normally',
            style: TextStyle(
              color: context.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'No service disruptions detected',
            style:
                TextStyle(color: context.textSecondary, fontSize: 13),
          ),
        ],
      ),
    );
  }
}
