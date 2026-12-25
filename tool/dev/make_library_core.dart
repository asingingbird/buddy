// Writes a made-up Buddy library through Buddy's own code: the app's drift
// database (lib/data/db), its repositories and attachment folders for the
// chats, pictures and Call clips, and its own backup writer (ConfigService)
// for a .bbk. Nothing here knows a table's columns by name beyond what the
// repositories take, so a schema change breaks the build of this file, not
// the library it writes. The same seed writes the same library, byte for
// byte; see tool/dev/README.md. Not shipped.
//
// This file needs the Flutter engine (drift, path_provider), so
// tool/dev/make_library.dart runs tool/dev/make_library_run.dart under
// `flutter test`; the tests are test/tool_make_library_test.dart.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' as db;
import 'package:buddy/data/db/database_file.dart';
import 'package:buddy/data/db/private_data_directory.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/backup_v3_frames.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:buddy/services/crypto/passphrase_policy.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const _mib = 1024 * 1024;

/// The folder name Buddy uses inside an XDG data home on Linux
/// (lib/core/buddy_path_provider_linux.dart).
const libraryFolderName = 'io.github.asingingbird.buddy';

/// What a run wrote.
class LibraryReport {
  const LibraryReport({
    required this.dataFolder,
    required this.sizeMiB,
    required this.seed,
    required this.chats,
    required this.messages,
    required this.pictures,
    required this.pictureBytes,
    required this.callSessions,
    required this.callTurns,
    required this.clips,
    required this.clipBytes,
    required this.databaseBytes,
    required this.largestChatPictureBytes,
    required this.totalBytes,
  });

  final String dataFolder;
  final int sizeMiB;
  final int seed;
  final int chats;
  final int messages;
  final int pictures;
  final int pictureBytes;
  final int callSessions;
  final int callTurns;
  final int clips;
  final int clipBytes;
  final int databaseBytes;

  /// The pictures of the chat that holds the most. A backup cuts each chat's
  /// history into chunks of at most 256 MiB, and each Call session and the
  /// settings into chunks of their own; so chats this big are what make one
  /// history span several chunks.
  final int largestChatPictureBytes;

  /// Every file under the data folder.
  final int totalBytes;

  String describe({bool showFolder = true}) {
    String mib(int bytes) => '${(bytes / _mib).toStringAsFixed(1)} MiB';
    return [
      if (showFolder)
        'Data folder: $dataFolder'
      else
        'Library: a temporary folder, removed',
      'Asked for $sizeMiB MiB, seed $seed; wrote ${mib(totalBytes)} '
          '($totalBytes bytes)',
      'Database (buddy.ba): ${mib(databaseBytes)}',
      'Chats: $chats with $messages messages',
      'Pictures (attachments/): $pictures, ${mib(pictureBytes)}',
      'Call sessions: $callSessions with $callTurns turns, '
          '$clips clips (call_audio/), ${mib(clipBytes)}',
      'Largest chat: ${mib(largestChatPictureBytes)} of pictures; a backup '
          'cuts each chat into chunks of at most 256 MiB.',
    ].join('\n');
  }
}

/// How to start Buddy on a library made in [folder], the report's last
/// lines. Linux Buddy runs once in a session (linux/runner/my_application.cc
/// registers its application ID), so a launch while it runs only brings that
/// Buddy forward, on its own library. Its temporary files go in the XDG cache
/// folder (buddy_temp_dir.dart), so that gets a folder of its own too, beside
/// [folder] as in tool/dev/README.md.
String libraryLaunchNote(String folder) {
  final cache = p.join(p.dirname(folder), 'cache');
  return 'Quit Buddy first: while it runs, starting it again only brings '
      'that Buddy forward, on its own library.\n'
      'Then use this one as a disposable XDG data home:\n'
      '  XDG_DATA_HOME=$folder XDG_CACHE_HOME=$cache <Buddy>\n';
}

/// What a backup run wrote: the library it was made from and the file.
class BackupReport {
  const BackupReport({
    required this.library,
    required this.file,
    required this.fileBytes,
    required this.chunks,
    required this.iterations,
  });
  final LibraryReport library;
  final String file;
  final int fileBytes;
  final int chunks;
  final int iterations;

