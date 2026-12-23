import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_colors.dart';
import '../../core/utils/datetime_utils.dart';
import '../../core/widgets/qort_form_help.dart';

/// Mačo laikas ir vieta. Grąžina `matches` pakeitimus arba null, jei atšaukta.
Future<Map<String, dynamic>?> showMatchScheduleDialog(
  BuildContext context, {
  required Map<String, dynamic> match,
  required String Function(dynamic userId) nameOf,
  required String venueType,
  String? title,
}) {
    DateTime? selectedDate = match['scheduled_time'] != null
        ? DateTimeUtils.fromIso(match['scheduled_time'].toString())
        : null;
    TimeOfDay? selectedTime = selectedDate != null
        ? TimeOfDay.fromDateTime(selectedDate)
        : null;
    TextEditingController locationCtrl = TextEditingController(
      text: match['location_name']?.toString() ?? '',
    );
    TextEditingController venueCtrl = TextEditingController(
      text: match['venue_name']?.toString() ?? '',
    );

    var incomplete = false;

    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) {
          return QortFormDialog.shell(
            title: const Text(
              "Mačo laikas ir vieta",
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title ??
                        "${nameOf(match['player1_id'])} VS ${nameOf(match['player2_id'])}",
                    style: const TextStyle(
                      color: Colors.orange,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 15),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      "Data",
                      style: TextStyle(color: QortColors.textSecondary),
                    ),
                    subtitle: Text(
                      selectedDate != null
                          ? DateFormat('yyyy-MM-dd').format(selectedDate!)
                          : "Nepasirinkta",
                      style: const TextStyle(color: QortColors.textPrimary),
                    ),
                    trailing: const Icon(
                      LucideIcons.calendar,
                      color: Colors.blue,
                    ),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: selectedDate ?? DateTime.now(),
                        firstDate: DateTime(2000),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) setModalState(() => selectedDate = d);
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      "Laikas",
                      style: TextStyle(color: QortColors.textSecondary),
                    ),
                    subtitle: Text(
                      selectedTime != null
                          ? selectedTime!.format(context)
                          : "Nepasirinkta",
                      style: const TextStyle(color: QortColors.textPrimary),
                    ),
                    trailing: const Icon(LucideIcons.clock, color: Colors.blue),
                    onTap: () async {
                      final t = await showTimePicker(
                        context: context,
                        initialTime: selectedTime ?? TimeOfDay.now(),
                      );
                      if (t != null) setModalState(() => selectedTime = t);
                    },
                  ),
                  TextField(
                    controller: locationCtrl,
                    style: const TextStyle(color: QortColors.textPrimary),
                    decoration: const InputDecoration(
                      labelText: "Arena / Aikštynas",
                      labelStyle: TextStyle(color: QortColors.textSecondary),
                      enabledBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: QortColors.border),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.purpleAccent),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: venueCtrl,
                    style: const TextStyle(color: QortColors.textPrimary),
                    decoration: InputDecoration(
                      labelText: venueType,
                      labelStyle: const TextStyle(color: QortColors.textSecondary),
                      enabledBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: QortColors.border),
                      ),
                      focusedBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.orange),
                      ),
                    ),
                  ),
                  if (incomplete)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        "Pasirinkite ir datą, ir laiką.",
                        style: TextStyle(color: Colors.orange),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              QortFormDialog.cancelButton(ctx),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: Colors.blue),
                child: const Text(
                  "IŠSAUGOTI",
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: () {
                  if ((selectedDate == null) != (selectedTime == null)) {
                    setModalState(() => incomplete = true);
                    return;
                  }
                  String? isoTime;
                  if (selectedDate != null && selectedTime != null) {
                    isoTime = DateTimeUtils.toIsoUtc(
                      DateTime(
                        selectedDate!.year,
                        selectedDate!.month,
                        selectedDate!.day,
                        selectedTime!.hour,
                        selectedTime!.minute,
                      ),
                    );
                  }
                  Navigator.pop(ctx, <String, dynamic>{
                    'scheduled_time': isoTime,
                    'location_name': locationCtrl.text.trim(),
                    'venue_name': venueCtrl.text.trim(),
                  });
                },
              ),
            ],
          );
        },
      ),
    );
  }
