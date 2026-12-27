import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:nomad/core/services/assistant_harness.dart';

class _FakeTurn implements SingleTurnInference {
  _FakeTurn(this.turns);

  final List<List<SingleTurnEvent>> turns;
  final recorded = <String>[];
  int turnIndex = 0;
  bool cancelled = false;
  List<ToolDefinition>? lastTools;

  @override
  Future<void> beginChat({
    required String modelId,
    required String prompt,
    String? localPath,
    String? systemPrompt,
    List<Map<String, String>> history = const [],
    int maxTokens = 4096,
    List<String>? imagePaths,
    List<String>? audioPaths,
    ThinkingBudget? thinkingBudget,
    List<ToolDefinition>? tools,
  }) async {}

  @override
  Stream<SingleTurnEvent> runSingleTurn({List<ToolDefinition>? tools}) async* {
    lastTools = tools;
    final events = turnIndex < turns.length
        ? turns[turnIndex]
        : const <SingleTurnEvent>[];
    turnIndex++;
    for (final event in events) {
      if (cancelled) return;
      yield event;
    }
  }

  @override
  void recordAssistantToolCalls(List<ToolCallRequest> calls) {
    recorded.add('calls:${calls.map((call) => call.name).join(',')}');
  }

  @override
  void recordToolResult({
    required String id,
    required String name,
    required String result,
  }) {
    recorded.add('result:$result');
  }

  @override
  Future<void> endChat() async {}

  @override
  Future<void> cancelGeneration() async {
    cancelled = true;
  }
}

ToolDefinition _tool(String name, Future<Object?> Function() run) {
  return ToolDefinition(
    name: name,
    description: name,
    parameters: const [],
    handler: (params) => run(),
  );
}

Future<List<HarnessEvent>> _collect(
  AssistantHarness harness, {
  List<ToolDefinition> tools = const [],
  String modelId = 'nomad-lite-qwen-3.5-0.8b',
}) {
  return harness
      .run(
        modelId: modelId,
        prompt: 'hello',
        userMessage: 'hello',
        tools: tools,
      )
      .toList();
}

