import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/services/llm/reasoning_profile.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('family pickers exclude unsupported Min and keep supported Min', () {
    for (final model in [
      'gpt-5.1',
      'gpt-6-sol',
      'claude-opus-4-7',
      'gemini-2.5-pro',
      'gemini-3.7-flash',
      'deepseek-v4-pro',
      'kimi-k3',
    ]) {
      expect(
        ReasoningProfile.supportedLevels(model),
        isNot(contains(ReasoningEffort.minimal)),
        reason: model,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.minimal),
        ReasoningEffort.low,
        reason: model,
      );
    }
    for (final model in [
      'gpt-5',
      'gemini-3.6-flash',
      'gemini-3.1-flash-image',
    ]) {
      expect(
        ReasoningProfile.supportedLevels(model),
        contains(ReasoningEffort.minimal),
        reason: model,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.minimal),
        ReasoningEffort.minimal,
        reason: model,
      );
    }
    expect(ReasoningProfile.supportedLevels('unknown'), isNull);
  });
  test('every Claude route hides XHigh; other tier contracts stay intact', () {
    for (final model in [
      'claude-opus-4-7',
      'claude-opus-5-5',
      'anthropic/claude-fable-5-1',
      'claude-mythos-5.1',
      // Legacy budgets: native XHigh shares Max's budget, and the
      // compatible route sends High (LLM-22.1).
      'claude-sonnet-4',
      'claude-sonnet-4-5',
      'anthropic/claude-sonnet-4.5',
    ]) {
      expect(ReasoningProfile.supportedLevels(model), [
        ReasoningEffort.low,
        ReasoningEffort.medium,
        ReasoningEffort.high,
        ReasoningEffort.max,
      ], reason: model);
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.xhigh),
        ReasoningEffort.high,
        reason: model,
      );
    }
    expect(
      ReasoningProfile.supportedLevels('gpt-6-sol'),
      contains(ReasoningEffort.xhigh),
      reason: 'this adapter does not route XHigh to High',
    );
    // Gemini 2.5 Pro's XHigh asks for Max's budget, so it offers Max alone
    // (owner, 2026-11-28, LLM-52 B; r97_llm52_gemini_levels_test.dart).
    expect(
      ReasoningProfile.supportedLevels('gemini-2.5-pro'),
      isNot(contains(ReasoningEffort.xhigh)),
    );
  });
  test('Gemini 3.7 raises unsupported minimal to low', () {
    expect(
      ReasoningProfile.coerce('gemini-3.7-flash', ReasoningEffort.minimal),
      ReasoningEffort.low,
    );
  });

  test('Gemini 3.7 profile ignores gateway namespace prefixes', () {
    expect(
      ReasoningProfile.coerce(
        'gateway/google/gemini-3.7-flash',
        ReasoningEffort.minimal,
      ),
      ReasoningEffort.low,
    );
  });

  test('Gemini 3.6 keeps minimal', () {
    expect(
      ReasoningProfile.coerce('gemini-3.6-flash', ReasoningEffort.minimal),
      ReasoningEffort.minimal,
    );
  });

  test('Gemini families coerce only unsupported thinking levels', () {
    for (final model in [
      'gemini-3-pro-preview',
      'gateway/google/gemini-3.1-pro-preview',
      'gemini-3.8-flash',
      'gemini-4-argon',
      'models/gemini-12-pro',
    ]) {
      expect(ReasoningProfile.usesGeminiThinkingLevel(model), isTrue);
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.minimal),
        ReasoningEffort.low,
        reason: model,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.max),
        ReasoningEffort.high,
        reason: model,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.medium),
        ReasoningEffort.medium,
        reason: model,
      );
    }
    for (final model in ['gemini-3-flash-preview', 'gemini-3.5-flash-lite']) {
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.minimal),
        ReasoningEffort.minimal,
      );
    }
    expect(
      ReasoningProfile.usesGeminiThinkingLevel('gemini-2.5-flash'),
      isFalse,
    );
    expect(ReasoningProfile.usesGeminiThinkingLevel('not-gemini-4'), isFalse);
  });

  test('Gemini image thinking uses the documented restricted sets', () {
    for (final model in [
      'gemini-3.1-flash-image',
      'gemini-3.1-flash-lite-image',
    ]) {
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.low),
        ReasoningEffort.high,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.medium),
        ReasoningEffort.high,
      );
      expect(
        ReasoningProfile.coerce(model, ReasoningEffort.minimal),
        ReasoningEffort.minimal,
      );
    }
    expect(
      ReasoningProfile.coerce('gemini-nano-banana-2.1', ReasoningEffort.low),
      ReasoningEffort.medium,
    );
  });

  test('DeepSeek compatibility levels become its documented levels', () {
    expect(
      ReasoningProfile.coerce('deepseek-v4-flash', ReasoningEffort.medium),
      ReasoningEffort.high,
    );
    expect(
      ReasoningProfile.coerce('deepseek-v4-pro', ReasoningEffort.max),
      ReasoningEffort.max,
    );
  });

  test('Kimi K3 maps tiers while K2 and Qwen omit the incompatible field', () {
    expect(
      ReasoningProfile.coerce('kimi-k3', ReasoningEffort.medium),
      ReasoningEffort.high,
    );
    expect(
      ReasoningProfile.forOpenAiWire('kimi-k2.6', ReasoningEffort.low),
      isNull,
    );
    expect(
      ReasoningProfile.forOpenAiWire('qwen3.5-plus', ReasoningEffort.high),
      isNull,
    );
  });

  // Kimi's K3 schema serves kimi-k3.1-pro, kimi-k3.1-pro-highspeed and
  // kimi-k3, "Reasoning effort supports low, high, and max"
  // (platform.kimi.ai/docs/api/chat.md): the picker offers those, and a
  // saved Min, Med or XHigh runs as Low, High or High (the owner's
  // LLM-58.4 A, 2026-11-30, following LLM-22.1 A and LLM-52 B).
  for (final model in [
    'kimi-k3',
    'kimi-k3.1-pro',
    'kimi-k3.1-pro-highspeed',
    'moonshotai/kimi-k3.1-pro',
  ]) {
    test('$model offers Low, High and Max and runs the others as those', () {
      expect(ReasoningProfile.supportedLevels(model), const [
        ReasoningEffort.low,
        ReasoningEffort.high,
        ReasoningEffort.max,
      ]);
      expect(
        {
          for (final level in ReasoningEffort.values)
            level: ReasoningProfile.forOpenAiWire(model, level),
        },
        const {
          ReasoningEffort.minimal: ReasoningEffort.low,
          ReasoningEffort.low: ReasoningEffort.low,
          ReasoningEffort.medium: ReasoningEffort.high,
          ReasoningEffort.high: ReasoningEffort.high,
          ReasoningEffort.xhigh: ReasoningEffort.high,
          ReasoningEffort.max: ReasoningEffort.max,
        },
      );
    });
  }

  test('a name that only starts like K3 is not K3', () {
    expect(ReasoningProfile.supportedLevels('kimi-k30-pro'), isNull);
    expect(
      ReasoningProfile.coerce('kimi-k30-pro', ReasoningEffort.medium),
      ReasoningEffort.medium,
    );
  });
  group('documented OpenAI reasoning profiles', () {
    const core = [
      ReasoningEffort.low,
      ReasoningEffort.medium,
      ReasoningEffort.high,
    ];
    const extended = [...core, ReasoningEffort.xhigh];
    const maximum = [...extended, ReasoningEffort.max];

    test(
      'numeric versions and routed snapshots expose exact enabled tiers',
      () {
        final cases = <String, List<ReasoningEffort>>{
          'gpt-5': [ReasoningEffort.minimal, ...core],
          'gpt-5-mini': [ReasoningEffort.minimal, ...core],
          'gpt-5.1': core,
          'gpt-5.2': extended,
          'gpt-5.4': extended,
          'gpt-5.5': extended,
          'gpt-5.6': maximum,
          'gpt-5.6-sol': maximum,
          'gpt-5-pro': [ReasoningEffort.high],
          'gpt-5.2-pro': [
            ReasoningEffort.medium,
            ReasoningEffort.high,
            ReasoningEffort.xhigh,
          ],
          'gpt-5.4-pro': [
            ReasoningEffort.medium,
            ReasoningEffort.high,
            ReasoningEffort.xhigh,
          ],
          'openai/gpt-5.2-codex': extended,
          'gpt-6-astra': maximum,
          'gateway/openai/gpt-6.1-sol': maximum,
          'GPT-6.1-TERRA-2026-10-27': maximum,
          'gpt-6-sol': maximum,
          'gpt-6-luna': maximum,
          'gpt-10.1-sol': maximum,
          'o1': core,
          'o3-mini': core,
          'openai/o4-mini-2025-04-16': core,
        };
        for (final entry in cases.entries) {
          expect(
            ReasoningProfile.supportedOpenAiLevels(entry.key),
            entry.value,
            reason: entry.key,
          );
          for (final requested in ReasoningEffort.values) {
            final effective = ReasoningProfile.coerce(entry.key, requested);
            expect(
              entry.value,
              contains(effective),
              reason: '${entry.key}: $requested',
            );
            if (entry.value.contains(requested)) expect(effective, requested);
          }
        }
        for (final unknown in [
          'generic',
          'gpt-4o',
          'vendor/gpt-6-router/model',
          'not-gpt-6.1-sol',
        ]) {
          expect(ReasoningProfile.supportedOpenAiLevels(unknown), isNull);
        }
      },
    );

    test(
      'minimal raises to low and unsupported maxima cap without losing xhigh/max',
      () {
        expect(
          ReasoningProfile.coerce('gpt-5.1', ReasoningEffort.minimal),
          ReasoningEffort.low,
        );
        expect(
          ReasoningProfile.coerce('gpt-5.4', ReasoningEffort.max),
          ReasoningEffort.xhigh,
        );
        expect(
          ReasoningProfile.coerce('gpt-5', ReasoningEffort.xhigh),
          ReasoningEffort.high,
        );
        expect(
          ReasoningProfile.coerce('o3', ReasoningEffort.minimal),
          ReasoningEffort.low,
        );
        expect(
          ReasoningProfile.coerce('o4-mini', ReasoningEffort.max),
          ReasoningEffort.high,
        );
        expect(
          ReasoningProfile.forOpenAiWire('gpt-6.1-sol', ReasoningEffort.max),
          ReasoningEffort.max,
        );
        expect(
          ReasoningProfile.forOpenAiWire('gpt-6-astra', ReasoningEffort.xhigh),
          ReasoningEffort.xhigh,
        );
        expect(
          ReasoningProfile.coerce('gemini-3.7-flash', ReasoningEffort.xhigh),
          ReasoningEffort.high,
        );
        expect(
          ReasoningProfile.coerce('deepseek-v4-pro', ReasoningEffort.xhigh),
          ReasoningEffort.high,
        );
        expect(
          ReasoningProfile.coerce('claude-opus-4-7', ReasoningEffort.xhigh),
          ReasoningEffort.high,
        );
      },
    );

    test(
      'effective defaults distinguish explicit off, mandatory reasoning and unknown',
      () {
        expect(
          ReasoningProfile.effectiveOpenAiMode('gpt-5', true, null),
          'medium',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode('gpt-5-pro', true, null),
          'high',
        );
        for (final model in ['gpt-5.1', 'gpt-5.2', 'gpt-5.4']) {
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, true, null),
            'none',
          );
          expect(
            ReasoningProfile.effectiveOpenAiMode(
              model,
              false,
              ReasoningEffort.high,
            ),
            'none',
          );
        }
        for (final model in ['gpt-5.5', 'gpt-5.6', 'gpt-5.6-sol']) {
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, true, null),
            'medium',
          );
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, false, null),
            'none',
          );
        }
        for (final model in ['gpt-6-astra', 'gateway/openai/gpt-6.1-sol']) {
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, true, null),
            'medium',
          );
          expect(
            ReasoningProfile.effectiveOpenAiMode(
              model,
              false,
              ReasoningEffort.max,
            ),
            'low',
          );
        }
        for (final model in ['gpt-6.1-terra', 'gpt-6-sol', 'gpt-6-luna']) {
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, true, null),
            'medium',
          );
          expect(
            ReasoningProfile.effectiveOpenAiMode(model, false, null),
            'none',
          );
        }
        expect(
          ReasoningProfile.effectiveOpenAiMode('gpt-5.2-pro', false, null),
          'medium',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode(
            'gpt-5.4',
            true,
            ReasoningEffort.max,
          ),
          'xhigh',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode('generic', true, null),
          'default',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode(
            'unknown-compatible-pro',
            true,
            null,
          ),
          'default',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode(
            'unknown-compatible-codex',
            true,
            null,
          ),
          'default',
        );
        expect(
          ReasoningProfile.effectiveOpenAiMode('generic', false, null),
          'none',
        );
      },
    );

    test(
      'sampling depends on effective mode rather than model-wide rejection',
      () {
        for (final model in [
          'gpt-5.1',
          'gpt-5.2',
          'gpt-5.4',
          'gpt-6.1-terra',
        ]) {
          expect(ReasoningProfile.allowsOpenAiSampling(model, 'none'), isTrue);
          for (final effort in ReasoningEffort.values) {
            expect(
              ReasoningProfile.allowsOpenAiSampling(model, effort.name),
              isFalse,
            );
          }
        }
        expect(
          ReasoningProfile.allowsOpenAiSampling('gpt-5', 'minimal'),
          isFalse,
        );
        expect(ReasoningProfile.allowsOpenAiSampling('o3', 'low'), isFalse);
        expect(
          ReasoningProfile.allowsOpenAiSampling('gpt-4o', 'default'),
          isTrue,
        );
        expect(
          ReasoningProfile.allowsOpenAiSampling(
            'unknown-compatible',
            'default',
          ),
          isTrue,
        );
      },
    );
  });
}
