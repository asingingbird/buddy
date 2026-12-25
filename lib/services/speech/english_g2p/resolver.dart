// Dart adaptation of the right-to-left resolution loop of `G2P.__call__`,
// `G2P.resolve_tokens` and `merge_tokens` in hexgrad/misaki/misaki/en.py at
// fba1236595f2d2bf21d414ba6e57d25256afada3 (Misaki 0.9.4, Apache-2.0), via
// misakid 0.1.0 lib/src/languages/en/engine.dart, resolve.dart and
// token_merge.dart (Apache-2.0).
//
// Modifications: Buddy's tokenizer items instead of spaCy tokens; no eSpeak
// fallback — an unresolved subtoken with letters is read as a contraction,
// then as a compound of pack words with misaki's compound stress, else
// spelled letter by letter and reported; other symbols are silent;
// addresses and groups containing digits are spaced (example dot com,
// five ten) instead of fused into one word.

import 'context.dart';
import 'lexicon_rules.dart';
import 'stress.dart';
import 'tokenizer.dart';

/// Fills [G2pWord.phonemes] for tokenized items.
final class EnglishResolver {
  const EnglishResolver(this._rules);

  final LexiconRules _rules;

  /// Resolves [items] in place and returns the spelled words in reading
  /// order.
  List<String> resolve(List<G2pItem> items) {
    final spelled = <(int, int, String)>[];
    var context = const G2pContext();
    for (var index = items.length - 1; index >= 0; index--) {
      final item = items[index];
      switch (item) {
        case G2pMark(:final mark):
          context = context.advance(mark, mark, null);
        case G2pWord(:final subs) when subs.length == 1:
          final sub = subs.single;
          void report(String word) => spelled.add((index, 0, word));
          final phonemes =
              _lookup(sub, sub.text, sub.tag, sub.currency, context, report) ??
              _fallback(sub, context, report);
          sub.phonemes = phonemes;
          item.phonemes = phonemes;
          context = context.advance(phonemes, sub.text, sub.tag);
        case G2pWord():
          context = _resolveGroup(item, index, context, spelled);
      }
    }
    spelled.sort((left, right) {
      final byItem = left.$1.compareTo(right.$1);
      return byItem != 0 ? byItem : left.$2.compareTo(right.$2);
    });
    return <String>[for (final entry in spelled) entry.$3];
  }

  G2pContext _resolveGroup(
    G2pWord item,
    int index,
    G2pContext initial,
    List<(int, int, String)> spelled,
  ) {
    var context = initial;
    final group = item.subs;
    var left = 0;
    var right = group.length;
    while (left < right) {
      // Bound the quadratic search for pathological runs (a-a-a-...); real
      // compounds (state-of-the-art, U.S.A.) are far shorter.
      if (right - left > _maxMergedSubtokens) {
        left = right - _maxMergedSubtokens;
      }
      final slice = group.sublist(left, right);
      final first = left;
      void report(String word) => spelled.add((index, first, word));
      String? found;
      String? text;
      String? tag;
      if (slice.length == 1 || !slice.any((sub) => sub.alias != null)) {
        text = slice.map((sub) => sub.text).join();
        tag = _mergedTag(slice);
        found = _lookup(
          slice.first,
          text,
          tag,
          _mergedCurrency(slice),
          context,
          report,
        );
      }
      if (found != null) {
        group[left].phonemes = found;
        for (var other = left + 1; other < right; other++) {
          group[other].phonemes = '';
        }
        context = context.advance(found, text!, tag);
        right = left;
        left = 0;
      } else if (left + 1 < right) {
        left++;
      } else {
        right--;
        final sub = group[right];
        if (sub.phonemes == null) {
          final last = right;
          sub.phonemes = _isJunk(sub.text)
              ? ''
              : _fallback(
                  sub,
                  context,
                  (word) => spelled.add((index, last, word)),
                );
          context = context.advance(sub.phonemes, sub.text, sub.tag);
        }
        left = 0;
      }
    }
    _resolveStress(group, spaced: item.address);
    item.phonemes = _merge(group);
    return context;
  }

  String? _lookup(
    G2pSub first,
    String text,
    String? tag,
    String? currency,
    G2pContext context,
    SpelledSink report,
  ) => _rules.lookup(
    text,
    context: context,
    onSpelled: report,
    tag: tag,
    alias: text == first.text ? first.alias : null,
    currency: currency,
    isHead: first.isHead,
  );

