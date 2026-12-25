import 'dart:async';
import 'dart:io';

import 'package:buddy/app/router.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

void main() {
  // DesktopDrop installs a process-level channel listener in its first init.
  // Keep every native scenario in that same widget-test zone, not later tests
  // whose messages would otherwise return to an already-finished fake clock.
  testWidgets(
    'native Linux drops respect root dialogs, drawers and menu history',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final cover in ['dialog', 'drawer', 'menu']) {
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('drop-modal-'),
        ))!;
        final originalPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        final db = (await tester.runAsync(returningUserDatabase))!;
        final store = AttachmentStore(db);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(store),
            chatControllerProvider.overrideWith(_Chat.new),
          ],
        );
        final router = container.read(routerProvider);
        try {
          await tester.runAsync(() async {
            final repo = ProviderRepo(db);
            await repo.upsertProvider(
              const ent.Provider(
                id: 'p',
                name: 'Test',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://example.test',
                keyRef: 'key',
              ),
            );
            await repo.upsertModel(
              const ent.Model(
                id: 'm',
                providerId: 'p',
                apiName: 'model',
                displayName: 'Test',
                caps: ent.ModelCapabilities(vision: true),
              ),
            );
            await container.read(providersControllerProvider.future);
          });
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: l10nRouterHost(router),
            ),
          );
          await tester.pumpAndSettle();
          final context = tester.element(find.byType(ChatScreen));
          if (cover == 'dialog') {
            unawaited(
              showDialog<void>(
                context: context,
                builder: (_) =>
                    const AlertDialog(content: Text('Covered draft')),
              ),
            );
          } else if (cover == 'drawer') {
            tester
                .state<ScaffoldState>(
                  find
                      .descendant(
                        of: find.byType(ChatScreen),
                        matching: find.byType(Scaffold),
                      )
                      .first,
                )
                .openDrawer();
          } else {
            ModalRoute.of(context)!.addLocalHistoryEntry(LocalHistoryEntry());
          }
          await tester.pumpAndSettle();
          final target = find
              .descendant(
                of: find.byType(ChatInputBar),
                matching: find.byType(DropTarget),
              )
              .first;
          final source = File('${root.path}/native.png');
          await tester.runAsync(
            () => source.writeAsBytes(
              image.encodePng(image.Image(width: 2, height: 2)),
            ),
          );
          Future<void> nativeDrop() async {
            final point = tester.getRect(target).center;
            const channel = MethodChannel('desktop_drop');
            Future<void> send(String method, Object arguments) async {
              final reply = Completer<void>();
              tester.binding.channelBuffers.push(
                channel.name,
                channel.codec.encodeMethodCall(MethodCall(method, arguments)),
                (_) => reply.complete(),
              );
              final deadline = DateTime.now().add(const Duration(seconds: 8));
              while (!reply.isCompleted && DateTime.now().isBefore(deadline)) {
                await tester.pump(const Duration(milliseconds: 10));
                await tester.runAsync(
                  () => Future<void>.delayed(const Duration(milliseconds: 10)),
                );
              }
              expect(reply.isCompleted, isTrue, reason: '$method native reply');
            }

            await send('entered', [point.dx, point.dy]);
            await send('updated', [point.dx, point.dy]);
            await tester.pump();
            await send('performOperation_linux', [
              source.uri.toString(),
              [point.dx, point.dy],
            ]);
            await tester.pump();
          }

          expect(
            tester.widget<DropTarget>(target).enable,
            isFalse,
            reason: cover,
          );
          await nativeDrop();
          expect(
            tester
                .widget<ChatInputBar>(find.byType(ChatInputBar))
                .pendingImages,
            isEmpty,
            reason: cover,
          );
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(
            tester.widget<DropTarget>(target).enable,
            isTrue,
            reason: cover,
          );
          await nativeDrop();
          final deadline = DateTime.now().add(const Duration(seconds: 8));
          while (tester
                  .widget<ChatInputBar>(find.byType(ChatInputBar))
                  .pendingImages
                  .isEmpty &&
              DateTime.now().isBefore(deadline)) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(
            tester
                .widget<ChatInputBar>(find.byType(ChatInputBar))
                .pendingImages,
            hasLength(1),
            reason: cover,
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          container.dispose();
          await tester.runAsync(db.close);
          PathProviderPlatform.instance = originalPaths;
          await tester.runAsync(() => root.delete(recursive: true));
        }
      }
    },
    // Drops are desktop-only (REG-136); the widget-test default is Android.
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