void main() {
  test('a plain reply is prose only', () async {
    final fake = _FakeTurn([
      [const SingleTurnContentDelta('Hi there.')],
    ]);
    final events = await _collect(AssistantHarness(fake));
    expect(
      events.whereType<AnswerToken>().map((event) => event.text).join(),
      'Hi there.',
    );
    expect(events.whereType<ToolStarted>(), isEmpty);
  });

  test('a tool result stays out of the answer text', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(
            id: '1',
            name: 'web_search',
            arguments: '{"query":"nomad"}',
          ),
        ]),
      ],
      [const SingleTurnContentDelta('Nomad runs on the phone.')],
    ]);
    final events = await _collect(
      AssistantHarness(fake),
      tools: [_tool('web_search', () async => 'search hit')],
    );
    final answer = events
        .whereType<AnswerToken>()
        .map((event) => event.text)
        .join();
    expect(answer, 'Nomad runs on the phone.');
    expect(answer, isNot(contains('Running')));
    expect(answer, isNot(contains('search hit')));
    expect(events.whereType<ToolStarted>().single.toolName, 'web_search');
    expect(fake.recorded, contains('result:search hit'));
  });

  test('Lite stops offering tools on the last step', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(
            id: '1',
            name: 'web_search',
            arguments: '{"query":"a"}',
          ),
        ]),
      ],
      [const SingleTurnContentDelta('Done.')],
    ]);
    await _collect(
      AssistantHarness(fake),
      tools: [_tool('web_search', () async => 'hit')],
    );
    expect(fake.turnIndex, 2);
    expect(fake.lastTools, isNull);
  });

  test('a repeated tool call is not run twice', () async {
    var runs = 0;
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(
            id: '1',
            name: 'web_search',
            arguments: '{"query":"a"}',
          ),
        ]),
      ],
      [
        const SingleTurnToolCalls([
          ToolCallRequest(
            id: '2',
            name: 'web_search',
            arguments: '{"query":"a"}',
          ),
        ]),
      ],
      [const SingleTurnContentDelta('Same answer.')],
    ]);
    final events = await _collect(
      AssistantHarness(fake),
      tools: [
        _tool('web_search', () async {
          runs++;
          return 'hit';
        }),
      ],
      modelId: 'nomad-steady-lfm3-2b',
    );
    expect(runs, 1);
    expect(
      events.whereType<ToolFinished>().map((event) => event.summary),
      contains('Already retrieved this result.'),
    );
    expect(
      events.whereType<AnswerToken>().map((event) => event.text).join(),
      'Same answer.',
    );
  });

  test('broken tool JSON does not crash the turn', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(id: '1', name: 'web_search', arguments: '{'),
        ]),
      ],
      [const SingleTurnContentDelta('I could not search.')],
    ]);
    final events = await _collect(
      AssistantHarness(fake),
      tools: [_tool('web_search', () async => 'hit')],
    );
    expect(events.whereType<ToolFinished>().single.ok, isFalse);
    expect(fake.recorded.last, contains('not valid JSON'));
    expect(
      events.whereType<AnswerToken>().map((event) => event.text).join(),
      'I could not search.',
    );
  });

  test('two tool failures stop further tool rounds', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(id: '1', name: 'web_search', arguments: '{}'),
        ]),
      ],
      [
        const SingleTurnToolCalls([
          ToolCallRequest(
            id: '2',
            name: 'web_search',
            arguments: '{"query":"again"}',
          ),
        ]),
      ],
      [const SingleTurnContentDelta('Stopping.')],
    ]);
    await _collect(
      AssistantHarness(fake),
      tools: [_tool('web_search', () async => throw StateError('offline'))],
      modelId: 'nomad-steady-lfm3-2b',
    );
    expect(fake.lastTools, isNull);
  });

  test('Lite truncates a long tool result before the model sees it', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(id: '1', name: 'web_search', arguments: '{}'),
        ]),
      ],
      [const SingleTurnContentDelta('Short.')],
    ]);
    await _collect(
      AssistantHarness(fake),
      tools: [_tool('web_search', () async => 'x' * 5000)],
    );
    final result = fake.recorded.firstWhere(
      (line) => line.startsWith('result:'),
    );
    expect(result.length, lessThan(600));
    expect(result, contains('truncated'));
  });

  test('a slow tool times out', () async {
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(id: '1', name: 'web_search', arguments: '{}'),
        ]),
      ],
      [const SingleTurnContentDelta('Timed out.')],
    ]);
    final events = await _collect(
      AssistantHarness(fake),
      tools: [
        _tool(
          'web_search',
          () => Future.delayed(const Duration(seconds: 9), () => 'late'),
        ),
      ],
    );
    expect(
      events.whereType<ToolFinished>().single.summary,
      contains('timed out'),
    );
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('cancel stops a tool that is still running', () async {
    final started = Completer<void>();
    final fake = _FakeTurn([
      [
        const SingleTurnToolCalls([
          ToolCallRequest(id: '1', name: 'web_search', arguments: '{}'),
        ]),
      ],
      [const SingleTurnContentDelta('Should not appear.')],
    ]);
    final harness = AssistantHarness(fake);
    final events = <HarnessEvent>[];
    final done = harness
        .run(
          modelId: 'nomad-lite-qwen-3.5-0.8b',
          prompt: 'hello',
          userMessage: 'hello',
          tools: [
            _tool('web_search', () async {
              started.complete();
              await Future<void>.delayed(const Duration(seconds: 5));
              return 'late';
            }),
          ],
        )
        .listen(events.add)
        .asFuture<void>();
    await started.future;
    await harness.cancel();
    await done;
    expect(events.whereType<AnswerToken>(), isEmpty);
    expect(fake.turnIndex, 1);
  });
}
