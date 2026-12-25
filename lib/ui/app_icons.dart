import 'package:material_ui/material_ui.dart';

/// Central registry of every button/action icon used across Buddy.
///
/// WHY THIS EXISTS: icons are a language. When two *different* actions share the
/// same glyph, users can't tell them apart (we hit exactly this when the config
/// "Model settings" button and the "General" settings row both used
/// [Icons.tune]). Naming each purpose here makes the mapping reviewable in one
/// place and keeps the UI legible.
///
/// THE ONE RULE — one icon must serve exactly one purpose.
///   * Each constant below is a distinct PURPOSE (not a distinct glyph). Two
///     DIFFERENT purposes may never point at the same [IconData]. If you're
///     tempted to reuse a glyph for a new action, pick a different glyph.
///   * The SAME purpose reused in many places (e.g. [close], [delete]) SHOULD
///     share one constant — that's the point.
///   * Adding a button? Add a named purpose here and reference it, rather than
///     writing `Icons.foo` inline at the call site.
///   * A few glyphs legitimately appear as an outlined/filled PAIR for the same
///     concept (nav rail selected vs. unselected). Those are the same purpose,
///     so they live together as `xSelected`/`x` here — not a rule violation.
///
/// Sizes/colors stay at the call site (they vary by context); only the glyph
/// identity lives here.
abstract final class AppIcons {
  // ---- Bottom nav / rail (outlined = unselected, filled = selected) ---------
  static const IconData navChat = Icons.chat_bubble_outline;
  static const IconData navChatSelected = Icons.chat_bubble;
  static const IconData navDraw = Icons.palette_outlined;
  static const IconData navDrawSelected = Icons.palette;
  static const IconData navCall = Icons.call_outlined;
  static const IconData navCallSelected = Icons.call;
  static const IconData navTranslate = Icons.translate_outlined;
  static const IconData navTranslateSelected = Icons.translate;
  static const IconData navOcr = Icons.document_scanner_outlined;
  static const IconData navOcrSelected = Icons.document_scanner;
  static const IconData navWeather = Icons.wb_sunny_outlined;
  static const IconData navWeatherSelected = Icons.wb_sunny;
  static const IconData navSummarize = Icons.edit_note_outlined;
  static const IconData navSummarizeSelected = Icons.edit_note;
  static const IconData navDictionary = Icons.menu_book_outlined;
  static const IconData navDictionarySelected = Icons.menu_book;
  static const IconData navConvert = Icons.currency_exchange_outlined;
  static const IconData navConvertSelected = Icons.currency_exchange;
  static const IconData navTools = Icons.apps_outlined;
  static const IconData navToolsSelected = Icons.apps;
  static const IconData navSettings = Icons.settings_outlined;
  static const IconData navSettingsSelected = Icons.settings;

  /// Settings › Navigation bar: the − badge that takes a tool off the bar, on
  /// the preview's buttons and in the list of on-bar tools with no room.
  static const IconData navTakeOffBar = Icons.remove;

  // ---- Top bar (chat & draw) ------------------------------------------------
  /// Open the history drawer (past conversations / drawings).
  static const IconData history = Icons.menu;

  /// Open the response/canvas outline.
  static const IconData outline = Icons.format_list_bulleted;

  /// Start a new chat conversation.
  static const IconData newChat = Icons.add_comment_outlined;

  /// Resume a reply from its interruption point, not regenerate it.
  static const IconData continueReply = Icons.playlist_play;

  /// Start a new draw canvas.
  static const IconData newCanvas = Icons.add_photo_alternate_outlined;

  /// Incognito / temporary session — off (shown to turn it on).
  static const IconData incognito = Icons.visibility_off_outlined;

  /// Incognito — on (shown to turn it off).
  static const IconData incognitoActive = Icons.visibility_off;

  /// Qualifier for a shortcut that requires a connected physical keyboard.
  static const IconData connectedKeyboard = Icons.keyboard_outlined;

