import '../../domain/llm/llm_enums.dart';

/// Model-specific reasoning levels that can be known before the first request.
/// Provider model-list APIs expose a boolean capability at best; exact enum
/// values remain documentation-driven and must be maintained here.
abstract final class ReasoningProfile {
  /// OpenAI-compatible endpoints vary by routed model. Null means the family
  /// uses a different control (for example Qwen/Kimi K2's thinking toggle), so
  /// sending `reasoning_effort` would cause the exact avoidable 400 this table
  /// exists to prevent.
  static ReasoningEffort? forOpenAiWire(
    String model,
    ReasoningEffort requested,
  ) {
    final n = model.toLowerCase().split('/').last;
    if (_ownThinkingSwitch(n)) return null;
    final level = coerce(model, requested);
    // Google's OpenAI-compatible endpoint takes minimal, low, medium, high
    // and (two Gemini 4 models) xhigh, no max (aistudio.google.com/docs/
    // openai, 2026-11-30): 2.5's Max runs at its highest there, High's
    // budget (LLM-58 line 6).
    if (n.startsWith('gemini-') && level == ReasoningEffort.max) {
      return ReasoningEffort.high;
    }
    return level;
  }

  /// Gemini models that think whatever is asked: "Reasoning cannot be turned
  /// off for Gemini 2.5 Pro, Gemini 3, or Gemini 4 models" (Google's
  /// OpenAI compatibility page); only the other 2.5 models take `none`.
  static bool _geminiAlwaysThinks(String name) =>
      usesGeminiThinkingLevel(name) || name.startsWith('gemini-2.5-pro');

  /// Qwen (but qwen3.8-max) and Kimi K2 turn thinking on and off with a
  /// switch of their own and refuse `reasoning_effort`.
  static bool _ownThinkingSwitch(String name) =>
      (name.startsWith('qwen') && !name.startsWith('qwen3.8-max')) ||
      name.startsWith('kimi-k2');

  /// OpenAI's GPT models before GPT-5, which do not reason: gpt-3.5, gpt-4,
  /// gpt-4o and gpt-4.1, with their variants.
  static final _beforeGpt5 = RegExp(
    r'^(?:chat)?gpt-(?:3\.5|4(?:o|\.\d+)?)(?:-|$)',
  );

  /// Whether [model] takes no `reasoning_effort` on OpenAI's chat wire, so
  /// a request with reasoning off sends no control at all, the request a
  /// refusal's retry sends, rather than a refused `none` first (LLM-49):
  /// OpenAI's GPT models before GPT-5 and the families [forOpenAiWire]
  /// keeps the field from. Named by the model, so a gateway's
  /// `openai/gpt-4o` is one too; an unknown compatible model still gets
  /// `none`.
  static bool takesNoOpenAiReasoningEffort(String model) {
    final n = model.toLowerCase().split('/').last;
    return _beforeGpt5.hasMatch(n) || _ownThinkingSwitch(n);
  }

  /// Gemini 3 and later use levels; 2.5 uses token budgets.
  static bool usesGeminiThinkingLevel(String model) {
    final n = model.toLowerCase().split('/').last;
    if (n.startsWith('gemini-nano-banana-')) return true;
    final match = RegExp(r'^gemini-(\d+)(?:\.|-|$)').firstMatch(n);
    return match != null && int.parse(match.group(1)!) >= 3;
  }

  /// Models whose Anthropic adapter uses adaptive effort, including its
  /// existing XHigh → High routing.
  static bool usesClaudeAdaptiveThinking(String model) {
    final name = model.toLowerCase().split('/').last;
    final version = RegExp(
      r'claude-(?:opus|sonnet|haiku|fable|mythos)-(\d+)(?:[.-](\d{1,2})(?!\d))?',
    ).firstMatch(name);
    if (version == null) return false;
    final major = int.parse(version.group(1)!);
    final minor = int.tryParse(version.group(2) ?? '') ?? 0;
    return major >= 5 || (major == 4 && minor >= 7);
  }

