import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/operation_owner.dart';
import '../../data/secure/mask_secret.dart';
import '../../domain/search/key_health.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/durable_removal.dart';
import '../../services/notification/report.dart';
import '../../services/search/engine_health_provider.dart';
import '../../services/search/search_config.dart';
import '../../services/search/search_service_provider.dart';
import '../../services/settings/setting_save.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_switch.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/confirm_destructive_dialog.dart';
import '../../ui/widgets/fold_out_state_hint.dart';
import '../../ui/widgets/form_dialog.dart';
import '../../ui/widgets/hover_row.dart';
import '../../ui/widgets/reader_focus.dart';
import '../../ui/widgets/reorderable_item_spacing.dart';
import '../../ui/widgets/stop_controls.dart';
import '../../ui/widgets/top_bar.dart';
import '../../ui/widgets/whole_words_text.dart';
import 'widgets/settings_section.dart';

/// Settings → Web access: the settings of the tools a model can use in Chat.
///
/// One section per tool. Search engines: multiple search engines with
/// ordered, fallback API keys. Engines are tried top-to-bottom; within each
/// engine its keys are tried in order (on a 429/auth failure the service
/// advances to the next key, then the next engine). Drag to reorder. Web
/// fetch: nothing to set up, so its section explains what it does.
class WebSearchSettingsScreen extends ConsumerStatefulWidget {
  const WebSearchSettingsScreen({super.key});

  @override
  ConsumerState<WebSearchSettingsScreen> createState() =>
      _WebSearchSettingsScreenState();
}