  /// Open the per-turn generation config popover ("Model settings"). Distinct
  /// in PURPOSE and glyph from [settingsGeneral] (the app-wide General row, a
  /// horizontal `tune`) AND from [navSettings] (the Settings-tab gear): this
  /// tunes the current response/image only.
  static const IconData modelSettings = Icons.candlestick_chart_outlined;

  // ---- Config popover / capability bar --------------------------------------
  /// Keep prior conversation context in the request.
  static const IconData keepContext = Icons.all_inclusive;

  /// Reasoning-effort control.
  static const IconData reasoningEffort = Icons.psychology_outlined;

  /// Show/hide the model's reasoning content.
  static const IconData showReasoning = Icons.lightbulb_outline;

  /// Temperature control.
  static const IconData temperature = Icons.thermostat;

  /// Web-search toggle (also the Web-search settings entry — same purpose).
  static const IconData webSearch = Icons.travel_explore;

  /// MCP servers: the Settings entry, the chat's Tools chip and a custom
  /// server's row (same purpose: tools from servers the user added). Its ink
  /// is 13.5×15 at 18 px, the size of the bar's other icons (`hub_outlined`
  /// filled its whole box and looked bigger; owner, 2026-11-14).
  static const IconData mcpServers = Icons.lan_outlined;

  /// Gallery servers in Settings › MCP servers, by what they offer: Context7's
  /// library docs, GitHub's code.
  static const IconData mcpDocs = Icons.library_books_outlined;
  static const IconData mcpCode = Icons.code;

  /// A tool's approval choice (Always ask / Ask when risky / Always allow).
  static const IconData mcpApproval = Icons.verified_user_outlined;

  // ---- Draw config ----------------------------------------------------------
  static const IconData variations = Icons.view_carousel_outlined;
  // Not the sparkle: that is [aiAction], "AI does this" (UNC-287).
  static const IconData quality = Icons.high_quality_outlined;
  static const IconData aspectRatio = Icons.aspect_ratio;
  static const IconData resolution = Icons.hd_outlined;
  static const IconData imageSize = Icons.photo_size_select_large_outlined;

  // ---- Message actions (under bubbles) --------------------------------------
  static const IconData retry = Icons.refresh;
  static const IconData insert = Icons.input;
  static const IconData copy = Icons.copy_outlined;

  /// Save text to a file (a save dialog on desktop, the share sheet on mobile).
  static const IconData saveFile = Icons.save_alt_outlined;

  /// Share turns of a conversation, and the formats they can be shared in.
  static const IconData share = Icons.ios_share;

  /// Share as a web page: a browser window, not a globe, which reads as web
  /// search's.
  static const IconData shareWebPage = Icons.web_outlined;
  static const IconData sharePdf = Icons.picture_as_pdf_outlined;

  /// Read a message aloud (start TTS).
  static const IconData readAloud = Icons.volume_up_outlined;

  /// Report a reply or image (opens who made it, where to report it, Hide).
  static const IconData report = Icons.outlined_flag;

  /// The line standing in for a reply or image the user hid. Not the
  /// incognito or secret-hide eye.
  static const IconData hiddenContent = Icons.hide_source_outlined;

  // ---- Composer -------------------------------------------------------------
  static const IconData send = Icons.arrow_upward;
  static const IconData stop = Icons.stop;

  /// Push-to-talk dictation — start listening.
  static const IconData mic = Icons.mic_none_outlined;

  /// Hands-free voice conversation (immersive) — distinct from push-to-talk
  /// dictation ([mic]) and read-aloud ([readAloud]).
  static const IconData voiceConversation = Icons.graphic_eq;

  /// A Free talk call in Call's History (owner, 2026-11-24): a speech
  /// bubble, a conversation, beside the tutor calls' speaker with waves.
  static const IconData callFreeTalk = Icons.chat_outlined;

