import 'dart:async';
import 'dart:convert';

import 'package:llamadart/llamadart.dart';

/// One streamed piece of a harness turn. Tool status stays out of [AnswerToken].
sealed class HarnessEvent {
  const HarnessEvent();
}

class AnswerToken extends HarnessEvent {
  final String text;
  const AnswerToken(this.text);
}

class ThinkingToken extends HarnessEvent {
  final String text;
  const ThinkingToken(this.text);
}

class ToolStarted extends HarnessEvent {
  final String toolName;
  final String displayLabel;
  const ToolStarted({required this.toolName, required this.displayLabel});
}

class ToolFinished extends HarnessEvent {
  final String toolName;
  final String summary;
  final bool ok;
  const ToolFinished({
    required this.toolName,
    required this.summary,
    required this.ok,
  });
}

class HarnessError extends HarnessEvent {
  final String message;
  const HarnessError(this.message);
}

class ToolCallRequest {
  final String id;
  final String name;
  final String arguments;
  const ToolCallRequest({
    required this.id,
    required this.name,
    required this.arguments,
  });
}

sealed class SingleTurnEvent {
  const SingleTurnEvent();
}

class SingleTurnContentDelta extends SingleTurnEvent {
  final String text;
  const SingleTurnContentDelta(this.text);
}

class SingleTurnThinkingDelta extends SingleTurnEvent {
  final String text;
  const SingleTurnThinkingDelta(this.text);
}

class SingleTurnToolCalls extends SingleTurnEvent {
  final List<ToolCallRequest> calls;
  const SingleTurnToolCalls(this.calls);
}

class SingleTurnFailure extends SingleTurnEvent {
  final String message;
  const SingleTurnFailure(this.message);
}

/// Per-tier limits for the tool loop.
class HarnessBudget {
  final int maxSteps;
  final int maxToolResultChars;
  final int maxToolsPerTurn;
  final Duration toolTimeout;
  final int maxConsecutiveFailures;
  final bool stripToolsOnFinalStep;

  const HarnessBudget({
    required this.maxSteps,
    required this.maxToolResultChars,
    required this.maxToolsPerTurn,
    required this.toolTimeout,
    this.maxConsecutiveFailures = 2,
    this.stripToolsOnFinalStep = true,
  });

  factory HarnessBudget.forModelId(String modelId) {
    switch (modelId) {
      case 'nomad-lite-qwen-3.5-0.8b':
        return const HarnessBudget(
          maxSteps: 2,
          maxToolResultChars: 500,
          maxToolsPerTurn: 2,
          toolTimeout: Duration(seconds: 8),
        );
      case 'nomad-steady-lfm3-2b':
        return const HarnessBudget(
          maxSteps: 3,
          maxToolResultChars: 900,
          maxToolsPerTurn: 3,
          toolTimeout: Duration(seconds: 10),
        );
      case 'nomad-smart-nanbeige43-3b':
        return const HarnessBudget(
          maxSteps: 4,
          maxToolResultChars: 1400,
          maxToolsPerTurn: 4,
          toolTimeout: Duration(seconds: 12),
        );
      case 'nomad-pro-bonsai25-27b':
        return const HarnessBudget(
          maxSteps: 6,
          maxToolResultChars: 2400,
          maxToolsPerTurn: 6,
          toolTimeout: Duration(seconds: 15),
        );
      default:
        return const HarnessBudget(
          maxSteps: 3,
          maxToolResultChars: 900,
          maxToolsPerTurn: 3,
          toolTimeout: Duration(seconds: 10),
        );
    }
  }
}

/// One model call. The harness owns the multi-step loop around it.
abstract class SingleTurnInference {
  Future<void> beginChat({
    required String modelId,
    required String prompt,
    String? localPath,
    String? systemPrompt,
    List<Map<String, String>> history,
    int maxTokens,
    List<String>? imagePaths,
    List<String>? audioPaths,
    ThinkingBudget? thinkingBudget,
    List<ToolDefinition>? tools,
  });

  Stream<SingleTurnEvent> runSingleTurn({List<ToolDefinition>? tools});

  void recordAssistantToolCalls(List<ToolCallRequest> calls);

  void recordToolResult({
    required String id,
    required String name,
    required String result,
  });

  Future<void> endChat();

  Future<void> cancelGeneration();
}

/// Runs tools between model calls and emits prose separately from tool status.
class AssistantHarness {
  AssistantHarness(this._inference);

  final SingleTurnInference _inference;
  bool _cancelled = false;

  Future<void> cancel() async {
    _cancelled = true;
    await _inference.cancelGeneration();
  }

