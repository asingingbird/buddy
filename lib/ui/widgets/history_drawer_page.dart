import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'whole_words_text.dart';

/// A history row's Delete red (Chat, Draw and Call): the theme's error red,
/// on the open row ([onWash]) a slightly darker one in light, so it reads
/// 4.5:1 on that row's highlight, the primary blue at 12% over the drawer
/// (owner, 2026-11-19, MENU-2 A note and its answers).
Color historyDeleteRed(BuildContext context, {required bool onWash}) {
  final theme = Theme.of(context);
  final drawer = context.appSurface;
  return deleteRedOn(
    theme,
    onWash
        ? Color.alphaBlend(
            theme.colorScheme.primary.withValues(alpha: 0.12),
            drawer,
          )
        : drawer,
  );
}

final _hanTitle = RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF]');

/// Whether a History drawer may open by a drag from the screen's edge. Not on
/// Android where the system takes that edge for its Back gesture (a
/// back-gesture inset on the drawer's side, as with gesture navigation):
/// there a quick Back swipe reached the drawer's drag before the system took
/// it, opened the drawer, and the Back then only closed it, so the tab
/// stayed. History still opens from its button; iOS, desktop and Android's
/// 3-button navigation keep the drag, and so does a page beside the side
/// rail, whose edge the shell reports as having no back-gesture inset
/// (APP-19.8).
bool historyDrawerEdgeDrag(BuildContext context) {
  if (defaultTargetPlatform != TargetPlatform.android) return true;
  final insets = MediaQuery.systemGestureInsetsOf(context);
  final edge = Directionality.of(context) == TextDirection.rtl
      ? insets.right
      : insets.left;
  return edge <= 0;
}

/// What a History drawer (Chat, Draw, Call) shows below its safe area: its
/// [title] with the new-item button ([action]), the search field ([search])
/// and the list. The title sits beside the button while its longest word
/// fits there; otherwise (a phone at the largest text) it takes the row and
/// the button goes under it, at the row's end, as a settings row stacks its
/// control (CHAT-31.5), and a word wider than the whole row is drawn smaller
/// (XC-45.12): a word never breaks, and nothing runs off the drawer.
/// The header and the field stay above the list while they leave it a row
/// ([rowHeight]). A shorter drawer, such as a phone on its side at the
/// largest text, scrolls them with the list as one page instead of
/// overflowing, as the model picker's title and field do (XC-41.18,
/// CHAT-32.3).
class HistoryDrawerPage extends StatelessWidget {
  /// The list's [itemCount] rows, built by [itemBuilder].
  const HistoryDrawerPage({
    super.key,
    required this.title,
    required this.action,
    required this.search,
    required int this.itemCount,
    required IndexedWidgetBuilder this.itemBuilder,
  }) : message = null;

  /// [message] in place of the rows: loading, an error, no items or no
  /// matches.
  const HistoryDrawerPage.message({
    super.key,
    required this.title,
    required this.action,
    required this.search,
    required Widget this.message,
  }) : itemCount = null,
       itemBuilder = null;

  /// The drawer's title ("Conversations", "Drawings", "Calls").
  final String title;

  /// The button that starts a new conversation, drawing or call.
  final Widget action;

  /// The search field, which the page pads.
  final Widget search;

  /// Centred in what is left, or at its own height where that is less.
  final Widget? message;

  final int? itemCount;
  final IndexedWidgetBuilder? itemBuilder;

  /// Chinese row titles keep their size and show every character; English
  /// titles still stop at two lines. The detail line keeps its own rules.
  static Widget rowTitle(BuildContext context, String title) {
    final chinese = _hanTitle.hasMatch(title);
    return WholeWordsText(
      title,
      maxLines: chinese ? null : 2,
      overflow: chinese ? TextOverflow.clip : TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodyLarge,
    );
  }

  /// A row with its title on one line and its detail line under it, beside
  /// 48 px buttons and padded 8 px above and below: the least room the list
  /// keeps below the header and the field before the three scroll as one.
  static double rowHeight(BuildContext context) {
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

    final text =
        line(Theme.of(context).textTheme.bodyLarge) +
        2 +
        line(AppTypography.micro(context));
    return max(kMinInteractiveDimension, text) + 2 * AppSpacing.sm;
  }