  String describe() =>
      '${library.describe(showFolder: false)}\n'
      'Backup: $file\n'
      '  ${(fileBytes / _mib).toStringAsFixed(1)} MiB ($fileBytes bytes), '
      '$chunks chunk${chunks == 1 ? '' : 's'} (read back from its header), '
      '$iterations key rounds\n'
      '  made with the passphrase you gave; the file holds no key and no '
      'provider.';
}

class _FixedPaths extends PathProviderPlatform {
  _FixedPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _MemoryKeys implements SecureKeyStore {
  final _values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      _values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => _values[keyRef];
  @override
  Future<bool> has(String keyRef) async => _values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => _values.remove(keyRef);
}

/// Runs [body] with Buddy's data folder pointing at [support] only.
Future<T> _withSupport<T>(Directory support, Future<T> Function() body) async {
  final previous = PathProviderPlatform.instance;
  PathProviderPlatform.instance = _FixedPaths(support.path);
  try {
    return await body();
  } finally {
    PathProviderPlatform.instance = previous;
  }
}

// ---------------------------------------------------------------------------
// Made-up content. Everything below draws from one seeded Random, in a fixed
// order, and from no clock, so the same seed gives the same library.

const _words = [
  'morning',
  'library',
  'recipe',
  'travel',
  'budget',
  'garden',
  'meeting',
  'python',
  'sketch',
  'weather',
  'planet',
  'coffee',
  'journal',
  'station',
  'invoice',
  'puzzle',
  'guitar',
  'harbor',
  'network',
  'orchard',
  'lantern',
  'summary',
  'schedule',
  'bridge',
  'compass',
  'notebook',
  'festival',
  'engine',
  'window',
  'market',
  'story',
  'mirror',
  'river',
  'signal',
  'ticket',
  'valley',
  'the',
  'a',
  'of',
  'and',
  'to',
  'in',
  'is',
  'for',
  'with',
  'on',
  'that',
  'it',
  'how',
  'why',
  'can',
  'you',
  'explain',
  'write',
  'list',
  'compare',
  'about',
];

String _sentence(Random random, int minWords, int maxWords) {
  final count = minWords + random.nextInt(maxWords - minWords + 1);
  final out = StringBuffer();
  for (var i = 0; i < count; i++) {
    if (i > 0) out.write(' ');
    out.write(_words[random.nextInt(_words.length)]);
  }
  final text = out.toString();
  return '${text[0].toUpperCase()}${text.substring(1)}.';
}

String _paragraphs(Random random, int targetChars) {
  final out = StringBuffer();
  while (out.length < targetChars) {
    if (out.isNotEmpty) out.write(random.nextInt(5) == 0 ? '\n\n' : ' ');
    out.write(_sentence(random, 6, 18));
  }
  return out.toString();
}

Uint8List _noise(Random random, int length) {
  final bytes = Uint8List(length);
  final words = bytes.buffer.asUint32List(0, length ~/ 4);
  for (var i = 0; i < words.length; i++) {
    words[i] = random.nextInt(0x100000000);
  }
  for (var i = words.length * 4; i < length; i++) {
    bytes[i] = random.nextInt(256);
  }
  return bytes;
}

/// A PNG of random pixels, stored without compression, so it is [target]
/// bytes to within a few hundred (the picture can't be compressed smaller,
/// as a photo can't).
Uint8List _randomPng(Random random, int target) {
  final pixels = max(64 * 64, (target - 512) ~/ 3);
  final width = min(2048, max(64, sqrt(pixels).floor()));
  final height = max(64, pixels ~/ width);
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: _noise(random, width * height * 3).buffer,
    numChannels: 3,
  );
  return img.encodePng(image, level: 0);
}

