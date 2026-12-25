import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/apk_abi.dart';
import '../../../core/dist_channel.dart';
import '../../../core/support_config.dart' show MsStoreProductId;
import '../../../core/support_launcher.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/notification/report.dart';
import '../../../services/update/device_abis.dart';
import '../../../services/update/update_action.dart';
import '../../../services/update/update_checker.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/copy_button.dart';
import '../../../ui/widgets/first_line_icon.dart';
import '../../../ui/widgets/min_row_height.dart';
import '../../../ui/widgets/stop_controls.dart';
import '../update_check_controller.dart';

/// About's Check for updates row, for a build distributed on [channel].
///
/// It asks only the source Buddy was installed from ([DistChannel.source];
/// owner, 2026-11-26). A build updated by its store (Google Play, the
/// Microsoft Store, Flathub) asks nothing: the row says the store keeps
/// Buddy up to date and opens the store's page ([storePage]). Every other
/// build asks when the row is tapped ([UpdateCheckController]): the row says
/// whom it asks before, Checking… while it asks, with the Stop spinning in
/// the row's end slot, which stops asking (owner, 2026-11-27, CH-26), then
/// the result, also
/// said to a screen reader: up to date, or the newer version and how to get
/// it on [channel] ([updateActionFor]): its download or App Store page, its
/// release notes, and on Linux the command to copy. Buddy downloads and
/// installs nothing itself.
class UpdateCheckRow extends ConsumerWidget {
  const UpdateCheckRow({super.key, required this.channel, this.msStore});

  final DistChannel channel;

  /// A Microsoft Store build's product id, for its Store page.
  final MsStoreProductId? msStore;

  /// Whether a build on [channel] has the row: every channel Buddy asks,
  /// and a store build with a page to open.
  static bool shownFor(DistChannel channel, {MsStoreProductId? msStore}) =>
      channel.source.asks || storePage(channel, msStore: msStore) != null;

  /// Where a row's text starts: the tile's 16 px padding, its 24 px icon and
  /// the 16 px gap after it. The action under the result starts there too.
  static const textStart = AppSpacing.md + 24 + AppSpacing.md;

  /// The size of the row's end slot, kept while nothing is in it so the text
  /// doesn't rewrap when the Stop comes and goes.
  static const _endSlot = 24.0;

  /// The Stop's 48 px target, centred on the end slot: it lies over the
  /// slot rather than in it, so the slot, and the row's text, keep their
  /// width.
  static const _stopTarget = 48.0;

  /// The height of the row's tile, [width] wide, with [title] over
  /// [subtitle] once the two take more than ListTile's two-line row: its
  /// padding above and below and the two laid out at the text's width
  /// (between [textStart] and the end slot), in the tile's styles, as
  /// ListTile lays a wrapped grey line out. Shorter, it is under 72.
  static double _heightWith(
    BuildContext context,
    double width,
    String title,
    String subtitle,
  ) {
    final tiles = ListTileTheme.of(context);
    final text = Theme.of(context).textTheme;
    final textWidth =
        width - textStart - (_endSlot + AppSpacing.md + AppSpacing.md);
    double height(String words, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: words, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
        textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
      )..layout(maxWidth: math.max(textWidth, 0));
      final height = painter.height;
      painter.dispose();
      return height;
    }

    return 2 * (tiles.minVerticalPadding ?? AppSpacing.sm) +
        height(title, tiles.titleTextStyle ?? text.bodyLarge) +
        height(subtitle, tiles.subtitleTextStyle ?? text.bodyMedium);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    if (!channel.source.asks) {
      return _StoreRow(
        pages: storePage(channel, msStore: msStore) ?? const [],
        text: switch (channel.source) {
          UpdateSource.microsoftStore => l10n.aboutUpdateMicrosoftStoreKeeps,
          UpdateSource.flathub => l10n.aboutUpdateFlathubKeeps,
          _ => l10n.aboutUpdateGooglePlayKeeps,
        },
      );
    }
    final state = ref.watch(updateCheckProvider);
    final checking = state.checking;
    final result = checking ? null : state.result;
    // A screen reader hears the result when a check ends: the subtitle
    // changing under the row says nothing by itself, where OCR's result and
    // Network's Test result are heard (TR-44.7 A). A failure is heard
    // through its error notice.
    ref.listen(updateCheckProvider, (previous, next) {
      if (previous?.checking != true || next.checking) return;
      final words = switch (next.result) {
        null => null,
        UpToDate() => l10n.aboutUpdateUpToDate,
        UpdateAvailable(:final version) => l10n.aboutUpdateAvailable(
          '$version',
        ),
      };
      if (words != null) _announce(context, words);
    });