  /// The composer's "+" attachment toggle.
  static const IconData addAttachment = Icons.add;

  /// Choosing a picture and taking a photo, one pair everywhere: the
  /// attachment panels of Chat, the Workshop and Draw, Translate's card bar
  /// and OCR (owner, 2026-11-25, XC-70.8 A: the outlined pair, beside the
  /// outlined microphone and copy icons).
  static const IconData attachPhoto = Icons.image_outlined;
  static const IconData attachCamera = Icons.camera_alt_outlined;
  static const IconData attachFile = Icons.description_outlined;

  /// The Workshop's "Attach a session…": a saved chat or Draw session as
  /// evidence.
  static const IconData attachChat = Icons.question_answer_outlined;

  /// The circled ✕ that takes an attachment's chip out of the message box:
  /// a document chip's own (a `Chip` draws it by default), so the Workshop's
  /// attached session, an `InputChip`, names it (owner, 2026-11-18,
  /// REG-276.14 A).
  static const IconData removeAttachment = Icons.cancel;

  // ---- Image result / lightbox actions --------------------------------------
  static const IconData download = Icons.download;

  /// Add an image as a reference for the next generation (from the lightbox).
  static const IconData addReference = Icons.add_photo_alternate;

  /// Use a generated image as a reference for the next generation (from a result
  /// thumbnail). Distinct from [newCanvas]/[addReference]/[variations].
  static const IconData useAsReference = Icons.layers_outlined;

  /// Annotate / markup an image (result thumbnail + composer reference).
  static const IconData annotate = Icons.edit;

  /// Previous / next image in the lightbox.
  static const IconData navPrev = Icons.arrow_back_ios_new;
  static const IconData navNext = Icons.arrow_forward_ios;

  // ---- Annotation editor tools ----------------------------------------------
  static const IconData annotateHeader = Icons.draw;
  static const IconData toolBrush = Icons.brush;
  static const IconData toolCircle = Icons.circle_outlined;
  static const IconData toolArrow = Icons.arrow_outward;
  static const IconData toolFill = Icons.format_color_fill;
  static const IconData undo = Icons.undo_rounded;

  // ---- Scroll / disclosure --------------------------------------------------
  /// Jump-to-bottom affordance in a following list.
  static const IconData scrollToBottom = Icons.keyboard_double_arrow_down;
  static const IconData expandMore = Icons.expand_more;
  static const IconData expandLess = Icons.expand_less;
  static const IconData dropdown = Icons.arrow_drop_down;

  /// A row's ⋮ menu of further actions (`MoreActionsMenu`): three dots
  /// down, or across on Apple platforms, as each platform draws it.
  static const IconData moreActions = Icons.more_vert;
  static const IconData moreActionsApple = Icons.more_horiz;

  // ---- Generic / shared -----------------------------------------------------
  static const IconData close = Icons.close;
  static const IconData back = Icons.arrow_back;
  static const IconData delete = Icons.delete_outline;

  /// A round check: an item chosen, or not, from a list you pick several of.
  static const IconData roundCheckOn = Icons.check_circle;
  static const IconData roundCheckOff = Icons.radio_button_unchecked;

  /// A square check: a task-list item in rendered Markdown, done or not.
  static const IconData squareCheckOn = Icons.check_box;
  static const IconData squareCheckOff = Icons.check_box_outline_blank;

  /// The chosen option in a list where exactly one can be chosen.
  static const IconData radioOn = Icons.radio_button_checked;

  /// The view over Buddy while its window is too small (MINSIZE-1 A).
  static const IconData windowTooSmall = Icons.open_in_full;

  /// Hangs up a call from outside Call's own screen.
  static const IconData endCall = Icons.call_end;

  /// Translate mode additions
  static const IconData viewOriginal = Icons.visibility_outlined;
  static const IconData viewTranslated = Icons.subtitles_outlined;
  static const IconData translateArrow = Icons.arrow_forward_rounded;

