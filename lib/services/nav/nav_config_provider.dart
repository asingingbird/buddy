import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/nav_registry.dart';
import '../../core/log.dart';
import '../../data/repos/repos_provider.dart';
import '../settings/setting_save.dart';

/// The user's nav-bar configuration: which destinations are shown, in what
/// order, and which are hidden (reachable via the Tools hub).
///
/// This is a PRESENTATION concern only — every destination always has a live
/// router branch regardless of visibility (see nav_registry). Ids here are
/// [NavDestination.id]s; unknown/stale ids are dropped on reconcile.
@immutable
class NavConfig {
  const NavConfig({required this.visible, required this.hidden});

  /// Destination ids shown in the bar, in display order.
  final List<String> visible;

  /// Destination ids hidden from the bar (still reachable via the hub).
  final List<String> hidden;

  NavConfig copyWith({List<String>? visible, List<String>? hidden}) =>
      NavConfig(
        visible: visible ?? this.visible,
        hidden: hidden ?? this.hidden,
      );

  Map<String, dynamic> toJson() => {'visible': visible, 'hidden': hidden};

  static NavConfig fromJson(Map<String, dynamic> j) => NavConfig(
    visible: (j['visible'] as List? ?? const []).whereType<String>().toList(
      growable: false,
    ),
    hidden: (j['hidden'] as List? ?? const []).whereType<String>().toList(
      growable: false,
    ),
  );
}

/// First-run default: Chat, Draw, Call and Settings, five buttons with Tools
/// that fit every phone from 320 px in both languages (owner, 2026-11-10,
/// APP-19.1). Everything else (the Workshop, Translate, the other tools + the
/// hub) starts hidden and is discovered via the Tools overflow entry; the
/// Workshop too, which the user adds in Settings › Navigation bar (owner,
/// 2026-11-14). A saved bar is kept as it is: a new tool joins it hidden
/// ([_reconcile]).
///
/// [NavConfigNotifier._reconcile] drops unknown ids. The registry and default
/// list are shared across platforms.
const _defaultVisible = ['chat', 'draw', 'call', 'settings'];

class NavConfigNotifier extends Notifier<NavConfig> {
  static const _key = 'nav.bar.config';

  /// Bumped by every change, so a failed save's restore doesn't undo a newer
  /// one.
  int _revision = 0;

  @override
  NavConfig build() {
    // Sync default; async-load + reconcile the persisted config, then re-persist
    // the healed result so the store self-corrects over app upgrades.
    Future.microtask(load);
    return _reconcile(const NavConfig(visible: _defaultVisible, hidden: []));
  }

  /// Shows the stored bar. It is saved back only when reconciling changed
  /// it, and that healing save is best-effort: on a full disk the stored bar
  /// still opens the app (REG-101, REG-283).
  Future<void> load() async {
    final raw = await ref.read(settingsRepoProvider).getString(_key);
    final stored = _parse(raw);
    state = stored;
    if (jsonEncode(stored.toJson()) == raw) return;
    try {
      await _persist(stored);
    } on Object catch (error, stack) {
      AppLog.error('nav', 'could not save the healed bar', error, stack);
    }
  }

  /// The stored bar, reconciled; the default when none is stored or it can't
  /// be read as a bar.
  Future<NavConfig> _stored() async =>
      _parse(await ref.read(settingsRepoProvider).getString(_key));

  static NavConfig _parse(String? raw) {
    if (raw == null || raw.isEmpty) {
      return _reconcile(const NavConfig(visible: _defaultVisible, hidden: []));
    }
    NavConfig parsed;
    try {
      parsed = NavConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      parsed = const NavConfig(visible: _defaultVisible, hidden: []);
    }
    return _reconcile(parsed);
  }

  /// Reconciles a (possibly stale) config against the current [navRegistry]:
  /// - drops ids no longer in the shared registry,
  /// - forces every pinned destination to be visible,
  /// - appends registry ids not mentioned anywhere as HIDDEN (new tools default
  ///   hidden, so a user's curated bar is never silently reshuffled),
  /// - guarantees the bar is never empty (chat is pinned, so this holds).
  /// The Tools hub id is never placed in the bar list here — the shell surfaces
  /// it as the overflow entry, not as a reorderable button.
  static NavConfig _reconcile(NavConfig cfg) {
    final known = {for (final d in navRegistry) d.id};
    final mentioned = <String>{...cfg.visible, ...cfg.hidden};

    // Visible: keep persisted order, drop unknowns + the hub, then force pins in.
    final visible = <String>[
      for (final id in cfg.visible)
        if (known.contains(id) && id != 'tools') id,
    ];
    for (final d in navRegistry) {
      if (d.pinned && !visible.contains(d.id)) visible.add(d.id);
    }

    // Hidden: persisted hidden (known, non-pinned, non-hub) + any brand-new
    // registry ids (not previously mentioned), also non-pinned/non-hub.
    final hidden = <String>[
      for (final id in cfg.hidden)
        if (known.contains(id) &&
            id != 'tools' &&
            !navDestinationOf(id)!.pinned &&
            !visible.contains(id))
          id,
      for (final d in navRegistry)
        if (!mentioned.contains(d.id) &&
            !d.pinned &&
            d.id != 'tools' &&
            !visible.contains(d.id))
          d.id,
    ];

    // Enforce fixed anchors: Chat is always first, Settings always last.
    visible.remove('chat');
    visible.remove('settings');
    final ordered = <String>['chat', ...visible, 'settings'];

    return NavConfig(visible: ordered, hidden: hidden);
  }

  Future<void> _persist(NavConfig cfg) =>
      ref.read(settingsRepoProvider).setString(_key, jsonEncode(cfg.toJson()));

  /// Shows [next] and saves it; a save that fails puts the stored bar back and
  /// says the setting wasn't saved, as General's settings do (SET-33 line 13).
  Future<void> _save(NavConfig next) async {
    final revision = ++_revision;
    state = next;
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => _persist(next),
      restore: () async {
        if (revision != _revision) return;
        final stored = await _stored();
        if (ref.mounted && revision == _revision) state = stored;
      },
    );
  }

  /// Reorders the visible list (drag-and-drop). Pinned invariants are preserved
  /// by [_reconcile]-style guards at the call site (settings screen keeps
  /// Settings pinned last / Chat present).
  Future<void> setVisibleOrder(List<String> order) =>
      _save(_reconcile(state.copyWith(visible: order)));

  /// Moves [id] into the visible bar (appended before Settings if pinned-last).
  Future<void> show(String id) async {
    if (state.visible.contains(id)) return;
    final visible = [...state.visible, id];
    final hidden = [...state.hidden]..remove(id);
    await _save(_reconcile(NavConfig(visible: visible, hidden: hidden)));
  }

  /// Removes [id] from the bar (into hidden). Pinned/non-removable ids are
  /// rejected.
  Future<void> hide(String id) async {
    final dest = navDestinationOf(id);
    if (dest == null || !dest.removable) return;
    if (!state.visible.contains(id)) return;
    final visible = [...state.visible]..remove(id);
    final hidden = [...state.hidden, id];
    await _save(_reconcile(NavConfig(visible: visible, hidden: hidden)));
  }
}

final navConfigProvider = NotifierProvider<NavConfigNotifier, NavConfig>(
  NavConfigNotifier.new,
);