class _WebSearchSettingsScreenState
    extends ConsumerState<WebSearchSettingsScreen> {
  /// The Recheck icon, and its Stop's ring at rest.
  static const double _recheckIconSize = 18;

  bool _loading = true;
  List<String> _engineOrder = [];
  final Map<String, List<String>> _keys = {}; // engineId -> ordered keys
  final Map<String, String> _baseUrls = {}; // engineId -> stored override text
  final Map<String, bool> _overrideOn = {}; // engineId -> override enabled
  // Per-engine controllers so the field keeps focus/caret while typing.
  final Map<String, TextEditingController> _urlCtls = {};
  // Track which engines have the override section expanded.
  final Map<String, bool> _overrideExpanded = {};
  // Track which engines have the API keys section expanded.
  final Map<String, bool> _keysExpanded = {};
  final _rechecks = KeyedOperationOwner<String, LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );

  /// The engine card or key row a screen reader's focus goes to after a Move:
  /// the reorderable lists rebuild the moved one, which dropped the focus
  /// (XC-50 line 11).
  final _readerFocus = ReaderFocus();

  @override
  void dispose() {
    _rechecks.cancelAll();
    _readerFocus.dispose();
    for (final c in _urlCtls.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _recheckKey(String engine, String secret) async {
    final fp = keyFingerprint(secret);
    final ticket = _rechecks.begin(fp);
    final token = LlmCancelToken();
    _rechecks.attach(fp, ticket, token);
    setState(() {});
    try {
      await ref
          .read(engineHealthProvider.notifier)
          .probeKey(engine, secret, cancelToken: token);
    } finally {
      _rechecks.release(fp, ticket);
      if (mounted) setState(() {});
    }
  }

  void _stopRecheck(String fingerprint) {
    _rechecks.cancel(fingerprint);
    setState(() {});
  }

  Future<void> _load() async {
    try {
      final repo = ref.read(searchConfigRepoProvider);
      final cfg = await repo.load();
      final keys = <String, List<String>>{};
      final urls = <String, String>{};
      final ons = <String, bool>{};
      for (final e in cfg.engineOrder) {
        keys[e] = await repo.keysFor(e);
        urls[e] = (await repo.baseUrlTextFor(e)) ?? '';
        ons[e] = await repo.overrideEnabledFor(e);
      }
      if (!mounted) return;
      setState(() {
        _engineOrder = cfg.engineOrder;
        _keys
          ..clear()
          ..addAll(keys);
        _baseUrls
          ..clear()
          ..addAll(urls);
        _overrideOn
          ..clear()
          ..addAll(ons);
        for (final e in cfg.engineOrder) {
          (_urlCtls[e] ??= TextEditingController()).text = urls[e] ?? '';
          // Always start collapsed; the user expands it on demand.
          _overrideExpanded[e] ??= false;
        }
        _loading = false;
      });

      // Drop any health marks for keys that no longer exist (removed/edited),
      // so orphaned rate-limit/auth state doesn't linger against a stale
      // fingerprint.
      final liveFps = <String>{
        for (final list in keys.values)
          for (final k in list) keyFingerprint(k),
      };
      await ref.read(engineHealthProvider.notifier).pruneTo(liveFps);
    } catch (_) {
      // Never leave the panel stuck on a spinner if a keychain/DB read fails.
    } finally {
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  SearchConfigRepo get _repo => ref.read(searchConfigRepoProvider);

  /// A failed write of the engine order, an override switch or an address
  /// puts what Buddy has stored back on screen and says so, as every setting
  /// that saves at once (SET-27.1; SET-42 line 8).
  Future<void> _saveShown(
    Future<void> Function() write, {
    required Future<void> Function() restore,
  }) => saveShownSetting(
    ProviderScope.containerOf(context, listen: false),
    () => mounted,
    write,
    restore: restore,
  );

  /// Shows [engine]'s stored override switch and address again.
  Future<void> _showStoredEndpoint(String engine) async {
    final url = (await _repo.baseUrlTextFor(engine)) ?? '';
    final on = await _repo.overrideEnabledFor(engine);
    if (!mounted) return;
    setState(() {
      _urlCtls[engine]?.text = url;
      _baseUrls[engine] = url;
      _overrideOn[engine] = on;
    });
  }

  Future<void> _reorderEngines(int oldIndex, int newIndex) async {
    final id = _engineOrder[oldIndex];
    setState(() {
      _engineOrder
        ..removeAt(oldIndex)
        ..insert(newIndex, id);
    });
    _readerFocus.request((
      'engine',
      id,
    ), reveal: MediaQuery.accessibleNavigationOf(context));
    await _saveShown(
      () => _repo.setEngineOrder(_engineOrder),
      restore: () async {
        final stored = (await _repo.load()).engineOrder;
        if (mounted) setState(() => _engineOrder = stored);
      },
    );
  }

  Future<void> _reorderKeys(String engine, int oldIndex, int newIndex) async {
    final next = [..._keys[engine]!];
    final key = next.removeAt(oldIndex);
    next.insert(newIndex, key);
    await _saveKeys(engine, next);
    // The rows are rebuilt in their new order once the keys are loaded again.
    if (!mounted) return;
    _readerFocus.request((
      'key',
      engine,
      key,
    ), reveal: MediaQuery.accessibleNavigationOf(context));
  }

  Future<void> _addKey(String engine) async {
    // Cancel and the barrier close with no result: anything but a key is a
    // cancel.
    final key = await showDialog<Object?>(
      context: context,
      builder: (_) => _AddKeyDialog(engine: engine),
    );
    if (key is! String || key.trim().isEmpty) return;
    final next = <String>[...?_keys[engine], key.trim()];
    if (!mounted) return;
    await _saveKeys(engine, next);
  }

  /// Removes [secret], the key whose trash was tapped, wherever its row is
  /// now: an Undo tapped on an earlier removal's toast while the confirm
  /// was open puts that key back and moves the rows. Nothing when it is
  /// gone.
  Future<void> _removeKey(String engine, String secret) async {
    final repo = _repo;
    final index = _keys[engine]?.indexOf(secret) ?? -1;
    if (index < 0) return;
    _rechecks.cancel(keyFingerprint(secret));
    final ticket = repo.detachKey(engine, index, secret);
    setState(() => _keys[engine]!.removeAt(index));
    unawaited(
      ref
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: AppLocalizations.of(context).removalItemRemoved,
            failureMessage: AppLocalizations.of(context).removalSearchKeyFailed,
            restore: () {
              repo.restoreKey(engine, ticket);
              if (mounted) unawaited(_load());
            },
            commit: () async {
              await repo.commitKey(engine, ticket);
              if (mounted) await _load();
            },
          ),
    );
  }

  Future<void> _saveKeys(String engine, List<String> keys) async {
    try {
      await _repo.setKeys(engine, keys);
      if (mounted) await _load();
    } catch (error, stack) {
      if (!mounted) return;
      Report.errorFrom(
        ref,
        'search',
        AppLocalizations.of(context).webSearchKeysSaveFailed,
        error: error,
        stack: stack,
      );
    }
  }

  /// Saves the draft on blur; endpoint failures are reported when it is used.
  Future<void> _saveBaseUrlQuiet(String engine, String url) =>
      _saveShown(() async {
        await _repo.setBaseUrl(engine, url);
        if (!mounted) return;
        setState(() => _baseUrls[engine] = url.trim());
      }, restore: () => _showStoredEndpoint(engine));

  Future<void> _setBaseUrl(String engine, String url) => _saveShown(() async {
    await _repo.setBaseUrl(engine, url);
    if (!mounted) return;
    setState(() => _baseUrls[engine] = url.trim());
    if (mounted && _overrideOn[engine] == true) {
      final l10n = AppLocalizations.of(context);
      final label = SearchConfigRepo.engineLabel(engine);
      Report.info(
        'search',
        url.trim().isEmpty
            ? l10n.webSearchOverrideCleared(label)
            : l10n.webSearchOverrideSaved(label),
        widgetRef: ref,
      );
    }
  }, restore: () => _showStoredEndpoint(engine));

  Future<void> _setOverrideEnabled(String engine, bool enabled) =>
      _saveShown(() async {
        // Persist the typed URL first so enabling takes effect immediately.
        if (enabled) {
          await _repo.setBaseUrl(engine, _urlCtls[engine]?.text ?? '');
        }
        await _repo.setOverrideEnabled(engine, enabled);
        if (!mounted) return;
        setState(() {
          _overrideOn[engine] = enabled;
          _baseUrls[engine] = _urlCtls[engine]?.text.trim() ?? '';
        });
      }, restore: () => _showStoredEndpoint(engine));

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_loading) {
      return Scaffold(
        appBar: AppBar(
          centerTitle: true,
          leading: const TopBarBackButton(),
          leadingWidth: topBarLeadingWidth(1),
          title: Text(l10n.settingsWebSearch),
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.settingsWebSearch),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51), and
      // its end above the navigation bar (AGT-40.2).
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          padding: withSystemBarBelow(
            context,
            const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
          ),
          children: [
            // ── Search engines ───────────────────────────────────────────────
            SettingsSectionLabel(label: l10n.webSearchEngines),
            const SizedBox(height: AppSpacing.sm),
            SettingsInfoBanner(text: l10n.webSearchOrderHint),
            const SizedBox(height: AppSpacing.sm),

            // ── Reorderable engine list ──────────────────────────────────────
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: _reorderEngines,
              proxyDecorator: (child, index, animation) =>
                  ReorderableItemSpacing.withoutSpacing(
                    child: Material(
                      elevation: 4,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      child: child,
                    ),
                  ),
              children: [
                for (var i = 0; i < _engineOrder.length; i++)
                  _engineCard(theme, cs, _engineOrder[i], i),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
          ],
        ),
      ),
    );
  }

  Widget _engineCard(
    ThemeData theme,
    ColorScheme cs,
    String engine,
    int index,
  ) {
    final keys = _keys[engine] ?? const [];
    final keyless =
        ref.read(searchBackendsProvider)[engine]?.requiresKey == false;
    final ready = keyless || keys.isNotEmpty;
    final label = SearchConfigRepo.engineLabel(engine);
    // Worst health across this engine's keys drives the header pill's color.
    // Watch the map for reactivity; read the notifier for TTL-applied lookups.
    ref.watch(engineHealthProvider);
    final health = ref.read(engineHealthProvider.notifier);
    final worst = _worstHealth(health, keys);

    return ReorderableItemSpacing(
      key: ValueKey('engine-$engine'),
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: ReaderFocusTarget(
        id: ('engine', engine),
        focus: _readerFocus,
        child: SettingsCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Engine header row ──────────────────────────────────────────
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                // The pill beside the name; under it where a word of the name
                // or subtitle would not fit beside the pill, so neither breaks
                // inside a word (owner, 2026-11-11, SET-32).
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final nameStyle = theme.textTheme.titleSmall?.copyWith(
                      color: cs.onSurface,
                      fontWeight: FontWeight.w600,
                    );
                    final subtitle = _engineSubtitle(keyless, keys);
                    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    );
                    // Handle, gap, gap, pill, end inset.
                    final beside =
                        constraints.maxWidth -
                        _kRowIconColumn -
                        AppSpacing.sm * 2 -
                        statusBadgeWidth(context) -
                        (AppSpacing.xs + 16);
                    final pillBelow =
                        WholeWordsText.longestWord(
                              context,
                              label,
                              style: nameStyle,
                            ) >
                            beside ||
                        WholeWordsText.longestWord(
                              context,
                              subtitle,
                              style: subtitleStyle,
                            ) >
                            beside;
                    final pill = _StatusPill(
                      ready: ready,
                      keyless: keyless,
                      health: worst,
                    );
                    return Row(
                      children: [
                        // Drag handle — fixed leading footprint so the name
                        // below always starts at the same x.
                        ReorderableDragStartListener(
                          index: index,
                          child: SizedBox(
                            width: _kRowIconColumn,
                            child: Center(
                              widthFactor: 1,
                              child: Icon(
                                AppIcons.dragHandle,
                                size: 20,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: 0.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),

                        // Engine name + subtitle — anchored right after the
                        // handle so the variable-width status pill can't shift
                        // it around.
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(label, style: nameStyle),
                              const SizedBox(height: 2),
                              Text(subtitle, style: subtitleStyle),
                              if (pillBelow) ...[
                                const SizedBox(height: AppSpacing.xs),
                                pill,
                              ],
                            ],
                          ),
                        ),

                        // Status pill — the last item in the header, so it
                        // aligns at the same right edge for every engine
                        // (keyless or not). The "Add key" action lives in the
                        // keys section below.
                        if (!pillBelow) ...[
                          const SizedBox(width: AppSpacing.sm),
                          pill,
                          const SizedBox(width: AppSpacing.xs + 16),
                        ],
                      ],
                    );
                  },
                ),
              ),

              // ── Keys section (key-based engines only) — collapsible ───────
              if (!keyless) ...[
                Divider(
                  height: 1,
                  thickness: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.6),
                ),
                _keysSection(theme, cs, engine, keys),
              ],

              // ── Override endpoint (key-based engines only) ─────────────────
              if (!keyless) ...[
                Divider(
                  height: 1,
                  thickness: 1,
                  color: cs.outlineVariant.withValues(alpha: 0.6),
                ),
                _overrideSection(theme, cs, engine),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Collapsible "API keys" disclosure mirroring the endpoint-override one.
  /// Collapsed: a header row with the key count. Expanded: the ordered,
  /// reorderable key list plus the add-key button.
  Widget _keysSection(
    ThemeData theme,
    ColorScheme cs,
    String engine,
    List<String> keys,
  ) {
    final l10n = AppLocalizations.of(context);
    final expanded = _keysExpanded[engine] ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Collapsible header (_FoldOutHeader).
        _FoldOutHeader(
          expanded: expanded,
          onTap: () => setState(() => _keysExpanded[engine] = !expanded),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final labelStyle = theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              );
              final count = keys.isEmpty ? l10n.actionNone : '${keys.length}';
              return Row(
                children: [
                  SizedBox(
                    width: _kRowIconColumn,
                    child: Center(
                      widthFactor: 1,
                      child: Icon(
                        AppIcons.apiKey,
                        size: 15,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(l10n.webSearchApiKeys, style: labelStyle),
                  ),
                  // Count badge (or a "None" hint when empty). Shares the
                  // status pill's width so the card's right-hand column is
                  // one size, unless that would break the label in a word.
                  SettingsHeaderBadge(
                    width: _rowBadgeWidth(
                      context,
                      rowWidth: constraints.maxWidth,
                      label: l10n.webSearchApiKeys,
                      labelStyle: labelStyle,
                      text: count,
                    ),
                    text: count,
                    bg: keys.isEmpty
                        ? cs.surfaceContainerHighest
                        : cs.secondaryContainer,
                    fg: keys.isEmpty
                        ? context.appOptionText
                        : cs.onSecondaryContainer,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    expanded ? AppIcons.expandLess : AppIcons.expandMore,
                    size: 16,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ],
              );
            },
          ),
        ),

        // Expandable body: key rows + add button.
        if (expanded) ...[
          if (keys.isNotEmpty)
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (o, n) => _reorderKeys(engine, o, n),
              // The lifted key is a plain rounded card, as a lifted engine
              // is (owner, 2026-11-15, R5 A): the pointer under it doesn't
              // hover it, so its HoverRow paints no tint inside the card (its
              // stripe, this colour, doesn't show on it).
              proxyDecorator: (child, index, animation) => Material(
                color: cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(AppRadius.md),
                child: IgnorePointer(child: child),
              ),
              children: [
                for (var k = 0; k < keys.length; k++)
                  _keyRow(theme, cs, engine, keys, k),
              ],
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              AppSpacing.xs,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(AppIcons.add, size: 16),
                label: Text(l10n.webSearchAddKey),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.standard,
                ),
                onPressed: () => _addKey(engine),
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _engineSubtitle(bool keyless, List<String> keys) {
    final l10n = AppLocalizations.of(context);
    if (keyless) return l10n.webSearchNoKeyRequired;
    if (keys.isEmpty) return l10n.webSearchNoKeys;
    return l10n.webSearchKeysConfigured(keys.length);
  }

  Widget _keyRow(
    ThemeData theme,
    ColorScheme cs,
    String engine,
    List<String> keys,
    int k,
  ) {
    final l10n = AppLocalizations.of(context);
    final secret = keys[k];
    final fp = keyFingerprint(secret);
    final health = ref.read(engineHealthProvider.notifier).healthOf(fp);
    final status = health?.status;
    final checking = status == KeyHealthStatus.checking;
    final badColor = status == KeyHealthStatus.authInvalid
        ? cs.error
        : cs.tertiary;

    // A key's actions are its buttons, so the row highlights on hover
    // without becoming a tap target. Its stripe and hover are 10 px rounded
    // rectangles inset 4 px from the card's sides, the row's own padding 4 px
    // less so nothing in it moves (owner, 2026-11-15, R5 A).
    return Padding(
      key: ValueKey('$engine-key-$k-${secret.hashCode}'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: HoverRow(
        radius: AppRadius.sm,
        staticColor: k.isOdd
            ? cs.surfaceContainerHighest.withValues(alpha: 0.4)
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md - AppSpacing.xs,
            vertical: AppSpacing.xs + 2,
          ),
          child: ReaderFocusTarget(
            id: ('key', engine, secret),
            focus: _readerFocus,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    // Drag handle, in the icon column every other row of the
                    // card uses (owner, 2026-11-11, SET-33.11).
                    ReorderableDragStartListener(
                      index: k,
                      child: SizedBox(
                        width: _kRowIconColumn,
                        child: Center(
                          widthFactor: 1,
                          child: Icon(
                            AppIcons.dragHandle,
                            size: 16,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),

                    // Priority badge
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs + 2,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: cs.secondaryContainer,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                      ),
                      child: Text(
                        '${k + 1}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: cs.onSecondaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),

                    // Masked key; the adjacent health icon carries status colour.
                    Expanded(
                      child: Text(
                        maskSecret(secret) ?? '',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontFamily: 'monospace',
                          color: cs.onSurface,
                        ),
                      ),
                    ),

                    // Health chip (only when not healthy) with an explanatory tooltip.
                    if (status != null &&
                        status != KeyHealthStatus.healthy) ...[
                      Tooltip(
                        // The reason comes from the catalog, not from `health.message`:
                        // that field is the diagnostic record the health notifier writes
                        // (and persists) in English for the log, so rendering it would put
                        // English in a Chinese tooltip.
                        message: switch (status) {
                          KeyHealthStatus.rateLimited =>
                            l10n.webSearchKeyRateLimitedTooltip(
                              l10n.webSearchRateLimited,
                            ),
                          KeyHealthStatus.authInvalid =>
                            l10n.webSearchKeyInvalidTooltip(
                              l10n.webSearchInvalidKey,
                            ),
                          KeyHealthStatus.checking => l10n.statusChecking,
                          KeyHealthStatus.healthy => '',
                        },
                        child: Icon(
                          switch (status) {
                            KeyHealthStatus.authInvalid => AppIcons.keyBlocked,
                            KeyHealthStatus.rateLimited =>
                              AppIcons.keyRateLimited,
                            _ => AppIcons.statusHelp,
                          },
                          size: 15,
                          color: badColor,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                    ],

                    // Refresh (re-check) button — spends one test request. Hidden for
                    // authInvalid (a probe won't help; the user must edit the key).
                    if (_rechecks.handle(fp) != null ||
                        status != KeyHealthStatus.authInvalid)
                      StopFocusHandoff(
                        child: _rechecks.handle(fp) != null
                            // The Recheck icon's size, with the icon buttons'
                            // highlight.
                            ? CircleStopButton.forIcon(
                                iconSize: _recheckIconSize,
                                onStop: () => _stopRecheck(fp),
                              )
                            : IconButton(
                                icon: checking
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : Icon(
                                        AppIcons.retry,
                                        size: _recheckIconSize,
                                        color: cs.onSurfaceVariant.withValues(
                                          alpha: 0.7,
                                        ),
                                      ),
                                tooltip: l10n.webSearchRecheckKeyNumbered(
                                  k + 1,
                                ),
                                style: IconButton.styleFrom(
                                  visualDensity: VisualDensity.standard,
                                ),
                                onPressed: checking
                                    ? null
                                    : () => _recheckKey(engine, secret),
                              ),
                      )
                    // Recheck's place is kept when it is hidden, so an invalid
                    // key's status icon stays in the column of the others
                    // (owner, 2026-11-11, SET-33.11).
                    else
                      const SizedBox(width: kMinInteractiveDimension),

                    // Delete button
                    IconButton(
                      icon: Icon(
                        AppIcons.delete,
                        size: 18,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      tooltip: l10n.webSearchRemoveKeyNumbered(k + 1),
                      style: IconButton.styleFrom(
                        visualDensity: VisualDensity.standard,
                      ),
                      onPressed: () async {
                        final confirmed = await confirmDestructive(
                          context,
                          title: l10n.confirmRemovalTitle(l10n.providerApiKey),
                          body: l10n.confirmDestructiveSearchKey,
                          actionLabel: l10n.providerRemove,
                        );
                        if (confirmed) await _removeKey(engine, secret);
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The most severe health status among an engine's keys (authInvalid >
  /// rateLimited > checking > healthy). Drives the header status pill.
  KeyHealthStatus? _worstHealth(
    EngineHealthNotifier health,
    List<String> keys,
  ) {
    int rank(KeyHealthStatus s) => switch (s) {
      KeyHealthStatus.authInvalid => 3,
      KeyHealthStatus.rateLimited => 2,
      KeyHealthStatus.checking => 1,
      KeyHealthStatus.healthy => 0,
    };
    KeyHealthStatus? worst;
    for (final k in keys) {
      final h = health.healthOf(keyFingerprint(k));
      if (h == null) continue;
      if (worst == null || rank(h.status) > rank(worst)) worst = h.status;
    }
    return worst;
  }

  Widget _overrideSection(ThemeData theme, ColorScheme cs, String engine) {
    final l10n = AppLocalizations.of(context);
    final expanded = _overrideExpanded[engine] ?? false;
    final enabled = _overrideOn[engine] ?? false;
    final active = enabled && (_baseUrls[engine]?.isNotEmpty ?? false);
    final backend = ref.read(searchBackendsProvider)[engine];
    final officialUrl = backend?.defaultEndpoint ?? '';
    final placeholder = officialUrl.isNotEmpty
        ? officialUrl
        : 'https://your-host/search';
    final ctl = _urlCtls[engine] ??= TextEditingController();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Collapsible header (_FoldOutHeader).
        _FoldOutHeader(
          expanded: expanded,
          onTap: () => setState(() => _overrideExpanded[engine] = !expanded),
          borderRadius: const BorderRadius.only(
            bottomLeft: Radius.circular(AppRadius.md),
            bottomRight: Radius.circular(AppRadius.md),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final labelStyle = theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              );
              final state = active ? l10n.statusOn : l10n.statusOff;
              return Row(
                children: [
                  SizedBox(
                    width: _kRowIconColumn,
                    child: Center(
                      widthFactor: 1,
                      child: Icon(
                        AppIcons.externalLink,
                        size: 15,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      l10n.webSearchEndpointOverride,
                      style: labelStyle,
                    ),
                  ),
                  // On/Off badge — same width as the keys badge and the
                  // pill, unless that would break the label in a word.
                  SettingsHeaderBadge(
                    width: _rowBadgeWidth(
                      context,
                      rowWidth: constraints.maxWidth,
                      label: l10n.webSearchEndpointOverride,
                      labelStyle: labelStyle,
                      text: state,
                    ),
                    text: state,
                    bg: active
                        ? cs.primaryContainer
                        : cs.surfaceContainerHighest,
                    fg: active ? cs.onPrimaryContainer : context.appOptionText,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Icon(
                    expanded ? AppIcons.expandLess : AppIcons.expandMore,
                    size: 16,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                ],
              );
            },
          ),
        ),

        // Expandable body
        if (expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // One node: the switch reads its status line, which used to
                // be read in the engine card's name (SET-38). The status
                // that repeats the switch's name is said once.
                MergeSemantics(
                  child: Row(
                    children: [
                      AppSwitch(
                        label: l10n.webSearchCustomEndpoint,
                        value: enabled,
                        onChanged: (v) => _setOverrideEnabled(engine, v),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: ExcludeSemantics(
                          excluding: active,
                          child: Text(
                            active
                                ? l10n.webSearchCustomEndpoint
                                : officialUrl.isNotEmpty
                                ? l10n.webSearchOfficialEndpoint
                                : l10n.webSearchNeedsEndpoint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Focus(
                  onFocusChange: (focused) {
                    if (!focused) _saveBaseUrlQuiet(engine, ctl.text);
                  },
                  child: TextField(
                    controller: ctl,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    autocorrect: false,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                    decoration: InputDecoration(
                      hintText: placeholder,
                      // The official address wraps where one line can't
                      // hold it, the field growing (owner, 2026-11-30,
                      // SET-57.4 A; DESIGN.md §7): a second line, and on a
                      // 320 px phone a third for Brave's, so it is never cut.
                      hintMaxLines: 3,
                      isDense: true,
                      filled: true,
                      fillColor: enabled
                          ? cs.surface
                          : cs.surfaceContainerHighest.withValues(alpha: 0.5),
                    ),
                    onChanged: (v) => setState(() {}),
                    onSubmitted: (v) => _setBaseUrl(engine, v),
                    // Enter only keeps the focus here, so no blur save
                    // follows: Flutter calls onSubmitted for the same Enter,
                    // and a save in both would write and announce it twice.
                    onEditingComplete: () {},
                    contextMenuBuilder: appTextContextMenu,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// ── Sub-widgets ──────────────────────────────────────────────────────────────

/// The width of the leading icon column in every row of an engine card.
///
/// The header carries a 20pt drag handle; the "API keys" and "Endpoint
/// override" rows carry 15pt icons. Left-aligning three different widths put
/// their centres 2.5pt apart and, with different gaps after them, started the
/// engine name 13pt further right than the section titles below it — a visible
/// step down the card.
///
/// One fixed column centres every icon on the same axis and starts every label
/// at the same x, whatever icon a row happens to use.
const double _kRowIconColumn = 24;

/// The width EVERY badge on this screen is laid out to.
///
/// Three different things sit in the same right-hand column of an engine card:
/// the status pill (Ready / Off / Key invalid), the API-keys badge (a count or
/// "None") and the endpoint badge (On / Off). They were sized independently —
/// the pill by a `minWidth` floor, the badges by a hardcoded 56 — so a card
/// showed a 150pt pill above two 56pt badges, stacked on the same right edge.
///
/// One measurement fixes all three: the widest label any of them can show, in
/// the CURRENT language. Hardcoding is wrong here because the answer differs —
/// the widest English state is "Key invalid", the widest Chinese "已达上限" —
/// and a number tuned to one clips or wastes space in the other.
///
/// Measured with the pill's own style (the largest of the three) in the font
/// it is drawn in, plus its dot and padding, so the widest case fits and the
/// rest align to it. [context] is inside the engine card, under the text
/// style the pill inherits.
double statusBadgeWidth(BuildContext context) {
  final l10n = AppLocalizations.of(context);
  var widest = 0.0;
  for (final s in [
    l10n.statusReady,
    l10n.statusOff,
    l10n.statusOn,
    l10n.actionNone,
    l10n.webSearchKeyInvalid,
    l10n.webSearchLimitHit,
  ]) {
    widest = math.max(widest, _lineWidth(context, s, _pillTextStyle(context)));
  }
  // dot (6) + gap (5) + horizontal padding (2 x sm), matching the pill's Row.
  return widest + 6 + 5 + AppSpacing.sm * 2;
}

/// The status pill's label style. The size the pill actually renders at:
/// measuring at a literal while drawing at the scaled size would reserve the
/// wrong width, and the text would clip once the user raised the font.
TextStyle _pillTextStyle(BuildContext context) => TextStyle(
  fontSize: AppTypography.scaled(context, 0.85),
  fontWeight: FontWeight.w600,
  letterSpacing: 0.2,
);

/// The one-line width of [text] as a [Text] with [style] draws it in
/// [context]: in the inherited text style's font, at the screen's text scale.
/// Measuring in the engine's default font instead reserved a width for a
/// font the pill is not drawn in (SET-32).
double _lineWidth(BuildContext context, String text, TextStyle? style) {
  var resolved = DefaultTextStyle.of(context).style.merge(style);
  if (MediaQuery.boldTextOf(context)) {
    resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  final painter = TextPainter(
    text: TextSpan(text: text, style: resolved),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// The width of an engine card's API keys or Endpoint override badge showing
/// [text] beside [label] in a row [rowWidth] wide: the status pill's, so the
/// card's right-hand column is one size; or, where a word of [label] would
/// not fit beside that, the badge's own text with the pill's padding, so the
/// label breaks only between words (owner, 2026-11-11, SET-32). [context] is
/// inside the card.
double _rowBadgeWidth(
  BuildContext context, {
  required double rowWidth,
  required String label,
  required TextStyle? labelStyle,
  required String text,
}) {
  final shared = statusBadgeWidth(context);
  // Icon column, gap, badge, gap, chevron.
  final beside =
      rowWidth - _kRowIconColumn - AppSpacing.sm - shared - AppSpacing.xs - 16;
  if (WholeWordsText.longestWord(context, label, style: labelStyle) <= beside) {
    return shared;
  }
  return _lineWidth(context, text, SettingsHeaderBadge.textStyle(context)) +
      AppSpacing.sm * 2;
}

/// An engine card's fold-out header (API keys, Endpoint override): a button
/// with its expanded state (SET-35) and Material's Collapsed / Expanded as
/// its spoken hint, as Providers & models' ExpansionTile rows say it, and the
/// new state spoken after a tap as they speak it (owner, 2026-11-13,
/// SET-35.1), at least 48 px tall with its row centred; larger text still
/// grows it (owner, 2026-11-13, SET-35.2).
class _FoldOutHeader extends StatelessWidget {
  const _FoldOutHeader({
    required this.expanded,
    required this.onTap,
    required this.child,
    this.borderRadius,
  });

  final bool expanded;
  final VoidCallback onTap;
  final BorderRadius? borderRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) => FoldOutStateAnnouncer(
    expanded: expanded,
    child: Semantics(
      button: true,
      expanded: expanded,
      hint: foldOutStateHint(context, expanded: expanded),
      child: InkWell(
        onTap: onTap,
        borderRadius: borderRadius,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            heightFactor: 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm + 2,
              ),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.ready, required this.keyless, this.health});

  final bool ready;
  final bool keyless;

  /// Worst health among the engine's keys; when it's a blocked status the pill
  /// turns red/amber to signal the engine is (partly) disabled.
  final KeyHealthStatus? health;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final cs = Theme.of(context).colorScheme;

    // A blocked key overrides the ready/grey states with a red/amber warning.
    if (health == KeyHealthStatus.authInvalid ||
        health == KeyHealthStatus.rateLimited) {
      final isAuth = health == KeyHealthStatus.authInvalid;
      final c = isAuth ? cs.error : cs.tertiary;
      final label = isAuth ? l10n.webSearchKeyInvalid : l10n.webSearchLimitHit;
      // The same two sentences the screen's own banners use — one catalog entry
      // per state, so the tooltip cannot drift out of translation.
      final tip = isAuth
          ? l10n.webSearchInvalidBanner
          : l10n.webSearchLimitBanner;
      return Tooltip(
        message: tip,
        child: _pill(context, c, c.withValues(alpha: 0.12), label),
      );
    }

    final color = ready ? cs.primary : cs.onSurfaceVariant;
    final bgColor = color.withValues(alpha: 0.12);
    final label = ready ? l10n.statusReady : l10n.statusOff;
    return _pill(context, color, bgColor, label);
  }

  Widget _pill(BuildContext context, Color color, Color bgColor, String label) {
    return Container(
      width: statusBadgeWidth(context),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: _pillTextStyle(
                context,
              ).copyWith(color: Theme.of(context).colorScheme.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}

/// Web access's Add key dialog. It owns its field's controller and disposes it
/// in its own State, after the closing animation has unmounted the field
/// (SET-35 line 3), as Weather's Add a city dialog does.
class _AddKeyDialog extends StatefulWidget {
  const _AddKeyDialog({required this.engine});
  final String engine;

  @override
  State<_AddKeyDialog> createState() => _AddKeyDialogState();
}

class _AddKeyDialogState extends State<_AddKeyDialog> {
  final _key = TextEditingController();

  /// Add waits for a key, as Add provider's does (owner, 2026-11-24,
  /// SET-47 line 7 A; SET-09): only spaces are no key.
  bool get _hasKey => _key.text.trim().isNotEmpty;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  void _submit() {
    if (_hasKey) Navigator.pop(context, _key.text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FormDialog(
      title: l10n.webSearchAddEngineKey(
        SearchConfigRepo.engineLabel(widget.engine),
      ),
      submitLabel: l10n.actionAdd,
      cancelLabel: l10n.actionCancel,
      submitEnabled: _hasKey,
      onSubmit: _submit,
      children: [
        TextField(
          controller: _key,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.webSearchApiKey),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          contextMenuBuilder: appTextContextMenu,
        ),
      ],
    );
  }
}
