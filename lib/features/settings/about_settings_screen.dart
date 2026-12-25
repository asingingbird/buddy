import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import '../../core/app_build_info.dart';
import '../../core/bundled_licenses.dart';
import '../../core/log.dart';
import '../../core/support_config.dart';
import '../../core/support_launcher.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/page_end_padding.dart';
import '../../ui/reveal_in_file_manager.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/top_bar.dart';
import 'widgets/delete_all_data_section.dart';
import 'widgets/settings_section.dart';
import 'widgets/update_check_row.dart';

/// About sub-panel, its sections in this order: Application (Buddy, its
/// version, Check for updates, open-source licenses), Help (the user guide),
/// Privacy & support, and Your data (Delete all data) last. What the app is
/// comes first, as an options panel's identity does (DESIGN.md, Tool options
/// panels), and the one destructive action last, at the foot. No diagnostics
/// are collected or exported; Contact support opens a plain support request.
/// A debug build also lists its log file, which only debug builds write, and
/// shows it when tapped ([_showLog]).
///
/// Check for updates, the guide and the privacy & support rows come from
/// [SupportConfig.current], so a build without a channel, a guide or either
/// endpoint compiled in shows none of those rows — see that class for why
/// hiding beats a link to nowhere. Check for updates asks only when tapped
/// ([UpdateCheckRow]).
class AboutSettingsScreen extends ConsumerStatefulWidget {
  const AboutSettingsScreen({super.key});

  @override
  ConsumerState<AboutSettingsScreen> createState() =>
      _AboutSettingsScreenState();
}

class _AboutSettingsScreenState extends ConsumerState<AboutSettingsScreen> {
  /// Opens [uri] in the platform's browser or mail client, and says so when
  /// nothing handled it — silence would read as "the link is broken".
  Future<void> _open(Uri uri, AppLocalizations l10n) async {
    if (await launchSupportUri(uri)) return;
    if (!mounted) return;
    Report.errorFrom(ref, 'support', l10n.supportLaunchFailed);
  }

