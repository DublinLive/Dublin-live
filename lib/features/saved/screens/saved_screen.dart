import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

import 'package:geolocator/geolocator.dart' as geo;

import '../../../core/constants/app_colors.dart';
import '../../../core/theme/app_theme_ext.dart';
import '../../../models/route_type.dart';
import '../../../providers/favourites_provider.dart';
import '../../../providers/map_route_filter_provider.dart';
import '../../../providers/notification_prefs_provider.dart';
import '../../../providers/saved_locations_provider.dart';
import '../../../providers/vehicles_provider.dart';
import '../../routes/screens/journey_result_screen.dart';

// Extracts the display label from a TFI route ID like "1 G2 a 0" → "G2"
String _displayLabel(String routeId) {
  final parts = routeId.trim().split(RegExp(r'\s+'));
  return parts.length >= 2 ? parts[1] : parts[0];
}

class SavedScreen extends ConsumerWidget {
  const SavedScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final favourites = ref.watch(favouritesProvider);
    final notifEnabled = ref.watch(notificationPrefsProvider);
    ref.watch(savedLocationsProvider); // rebuild when locations change
    final notifier = ref.read(savedLocationsProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Saved')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          // ── My Locations ────────────────────────────────────────────────
          const _SectionHeader('MY LOCATIONS'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Material(
              color: context.cardColor,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: context.borderColor),
              ),
              clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                _LocationTile(
                  icon: Icons.home_rounded,
                  label: 'Home',
                  location: notifier.home,
                  onTap: notifier.home != null
                      ? () => _navigateTo(context, notifier.home!)
                      : () => _openLocationSearch(
                            context, ref,
                            slot: LocationSlot.home, title: 'Set Home',
                          ),
                  onEdit: () => _openLocationSearch(
                    context, ref,
                    slot: LocationSlot.home, title: 'Set Home',
                  ),
                  onClear: notifier.home != null
                      ? () => notifier.removeSlot(LocationSlot.home)
                      : null,
                ),
                Divider(color: context.borderColor, height: 1, indent: 52),
                _LocationTile(
                  icon: Icons.work_rounded,
                  label: 'Work',
                  location: notifier.work,
                  onTap: notifier.work != null
                      ? () => _navigateTo(context, notifier.work!)
                      : () => _openLocationSearch(
                            context, ref,
                            slot: LocationSlot.work, title: 'Set Work',
                          ),
                  onEdit: () => _openLocationSearch(
                    context, ref,
                    slot: LocationSlot.work, title: 'Set Work',
                  ),
                  onClear: notifier.work != null
                      ? () => notifier.removeSlot(LocationSlot.work)
                      : null,
                ),
                if (notifier.custom.isNotEmpty) ...[
                  Divider(color: context.borderColor, height: 1, indent: 52),
                  ...notifier.custom.map((loc) => Column(
                        children: [
                          _LocationTile(
                            icon: Icons.place_rounded,
                            label: loc.label,
                            location: loc,
                            onTap: () => _navigateTo(context, loc),
                            onClear: () => notifier.remove(loc.id),
                          ),
                          if (loc != notifier.custom.last)
                            Divider(
                                color: context.borderColor,
                                height: 1,
                                indent: 52),
                        ],
                      )),
                ],
                Divider(color: context.borderColor, height: 1, indent: 52),
                _AddLocationTile(
                  onTap: () => _openLocationSearch(
                    context,
                    ref,
                    slot: null,
                    title: 'Add Location',
                  ),
                ),
              ],
            ),
            ),
          ),

          // ── Starred Routes ──────────────────────────────────────────────
          const _SectionHeader('STARRED ROUTES'),
          if (favourites.isEmpty)
            const _EmptyHint(
              icon: Icons.star_outline_rounded,
              text: 'Tap ★ on any route to save it here',
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Material(
                color: context.cardColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: context.borderColor),
                ),
                clipBehavior: Clip.antiAlias,
              child: Consumer(
                builder: (context, ref, _) {
                  final vehiclesAsync = ref.watch(vehiclesProvider);
                  return vehiclesAsync.when(
                    data: (vehicles) {
                      final routeTypes = <String, RouteType>{};
                      for (final v in vehicles) {
                        routeTypes.putIfAbsent(v.routeId, () => v.routeType);
                      }
                      final ids = favourites.toList()..sort();
                      return Column(
                        children: ids.asMap().entries.map((entry) {
                          final id = entry.value;
                          final type = routeTypes[id];
                          final isLast = entry.key == ids.length - 1;
                          final label = _displayLabel(id);
                          return Column(
                            children: [
                              _StarredRouteTile(
                                routeId: id,
                                displayLabel: label,
                                routeType: type,
                                isNotifEnabled: notifEnabled.contains(label),
                                onNotifToggle: () => ref
                                    .read(notificationPrefsProvider.notifier)
                                    .toggle(label),
                                onTap: () => context.push(
                                    '/routes/${Uri.encodeComponent(id)}'),
                                onRemove: () => ref
                                    .read(favouritesProvider.notifier)
                                    .toggle(id),
                                onTrack: () {
                                  ref
                                      .read(mapRouteFilterProvider.notifier)
                                      .state = id;
                                  context.go('/map');
                                },
                              ),
                              if (!isLast)
                                Divider(
                                    color: context.borderColor,
                                    height: 1,
                                    indent: 52),
                            ],
                          );
                        }).toList(),
                      );
                    },
                    loading: () => Padding(
                      padding: const EdgeInsets.all(16),
                      child: CircularProgressIndicator(
                          color: context.primaryColor, strokeWidth: 2),
                    ),
                    error: (_, _) => const SizedBox.shrink(),
                  );
                },
              ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _navigateTo(BuildContext context, SavedLocation loc) async {
    var perm = await geo.Geolocator.checkPermission();
    if (perm == geo.LocationPermission.denied) {
      perm = await geo.Geolocator.requestPermission();
    }
    if (!context.mounted) return;
    if (perm == geo.LocationPermission.denied ||
        perm == geo.LocationPermission.deniedForever) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Location permission required')),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Row(children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          ),
          SizedBox(width: 12),
          Text('Getting your location…'),
        ]),
        duration: Duration(seconds: 15),
      ),
    );

    try {
      final pos = await geo.Geolocator.getCurrentPosition(
        locationSettings: const geo.LocationSettings(
          accuracy: geo.LocationAccuracy.high,
        ),
      ).timeout(const Duration(seconds: 8));

      if (!context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();

      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => JourneyResultScreen(
            fromLat: pos.latitude,
            fromLng: pos.longitude,
            toLat: loc.lat,
            toLng: loc.lng,
            fromLabel: 'My Location',
            toLabel: loc.label,
          ),
        ),
      );
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not get your location. Try again.')),
      );
    }
  }

  Future<void> _openLocationSearch(
    BuildContext context,
    WidgetRef ref, {
    required LocationSlot? slot,
    required String title,
  }) async {
    final result = await showModalBottomSheet<_PickedPlace>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _LocationSearchSheet(title: title),
    );
    if (result == null) return;

    final notifier = ref.read(savedLocationsProvider.notifier);
    if (slot != null) {
      await notifier.setSlot(
        slot,
        SavedLocation(
          id: slot == LocationSlot.home ? 'home' : 'work',
          label: slot == LocationSlot.home ? 'Home' : 'Work',
          address: result.name,
          lat: result.lat,
          lng: result.lng,
        ),
      );
    } else {
      if (!context.mounted) return;
      final label = await _askLabel(context);
      if (label == null || label.isEmpty) return;
      await notifier.addCustom(SavedLocation(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        label: label,
        address: result.name,
        lat: result.lat,
        lng: result.lng,
      ));
    }
  }

  Future<String?> _askLabel(BuildContext context) {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Location name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'e.g. Gym, Parents…',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}

