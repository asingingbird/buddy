class BackupSelection {
  const BackupSelection({
    this.providers = true,
    this.settings = true,
    this.secrets = false,
    this.chatIds = const {},
    this.drawIds = const {},
    this.callIds = const {},
    this.textOnly = const {},
  });
  final bool providers;
  final bool settings;
  final bool secrets;
  final Set<String>? chatIds;
  final Set<String>? drawIds;
  final Set<String>? callIds;
  final Set<String> textOnly;
}
