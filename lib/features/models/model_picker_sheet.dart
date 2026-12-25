import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../core/stable_sort.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tag_content_palette.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/search_box.dart';
import '../providers/providers_controller.dart';
import 'model_display_name.dart';

/// Shared model-selection sheet used by every tool (Chat, the Workshop, Draw,
/// Translate, OCR, Scribe, Lookup, Call, the agents' editors and Settings'
/// speech models) so they stay consistent. The main list shows the models
/// the user pinned first, then the rest most-recently-used first; browse by
/// provider/tag, recently added, or search, scoped to [modelFilter].
///
/// Content only: open it with [showAppPickerSheet], which supplies the sheet
/// geometry every picker shares.
///
/// Decoupled from any feature controller: selection is reported via
/// [onSelected] (the caller wires it to its own controller). Pass [modelFilter]
/// to restrict the visible set (e.g. Draw passes `(m) => m.caps.imageGen`).
/// Every row of a saved model has a pin button; the pins are one list for
/// every picker (`ProvidersState.pinnedModelRefs`), each picker showing the
/// ones its filter keeps.
class ModelPickerSheet extends ConsumerStatefulWidget {
  const ModelPickerSheet({
    super.key,
    required this.currentRef,
    required this.onSelected,
    this.modelFilter,
    this.title,
    this.fixedOptions = const [],
    this.voice = false,
  });

  /// Currently-selected `providerId/modelId` (highlighted, may be empty).
  final String currentRef;

  /// Called with the chosen `providerId/modelId`, or a [fixedOptions]
  /// choice's [ModelPickerOption.value]. The sheet pops itself after.
  final ValueChanged<String> onSelected;

  /// Optional predicate to restrict which models are offered.
  final bool Function(ent.Model)? modelFilter;

  /// Sheet title. Null uses the localized default ("Select model"), resolved at
  /// build time so it follows the app language.
  final String? title;

  /// The caller's own choices that are not saved models (Lookup's
  /// "Dictionary only", OCR's on-device model, Live STT's "Same as
  /// Dictation"): listed above everything in the main list, the user's
  /// pinned models included, and in search, but never inside the
  /// by-provider, by-tag or recent groups. They have no pin button: the
  /// user's pins are saved models only.
  final List<ModelPickerOption> fixedOptions;

  /// Shows the voice tag vocabulary (Local, STT, TTS, Live, Batch) on rows and
  /// in By tag, instead of the language-model tags. Only Local is in both.
  final bool voice;

  @override
  ConsumerState<ModelPickerSheet> createState() => _ModelPickerSheetState();
}

/// A [ModelPickerSheet] choice that is not a saved model.
@immutable
class ModelPickerOption {
  const ModelPickerOption({
    required this.value,
    required this.label,
    this.provider,
    this.icon,
    this.tagIds = const [],
  });

  /// Reported to [ModelPickerSheet.onSelected]; selected when it equals
  /// [ModelPickerSheet.currentRef]. See [ModelPickerSheet.fixedOptions].
  final String value;
  final String label;

  /// Shown after the label like a model's provider ("PP-OCRv6 · On-device").
  final String? provider;

  /// Replaces the model icon.
  final IconData? icon;

  /// Tags shown under the label, like a saved model's (Local).
  final List<String> tagIds;
}

enum _PickerView {
  root,
  byProvider,
  byTag,
  providerModels,
  tagModels,
  addedModels,
}

/// What a view shows below the search field: [top], the first view's group
/// chips and divider, then its [rows], or a [message] in their place.
class _PickerBody {
  const _PickerBody.rows(
    List<Widget> this.rows, {
    this.top = const [],
    this.modelList = true,
  }) : message = null;

  const _PickerBody.message(Widget this.message, {this.top = const []})
    : rows = null,
      modelList = false;

  final List<Widget> top;
  final List<Widget>? rows;
  final Widget? message;

  /// Whether [rows] are a model list, which on its own has a scrollbar and
  /// closes the keyboard as it is dragged; By provider and By tag have
  /// neither.
  final bool modelList;
}

class _ModelPickerSheetState extends ConsumerState<ModelPickerSheet> {
  String _query = '';
  _PickerView _view = _PickerView.root;
  String? _drillId; // provider id or tag id depending on the view
  String _drillName = '';

  /// The sheet's content below its drag handle, and the first view's group
  /// chips and list: each scrolls as one page when it is too short for what
  /// stays above its list (XC-41.18).
  final _page = ScrollController();
  final _chipsAndList = ScrollController();

