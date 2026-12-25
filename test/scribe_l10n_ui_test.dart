import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _CutoffLlm implements LlmService {
  _CutoffLlm(this.reason);
  final FinishReason reason;
  int calls = 0;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    calls++;
    yield const TextDelta('Partial writing');
    yield StreamDone(reason);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scribe extends ScribeController {
  _Scribe([this.mode = ScribeMode.format]);
  final ScribeMode mode;
  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(id: 'note', mode: mode, input: 'Source', titleEdited: true),
    ],
  );
}

class _Model extends ScribeModelNotifier {
  @override
  String? build() => 'p/m';
}

class _SaveFiles extends FileSelectorPlatform {
  _SaveFiles(this.fail);
  final bool fail;
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    if (fail) throw StateError('save denied');
    return null;
  }
}

class _OutputScribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        input: 'Source',
        output: 'Saved writing',
        phase: ScribePhase.done,
      ),
    ],
  );
}

class _FailedScribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        mode: ScribeMode.format,
        input: 'Source',
        titleEdited: true,
        phase: ScribePhase.error,
        error: 'Failed run',
      ),
    ],
  );
}

void main() {
  testWidgets('Scribe screen localized to zh', (tester) async {
    final container = ProviderContainer(
      overrides: [
        scribeControllerProvider.overrideWith(() => ScribeController()),
      ],
    );

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const ScribeScreen(),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();

    // Check tabs
    expect(find.text('Summarize'), findsNothing);
    expect(find.text('Format'), findsNothing);
    expect(find.text('Rewrite'), findsNothing);

    // Check zh texts are present
    expect(find.text('总结'), findsWidgets);
    expect(find.text('排版'), findsWidgets);
    expect(find.text('重写'), findsWidgets);
  });

  for (final mode in ScribeMode.values) {
    for (final reason in [FinishReason.length, FinishReason.contentFilter]) {
      testWidgets(
        'XC09 Scribe ${mode.name} shows ${reason.name} warning with Retry',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final llm = _CutoffLlm(reason);
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              scribeControllerProvider.overrideWith(() => _Scribe(mode)),
              scribeModelProvider.overrideWith(_Model.new),
              llmServiceProvider.overrideWithValue(llm),
            ],
          );
          addTearDown(() async {
            container.dispose();
            await db.close();
          });
          await tester.pumpWidget(
            l10nProviderHost(container, const ScribeScreen()),
          );
          await tester.pumpAndSettle();
          await tester.runAsync(
            () => container.read(scribeControllerProvider.notifier).run('note'),
          );
          await tester.pumpAndSettle();
          final entry = container.read(scribeControllerProvider).entries.single;
          expect(
            entry.output,
            mode == ScribeMode.summarize ? '' : 'Partial writing',
          );
          expect(entry.phase, ScribePhase.error);
          final restored = ScribeEntry.fromJson(entry.toJson());
          expect(
            restored.finishReason,
            mode == ScribeMode.summarize ? null : reason,
          );
          expect(
            restored.phase,
            mode == ScribeMode.summarize ? ScribePhase.idle : ScribePhase.error,
          );
          expect(
            find.text(
              reason == FinishReason.length
                  ? AppLocalizationsEn().chatReplyLimit
                  : AppLocalizationsEn().chatReplySafety,
            ),
            findsOneWidget,
          );
          expect(find.byType(SharedErrorPanel), findsOneWidget);
          await tester.ensureVisible(find.text('Retry'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
          expect(llm.calls, 2);
          expect(
            findTooltip(
              AppLocalizationsEn().historyDeleteNamed(
                AppLocalizationsEn().scribeNewNote,
              ),
            ),
            findsOneWidget,
          );
          expect(find.byIcon(AppIcons.delete), findsOneWidget);
          await tester.scrollUntilVisible(
            findTooltip('Add'),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          expect(findTooltip('Add'), findsOneWidget);
          expect(find.byIcon(AppIcons.add), findsOneWidget);
          final addButton = tester.widget<IconButton>(
            find.ancestor(
              of: find.byIcon(AppIcons.add),
              matching: find.byType(IconButton),
            ),
          );
          expect(
            addButton.style!.foregroundColor!.resolve({}),
            Theme.of(
              tester.element(find.byIcon(AppIcons.add)),
            ).colorScheme.onPrimaryContainer,
          );
        },
      );
    }
  }

  for (final fail in [false, true]) {
    testWidgets(
      'XC02 Scribe Save ${fail ? "reports failure" : "silences cancellation"}',
      (tester) async {
        final old = FileSelectorPlatform.instance;
        FileSelectorPlatform.instance = _SaveFiles(fail);
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              scribeControllerProvider.overrideWith(_OutputScribe.new),
            ],
          );
          addTearDown(() async {
            container.dispose();
            await db.close();
          });
          await tester.pumpWidget(
            l10nProviderHost(container, const ScribeScreen()),
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(findTooltip('Save'));
          await tester.pumpAndSettle();
          await tester.tap(findTooltip('Save'));
          await tester.pumpAndSettle();
          expect(
            find.text(AppLocalizationsEn().shareNotSaved),
            fail ? findsOneWidget : findsNothing,
          );
          expect(find.textContaining('save denied'), findsNothing);
        } finally {
          FileSelectorPlatform.instance = old;
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets(
    'XC02 Scribe failed empty result uses shared error panel and Retry',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final llm = _CutoffLlm(FinishReason.length);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scribeControllerProvider.overrideWith(_FailedScribe.new),
          scribeModelProvider.overrideWith(_Model.new),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const ScribeScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SharedErrorPanel), findsOneWidget);
      expect(find.text('Failed run'), findsOneWidget);
      await tester.ensureVisible(find.text('Retry'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(llm.calls, 1);
      expect(find.text('Partial writing'), findsOneWidget);
      expect(find.text('Failed run'), findsNothing);
    },
  );
}
