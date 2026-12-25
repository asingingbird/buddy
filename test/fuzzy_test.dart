import 'package:buddy/core/fuzzy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exact and substring score highest', () {
    expect(fuzzyScore('gpt-4o', 'gpt-4o'), 1000);
    expect(fuzzyScore('4o', 'gpt-4o'), isNotNull);
    expect(fuzzyScore('gpt', 'gpt-4o')! > fuzzyScore('4o', 'gpt-4o')!, isTrue);
  });

  test('subsequence (typo-tolerant) matches', () {
    expect(fuzzyMatches('gpt4o', 'gpt-4o'), isTrue); // skips the dash
    expect(fuzzyMatches('dpsk', 'deepseek'), isTrue);
    expect(fuzzyMatches('cld', 'claude'), isTrue);
  });

  test('non-matches return null', () {
    expect(fuzzyScore('xyz', 'gpt-4o'), isNull);
    expect(fuzzyScore('oxy', 'gpt-4o'), isNull); // wrong order
  });

  test('empty query matches everything', () {
    expect(fuzzyScore('', 'anything'), 0);
  });

  test('ranking: substring beats scattered subsequence', () {
    final sub = fuzzyScore('deep', 'deepseek')!; // substring
    final scattered = fuzzyScore('dpsk', 'deepseek')!; // subsequence
    expect(sub > scattered, isTrue);
  });

  // UNC-398: a subsequence's score grew with the query's length, so a
  // pasted model id ranked a gapped match over the model it names.
  test('a long pasted id ranks its own model first', () {
    for (final (q, named, other) in const [
      (
        'gpt-4o-search-preview-2025-03-11',
        'openai/gpt-4o-search-preview-2025-03-11',
        'openai/gpt-4o-mini-search-preview-2025-03-11',
      ),
      (
        'gpt-4o-realtime-preview-2024-12-17',
        'openai/gpt-4o-realtime-preview-2024-12-17',
        'openai/gpt-4o-mini-realtime-preview-2024-12-17',
      ),
      (
        'gemini-2.5-flash-preview-09-2025',
        'google/gemini-2.5-flash-preview-09-2025',
        'google/gemini-2.5-flash-lite-preview-09-2025',
      ),
      (
        'meta-llama/llama-3.1-405b-instruct-turbo',
        'meta-llama/llama-3.1-405b-instruct-turbo',
        'meta-llama/Meta-Llama-3.1-405B-Instruct-Turbo',
      ),
    ]) {
      expect(fuzzyScore(q, other), isNotNull, reason: other);
      expect(fuzzyScore(q, named)! > fuzzyScore(q, other)!, isTrue, reason: q);
    }
  });

  test('exact > substring > subsequence for queries of any length', () {
    const letters = 'abcdefghijklmnopqrstuvwxyz0123456789-./';
    for (var n = 1; n <= 100; n++) {
      final q = [
        for (var i = 0; i < n; i++) letters[i % letters.length],
      ].join();
      final exact = fuzzyScore(q, q)!;
      // The weakest substring: one far into a long target.
      final lateSubstring = fuzzyScore(q, '${'_' * 1000}$q')!;
      final earlySubstring = fuzzyScore(q, '_$q')!;
      // The strongest subsequence: one gap, right after the first letter.
      final subsequence = n < 2
          ? null
          : fuzzyScore(q, '${q[0]}_${q.substring(1)}');
      expect(exact > earlySubstring, isTrue, reason: 'n=$n');
      expect(earlySubstring >= lateSubstring, isTrue, reason: 'n=$n');
      if (subsequence != null) {
        expect(lateSubstring > subsequence, isTrue, reason: 'n=$n');
      }
    }
  });

  test('a long query still ranks subsequences by how tight they are', () {
    const q = 'meta-llama/llama-3.1-405b-instruct-turbo';
    final oneGap = fuzzyScore(q, 'meta-llama/llama-3.1-405b-instruct-_turbo')!;
    final threeGaps = fuzzyScore(
      q,
      'meta-_llama/llama-3.1-_405b-instruct-_turbo',
    )!;
    final scattered = fuzzyScore(q, q.split('').join('_'))!;
    expect(oneGap > threeGaps, isTrue);
    expect(threeGaps > scattered, isTrue);
  });
}
