import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';
import '../../support/tooltip_finder.dart';

/// The speaker pills' TOOLTIP in the cloud speech-model dialog, measured on the
/// rendered tree.
///
/// A pill shows only the voice's name; its gender and the vendor's description
/// live in the tooltip, which used to be the raw `SpeakerGender.name`
/// identifier, Title-cased — so a Chinese dialog's pills read "Female" while
/// every visible label around them was Chinese. It now goes through
/// `speakerGenderLabel`.
///
/// The picker's LIST rows are covered by `speaker_gender_row_l10n_test.dart`.
/// The pills are a different call site in a different file, reached only by
/// opening a TTS model's edit dialog, and a `Tooltip(message:)` renders no text
/// until it is shown — so nothing in the suite reads this string. That is
/// precisely the shape that lets a revert here pass CI: the resolver still
/// works, the list row still calls it, and the pills quietly go back to English.
///
/// Both pill widgets are pinned, because they are two independent copies of the
/// same expression: the selection chips (normal mode) and the reorderable edit
/// pills (edit mode, behind the pencil toggle).
///
/// No network: the speakers come from the settings pref the dialog reads, so
/// nothing calls a vendor's `listVoices`.

/// path_provider stub so any speech-catalog read resolves rather than throwing
/// the load away and leaving the section unbuilt.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('speaker_pill');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  /// Opens the edit dialog of a cloud TTS model that has two imported speakers,
  /// at [locale], and returns the catalog it rendered with.
  ///
  /// Driven through the real UI — expand the provider card, tap its model's Edit
  /// button — rather than by constructing the private pill directly, because a
  /// pill nothing reaches is exactly the state this is guarding against.
  Future<AppLocalizations> openSpeakerPills(
    WidgetTester tester, {
    required String locale,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p-tts',
        // The provider's own name is what the user typed — not copy.
        name: 'My Voices',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://speech.example.com',
        // The header is both what marks this provider as cloud SPEECH (the
        // section filters on it) and what picks the adapter. 'openai' rather
        // than 'deepgram': Deepgram replaces the whole speakers block with a
        // one-line note, so the pills would not exist.
        extraHeaders: {'x-voice-vendor': 'openai'},
        keyRef: 'k-tts',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm-tts',
        providerId: 'p-tts',
        apiName: 'tts-1',
        displayName: 'Speech HD',
        kind: ModelKind.tts,
      ),
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(container.dispose);

    // Two speakers: one with a description, one without — the message
    // interpolates the description only when it is non-empty, and both halves of
    // that conditional are asserted below.
    await container
        .read(settingsRepoProvider)
        .setString(
          'model.m-tts.speakers',
          '[{"voiceId":"v-rachel","name":"Rachel","gender":"female",'
              '"description":"Calm narrator"},'
              '{"voiceId":"v-adam","name":"Adam","gender":"male",'
              '"description":""}]',
        );

    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final l10n = await AppLocalizations.delegate.load(Locale(locale));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const SingleChildScrollView(child: CloudSpeechModelsSection()),
        locale: Locale(locale),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();

    // Expand the provider card so its model row (and the Edit button) exists.
    // Scrolled into view first: the section sits in a SingleChildScrollView, so
    // a taller catalog above it would push the card past the bottom edge and the
    // tap would land on whatever is at those coordinates instead.
    final providerCard = find.text('My Voices');
    expect(
      providerCard,
      findsOneWidget,
      reason: 'the provider card did not render — nothing below can be reached',
    );
    await tester.ensureVisible(providerCard);
    await tester.pumpAndSettle();
    // Settled, not pumped for a fixed duration: the ExpansionTile ANIMATES open,
    // so mid-animation the Edit button is laid out where it will not be when the
    // tap lands — the gesture then misses and the dialog never opens.
    await tester.tap(providerCard);
    await tester.pumpAndSettle();

    // `hitTestable`, because a `byTooltip` match is a widget in the tree, not
    // necessarily one a finger can reach: the collapsed card keeps its subtree
    // alive, and a button under another layer would be "found" and then silently
    // missed by the tap.
    final editAction = findTooltip(l10n.modelActionEdit).hitTestable();
    expect(
      editAction,
      findsOneWidget,
      reason:
          'the model row has no reachable Edit button — the card did not '
          'expand, so the dialog cannot be opened',
    );
    await tester.ensureVisible(editAction);
    await tester.pumpAndSettle();
    await tester.tap(editAction);
    await tester.pumpAndSettle();

    // The dialog is open and it is the speech-model form. Asserted BEFORE any
    // tooltip is read: `tooltipsAround` would otherwise fail on a missing pill
    // and report a localization regression when the real fault is a harness that
    // never opened the dialog.
    expect(
      find.text(l10n.settingsVoiceEditSpeechModel),
      findsOneWidget,
      reason: 'the edit dialog did not open — the pills are inside it',
    );
    // And the speakers block the pills live in is built, with both of them.
    expect(
      find.text(l10n.settingsVoiceSpeakers),
      findsWidgets,
      reason: 'the dialog opened but has no speakers block',
    );
    for (final pill in ['Rachel', 'Adam']) {
      expect(
        find.text(pill),
        findsOneWidget,
        reason:
            'the "$pill" pill is missing — the imported speakers did not '
            'reach the dialog, so a tooltip assertion below would be vacuous',
      );
    }
    return l10n;
  }

  /// The `message` of every `Tooltip` wrapping [pillName].
  ///
  /// Read off the widget rather than by hovering: a `Tooltip` builds its text
  /// only while shown, so `find.text` on the message finds nothing until a
  /// gesture triggers it — and the message is what the code composes, which is
  /// what is under test.
  List<String> tooltipsAround(WidgetTester tester, String pillName) {
    final tips = find.ancestor(
      of: find.text(pillName),
      matching: find.byType(Tooltip),
    );
    expect(
      tips,
      findsWidgets,
      reason: 'the "$pillName" pill is not wrapped in a Tooltip any more',
    );
    return tester
        .widgetList<Tooltip>(tips)
        .map((t) => t.message ?? '')
        .toList();
  }

  /// Opens the speakers in the shared pill editor's sheet (owner,
  /// 2026-11-20), whose rows carry their own copy of the tooltip expression.
  Future<void> enterEditMode(WidgetTester tester, AppLocalizations l10n) async {
    final pencil = findTooltip(l10n.settingsVoiceEditSpeakers).hitTestable();
    expect(
      pencil,
      findsOneWidget,
      reason: 'the speakers block has no reachable edit toggle',
    );
    await tester.ensureVisible(pencil);
    await tester.pumpAndSettle();
    await tester.tap(pencil);
    await tester.pumpAndSettle();
    expect(
      find.byType(PillListEditor),
      findsOneWidget,
      reason: 'the pencil did not open the editor sheet',
    );
    for (final pill in ['Rachel', 'Adam']) {
      expect(
        find.descendant(
          of: find.byType(PillListEditor),
          matching: find.text(pill),
        ),
        findsOneWidget,
        reason: 'the "$pill" row is missing in the editor',
      );
    }
  }

  group('the selection chips (normal mode)', () {
    testWidgets('a zh tooltip names the gender in Chinese', (tester) async {
      final zh = await openSpeakerPills(tester, locale: 'zh');

      // The pills are named by the vendor's own words, untranslated.
      expect(find.text('Rachel'), findsOneWidget);
      expect(find.text('Adam'), findsOneWidget);

      // Gender through the catalog, description passed through verbatim.
      expect(
        tooltipsAround(tester, 'Rachel'),
        contains(
          '${speakerGenderLabel(zh, SpeakerGender.female)} · Calm narrator',
        ),
      );
      // No description means no separator — not a dangling " · ".
      expect(
        tooltipsAround(tester, 'Adam'),
        contains(speakerGenderLabel(zh, SpeakerGender.male)),
      );

      // Neither the stored identifier nor its Title-cased form — the two shapes
      // that shipped — reaches a Chinese tooltip.
      for (final tip in [
        ...tooltipsAround(tester, 'Rachel'),
        ...tooltipsAround(tester, 'Adam'),
      ]) {
        for (final gone in ['female', 'Female', 'male', 'Male']) {
          expect(
            tip.contains(gone),
            isFalse,
            reason: '"$gone" is the stored value, not copy — found in "$tip"',
          );
        }
      }
    });

    testWidgets('the en tooltip reads as English', (tester) async {
      final en = await openSpeakerPills(tester, locale: 'en');

      expect(
        tooltipsAround(tester, 'Rachel'),
        contains(
          '${speakerGenderLabel(en, SpeakerGender.female)} · '
          'Calm narrator',
        ),
      );
      expect(speakerGenderLabel(en, SpeakerGender.female), 'Female');
    });
  });

  group('the editor sheet\'s rows', () {
    // A second, independent copy of the same expression: localizing one and not
    // the other is the likely half-fix, so it gets its own case.
    testWidgets('a zh tooltip names the gender in Chinese', (tester) async {
      final zh = await openSpeakerPills(tester, locale: 'zh');
      await enterEditMode(tester, zh);

      expect(
        tooltipsAround(tester, 'Rachel'),
        contains(
          '${speakerGenderLabel(zh, SpeakerGender.female)} · Calm narrator',
        ),
      );
      expect(
        tooltipsAround(tester, 'Adam'),
        contains(speakerGenderLabel(zh, SpeakerGender.male)),
      );
    });

    testWidgets('the en tooltip reads as English', (tester) async {
      final en = await openSpeakerPills(tester, locale: 'en');
      await enterEditMode(tester, en);

      expect(
        tooltipsAround(tester, 'Rachel'),
        contains('Female · Calm narrator'),
      );
    });
  });

  testWidgets('speaker gender dropdown saves the selected value', (
    tester,
  ) async {
    final en = await openSpeakerPills(tester, locale: 'en');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CloudSpeechModelsSection)),
    );
    await enterEditMode(tester, en);
    await tester.tap(
      find.descendant(
        of: find.byType(PillListEditor),
        matching: find.text('Rachel'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MenuPickerField<SpeakerGender>));
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButtonFormField<SpeakerGender>), findsNothing);
    await tester.tap(find.text(en.settingsVoiceGenderNeutral).last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, en.actionSave).last);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(PillListEditor))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, en.actionSave).last);
    await tester.pumpAndSettle();
    final stored = await container
        .read(settingsRepoProvider)
        .getString('model.m-tts.speakers');
    final speakers = jsonDecode(stored!) as List<dynamic>;
    expect(
      speakers.firstWhere((s) => s['voiceId'] == 'v-rachel')['gender'],
      'neutral',
    );
  });

  group('the speakers block chrome', () {
    // The labels around the pills, so a Chinese dialog is Chinese throughout
    // rather than Chinese pills in an English frame.
    testWidgets('the zh dialog carries no English chrome', (tester) async {
      final zh = await openSpeakerPills(tester, locale: 'zh');
      final en = await AppLocalizations.delegate.load(const Locale('en'));

      for (final shown in [
        zh.settingsVoiceSpeakers,
        zh.settingsVoiceEditSpeechModel,
      ]) {
        expect(find.text(shown), findsWidgets, reason: '"$shown" is missing');
      }
      for (final gone in [
        en.settingsVoiceSpeakers,
        en.settingsVoiceEditSpeechModel,
      ]) {
        expect(
          find.text(gone),
          findsNothing,
          reason: '"$gone" is English copy in the Chinese dialog',
        );
      }
      // The action tooltips are catalog-driven too — asserted by FINDING them,
      // which fails if either reverts to a literal.
      expect(findTooltip(zh.settingsVoiceEditSpeakers), findsOneWidget);
      expect(findTooltip(zh.settingsVoiceImportTopVoices), findsOneWidget);
    });
  });
}