/// A 16 kHz mono 16-bit WAV of random samples, [target] bytes long.
Uint8List _randomWav(Random random, int target) {
  final data = max(1024, target - 44) & ~1;
  final bytes = Uint8List(44 + data);
  final header = ByteData.sublistView(bytes);
  void tag(int at, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes[at + i] = text.codeUnitAt(i);
    }
  }

  tag(0, 'RIFF');
  header.setUint32(4, 36 + data, Endian.little);
  tag(8, 'WAVEfmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, 1, Endian.little); // mono
  header.setUint32(24, 16000, Endian.little);
  header.setUint32(28, 32000, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  header.setUint32(40, data, Endian.little);
  bytes.setRange(44, 44 + data, _noise(random, data));
  return bytes;
}

/// Splits [total] into [parts] seeded sizes between [low] and [high] that
/// add up to exactly [total] (the last one takes the rest, kept in range
/// where it can be).
List<int> _split(Random random, int total, int low, int high) {
  final sizes = <int>[];
  var left = total;
  while (left > 0) {
    if (left <= high + low) {
      sizes.add(left);
      break;
    }
    final size = low + random.nextInt(high - low + 1);
    sizes.add(size);
    left -= size;
  }
  return sizes;
}

int _treeBytes(Directory dir) {
  var total = 0;
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File) total += entity.lengthSync();
  }
  return total;
}

/// Writes the library into [support], which must be missing or empty (the
/// caller has already refused any real data folder; this does not look at
/// anything outside [support]). [sizeMiB] is the size of the whole folder.
///
/// What it holds, in rough shares of that size: random pictures in
/// `attachments/`, each attached to a chat message and counted by the
/// attachment's reference count; Call clips in `call_audio/`, one per
/// learner turn; and the chats and Call sessions in `buddy.ba`. It makes no
/// provider, key or setting, so a backup of it has none and the app asks
/// for a provider as it does on a fresh install.
Future<LibraryReport> writeLibrary(
  Directory support, {
  required int sizeMiB,
  int seed = 1,
  int? chats,
}) async {
  if (sizeMiB < 1) throw ArgumentError.value(sizeMiB, 'sizeMiB', 'at least 1');
  if (support.existsSync() && support.listSync().isNotEmpty) {
    throw StateError('${support.path} is not empty');
  }
  await makeDataDirectoryPrivate(support);
  return _withSupport(
    support,
    () => _writeLibrary(support, sizeMiB, seed, chats),
  );
}

