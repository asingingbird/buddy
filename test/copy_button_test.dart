import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _ExportFiles extends FileSelectorPlatform {
  _ExportFiles(this.fail);
  final bool fail;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    if (fail) throw StateError('write denied');
    return null;
  }
}

void main() {
  for (final kind in ['code', 'agent', 'skill']) {
    for (final fail in [true, false]) {
      testWidgets(
        'XC02 $kind export ${fail ? 'reports failure' : 'silences cancellation'}',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          final oldFiles = FileSelectorPlatform.instance;
          FileSelectorPlatform.instance = _ExportFiles(fail);
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          addTearDown(() async {
            FileSelectorPlatform.instance = oldFiles;
            debugDefaultTargetPlatformOverride = null;
            container.dispose();
            await db.close();
          });
          try {
            await tester.runAsync(() async {
              await container.read(providersControllerProvider.future);
              await container.read(agentRegistryProvider.future);
            });
            await tester.pumpWidget(
              l10nProviderHost(
                container,
                Consumer(
                  builder: (context, ref, _) => Scaffold(
                    body: kind == 'code'
                        ? const SaveToFileButton(
                            text: 'hello',
                            suggestedName: 'hello.txt',
                          )
                        : TextButton(
                            onPressed: () {
                              if (kind == 'agent') {
                                shareAgent(
                                  context,
                                  ref,
                                  const Agent(
                                    id: 'a',
                                    name: 'Tutor',
                                    surface: AgentSurface.chat,
                                  ),
                                );
                              } else {
                                shareSkill(
                                  context,
                                  ref,
                                  const Skill(
                                    id: 's',
                                    name: 'Teaching',
                                    instructions: 'Teach.',
                                  ),
                                );
                              }
                            },
                            child: const Text('Export'),
                          ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(
              kind == 'code'
                  ? find.byType(SaveToFileButton)
                  : find.text('Export'),
            );
            // A skill's Share asks Buddy file or Markdown first.
            if (kind == 'skill') {
              await tester.pumpAndSettle();
              await tester.tap(find.text('Markdown (.md)'));
            }
            await tester.runAsync(() => pumpEventQueue(times: 20));
            await tester.pumpAndSettle();
            expect(
              find.text('The file could not be saved.'),
              fail ? findsOneWidget : findsNothing,
            );
            expect(
              container.read(notificationServiceProvider).length,
              fail ? 1 : 0,
            );
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }
  }

  testWidgets(
    'CopyButton width stays fixed when tapped (icon-only + tooltip)',
    (tester) async {
      // Stub the system clipboard channel so Clipboard.setData resolves.
      TestWidgetsFlutterBinding.ensureInitialized();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => null,
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      // Hosted localized: the button's 'Copy'/'Copied' tooltip is queued for
      // AppLocalizations (actionCopy), which would otherwise break this test.
      await tester.pumpWidget(
        l10nHost(
          const Center(child: CopyButton(text: 'hello')),
          scaffold: true,
        ),
      );

      // Icon-only button: label is a Tooltip, not visible text.
      expect(find.text('Copy'), findsNothing);
      expect(find.byType(Tooltip), findsOneWidget);
      final widthBefore = tester.getSize(find.byType(CopyButton)).width;

      // Tap -> copied state (icon swaps to a check; no text appears).
      await tester.tap(find.byType(CopyButton));
      await tester.pump(); // clipboard future
      await tester.pump(); // state update
      await tester.pump(const Duration(milliseconds: 200)); // settle animations
      final widthAfter = tester.getSize(find.byType(CopyButton)).width;

      expect(
        widthAfter,
        widthBefore,
        reason: 'icon-only button must not resize on state change',
      );
    },
  );

  testWidgets('XC-41.14 a touch hides a message chip\'s focus fill and the '
      'next key brings it back', (tester) async {
    var pressed = 0;
    await tester.pumpWidget(
      l10nHost(
        Column(
          children: [
            MessageActionButton(
              icon: Icons.refresh,
              label: 'Retry',
              onPressed: () => pressed++,
            ),
          ],
        ),
        scaffold: true,
      ),
    );
    final chip = find.descendant(
      of: find.byType(MessageActionButton),
      matching: find.byType(Material),
    );
    // The rounded square's fill: transparent at rest, grey while marked.
    double fill() => tester.widget<Material>(chip.first).color!.a;
    bool focused() =>
        Focus.of(tester.element(find.byIcon(Icons.refresh))).hasFocus;
    expect(fill(), 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(focused(), isTrue);
    expect(fill(), 1, reason: 'Tab reaches the chip and marks it');

    // A finger on the empty space below: touch mode, and the focus stays.
    final finger = await tester.startGesture(
      const Offset(200, 400),
      kind: PointerDeviceKind.touch,
    );
    await finger.up();
    await tester.pump();
    expect(FocusManager.instance.highlightMode, FocusHighlightMode.touch);
    expect(focused(), isTrue);
    expect(fill(), 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(fill(), 1, reason: 'the next key brings it back');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(pressed, 1, reason: 'Enter still presses the chip');
  });
}