  /// Buddy's unknown-word policy: contractions, then compounds of pack
  /// words, then letter spelling (reported); a token without letters is
  /// silent.
  String _fallback(G2pSub sub, G2pContext context, SpelledSink report) {
    final text = sub.text;
    if (!text.runes.any(_isLetter)) {
      return '';
    }
    if (text.contains("'")) {
      final contraction = _rules.lookupContraction(
        text,
        context: context,
        onSpelled: report,
      );
      if (contraction != null) {
        return contraction;
      }
    }
    final parts = _rules.compoundParts(text);
    if (parts != null) {
      // Joined like one of misaki's unspaced groups (GitHub): no spaces, and
      // compound stress balanced by `resolve_tokens`.
      final subs = <G2pSub>[
        for (final (part, phonemes) in parts)
          G2pSub(part, isHead: false)..phonemes = phonemes,
      ];
      _resolveStress(subs, spaced: false);
      return _merge(subs);
    }
    report(text);
    return _rules.spellLetters(text);
  }
}

/// Port of `resolve_tokens`: decides whether a group's parts are spaced and
/// balances the stress of an unspaced compound (GitHub, well-tested).
void _resolveStress(List<G2pSub> subs, {required bool spaced}) {
  final kinds = <int>{};
  for (final sub in subs) {
    for (final rune in sub.text.runes) {
      if (_junk.contains(rune)) {
        continue;
      }
      kinds.add(_isLetter(rune) ? 0 : (_isDigit(rune) ? 1 : 2));
    }
  }
  final precededBySpace =
      spaced ||
      subs.any((sub) => sub.text.contains('/')) ||
      kinds.length > 1 ||
      kinds.contains(1);
  for (var index = 1; index < subs.length; index++) {
    if (subs[index].phonemes != null) {
      subs[index].precededBySpace = precededBySpace;
    }
  }
  if (precededBySpace) {
    return;
  }
  final stressed = <(bool, int, int)>[
    for (var index = 0; index < subs.length; index++)
      if (subs[index].phonemes?.isNotEmpty ?? false)
        (
          subs[index].phonemes!.contains(primaryStress),
          stressWeight(subs[index].phonemes!),
          index,
        ),
  ];
  if (stressed.length == 2 && subs[stressed.first.$3].text.runes.length == 1) {
    _demote(subs[stressed[1].$3]);
    return;
  }
  final primaries = stressed.where((entry) => entry.$1).length;
  if (stressed.length < 2 || primaries <= (stressed.length + 1) ~/ 2) {
    return;
  }
  stressed.sort((left, right) {
    final byPrimary = (left.$1 ? 1 : 0).compareTo(right.$1 ? 1 : 0);
    if (byPrimary != 0) {
      return byPrimary;
    }
    final byWeight = left.$2.compareTo(right.$2);
    return byWeight != 0 ? byWeight : left.$3.compareTo(right.$3);
  });
  for (final entry in stressed.take(stressed.length ~/ 2)) {
    _demote(subs[entry.$3]);
  }
}

void _demote(G2pSub sub) => sub.phonemes = applyStress(sub.phonemes!, -0.5);

/// Port of `merge_tokens` phoneme joining (unknown marker empty).
String _merge(List<G2pSub> subs) {
  final buffer = StringBuffer();
  var lastIsSpace = true;
  for (final sub in subs) {
    final phonemes = sub.phonemes ?? '';
    if (sub.precededBySpace &&
        buffer.isNotEmpty &&
        !lastIsSpace &&
        phonemes.isNotEmpty) {
      buffer.write(' ');
      lastIsSpace = true;
    }
    buffer.write(phonemes);
    if (phonemes.isNotEmpty) {
      lastIsSpace = phonemes.endsWith(' ');
    }
  }
  return buffer.toString();
}

const int _maxMergedSubtokens = 16;

/// Misaki takes the tag of the part with the most capitals.
String? _mergedTag(List<G2pSub> subs) {
  var tag = subs.first.tag;
  var best = _tagWeight(subs.first.text);
  for (final sub in subs.skip(1)) {
    final weight = _tagWeight(sub.text);
    if (weight > best) {
      tag = sub.tag;
      best = weight;
    }
  }
  return tag;
}

int _tagWeight(String text) {
  var weight = 0;
  for (final rune in text.runes) {
    final character = String.fromCharCode(rune);
    weight += character == character.toLowerCase() ? 1 : 2;
  }
  return weight;
}

String? _mergedCurrency(List<G2pSub> subs) {
  String? currency;
  for (final sub in subs) {
    final value = sub.currency;
    if (value != null && (currency == null || value.compareTo(currency) > 0)) {
      currency = value;
    }
  }
  return currency;
}

bool _isJunk(String text) => text.runes.every(_junk.contains);

final Set<int> _junk = "',-._/".runes.toSet();

final RegExp _letterPattern = RegExp(r'^\p{L}$', unicode: true);

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

bool _isLetter(int c) =>
    (c >= 0x61 && c <= 0x7a) ||
    (c >= 0x41 && c <= 0x5a) ||
    (c > 0x7f && _letterPattern.hasMatch(String.fromCharCode(c)));