// ── Location tile ────────────────────────────────────────────────────────────

class _LocationTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final SavedLocation? location;
  final VoidCallback? onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onClear;

  const _LocationTile({
    required this.icon,
    required this.label,
    required this.location,
    this.onTap,
    this.onEdit,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final isSet = location != null;
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: AppColors.primary.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: AppColors.primary, size: 18),
      ),
      title: Text(
        label,
        style: TextStyle(
            color: context.textPrimary,
            fontWeight: FontWeight.w500,
            fontSize: 14),
      ),
      subtitle: isSet
          ? Text(
              location!.address,
              style: TextStyle(
                  color: context.textSecondary, fontSize: 12),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            )
          : Text(
              'Add $label',
              style: TextStyle(
                  color: context.textSecondary, fontSize: 12),
            ),
      trailing: isSet
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.directions_rounded,
                    color: AppColors.primary, size: 18),
                if (onEdit != null)
                  IconButton(
                    icon: Icon(Icons.edit_rounded,
                        color: context.textSecondary, size: 16),
                    onPressed: onEdit,
                    tooltip: 'Change',
                    padding: const EdgeInsets.all(8),
                    constraints: const BoxConstraints(),
                  ),
                if (onClear != null)
                  IconButton(
                    icon: Icon(Icons.close_rounded,
                        color: context.textSecondary, size: 16),
                    onPressed: onClear,
                    tooltip: 'Remove',
                    padding: const EdgeInsets.all(8),
                    constraints: const BoxConstraints(),
                  ),
              ],
            )
          : Icon(Icons.add_circle_outline_rounded,
              color: context.textSecondary, size: 20),
    );
  }
}