    // The first grey line: whom the row asks.
    final asks = channel.source == UpdateSource.appleLookup
        ? l10n.aboutCheckForUpdatesApple
        : l10n.aboutCheckForUpdatesWebsite;
    final Widget subtitle = checking
        ? Text(l10n.statusChecking)
        : switch (result) {
            null => Text(asks),
            UpToDate() => _StatusLine(
              icon: AppIcons.statusSuccess,
              color: AppColors.systemGreen,
              text: l10n.aboutUpdateUpToDate,
            ),
            UpdateAvailable(:final version) => _StatusLine(
              icon: AppIcons.updateAvailable,
              color: context.appAccent,
              text: l10n.aboutUpdateAvailable('$version'),
            ),
          };

    // 72 px or more through every state, its highlight filling the row, so
    // nothing under it moves when it is tapped (owner, 2026-11-27, SET-51.17
    // A): as tall as its first grey line needs (three lines on a 320 px
    // phone in English), whatever line it shows, a shorter one centred in
    // it (owner, 2026-11-28, SET-54.3 A). While it asks, the Stop below
    // stands in the end slot (CH-26).
    final tile = LayoutBuilder(
      builder: (context, constraints) => FilledMinRow(
        minHeight: math.max(
          72,
          _heightWith(
            context,
            constraints.maxWidth,
            l10n.aboutCheckForUpdates,
            asks,
          ),
        ),
        onTap: checking
            ? null
            : () => ref.read(updateCheckProvider.notifier).check(channel, l10n),
        tile: ListTile(
          leading: const Icon(AppIcons.checkForUpdates),
          title: Text(l10n.aboutCheckForUpdates),
          subtitle: subtitle,
          trailing: const SizedBox.square(dimension: _endSlot),
        ),
      ),
    );
    // While it asks, the spinner is the Stop that stops asking, as other
    // pending work's is (DESIGN.md, Long-running work): its ring the
    // slot's 24 px, in the icon buttons' 32 px highlight. Focus moves from
    // the row to the Stop and back ([StopFocusHandoff]).
    final row = StopFocusHandoff(
      child: Stack(
        children: [
          tile,
          if (checking)
            PositionedDirectional(
              top: 0,
              bottom: 0,
              end: AppSpacing.md + _endSlot / 2 - _stopTarget / 2,
              child: CircleStopButton.forIcon(
                iconSize: _endSlot,
                onStop: ref.read(updateCheckProvider.notifier).stop,
              ),
            ),
        ],
      ),
    );
    if (result is! UpdateAvailable) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: textStart,
            end: AppSpacing.md,
            bottom: AppSpacing.md,
          ),
          child: _UpdateActionView(
            action: updateActionFor(channel, result),
            version: '${result.version}',
          ),
        ),
      ],
    );
  }
}

/// Says [words] to a screen reader, in the language shown.
void _announce(BuildContext context, String words) {
  SemanticsService.sendAnnouncement(
    View.of(context),
    words,
    Directionality.of(context),
  ).catchError((Object exception, StackTrace stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: exception,
        stack: stack,
        library: 'buddy',
        context: ErrorDescription('while announcing an update check'),
      ),
    );
  });
}

/// Opens [pages] in turn, the first that opens (a store's app, else its web
/// page), and says so when none did, as About's other links do.
Future<void> _openFirst(
  List<Uri> pages,
  WidgetRef ref,
  AppLocalizations l10n,
) async {
  for (final uri in pages) {
    if (await launchSupportUri(uri)) return;
  }
  Report.errorFrom(ref, 'support', l10n.supportLaunchFailed);
}

/// A store build's row: the store keeps Buddy up to date, and the row opens
/// its page, as About's other links do. Nothing is asked. 72 px or more
/// where its grey line wraps, its highlight filling the row, as About's
/// other rows (owner, 2026-11-28, SET-54.17 A).
class _StoreRow extends ConsumerWidget {
  const _StoreRow({required this.pages, required this.text});

