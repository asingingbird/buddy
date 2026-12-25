import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart'
    show XFile;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart' show semanticsOwner, spokenName;
import 'support/tooltip_finder.dart';

/// A real, decodable 1×1 greyscale PNG.
const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==';

/// Answers every turn at once, briefly.
class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('A short reply from the model.');
    yield const StreamDone(FinishReason.stop);
  }
}

/// Staged files are saved under the app's support folder.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Where a semantics node is on the screen.
Rect _onScreen(SemanticsNode node) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return rect;
}

bool _hidden(SemanticsNode node) =>
    node.getSemanticsData().flagsCollection.isHidden;

/// Whether TalkBack stops on [node]: it says something or does something.
bool _isStop(SemanticsNode node) {
  final data = node.getSemanticsData();
  return data.label.isNotEmpty ||
      data.value.isNotEmpty ||
      data.tooltip.isNotEmpty ||
      data.hasAction(SemanticsAction.tap) ||
      data.flagsCollection.isTextField;
}

/// The stops under [node] in TalkBack's order (the order Flutter hands
/// Android each node's children in).
List<SemanticsNode> _stopsUnder(SemanticsNode node) {
  final stops = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    if (_isStop(node)) stops.add(node);
    if (node.mergeAllDescendantsIntoThisNode) return;
    node
        .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
        .forEach(visit);
  }

  node
      .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
      .forEach(visit);
  return stops;
}

SemanticsNode? _byId(WidgetTester tester, int id) {
  SemanticsNode? found;
  bool visit(SemanticsNode node) {
    if (node.id == id) found = node;
    if (found == null) node.visitChildren(visit);
    return found == null;
  }

  visit(semanticsOwner(tester).rootSemanticsNode!);
  return found;
}

String _name(SemanticsNode node) {
  final name = spokenName(node);
  return name.isNotEmpty ? '"$name"' : '"${node.getSemanticsData().value}"';
}

