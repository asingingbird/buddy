import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/search/key_health.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

ProviderContainer _container(AppDatabase db) =>
    ProviderContainer(overrides: [appDatabaseProvider.overrideWithValue(db)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  test('rateLimited blocks the key; isBlocked true', () {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    final fp = keyFingerprint('key-1');

    expect(h.isBlocked(fp), isFalse);
    h.report('tavily', fp, SearchErrorKind.rateLimited);
    expect(h.isBlocked(fp), isTrue);
    expect(h.healthOf(fp)?.status, KeyHealthStatus.rateLimited);
  });

  test('success clears an in-memory rate-limit', () {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    final fp = keyFingerprint('key-1');

    h.report('tavily', fp, SearchErrorKind.rateLimited);
    expect(h.isBlocked(fp), isTrue);
    h.report('tavily', fp, null); // a later success
    expect(h.isBlocked(fp), isFalse);
  });

  test('authInvalid is sticky and NOT cleared by a plain success report', () {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    final fp = keyFingerprint('bad-key');

    h.report('tavily', fp, SearchErrorKind.authInvalid);
    expect(h.isBlocked(fp), isTrue);
    // A success report only clears rateLimited, never sticky authInvalid.
    h.report('tavily', fp, null);
    expect(h.healthOf(fp)?.status, KeyHealthStatus.authInvalid);
  });

  test('authInvalid persists across a fresh notifier (same DB)', () async {
    final fp = keyFingerprint('bad-key');
    {
      final c = _container(db);
      c
          .read(engineHealthProvider.notifier)
          .report('tavily', fp, SearchErrorKind.authInvalid);
      // let the fire-and-forget persist write settle
      await Future<void>.delayed(const Duration(milliseconds: 20));
      c.dispose();
    }
    // A brand-new container over the SAME db should reload the auth mark.
    final c2 = _container(db);
    addTearDown(c2.dispose);
    final h2 = c2.read(engineHealthProvider.notifier);
    await Future<void>.delayed(
      const Duration(milliseconds: 20),
    ); // _loadPersistedAuth
    expect(h2.healthOf(fp)?.status, KeyHealthStatus.authInvalid);
  });

  test('transient/other reports never block the key', () {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    final fp = keyFingerprint('key-1');

    h.report('tavily', fp, SearchErrorKind.transient);
    h.report('tavily', fp, SearchErrorKind.other);
    expect(h.isBlocked(fp), isFalse);
  });

  test('pruneTo drops health for fingerprints no longer present', () async {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    final keep = keyFingerprint('keep');
    final drop = keyFingerprint('drop');

    h.report('tavily', keep, SearchErrorKind.rateLimited);
    h.report('tavily', drop, SearchErrorKind.rateLimited);
    expect(h.isBlocked(keep), isTrue);
    expect(h.isBlocked(drop), isTrue);

    await h.pruneTo({keep}); // 'drop' no longer exists
    expect(h.isBlocked(keep), isTrue);
    expect(h.isBlocked(drop), isFalse);
  });

  test('keyless (empty fingerprint) is never blocked', () {
    final c = _container(db);
    addTearDown(c.dispose);
    final h = c.read(engineHealthProvider.notifier);
    h.report('parallel', '', SearchErrorKind.rateLimited); // no-op
    expect(h.isBlocked(''), isFalse);
  });

  group('a keyless engine is tracked but never announced', () {
    // The warning tells the user to refresh a key in Settings. For an engine
    // with no key that is nonsense: nothing to refresh, nothing they did, and
    // nothing to do — its limit lifts on its own, the block expires on the
    // same timer, and the chain already fell through to the next engine, so
    // the search succeeded anyway.
    test('it still backs off, so it is not re-probed every search', () {
      final c = _container(db);
      addTearDown(c.dispose);
      final h = c.read(engineHealthProvider.notifier);
      final fp = keylessFingerprint('exa');

      h.report('exa', fp, SearchErrorKind.rateLimited);

      expect(h.isBlocked(fp), isTrue);
      expect(h.healthOf(fp)?.status, KeyHealthStatus.rateLimited);
    });

    test('but it raises no notification', () {
      final c = _container(db);
      addTearDown(c.dispose);
      final before = c.read(notificationServiceProvider).length;

      c
          .read(engineHealthProvider.notifier)
          .report(
            'exa',
            keylessFingerprint('exa'),
            SearchErrorKind.rateLimited,
          );

      expect(
        c.read(notificationServiceProvider).length,
        before,
        reason: 'there is no key to refresh, so there is nothing to say',
      );
    });

    test('a KEYED engine still warns — that one is actionable', () {
      final c = _container(db);
      addTearDown(c.dispose);
      final before = c.read(notificationServiceProvider).length;

      c
          .read(engineHealthProvider.notifier)
          .report('tavily', keyFingerprint('k'), SearchErrorKind.rateLimited);

      expect(c.read(notificationServiceProvider).length, greaterThan(before));
    });

    test('the synthetic id cannot collide with a real fingerprint', () {
      // keyFingerprint is hex; the keyless id is prefixed with "engine:".
      expect(keylessFingerprint('exa'), startsWith(kKeylessFingerprintPrefix));
      expect(
        keyFingerprint('anything'),
        isNot(startsWith(kKeylessFingerprintPrefix)),
      );
    });
  });
}
