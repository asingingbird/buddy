import 'dart:convert';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/tool_schema.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// MCP_PLAN §5.0 and §9: an external tool's schema in each provider's form.
void main() {
  const json = ToolSchemaDialect.jsonSchema;
  const gemini = ToolSchemaDialect.gemini;

  /// The shape of Buddy's own tools (web_search).
  const own = {
    'type': 'object',
    'properties': {
      'queries': {
        'type': 'array',
        'items': {'type': 'string'},
        'description': 'queries',
      },
      'query': {'type': 'string', 'description': 'one query'},
    },
  };

  test("Buddy's own schema passes through both forms unchanged", () {
    expect(toolParameters(own, json), own);
    expect(toolParameters(own, gemini), own);
  });

  group('OpenAI and Anthropic', () {
    test(r'inline local $refs and drop $defs and $schema', () {
      expect(
        toolParameters({
          r'$schema': 'https://json-schema.org/draft/2020-12/schema',
          'type': 'object',
          'properties': {
            'a': {r'$ref': r'#/$defs/A', 'description': 'the a'},
            'b': {r'$ref': '#/definitions/B'},
          },
          r'$defs': {
            'A': {'type': 'string', 'description': 'ignored', 'format': 'uri'},
          },
          'definitions': {
            'B': {
              'type': 'array',
              'items': {r'$ref': r'#/$defs/A'},
            },
          },
        }, json),
        {
          'type': 'object',
          'properties': {
            'a': {'type': 'string', 'description': 'the a', 'format': 'uri'},
            'b': {
              'type': 'array',
              'items': {
                'type': 'string',
                'description': 'ignored',
                'format': 'uri',
              },
            },
          },
        },
      );
    });

    test(r'a recursive $ref stops at the first repeat', () {
      expect(
        toolParameters({
          'type': 'object',
          'properties': {
            'node': {r'$ref': r'#/$defs/N'},
          },
          r'$defs': {
            'N': {
              'type': 'object',
              'properties': {
                'child': {r'$ref': r'#/$defs/N', 'description': 'next'},
              },
            },
          },
        }, json),
        {
          'type': 'object',
          'properties': {
            'node': {
              'type': 'object',
              'properties': {
                'child': {'description': 'next'},
              },
            },
          },
        },
      );
    });

    test(r'an unresolvable $ref keeps only its siblings', () {
      expect(
        toolParameters({
          'type': 'object',
          'properties': {
            'x': {r'$ref': 'https://example.org/s.json', 'description': 'x'},
            'y': {r'$ref': r'#/$defs/missing'},
          },
        }, json),
        {
          'type': 'object',
          'properties': {
            'x': {'description': 'x'},
            'y': <String, dynamic>{},
          },
        },
      );
    });

    test('keep oneOf, additionalProperties and formats', () {
      const schema = {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          'when': {'type': 'string', 'format': 'date'},
          'id': {
            'oneOf': [
              {'type': 'string'},
              {'type': 'integer'},
            ],
          },
        },
        'required': ['id'],
      };
      expect(toolParameters(schema, json), schema);
    });

    test('an object of alternatives at the top becomes one object', () {
      expect(
        toolParameters({
          'oneOf': [
            {
              'type': 'object',
              'properties': {
                'a': {'type': 'string'},
              },
              'required': ['a'],
            },
            {
              'type': 'object',
              'properties': {
                'b': {'type': 'string'},
              },
            },
          ],
        }, json),
        {
          'type': 'object',
          'properties': {
            'a': {'type': 'string'},
            'b': {'type': 'string'},
          },
        },
      );
    });

    test('a top-level allOf is merged', () {
      expect(
        toolParameters({
          'allOf': [
            {
              'type': 'object',
              'properties': {
                'a': {'type': 'string'},
              },
              'required': ['a'],
            },
            {
              'properties': {
                'b': {'type': 'number'},
              },
              'required': ['b'],
            },
          ],
        }, json),
        {
          'type': 'object',
          'properties': {
            'a': {'type': 'string'},
            'b': {'type': 'number'},
          },
          'required': ['a', 'b'],
        },
      );
    });

    test('a schema with no properties gets an empty object', () {
      expect(toolParameters({'type': 'object'}, json), {
        'type': 'object',
        'properties': <String, dynamic>{},
      });
      expect(toolParameters({'type': 'string'}, json), {
        'type': 'object',
        'properties': <String, dynamic>{},
      });
    });

    test('whole-object constraints are dropped at the top, kept below', () {
      const nested = {
        'not': {
          'required': ['x'],
        },
        'enum': [
          {'a': 1},
        ],
      };
      expect(
        toolParameters({
          'type': 'object',
          'properties': {'n': nested},
          'not': {
            'required': ['a'],
          },
          'enum': [
            {'a': 1},
          ],
          'const': {'a': 1},
          'if': {
            'required': ['a'],
          },
          'then': {
            'required': ['b'],
          },
          'else': {
            'required': ['c'],
          },
        }, json),
        {
          'type': 'object',
          'properties': {'n': nested},
        },
      );
    });
  });

  group('Gemini', () {
    test(r'inline $refs, oneOf as anyOf, no additionalProperties', () {
      expect(
        toolParameters({
          'type': 'object',
          'additionalProperties': false,
          'properties': {
            'id': {
              'oneOf': [
                {r'$ref': r'#/$defs/Name'},
                {'type': 'integer'},
              ],
            },
            'tags': {
              'type': 'object',
              'additionalProperties': {'type': 'string'},
              'patternProperties': {
                '^x': {'type': 'string'},
              },
            },
          },
          r'$defs': {
            'Name': {'type': 'string', 'minLength': 1},
          },
        }, gemini),
        {
          'type': 'object',
          'properties': {
            'id': {
              'anyOf': [
                {'type': 'string', 'minLength': 1},
                {'type': 'integer'},
              ],
            },
            'tags': {'type': 'object'},
          },
        },
      );
    });

    test('type lists and null branches become nullable', () {
      expect(
        toolParameters({
          'type': 'object',
          'properties': {
            'a': {
              'type': ['string', 'null'],
            },
            'b': {
              'anyOf': [
                {'type': 'integer'},
                {'type': 'null'},
              ],
              'description': 'b',
            },
            'c': {
              'type': ['string', 'number'],
            },
          },
        }, gemini),
        {
          'type': 'object',
          'properties': {
            'a': {'type': 'string', 'nullable': true},
            'b': {'description': 'b', 'nullable': true, 'type': 'integer'},
            'c': {
              'anyOf': [
                {'type': 'string'},
                {'type': 'number'},
              ],
            },
          },
        },
      );
    });

    test('formats outside the subset are dropped', () {
      expect(
        toolParameters({
          'type': 'object',
          'properties': {
            'url': {'type': 'string', 'format': 'uri'},
            'at': {'type': 'string', 'format': 'date-time'},
            'n': {'type': 'integer', 'format': 'int64'},
            'x': {'type': 'number', 'format': 'int32'},
          },
        }, gemini),
        {
          'type': 'object',
          'properties': {
            'url': {'type': 'string'},
            'at': {'type': 'string', 'format': 'date-time'},
            'n': {'type': 'integer', 'format': 'int64'},
            'x': {'type': 'number'},
          },
        },
      );
    });

    test('const, enums, allOf, unknown keywords and required', () {
      expect(
        toolParameters({
          r'$schema': 'https://json-schema.org/draft/2020-12/schema',
          'type': 'object',
          'properties': {
            'kind': {'const': 'issue'},
            'level': {
              'type': 'integer',
              'enum': [1, 2, 3],
            },
            'mode': {
              'enum': ['a', 'b'],
            },
            'size': {'type': 'number', 'exclusiveMinimum': 0, 'minimum': 1},
            'both': {
              'allOf': [
                {
                  'type': 'object',
                  'properties': {
                    'p': {'type': 'string'},
                  },
                },
                {
                  'properties': {
                    'q': {'type': 'string'},
                  },
                  'required': ['q'],
                },
              ],
            },
          },
          'required': ['kind', 'gone'],
          'examples': [
            {'kind': 'issue'},
          ],
        }, gemini),
        {
          'type': 'object',
          'properties': {
            'kind': {
              'enum': ['issue'],
              'type': 'string',
            },
            'level': {'type': 'integer'},
            'mode': {
              'enum': ['a', 'b'],
              'type': 'string',
            },
            'size': {'type': 'number', 'minimum': 1},
            'both': {
              'type': 'object',
              'properties': {
                'q': {'type': 'string'},
                'p': {'type': 'string'},
              },
              'required': ['q'],
            },
          },
          'required': ['kind'],
          'example': {'kind': 'issue'},
        },
      );
    });

    test('a third-party tool goes as parametersJsonSchema, open objects and '
        "item-less arrays intact; Buddy's own tools keep parameters", () async {
      const external = {
        'type': 'object',
        'properties': {
          'filters': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
          },
          'ids': {'type': 'array'},
          'id': {r'$ref': r'#/$defs/Id'},
        },
        r'$defs': {
          'Id': {'type': 'string'},
        },
      };
      final body = await _geminiBody([
        const ToolSpec(
          name: 'gh__search',
          description: 'd',
          parameters: external,
          thirdParty: true,
        ),
        const ToolSpec(name: 'web_fetch', description: 'd', parameters: own),
      ]);
      final declarations =
          ((body['tools'] as List).single as Map)['functionDeclarations']
              as List;
      final mcp = declarations.first as Map;
      expect(mcp.containsKey('parameters'), isFalse);
      expect(mcp['parametersJsonSchema'], {
        'type': 'object',
        'properties': {
          'filters': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
          },
          'ids': {'type': 'array'},
          'id': {'type': 'string'},
        },
      });
      final mine = declarations.last as Map;
      expect(mine.containsKey('parametersJsonSchema'), isFalse);
      expect(mine['parameters'], own);
    });
  });
}

/// The Gemini request body [tools] produce, without a network call.
Future<Map<String, dynamic>> _geminiBody(List<ToolSpec> tools) async {
  Map<String, dynamic>? body;
  final dio = Dio()
    ..interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final data = options.data;
          body = data is String
              ? jsonDecode(data) as Map<String, dynamic>
              : Map<String, dynamic>.from(data as Map);
          handler.reject(DioException(requestOptions: options));
        },
      ),
    );
  await GoogleGenAiAdapter(dio: dio)
      .streamChat(
        LlmRequest(
          messages: const [
            Message(role: Role.user, parts: [TextPart('hi')]),
          ],
          modelApiName: 'gemini-2.5-flash',
          tools: tools,
        ),
        const ProviderCredentials(apiKey: 'k', baseUrl: 'https://x'),
        cancelToken: CancelToken(),
      )
      .toList();
  return body!;
}
