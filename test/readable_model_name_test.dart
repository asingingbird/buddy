import 'package:buddy/domain/llm/llm.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('makes a readable name from an API name', () {
    const cases = {
      // The owner's examples.
      'xxx/anthropic/claude-opus-5.5': 'Claude Opus 5.5',
      'xxx/openai/gpt-6.1-sol': 'GPT 6.1 Sol',
      'claude-sonnet-4-5-20250929': 'Claude Sonnet 4.5.20250929',
      // Sizes, active parameters, acronyms and brands.
      'meta/llama-3.3-70b-instruct': 'Llama 3.3 70B Instruct',
      'qwen/qwen3-235b-a22b-instruct-2507-fp8':
          'Qwen3 235B A22B Instruct 2507 FP8',
      'deepseek-ai/deepseek-r1-distill-llama-70b':
          'DeepSeek R1 Distill Llama 70B',
      'mistralai/mixtral-8x7b-instruct': 'Mixtral 8x7B Instruct',
      'gpt-4o': 'GPT 4o',
      'o3-mini': 'o3 Mini',
      // Existing capitals are kept; Ollama tags split at ':'.
      'Qwen/Qwen2.5-VL-72B-Instruct': 'Qwen2.5 VL 72B Instruct',
      'llama3.1:8b': 'Llama3.1 8B',
    };
    for (final MapEntry(key: apiName, value: name) in cases.entries) {
      expect(readableModelName(apiName), name, reason: apiName);
    }
  });

  test('a blank API name stays blank', () {
    expect(readableModelName('  '), '');
  });
}
