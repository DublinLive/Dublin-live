import 'package:flutter/material.dart';

import '../../../models/route_type.dart';

class FilterBar extends StatelessWidget {
  final Set<RouteType> activeFilters;
  final void Function(Set<RouteType>) onFilterChanged;

  const FilterBar({
    super.key,
    required this.activeFilters,
    required this.onFilterChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: RouteType.values
              .where((t) => t != RouteType.unknown)
              .map((type) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _FilterChip(
                      type: type,
                      active: activeFilters.contains(type),
                      onTap: () => _toggle(type),
                    ),
                  ))
              .toList(),
        ),
      ),
    );
  }

  void _toggle(RouteType type) {
    final next = Set<RouteType>.from(activeFilters);
    if (next.contains(type)) {
      next.remove(type);
    } else {
      next.add(type);
    }
    onFilterChanged(next);
  }
}

class _FilterChip extends StatelessWidget {
  final RouteType type;
  final bool active;
  final VoidCallback onTap;

  const _FilterChip({
    required this.type,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? type.color.withValues(alpha: 0.85) : Colors.black54,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? type.color : Colors.white24,
            width: 1.2,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(type.icon, size: 14, color: Colors.white),
            const SizedBox(width: 5),
            Text(
              type.label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
