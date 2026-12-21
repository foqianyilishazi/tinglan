import 'package:flutter/material.dart';

import '../core/app_preferences.dart';
import '../core/l10n.dart';
import 'style.dart';
import 'tracks.dart';

/// Full-featured appearance customization page covering light/dark mode,
/// complete theme palettes, curated canvas tints, and custom HSL/Hex colors.
class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key, this.preferences});

  final AppPreferences? preferences;

  @override
  Widget build(BuildContext context) {
    final prefs = preferences ?? context.prefs;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = context.colors;
        final bg = prefs.backgroundColor;
        final isPresetBg =
            bg != null && backgroundPresets.any((p) => p.color == bg);
        final isCustomBg = bg != null && !isPresetBg;
        final lightPresets = backgroundPresets.where((p) => !p.dark).toList();
        final darkPresets = backgroundPresets.where((p) => p.dark).toList();

        void update(VoidCallback action) {
          try {
            action();
          } catch (_) {
            notice(context, l10n.prefSaveFailed);
          }
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(l10n.appearanceTitle),
            actions: [
              TextButton.icon(
                onPressed: () {
                  update(prefs.resetAppearance);
                  notice(context, l10n.appearanceResetDone);
                },
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: Text(l10n.reset),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _LivePreviewCard(prefs: prefs),
              const SizedBox(height: 20),
              _SectionTitle(l10n.themeModeTitle),
              const SizedBox(height: 10),
              SegmentedButton<ThemeMode>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: ThemeMode.system,
                    icon: const Icon(Icons.brightness_auto_rounded, size: 18),
                    label: Text(l10n.themeModeLabel(ThemeMode.system)),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    icon: const Icon(Icons.light_mode_rounded, size: 18),
                    label: Text(l10n.themeModeLabel(ThemeMode.light)),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    icon: const Icon(Icons.dark_mode_rounded, size: 18),
                    label: Text(l10n.themeModeLabel(ThemeMode.dark)),
                  ),
                ],
                selected: {prefs.themeMode},
                onSelectionChanged: (selection) {
                  if (selection.isEmpty) return;
                  update(() => prefs.setThemeMode(selection.first));
                },
              ),
              const SizedBox(height: 24),
              _SectionTitle(l10n.themePaletteTitle),
              const SizedBox(height: 10),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final preset in AppThemePreset.values)
                    _PaletteChip(
                      preset: preset,
                      label: l10n.themePresetLabel(preset),
                      selected: prefs.themePreset == preset,
                      onTap: () => update(() => prefs.setThemePreset(preset)),
                    ),
                ],
              ),
              const SizedBox(height: 24),
              _SectionTitle(l10n.themeBackgroundTitle),
              const SizedBox(height: 4),
              Text(
                l10n.themeBackgroundHint,
                style: context.type.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  _BackgroundSwatch(
                    label: l10n.defaultBackground,
                    color: colors.brightness == Brightness.dark
                        ? prefs.themePreset.darkSurface
                        : prefs.themePreset.lightSurface,
                    selected: bg == null,
                    isDefault: true,
                    onTap: () => update(() => prefs.setBackgroundColor(null)),
                  ),
                  _CustomColorTile(
                    label: l10n.customBackgroundColor,
                    color: isCustomBg ? bg : null,
                    selected: isCustomBg,
                    onTap: () async {
                      final picked = await showDialog<Color>(
                        context: context,
                        builder: (_) => _CustomBackgroundDialog(
                          initial: bg ?? colors.surface,
                        ),
                      );
                      if (picked != null && context.mounted) {
                        update(() => prefs.setBackgroundColor(picked));
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _SubLabel(l10n.lightCanvases),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final item in lightPresets)
                    _BackgroundSwatch(
                      label: l10n.backgroundPresetLabel(item.id),
                      color: item.color,
                      selected: bg == item.color,
                      onTap: () =>
                          update(() => prefs.setBackgroundColor(item.color)),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              _SubLabel(l10n.darkCanvases),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final item in darkPresets)
                    _BackgroundSwatch(
                      label: l10n.backgroundPresetLabel(item.id),
                      color: item.color,
                      selected: bg == item.color,
                      onTap: () =>
                          update(() => prefs.setBackgroundColor(item.color)),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              const Divider(),
              SwitchListTile.adaptive(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 4,
                ),
                secondary: const Icon(Icons.auto_awesome_rounded),
                title: Text(l10n.dynamicBackdropTitle),
                subtitle: Text(l10n.dynamicBackdropSubtitle),
                value: prefs.dynamicPlayerBackdrop,
                onChanged: (value) =>
                    update(() => prefs.setDynamicPlayerBackdrop(value)),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.type.titleSmall?.copyWith(fontWeight: FontWeight.w700),
  );
}

class _SubLabel extends StatelessWidget {
  const _SubLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.type.labelMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    ),
  );
}

class _LivePreviewCard extends StatelessWidget {
  const _LivePreviewCard({required this.prefs});

  final AppPreferences prefs;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.colors;
    final bgHex = formatHexColor(colors.surface);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                l10n.previewCardTitle,
                style: context.type.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${l10n.themePresetLabel(prefs.themePreset)} · $bgHex',
                  style: context.type.labelSmall?.copyWith(
                    color: colors.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Sleeve('preview-tinglan-wave', size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.previewTrackTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.previewTrackSubtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.type.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              CircleAvatar(
                radius: 20,
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                child: const Icon(Icons.play_arrow_rounded),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: 0.62,
              minHeight: 4,
              backgroundColor: colors.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation(colors.primary),
            ),
          ),
        ],
      ),
    );
  }
}

