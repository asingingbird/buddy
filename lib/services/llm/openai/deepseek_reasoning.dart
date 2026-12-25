bool replaysDeepSeekReasoning(String baseUrl, String model) =>
    Uri.tryParse(baseUrl)?.host == 'api.deepseek.com' ||
    model.toLowerCase().split('/').last.startsWith('deepseek');

/// Whether each assistant turn's thinking goes back as `reasoning_content`:
/// DeepSeek's, and Kimi's, whose API asks for the whole assistant message
/// back after a tool call, "including `reasoning_content` and
/// `tool_calls`" (platform.kimi.ai/docs/api/chat.md), and refuses the next
/// request without it. Kimi is REG-27 A's documented exception: its hosts,
/// api.moonshot.ai and api.moonshot.cn, or a model named kimi-… (owner,
/// 2026-11-30, LLM-56 A). Every other endpoint keeps thinking local, and
/// DeepSeek's thinking switch stays DeepSeek's ([replaysDeepSeekReasoning]).
bool replaysReasoningContent(String baseUrl, String model) =>
    replaysDeepSeekReasoning(baseUrl, model) ||
    const {
      'api.moonshot.ai',
      'api.moonshot.cn',
    }.contains(Uri.tryParse(baseUrl)?.host) ||
    model.toLowerCase().split('/').last.startsWith('kimi-');