  final List<Uri> pages;
  final String text;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return FilledMinRow(
      onTap: () => _openFirst(pages, ref, l10n),
      tile: ListTile(
        leading: const Icon(AppIcons.checkForUpdates),
        title: Text(l10n.aboutCheckForUpdates),
        subtitle: Text(text),
        trailing: const Icon(AppIcons.externalLink),
      ),
    );
  }
}

/// A result: its status icon, in the status colour, on the first line of
/// its neutral text (DESIGN.md §2: the icon carries the colour).
class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FirstLineIcon(icon, style: null, size: 16, color: color),
      const SizedBox(width: AppSpacing.xs),
      Flexible(child: Text(text)),
    ],
  );
}

/// An `.apk` build's Download version: asks which of the release's APKs
/// to download ([ApkChoiceDialog]), marking the one best for this device
/// from the ABIs Android lists for it ([deviceAbis]), and opens the one
/// chosen; Cancel opens nothing (owner, 2026-11-27, CH-10 note: "show a
/// dialog before downloading, let uer choose"). When Android's list is
/// known and none of the APKs runs on the device, it asks nothing and opens
/// [action]'s page, the release page, where the user picks a file, as for a
/// release that lists no APK (owner, 2026-11-28, REG-315.7 A, as CH-11 A
/// recorded: "Kept: with no APK for the phone's processor, the release page
/// opens."). Where one runs, it asks, even if Android won't install that one
/// over the running build: the dialog then says why each row is greyed.
Future<void> _chooseApk(
  BuildContext context,
  WidgetRef ref,
  UpdateAction action,
  String version,
) async {
  final l10n = AppLocalizations.of(context);
  final apks = action.apks;
  final running = ref.read(updateCheckerProvider).apkAbi;
  final supported = await deviceAbis();
  if (!context.mounted) return;
  if (supported != null && !apks.keys.any((a) => apkRunsOn(a, supported))) {
    await _openFirst(action.open, ref, l10n);
    return;
  }
  final abi = await showDialog<String>(
    context: context,
    builder: (_) => ApkChoiceDialog(
      version: version,
      abis: apks.keys.toList(),
      supported: supported,
      running: running,
    ),
  );
  final uri = apks[abi];
  if (uri == null || !context.mounted) return;
  await _openFirst([uri], ref, l10n);
}

/// The `.apk` build's question before it downloads a newer version: one
/// row for each of the release's APKs ([abis]), named for a user with its
/// ABI under it, the best for this device marked ([bestApkAbi]: the first
/// of the device's [supported] ABIs the release has that can replace the
/// [running] build, else the running build's), and those the device can't
/// run ([apkRunsOn]) or that Android won't install over the running build
/// ([apkInstallsOver]; owner, 2026-11-28, SET-54.14 A) grayed out, each
/// saying why. A tap pops that ABI; Cancel pops null.
class ApkChoiceDialog extends StatelessWidget {
  const ApkChoiceDialog({
    super.key,
    required this.version,
    required this.abis,
    this.supported,
    this.running,
  });

  final String version;
  final List<String> abis;

  /// The device's ABIs, best first; null when Android's list couldn't be
  /// read.
  final List<String>? supported;

  /// The ABI this build runs as.
  final String? running;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final best = bestApkAbi(abis, supported: supported, running: running);
    String name(String abi) => switch (abi) {
      'arm64-v8a' => l10n.aboutUpdateApkArm64,
      'armeabi-v7a' => l10n.aboutUpdateApkArm32,
      'x86_64' => l10n.aboutUpdateApkX64,
      _ => abi,
    };
    Widget tile(String abi) {
      final runs = apkRunsOn(abi, supported);
      final replaces = apkInstallsOver(abi, running);
      return ListTile(
        contentPadding: EdgeInsets.zero,
        enabled: runs && replaces,
        title: Text(name(abi)),
        subtitle: Text(
          [
            abi,
            if (abi == best) l10n.aboutUpdateApkBest,
            if (!runs)
              l10n.aboutUpdateApkUnsupported
            else if (!replaces)
              l10n.aboutUpdateApkCantReplace,
          ].join(' · '),
        ),
        onTap: () => Navigator.pop(context, abi),
      );
    }

    return AlertDialog(
      title: Text(l10n.aboutUpdateApkTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.aboutUpdateApkHint(version)),
            const SizedBox(height: AppSpacing.sm),
            for (final abi in abis) tile(abi),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
      ],
    );
  }
}