  /// Open a translated image card in the full-screen viewer.
  static const IconData viewFullScreen = Icons.fullscreen;

  /// Open extracted and translated image text, not a conversation outline.
  static const IconData extractedText = Icons.text_snippet_outlined;

  /// Add a generic item (list rows, keys, tags), and a pill list's editor
  /// sheet's own Add (a city to a country, a speaker to a model).
  static const IconData add = Icons.add_circle_outline;

  /// A library page's round New button (Agents, Skills, MCP servers), whose
  /// ways to make one fan out around it (owner, 2026-11-21).
  static const IconData newItem = Icons.add_rounded;

  /// Navigate forward / drill into a row.
  static const IconData chevron = Icons.chevron_right;
  static const IconData search = Icons.search;
  static const IconData dragHandle = Icons.drag_indicator;

  /// Something pinned, shown to unpin it: a saved currency in the currency
  /// pickers, a pinned model in the model pickers, Unpin in a Workshop
  /// session's ⋮ menu, a pinned pill in the pill editor, and the mark in a
  /// pinned pill's corner.
  static const IconData pinned = Icons.push_pin;

  /// Pin: a currency for quick selection in either currency picker, a model
  /// to the top of every model picker's list, a Workshop session to the top
  /// of its history (its ⋮ menu's Pin), a pill to the front of its list in
  /// the pill editor.
  static const IconData pin = Icons.push_pin_outlined;

  /// Restore the active agent's saved settings, not retry a request.
  static const IconData resetAgent = Icons.restart_alt;

  /// Edit a row's value (providers/tags list rows), and a pill list's
  /// pencil, which opens its editor sheet.
  static const IconData edit = Icons.edit_outlined;

  /// Look up a word in the dictionary.
  static const IconData lookup = Icons.find_in_page_outlined;

  /// Request the weather for a place.
  static const IconData getWeather = Icons.cloud_sync_outlined;

  /// Weather's Cloud cover tile: how much of the sky is cloud.
  static const IconData weatherCloudCover = Icons.cloud_outlined;

  /// An external / outbound link (opens a URL).
  static const IconData externalLink = Icons.link;

  /// Shows a hidden key or token in its field, and hides it again.
  static const IconData secretShow = Icons.visibility;
  static const IconData secretHide = Icons.visibility_off_rounded;

  // ---- Status (notifications, key health, search results) -------------------
  static const IconData statusSuccess = Icons.task_alt;
  static const IconData statusCheck = Icons.check;
  static const IconData statusError = Icons.error;
  static const IconData statusErrorOutline = Icons.error_outline;
  static const IconData statusWarning = Icons.warning_amber_outlined;
  static const IconData statusInfo = Icons.info_outline;
  static const IconData statusHelp = Icons.help_outline;

  /// A key that is blocked / auth-invalid.
  static const IconData keyBlocked = Icons.block;

  /// A key that is rate-limited (cooling down).
  static const IconData keyRateLimited = Icons.timer_off_outlined;

  // ---- Providers & models ---------------------------------------------------
  static const IconData apiKey = Icons.key;
  static const IconData apiKeyMissing = Icons.key_off;

  /// A stored picture whose file is gone (Translate, OCR and Draw), and a
  /// reply's web picture that failed to load (CHAT-54.5 A).
  static const IconData pictureMissing = Icons.broken_image_outlined;
  static const IconData connectivityOk = Icons.wifi_tethering;

  /// Browse the provider's model catalog, not search the web.
  static const IconData browseModels = Icons.manage_search;

  /// A model: the engine. Deliberately NOT the robot head, which is an
  /// [agent] — the persona run on a model. Sharing one glyph made the two read
  /// as the same thing in adjacent top-bar controls.
  static const IconData model = Icons.memory_outlined;
  static const IconData tag = Icons.label;
  static const IconData tagOutline = Icons.label_outline;