class _AddLocationTile extends StatelessWidget {
  final VoidCallback onTap;
  const _AddLocationTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: context.borderColor,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(Icons.add_location_alt_outlined,
            color: context.textSecondary, size: 18),
      ),
      title: Text(
        'Add location',
        style: TextStyle(color: context.textSecondary, fontSize: 14),
      ),
      trailing: Icon(Icons.add_circle_outline_rounded,
          color: context.textSecondary, size: 20),
    );
  }
}

// ── Starred route tile ───────────────────────────────────────────────────────

class _StarredRouteTile extends StatelessWidget {
  final String routeId;
  final String displayLabel;
  final RouteType? routeType;
  final bool isNotifEnabled;
  final VoidCallback onNotifToggle;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final VoidCallback onTrack;

  const _StarredRouteTile({
    required this.routeId,
    required this.displayLabel,
    required this.routeType,
    required this.isNotifEnabled,
    required this.onNotifToggle,
    required this.onTap,
    required this.onRemove,
    required this.onTrack,
  });

  @override
  Widget build(BuildContext context) {
    final type = routeType ?? RouteType.bus;
    return ListTile(
      onTap: onTap,
      leading: Container(
        width: 44,
        height: 32,
        decoration: BoxDecoration(
          color: type.color,
          borderRadius: BorderRadius.circular(7),
        ),
        alignment: Alignment.center,
        child: Text(
          displayLabel.length > 5 ? displayLabel.substring(0, 5) : displayLabel,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
      title: Text(
        displayLabel,
        style: TextStyle(
            color: context.textPrimary, fontWeight: FontWeight.w600),
      ),
      subtitle: Row(
        children: [
          Icon(type.icon, size: 12, color: context.textSecondary),
          const SizedBox(width: 4),
          Text(type.label,
              style: TextStyle(
                  color: context.textSecondary, fontSize: 12)),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(
              Icons.map_rounded,
              color: AppColors.primary,
              size: 20,
            ),
            onPressed: onTrack,
            tooltip: 'Track on Live Map',
          ),
          IconButton(
            icon: Icon(
              isNotifEnabled
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_none_rounded,
              color: isNotifEnabled ? Colors.orange : context.textSecondary,
              size: 20,
            ),
            onPressed: onNotifToggle,
            tooltip: isNotifEnabled ? 'Disable alerts' : 'Enable alerts',
          ),
          IconButton(
            icon: const Icon(Icons.star_rounded,
                color: Colors.amber, size: 20),
            onPressed: onRemove,
            tooltip: 'Remove',
          ),
        ],
      ),
    );
  }
}

// ── Section header ───────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        title,
        style: TextStyle(
          color: context.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.0,
        ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  final IconData icon;
  final String text;
  const _EmptyHint({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.borderColor),
        ),
        child: Row(
          children: [
            Icon(icon, color: context.textSecondary, size: 22),
            const SizedBox(width: 12),
            Text(text,
                style: TextStyle(
                    color: context.textSecondary, fontSize: 13)),
          ],
        ),
      ),
    );
  }
}