/// How to get the newer version: the button that opens its download or
/// App Store page, its release notes, and the command to copy (Linux).
class _UpdateActionView extends ConsumerWidget {
  const _UpdateActionView({required this.action, required this.version});

  /// An outlined icon button's own padding, scaled with the text as its
  /// default is, with 8 px above and below a label that wraps.
  static EdgeInsetsGeometry _labelPadding(BuildContext context) {
    final size = Theme.of(context).textTheme.labelLarge?.fontSize ?? 14;
    return ButtonStyleButton.scaledPadding(
      const EdgeInsetsDirectional.fromSTEB(16, 8, 24, 8),
      const EdgeInsetsDirectional.fromSTEB(8, 8, 12, 8),
      const EdgeInsetsDirectional.fromSTEB(4, 8, 6, 8),
      MediaQuery.textScalerOf(context).scale(size) / 14,
    );
  }

  final UpdateAction action;
  final String version;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final hintStyle = theme.listTileTheme.subtitleTextStyle;
    final command = action.command;
    final notes = action.notes;
    final label = switch (action.route) {
      UpdateRoute.appStore => l10n.aboutUpdateOpenAppStore,
      UpdateRoute.download ||
      UpdateRoute.flatpakBundle => l10n.aboutUpdateDownload(version),
      UpdateRoute.apt => null,
    };
    final download = label == null || action.open.isEmpty
        ? null
        : OutlinedButton.icon(
            // An .apk build asks which APK first (CH-10), unless none runs
            // here (REG-315.7).
            onPressed: () => action.apks.isEmpty
                ? _openFirst(action.open, ref, l10n)
                : _chooseApk(context, ref, action, version),
            // Wrapped (Download version 1.2.0 on a 320 px phone), each line
            // is centred and the button grows, 8 px above and below, as
            // Test connection's label (owner, 2026-11-27, SET-51.19 A); on
            // one line it keeps its 40 px.
            style: OutlinedButton.styleFrom(padding: _labelPadding(context)),
            icon: const Icon(AppIcons.externalLink, size: 18),
            label: Text(label, textAlign: TextAlign.center),
          );
    final releaseNotes = notes == null
        ? null
        : TextButton(
            onPressed: () => _openFirst([notes], ref, l10n),
            child: Text(l10n.aboutUpdateReleaseNotes),
          );
    // Release notes beside Download version, 8 px after it, where both fit;
    // on a line of its own (always on the .deb, under the command) moved
    // out by its start padding, so its label starts on the row's text, as
    // a text button under the text it belongs to does (DESIGN.md §2,
    // REG-263-5-6 A; owner, 2026-11-28, SET-54.1 A).
    final direction = Directionality.of(context);
    final notesPadding = releaseNotes == null
        ? EdgeInsets.zero
        : (releaseNotes.themeStyleOf(context)?.padding?.resolve(const {}) ??
                  releaseNotes
                      .defaultStyleOf(context)
                      .padding
                      ?.resolve(const {}) ??
                  EdgeInsets.zero)
              .resolve(direction);
    final outdent = direction == TextDirection.rtl
        ? notesPadding.right
        : notesPadding.left;
    final Widget buttons = switch ((download, releaseNotes)) {
      (final download?, final releaseNotes?) => _BesideOrUnder(
        first: download,
        second: releaseNotes,
        outdent: outdent,
      ),
      (null, final releaseNotes?) => Transform.translate(
        offset: Offset(direction == TextDirection.rtl ? outdent : -outdent, 0),
        child: releaseNotes,
      ),
      (final download?, null) => download,
      (null, null) => const SizedBox.shrink(),
    };
    final commandBlock = command == null
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                action.route == UpdateRoute.apt
                    ? l10n.aboutUpdateLinuxHint
                    : l10n.aboutUpdateFlatpakHint,
                style: hintStyle,
              ),
              const SizedBox(height: AppSpacing.xs),
              _CommandBox(command: command),
            ],
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // apt updates in place, so its command comes first; a bundle is
        // downloaded first, then installed with its command.
        if (action.route == UpdateRoute.apt) ...[
          ?commandBlock,
          const SizedBox(height: AppSpacing.sm),
          buttons,
        ] else ...[
          buttons,
          if (commandBlock != null) ...[
            const SizedBox(height: AppSpacing.sm),
            commandBlock,
          ],
        ],
      ],
    );
  }
}