  /// "Recently added" marker in the model picker.
  static const IconData recentlyAdded = Icons.fiber_new_outlined;

  // ---- Settings list entries ------------------------------------------------
  static const IconData settingsProviders = Icons.dns_outlined;

  /// App-wide General settings. Uses [Icons.tune]; distinct in purpose from
  /// [modelSettings] (the per-turn config popover).
  static const IconData settingsGeneral = Icons.tune;
  static const IconData settingsChat = Icons.forum_outlined;

  /// An agent: a saved persona/instruction run on a model. The robot head is
  /// reserved for agents; models use [model].
  static const IconData agent = Icons.smart_toy_outlined;

  /// The "no agent" choice: the plain model, no persona layered on.
  static const IconData agentNone = Icons.do_not_disturb_on_outlined;

  /// User-authored agents (saved instructions for Chat and Draw).
  static const IconData settingsAgents = Icons.support_agent_outlined;

  /// A skill: reusable know-how added to agents. A graduation cap, not the
  /// puzzle piece, which reads as a plugin (owner, 2026-11-16).
  static const IconData skill = Icons.school_outlined;

  /// Render the skill's Markdown source without editing its instructions.
  static const IconData markdownPreview = Icons.preview_outlined;

  /// Return to the editable Markdown source.
  static const IconData markdownSource = Icons.code_outlined;

  /// The Workshop, where a model builds and edits agents; its nav button
  /// pairs the outline with the filled [workshopSelected] while it's shown.
  /// The handyman, not the sparkle: the sparkle is [aiAction] (UNC-287).
  static const IconData workshop = Icons.handyman_outlined;
  static const IconData workshopSelected = Icons.handyman;

  /// "AI does this": a button that has the model write or pick something
  /// (Scribe's Summarize, Format, Refine / Elaborate / Shorten). The outline
  /// [aiActionOutline] is the same sign on an icon-only button (the cloud
  /// read-aloud model's quick import of popular speakers). UNC-287.
  static const IconData aiAction = Icons.auto_awesome;
  static const IconData aiActionOutline = Icons.auto_awesome_outlined;

  /// Past items: an agent's or skill's revision history, and the Recently
  /// cards of Weather and Lookup (`RecentlyCard`).
  static const IconData pastItems = Icons.history;

  /// A temporary chat with unsaved editor values.
  static const IconData testAgent = Icons.play_circle_outline;

  /// Marks an option value the selected agent set.
  static const IconData fromAgent = Icons.smart_toy;

  static const IconData settingsDraw = Icons.brush_outlined;
  static const IconData settingsBackup = Icons.backup_outlined;

  /// Settings › Network: the proxy every connection goes through.
  static const IconData settingsNetwork = Icons.router_outlined;
  static const IconData settingsAppearance = Icons.text_fields;

  /// Settings › General › Text size's Smaller text and Larger text, at the
  /// end of Reset to default's line: a T with a − and a T with a +, as the
  /// plain − and + already take a tool off the bar and open the composer's
  /// attachments (owner, 2026-11-26).
  static const IconData textSmaller = Icons.text_decrease;
  static const IconData textLarger = Icons.text_increase;
  static const IconData settingsNotifications = Icons.notifications_none;
  static const IconData settingsAbout = Icons.info_outline_rounded;

  /// Voice & Speech settings.
  static const IconData settingsVoice = Icons.record_voice_over_outlined;

  /// "View details" peek for a downloadable model (Model Manager). A distinct
  /// eye glyph — NOT the incognito (`visibility_off`) or info glyphs.
  static const IconData modelDetails = Icons.remove_red_eye_outlined;

  /// Download an on-device model (Model Manager).
  static const IconData modelDownload = Icons.download_for_offline_outlined;

  /// Saved dictionary word — filled = saved, outline = not saved.
  static const IconData starFilled = Icons.star;
  static const IconData starOutline = Icons.star_border;