  Stream<HarnessEvent> run({
    required String modelId,
    required String prompt,
    required String userMessage,
    String? localPath,
    String? systemPrompt,
    List<Map<String, String>> history = const [],
    int maxTokens = 4096,
    List<String>? imagePaths,
    List<String>? audioPaths,
    ThinkingBudget? thinkingBudget,
    required List<ToolDefinition> tools,
  }) async* {
    _cancelled = false;
    final budget = HarnessBudget.forModelId(modelId);
    final offered = tools.take(budget.maxToolsPerTurn).toList();
    final byName = {for (final tool in offered) tool.name: tool};
    final seen = <String>{};
    var consecutiveFailures = 0;
    var forceFinal = offered.isEmpty;

    try {
      try {
        await _inference.beginChat(
          modelId: modelId,
          prompt: prompt,
          localPath: localPath,
          systemPrompt: systemPrompt,
          history: history,
          maxTokens: maxTokens,
          imagePaths: imagePaths,
          audioPaths: audioPaths,
          thinkingBudget: thinkingBudget,
          tools: offered,
        );
      } catch (error) {
        yield HarnessError(error.toString());
        return;
      }
      if (_cancelled) return;

      for (var step = 0; step < budget.maxSteps; step++) {
        if (_cancelled) return;
        final lastStep = step == budget.maxSteps - 1;
        final allowTools =
            !forceFinal &&
            offered.isNotEmpty &&
            consecutiveFailures < budget.maxConsecutiveFailures &&
            !(budget.stripToolsOnFinalStep && lastStep);

        List<ToolCallRequest> calls = const [];
        await for (final event in _inference.runSingleTurn(
          tools: allowTools ? offered : null,
        )) {
          if (_cancelled) return;
          if (event is SingleTurnContentDelta) {
            if (event.text.isNotEmpty) yield AnswerToken(event.text);
          } else if (event is SingleTurnThinkingDelta) {
            if (event.text.isNotEmpty) yield ThinkingToken(event.text);
          } else if (event is SingleTurnToolCalls) {
            calls = event.calls;
          } else if (event is SingleTurnFailure) {
            yield HarnessError(event.message);
            return;
          }
        }
        if (_cancelled) return;
        if (!allowTools || calls.isEmpty) return;

        _inference.recordAssistantToolCalls(calls);
        var duplicate = false;
        var stepFailed = false;

        for (final call in calls) {
          if (_cancelled) return;
          final label = 'Running ${call.name}';
          yield ToolStarted(toolName: call.name, displayLabel: label);

          final parsed = _parseArgs(call.arguments);
          if (parsed == null) {
            consecutiveFailures++;
            stepFailed = true;
            const summary = 'The tool arguments were not valid JSON.';
            yield ToolFinished(
              toolName: call.name,
              summary: summary,
              ok: false,
            );
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: 'Error: $summary',
            );
            continue;
          }

          final key = '${call.name}:${_canonicalJson(parsed)}';
          if (!seen.add(key)) {
            duplicate = true;
            const summary = 'Already retrieved this result.';
            yield ToolFinished(toolName: call.name, summary: summary, ok: true);
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: summary,
            );
            continue;
          }

          final tool = byName[call.name];
          if (tool == null) {
            consecutiveFailures++;
            stepFailed = true;
            final summary = 'Unknown tool: ${call.name}';
            yield ToolFinished(
              toolName: call.name,
              summary: summary,
              ok: false,
            );
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: 'Error: $summary',
            );
            continue;
          }

          try {
            final raw = await tool.invoke(parsed).timeout(budget.toolTimeout);
            if (_cancelled) return;
            final result = _compact(
              raw?.toString() ?? '(no output)',
              budget.maxToolResultChars,
            );
            consecutiveFailures = 0;
            yield ToolFinished(
              toolName: call.name,
              summary: _summary(result),
              ok: true,
            );
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: result,
            );
          } on TimeoutException {
            consecutiveFailures++;
            stepFailed = true;
            final summary = '${call.name} timed out.';
            yield ToolFinished(
              toolName: call.name,
              summary: summary,
              ok: false,
            );
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: 'Error: $summary',
            );
          } catch (error) {
            consecutiveFailures++;
            stepFailed = true;
            final summary = 'Error: $error';
            yield ToolFinished(
              toolName: call.name,
              summary: _summary(summary),
              ok: false,
            );
            _inference.recordToolResult(
              id: call.id,
              name: call.name,
              result: summary,
            );
          }
        }

        if (duplicate ||
            consecutiveFailures >= budget.maxConsecutiveFailures ||
            stepFailed && step == budget.maxSteps - 2) {
          forceFinal = true;
        }
      }

      if (_cancelled) return;
      // The step budget is spent. Ask once more with tools removed so the
      // user still gets a written answer.
      await for (final event in _inference.runSingleTurn(tools: null)) {
        if (_cancelled) return;
        if (event is SingleTurnContentDelta && event.text.isNotEmpty) {
          yield AnswerToken(event.text);
        } else if (event is SingleTurnFailure) {
          yield HarnessError(event.message);
          return;
        }
      }
    } finally {
      await _inference.endChat();
    }
  }

  static Map<String, dynamic>? _parseArgs(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
    } catch (_) {
      return null;
    }
  }

  static String _canonicalJson(Map<String, dynamic> args) {
    final keys = args.keys.toList()..sort();
    return jsonEncode({for (final key in keys) key: args[key]});
  }

  static String _compact(String result, int maxChars) {
    if (result.length <= maxChars) return result;
    return '${result.substring(0, maxChars)}\n... (truncated)';
  }

  static String _summary(String result) {
    final flat = result.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.length <= 80) return flat;
    return '${flat.substring(0, 80)}...';
  }
}
