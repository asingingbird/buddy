import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_levels_row.dart';
import 'package:buddy/features/providers/probe_text_field.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class EmptyModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(models: []);
}

void main() {
  for (final family in ['checkbox', 'levels', 'field']) {
    testWidgets(
      '$family probe Stop retains glyph center, target and cancellation action',
      (tester) async {
        final controller = TextEditingController();
        addTearDown(controller.dispose);
        var running = false;
        var probes = 0;
        var stops = 0;
        Widget control() => switch (family) {
          'checkbox' => CapabilityCheckRow(
            label: 'Vision',
            value: false,
            onChanged: (_) {},
            probing: running,
            onProbe: () async => probes++,
            onStop: () => stops++,
          ),
          'levels' => CapabilityLevelsRow(
            label: 'Thinking levels',
            onView: () {},
            probing: running,
            onProbe: () async => probes++,
            onStop: () => stops++,
          ),
          _ => ProbeTextField(
            controller: controller,
            label: 'Max output',
            hint: 'Provider default',
            probeLabel: 'Max output',
            probing: running,
            onProbe: () async => probes++,
            onStop: () => stops++,
          ),
        };
        Widget host() => l10nHost(
          SizedBox(width: 320, child: control()),
          scaffold: true,
          theme: l10nTheme(),
        );
        await tester.pumpWidget(host());
        final original = tester.getCenter(find.byIcon(AppIcons.connectivityOk));
        final button = find
            .ancestor(
              of: find.byIcon(AppIcons.connectivityOk),
              matching: find.byType(IconButton),
            )
            .first;
        final target = tester.getSize(button);
        await tester.tap(button);
        expect(probes, 1);
        running = true;
        await tester.pumpWidget(host());
        final stop = find.byType(CircleStopButton);
        expect(tester.getCenter(find.byType(StopGlyph)), original);
        expect(tester.getSize(stop), target);
        expect(tester.widget<CircleStopButton>(stop).ringDiameter, 18);
        await tester.tap(findTooltip('Stop'));
        expect(stops, 1);
        expect(probes, 1);
      },
    );
  }
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final caller in ['/chat', '/draw']) {
      testWidgets(
        'empty picker setup closes sheet and returns to $caller ($locale)',
        (tester) async {
          final scope = ProviderContainer(
            overrides: [
              providersControllerProvider.overrideWith(EmptyModels.new),
            ],
          );
          addTearDown(scope.dispose);
          await scope.read(providersControllerProvider.future);
          var selections = 0;
          final router = GoRouter(
            initialLocation: caller,
            routes: [
              for (final path in ['/chat', '/draw'])
                GoRoute(
                  path: path,
                  builder: (context, state) => Scaffold(
                    body: ElevatedButton(
                      onPressed: () => showAppPickerSheet<void>(
                        context: context,
                        builder: (_) => ModelPickerSheet(
                          currentRef: '',
                          onSelected: (_) => selections++,
                        ),
                      ),
                      child: Text('Open $path'),
                    ),
                  ),
                ),
              GoRoute(
                path: '/settings/providers',
                builder: (context, state) => Scaffold(
                  appBar: AppBar(title: const Text('Setup destination')),
                ),
              ),
            ],
          );
          addTearDown(router.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: scope,
              child: l10nRouterHost(router, locale: locale),
            ),
          );
          await tester.tap(find.text('Open $caller'));
          await tester.pumpAndSettle();
          final l10n = await AppLocalizations.delegate.load(locale);
          expect(find.text(l10n.modelNone), findsOneWidget);
          await tester.tap(
            find.widgetWithText(FilledButton, l10n.providerTitle),
          );
          await tester.pumpAndSettle();
          expect(find.text('Setup destination'), findsOneWidget);
          expect(find.byType(ModelPickerSheet), findsNothing);
          expect(selections, 0);
          router.pop();
          await tester.pumpAndSettle();
          expect(find.text('Open $caller'), findsOneWidget);
          expect(find.byType(ModelPickerSheet), findsNothing);
        },
      );
    }
  }
}
