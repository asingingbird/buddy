import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../source_attribution.dart';
import '../tokens.dart';
import 'control_hit_target.dart';
import 'markdown_remote_content.dart';

export '../source_attribution.dart';

/// Compact, unboxed attribution: provider and licence links, without metadata.
class SourcesSection extends StatelessWidget {
  const SourcesSection({super.key, required this.sources});
  final List<SourceAttribution> sources;

  static bool isHttps(String value) {
    final uri = Uri.tryParse(value);
    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }

  /// Whether a section of [sources] draws anything: one has an https link.
  static bool shows(List<SourceAttribution> sources) =>
      sources.any((source) => isHttps(source.url));

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<SourceAttribution>>{};
    for (final source in sources) {
      if (!isHttps(source.url)) continue;
      groups.putIfAbsent(source.url, () => []).add(source);
    }
    if (groups.isEmpty) return const SizedBox.shrink();
    final l10n = AppLocalizations.of(context);
    // Short names: the provider's own short name, linked to its site.
    String sourceTitle(String value) => switch (value) {
      'Collins (via Youdao)' => 'Collins',
      _ => value,
    };
    final linkStyle = TextStyle(
      fontSize: AppTypography.scaled(context, 0.9),
      color: context.appAccent,
      decoration: TextDecoration.underline,
    );
    Widget link(String title, String url) => _SourceLink(
      onTap: () => openMarkdownLink(context, url),
      child: Text(title, style: linkStyle),
    );
    final items = <Widget>[];
    for (final group in groups.values) {
      final first = group.first;
      final osm =
          group.any(
            (source) =>
                source.licence?.startsWith('© OpenStreetMap contributors') ??
                false,
          ) ||
          first.title.startsWith('Photon');
      final provider = osm
          ? link(
              '© OpenStreetMap contributors',
              'https://www.openstreetmap.org/copyright',
            )
          : link(sourceTitle(first.title), first.url);
      final licences = <String, SourceAttribution>{
        if (!osm)
          for (final source in group)
            if (source.licence != null &&
                source.licence != 'WAQI terms' &&
                source.licence != 'ExchangeRate-API open access terms')
              '${source.licence}|${source.licenceUrl}': source,
      };
      items.add(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: provider),
            for (final source in licences.values) ...[
              const SizedBox(width: AppSpacing.sm),
              if (source.licenceUrl != null && isHttps(source.licenceUrl!))
                link('(${source.licence})', source.licenceUrl!)
              else
                Text(
                  '(${source.licence})',
                  style: linkStyle.copyWith(decoration: TextDecoration.none),
                ),
            ],
            // The dot stands 8 px after the item, as the Wrap's 8 px stands
            // before the next, and stays with the item before it, so a
            // wrapped line never starts with it (owner, 2026-11-28,
            // TOOLS-51.1 A).
            if (items.length < groups.length - 1) ...[
              const SizedBox(width: AppSpacing.sm),
              Text(
                '·',
                style: linkStyle.copyWith(
                  color: context.appSecondaryText,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.sourcesTitle,
          style: TextStyle(
            fontSize: AppTypography.scaled(context, 0.85),
            color: context.appSecondaryText,
            fontWeight: FontWeight.w600,
          ),
        ),
        Wrap(
          spacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: items,
        ),
      ],
    );
  }
}

/// Draw focus without tinting the canvas behind AA source-name ink.
class _SourceLink extends StatefulWidget {
  const _SourceLink({required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;
  @override
  State<_SourceLink> createState() => _SourceLinkState();
}

class _SourceLinkState extends State<_SourceLink> {
  bool _focused = false;

  /// The border follows the keyboard-highlight signal, as the message chips'
  /// fill does (XC-41.14, XC-45.5): a touch hides it while the link keeps
  /// focus, and the next key brings it back.
  bool get _showsFocus =>
      _focused &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) {
    if (_focused) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Semantics(
    link: true,
    identifier: 'sources-footer-link',
    child: ControlHitTarget(
      minSize: const Size(24, 24),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(
            color: _showsFocus
                ? Theme.of(context).colorScheme.primary
                : Colors.transparent,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onFocusChange: (focused) => setState(() => _focused = focused),
            borderRadius: BorderRadius.circular(AppRadius.sm),
            focusColor: Colors.transparent,
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}