  /// The search field, kept (with its text and focus) as the keyboard fold
  /// moves it out of the page's scroll and back.
  final _searchKey = GlobalKey();

  @override
  void dispose() {
    _page.dispose();
    _chipsAndList.dispose();
    super.dispose();
  }

  /// Applies the caller's filter to a model list.
  List<ent.Model> _filter(List<ent.Model> models) {
    final f = widget.modelFilter;
    return f == null ? models : models.where(f).toList();
  }

  void _go(_PickerView v, {String? id, String name = ''}) {
    _toTitle();
    setState(() {
      _view = v;
      _drillId = id;
      _drillName = name;
    });
  }

  void _back() {
    _toTitle();
    setState(() {
      _view = switch (_view) {
        _PickerView.providerModels => _PickerView.byProvider,
        _PickerView.tagModels => _PickerView.byTag,
        _ => _PickerView.root,
      };
      _drillId = null;
    });
  }

  /// A view opens at its title, also in a sheet whose content scrolls.
  void _toTitle() {
    if (_page.hasClients) _page.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final data = ref.watch(providersControllerProvider).asData?.value;
    if (data == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final tagsById = {
      for (final t in widget.voice ? data.voiceTags : data.tags) t.id: t,
    };
    final searching = _query.trim().isNotEmpty;
    final body = searching
        ? _buildSearchResults(l10n, data, tagsById)
        : _buildView(l10n, data, tagsById);
    final room = _ModelPickerTile.leastHeight(context);

    // With an on-screen keyboard up in a sheet it leaves too short (a phone
    // on its side: 86-101 px under the status bar with Gboard), the title
    // and the first view's group chips fold, as the drag handle does, and
    // the search field, drawn compact, stays at the sheet's top with the
    // results scrolling under it, so what is found can be read and picked
    // while typing; all return when the keyboard closes (coordinator,
    // 2026-11-11, XC-41 line 21).
    final folded = AppPickerSheet.keyboardFoldOf(context);
    // The group chips' outlines 8 px under the field, whatever their touch
    // areas add, and any other view's first row 16 px under it (the layer
    // rule, DESIGN.md §4).
    final chips = !searching && _view == _PickerView.root;
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(
        folded: folded,
        below: chips ? AppSpacing.sm - _chipSlack(context) : AppSpacing.md,
      ),
      child: SearchBox(
        compact: folded,
        onChanged: (v) => setState(() => _query = v),
      ),
    );
    if (folded) {
      // A field taller than the sheet (OS text ×2) scrolls rather than
      // overflow; the results keep the sheet's primary scroll.
      return CustomScrollView(
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: search),
          SliverFillRemaining(child: _list(body)),
        ],
      );
    }

    // The title and search field stay above the view while they leave it a
    // row. A shorter sheet, such as a phone on its side at OS text x2,
    // scrolls everything below its drag handle as one page instead of
    // overflowing (XC-41.18).
    return Scrollbar(
      controller: _page,
      child: CustomScrollView(
        controller: _page,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: AppPickerHeader(
              title: _title(l10n, searching),
              onBack: _view == _PickerView.root ? null : _back,
            ),
          ),
          SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            room,
            () => _alone(body, room),
            () => _slivers(body),
          ),
        ],
      ),
    );
  }

  /// How far a group chip's touch area reaches past its outline: the chips
  /// have 4 px above and below their labels.
  static double _chipSlack(BuildContext context) =>
      AppPickerSheet.chipSlack(context, padding: AppSpacing.xs);

  String _title(AppLocalizations l10n, bool searching) {
    final base = switch (_view) {
      _PickerView.root => widget.title ?? l10n.modelSelect,
      _PickerView.byProvider => l10n.modelGroupByProvider,
      _PickerView.byTag => l10n.modelGroupByTag,
      _PickerView.addedModels => l10n.modelRecentlyAdded,
      _PickerView.providerModels => _drillName,
      _PickerView.tagModels => '#$_drillName',
    };
    // While searching, show the scope so the user knows results are filtered
    // within the current group (e.g. "Search · #Coding").
    if (!searching) return base;
    final scoped =
        _view == _PickerView.providerModels ||
        _view == _PickerView.tagModels ||
        _view == _PickerView.addedModels;
    return scoped ? l10n.modelSearchScoped(base) : l10n.modelSearchResults;
  }

  _PickerBody _buildView(
    AppLocalizations l10n,
    ProvidersState data,
    Map<String, ent.Tag> tagsById,
  ) {
    switch (_view) {
      case _PickerView.root:
        // The caller's fixed choices, then the user's pinned models that
        // this picker lists, in the order they were pinned, then every
        // other model, most-recently-used first, the rest in the order
        // Providers & models lists them (a stable sort, XC-73.9 A), below
        // quick navigation into grouped browsing.
        final models = _filter(data.models);
        final byRef = {for (final m in models) modelRefOf(m): m};
        final pins = [for (final r in data.pinnedModelRefs) ?byRef[r]];
        final pinnedRefs = {for (final m in pins) modelRefOf(m)};
        final rest = stableSorted([
          for (final m in models)
            if (!pinnedRefs.contains(modelRefOf(m))) m,
        ], _byRecent);
        return _modelList(
          l10n,
          rest,
          data,
          tagsById,
          sortByRecent: false,
          fixed: widget.fixedOptions,
          pins: pins,
          top: [
            Padding(
              // The chips' outlines 16 px over the first model, the divider
              // just above it (the layer rule, DESIGN.md §4), whatever
              // their touch areas add; the search field keeps the 8 above.
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md - _chipSlack(context) - 1,
              ),
              child: Wrap(
                spacing: AppSpacing.sm,
                // Wrapped rows 8 px apart on their outlines, as the chips in a
                // row are (owner, 2026-11-24): each chip's 48 px touch area
                // reaches past its outline, so the rows overlap those areas
                // between the chips (DESIGN.md's overlapping-target
                // exception, ROWS-1 B).
                runSpacing: AppSpacing.sm - 2 * _chipSlack(context),
                children: [
                  if (_filter(data.models).isNotEmpty)
                    ActionChip(
                      avatar: const Icon(AppIcons.recentlyAdded, size: 16),
                      label: Text(l10n.modelRecentlyAdded),
                      labelPadding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xs,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      onPressed: () => _go(_PickerView.addedModels),
                    ),
                  ActionChip(
                    avatar: const Icon(AppIcons.settingsProviders, size: 16),
                    label: Text(l10n.modelGroupByProvider),
                    labelPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.xs,
                    ),
                    onPressed: () => _go(_PickerView.byProvider),
                  ),
                  ActionChip(
                    avatar: const Icon(AppIcons.tagOutline, size: 16),
                    label: Text(l10n.modelGroupByTag),
                    labelPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.xs,
                    ),
                    onPressed: () => _go(_PickerView.byTag),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
          ],
        );

      case _PickerView.byProvider:
        final providers = data.providers.where((p) {
          return _filter(data.modelsFor(p.id)).isNotEmpty;
        }).toList();
        return _PickerBody.rows(modelList: false, [
          for (final p in providers)
            ListTile(
              leading: const Icon(AppIcons.settingsProviders),
              title: Text(modelProviderName(l10n, data, p.id)),
              subtitle: Text(
                l10n.modelCount(_filter(data.modelsFor(p.id)).length),
              ),
              trailing: const Icon(AppIcons.chevron),
              onTap: () => _go(
                _PickerView.providerModels,
                id: p.id,
                name: modelProviderName(l10n, data, p.id),
              ),
            ),
        ]);

      case _PickerView.byTag:
        final tags = tagsById.values;
        return _PickerBody.rows(modelList: false, [
          for (final t in tags)
            if (_filter(
              data.models.where((m) => m.tagIds.contains(t.id)).toList(),
            ).isNotEmpty)
              ListTile(
                leading: Icon(
                  AppIcons.tag,
                  color: TagContentPalette.swatch(t.colorValue),
                ),
                title: Text(ent.tagLabel(l10n, t)),
                subtitle: Text(
                  l10n.modelCount(
                    _filter(
                      data.models
                          .where((m) => m.tagIds.contains(t.id))
                          .toList(),
                    ).length,
                  ),
                ),
                trailing: const Icon(AppIcons.chevron),
                onTap: () => _go(
                  _PickerView.tagModels,
                  id: t.id,
                  name: ent.tagLabel(l10n, t),
                ),
              ),
        ]);

      case _PickerView.addedModels:
        return _modelList(
          l10n,
          _recentlyAdded(data),
          data,
          tagsById,
          sortByRecent: false,
        );

      case _PickerView.providerModels:
        return _modelList(
          l10n,
          _filter(data.modelsFor(_drillId!)),
          data,
          tagsById,
        );

      case _PickerView.tagModels:
        final models = _filter(
          data.models.where((m) => m.tagIds.contains(_drillId)).toList(),
        );
        return _modelList(l10n, models, data, tagsById);
    }
  }

  /// The set of models the current view is scoped to (after [_filter]). Search
  /// filters within this set.
  List<ent.Model> _scopedModels(ProvidersState data) {
    final scoped = switch (_view) {
      _PickerView.providerModels => data.modelsFor(_drillId ?? ''),
      _PickerView.tagModels =>
        data.models.where((m) => m.tagIds.contains(_drillId)).toList(),
      _PickerView.addedModels => _recentlyAdded(data),
      _ => data.models,
    };
    return _filter(scoped);
  }

  /// Most recently used first; with [stableSorted], the rest, never used,
  /// keep the order the list had (XC-73.9 A).
  static int _byRecent(ent.Model a, ent.Model b) =>
      b.lastUsedAt.compareTo(a.lastUsedAt);

  /// Recently added: the picker's own models, newest first, up to 20. The
  /// 20 newest of every kind, filtered after, left none once 20 others were
  /// added after them (owner, 2026-11-25, XC-70.10 A).
  List<ent.Model> _recentlyAdded(ProvidersState data) =>
      data.recentlyAddedModels(limit: 20, where: widget.modelFilter);

  _PickerBody _buildSearchResults(
    AppLocalizations l10n,
    ProvidersState data,
    Map<String, ent.Tag> tagsById,
  ) {
    final q = _query.trim();
    // Fuzzy-score each model against the best of its name/apiName/provider/
    // tags, keep matches, and rank by score (best first).
    final scoped = _scopedModels(data);
    final scored = <(int score, ent.Model model)>[];
    for (final m in scoped) {
      final candidates = <String>[
        m.displayName,
        m.apiName,
        modelProviderName(l10n, data, m.providerId),
        for (final id in m.tagIds)
          if (tagsById[id] case final tag?) ...[
            tag.label,
            ent.tagLabel(l10n, tag),
          ],
      ];
      int? best;
      for (final c in candidates) {
        final s = fuzzyScore(q, c);
        if (s != null && (best == null || s > best)) best = s;
      }
      if (best != null) scored.add((best, m));
    }
    // Equal scores keep the order the view lists them in (XC-73.9 A).
    final models = [
      for (final e in stableSorted(scored, (a, b) => b.$1.compareTo(a.$1)))
        e.$2,
    ];
    // Fixed choices match on their label and provider, and only outside a
    // group, where the main list shows them too. The user's pins are found
    // as every model is, in their ranked place, with no group of their own.
    final grouped = _view != _PickerView.root;
    final fixed = [
      if (!grouped)
        for (final o in widget.fixedOptions)
          if (fuzzyScore(q, o.label) != null ||
              (o.provider != null && fuzzyScore(q, o.provider!) != null))
            o,
    ];
    // A search that misses in a picker with choices is not an empty picker:
    // say nothing matched, without the setup button the empty state offers.
    if (models.isEmpty &&
        fixed.isEmpty &&
        (scoped.isNotEmpty || (!grouped && widget.fixedOptions.isNotEmpty))) {
      return _PickerBody.message(
        Text(l10n.modelSearchNoMatches, textAlign: TextAlign.center),
      );
    }
    // Already ranked by relevance; don't re-sort by recency.
    return _modelList(
      l10n,
      models,
      data,
      tagsById,
      sortByRecent: false,
      fixed: fixed,
    );
  }

  /// A heading over the main list's pinned models and over the rest, as the
  /// currency picker's.
  Widget _heading(String label) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.xs,
      ),
      child: Semantics(
        header: true,
        child: Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// [m]'s row, with its pin button: a sibling of the row's tap, so pinning
  /// or unpinning never chooses the model or closes the sheet.
  Widget _modelTile(
    AppLocalizations l10n,
    ent.Model m,
    ProvidersState data,
    Map<String, ent.Tag> tagsById,
  ) {
    final modelRef = modelRefOf(m);
    final pinned = data.pinnedModelRefs.contains(modelRef);
    final cs = Theme.of(context).colorScheme;
    return _ModelPickerTile(
      key: ValueKey('model-row-$modelRef'),
      displayName: m.displayName,
      providerName: modelProviderName(l10n, data, m.providerId),
      tags: [
        for (final id in m.tagIds)
          if (tagsById[id] != null) tagsById[id]!,
      ],
      selected: modelRef == widget.currentRef,
      onTap: () {
        widget.onSelected(modelRef);
        Navigator.of(context).pop();
      },
      pin: IconButton(
        key: ValueKey('model-pin-$modelRef'),
        constraints: const BoxConstraints.tightFor(
          width: kIconButtonHighlight,
          height: kIconButtonHighlight,
        ),
        tooltip: pinned
            ? l10n.modelUnpin(m.displayName)
            : l10n.modelPin(m.displayName),
        color: pinned ? cs.primary : cs.onSurfaceVariant,
        icon: Icon(pinned ? AppIcons.pinned : AppIcons.pin),
        onPressed: () => ref
            .read(providersControllerProvider.notifier)
            .toggleModelPin(modelRef),
      ),
    );
  }

  _PickerBody _modelList(
    AppLocalizations l10n,
    List<ent.Model> models,
    ProvidersState data,
    Map<String, ent.Tag> tagsById, {
    bool sortByRecent = true,
    List<ModelPickerOption> fixed = const [],
    List<ent.Model> pins = const [],
    List<Widget> top = const [],
  }) {
    if (models.isEmpty && fixed.isEmpty && pins.isEmpty) {
      return _PickerBody.message(
        top: top,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.modelNone, textAlign: TextAlign.center),
            const SizedBox(height: AppSpacing.sm),
            FilledButton(
              onPressed: () {
                final router = GoRouter.of(context);
                Navigator.of(context).pop();
                // Voice pickers set up speech models, so they open the
                // speech section (owner, 2026-11-06, XC-36.2).
                router.push(
                  widget.voice
                      ? '/settings/providers?section=speech'
                      : '/settings/providers',
                );
              },
              child: Text(l10n.providerTitle, textAlign: TextAlign.center),
            ),
          ],
        ),
      );
    }
    final ordered = sortByRecent ? stableSorted(models, _byRecent) : models;
    return _PickerBody.rows(top: top, [
      for (final o in fixed)
        _ModelPickerTile(
          displayName: o.label,
          providerName: o.provider,
          icon: o.icon,
          tags: [
            for (final id in o.tagIds)
              if (tagsById[id] != null) tagsById[id]!,
          ],
          selected: o.value == widget.currentRef,
          onTap: () {
            widget.onSelected(o.value);
            Navigator.of(context).pop();
          },
        ),
      // The user's pins, under Pinned, then the rest under All models, as
      // Convert's currency picker lists its pins (owner, 2026-12-01).
      if (pins.isNotEmpty) ...[
        _heading(l10n.modelPinned),
        for (final m in pins) _modelTile(l10n, m, data, tagsById),
        if (ordered.isNotEmpty) _heading(l10n.modelAll),
      ],
      for (final m in ordered) _modelTile(l10n, m, data, tagsById),
      const SizedBox(height: AppSpacing.lg),
    ]);
  }

  /// [body] in a box of its own: the first view's group chips and divider
  /// stay above its list while that keeps [room], else the two scroll as one.
  Widget _alone(_PickerBody body, double room) {
    if (body.top.isEmpty) return _list(body);
    return Scrollbar(
      controller: _chipsAndList,
      child: CustomScrollView(
        controller: _chipsAndList,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          for (final top in body.top) SliverToBoxAdapter(child: top),
          if (body.rows == null)
            _tail(body)
          else
            AppPickerSheet.fillOrScroll(
              room,
              () => _list(body),
              () => _tail(body),
            ),
        ],
      ),
    );
  }

  /// [body]'s rows or message, without [_PickerBody.top], scrolling on their
  /// own.
  Widget _list(_PickerBody body) {
    final rows = body.rows;
    if (rows == null) return CustomScrollView(slivers: [_tail(body)]);
    if (!body.modelList) return ListView(children: rows);
    return Scrollbar(
      child: ListView(
        primary: true,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: rows,
      ),
    );
  }

  /// [body] as part of a scroll that holds what is above it.
  Widget _slivers(_PickerBody body) => SliverMainAxisGroup(
    slivers: [
      for (final top in body.top) SliverToBoxAdapter(child: top),
      _tail(body),
    ],
  );

  /// [body]'s rows; or its message, centred in what is left, or at its own
  /// height where what is left is less, inset like the title and search
  /// field above it (REG-243).
  Widget _tail(_PickerBody body) => switch (body.rows) {
    final rows? => SliverList.list(children: rows),
    null => SliverFillRemaining(
      hasScrollBody: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: Center(child: body.message),
      ),
    ),
  };
}