/// A shell command in the code font, selectable, with a Copy button.
///
/// Where the command doesn't fit one line, each command after `&&` starts a
/// line and lines break only between words, so an option such as
/// `--only-upgrade` is never split (a word wider than the whole line still
/// wraps where the line runs out), and the text keeps 8 px above and below
/// it in the box. Copy, and copying a selection, give the command on one
/// line (owner, 2026-12-01, SE-SET-57.14 C).
class _CommandBox extends StatefulWidget {
  const _CommandBox({required this.command});

  final String command;

  @override
  State<_CommandBox> createState() => _CommandBoxState();
}

class _CommandBoxState extends State<_CommandBox> {
  /// The code font Markdown's code uses (bundled), then the platform's.
  static const _codeFont = 'DroidSansMono';

  /// The caret's width, SelectableText's own: the field keeps it and a 1 px
  /// gap free at a line's end, so a line has that much less room.
  static const _cursorWidth = 2.0;
  static const _caretRoom = _cursorWidth + 1;

  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// Copies [selection] of the text shown as the command's own words: a
  /// line break stands in for one space, one character for one, so the same
  /// offsets in the command are the words selected, on one line.
  void _copy(TextSelection selection) {
    if (!selection.isValid || selection.isCollapsed) return;
    unawaited(
      Clipboard.setData(
        ClipboardData(text: selection.textInside(widget.command)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(
      fontFamily: _codeFont,
      fontFamilyFallback: const ['monospace'],
      color: theme.colorScheme.onSurface,
    );
    // As wide as the command, as the button under it is: a wide window
    // doesn't stretch it; a narrow one takes more lines.
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.appSurfaceSecondary,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: context.appHairline),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: AppSpacing.md),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Measured as the field draws it: its style over the
                      // default one, at the reader's text size.
                      final drawn = DefaultTextStyle.of(
                        context,
                      ).style.merge(style);
                      double width(String line) {
                        final painter = TextPainter(
                          text: TextSpan(text: line, style: drawn),
                          textDirection: Directionality.of(context),
                          textScaler: MediaQuery.textScalerOf(context),
                          locale: Localizations.maybeLocaleOf(context),
                        )..layout();
                        final width = painter.maxIntrinsicWidth;
                        painter.dispose();
                        return width;
                      }

                      return Actions(
                        actions: {
                          // Ctrl+C: the selection as the command's words.
                          CopySelectionTextIntent:
                              CallbackAction<CopySelectionTextIntent>(
                                onInvoke: (intent) {
                                  final field = _focus.context
                                      ?.findAncestorStateOfType<
                                        EditableTextState
                                      >();
                                  if (field != null &&
                                      !intent.collapseSelection) {
                                    _copy(field.textEditingValue.selection);
                                  }
                                  return null;
                                },
                              ),
                        },
                        child: SelectableText(
                          _commandLines(
                            widget.command,
                            constraints.maxWidth - _caretRoom,
                            width,
                          ),
                          focusNode: _focus,
                          cursorWidth: _cursorWidth,
                          // The menu's Copy: the same.
                          contextMenuBuilder: (context, field) =>
                              appTextContextMenu(
                                context,
                                field,
                                buttonItems: [
                                  for (final item
                                      in field.contextMenuButtonItems)
                                    item.type == ContextMenuButtonType.copy
                                        ? item.copyWith(
                                            onPressed: () {
                                              _copy(
                                                field
                                                    .textEditingValue
                                                    .selection,
                                              );
                                              field.hideToolbar(false);
                                            },
                                          )
                                        : item,
                                ],
                              ),
                          style: style,
                        ),
                      );
                    },
                  ),
                ),
              ),
              CopyButton(text: widget.command, compact: true),
            ],
          ),
        ),
      ),
    );
  }
}