class _PaletteChip extends StatelessWidget {
  const _PaletteChip({
    required this.preset,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AppThemePreset preset;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dark = colors.brightness == Brightness.dark;
    final primary = dark ? preset.darkPrimary : preset.lightPrimary;
    final secondary = dark ? preset.darkSecondary : preset.lightSecondary;

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [primary, secondary],
                ),
              ),
              child: selected
                  ? Icon(
                      Icons.check_rounded,
                      size: 14,
                      color:
                          ThemeData.estimateBrightnessForColor(primary) ==
                              Brightness.dark
                          ? Colors.white
                          : const Color(0xff061633),
                    )
                  : null,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: context.type.bodyMedium?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? colors.onPrimaryContainer : colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackgroundSwatch extends StatelessWidget {
  const _BackgroundSwatch({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.isDefault = false,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final bool isDefault;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final onSwatch =
        ThemeData.estimateBrightnessForColor(color) == Brightness.dark
        ? Colors.white
        : const Color(0xff151721);

    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: onSwatch.withValues(alpha: 0.28),
                  width: 1,
                ),
              ),
              child: selected
                  ? Icon(Icons.check_rounded, size: 14, color: onSwatch)
                  : isDefault
                  ? Icon(Icons.auto_fix_high_rounded, size: 12, color: onSwatch)
                  : null,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: context.type.bodyMedium?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? colors.onPrimaryContainer : colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomColorTile extends StatelessWidget {
  const _CustomColorTile({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final display = color;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: display,
                gradient: display == null
                    ? const SweepGradient(
                        colors: [
                          Color(0xffe53935),
                          Color(0xfffdd835),
                          Color(0xff43a047),
                          Color(0xff1e88e5),
                          Color(0xff8e24aa),
                          Color(0xffe53935),
                        ],
                      )
                    : null,
                border: Border.all(color: colors.outlineVariant),
              ),
              child: const Icon(
                Icons.colorize_rounded,
                size: 13,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              display == null ? label : '$label · ${formatHexColor(display)}',
              style: context.type.bodyMedium?.copyWith(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? colors.onPrimaryContainer : colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CustomBackgroundDialog extends StatefulWidget {
  const _CustomBackgroundDialog({required this.initial});

  final Color initial;

  @override
  State<_CustomBackgroundDialog> createState() =>
      _CustomBackgroundDialogState();
}

class _CustomBackgroundDialogState extends State<_CustomBackgroundDialog> {
  late HSLColor _hsl;
  late TextEditingController _hexController;
  String? _error;

  @override
  void initState() {
    super.initState();
    _hsl = HSLColor.fromColor(widget.initial);
    _hexController = TextEditingController(
      text: formatHexColor(widget.initial),
    );
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  void _updateHsl(HSLColor next) {
    final color = next.toColor();
    setState(() {
      _hsl = next;
      _error = null;
      _hexController.value = TextEditingValue(
        text: formatHexColor(color),
        selection: TextSelection.collapsed(
          offset: formatHexColor(color).length,
        ),
      );
    });
  }

  void _onHexChanged(String raw) {
    final parsed = parseHexColor(raw);
    if (parsed == null) {
      setState(() => _error = context.l10n.invalidHexError);
      return;
    }
    setState(() {
      _hsl = HSLColor.fromColor(parsed);
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final current = _hsl.toColor();
    final isDark =
        ThemeData.estimateBrightnessForColor(current) == Brightness.dark;
    final previewInk = isDark
        ? const Color(0xfff2f7ff)
        : const Color(0xff151721);

    return AlertDialog(
      title: Text(l10n.customColorPickerTitle),
      scrollable: true,
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 76,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: current,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.colors.outlineVariant),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatHexColor(current),
                          style: context.type.titleMedium?.copyWith(
                            color: previewInk,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          l10n.themeModeLabel(
                            isDark ? ThemeMode.dark : ThemeMode.light,
                          ),
                          style: context.type.bodySmall?.copyWith(
                            color: previewInk.withValues(alpha: 0.78),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                    color: previewInk,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _hexController,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: InputDecoration(
                labelText: 'Hex',
                hintText: '#F6F1E9',
                errorText: _error,
                errorMaxLines: 2,
              ),
              onChanged: _onHexChanged,
            ),
            const SizedBox(height: 12),
            _SliderRow(
              label: l10n.hueLabel,
              valueLabel: '${_hsl.hue.round()}°',
              value: _hsl.hue,
              min: 0,
              max: 360,
              onChanged: (v) => _updateHsl(_hsl.withHue(v)),
            ),
            _SliderRow(
              label: l10n.saturationLabel,
              valueLabel: '${(_hsl.saturation * 100).round()}%',
              value: _hsl.saturation,
              min: 0,
              max: 1,
              onChanged: (v) => _updateHsl(_hsl.withSaturation(v)),
            ),
            _SliderRow(
              label: l10n.lightnessLabel,
              valueLabel: '${(_hsl.lightness * 100).round()}%',
              value: _hsl.lightness,
              min: 0,
              max: 1,
              onChanged: (v) => _updateHsl(_hsl.withLightness(v)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _error == null
              ? () => Navigator.pop(context, current)
              : null,
          child: Text(l10n.applyColor),
        ),
      ],
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        children: [
          Text(label, style: context.type.labelMedium),
          const Spacer(),
          Text(
            valueLabel,
            style: context.type.labelSmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      Slider(
        value: value.clamp(min, max),
        min: min,
        max: max,
        onChanged: onChanged,
      ),
    ],
  );
}