Future<LibraryReport> _writeLibrary(
  Directory support,
  int sizeMiB,
  int seed,
  int? chats,
) async {
  final random = Random(seed);
  final total = sizeMiB * _mib;
  // Shares of the folder: the database takes what its text takes (the search
  // index makes it about three times the text), clips 12% and pictures the
  // rest; a last picture tops the folder up to the size asked for.
  final textChars = max(24 * 1024, (total * 0.012).round());
  final clipTotal = (total * 0.12).round();
  final pictureTotal = (total * 0.70).round();

  final pictureSizes = _split(
    random,
    pictureTotal,
    max(48 * 1024, pictureTotal ~/ 400),
    max(96 * 1024, min(3 * _mib, pictureTotal ~/ 4)),
  );
  final clipSizes = _split(
    random,
    clipTotal,
    max(8 * 1024, clipTotal ~/ 300),
    max(16 * 1024, min(900 * 1024, clipTotal ~/ 4)),
  );

  final database = db.AppDatabase(
    NativeDatabase(File(databasePathIn(support))),
  );
  try {
    final sessions = SessionRepo(database);
    final calls = CallRepo(database);
    // A fixed moment, not the clock: every time in the library follows from
    // the seed.
    final epoch = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
    var tick = 0;
    int next() => epoch + (tick++) * 60 * 1000;

    final attachmentsDir = Directory(p.join(support.path, 'attachments'))
      ..createSync(recursive: true);
    var pictureBytes = 0;
    final pictureIds = <String>[];
    final chatPictures = <String, int>{};
    Future<String> addPicture(int size, String chat) async {
      final bytes = _randomPng(random, size);
      // The id has the shape AttachmentStore.freshId gives, with a run mark
      // no real run has: the launch sweep takes it for an earlier run's.
      final id =
          '${(epoch * 1000 + pictureIds.length).toString().padLeft(16, '0')}'
          '-${pictureIds.length.toString().padLeft(10, '0')}-5eed';
      final size2 = img.decodePng(bytes)!;
      File(p.join(attachmentsDir.path, '$id.png')).writeAsBytesSync(bytes);
      await database
          .into(database.attachments)
          .insert(
            db.AttachmentsCompanion.insert(
              id: id,
              path: '$id.png',
              mime: 'image/png',
              bytes: bytes.length,
              width: Value(size2.width),
              height: Value(size2.height),
              refCount: const Value(1),
              createdAt: next(),
            ),
          );
      pictureBytes += bytes.length;
      chatPictures.update(
        chat,
        (n) => n + bytes.length,
        ifAbsent: () => bytes.length,
      );
      pictureIds.add(id);
      return id;
    }

    // Chats: long histories, pictures spread over them.
    final chatCount = chats ?? max(2, (sizeMiB / 8).round());
    final perChat = max(
      8,
      textChars ~/ chatCount ~/ 450,
    ); // messages, at about 450 characters
    var messages = 0;
    var pictureAt = 0;
    final pictureEvery = max(1, (chatCount * perChat) ~/ pictureSizes.length);
    for (var c = 0; c < chatCount; c++) {
      final id = 'chat-${c.toString().padLeft(4, '0')}';
      final created = next();
      await database.transaction(() async {
        await sessions.upsertSession(
          SessionRow(
            id: id,
            title: _sentence(random, 2, 5).replaceAll('.', ''),
            createdAt: created,
            updatedAt: created,
            pinned: c % 17 == 0,
          ),
        );
        final count = perChat ~/ 2 + random.nextInt(perChat + 1);
        for (var m = 0; m < count; m++) {
          final user = m.isEven;
          final parts = <ContentPart>[
            TextPart(_paragraphs(random, 80 + random.nextInt(700))),
          ];
          if (user &&
              pictureAt < pictureSizes.length &&
              (messages + m) % pictureEvery == 0) {
            parts.add(
              ImagePart(await addPicture(pictureSizes[pictureAt++], id)),
            );
          }
          await sessions.insertMessage(
            StoredMessage(
              id: '$id-m${m.toString().padLeft(4, '0')}',
              sessionId: id,
              message: Message(
                role: user ? Role.user : Role.assistant,
                parts: parts,
              ),
              createdAt: next(),
            ),
          );
        }
        messages += count;
      });
    }
    // Pictures the spread did not reach go onto the last chat.
    final last = 'chat-${(chatCount - 1).toString().padLeft(4, '0')}';
    var extra = 0;
    while (pictureAt < pictureSizes.length) {
      final parts = <ContentPart>[
        TextPart(_paragraphs(random, 120)),
        ImagePart(await addPicture(pictureSizes[pictureAt++], last)),
      ];
      await sessions.insertMessage(
        StoredMessage(
          id: '$last-x${(extra++).toString().padLeft(4, '0')}',
          sessionId: last,
          message: Message(role: Role.user, parts: parts),
          createdAt: next(),
        ),
      );
      messages++;
    }

    // Call: sessions of paired turns; the learner's turn has the clip.
    final audioDir = Directory(p.join(support.path, 'call_audio'))
      ..createSync(recursive: true);
    var clipBytes = 0;
    var turns = 0;
    var callsMade = 0;
    final callCount = max(1, (clipSizes.length / 6).ceil());
    var clipAt = 0;
    for (var s = 0; s < callCount && clipAt < clipSizes.length; s++) {
      final id = 'call-${s.toString().padLeft(4, '0')}';
      final created = next();
      callsMade++;
      await database.transaction(() async {
        var seq = 0;
        final inSession = min(6, clipSizes.length - clipAt);
        await calls.upsertSessionRow(
          CallSessionRow(
            id: id,
            language: s.isEven ? 'en' : 'zh',
            title: _sentence(random, 2, 4).replaceAll('.', ''),
            createdAt: created,
            updatedAt: created,
          ),
        );
        for (var t = 0; t < inSession; t++) {
          final clip = '$id-turn$t.wav';
          final wav = _randomWav(random, clipSizes[clipAt++]);
          File(p.join(audioDir.path, clip)).writeAsBytesSync(wav);
          clipBytes += wav.length;
          await calls.upsertTurnRow(
            CallTurnRow(
              id: '$id-u$t',
              sessionId: id,
              role: 'user',
              content: _sentence(random, 5, 14),
              cancelled: false,
              seq: seq++,
              createdAt: next(),
              audioPath: clip,
              grammarScore: 60 + random.nextInt(41),
            ),
          );
          await calls.upsertTurnRow(
            CallTurnRow(
              id: '$id-a$t',
              sessionId: id,
              role: 'assistant',
              content: _paragraphs(random, 120),
              cancelled: false,
              seq: seq++,
              createdAt: next(),
            ),
          );
          turns += 2;
        }
      });
    }

    // Top up: one more picture, on the last chat, takes the folder to the
    // size asked for (the database and the folders' own sizes are known now).
    await database.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    final missing = total - _treeBytes(support);
    if (missing > 32 * 1024) {
      final id = await addPicture(missing, last);
      await sessions.insertMessage(
        StoredMessage(
          id: '$last-x${(extra++).toString().padLeft(4, '0')}',
          sessionId: last,
          message: Message(
            role: Role.user,
            parts: [const TextPart('One more picture.'), ImagePart(id)],
          ),
          createdAt: next(),
        ),
      );
      messages++;
    }
    await database.close();
    final dbFile = File(databasePathIn(support));
    return LibraryReport(
      dataFolder: support.path,
      sizeMiB: sizeMiB,
      seed: seed,
      chats: chatCount,
      messages: messages,
      pictures: pictureIds.length,
      pictureBytes: pictureBytes,
      callSessions: callsMade,
      callTurns: turns,
      clips: clipAt,
      clipBytes: clipBytes,
      databaseBytes: dbFile.lengthSync(),
      largestChatPictureBytes: chatPictures.values.fold(0, max),
      totalBytes: _treeBytes(support),
    );
  } catch (_) {
    await database.close();
    rethrow;
  }
}