/// [command] as it is shown [room] wide, a line as wide as [width] measures
/// it: on one line where it fits; otherwise each command after `&&`, `||`,
/// `|` or `;` starts a line, and each line holds as many words as fit, so
/// lines break only between words, and an operator ends the line of the
/// word before it. Each break takes its space's place, so the text keeps
/// the command's length.
String _commandLines(
  String command,
  double room,
  double Function(String line) width,
) {
  if (width(command) <= room) return command;
  const operators = {'&&', '||', '|'};
  // The words, each operator kept with the word before it.
  final words = <String>[];
  for (final word in command.split(' ')) {
    if (words.isNotEmpty && operators.contains(word)) {
      words.last = '${words.last} $word';
    } else {
      words.add(word);
    }
  }
  bool endsCommand(String word) =>
      operators.any(word.endsWith) || word.endsWith(';');
  final lines = <String>[];
  String? line;
  for (final (i, word) in words.indexed) {
    if (line == null) {
      line = word;
    } else if (width('$line $word') <= room) {
      line = '$line $word';
    } else {
      lines.add(line);
      line = word;
    }
    if (endsCommand(word) && i < words.length - 1) {
      lines.add(line);
      line = null;
    }
  }
  if (line != null) lines.add(line);
  return lines.join('\n');
}

/// [first] and [second] side by side, [_gap] apart and centred on each
/// other, where both fit the width, as a [Wrap] lays them out; otherwise
/// [second] on a line of its own, [_runGap] under [first], drawn [outdent]
/// before the line's start: a text button moved out by its start padding,
/// so its label starts where [first] does (owner, 2026-11-28, SET-54.1 A).
class _BesideOrUnder extends MultiChildRenderObjectWidget {
  _BesideOrUnder({
    required Widget first,
    required Widget second,
    required this.outdent,
  }) : super(children: [first, second]);

  final double outdent;

  static const _gap = AppSpacing.sm;
  static const _runGap = AppSpacing.xs;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBesideOrUnder(outdent, Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderBesideOrUnder)
        ..outdent = outdent
        ..textDirection = Directionality.of(context);
}

class _BesideOrUnderData extends ContainerBoxParentData<RenderBox> {}

class _RenderBesideOrUnder extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BesideOrUnderData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BesideOrUnderData> {
  _RenderBesideOrUnder(this._outdent, this._textDirection);

  double _outdent;
  set outdent(double value) {
    if (value == _outdent) return;
    _outdent = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BesideOrUnderData) {
      child.parentData = _BesideOrUnderData();
    }
  }

  /// Lays both children out (or measures them, [dry]) and returns the size
  /// with each child's offset, before right-to-left mirroring.
  (Size, Offset, Offset) _arrange(
    BoxConstraints constraints, {
    required bool dry,
  }) {
    final first = firstChild!;
    final second = childAfter(first)!;
    final loose = BoxConstraints(maxWidth: constraints.maxWidth);
    Size layout(RenderBox child) {
      if (dry) return child.getDryLayout(loose);
      child.layout(loose, parentUsesSize: true);
      return child.size;
    }

    final a = layout(first);
    final b = layout(second);
    const gap = _BesideOrUnder._gap;
    if (a.width + gap + b.width - constraints.maxWidth <=
        precisionErrorTolerance) {
      final height = math.max(a.height, b.height);
      return (
        constraints.constrain(Size(a.width + gap + b.width, height)),
        Offset(0, (height - a.height) / 2),
        Offset(a.width + gap, (height - b.height) / 2),
      );
    }
    return (
      constraints.constrain(
        Size(
          math.max(a.width, b.width - _outdent),
          a.height + _BesideOrUnder._runGap + b.height,
        ),
      ),
      Offset.zero,
      Offset(-_outdent, a.height + _BesideOrUnder._runGap),
    );
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) =>
      _arrange(constraints, dry: true).$1;

  @override
  void performLayout() {
    final (size, firstAt, secondAt) = _arrange(constraints, dry: false);
    this.size = size;
    final first = firstChild!;
    final second = childAfter(first)!;
    final rtl = _textDirection == TextDirection.rtl;
    for (final (child, at) in [(first, firstAt), (second, secondAt)]) {
      (child.parentData! as _BesideOrUnderData).offset = rtl
          ? Offset(size.width - at.dx - child.size.width, at.dy)
          : at;
    }
  }

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    firstChild!.getMinIntrinsicWidth(double.infinity),
    lastChild!.getMinIntrinsicWidth(double.infinity),
  );

  @override
  double computeMaxIntrinsicWidth(double height) =>
      firstChild!.getMaxIntrinsicWidth(double.infinity) +
      _BesideOrUnder._gap +
      lastChild!.getMaxIntrinsicWidth(double.infinity);

  @override
  double computeMinIntrinsicHeight(double width) =>
      _arrange(BoxConstraints(maxWidth: width), dry: true).$1.height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) =>
      defaultComputeDistanceToFirstActualBaseline(baseline);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
