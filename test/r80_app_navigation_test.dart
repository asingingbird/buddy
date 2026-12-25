import 'dart:async';

import 'package:buddy/app/router.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r80_app_test.dart' show nodes;
import 'support/side_app.dart';
import 'support/tooltip_finder.dart';

void main() {
  for (final tabSwitch in [true, false]) {
    testWidgets(
      'REG-291.9 new ${tabSwitch ? 'tab' : 'page'} takes the first tap',
      (tester) async {
        final c = await pumpApp(
          tester,
          size: const Size(1200, 800),
          padding: const FakeViewPadding(top: 24),
          seed: (c) async {
            await c
                .read(providerRepoProvider)
                .upsertModel(
                  const ent.Model(
                    id: 'm1',
                    providerId: 'p1',
                    apiName: 'test',
                    displayName: 'Test',
                    caps: ent.ModelCapabilities(acceptsReasoningEffort: true),
                    tagIds: [],
                  ),
                );
          },
        );
        final handle = tester.ensureSemantics();
        await go(tester, c, '/');
        tester.widget<CapabilityBar>(find.byType(CapabilityBar).first).onTap!();
        await settle(tester);
        await tester.tap(
          find.byWidgetPredicate((w) => w is PanelDropdown).first,
        );
        await tester.pumpAndSettle();
        if (tabSwitch) {
          await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
            'app/menu',
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('openSettings'),
            ),
            (_) {},
          );
        } else {
          unawaited(c.read(routerProvider).push('/settings/notifications'));
        }
        await settle(tester);
        final target = tabSwitch ? find.text('General') : findTooltip('Back');
        expect(target.hitTestable(), findsOneWidget);
        expect(
          nodes(tester).any(
            (n) =>
                n.label.startsWith('General\n') ||
                n.getSemanticsData().tooltip == 'Back',
          ),
          isTrue,
          reason: nodes(tester)
              .map((n) => '${n.label} / ${n.getSemanticsData().tooltip}')
              .join('\n'),
        );
        await tester.tap(target);
        await settle(tester);
        expect(
          c.read(routerProvider).state.uri.path,
          tabSwitch ? '/settings/general' : '/',
        );
        handle.dispose();
      },
    );
  }
}