  /// Shows the debug log at [path]: selected in the file manager on a
  /// desktop. A phone's Files app can't reach Buddy's own files, so there the
  /// log goes to the share sheet (Save to Files, a chat to oneself), as a
  /// backup does. A failure says so.
  Future<void> _showLog(String path, AppLocalizations l10n) async {
    if (canRevealInFileManager) {
      final result = await revealInFileManager(path);
      if (!mounted) return;
      switch (result) {
        case RevealResult.shown:
          break;
        case RevealResult.missing:
          Report.errorFrom(ref, 'log', l10n.aboutDebugLogMissing);
        case RevealResult.failed:
          Report.errorFrom(ref, 'log', l10n.aboutDebugLogShowFailed);
      }
      return;
    }
    if (!File(path).existsSync()) {
      Report.errorFrom(ref, 'log', l10n.aboutDebugLogMissing);
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(path, mimeType: 'text/plain')],
          subject: p.basename(path),
        ),
      );
    } on Object catch (e, s) {
      if (!mounted) return;
      Report.errorFrom(
        ref,
        'log',
        l10n.aboutDebugLogShareFailed,
        error: e,
        stack: s,
      );
    }
  }

  /// The debug log's row: tappable, with its action's icon and name, while
  /// there is a log file to show.
  Widget _debugLogRow(String? path, AppLocalizations l10n) {
    final reveal = canRevealInFileManager;
    final row = FilledMinRow(
      onTap: path == null ? null : () => _showLog(path, l10n),
      tile: ListTile(
        leading: const Icon(AppIcons.debugLog),
        title: Text(l10n.aboutDebugLog),
        subtitle: Text(path ?? l10n.aboutDebugLogOff),
        trailing: path == null
            ? null
            : Icon(reveal ? AppIcons.revealInFileManager : AppIcons.share),
      ),
    );
    if (path == null) return row;
    return Tooltip(
      message: reveal ? l10n.aboutDebugLogShow : l10n.aboutDebugLogShare,
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final logPath = AppLog.filePath;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final support = SupportConfig.current;
    final policy = support.privacyPolicy;
    final email = support.email;
    final help = support.helpCenter;
    final channel = support.channel;

    Widget divider() => Divider(
      height: 1,
      thickness: 1,
      color: cs.outlineVariant.withValues(alpha: 0.6),
    );

    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(l10n.aboutTitle),
      ),
      // Clear of a side system bar or cutout, as the top bar (XC-51), and
      // its end 16 px above the navigation bar (AGT-40.2).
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
            SettingsInfoBanner(text: l10n.aboutBanner),
            const SizedBox(height: AppSpacing.lg),
            SettingsSectionLabel(label: l10n.aboutApplication),
            const SizedBox(height: AppSpacing.sm),
            SettingsCard(
              child: StackedRows(
                child: Column(
                  children: [
                    // Each row 72 px or more, its highlight filling it
                    // (owner, 2026-11-27, SET-51.17 A).
                    FilledMinRow(
                      onTap: null,
                      tile: ListTile(
                        leading: const Icon(AppIcons.settingsAbout),
                        title: Text(l10n.appTitle),
                        subtitle: Text(l10n.aboutProductDesc),
                      ),
                    ),
                    divider(),
                    FilledMinRow(
                      onTap: null,
                      tile: ListTile(
                        leading: const Icon(AppIcons.version),
                        title: Text(l10n.aboutVersion),
                        subtitle: Text(appVersionLabel),
                      ),
                    ),
                    divider(),
                    // Under the version it compares with; only a build
                    // that names where it is distributed has somewhere
                    // to update from (a Microsoft Store build, its
                    // product id too).
                    if (channel != null &&
                        UpdateCheckRow.shownFor(
                          channel,
                          msStore: support.msStoreProductId,
                        )) ...[
                      UpdateCheckRow(
                        channel: channel,
                        msStore: support.msStoreProductId,
                      ),
                      divider(),
                    ],
                    FilledMinRow(
                      onTap: () => _showLicences(context, l10n),
                      tile: ListTile(
                        leading: const Icon(AppIcons.license),
                        title: Text(l10n.aboutLicenses),
                        subtitle: Text(l10n.aboutLicensesDesc),
                        trailing: const Icon(AppIcons.chevron),
                      ),
                    ),
                    // Logs are written in debug builds only, so only they
                    // list the log (owner, 2026-11-23).
                    if (AppLog.active) ...[
                      divider(),
                      _debugLogRow(logPath, l10n),
                    ],
                  ],
                ),
              ),
            ),
            // The guide, Settings' one Help & user guide row (owner,
            // 2026-11-30): hidden with no guide address compiled in.
            if (help != null) ...[
              const SizedBox(height: AppSpacing.lg),
              SettingsSectionLabel(label: l10n.aboutHelpSection),
              const SizedBox(height: AppSpacing.sm),
              SettingsCard(
                child: StackedRows(
                  child: FilledMinRow(
                    onTap: () => _open(help.value, l10n),
                    tile: ListTile(
                      leading: const Icon(AppIcons.help),
                      title: Text(l10n.settingsHelp),
                      subtitle: Text(l10n.settingsHelpSubtitle),
                      trailing: const Icon(AppIcons.externalLink),
                    ),
                  ),
                ),
              ),
            ],
            // The whole privacy & support section disappears when neither
            // address was compiled in — a header over an empty card
            // is worse than no header.
            if (policy != null || email != null) ...[
              const SizedBox(height: AppSpacing.lg),
              SettingsSectionLabel(label: l10n.aboutSupportSection),
              const SizedBox(height: AppSpacing.sm),
              SettingsCard(
                child: StackedRows(
                  child: Column(
                    children: [
                      if (policy != null)
                        FilledMinRow(
                          onTap: () => _open(policy.value, l10n),
                          tile: ListTile(
                            leading: const Icon(AppIcons.privacyPolicy),
                            title: Text(l10n.aboutPrivacyPolicy),
                            subtitle: Text(l10n.aboutPrivacyPolicyDesc),
                            trailing: const Icon(AppIcons.externalLink),
                          ),
                        ),
                      if (policy != null && email != null) divider(),
                      if (email != null)
                        FilledMinRow(
                          onTap: () =>
                              _open(buildSupportMailto(email: email), l10n),
                          tile: ListTile(
                            leading: const Icon(AppIcons.contactSupport),
                            title: Text(l10n.aboutContactSupport),
                            subtitle: Text(l10n.aboutContactSupportDesc),
                            trailing: const Icon(AppIcons.externalLink),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            const DeleteAllDataSection(),
            const SizedBox(height: AppSpacing.xl),
          ],
        ),
      ),
    );
  }
}

void _showLicences(BuildContext context, AppLocalizations l10n) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (context) => const OpenSourceLicensesPage(),
    ),
  );
}