  /// How a Claude model turns thinking off, as the Claude API reference
  /// gives it (2026-11): Opus 5.5 and later, and every Fable and Mythos
  /// model, refuse `{type: disabled}` and always think, so their lowest
  /// effort is the nearest to off; Sonnet 5.5 and later refuse it too and
  /// turn thinking off with `{type: between_tools}`; the others take it. A
  /// refusal the table misses is still retried without the control
  /// (LlmService), as before (LLM-48 line 1).
  static ClaudeThinkingOff claudeThinkingOff(String model) {
    final name = model.toLowerCase().split('/').last;
    final version = RegExp(
      r'claude-(opus|sonnet|haiku|fable|mythos)-(\d+)(?:[.-](\d{1,2})(?!\d))?',
    ).firstMatch(name);
    if (version == null) return ClaudeThinkingOff.disabled;
    final family = version.group(1)!;
    final major = int.parse(version.group(2)!);
    final minor = int.tryParse(version.group(3) ?? '') ?? 0;
    final atLeast55 = major > 5 || (major == 5 && minor >= 5);
    return switch (family) {
      'fable' || 'mythos' => ClaudeThinkingOff.lowestEffort,
      'opus' when atLeast55 => ClaudeThinkingOff.lowestEffort,
      'sonnet' when atLeast55 => ClaudeThinkingOff.betweenTools,
      _ => ClaudeThinkingOff.disabled,
    };
  }

  /// The smallest thinking budget a budget-based Gemini model takes: 2.5 Pro
  /// can't turn thinking off and takes 128 at least (Google's thinking
  /// guide); the others take 0, off (LLM-48 line 1).
  static int geminiLowestThinkingBudget(String model) {
    final n = model.toLowerCase().split('/').last;
    return n.startsWith('gemini-2.5-pro') ? 128 : 0;
  }

  /// The largest thinking budget a budget-based Gemini model takes: 2.5
  /// Flash and Flash-Lite 24,576, High's, and 2.5 Pro 32,768 (Google's
  /// thinking guide, 2026-11); a larger one is refused with a 400. Every
  /// budget sent is capped at it, whatever level was saved (owner,
  /// 2026-11-28, LLM-52 B).
  static int geminiHighestThinkingBudget(String model) {
    final n = model.toLowerCase().split('/').last;
    return n.startsWith('gemini-2.5-flash') ? 24576 : 32768;
  }

  static ReasoningEffort coerce(String model, ReasoningEffort requested) {
    // Gateways namespace routed ids (`gateway/google/gemini-…`, `models/gemini-…`).
    // Profiles belong to the final model name, not the gateway prefix.
    final n = model.toLowerCase().split('/').last;

    if (usesGeminiThinkingLevel(n)) {
      // https://ai.google.dev/gemini-api/docs/generate-content/thinking
      // Nano Banana 2.1 has no low tier.
      if (n.startsWith('gemini-nano-banana-')) {
        return requested == ReasoningEffort.low
            ? ReasoningEffort.medium
            : _capHigh(requested);
      }
      // Flash Image and Flash-Lite Image support only minimal/high.
      if (n.startsWith('gemini-3.1-flash-lite-image') ||
          n.startsWith('gemini-3.1-flash-image')) {
        return requested == ReasoningEffort.minimal
            ? ReasoningEffort.minimal
            : ReasoningEffort.high;
      }
      final version = RegExp(r'^gemini-(\d+)(?:\.(\d+))?').firstMatch(n)!;
      final major = int.parse(version.group(1)!);
      final minor = int.tryParse(version.group(2) ?? '') ?? 0;
      final noMinimal =
          major >= 4 ||
          n.contains('-pro') ||
          (major == 3 &&
              minor >= 7 &&
              n.contains('-flash') &&
              !n.contains('-flash-lite'));
      return requested == ReasoningEffort.minimal && noMinimal
          ? ReasoningEffort.low
          : _capHigh(requested);
    }

    // Budget-based Gemini 2.5 has no minimal tier; Low uses 2,048 tokens.
    // XHigh and Max both ask for the model's largest budget: High's on 2.5
    // Flash and Flash-Lite, so both run as High there, and Max's elsewhere,
    // so XHigh runs as Max (owner, 2026-11-28, LLM-52 B).
    if (n.startsWith('gemini-2.5')) {
      return switch (requested) {
        ReasoningEffort.minimal => ReasoningEffort.low,
        ReasoningEffort.xhigh || ReasoningEffort.max
            when n.startsWith('gemini-2.5-flash') =>
          ReasoningEffort.high,
        ReasoningEffort.xhigh => ReasoningEffort.max,
        _ => requested,
      };
    }

    // Current DeepSeek V4 Chat API accepts low/high/max. Its documented
    // compatibility mapping treats medium/xhigh as high.
    if (n.startsWith('deepseek-v4-')) {
      return switch (requested) {
        ReasoningEffort.minimal || ReasoningEffort.low => ReasoningEffort.low,
        ReasoningEffort.max => ReasoningEffort.max,
        _ => ReasoningEffort.high,
      };
    }

    // Kimi K3 is the only current Kimi family with tiered effort. K2.x uses a
    // separate on/off `thinking` object and should not receive this field.
    if (_kimiK3.hasMatch(n)) {
      return switch (requested) {
        ReasoningEffort.minimal || ReasoningEffort.low => ReasoningEffort.low,
        ReasoningEffort.max => ReasoningEffort.max,
        _ => ReasoningEffort.high,
      };
    }

    final levels = supportedOpenAiLevels(n);
    if (levels != null && levels.isNotEmpty) {
      if (levels.contains(requested)) return requested;
      // Ordered tiers: raise an unsupported minimum; cap a too-high maximum.
      for (final level in levels) {
        if (level.index >= requested.index) return level;
      }
      return levels.last;
    }
    if (n.startsWith('claude-')) {
      return switch (requested) {
        ReasoningEffort.minimal => ReasoningEffort.low,
        ReasoningEffort.xhigh => ReasoningEffort.high,
        _ => requested,
      };
    }

    return requested;
  }

