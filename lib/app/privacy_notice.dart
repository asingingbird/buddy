import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/support_config.dart';
import '../core/support_launcher.dart';
import '../data/repos/repos_provider.dart';
import '../l10n/app_localizations.dart';
import '../services/notification/report.dart';
import '../ui/tokens.dart';

/// Settings key recording that the first-run privacy notice was acknowledged.
const kPrivacyNoticeSeenKey = 'app.privacyNoticeSeen';

/// Shows the first-run privacy notice once, the first time the app opens.
///
/// It tells the user, before they type anything, where their requests go:
/// to the providers they choose, directly, and that asingingbird runs no server that
/// receives what they use in Buddy. Acknowledging it is stored locally, and
/// "Delete all data" clears it, so it shows again.
Future<void> showPrivacyNoticeIfNeeded(
  BuildContext context,
  WidgetRef ref,
) async {
  final settings = ref.read(settingsRepoProvider);
  if (await settings.getBool(kPrivacyNoticeSeenKey) ?? false) return;
  if (!context.mounted) return;
  // Read only through Continue: Android's Back closes any dialog, and the
  // notice then shows again at the next launch (APP-24 line 2).
  final read = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PrivacyNoticeDialog(),
  );
  if (read == true) await settings.setBool(kPrivacyNoticeSeenKey, true);
}

/// The first-run privacy notice.
class PrivacyNoticeDialog extends StatelessWidget {
  const PrivacyNoticeDialog({super.key});

  /// Opens the privacy policy, and says so when no app opened it, as About's
  /// row does (APP-32.6 A): silence would read as a broken link. The notice
  /// stays open.
  static Future<void> _openPolicy(
    BuildContext context,
    Uri uri,
    AppLocalizations l10n,
  ) async {
    if (await launchSupportUri(uri)) return;
    if (!context.mounted) return;
    Report.errorContext(context, 'support', l10n.supportLaunchFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final policy = SupportConfig.current.privacyPolicy;
    return AlertDialog(
      title: Text(l10n.privacyNoticeTitle),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.privacyNoticeLocal),
            const SizedBox(height: AppSpacing.sm),
            Text(l10n.privacyNoticeProviders),
            const SizedBox(height: AppSpacing.sm),
            Text(l10n.privacyNoticeNoCollection),
            const SizedBox(height: AppSpacing.sm),
            Text(l10n.privacyNoticeAiOutput),
          ],
        ),
      ),
      actions: [
        if (policy != null)
          TextButton(
            onPressed: () => _openPolicy(context, policy.value, l10n),
            child: Text(l10n.aboutPrivacyPolicy),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.privacyNoticeContinue),
        ),
      ],
    );
  }
}