/// XC-45 line 27 (Android 15 emulator, TalkBack 15, 568×320 on its side,
/// OS text ×2, Text size 20, a file in the box): swiping forward from the
/// last reply's Report, TalkBack asked the page to show the next stop
/// (ACTION_SHOW_ON_SCREEN) and then said nothing, and the next swipe landed
/// on Back; the box was reached only by touch or swiping back. The next stop
/// was the box's field, whose node held the whole box, its file chip and
/// buttons too, taller than the page: showing it scrolled the reply and
/// Report out of the page, so TalkBack lost its place (its log: "findNext(),
/// can't find WorkingTree"), and its fallback, the first stop in view, was
/// that same field, which it searches into rather than focusing. Now the
/// field is a node of its own, and every stop of the one page can be
/// reached swiping either way in the Workshop, Chat and Draw (agent Test's
/// variant went with agent Test: owner, 2026-11-16, request 31).
///
/// The walk does what the emulator showed TalkBack doing: a next stop not
/// wholly in the page is shown first; then TalkBack goes on from the stop it
/// came from if that is still in the page, else to the first stop in view
/// (the last, swiping back), which it focuses unless it is a text field
/// holding other stops. The fonts a phone draws with
/// (support/real_fonts.dart), so heights are the device's.
void main() {
  setUpAll(loadRealFonts);

  late ProviderContainer container;

  /// The app at 568×320 under a 24 px status bar, OS text ×2, Text size 20,
  /// in [locale], with a chat model, an image model and a canvas.
  Future<void> pumpApp(WidgetTester tester, Locale locale) async {
    tester.view.physicalSize = const Size(568, 320);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final root = Directory.systemTemp.createTempSync('one-page-walk-');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() {
      PathProviderPlatform.instance = paths;
      root.deleteSync(recursive: true);
    });
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final AppDatabase db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-test',
        displayName: 'GPT Test',
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
        tagIds: [],
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        tagIds: [],
      ),
    );
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_Llm()),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    // The screens let go of their staged files before the database closes.
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    });
    await db.customStatement(
      'INSERT INTO attachments (id, path, mime, bytes, created_at, ref_count) '
      "VALUES ('f1', 'data:image/png;base64,$_png', 'image/png', 1, 0, 2)",
    );
    for (var i = 0; i < 2; i++) {
      await container
          .read(drawingsRepoProvider)
          .insert(
            Drawing(
              id: 'att$i.0',
              sessionId: 'd1',
              prompt: 'a boat on the lake $i',
              modelRef: 'p1/m2',
              attachmentId: 'f1',
              createdAt: 100 + i,
              request: {'prompt': 'a boat on the lake $i', 'n': 1},
            ),
          );
    }
    await tester.runAsync(() async {
      final sessions = container.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'w1',
          kind: SessionKind.workshop,
          title: 'Coach',
          defaultModelRef: 'p1/m1',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      for (final (i, role, text) in const [
        (1, Role.user, 'Make an agent that answers briefly.'),
        (2, Role.assistant, 'A short reply from the model.'),
        (3, Role.user, 'Thanks, that is all.'),
        (4, Role.assistant, 'A short reply from the model.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'w1_$i',
            sessionId: 'w1',
            createdAt: i,
            message: Message(role: role, parts: [TextPart(text)]),
          ),
        );
      }
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => container.read(uiTextSizeProvider.notifier).set(20),
    );
    await tester.pumpAndSettle();
  }

  Future<void> push(WidgetTester tester, Widget screen) async {
    container
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentState!
        .push(MaterialPageRoute<void>(builder: (_) => screen));
    await tester.pumpAndSettle();
  }

  /// Sends [prompts] from [screen]'s box, each answered at once.
  Future<void> converse(
    WidgetTester tester,
    Type screen,
    AppLocalizations l10n,
    List<String> prompts,
  ) async {
    final field = find
        .descendant(of: find.byType(screen), matching: find.byType(TextField))
        .last;
    for (final prompt in prompts) {
      await tester.enterText(field, prompt);
      await tester.pumpAndSettle();
      final send = find.descendant(
        of: find.byType(screen),
        matching: findTooltip(l10n.actionSend),
      );
      await tester.ensureVisible(send);
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pump();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 15));
      }
      await tester.pumpAndSettle();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  /// Stages a file in [screen]'s box, as the + panel's File (Draw: a
  /// reference picture) does.
  Future<void> stageFile(WidgetTester tester, Type screen) async {
    final drop = tester.widget<FileDropTarget>(
      find.descendant(
        of: find.byType(screen),
        matching: find.byType(FileDropTarget),
      ),
    );
    await tester.runAsync(() async {
      if (drop.onImages != null) {
        await drop.onImages!([
          XFile.fromData(
            base64Decode(_png),
            name: 'boat.png',
            path: 'boat.png',
          ),
        ], ignored: false);
      } else {
        await drop.onFiles!([
          XFile.fromData(
            utf8.encode('notes'),
            name: 'notes.txt',
            path: 'notes.txt',
          ),
        ]);
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
  }

  /// The conversation's scroll in [screen]: on a short window the one page,
  /// which holds the message box too.
  SemanticsNode page(WidgetTester tester, Type screen) {
    bool scrolls(SemanticsNode node) {
      final data = node.getSemanticsData();
      return data.flagsCollection.hasImplicitScrolling &&
          (data.hasAction(SemanticsAction.scrollUp) ||
              data.hasAction(SemanticsAction.scrollDown));
    }

    SemanticsNode? below(SemanticsNode node) {
      if (scrolls(node)) return node;
      SemanticsNode? found;
      node.visitChildren((child) {
        found ??= below(child);
        return found == null;
      });
      return found;
    }

    final start = tester.getSemantics(
      find
          .descendant(
            of: find.descendant(
              of: find.byType(screen),
              matching: find.byWidgetPredicate((w) => w is FollowingListView),
            ),
            matching: find.byType(Viewport, skipOffstage: false),
          )
          .first,
    );
    final inside = below(start);
    if (inside != null) return inside;
    for (SemanticsNode? node = start; node != null; node = node.parent) {
      if (scrolls(node)) return node;
    }
    fail('$screen\'s conversation does not scroll');
  }

  /// The steps at which swiping through [screen]'s page loses TalkBack's
  /// place, forward or back.
  Future<List<String>> walk(
    WidgetTester tester,
    Type screen, {
    required bool forward,
  }) async {
    final pageId = page(tester, screen).id;
    SemanticsNode current() => _byId(tester, pageId)!;
    final stops = _stopsUnder(current()).map((n) => n.id).toList();
    final order = forward ? stops : stops.reversed.toList();
    bool inPage(SemanticsNode node) {
      final view = _onScreen(current());
      final rect = _onScreen(node);
      return !_hidden(node) &&
          rect.top >= view.top - 0.5 &&
          rect.bottom <= view.bottom + 0.5;
    }

    Future<void> show(int id) async {
      semanticsOwner(tester).performAction(id, SemanticsAction.showOnScreen);
      await tester.pumpAndSettle();
    }

    final lost = <String>[];
    for (var i = 0; i + 1 < order.length; i++) {
      final from = _byId(tester, order[i])!;
      if (!inPage(from)) await show(from.id);
      final next = _byId(tester, order[i + 1])!;
      if (inPage(next)) continue;
      await show(next.id);
      if (!_hidden(_byId(tester, order[i])!)) continue;
      final view = _onScreen(current());
      final inView = _stopsUnder(
        current(),
      ).where((s) => !_hidden(s) && _onScreen(s).overlaps(view)).toList();
      final fallback = forward ? inView.firstOrNull : inView.lastOrNull;
      final entered =
          fallback != null &&
          fallback.getSemanticsData().flagsCollection.isTextField &&
          _stopsUnder(fallback).isNotEmpty;
      if (fallback?.id != next.id || entered) {
        lost.add(
          '${_name(from)} → ${_name(next)} (TalkBack '
          '${entered ? 'enters' : 'goes to'} '
          '${fallback == null ? 'nothing' : _name(fallback)})',
        );
      }
    }
    return lost;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final code = locale.languageCode;
    for (final (screen, open) in <(Type, Future<void> Function(WidgetTester))>[
      (
        WorkshopScreen,
        (tester) => push(tester, const WorkshopScreen(sessionId: 'w1')),
      ),
      (
        ChatScreen,
        (tester) async {
          container.read(routerProvider).go('/chat');
          await tester.pumpAndSettle();
          await converse(tester, ChatScreen, l10n, const [
            'a boat on the lake',
            'a lighthouse at dusk',
          ]);
        },
      ),
      (
        DrawScreen,
        (tester) async {
          container.read(routerProvider).go('/draw');
          await tester.pumpAndSettle();
          var opened = false;
          unawaited(
            container
                .read(drawControllerProvider.notifier)
                .openSession('d1')
                .then((_) => opened = true),
          );
          for (var i = 0; i < 100 && !opened; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          expect(opened, isTrue);
          await tester.pumpAndSettle();
        },
      ),
    ]) {
      testWidgets('568×320 ×2 Text size 20 ($code), a file in the box: '
          'TalkBack reaches every stop of $screen\'s one page, the box\'s '
          'too, swiping forward and back', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpApp(tester, locale);
        await open(tester);
        await stageFile(tester, screen);
        expect(tester.takeException(), isNull);
        // The message box's field: the screen's last text field.
        final boxField = find
            .descendant(
              of: find.byType(screen),
              matching: find.byType(EditableText, skipOffstage: false),
              skipOffstage: false,
            )
            .last;
        expect(
          find.ancestor(
            of: boxField,
            matching: find.byType(CustomScrollView, skipOffstage: false),
          ),
          findsOneWidget,
          reason: 'the box scrolls with the conversation as one page',
        );
        final field = tester.getSemantics(boxField);
        expect(
          _stopsUnder(page(tester, screen)).map((n) => n.id),
          contains(field.id),
          reason: 'the walk takes in the box',
        );
        expect(await walk(tester, screen, forward: true), isEmpty);
        expect(await walk(tester, screen, forward: false), isEmpty);
        expect(
          _stopsUnder(_byId(tester, field.id)!).map(_name),
          isEmpty,
          reason: 'the box\'s field holds none of the box\'s other controls',
        );
        semantics.dispose();
      });
    }
  }
}
