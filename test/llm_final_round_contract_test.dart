import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/openai/openai_adapter.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 't4_llm_protocol_test.dart' show Wire, creds;

void main() {
  const tools = [ToolSpec(name: 'lookup', description: '', parameters: {})];
  test('Anthropic keeps tools while forbidding final-round calls', () async {
    final wire = Wire();
    final adapter = AnthropicAdapter(dio: wire.dio);
    await adapter
        .streamChat(
          const LlmRequest(
            modelApiName: 'claude-sonnet-5-5',
            messages: [],
            tools: tools,
            toolCallsAllowed: false,
            reasoning: ReasoningEffort.low,
          ),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['tool_choice'], {'type': 'none'});
    expect(wire.body['tools'], hasLength(1));
    expect(wire.body['thinking'], {
      'type': 'adaptive',
      'display': 'summarized',
    });
    expect(
      adapter.reasoningProbeRawForModelLevel(
        'claude-sonnet-5-5',
        ReasoningEffort.low,
      )?['thinking'],
      {'type': 'adaptive', 'display': 'summarized'},
    );
  });
  test('OpenAI forbids calls without removing declarations', () async {
    final wire = Wire();
    await OpenAiAdapter(dio: wire.dio)
        .streamChat(
          const LlmRequest(
            modelApiName: 'model',
            messages: [],
            tools: tools,
            toolCallsAllowed: false,
          ),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['tool_choice'], 'none');
    expect(wire.body['tools'], hasLength(1));
  });
  test('Gemini forbids calls without removing declarations', () async {
    final wire = Wire();
    await GoogleGenAiAdapter(dio: wire.dio)
        .streamChat(
          const LlmRequest(
            modelApiName: 'model',
            messages: [],
            tools: tools,
            toolCallsAllowed: false,
          ),
          creds,
          cancelToken: CancelToken(),
        )
        .toList();
    expect(wire.body['toolConfig'], {
      'functionCallingConfig': {'mode': 'NONE'},
    });
    expect(wire.body['tools'], hasLength(1));
  });
}
