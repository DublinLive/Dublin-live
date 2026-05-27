import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/theme_provider.dart';
import '../../../services/supabase/auth_service.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userAsync = ref.watch(authStateProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: ListView(
        children: [
          // ── Profile ─────────────────────────────────────────────────────
          userAsync.when(
            data: (user) => user != null
                ? _ProfileCard(email: user.email ?? '')
                : _GuestCard(onSignIn: () => context.push('/login')),
            loading: () => LinearProgressIndicator(color: context.primaryColor),
            error: (_, __) => const SizedBox.shrink(),
          ),

          const SizedBox(height: 8),

          // ── Premium upgrade ──────────────────────────────────────────────
          userAsync.maybeWhen(
            data: (user) => user == null
                ? const _PremiumCard()
                : const SizedBox.shrink(),
            orElse: () => const _PremiumCard(),
          ),

          // ── Data ────────────────────────────────────────────────────────
          const _SectionHeader('Live Data'),
          _SettingsTile(
            icon: Icons.refresh_rounded,
            title: 'Refresh interval',
            trailing: _Badge(
                '${AppConstants.gtfsRefreshInterval.inSeconds}s'),
          ),
          _SettingsTile(
            icon: Icons.satellite_alt_outlined,
            title: 'Data source',
            subtitle: 'Transport for Ireland GTFS-RT',
          ),
          _SettingsTile(
            icon: Icons.directions_bus_outlined,
            title: 'Coverage',
            subtitle: 'Dublin Bus · Bus Éireann · Go-Ahead Ireland',
          ),

          // ── Appearance ──────────────────────────────────────────────────
          const _SectionHeader('Appearance'),
          _ThemeTile(),

          // ── App ─────────────────────────────────────────────────────────
          const _SectionHeader('App'),
          _SettingsTile(
            icon: Icons.info_outline_rounded,
            title: 'Version',
            trailing: const _Badge('1.0.0'),
          ),
          _SettingsTile(
            icon: Icons.shield_outlined,
            title: 'Privacy policy',
            onTap: () {},
          ),
          _SettingsTile(
            icon: Icons.description_outlined,
            title: 'Terms of service',
            onTap: () {},
          ),

          // ── Sign out ─────────────────────────────────────────────────────
          if (userAsync.valueOrNull != null) ...[
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.logout_rounded,
                    color: AppColors.errorColor),
                label: const Text(
                  'Sign out',
                  style: TextStyle(color: AppColors.errorColor),
                ),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.errorColor),
                  minimumSize: const Size(double.infinity, 48),
                ),
                onPressed: () async => AuthService.instance.signOut(),
              ),
            ),
          ],
          const SizedBox(height: 32),
        ],
      ),
    );
  }
}

// ── Profile card ────────────────────────────────────────────────────────────

class _ProfileCard extends StatelessWidget {
  final String email;
  const _ProfileCard({required this.email});

  @override
  Widget build(BuildContext context) {
    final initial = email.isNotEmpty ? email[0].toUpperCase() : '?';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: AppColors.primary,
            child: Text(
              initial,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 22,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  email,
                  style: TextStyle(
                    color: context.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: context.primaryColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Free plan',
                    style: TextStyle(
                      color: context.primaryColor,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Guest card ──────────────────────────────────────────────────────────────

class _GuestCard extends StatelessWidget {
  final VoidCallback onSignIn;
  const _GuestCard({required this.onSignIn});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.borderColor),
      ),
      child: Row(
        children: [
          CircleAvatar(
            radius: 28,
            backgroundColor: context.borderColor,
            child: Icon(Icons.person_outline_rounded,
                color: context.textSecondary, size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Browsing as guest',
                  style: TextStyle(
                    color: context.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Sign in to sync your favourites',
                  style: TextStyle(
                      color: context.textSecondary, fontSize: 12),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: onSignIn,
            child: const Text('Sign in'),
          ),
        ],
      ),
    );
  }
}

// ── Premium card ────────────────────────────────────────────────────────────

class _PremiumCard extends StatelessWidget {
  const _PremiumCard();

  static const _features = [
    (Icons.block_rounded, 'No ads — ever'),
    (Icons.notifications_active_outlined, 'Delay push notifications'),
    (Icons.star_outline_rounded, 'Favourite routes'),
    (Icons.history_rounded, 'Journey history'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [
            Color(0xFF003D7A),
            Color(0xFF1565C0),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.workspace_premium_rounded,
                    color: Color(0xFFFDD835), size: 22),
                const SizedBox(width: 8),
                const Text(
                  'Dublin Live Premium',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                  ),
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    '€2.99 / mo',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ..._features.map(
              (f) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Icon(f.$1, size: 15, color: Colors.white70),
                    const SizedBox(width: 8),
                    Text(
                      f.$2,
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                onPressed: () {
                  // TODO: launch in-app purchase
                },
                child: const Text(
                  'Upgrade to Premium',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Shared helpers ──────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: context.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  const _SettingsTile({
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon, color: context.textSecondary, size: 22),
      title: Text(title, style: TextStyle(color: context.textPrimary)),
      subtitle: subtitle != null
          ? Text(subtitle!,
              style: TextStyle(
                  color: context.textSecondary, fontSize: 12))
          : null,
      trailing: trailing ??
          (onTap != null
              ? Icon(Icons.chevron_right, color: context.textSecondary)
              : null),
      onTap: onTap,
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;
  const _Badge(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: context.cardColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: context.borderColor),
      ),
      child: Text(
        text,
        style: TextStyle(color: context.textSecondary, fontSize: 12),
      ),
    );
  }
}

// ── Theme tile ───────────────────────────────────────────────────────────────

class _ThemeTile extends ConsumerWidget {
  const _ThemeTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.brightness_6_outlined,
                  size: 20,
                  color: context.textSecondary),
              const SizedBox(width: 14),
              Text('Appearance',
                  style: TextStyle(
                      fontSize: 15,
                      color: context.textPrimary)),
            ],
          ),
          const SizedBox(height: 10),
          SegmentedButton<ThemeMode>(
            segments: const [
              ButtonSegment(
                  value: ThemeMode.light,
                  icon: Icon(Icons.light_mode_outlined),
                  label: Text('Light')),
              ButtonSegment(
                  value: ThemeMode.system,
                  icon: Icon(Icons.brightness_auto_outlined),
                  label: Text('Auto')),
              ButtonSegment(
                  value: ThemeMode.dark,
                  icon: Icon(Icons.dark_mode_outlined),
                  label: Text('Dark')),
            ],
            selected: {mode},
            onSelectionChanged: (val) =>
                ref.read(themeModeProvider.notifier).setMode(val.first),
            style: ButtonStyle(
              shape: WidgetStateProperty.all(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
