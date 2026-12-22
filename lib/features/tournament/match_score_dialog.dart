import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../core/theme/qort_colors.dart';
import '../../core/theme/qort_mode_colors.dart';
import '../../core/widgets/qort_form_help.dart';

/// Laimėti setai ir jų eilutė, pvz. „6:4, 7:6 (5)“.
typedef MatchScore = ({int p1, int p2, String sets});

/// Rezultato įvedimas setais. Grąžina null, jei atšaukta.
Future<MatchScore?> showMatchScoreDialog(
  BuildContext context, {
  required String p1Name,
  required String p2Name,
  bool isAdminOverride = false,
}) {

    List<Map<String, TextEditingController>> sets = [
      {
        'p1': TextEditingController(),
        'p2': TextEditingController(),
        'tb': TextEditingController(),
      },
    ];

    return showDialog<MatchScore>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setStateDialog) {
          return QortFormDialog.shell(
            title: Center(
              child: Text(
                isAdminOverride ? "ADMIN KOREGAVIMAS" : "ĮVESTI REZULTATĄ",
                style: GoogleFonts.bebasNeue(fontSize: 24),
              ),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const QortHelpBanner(
                    title: 'Rezultato įvedimas',
                    bullets: QortFormHelpTexts.scoreEntry,
                    accentColor: QortModeColors.competition,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          p1Name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const Text("VS", style: TextStyle(color: QortColors.textSecondary)),
                      Expanded(
                        child: Text(
                          p2Name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  ...List.generate(sets.length, (i) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: 20,
                            child: Text(
                              "${i + 1}.",
                              style: const TextStyle(
                                color: QortColors.textSecondary,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          _scoreInputBox(sets[i]['p1']!),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 8),
                            child: Text(
                              ":",
                              style: TextStyle(color: QortColors.textSecondary),
                            ),
                          ),
                          _scoreInputBox(sets[i]['p2']!),
                          const SizedBox(width: 10),
                          _tbInputBox(sets[i]['tb']!),

                          if (i > 0)
                            IconButton(
                              icon: const Icon(
                                LucideIcons.minusCircle,
                                color: Colors.red,
                                size: 18,
                              ),
                              onPressed: () =>
                                  setStateDialog(() => sets.removeAt(i)),
                            )
                          else
                            const SizedBox(width: 48),
                        ],
                      ),
                    );
                  }),

                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: () => setStateDialog(() {
                      sets.add({
                        'p1': TextEditingController(),
                        'p2': TextEditingController(),
                        'tb': TextEditingController(),
                      });
                    }),
                    icon: const Icon(
                      LucideIcons.plus,
                      color: Colors.blue,
                      size: 16,
                    ),
                    label: const Text(
                      "Pridėti",
                      style: TextStyle(color: Colors.blue),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              QortFormDialog.cancelButton(context),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: isAdminOverride
                      ? Colors.red
                      : QortModeColors.competition,
                ),
                onPressed: () {
                  int p1SetsWon = 0;
                  int p2SetsWon = 0;
                  List<String> formattedSets = [];

                  for (var s in sets) {
                    String v1 = s['p1']!.text.trim();
                    String v2 = s['p2']!.text.trim();
                    String tb = s['tb']!.text.trim();

                    if (v1.isEmpty && v2.isEmpty) continue;

                    int i1 = int.tryParse(v1) ?? 0;
                    int i2 = int.tryParse(v2) ?? 0;

                    if (i1 > i2) {
                      p1SetsWon++;
                    } else if (i2 > i1)
                      p2SetsWon++;

                    String setString = "$v1:$v2";
                    if (tb.isNotEmpty) {
                      setString += " ($tb)";
                    }
                    formattedSets.add(setString);
                  }

                  String finalScoreStr = formattedSets.join(", ");

                  // Tuščias langas nėra rezultatas 0:0.
                  if (formattedSets.isEmpty) return;
                  Navigator.pop(context, (
                    p1: p1SetsWon,
                    p2: p2SetsWon,
                    sets: finalScoreStr,
                  ));
                },
                child: Text(
                  isAdminOverride ? "PATVIRTINTI (ADMIN)" : "PATEIKTI",
                  style: const TextStyle(color: QortColors.textPrimary),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _scoreInputBox(TextEditingController ctrl) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: QortColors.border),
      ),
      child: TextField(
        controller: ctrl,
        keyboardType: TextInputType.number,
        textAlign: TextAlign.center,
        style: GoogleFonts.bebasNeue(color: QortColors.textPrimary, fontSize: 18),
        decoration: const InputDecoration(
          border: InputBorder.none,
          contentPadding: EdgeInsets.only(bottom: 12),
        ),
      ),
    );
  }

  Widget _tbInputBox(TextEditingController ctrl) {
    return Container(
      width: 60,
      height: 30,
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.05),
        borderRadius: BorderRadius.circular(6),
      ),
      child: TextField(
        controller: ctrl,
        keyboardType: TextInputType.text,
        textAlign: TextAlign.center,
        style: const TextStyle(color: Colors.orange, fontSize: 12),
        decoration: const InputDecoration(
          border: InputBorder.none,
          hintText: "Papildoma",
          hintStyle: TextStyle(fontSize: 10, color: QortColors.textSecondary),
          contentPadding: EdgeInsets.only(bottom: 14),
        ),
      ),
    );
  }