/// A model row: its name and provider, then its tags, and at its end its
/// [pin] button. The API name is in Providers & models.
class _ModelPickerTile extends StatelessWidget {
  const _ModelPickerTile({
    super.key,
    required this.displayName,
    required this.providerName,
    required this.tags,
    required this.selected,
    required this.onTap,
    this.icon,
    this.pin,
  });

  final String displayName;
  final String? providerName;
  final List<ent.Tag> tags;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  /// A saved model's pin button, beside the row's tap rather than in it, as
  /// a currency row's. A fixed choice has none; its row keeps the button's
  /// room, so every ✓ lines up.
  final Widget? pin;

  /// The 48 px target, the floor of a row's height.
  static const minHeight = 48.0;

  /// Above and below the name and tags.
  static const verticalPadding = AppSpacing.sm;

  /// Between the name and the tags, and between tags.
  static const _tagGap = 4.0;

  static const _tagPadding = EdgeInsets.symmetric(horizontal: 6, vertical: 2);

  static double _tagFontSize(BuildContext context) =>
      AppTypography.scaled(context, 0.8);

  /// A row with its name on one line and one line of tags: the least room a
  /// list keeps below what stays above it, before the two scroll as one
  /// (XC-41.18).
  static double leastHeight(BuildContext context) {
    final theme = Theme.of(context);
    final tiles = ListTileTheme.of(context);
    double line(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: 'M', style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final name = line(tiles.titleTextStyle ?? theme.textTheme.bodyLarge);
    final tag = line(
      (tiles.subtitleTextStyle ?? theme.textTheme.bodyMedium)?.copyWith(
        fontSize: _tagFontSize(context),
      ),
    );
    return math.max(
      minHeight,
      name + _tagGap + tag + _tagPadding.vertical + 2 * verticalPadding,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    // The pin's glyph ends at the theme's 16 px from the sheet's edge, as a
    // row's ✓ or chevron does elsewhere; the ✓ sits before it.
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: AppSpacing.xs),
      child: Row(
        children: [
          Expanded(child: _tile(context, theme, cs, l10n)),
          pin ?? const SizedBox(width: kMinInteractiveDimension),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context,
    ThemeData theme,
    ColorScheme cs,
    AppLocalizations l10n,
  ) {
    return ListTile(
      // As tall as the name and tags plus even padding, with the 48 px
      // target as the floor.
      minTileHeight: minHeight,
      minVerticalPadding: verticalPadding,
      contentPadding: const EdgeInsetsDirectional.only(
        start: AppSpacing.md,
        end: AppSpacing.xs,
      ),
      leading: Icon(
        icon ?? AppIcons.model,
        color: selected ? cs.primary : null,
      ),
      // The tick alone marks the choice, as in Call's Language and Level tabs
      // and the voice picker (REG-232, XC-41.19): the name keeps the rows'
      // colour, where `selected` alone would draw it in the primary blue.
      // `selected` still tells screen readers.
      title: DefaultTextStyle.merge(
        style: TextStyle(
          color: theme.listTileTheme.titleTextStyle?.color ?? cs.onSurface,
        ),
        child: providerName == null
            ? Text(displayName)
            : _NameWithProvider(name: displayName, provider: providerName!),
      ),
      subtitle: tags.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: _tagGap),
              child: Wrap(
                spacing: _tagGap,
                runSpacing: _tagGap,
                children: [
                  for (final t in tags)
                    Container(
                      padding: _tagPadding,
                      decoration: BoxDecoration(
                        color: TagContentPalette.swatch(
                          t.colorValue,
                        ).withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        ent.tagLabel(l10n, t),
                        style: TextStyle(
                          fontSize: _tagFontSize(context),
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                ],
              ),
            ),
      trailing: selected ? Icon(AppIcons.statusCheck, color: cs.primary) : null,
      selected: selected,
      onTap: onTap,
    );
  }
}

/// "Name · Provider" on one line when that fits; otherwise the name, with the
/// provider on the line below it.
class _NameWithProvider extends StatelessWidget {
  const _NameWithProvider({required this.name, required this.provider});

  final String name;
  final String provider;

  @override
  Widget build(BuildContext context) {
    final muted = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final separated = '  ·  $provider';
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(
            style: DefaultTextStyle.of(context).style,
            text: name,
            children: [TextSpan(text: separated, style: muted)],
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout(maxWidth: constraints.maxWidth);
        final fits = !painter.didExceedMaxLines;
        painter.dispose();
        // The name stays its own Text in both forms, as in other pickers.
        if (fits) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(name),
              Text(separated, style: muted),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(name),
            Text(provider, style: muted),
          ],
        );
      },
    );
  }
}
