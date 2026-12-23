import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_palette_extension.dart';
import '../../core/theme/qort_theme.dart';
import '../../core/widgets/qort_form_help.dart';

// Etapų nustatymų laukai: vienodi šablono lange ir etapo kortelėje.

/// Klausimas, paaiškinimas ir atsakymo laukas po juo.
class StageField extends StatelessWidget {
  const StageField({
    super.key,
    required this.label,
    required this.help,
    required this.child,
  });

  final String label;
  final String help;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QortFieldHelpLabel(
              label: label,
              help: help,
              labelStyle: TextStyle(
                color: context.qortPalette.textSecondary,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 4),
            child,
          ],
        ),
      );
}

class StageDropdown<T> extends StatelessWidget {
  const StageDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  /// null arba nesama tarp [options] — rodoma „Pasirinkite“.
  final T? value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      decoration: QortTheme.inputField(p),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: options.containsKey(value) ? value : null,
          hint: const Text('Pasirinkite'),
          isExpanded: true,
          dropdownColor: p.surface,
          style: TextStyle(color: p.textPrimary, fontSize: 15),
          items: [
            for (final e in options.entries)
              DropdownMenuItem(
                value: e.key,
                child: Text(e.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged == null
              ? null
              : (v) {
                  if (v != null) onChanged!(v);
                },
        ),
      ),
    );
  }
}

/// Skaičius su „−“ ir „+“: tinka bet koks dalyvių kiekis.
class StageNumber extends StatelessWidget {
  const StageNumber({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 1,
    this.max = 256,
  });

  final int value;
  final int min;
  final int max;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.qortPalette;
    Widget button(IconData icon, String tooltip, int next) => IconButton(
          tooltip: tooltip,
          icon: Icon(icon, size: 20),
          color: p.primary,
          onPressed: onChanged == null || next < min || next > max
              ? null
              : () => onChanged!(next),
        );
    return Container(
      decoration: QortTheme.inputField(p),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          button(LucideIcons.minus, 'Mažiau', value - 1),
          Text(
            '$value',
            style: TextStyle(
              color: p.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          button(LucideIcons.plus, 'Daugiau', value + 1),
        ],
      ),
    );
  }
}