// ── Location search bottom sheet ─────────────────────────────────────────────

class _PickedPlace {
  final String name;
  final double lat, lng;
  const _PickedPlace({required this.name, required this.lat, required this.lng});
}

class _LocationSearchSheet extends StatefulWidget {
  final String title;
  const _LocationSearchSheet({required this.title});

  @override
  State<_LocationSearchSheet> createState() => _LocationSearchSheetState();
}

class _LocationSearchSheetState extends State<_LocationSearchSheet> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<_PickedPlace> _results = [];
  bool _loading = false;

  @override
  void dispose() {
    _controller.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged(String q) {
    _debounce?.cancel();
    if (q.trim().length < 2) {
      setState(() => _results = []);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 400), () => _search(q.trim()));
  }

  Future<void> _search(String query) async {
    setState(() => _loading = true);
    try {
      final token = dotenv.env['MAPBOX_ACCESS_TOKEN'] ?? '';
      final uri = Uri.parse(
        'https://api.mapbox.com/geocoding/v5/mapbox.places/'
        '${Uri.encodeComponent(query)}.json'
        '?access_token=$token'
        '&country=ie'
        '&bbox=-6.8,53.0,-5.8,53.8'
        '&limit=6'
        '&types=address,place,poi,postcode',
      );
      final resp = await http.get(uri).timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (resp.statusCode == 200) {
        final body = jsonDecode(resp.body) as Map<String, dynamic>;
        final features =
            (body['features'] as List).cast<Map<String, dynamic>>();
        setState(() {
          _results = features.map((f) {
            final center = (f['center'] as List).cast<num>();
            return _PickedPlace(
              name: f['place_name'] as String,
              lat: center[1].toDouble(),
              lng: center[0].toDouble(),
            );
          }).toList();
          _loading = false;
        });
      } else {
        setState(() { _results = []; _loading = false; });
      }
    } catch (_) {
      if (mounted) setState(() { _results = []; _loading = false; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      builder: (_, scrollController) => Material(
        color: context.cardColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
        padding: EdgeInsets.only(bottom: bottom),
        child: Column(
          children: [
            // Handle
            Container(
              margin: const EdgeInsets.only(top: 12, bottom: 8),
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: context.borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Text(
                widget.title,
                style: TextStyle(
                  color: context.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            // Search field
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _controller,
                autofocus: true,
                onChanged: _onChanged,
                decoration: InputDecoration(
                  hintText: 'Address or Eircode…',
                  prefixIcon: Icon(Icons.search,
                      color: context.textSecondary),
                  suffixIcon: _loading
                      ? Padding(
                          padding: const EdgeInsets.all(12),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: context.primaryColor,
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Results
            Expanded(
              child: _results.isEmpty
                  ? Center(
                      child: Text(
                        _controller.text.length < 2
                            ? 'Start typing an address or Eircode'
                            : 'No results found',
                        style: TextStyle(color: context.textSecondary),
                        textAlign: TextAlign.center,
                      ),
                    )
                  : ListView.separated(
                      controller: scrollController,
                      itemCount: _results.length,
                      separatorBuilder: (_, i) => Divider(
                        color: context.borderColor,
                        height: 1,
                        indent: 52,
                      ),
                      itemBuilder: (_, i) {
                        final p = _results[i];
                        final parts = p.name.split(',');
                        return ListTile(
                          leading: Icon(Icons.location_on_outlined,
                              color: context.textSecondary, size: 20),
                          title: Text(
                            parts.first.trim(),
                            style: TextStyle(
                                color: context.textPrimary, fontSize: 14),
                          ),
                          subtitle: parts.length > 1
                              ? Text(
                                  parts.sublist(1).join(',').trim(),
                                  style: TextStyle(
                                      color: context.textSecondary,
                                      fontSize: 12),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              : null,
                          onTap: () => Navigator.pop(context, p),
                        );
                      },
                    ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