  /// Kimi's K3 schema: kimi-k3, and its 3.1 models kimi-k3.1-pro and
  /// kimi-k3.1-pro-highspeed, whose effort "supports low, high, and max"
  /// (platform.kimi.ai/docs/api/chat.md; owner, 2026-11-30, LLM-58.4 A).
  static final _kimiK3 = RegExp(r'^kimi-k3(?:[.-]|$)');
  static final _gptVersion = RegExp(r'^gpt-(\d+)(?:\.(\d+))?(?:-|$)');
  static final _oSeries = RegExp(r'^o(?:1|3|4)(?:-|$)');
  static final _visionOModel = RegExp(
    r'^(?:(?:o1|o3)(?:-pro)?|o4-mini)(?:-\d{4}-\d{2}-\d{2})?$',
  );
  static const _coreLevels = [
    ReasoningEffort.low,
    ReasoningEffort.medium,
    ReasoningEffort.high,
  ];
  static const _xhighLevels = [..._coreLevels, ReasoningEffort.xhigh];
  static const _maxLevels = [..._xhighLevels, ReasoningEffort.max];

  /// Native levels for pickers; unknown models use probed/learned capabilities.
  static List<ReasoningEffort>? supportedLevels(String model) {
    final n = model.toLowerCase().split('/').last;
    final openAi = supportedOpenAiLevels(n);
    if (openAi != null) return openAi;
    // No Claude runs XHigh as a level of its own: adaptive effort and the
    // compatible route send High, and legacy budgets give XHigh Max's. So
    // every route offers Low…Max and a saved XHigh reads and runs as High.
    if (n.startsWith('claude-')) {
      return const [..._coreLevels, ReasoningEffort.max];
    }
    if (n.startsWith('deepseek-v4-') || _kimiK3.hasMatch(n)) {
      return const [
        ReasoningEffort.low,
        ReasoningEffort.high,
        ReasoningEffort.max,
      ];
    }
    // Gemini 2.5 offers only the levels it runs as its own, as Claude does
    // (owner, 2026-11-28, LLM-52 B): Flash and Flash-Lite stop at High,
    // whose budget is their largest, and the others leave out XHigh, which
    // asks for Max's.
    if (n.startsWith('gemini-2.5-flash')) return _coreLevels;
    if (n.startsWith('gemini-2.5')) {
      return const [..._coreLevels, ReasoningEffort.max];
    }
    if (usesGeminiThinkingLevel(n)) {
      return ReasoningEffort.values
          .where((level) => coerce(n, level) == level)
          .toList();
    }
    return null;
  }

  /// Documented enabled tiers; `none` is the separate reasoning-off mode.
  /// Null leaves unknown compatible endpoints to manual/probed capabilities.
  /// https://developers.openai.com/api/docs/guides/latest-model
  /// https://developers.openai.com/api/docs/guides/latest-model/gpt-5.4.md
  /// https://developers.openai.com/api/docs/models/gpt-5
  /// https://developers.openai.com/api/docs/models/gpt-5.1
  /// https://developers.openai.com/api/docs/models/gpt-5.2
  /// https://developers.openai.com/api/docs/models/gpt-5.5
  /// https://developers.openai.com/api/docs/models/gpt-5.6-sol
  static List<ReasoningEffort>? supportedOpenAiLevels(String model) {
    final n = model.toLowerCase().split('/').last;
    if (_oSeries.hasMatch(n)) return _coreLevels;
    final version = _gptVersion.firstMatch(n);
    if (version == null) return null;
    final major = int.parse(version.group(1)!);
    final minor = int.tryParse(version.group(2) ?? '') ?? 0;
    if (major >= 6) return _maxLevels;
    if (major != 5) return null;
    if (minor >= 6) return _maxLevels;
    if (n.contains('-pro')) {
      if (minor == 0) return const [ReasoningEffort.high];
      if (minor >= 2) {
        return const [
          ReasoningEffort.medium,
          ReasoningEffort.high,
          ReasoningEffort.xhigh,
        ];
      }
    }
    if (minor >= 2 || n.contains('codex-max')) return _xhighLevels;
    if (minor == 1 || n.contains('-codex')) return _coreLevels;
    return const [ReasoningEffort.minimal, ..._coreLevels];
  }

