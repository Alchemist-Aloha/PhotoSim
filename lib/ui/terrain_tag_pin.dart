import 'package:flutter/material.dart';

/// Shared map/preview label; the bottom center anchors to the terrain point.
class TerrainTagPin extends StatelessWidget {
  const TerrainTagPin(this.name, {super.key, this.onTap});

  static const width = 160.0, height = 64.0;

  final String name;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final pin = Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Flexible(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.tertiaryContainer,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: colors.onTertiaryContainer,
                ),
              ),
            ),
          ),
        ),
        Icon(Icons.location_on, color: colors.tertiary),
      ],
    );
    return Align(
      alignment: Alignment.bottomCenter,
      child: onTap == null
          ? IgnorePointer(child: pin)
          : Semantics(
              label: 'Terrain tag: $name',
              button: true,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: onTap,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: pin,
                  ),
                ),
              ),
            ),
    );
  }
}
