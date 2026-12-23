import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:sporto_projektas/core/push/push_client.dart';
import 'package:sporto_projektas/core/push/push_enable_card.dart';
import 'package:sporto_projektas/core/widgets/qort_live_scaffold.dart';
import 'package:sporto_projektas/features/profile/user_model.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets('įjungus pranešimus turinys lieka vietoje ir galima grįžti',
      (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () => Navigator.push(
            c,
            MaterialPageRoute(
              builder: (_) => QortLiveScaffold(
                showBack: true,
                mode: AppMode.competition,
                title: 'Pranešimai',
                child: Column(
                  children: [
                    PushEnableCard(
                      loadState: () async => PushState.off,
                      enable: () async => PushState.on,
                    ),
                    const Text('Tuščia'),
                  ],
                ),
              ),
            ),
          ),
          child: const Text('varpelis'),
        ),
      ),
    ));
    await t.tap(find.text('varpelis'));
    await t.pumpAndSettle();
    expect(t.getCenter(find.text('Tuščia')).dx, 195);
    await t.tap(find.text('Įjungti'));
    await t.pumpAndSettle();
    expect(find.text('Įjungti'), findsNothing);
    expect(t.getCenter(find.text('Tuščia')).dx, 195);

    await t.tap(find.byTooltip('Atgal'));
    await t.pumpAndSettle();
    expect(find.text('varpelis'), findsOneWidget);
  });
}
