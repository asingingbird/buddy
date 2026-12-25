import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../data/repos/settings_repo.dart';

/// Everyday areas a call's three suggested topics start from, three
/// different ones a call, drawn at random (owner, 2026-11-24: the topics
/// were the same on every call, the first nearly always about cooking).
///
/// The same prompt every time, with three example labels in it, drew the
/// same three answers from a model at a warm temperature: the prompt was
/// the only thing that varied, and it never did. A different start each call
/// makes the model look somewhere else; the recent labels it is shown
/// ([CallRecentTopics]) keep it from finding its way back.
///
/// Broad and ordinary on purpose: a start names an area, not a topic, and
/// anyone has something to say about each. In English, as the prompt is; the
/// model writes the topics in the call's language.
const kCallTopicAreas = <String>[
  'mornings and getting up',
  'sleep and naps',
  'cooking at home',
  'eating out',
  'snacks and treats',
  'coffee, tea and drinks',
  'food from other places',
  'getting around town',
  'public transport',
  'driving and parking',
  'walking and cycling',
  'work and colleagues',
  'studying and exams',
  'school days',
  'learning a new skill',
  'learning languages',
  'friends',
  'family',
  'neighbours',
  'pets and animals',
  'childhood',
  'home and furniture',
  'chores and cleaning',
  'moving house',
  'plants and gardens',
  'fixing things',
  'shopping',
  'online shopping',
  'money and saving',
  'prices and bargains',
  'gifts',
  'clothes',
  'hair and haircuts',
  'phones and apps',
  'social media',
  'gadgets',
  'films and series',
  'music',
  'books and reading',
  'games',
  'podcasts and radio',
  'photos',
  'sport',
  'exercise',
  'staying healthy',
  'weekends',
  'holidays and festivals',
  'birthdays and parties',
  'trips and travel',
  'places to stay',
  'long journeys',
  'the seasons',
  'nature and the outdoors',
  'the town you live in',
  'the countryside',
  'parks',
  'hobbies',
  'collecting things',
  'making things by hand',
  'museums and shows',
  'small daily annoyances',
  'waiting and queues',
  'noise and quiet',
  'being late or early',
  'plans for the future',
  'something in the news',
];

/// The kind of angle each start asks for, a different one for each of a
/// call's three, so the three are not all habits or all opinions.
const kCallTopicAngles = <String>[
  'a habit',
  'a small problem',
  'a choice between two things',
  'a memory',
  'an opinion people disagree on',
  'something that happened recently',
  'a plan or a wish',
  'a mishap',
  'a guilty pleasure',
  'how it has changed over the years',
];

/// One of a call's starting points for a suggested topic.
typedef CallTopicStart = ({String area, String angle});

/// Three starts for a call's topics: three different areas, each with a
/// different kind of angle.
List<CallTopicStart> pickCallTopicStarts(math.Random random) {
  final areas = [...kCallTopicAreas]..shuffle(random);
  final angles = [...kCallTopicAngles]..shuffle(random);
  return [for (var i = 0; i < 3; i++) (area: areas[i], angle: angles[i])];
}

/// Where a call's topic starts are drawn from; tests make it repeatable.
final callTopicRandomProvider = Provider<math.Random>((ref) => math.Random());

/// The labels of the topics recent calls suggested, oldest first, which the
/// next call asks the model to stay away from.
///
/// Saved with the settings rather than kept for the app run: Call is opened
/// about once a run, so a list kept in memory would be empty at the very
/// call that repeated the last run's topics. Only the labels the model wrote
/// are kept, never what the learner said; they go back to the same reply
/// model, in the topics request.
abstract final class CallRecentTopics {
  /// The settings key.
  static const key = 'call.recentTopics';

  /// How many labels are kept: four calls' three.
  static const kept = 12;

  /// The longest a kept label may be, in characters.
  static const _longest = 80;

  /// The saved labels; none for a value that can't be read.
  static Future<List<String>> load(SettingsRepo settings) async {
    try {
      final raw = await settings.getString(key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final label in decoded)
          if (label is String && clean(label).isNotEmpty) clean(label),
      ];
    } on Object catch (error) {
      AppLog.log('call', 'recent topics unreadable: $error');
      return const [];
    }
  }

  /// [recent] with [shown] added after it, the oldest beyond [kept] gone; a
  /// label shown again moves to the end rather than being kept twice.
  static List<String> remember(List<String> recent, Iterable<String> shown) {
    final added = [
      for (final label in shown)
        if (clean(label).isNotEmpty) clean(label),
    ];
    final kept = [...recent.where((label) => !added.contains(label)), ...added];
    return kept.length > CallRecentTopics.kept
        ? kept.sublist(kept.length - CallRecentTopics.kept)
        : kept;
  }

  /// Saves [labels]; a failed write costs only the next call's variety.
  static Future<void> save(SettingsRepo settings, List<String> labels) async {
    try {
      await settings.setString(key, jsonEncode(labels));
    } on Object catch (error) {
      AppLog.log('call', 'recent topics not saved: $error');
    }
  }

  /// [label] on one line, its spaces single, at most [_longest] characters:
  /// it goes back into a prompt.
  static String clean(String label) {
    final line = label.replaceAll(RegExp(r'\s+'), ' ').trim();
    final runes = line.runes;
    return runes.length <= _longest
        ? line
        : String.fromCharCodes(runes.take(_longest)).trim();
  }
}