  Widget _header() => LayoutBuilder(
    builder: (context, constraints) {
      // Merged as the Text merges it, so the measure uses its font.
      final style = DefaultTextStyle.of(
        context,
      ).style.merge(AppTypography.sectionTitle(context));
      final text = WholeWordsText(title, style: style);
      final painter = TextPainter(
        text: TextSpan(text: title, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      final longestWord = painter.minIntrinsicWidth;
      painter.dispose();
      if (longestWord <= constraints.maxWidth - kMinInteractiveDimension) {
        return Row(
          children: [
            Expanded(child: text),
            action,
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          text,
          Align(alignment: AlignmentDirectional.centerEnd, child: action),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => CustomScrollView(
    slivers: [
      SliverToBoxAdapter(
        child: Padding(
          // The field 8 px under the title row and the first row 16 under
          // the field, as under every top bar (the layer rule, DESIGN.md
          // §4).
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: _header(),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: search,
        ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
      SliverLayoutBuilder(
        builder: (context, constraints) {
          final message = this.message;
          if (message != null) {
            // 32 px from each side, its lines centred, as Call's message
            // was: in a 256 px drawer at the largest text a message
            // otherwise ran from edge to edge (owner, 2026-11-11, XC-50.15).
            return SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Center(
                  child: DefaultTextStyle.merge(
                    textAlign: TextAlign.center,
                    child: message,
                  ),
                ),
              ),
            );
          }
          final left =
              constraints.viewportMainAxisExtent -
              constraints.precedingScrollExtent;
          Widget gap(BuildContext context, int index) =>
              const SizedBox(height: AppSpacing.xs);
          const padding = EdgeInsets.symmetric(horizontal: AppSpacing.md);
          // With a row's room the list scrolls on its own below the header
          // and the field; in less, as part of the page.
          if (left >= rowHeight(context)) {
            return SliverToBoxAdapter(
              child: SizedBox(
                height: left,
                child: ListView.separated(
                  padding: padding,
                  itemCount: itemCount!,
                  separatorBuilder: gap,
                  itemBuilder: itemBuilder!,
                ),
              ),
            );
          }
          return SliverPadding(
            padding: padding,
            sliver: SliverList.separated(
              itemCount: itemCount!,
              separatorBuilder: gap,
              itemBuilder: itemBuilder!,
            ),
          );
        },
      ),
    ],
  );
}

/// A History row's detail line (Chat's time, Draw's "image count · time",
/// Call's "language · time"), which never breaks inside a word (DESIGN.md
/// §7). A Chinese line wider than the row puts each part on a line of its
/// own, the dot staying with the part before it, and each part ("自动检测 ·",
/// "1 张图片 ·", "2小时前", "刚刚", a date) stays on one line, drawn smaller
/// when wider than the row (REG-234.2), but never below [smallestScale] of
/// its size: a part that would need less wraps at that size, Chinese between
/// characters and a date or "Auto-detect" at its dashes (owner, 2026-11-11,
/// UNC-187). An English line wraps between its words at full size, and a
/// word wider than the row is drawn smaller ([WholeWordsText]; owner,
/// 2026-11-10, XC-45.12); a date that would be drawn below [smallestScale]
/// takes a line of its own.
class HistoryDetailLine extends StatelessWidget {
  const HistoryDetailLine(
    this.parts, {
    super.key,
    this.partLines = false,
    this.onWash = false,
  });

  final List<String> parts;

  /// Whether an English line too puts each part on a line of its own, as
  /// Call's and Draw's do (REG-247.34): a part without a space
  /// ("Auto-detect ·", which a running line would break at its hyphen, or a
  /// date) then stays on one line, drawn smaller when wider than the row, and
  /// one of words ("just now", "12 images ·") wraps between them at full
  /// size.
  final bool partLines;

  /// Whether the line sits on the open row's accent wash: it is drawn in the
  /// darker option grey there, which keeps small text 4.5:1 on the wash
  /// (owner, 2026-11-15, UNC-319 A).
  final bool onWash;

  /// The smallest share of its size a part with a place to wrap (Chinese,
  /// a dash) is drawn at to stay on one line (UNC-187).
  static const smallestScale = 0.6;

  @override
  Widget build(BuildContext context) {
    final style = AppTypography.micro(
      context,
    ).copyWith(color: onWash ? context.appOptionText : null);
    final textScaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final line = parts.join(' · ');
        // Merged as the Text merges it, in the OS Bold Text weight when that
        // is on, so the measure uses its font (CALL-36.1).
        var resolved = DefaultTextStyle.of(context).style.merge(style);
        if (MediaQuery.boldTextOf(context)) {
          resolved = resolved.merge(
            const TextStyle(fontWeight: FontWeight.bold),
          );
        }
        double widthOf(String text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: resolved),
            textDirection: Directionality.of(context),
            textScaler: textScaler,
            locale: Localizations.maybeLocaleOf(context),
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        // A part with a place to wrap (Chinese, a dash) that [smallestScale]
        // of its size doesn't fit on one line: it wraps at that size, and a
        // zero-width space after each dash lets a date wrap there, which the
        // line breaker doesn't between digits. An English word has no such
        // place and keeps the word rule.
        bool wrapsAtFloor(String text, double width) =>
            (_hanTitle.hasMatch(text) || text.contains('-')) &&
            width * smallestScale > constraints.maxWidth;

        if (widthOf(line) <= constraints.maxWidth) {
          return Text(line, style: style);
        }
        if (!partLines &&
            !_hanTitle.hasMatch(line) &&
            !wrapsAtFloor(
              line,
              WholeWordsText.longestWord(context, line, style: style),
            )) {
          return WholeWordsText(line, style: style);
        }
        Widget part(String text, {required bool last}) {
          // A no-break space: the dot stays at the end of its part's line,
          // never opening one (REG-247.34).
          final shown = last ? text : '$text\u00A0·';
          if (text.contains(' ') && !_hanTitle.hasMatch(text)) {
            return WholeWordsText(shown, style: style);
          }
          if (wrapsAtFloor(shown, widthOf(shown))) {
            return Text(
              shown.replaceAll('-', '-\u200B'),
              semanticsLabel: shown,
              textScaler: TextScaler.noScaling,
              style: style.copyWith(
                fontSize: textScaler.scale(resolved.fontSize!) * smallestScale,
              ),
            );
          }
          return FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(shown, maxLines: 1, softWrap: false, style: style),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (index, text) in parts.indexed)
              part(text, last: index == parts.length - 1),
          ],
        );
      },
    );
  }
}
