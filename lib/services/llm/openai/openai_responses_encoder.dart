import 'dart:convert';

import '../../../domain/llm/llm.dart';
import '../reasoning_profile.dart';
import '../tool_schema.dart';

/// Encodes a stateless Responses request. Replay carries completed reasoning
/// items themselves, never a previous_response_id pointing at server storage.
/// https://developers.openai.com/api/docs/guides/function-calling
/// https://developers.openai.com/api/docs/guides/reasoning
Map<String, dynamic> buildOpenAiResponsesBody(
  LlmRequest request, {
  required ReasoningEffort? effectiveReasoning,
  required bool temperatureAllowed,
}) {
  final body = <String, dynamic>{
    ...?request.options.raw,
    'model': request.modelApiName,
    'input': _encodeInput(request.messages),
    'stream': true,
    'store': false,
    'include': ['reasoning.encrypted_content'],
    if (request.maxOutputTokens != null)
      'max_output_tokens': request.maxOutputTokens,
    if (request.tools.isNotEmpty)
      'tools': [
        for (final tool in request.tools)
          {
            'type': 'function',
            'name': tool.name,
            'description': tool.description,
            'parameters': toolParameters(
              tool.parameters,
              ToolSchemaDialect.jsonSchema,
            ),
            // Buddy schemas may have optional fields. Responses defaults to
            // strict schema normalization; do not silently change their meaning.
            'strict': false,
          },
      ],
    if (!request.toolCallsAllowed) 'tool_choice': 'none',
  };
  // Stateless replay must not accidentally mix with a server-side conversation
  // supplied through raw probe/options parameters.
  body.remove('previous_response_id');
  body.remove('conversation');
  if (temperatureAllowed && request.temperature != null) {
    body['temperature'] = request.temperature;
  } else if (!temperatureAllowed) {
    body.remove('temperature');
  }
  final rawReasoning = body['reasoning'];
  final reasoning = {
    if (rawReasoning is Map<String, dynamic>) ...rawReasoning,
    if (effectiveReasoning != null || !request.reasoningEnabled)
      'effort': request.reasoningEnabled
          ? effectiveReasoning!.name
          : ReasoningProfile.effectiveOpenAiMode(
              request.modelApiName,
              false,
              effectiveReasoning,
            ),
    if (request.reasoningEnabled && request.reasoningSummary) 'summary': 'auto',
  };
  // The model's default effort with no summary (LLM-55) is no setting.
  if (reasoning.isEmpty) {
    body.remove('reasoning');
  } else {
    body['reasoning'] = reasoning;
  }
  return body;
}

List<Map<String, dynamic>> _encodeInput(List<Message> messages) {
  final input = <Map<String, dynamic>>[];
  for (final message in messages) {
    var content = <Map<String, dynamic>>[];
    void flushContent() {
      if (content.isEmpty) return;
      if (message.role == Role.tool) {
        throw const LlmError(
          LlmErrorKind.badRequest,
          'Responses tool messages require a function call result.',
        );
      }
      input.add({
        'type': 'message',
        'role': message.role.name,
        'content': content,
      });
      content = <Map<String, dynamic>>[];
    }

    for (final part in message.parts) {
      if (part is OpenAiReasoningPart) {
        flushContent();
        input.add(part.item);
      } else if (part is ToolCallPart) {
        flushContent();
        input.add({
          'type': 'function_call',
          if (part.responseItemId != null) 'id': part.responseItemId,
          'call_id': part.id,
          'name': part.name,
          'arguments': jsonEncode(part.args),
        });
      } else if (part is ToolResultPart) {
        flushContent();
        input.add({
          'type': 'function_call_output',
          'call_id': part.callId,
          'output': part.result,
        });
      } else if (part is TextPart) {
        if (message.role == Role.assistant && part.responsesItem != null) {
          flushContent();
          input.add(part.responsesItem!);
        } else {
          content.add({
            'type': message.role == Role.assistant
                ? 'output_text'
                : 'input_text',
            'text': part.text,
          });
        }
      } else if (part is InlineImagePart) {
        final mime = part.mime.toLowerCase().split(';').first.trim();
        if (!const {
          'image/png',
          'image/jpeg',
          'image/webp',
          'image/gif',
        }.contains(mime)) {
          throw LlmError(
            LlmErrorKind.badRequest,
            'Responses does not support image media type ${part.mime}.',
          );
        }
        content.add({
          'type': 'input_image',
          'image_url': 'data:$mime;base64,${base64Encode(part.bytes)}',
          'detail': 'auto',
        });
      } else if (part is InlineFilePart) {
        final mime = part.mime.toLowerCase().split(';').first.trim();
        final textFile =
            mime.startsWith('text/') ||
            const {
              'application/json',
              'application/xml',
              'application/yaml',
              'application/x-yaml',
              'application/javascript',
            }.contains(mime);
        if (mime != 'application/pdf' && !textFile) {
          throw LlmError(
            LlmErrorKind.badRequest,
            'Responses does not support file media type ${part.mime}; '
            'use PDF or text input files.',
          );
        }
        content.add({
          'type': 'input_file',
          'filename': part.name.isNotEmpty
              ? part.name
              : mime == 'application/pdf'
              ? 'input.pdf'
              : 'input.txt',
          'file_data': 'data:$mime;base64,${base64Encode(part.bytes)}',
        });
      } else if (part is InlineAudioPart) {
        throw const LlmError(
          LlmErrorKind.badRequest,
          'Responses does not support recorded audio input on this route.',
        );
      } else if (part is ImagePart || part is FilePart) {
        throw const LlmError(
          LlmErrorKind.badRequest,
          'Responses media attachments must be resolved before encoding.',
        );
      }
      // Other providers' thinking/replay and local proposal parts are not
      // Responses inputs. Only completed native reasoning items are replayed.
    }
    flushContent();
  }
  return input;
}
