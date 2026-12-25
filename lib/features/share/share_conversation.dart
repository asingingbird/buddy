import 'dart:typed_data';

import '../../core/text_cut.dart';
import '../../data/attachments/attachment_store.dart';
import '../../domain/image/image.dart' show ReferenceImage;
import '../../domain/llm/llm.dart';
import '../../domain/search/search.dart';
import '../chat/chat_controller.dart';
import '../draw/draw_controller.dart';

/// A picture in a shared turn: a stored attachment, read only when the share
/// is made, bytes already in hand (a Draw reference picture), or a Draw
/// reference whose file is gone.
class ShareImage {
  const ShareImage.stored(String this.id) : bytes = null;
  const ShareImage.inMemory(Uint8List this.bytes) : id = null;

  /// A Draw reference picture whose file is gone, as its card shows the
  /// missing tile in its place: it loads nothing, so the page and the PDF
  /// keep its place as "Picture left out" and Share counts it (owner,
  /// 2026-11-28, DRAW-45.2 A).
  ShareImage.missing() : id = null, bytes = null;

  final String? id;
  final Uint8List? bytes;

  /// Whether this is a place the edit knows is lost ([ShareImage.missing]),
  /// not a picture that may merely fail to load.
  bool get lost => id == null && bytes == null;

  Future<Uint8List?> load(AttachmentStore store) async {
    final id = this.id;
    return bytes ?? (id == null ? null : await store.bytesOf(id));
  }
}

/// One turn of a conversation as it is shared: what the user asked, with the
/// pictures and files they attached, and what came back — a reply with its
/// web sources, Draw's pictures, or why there was nothing.
class ShareTurn {
  const ShareTurn({
    required this.messageIds,
    this.prompt = '',
    this.promptImages = const [],
    this.promptFiles = const [],
    this.reply = '',
    this.citations = const {},
    this.pictures = const [],
    this.failure,
    this.stopped = false,
    this.model,
  });

  /// The ids of the messages (or Draw attempt) this turn was made from, so
  /// the turn a Share button sits under can be found.
  final Set<String> messageIds;

  final String prompt;
  final List<ShareImage> promptImages;

  /// Names of the documents attached to the prompt.
  final List<String> promptFiles;

  /// The reply, as markdown.
  final String reply;

  /// The web sources the reply's `[n]` markers point at, by number.
  final Map<int, Citation> citations;

  /// Draw's generated pictures.
  final List<ShareImage> pictures;

  /// Why the turn has no reply or pictures, when it failed; or, under a
  /// reply that has text, why it was cut short, as Chat says under it: the
  /// output limit, the safety filter or another error (owner, 2026-11-18,
  /// CHAT-48.4 A).
  final String? failure;

  /// The reply was cut off without an error (the user, the app or the OS
  /// stopped it): marked Stopped under it, in grey, as Chat marks it (owner,
  /// 2026-11-18, CHAT-48.4 A).
  final bool stopped;

  /// The display name of the model that answered.
  final String? model;

  int get pictureCount => promptImages.length + pictures.length;
}

/// The turns chosen to share, under the conversation's title and date.
class ShareConversation {
  const ShareConversation({
    required this.title,
    required this.date,
    required this.turns,
  });

  final String title;
  final DateTime date;
  final List<ShareTurn> turns;
}

/// Reads every picture in [conversation] once, by the image it came from;
/// a picture that can no longer be read is left out.
Future<Map<ShareImage, Uint8List>> loadShareImages(
  ShareConversation conversation,
  AttachmentStore store,
) async {
  final images = <ShareImage, Uint8List>{};
  for (final turn in conversation.turns) {
    for (final image in [...turn.promptImages, ...turn.pictures]) {
      final bytes = await image.load(store);
      if (bytes != null) images[image] = bytes;
    }
  }
  return images;
}

/// The words a share is made with, in the user's language.
class ShareLabels {
  const ShareLabels({
    required this.subtitle,
    required this.disclaimer,
    required this.footer,
    required this.sources,
    required this.codeTitle,
    required this.stopped,
    required this.pictureLeftOut,
  });