  /// Matches numeric generations, not accidental substrings in gateway IDs.
  static bool isGpt5OrLater(String model) {
    final version = _gptVersion.firstMatch(model.toLowerCase().split('/').last);
    return version != null && int.parse(version.group(1)!) >= 5;
  }

  static bool supportsOpenAiVision(String model) {
    final n = model.toLowerCase().split('/').last;
    return isGpt5OrLater(n) || _visionOModel.hasMatch(n);
  }

  /// Direct OpenAI's effective effort, including an omitted effort's default.
  /// GPT-6 defaults to medium; GPT-5.1/5.2/5.4 default to none. Astra and
  /// GPT-6.1+ Sol require reasoning; GPT-6 Sol, Luna and Terra support none.
  /// With reasoning off, a model that takes no reasoning control
  /// ([takesNoOpenAiReasoningEffort]) is sent none: `default`.
  static String effectiveOpenAiMode(
    String model,
    bool reasoningEnabled,
    ReasoningEffort? effort,
  ) {
    final n = model.toLowerCase().split('/').last;
    final version = _gptVersion.firstMatch(n);
    final major = version == null ? 0 : int.parse(version.group(1)!);
    final minor = int.tryParse(version?.group(2) ?? '') ?? 0;
    final oSeries = _oSeries.hasMatch(n);
    final pro = major == 5 && n.contains('-pro');
    final codex = major == 5 && n.contains('-codex');
    final mandatory =
        oSeries ||
        (major == 5 && (minor == 0 || pro || codex)) ||
        (major >= 6 &&
            (n.contains('-astra') || (minor >= 1 && n.contains('-sol'))));
    if (!reasoningEnabled) {
      // A Gemini model that can't stop thinking is sent its lowest level, as
      // the native route sends it (LLM-58 line 6).
      if (_geminiAlwaysThinks(n)) {
        return coerce(n, ReasoningEffort.minimal).name;
      }
      if (!mandatory) {
        return takesNoOpenAiReasoningEffort(n) ? 'default' : 'none';
      }
      return supportedOpenAiLevels(n)?.first.name ?? 'low';
    }
    if (effort != null) return coerce(n, effort).name;
    if (major == 5 && pro && minor == 0) return 'high';
    if (oSeries ||
        major >= 6 ||
        pro ||
        codex ||
        (major == 5 && (minor == 0 || minor >= 5))) {
      return 'medium';
    }
    return major == 5 && minor >= 1 ? 'none' : 'default';
  }

  /// Sampling is mode-specific, not a permanent model-wide capability.
  /// https://developers.openai.com/api/docs/guides/latest-model#parameter-compatibility
  static bool allowsOpenAiSampling(String model, String effectiveMode) {
    final n = model.toLowerCase().split('/').last;
    if (_oSeries.hasMatch(n)) return false;
    final version = _gptVersion.firstMatch(n);
    if (version == null) return true;
    final major = int.parse(version.group(1)!);
    final minor = int.tryParse(version.group(2) ?? '') ?? 0;
    if (major == 5 && minor == 0) return false;
    return major < 5 || effectiveMode == 'none';
  }

  static ReasoningEffort _capHigh(ReasoningEffort effort) =>
      effort == ReasoningEffort.xhigh || effort == ReasoningEffort.max
      ? ReasoningEffort.high
      : effort;
}

/// How a request with thinking off is sent to a Claude model
/// ([ReasoningProfile.claudeThinkingOff]).
enum ClaudeThinkingOff {
  /// `thinking: {type: disabled}`.
  disabled,

  /// `thinking: {type: between_tools}`: no thinking unless between tool
  /// calls.
  betweenTools,

  /// Adaptive thinking at the lowest effort: the model always thinks.
  lowestEffort,
}
