import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_passphrase_rules_grid.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';
import 't2_chat_widgets_test.dart' show EditableChat, RecordingVoice;

class _Images extends AttachmentStore {
  _Images(super.db, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
}

class _SummaryChat extends EditableChat {
  void progress(int completed) =>
      state = state.copyWith(sending: true, summaryBatches: completed);
}

void main() {
  testWidgets(
    'CHAT26 summary shows localized completed sections while Stop stays available',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = _SummaryChat();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(() => chat),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
      await tester.pumpAndSettle();
      for (final count in [0, 1, 2, 3]) {
        chat.progress(count);
        await tester.pump();
        expect(
          find.text(
            'Summarizing · $count ${count == 1 ? 'section' : 'sections'} completed',
          ),
          findsOneWidget,
        );
        expect(findTooltip('Stop'), findsOneWidget);
      }
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ChatScreen(),
          locale: const Locale('zh'),
        ),
      );
      // The live summary spinner intentionally never settles.
      await tester.pump(const Duration(milliseconds: 300));
      for (final count in [1, 2]) {
        chat.progress(count);
        await tester.pump();
        expect(find.text('正在生成摘要 · 已完成 $count 段'), findsOneWidget);
      }
    },
  );
  testWidgets('REG17 backup rule consistently uses Chinese password wording', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: BackupPassphraseRulesGrid(passphrase: '')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('非弱密码或常见密码'), findsOneWidget);
    expect(find.textContaining('口令'), findsNothing);
  });
  testWidgets(
    'CHAT26 whitespace cannot Continue and resume icon differs from Retry',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final chat = EditableChat();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(() => chat),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
      await tester.pumpAndSettle();
      chat.show([
        const ChatMessage(
          id: 'a',
          role: Role.assistant,
          text: '\n\n',
          incomplete: true,
        ),
      ]);
      await tester.pumpAndSettle();
      expect(findTooltip('Continue'), findsNothing);
      // A prompt before it: a reply with none draws no Retry (owner,
      // 2026-11-28, CHAT-57.5 A).
      chat.show([
        const ChatMessage(id: 'u', role: Role.user, text: 'Go on'),
        const ChatMessage(
          id: 'a',
          role: Role.assistant,
          text: 'partial',
          incomplete: true,
        ),
      ]);
      await tester.pumpAndSettle();
      final retry = tester.widget<Icon>(
        find
            .descendant(of: findTooltip('Retry'), matching: find.byType(Icon))
            .first,
      );
      final resume = tester.widget<Icon>(
        find
            .descendant(
              of: findTooltip('Continue'),
              matching: find.byType(Icon),
            )
            .first,
      );
      expect(resume.icon, isNot(retry.icon));
    },
  );
  for (final failed in [false, true]) {
    testWidgets(
      'auto-read skips ${failed ? 'failed' : 'stopped'} partial replies',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final chat = EditableChat();
        final voice = RecordingVoice();
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            chatControllerProvider.overrideWith(() => chat),
            voiceStatusProvider.overrideWith(() => voice),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await tester.pumpAndSettle();
        chat.show([
          const ChatMessage(
            id: 'a',
            role: Role.assistant,
            text: 'partial',
            streaming: true,
          ),
        ]);
        await tester.pump();
        chat.show([
          ChatMessage(
            id: 'a',
            role: Role.assistant,
            text: 'partial',
            incomplete: !failed,
            error: failed ? 'failed' : null,
          ),
        ]);
        await tester.pumpAndSettle();
        expect(voice.reads, isEmpty);
      },
    );
  }

  for (final size in [
    const Size(800, 400),
    const Size(400, 800),
    const Size(400, 400),
  ]) {
    testWidgets('message photo preserves aspect ${size.width}x${size.height}', (
      tester,
    ) async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(Colors.blue, BlendMode.src);
      final picture = recorder.endRecording();
      final image = (await tester.runAsync(
        () => picture.toImage(size.width.toInt(), size.height.toInt()),
      ))!;
      final data = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.png),
      );
      final bytes = data!.buffer.asUint8List();
      image.dispose();
      picture.dispose();
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Images(db, bytes)),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const MessageImage(fileId: 'photo'),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      // Drawn from its attachment (CHAT-52), its shorter side bound to the
      // box's 200 px × DPR, the longer one left to its shape, never
      // enlarged.
      final drawn =
          tester.widget<Image>(find.byType(Image)).image as AttachmentImage;
      expect(drawn.width, 600);
      expect(drawn.height, isNull);
      final target = drawn.targetSize(size.width.round(), size.height.round());
      if (size.width > size.height) {
        expect(target.width, isNull);
        expect(target.height, math.min(600, size.height.round()));
      } else {
        expect(target.width, math.min(600, size.width.round()));
        expect(target.height, isNull);
      }
    });
  }

  testWidgets('unchanged rows are built once across streamed updates', (
    tester,
  ) async {
    final controller = FollowingListController();
    const stable = ChatMessage(
      id: 'stable',
      role: Role.assistant,
      text: 'history',
    );
    final counts = <String, int>{};
    Widget host(ChatMessage changing) => MaterialApp(
      home: Scaffold(
        body: FollowingListView<ChatMessage>(
          conversationId: 'session',
          controller: controller,
          items: [stable, changing],
          idOf: (m) => m.id,
          itemBuilder: (context, message, flash) {
            counts.update(message.id, (value) => value + 1, ifAbsent: () => 1);
            return Text(message.text);
          },
        ),
      ),
    );
    await tester.pumpWidget(
      host(const ChatMessage(id: 'new', role: Role.assistant, text: 'one')),
    );
    await tester.pumpAndSettle();
    for (var delta = 0; delta < 10; delta++) {
      await tester.pumpWidget(
        host(ChatMessage(id: 'new', role: Role.assistant, text: '$delta')),
      );
      await tester.pump();
    }
    expect(counts['stable'], 1);
    expect(counts['new'], 11);
  });
}