/// Flutter's licence pages, under Buddy's top-bar metrics: the back arrow in
/// the same place and size as on every Settings page ([TopBarBackButton]'s
/// 22 px icon in a 48 px target at the outer inset); the pages themselves
/// stay Flutter's (owner, 2026-11-11, SET-33.18).
///
/// A licence's row highlights as list rows do, in the 16 px rounded
/// rectangle, hovered, pressed and selected alike: Flutter tints the
/// selected row of the wide layout's list with a square of the theme's
/// highlight colour, so that colour is moved to the row's own selected fill,
/// which takes the row's shape (owner, 2026-11-22), inset from the list's
/// sides ([_InsetRowShape]). A licence published in
/// Chinese too shows in Chinese while Buddy is ([bundledLicensesInChinese]).
class OpenSourceLicensesPage extends StatefulWidget {
  const OpenSourceLicensesPage({super.key});

  @override
  State<OpenSourceLicensesPage> createState() => _OpenSourceLicensesPageState();
}

/// A licence row's highlight: the list rows' rounded rectangle, [inset] in
/// from both sides of the row. The rows span the list, and in the wide
/// layout Flutter's licence-text card overlaps the list's end by a few
/// pixels, so a full-width highlight met the window's edge on one side and
/// hid its corners under the card on the other (owner, 2026-11-23).
class _InsetRowShape extends ShapeBorder {
  const _InsetRowShape();

  static const inset = AppSpacing.sm;

  RRect _rrect(Rect rect) => RRect.fromRectAndRadius(
    Rect.fromLTRB(rect.left + inset, rect.top, rect.right - inset, rect.bottom),
    const Radius.circular(AppRadius.md),
  );

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_rrect(rect));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_rrect(rect));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => this;
}

class _OpenSourceLicensesPageState extends State<OpenSourceLicensesPage> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Before the licence list below reads the licences.
    bundledLicensesInChinese =
        Localizations.localeOf(context).languageCode == 'zh';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final style = theme.iconButtonTheme.style ?? const ButtonStyle();
    return Theme(
      data: theme.copyWith(
        appBarTheme: theme.appBarTheme.copyWith(
          leadingWidth: topBarLeadingWidth(1),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: style.copyWith(
            iconSize: const WidgetStatePropertyAll(kTopBarIconSize),
            padding: const WidgetStatePropertyAll(
              EdgeInsetsDirectional.only(start: kTopBarOuterInset),
            ),
          ),
        ),
        highlightColor: Colors.transparent,
        listTileTheme: theme.listTileTheme.copyWith(
          selectedTileColor: theme.highlightColor,
          shape: const _InsetRowShape(),
          // The text 16 px inside the highlight, as in other lists.
          contentPadding: const EdgeInsets.symmetric(
            horizontal: _InsetRowShape.inset + AppSpacing.md,
          ),
        ),
      ),
      child: LicensePage(
        applicationName: l10n.appTitle,
        applicationVersion: appVersionLabel,
        applicationLegalese: l10n.aboutLegalese,
      ),
    );
  }
}
