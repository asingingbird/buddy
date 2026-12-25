// Probe (eighteenth review, chat): how many replies' markdown is rebuilt when
// a turn starts and ends (`sending` flips), in a chat of 80 replies? XC-62's
// build has every bubble watch `sending`.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' as w;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  void show(List<ChatMessage> messages, {bool sending = false}) =>
      state = state.copyWith(messages: messages, sending: sending);
}

const _reply = '''
## Heading

Some **bold** prose with `inline code` and a [link](https://example.com).

| A | B | C |
|---|---|---|
| 1 | 2 | 3 |
| 4 | 5 | 6 |

```dart
void main() {
  for (var i = 0; i < 10; i++) {
    print('line \$i');
  }
}
```

- one
- two
- three
''';

void main() {
  for (final count in [30, 80]) {
    testWidgets(
      'REG-286 markdown does not rebuild when sending flips, $count replies',
      (tester) async {
        final errors = <String>[];
        final previous = FlutterError.onError;
        FlutterError.onError = (details) =>
            errors.add(details.exceptionAsString().split('\n').first);
        late AppDatabase db;
        late _Chat chat;
        late ProviderContainer container;
        await tester.runAsync(() async {
          db = AppDatabase(NativeDatabase.memory());
          chat = _Chat();
          container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              chatControllerProvider.overrideWith(() => chat),
            ],
          );
          final providers = ProviderRepo(db);
          await providers.upsertProvider(
            const ent.Provider(
              id: 'p',
              name: 'Test',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.test',
              keyRef: 'key',
            ),
          );
          await providers.upsertModel(
            const ent.Model(
              id: 'm',
              providerId: 'p',
              apiName: 'test',
              displayName: 'Test model',
              caps: ent.ModelCapabilities(),
            ),
          );
          await container.read(providersControllerProvider.future);
          container.read(chatControllerProvider.notifier);
        });
        addTearDown(() async {
          container.dispose();
          await tester.runAsync(db.close);
        });
        final messages = [
          for (var i = 1; i <= count; i++) ...[
            ChatMessage(id: 'u$i', role: Role.user, text: 'Prompt $i'),
            ChatMessage(
              id: 'a$i',
              role: Role.assistant,
              text: '$_reply\nReply $i.',
              modelRef: 'p/m',
            ),
          ],
        ];
        chat.show(messages);
        tester.view.physicalSize = const Size(900, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await tester.pumpAndSettle();
        var builds = 0;
        w.debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is AppMarkdown) builds++;
        };
        addTearDown(() => w.debugOnRebuildDirtyWidget = null);
        final watch = Stopwatch()..start();
        // A turn starts: a new prompt and its empty, streaming reply.
        chat.show([
          ...messages,
          const ChatMessage(id: 'u-new', role: Role.user, text: 'Prompt new'),
          const ChatMessage(
            id: 'a-new',
            role: Role.assistant,
            text: '',
            streaming: true,
          ),
        ], sending: true);
        await tester.pump();
        final startMs = watch.elapsedMilliseconds;
        final atStart = builds;
        builds = 0;
        watch.reset();
        chat.show([
          ...messages,
          const ChatMessage(id: 'u-new', role: Role.user, text: 'Prompt new'),
          const ChatMessage(id: 'a-new', role: Role.assistant, text: 'Done.'),
        ]);
        await tester.pump();
        FlutterError.onError = previous;
        expect(atStart, 0);
        expect(builds, 1);
        expect(errors, isEmpty);
        // ignore: avoid_print
        print(
          'AppMarkdown rebuilds: turn start=$atStart (${startMs}ms), '
          'turn end=$builds (${watch.elapsedMilliseconds}ms), of $count earlier replies; '
          'errors=${errors.length} ${errors.toSet()}',
        );
      },
    );
  }
}
