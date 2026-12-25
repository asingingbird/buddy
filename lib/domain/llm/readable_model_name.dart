/// A readable display name for a model known only by its API name, used when
/// a model is added without one:
///
/// - `gateway/anthropic/claude-opus-5.5` → `Claude Opus 5.5`
/// - `openai/gpt-6.1-sol` → `GPT 6.1 Sol`
/// - `claude-sonnet-4-5-20250929` → `Claude Sonnet 4.5.20250929`
/// - `meta/llama-3.3-70b-instruct` → `Llama 3.3 70B Instruct`
///
/// It is only a catchy starting point that the user can edit, not an exact
/// rendering of the vendor's branding, so a few simple rules are enough:
/// only the last path segment is used (the provider already says who serves
/// it); words split at `-`, `_`, `:` and spaces; numbers written with dashes
/// join with dots; a word that already has capitals keeps them.
String readableModelName(String apiName) {
  final id = apiName.trim();
  final segment = id
      .split('/')
      .lastWhere((part) => part.isNotEmpty, orElse: () => id);
  final tokens = segment
      .split(RegExp(r'[-_:\s]+'))
      .where((token) => token.isNotEmpty)
      .toList();
  final words = <String>[];
  for (var i = 0; i < tokens.length;) {
    if (!_integer.hasMatch(tokens[i])) {
      words.add(_word(tokens[i]));
      i++;
      continue;
    }
    // Numbers written with dashes form one dotted number: "4-5" is 4.5,
    // "4-5-20250929" is 4.5.20250929.
    final run = <String>[];
    while (i < tokens.length && _integer.hasMatch(tokens[i])) {
      run.add(tokens[i++]);
    }
    words.add(run.join('.'));
  }
  return words.isEmpty ? id : words.join(' ');
}

final _integer = RegExp(r'^\d+$');

/// Words written in capitals.
const _acronyms = {
  'ai',
  'api',
  'asr',
  'awq',
  'bf16',
  'fp4',
  'fp8',
  'fp16',
  'gguf',
  'glm',
  'gpt',
  'gptq',
  'hd',
  'int4',
  'int8',
  'it',
  'llm',
  'moe',
  'ocr',
  'oss',
  'sdxl',
  'stt',
  'tts',
  'vl',
  'vlm',
  'xl',
};

/// Names whose capitals are not just a leading one.
const _brands = {
  'chatgpt': 'ChatGPT',
  'deepseek': 'DeepSeek',
  'minimax': 'MiniMax',
  'openai': 'OpenAI',
  'qwq': 'QwQ',
};

String _word(String token) {
  if (token.contains(RegExp('[A-Z]'))) return token;
  if (_acronyms.contains(token)) return token.toUpperCase();
  if (_brands[token] case final brand?) return brand;
  // Sizes: 70b, 1.5b, 32k → 70B, 1.5B, 32K; mixtures: 8x7b → 8x7B.
  if (RegExp(r'^\d+(\.\d+)?[bkmt]$').hasMatch(token) ||
      RegExp(r'^\d+x\d+(\.\d+)?[bkmt]$').hasMatch(token)) {
    return token.substring(0, token.length - 1) +
        token[token.length - 1].toUpperCase();
  }
  // Active parameters: a22b → A22B.
  if (RegExp(r'^a\d+(\.\d+)?b$').hasMatch(token)) return token.toUpperCase();
  // OpenAI's reasoning series stays lower case: o3, o4.
  if (RegExp(r'^o\d+$').hasMatch(token)) return token;
  // One letter and a number: r1, k2, v3.1 → R1, K2, V3.1.
  if (RegExp(r'^[a-z]\d+(\.\d+)*$').hasMatch(token)) {
    return token.toUpperCase();
  }
  // A number-led word keeps its case: 4o.
  if (RegExp(r'^\d').hasMatch(token)) return token;
  return token[0].toUpperCase() + token.substring(1);
}