  /// Under the title: the date and how many turns.
  final String subtitle;

  /// Under the title, after [subtitle]: that the replies were made by AI.
  final String disclaimer;
  final String footer;

  /// Heading of a reply's web sources.
  final String sources;

  /// What a code block that names no language is called.
  final String codeTitle;

  /// Under a reply cut off without an error ([ShareTurn.stopped]): Chat's
  /// Stopped.
  final String stopped;

  /// In the place of a picture left out of the page, under the
  /// broken-picture glyph (CHAT-56.5 A).
  final String pictureLeftOut;
}

/// Chat messages as turns: each prompt with the reply that follows it. A
/// reply with no prompt before it (an agent's greeting, or a second reply in
/// a row) is a turn of its own. A reply still streaming is shared as far as
/// it has got; one the user hid is left out, as it is on screen. A reply cut
/// short takes the line Chat shows under it: its own error ([errorText]: the
/// output limit, the safety filter or whatever else ended it), or Stopped
/// when it has none (owner, 2026-11-18, CHAT-48.4 A).
List<ShareTurn> chatShareTurns(
  List<ChatMessage> messages, {
  required String? Function(String? modelRef) modelName,
  required String Function(String error) errorText,
}) {
  final turns = <ShareTurn>[];
  ChatMessage? prompt;
  void add({ChatMessage? reply}) {
    final user = prompt;
    final error = reply?.error;
    turns.add(
      ShareTurn(
        messageIds: {?user?.id, ?reply?.id},
        prompt: user?.text ?? '',
        promptImages: [
          for (final id in user?.imageFileIds ?? const <String>[])
            ShareImage.stored(id),
        ],
        promptFiles: [
          for (final d in [...?user?.docFiles]) d.name,
        ],
        reply: reply?.text ?? '',
        citations: reply?.citations ?? const {},
        failure: error == null ? null : errorText(error),
        stopped:
            reply != null &&
            reply.incomplete &&
            !reply.streaming &&
            error == null,
        model: reply == null ? null : modelName(reply.modelRef),
      ),
    );
    prompt = null;
  }

  for (final message in messages) {
    if (message.role == Role.user) {
      if (prompt != null) add();
      prompt = message;
    } else if (!message.hidden) {
      add(reply: message);
    }
  }
  if (prompt != null) add();
  return turns;
}

/// Draw attempts as turns: each prompt with its reference pictures, and the
/// pictures it made (the version on show), or why it made none. A card the
/// user hid shares its prompt only, as it shows on screen, and a reference
/// that [isHiddenCopy] (a copy of a hidden picture) is left out. A reference
/// whose file is gone keeps its place, as on its card (owner, 2026-11-28,
/// DRAW-45.2 A).
List<ShareTurn> drawShareTurns(
  List<DrawAttempt> attempts, {
  required bool Function(ReferenceImage reference) isHiddenCopy,
  required String? Function(String modelRef) modelName,
  required String? Function(DrawAttempt attempt) failure,
}) => [
  for (final attempt in attempts)
    ShareTurn(
      messageIds: {attempt.id},
      prompt: attempt.request.prompt,
      promptImages: [
        for (final r in attempt.request.referencePlaces)
          if (r == null)
            ShareImage.missing()
          else if (!isHiddenCopy(r))
            ShareImage.inMemory(r.bytes),
      ],
      pictures: [
        if (!attempt.hidden)
          for (final c in attempt.candidates) ShareImage.stored(c.fileId),
      ],
      failure: attempt.hidden ? null : failure(attempt),
      model: attempt.hidden ? null : modelName(attempt.request.modelRef),
    ),
];

/// [title] made safe as a file name: no path separators or characters the
/// file systems reject, at most 80 characters, and never empty.
String shareFileName(String title) {
  final cleaned = title
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final cut = cleaned.length > 80
      ? prefixKeepingPairs(cleaned, 80).trim()
      : cleaned;
  return cut.isEmpty ? 'Buddy' : cut;
}