  /// The saved-words list (Dictionary) — a bookmarks glyph, distinct from the
  /// per-word save star.
  static const IconData savedWords = Icons.bookmarks_outlined;

  /// Saved-words view-mode toggle: list rows vs. swipeable cards.
  static const IconData viewList = Icons.view_list_outlined;
  static const IconData viewCards = Icons.style_outlined;

  /// Workshop layout toggle on a wide screen: the conversation and Changes
  /// side by side (two panes) vs. one pane with tabs, as on a phone.
  static const IconData layoutSplit = Icons.vertical_split_outlined;
  static const IconData layoutUnified = Icons.tab_outlined;

  // ---- Appearance / about / backup rows -------------------------------------
  static const IconData themeMode = Icons.brightness_6_rounded;

  /// App version row in About.
  static const IconData version = Icons.tag;

  /// Check for updates row in About.
  static const IconData checkForUpdates = Icons.update;

  /// Check for updates' result when a newer version is released.
  static const IconData updateAvailable = Icons.new_releases_outlined;

  /// License / legal row in About.
  static const IconData license = Icons.policy_outlined;

  /// Debug log row in About.
  static const IconData debugLog = Icons.bug_report_outlined;

  /// Show a file in the system file manager (About's debug log).
  static const IconData revealInFileManager = Icons.snippet_folder_outlined;

  /// Privacy policy row in About (opens the published policy).
  static const IconData privacyPolicy = Icons.privacy_tip_outlined;

  /// The user guide (opens the documentation site).
  static const IconData help = Icons.auto_stories_outlined;

  /// Contact-support row in About (drafts an email to the support desk).
  static const IconData contactSupport = Icons.mail_outline;

  /// Import config from a file (backup).
  static const IconData importFile = Icons.file_open_outlined;

  /// Files dragged from the OS over a drop region (Chat, OCR, Translate).
  static const IconData fileDrop = Icons.move_to_inbox_outlined;

  /// A running model download's Pause button: keeps the partial file.
  static const IconData downloadPause = Icons.pause_rounded;

  /// A paused model download's Resume button: resumes from the partial file.
  static const IconData downloadResume = Icons.play_arrow_rounded;

  /// Local encrypted backup work, never a cloud upload.
  static const IconData backupEncryption = Icons.lock_outline;

  /// The encrypted archive's identity in backup receipts and file cards.
  static const IconData backupArchive = Icons.archive_outlined;

  /// Choose an encrypted backup file to restore.
  static const IconData backupFolder = Icons.folder_open_outlined;
}

/// Sizing for an icon that labels a block of text, so it grows with the UI
/// font instead of shrinking into a dot when the text is scaled up.
///
/// Sizing ONLY. Where such an icon sits is the layout's business --- a `Row`
/// with the default cross-axis alignment centres it, and that is already
/// correct. It is tempting to nudge the glyph downward as well, since a
/// Material icon paints only the upper 75% of its em box and its ink sits
/// 12.5% above the box centre when measured on its own. Measured on a real
/// screen at themeSize 17.1, a nudged icon sat 3px BELOW the banner's centre
/// while an un-nudged one landed within 0.2px of it: Flutter has accounted for
/// the glyph's bearings by the time the box is laid out, so correcting again
/// double-counts.
abstract final class LabelIconSize {
  /// The icon size the banner was drawn at, beside text of
  /// [_referenceFontSize].
  static const double _reference = 16;
  static const double _referenceFontSize = 10.8;

  /// An icon size holding that proportion for text of [fontSize].
  ///
  /// Rounded to whole pixels so the glyph rasterises on the pixel grid.
  static double forFontSize(double? fontSize, {double fallback = _reference}) {
    if (fontSize == null || fontSize <= 0) return fallback;
    return (fontSize * (_reference / _referenceFontSize)).roundToDouble();
  }
}
