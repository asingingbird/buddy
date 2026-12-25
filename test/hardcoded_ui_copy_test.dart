import 'package:flutter_test/flutter_test.dart';

import 'support/dart_literal_scan.dart';
import 'support/ui_copy_lib_facts.dart';
import 'support/ui_copy_scanner.dart';
import 'support/ui_copy_shapes.dart';

/// A gate on user-facing copy written inline instead of coming from the
/// catalog.
///
/// Every screen now reads its copy from `AppLocalizations`, so the bar is zero:
/// a single English literal in a display position is a Chinese UI rendering
/// English, and a Chinese one an English UI rendering Chinese, which Flutter
/// cannot fail on by itself. Without this gate a finished screen quietly
/// regrows literals between waves and the work is repeated.
///
/// There is deliberately no budget number and no allowlist. A literal that is
/// genuinely not display copy means the scanner is too broad — tighten
/// `test/support/ui_copy_scanner.dart`, which fixes every future file at once,
/// rather than granting an exception that only hides this one.
///
/// The scanner itself lives beside this test, because a regex over `Text('…')`
/// proved to be a false zero: it saw neither `Tooltip(message:)`, nor the app's
/// own `SettingsInfoBanner(text:)` / `SettingsSectionLabel(label:)`, nor a
/// ternary inside `Text(…)`, nor the toast and notification helpers — and, later,
/// neither a widget constructor's DEFAULT (`this.caption = 'Looking it up…'`) nor
/// a literal parked in a LOCAL one line above the widget that renders it. The
/// self-tests below pin one case per blind spot, in both directions: a category
/// it must catch, and the data/model/log/id shape it must leave alone.
void main() {
  /// Runs the scanner over a snippet, resolving widget classes from the snippet
  /// itself so a self-test can declare the widget it exercises.
  int countIn(String source, {Set<String> widgets = const {}}) =>
      hitsIn(source, widgets: widgets).length;

  group('the scanner sees every position that renders a string', () {
    test('exception interpolation inside l10n calls is display copy', () {
      expect(countIn(r"l10n.ocrErrorFailed('$e')"), 1);
      expect(countIn(r"l10n.ocrErrorFailed('${error}')"), 1);
      expect(countIn(r"l10n.ocrErrorFailed('${exception.toString()}')"), 1);
      expect(countIn(r'l10n.ocrErrorFailed(e.toString())'), 1);
      expect(countIn(r'l10n.ocrErrorFailed((error.toString()))'), 1);
      expect(
        countIn(r'l10n.ocrErrorFailed(describeError(l10n, exception))'),
        0,
      );
      expect(countIn(r'AppLog.log("tag", e.toString())'), 0);
      expect(countIn(r'// l10n.ocrErrorFailed(e.toString())'), 0);
      expect(countIn(r"l10n.itemsCount('$count')"), 0);
      expect(countIn(r"AppLog.log('tag', '$e')"), 0);
    });
    // The gate below asserts an absence, so each detected category needs its own
    // pin: a scanner that silently stopped matching would "pass" forever.
    test('Text and the Flutter display parameters', () {
      expect(countIn("Text('Save')"), 1);
      expect(countIn("const Text('Save')"), 1);
      expect(countIn("SelectableText('Save')"), 1);
      expect(countIn("IconButton(tooltip: 'Close')"), 1);
      expect(countIn("TextField(hintText: 'Search…')"), 1);
      expect(
        countIn("InputDecoration(labelText: 'Name', helperText: 'Why')"),
        2,
      );
      expect(countIn("Semantics(label: 'Play')"), 1);
      expect(countIn("TextSpan(text: 'Hello ')"), 1);
    });

    // XC-72 line 6: prefer_single_quotes leaves double quotes for a string
    // holding an apostrophe, the shape of much English copy, so the scanner
    // reads both quotes; what a screen reader says counts as copy too.
    test('double-quoted copy, Text\'s semanticsLabel and announcements', () {
      expect(countIn('Text("Don\'t ask again")'), 1);
      expect(countIn('Tooltip(message: "Can\'t open it")'), 1);
      expect(countIn('Text("Save")'), 1);
      expect(countIn('final tip = "Buddy\'s key";\nTooltip(message: tip);'), 1);
      expect(countIn("Text(x, semanticsLabel: 'Play')"), 1);
      expect(countIn("SemanticsService.announce('Saved', d)"), 1);
      expect(countIn("SemanticsService.sendAnnouncement(v, 'Saved', d)"), 1);
      // The same calls with nothing to translate, or no copy at all.
      expect(countIn('debugPrint("can\'t load the model")'), 0);
      expect(countIn('AppLog.log("stt", "engine started")'), 0);
      expect(countIn('Text(lang == "zh" ? a : b)'), 0);
      expect(countIn('Text(x, semanticsLabel: l10n.play)'), 0);
      expect(countIn('SemanticsService.announce(l10n.saved, d)'), 0);
      expect(countIn('SemanticsService.sendAnnouncement(v, message, d)'), 0);
    });

    // XC-73 line 10: copy needed two ASCII letters, so a Chinese literal in a
    // display position passed, though an English screen would show it. One
    // Han, kana or Hangul letter is copy; full-width punctuation alone, and
    // Chinese in no display position, are not.
    test('Chinese, Japanese and Korean copy, not only English', () {
      expect(countIn("Text('已保存')"), 1);
      expect(countIn("const Text('高')"), 1);
      expect(countIn("Tooltip(message: '无法打开')"), 1);
      expect(countIn("IconButton(tooltip: '关闭')"), 1);
      expect(countIn("Semantics(label: '播放')"), 1);
      expect(countIn("Text('はい')"), 1);
      expect(countIn("Text('キャンセル')"), 1);
      expect(countIn("Text('저장됨')"), 1);
      expect(countIn(r"Text('$n 个')"), 1);
      expect(countIn("final tip = '无法打开';\nTooltip(message: tip);"), 1);
      // Punctuation alone, a pattern, a prompt, a log line and an id.
      expect(countIn(r"Text('${a}：${b}')"), 0);
      expect(countIn("Text('。')"), 0);
      expect(countIn("RegExp('[。，]')"), 0);
      expect(countIn("const prompt = '你是一个翻译。';"), 0);
      expect(countIn("AppLog.log('ocr', '未找到文字')"), 0);
      expect(countIn("Text(lang == '中文' ? a : b)"), 0);
    });

    test('Tooltip(message:) — a widget whose label is not called label', () {
      expect(countIn("Tooltip(message: 'Cancel download')"), 1);
      expect(
        countIn("Tooltip(\n  message: 'Add model',\n  child: Icon(x),\n)"),
        1,
      );
    });

    test('a Text ternary — both branches are copy', () {
      expect(countIn("Text(copied ? 'Copied' : 'Copy')"), 2);
      expect(countIn("Text(n == 0 ? 'None' : label)"), 1);
      // The `:` of the ternary must not be read as a named argument label, or
      // the second branch would be attributed to a parameter named `Copied`.
      expect(countIn("IconButton(tooltip: on ? 'Mute' : 'Unmute')"), 2);
      // A parenthesised nested ternary is still inside the Text call.
      expect(
        countIn("Text(busy ? 'Listening…' : (done ? 'Again' : 'Start'))"),
        3,
      );
      // A switch expression computing the label counts every arm.
      expect(
        countIn(
          "Tooltip(message: switch (s) { A() => 'Waiting', _ => 'Ready' })",
        ),
        2,
      );
    });

    test("the app's own widgets, by the parameter they render", () {
      const widgets = {
        'SettingsInfoBanner',
        'SettingsSectionLabel',
        'MenuPickerField',
        'CopyButton',
        'MessageActionButton',
      };
      expect(
        countIn(
          "SettingsInfoBanner(text: 'Models live on disk.')",
          widgets: widgets,
        ),
        1,
      );
      expect(
        countIn("SettingsSectionLabel(label: 'Voices')", widgets: widgets),
        1,
      );
      expect(
        countIn(
          "MenuPickerField.field(label: 'Engine', value: v)",
          widgets: widgets,
        ),
        1,
      );
      expect(
        countIn(
          "MessageActionButton(label: 'Retry', icon: i)",
          widgets: widgets,
        ),
        1,
      );
      // A widget declared in the snippet is covered without being listed —
      // which is what keeps the next new widget from being a fresh blind spot.
      expect(
        countIn(
          'class Banner extends StatelessWidget {}\n'
          "Banner(title: 'Nothing here yet')",
        ),
        1,
      );
      expect(
        countIn(
          'class Row2 extends ConsumerWidget {}\n'
          "Row2(subtitle: 'Tap to retry')",
        ),
        1,
      );
    });

    test('the toast and notification helpers', () {
      expect(countIn("_toast('Imported 3 voices.')"), 1);
      expect(countIn("_explain('Microphone access was denied.')"), 1);
      expect(countIn("showFadeToast(overlay, message: 'Saved')"), 1);
      // Report routes by severity; only the message argument is copy, never the
      // AppLog tag beside it.
      expect(countIn("Report.info('stt', 'Model downloaded')"), 1);
      expect(countIn("Report.error(ref, 'stt', 'The key was rejected')"), 1);
      expect(countIn("Report.warn(ref, 'tts', 'Voice unavailable')"), 1);
      expect(countIn("Report.errorFrom(ref, 'llm', 'Request failed')"), 1);
      // The notification centre is reached through a provider, so the call site
      // only spells the method — matched on `push` whatever the receiver is.
      expect(countIn("_notify.push('Backup restored', level: l)"), 1);
      expect(
        countIn(
          'ref.read(notificationServiceProvider.notifier)'
          ".push('A key was disabled.', level: l)",
        ),
        1,
      );
    });

    test('a widget constructor DEFAULT — nothing at the call site is English', () {
      // The leak this category exists for: `BookFlipLoader()` renders English
      // with no literal anywhere near the call, so an argument-only scan
      // reported zero while every caller showed the default.
      const widgets = {'BookFlipLoader', 'FoldCard', 'FormDialog'};
      expect(
        countIn(
          'class BookFlipLoader extends StatefulWidget {\n'
          "  const BookFlipLoader({super.key, this.caption = 'Looking it up…'});\n"
          '}',
          widgets: widgets,
        ),
        1,
      );
      // A composite display name (`refreshTooltip`, `submitLabel`) is covered by
      // its final word, so the next widget that invents one is not a fresh blind
      // spot.
      expect(
        countIn(
          'class FoldCard extends StatefulWidget {\n'
          "  const FoldCard({required this.title, this.refreshTooltip = 'Refresh'});\n"
          '}',
          widgets: widgets,
        ),
        1,
      );
      expect(
        countIn(
          'class FormDialog extends StatefulWidget {\n'
          '  const FormDialog({\n'
          "    this.submitLabel = 'Save',\n"
          "    this.cancelLabel = 'Cancel',\n"
          '  });\n'
          '}',
          widgets: widgets,
        ),
        2,
      );
      // A non-display default is still not copy.
      expect(
        countIn(
          'class Chip2 extends StatelessWidget {\n'
          "  const Chip2({this.kind = 'stt', this.width = 4});\n"
          '}',
          widgets: {'Chip2'},
        ),
        0,
      );
      // A DATA class's default is payload, exactly as its call-site argument is.
      expect(
        countIn(
          'class ProbeResult {\n'
          "  const ProbeResult({this.message = 'No API key stored'});\n"
          '}',
        ),
        0,
      );
    });

    test('a literal parked in a LOCAL that a display argument then renders', () {
      // The second leak shape: moving the string one line up hid it entirely.
      expect(
        countIn("final tip = 'A key is invalid.';\nTooltip(message: tip);"),
        1,
      );
      expect(countIn("final label = 'Select model';\nText(label);"), 1);
      // Through a ternary, which is how the real leak was written.
      expect(
        countIn(
          "final tip = isAuth ? 'A key is invalid.' : 'Limit hit.';\n"
          'Tooltip(message: tip);',
        ),
        2,
      );
      // A local rendered by the app's own widget, by the parameter it renders.
      expect(
        countIn(
          'class Banner2 extends StatelessWidget {}\n'
          "final t = 'Nothing here yet';\nBanner2(title: t);",
        ),
        1,
      );
      // Reaching a NON-display argument is not a hit …
      expect(
        countIn("final id = 'on-device';\nProviderRef(providerId: id);"),
        0,
      );
      // … and neither is a local nothing renders.
      expect(countIn("final tag = 'stt';\nAppLog.log(tag, 'started');"), 0);
      // A local whose value comes from a CALL is not this literal's value: the
      // hop is deliberately not dataflow analysis.
      expect(countIn("final masked = _mask('secret key');\nText(masked);"), 0);
      // The binding must be visible from the use — a name bound inside a
      // narrower block does not feed a render outside it.
      expect(
        countIn("if (x) { final tip = 'Invalid.'; }\nTooltip(message: tip);"),
        0,
      );
      // Already-localized locals stay clean.
      expect(
        countIn(
          'final tip = l10n.webSearchInvalidBanner;\nTooltip(message: tip);',
        ),
        0,
      );
    });
  });

  group('the scanner leaves everything that is not display copy alone', () {
    test('prompts, logs, ids, map keys, API and vendor names', () {
      expect(countIn("const _prompt = 'You are a helpful assistant';"), 0);
      expect(countIn("debugPrint('failed to load model');"), 0);
      expect(countIn("AppLog.log('stt', 'engine started');"), 0);
      expect(countIn("AppLog.error('draw', 'render failed', e, s);"), 0);
      expect(countIn("const kLocalProviderId = 'local';"), 0);
      expect(countIn("{'parallel': 'Parallel'}"), 0);
      expect(countIn("apiName: 'gpt-4o'"), 0);
      expect(
        countIn("options: Options(headers: {'Authorization': 'Bearer k'})"),
        0,
      );
      expect(countIn("Uri.parse('https://api.openai.com/v1')"), 0);
      expect(countIn("data: {'query': q, 'max_results': 5}"), 0);
    });

    test(
      'data and model constructors that happen to name a field text/label',
      () {
        // Not widgets, so their display-ish parameters are payload, not copy.
        expect(
          countIn(
            "ProviderProbeResult(ok: false, message: 'No API key stored')",
          ),
          0,
        );
        expect(countIn("WeatherSource(title: 'Open-Meteo', url: u)"), 0);
        expect(countIn("SearchResult(title: t, url: u, snippet: 'x')"), 0);
        expect(countIn("ChatMessageVersion(text: 'draft', modelRef: r)"), 0);
        expect(
          countIn("ToolSpec(description: 'searches the web', name: n)"),
          0,
        );
        // The nav registry is const data keyed by a persisted id; its English
        // label is the fallback for `navLabelOf`, not what the bar renders.
        expect(
          countIn("NavDestination(id: 'chat', route: '/', label: 'Chat')"),
          0,
        );
        // A class extending something other than a widget stays data even when it
        // is declared right here.
        expect(
          countIn(
            'class Payload extends Object {}\n'
            "Payload(text: 'raw body')",
          ),
          0,
        );
      },
    );

    test('a compared or pattern-matched literal is an id, not a message', () {
      // These decide behavior. Translating one would break the branch, and they
      // sit INSIDE display arguments constantly.
      expect(countIn("Text(lang == 'zh' ? a : b)"), 0);
      expect(countIn("Text(lang != 'en' ? a : b)"), 0);
      expect(countIn("Text('zh' == lang ? a : b)"), 0);
      expect(countIn("Tooltip(message: kinds.contains('stt') ? a : b)"), 0);
      expect(
        countIn("Text(switch (id) { 'zh' => zh, 'en' => en, _ => other })"),
        0,
      );
      // The RESULT of such a switch is still copy, only the pattern is not:
      // a Chinese result too (XC-73 line 10).
      expect(countIn("Text(switch (id) { 'zh' => '中文', _ => 'Other' })"), 2);
    });

    test('already localized copy is not hardcoded', () {
      expect(countIn('Text(l10n.actionSave)'), 0);
      expect(countIn('Tooltip(message: l10n.actionCancel)'), 0);
      expect(countIn('SettingsInfoBanner(text: l10n.voiceModelsBanner)'), 0);
      expect(countIn(r"Text('${l10n.count}')"), 0);
    });

    test('a method named …Text is not the Text widget', () {
      expect(countIn("richText('Save')"), 0);
      expect(countIn("_plainText('Save')"), 0);
    });

    test('punctuation, numbers and pure interpolation carry no message', () {
      expect(countIn(r"Text('${a} → ${b}')"), 0);
      expect(countIn("Text('   ·   ')"), 0);
      expect(countIn("Text('—')"), 0);
      expect(countIn(r"Text('$count%')"), 0);
    });

    test('a route path or URL is an address, not a message', () {
      // `push` names both the notification centre and go_router's navigation.
      expect(countIn("context.push('/settings/voice/models')"), 0);
      expect(countIn("router.push('/settings/backup')"), 0);
      expect(countIn("launchUrl('https://buddy.app/help')"), 0);
      // A message that merely CONTAINS a slash is still copy.
      expect(countIn("Text('Merge / Replace')"), 1);
    });

    test('a versioned model name is an identifier, not a message', () {
      // These NAME a model. A Chinese screen showing 'PP-OCRv6' is correct; a
      // translated one would name a model that does not exist.
      expect(countIn("Text('PP-OCRv6')"), 0);
      expect(countIn("Text('kokoro-multi-lang-v1_0')"), 0);
      expect(countIn("Text('kokoro-en')"), 0);
      expect(countIn("MenuPickerField.field(label: 'gpt-4o')"), 0);
      // A vendor name with no version is left to the call position to judge —
      // as a widget's display argument it is still reported, which is right:
      // a vendor name is spelled once, in a named constant, not per screen.
      expect(countIn("Text('Kokoro')"), 1);
      // A real message containing a number and a hyphen is still copy.
      expect(countIn("Text('Top-3 results shown')"), 1);
    });

    test('comments and doc comments quoting code do not leak in', () {
      expect(countIn("// Text('Save') in the old version\n"), 0);
      expect(countIn("/// Renders Text('Save').\n"), 0);
      expect(countIn("/* Tooltip(message: 'Close') */"), 0);
    });

    test('a multi-line or raw literal is not display copy', () {
      expect(countIn("const p = '''\nYou are a translator.\n''';"), 0);
      expect(countIn(r"RegExp(r'[A-Za-z]{2}')"), 0);
    });
  });

  group('the three shapes an argument-position scan cannot see', () {
    /// Runs the shape detectors over a snippet, with the widget classes and enum
    /// facts a self-test declares — the same two inputs the whole-repo gate
    /// derives from `lib/`, so both judge a snippet identically.
    int shapesIn(
      String source, {
      Set<String> widgets = const {},
      EnumFacts enums = const EnumFacts(),
    }) => shapeHits(
      source,
      UiCopyRule(widgetClassesIn(source).union(widgets)),
      enums: enums,
    ).length;

    group('a private widget builder called positionally', () {
      // The leak this exists for: `_metaRow(theme, 'Size', value)` renders four
      // English labels, and an argument-position scan saw an unnamed slot of a
      // local helper — indistinguishable from data.
      const metaRow =
          'Widget _metaRow(ThemeData theme, String label, String value) =>\n'
          '    Row(children: [Text(label), Expanded(child: Text(value))]);\n';

      test('a literal in a slot the body renders is copy', () {
        expect(shapesIn("${metaRow}_metaRow(theme, 'Size', v);"), 1);
        expect(shapesIn("${metaRow}_metaRow(theme, 'Size', 'Large');"), 2);
        // Already localized, so nothing to report.
        expect(
          shapesIn('${metaRow}_metaRow(theme, l10n.modelDetailSize, v);'),
          0,
        );
      });

      test('a slot the body does NOT render is left alone', () {
        // `kind` decides an icon; it never reaches a Text.
        const bullet =
            'Widget _bullet(ThemeData theme, String kind, String text) =>\n'
            '    Row(children: [Icon(iconFor(kind)), Text(text)]);\n';
        expect(shapesIn("${bullet}_bullet(theme, 'stt', label);"), 0);
        expect(shapesIn("${bullet}_bullet(theme, 'stt', 'Downloaded');"), 1);
      });

      test('a helper that renders nothing is not a builder at all', () {
        const row =
            'Widget _row(String id, String route) => Link(id: id, to: route);\n';
        expect(shapesIn("${row}_row('chat', '/');"), 0);
      });

      test('a NAMED slot is covered too — a private helper is not a widget', () {
        // The base rule counts `label:`/`value:` only on a widget CLASS, so a
        // private helper's named slots are invisible to it. That is why the
        // meta-row leak had to be caught by the slot it renders, whichever way
        // it is called.
        const named =
            'Widget _metaRow(ThemeData t, {required String label,\n'
            '    required String value}) =>\n'
            '    Row(children: [Text(label), Text(value)]);\n';
        expect(shapesIn("${named}_metaRow(t, label: 'Size', value: v);"), 1);
        expect(
          shapesIn(
            '${named}_metaRow(t, label: l10n.modelDetailSize, value: v);',
          ),
          0,
        );
        // A named slot the body does not render stays data.
        const gated =
            'Widget _chip(ThemeData t, {required String kind,\n'
            '    required String label}) =>\n'
            '    Chip(avatar: iconFor(kind), child: Text(label));\n';
        expect(shapesIn("${gated}_chip(t, kind: 'stt', label: x);"), 0);
      });

      test('each builder is judged by ITS OWN parameters', () {
        // Two helpers in one file: a slot index that renders in the first must
        // not be attributed to the second.
        const two =
            'Widget _label(ThemeData t, String text) => Text(text);\n'
            'Widget _tag(ThemeData t, String id) => Chip(key: Key(id));\n';
        expect(shapesIn("${two}_label(t, 'Ready'); _tag(t, 'stt');"), 1);
      });
    });

    group('a record literal whose destructured label is rendered', () {
      // The leak this exists for: `const options = [('en', 'English'), ('zh',
      // '中文 (Chinese)')]` with `for (final (id, label) in options) Text(label)`.
      // Neither half is an argument, so nothing reported it.
      test('the rendered element is copy, the id element is not', () {
        expect(
          shapesIn(
            "const options = [('en', 'English'), ('zh', 'Chinese')];\n"
            'for (final (id, label) in options) ListTile(title: Text(label));',
          ),
          2,
        );
      });

      test('a double-quoted label counts as a single-quoted one does', () {
        // XC-72 line 6: an apostrophe puts English copy in double quotes. The
        // texts, not only the count: read as single-quoted, the apostrophe
        // opened a literal that ran into the next record.
        const source =
            "const options = [('mine', \"Buddy's voice\"), ('os', 'System')];\n"
            'for (final (id, label) in options) Text(label);';
        expect(
          [
            for (final hit in shapeHits(
              source,
              UiCopyRule(widgetClassesIn(source)),
              enums: const EnumFacts(),
            ))
              hit.text,
          ],
          ["Buddy's voice", 'System'],
        );
      });

      test('a tuple whose labels are already localized is clean', () {
        expect(
          shapesIn(
            'final options = [\n'
            "  ('en', l10n.callLanguageEnglish),\n"
            "  ('zh', l10n.callLanguageChinese),\n"
            '];\n'
            'for (final (id, label) in options) Text(label);',
          ),
          0,
        );
      });

      test('a tuple nothing destructures into a render is data', () {
        expect(
          shapesIn(
            "const routes = [('chat', 'Chat'), ('draw', 'Draw')];\n"
            'for (final (id, label) in routes) register(id: id, kind: label);',
          ),
          0,
        );
      });

      test(
        'the element INDEX decides, so only the rendered column reports',
        () {
          // A three-element record where the middle one renders.
          expect(
            shapesIn(
              "const rows = [('en', 'English', 'flag_en')];\n"
              'for (final (id, label, asset) in rows) Text(label);',
            ),
            1,
          );
        },
      );
    });

    group("an enum's .name in a visible position", () {
      const facts = EnumFacts(
        types: {'ImageQuality', 'ReasoningEffort'},
        members: {'qualities': 'ImageQuality', 'effort': 'ReasoningEffort'},
      );

      test('.name rendered is a leak — it is the wire value, not copy', () {
        expect(shapesIn('ImageQuality q = x; Text(q.name);', enums: facts), 1);
        expect(
          shapesIn(
            'for (final q in ImageQuality.values) Text(q.name);',
            enums: facts,
          ),
          1,
        );
        // Through a member declared as a collection of the enum, which is how
        // the Draw picker reads it.
        expect(
          shapesIn(
            'caps.qualities.map((q) => ButtonSegment(label: Text(q.name)));',
            enums: facts,
          ),
          1,
        );
        // Through a nullable enum-valued field, with `?.`, into the capability
        // bar's positional text cell — the exact shape the Draw bar shipped.
        expect(
          shapesIn(
            'CapText(state.effort?.name);',
            enums: facts,
            widgets: {'CapText'},
          ),
          1,
          reason:
              'CapText takes its text positionally and renders it verbatim, '
              'so it needs a positional entry in renderedByCall — a parameter '
              'name can never reach it',
        );
        expect(shapesIn('Text(state.effort?.name ?? x);', enums: facts), 1);
      });

      test('.name INTERPOLATED into a rendered literal is a leak too', () {
        // The leak this exists for: the speaker pills built their tooltip as
        // '${s.gender.name[0].toUpperCase()}${s.gender.name.substring(1)} · $d',
        // so a Chinese dialog labelled its voices "Female"/"Male". The scanner
        // reports an interpolated literal WHOLE with the `${…}` left as written,
        // so nothing looked inside it and substitution could not reach it.
        const genders = EnumFacts(
          types: {'SpeakerGender'},
          members: {'gender': 'SpeakerGender'},
        );
        expect(
          shapesIn(
            "Tooltip(message: '\${s.gender.name[0].toUpperCase()}"
            "\${s.gender.name.substring(1)}');",
            enums: genders,
          ),
          2,
          reason: 'both halves of the Title-cased identifier are the leak',
        );
        // The plain interpolation, and the brace-less form.
        expect(shapesIn("Text('\${s.gender.name} · \$d');", enums: genders), 1);
        expect(shapesIn(r"Text('$s.gender.name');", enums: genders), 1);
        // Resolved through a localizer, the literal is clean.
        expect(
          shapesIn(
            "Tooltip(message: '\${speakerGenderLabel(l10n, s.gender)} · \$d');",
            enums: genders,
          ),
          0,
        );
        // A NON-rendering literal that interpolates `.name` is the wire value:
        // the persisted key and the log line both keep the identifier.
        expect(
          shapesIn(
            "repo.setString('voice.\${s.gender.name}', v);",
            enums: genders,
          ),
          0,
        );
        expect(
          shapesIn(
            "AppLog.info('tts', 'picked \${s.gender.name}');",
            enums: genders,
          ),
          0,
        );
        // A non-enum `.name` interpolated into a rendered literal is the data
        // the user typed — a provider's name belongs on the screen as written.
        expect(shapesIn("Text('\${p.name} · \$url');", enums: genders), 0);
      });

      test('.name for storage, comparison or the wire is NOT copy', () {
        expect(
          shapesIn("repo.setString('draw.quality', q.name);", enums: facts),
          0,
        );
        expect(
          shapesIn(
            "ImageQuality q = x; if (q.name == 'high') {}",
            enums: facts,
          ),
          0,
        );
        expect(shapesIn("body: {'quality': q.name}", enums: facts), 0);
        expect(
          shapesIn(
            'ImageQuality.values.firstWhere((e) => e.name == v)',
            enums: facts,
          ),
          0,
        );
      });

      test('a NON-enum .name is real data the user typed', () {
        // A provider's name, a city's name, a file's name: rendering those is
        // correct, and translating them would be wrong.
        expect(shapesIn('Text(provider.name);', enums: facts), 0);
        expect(shapesIn('Text(city.name);', enums: facts), 0);
        expect(shapesIn('Text(f.name);', enums: facts), 0);
        // Even a local, as long as it is not declared as an enum.
        expect(shapesIn('final p = pick(); Text(p.name);', enums: facts), 0);
      });

      test('with no enum facts nothing is reported at all', () {
        // The gate derives the facts from `lib/`; an empty set must degrade to
        // silence rather than sweeping in every `.name` in the repo.
        expect(shapesIn('ImageQuality q = x; Text(q.name);'), 0);
      });
    });
  });

  test(
    'the lexer keeps its place through the shapes lib/ actually contains',
    () {
      String? calleeOf(String source, String literal) =>
          scanLiterals(source).firstWhere((l) => l.text == literal).callee;

      // A nested interpolation containing its own quotes and braces.
      expect(
        calleeOf(
          r"_toast('Imported $n voice${n == 1 ? '' : 's'}.'); Text('after')",
          'after',
        ),
        'Text',
      );
      // An escaped quote inside a literal.
      expect(calleeOf(r"x('it\'s'); Text('after')", 'after'), 'Text');
      // A generic constructor with a named variant.
      expect(
        calleeOf("MenuPickerField<String>.field(label: 'Engine')", 'Engine'),
        'MenuPickerField.field',
      );
      // A collection literal argument does not become the call frame.
      expect(calleeOf("Column(children: [Text('inner')])", 'inner'), 'Text');
      // A nested block comment.
      expect(calleeOf("/* a /* b */ c */ Text('after')", 'after'), 'Text');
    },
  );

  test('no display copy is hardcoded anywhere in lib/', () {
    final rule = UiCopyRule(libWidgetClasses());
    final enums = libEnumFacts();
    // Every offending literal with its file and line, so a failure names what to
    // fix instead of only how many there are.
    final hits = <String>[];
    for (final f in libSources()) {
      final src = f.readAsStringSync();
      final found = [
        ...rule.hits(scanSource(src)),
        ...shapeHits(src, rule, enums: enums),
      ];
      for (final lit in found) {
        final line = src.substring(0, lit.offset).split('\n').length;
        hits.add('${f.path}:$line  ${lit.text}');
      }
    }
    hits.sort();

    expect(
      hits,
      isEmpty,
      reason:
          'this copy renders to the user but is not in the catalog, so a '
          'Chinese UI shows English. Route it through AppLocalizations; if a '
          'literal here is genuinely not display copy, tighten the scanner in '
          'test/support/ui_copy_scanner.dart rather than excluding the file.\n'
          '${hits.join('\n')}',
    );
  });
}