/// Makes a library of [sizeMiB] in [work] (a missing or empty folder, which
/// the caller deletes afterwards) and writes a .bbk of all of it to [out],
/// locked with [passphrase], with Buddy's own backup writer and its normal
/// key derivation. Reads the header back with the passphrase for the chunk
/// count. [iterations] defaults to what the app uses.
Future<BackupReport> writeBackup(
  File out,
  Directory work, {
  required int sizeMiB,
  required String passphrase,
  int seed = 1,
  int? chats,
  int iterations = backupDefaultIterations,
}) async {
  if (out.existsSync()) throw StateError('${out.path} exists');
  // Before the slow part: the app's own rule for a backup passphrase.
  await CommonPasswords.load();
  if (passphrase.length < kMinBackupPassphraseLength ||
      !isPassphraseStrongEnough(passphrase)) {
    throw ArgumentError(
      'The passphrase is too weak for a Buddy backup: at least '
      '$kMinBackupPassphraseLength characters with upper and lower case, a '
      'digit and a symbol, and not a common password.',
    );
  }
  final support = Directory(p.join(work.path, libraryFolderName));
  final library = await writeLibrary(
    support,
    sizeMiB: sizeMiB,
    seed: seed,
    chats: chats,
  );
  // The test suite swaps a fast stand-in key derivation in; a backup that
  // the real app opens needs the real one.
  // ignore: invalid_use_of_visible_for_testing_member
  final previousKey = backupKeyDerivation;
  // ignore: invalid_use_of_visible_for_testing_member
  backupKeyDerivation = backupPbkdf2Key;
  try {
    return await _withSupport(support, () async {
      final database = db.AppDatabase(
        NativeDatabase(File(databasePathIn(support))),
      );
      try {
        final keys = _MemoryKeys();
        final settings = SettingsRepo(database);
        final service = ConfigService(
          ProviderRepo(database),
          SessionRepo(database),
          DrawingsRepo(database),
          AttachmentStore(database),
          SearchConfigRepo(settings, keys),
          settings,
          null,
          CallRepo(database),
          keys,
        );
        final plan = await service.prepareBackup(
          const BackupSelection(
            providers: false,
            settings: false,
            secrets: false,
            chatIds: null,
            drawIds: null,
            callIds: null,
          ),
        );
        await service.exportBackup(
          out,
          plan,
          passphrase,
          iterations: iterations,
        );
      } finally {
        await database.close();
      }
      final header = await BackupV3.preview(out, passphrase);
      return BackupReport(
        library: library,
        file: out.path,
        fileBytes: out.lengthSync(),
        chunks: header['chunkCount'] as int,
        iterations: iterations,
      );
    });
  } finally {
    // ignore: invalid_use_of_visible_for_testing_member
    backupKeyDerivation = previousKey;
  }
}
