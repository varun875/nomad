import 'package:llamadart/llamadart.dart';

import 'assistant_harness.dart';

/// Picks the tools offered on one chat turn.
///
/// A skill switch is a hard gate: a tool that is off is never added back by
/// the wording of the message. The wording only decides whether an enabled
/// tool is worth spending context on for this turn.
class ToolRouter {
  static const _memoryCues = [
    'remember',
    'my name',
    'i prefer',
    'i like',
    'i live',
    'my birthday',
    "don't forget",
    'dont forget',
    'always use',
  ];

  static const _searchCues = [
    'latest',
    'today',
    'news',
    'price',
    'weather',
    'score',
    'release',
    'who is',
    'current',
    '2025',
    '2026',
    'search',
    'look up',
    'http://',
    'https://',
  ];

  static const _casualCues = [
    'hello',
    'hi ',
    'hey',
    'thanks',
    'thank you',
    'rewrite',
    'poem',
    'joke',
  ];

  static const _phoneCues = [
    'open',
    'launch',
    'alarm',
    'timer',
    'remind',
    'call',
    'settings',
    'wifi',
    'wi-fi',
    'bluetooth',
    'flashlight',
    'volume',
    'calendar',
    'camera',
    'clock',
  ];

  static List<ToolDefinition> selectTools({
    required String userMessage,
    required String modelId,
    required bool isAndroid,
    required bool webSearchEnabled,
    required bool memoryEnabled,
    required bool phoneActionsEnabled,
    required List<ToolDefinition> available,
  }) {
    final budget = HarnessBudget.forModelId(modelId);
    final text = userMessage.toLowerCase();
    final byName = {for (final tool in available) tool.name: tool};
    final chosen = <ToolDefinition>[];

    void add(String name) {
      final tool = byName[name];
      if (tool == null) return;
      if (chosen.any((item) => item.name == name)) return;
      chosen.add(tool);
    }

    final explicitSearch = _containsAny(text, const ['search', 'look up']);
    final explicitMemory = _containsAny(text, _memoryCues);
    final explicitPhone = isAndroid && _containsAny(text, _phoneCues);

    if (explicitSearch && webSearchEnabled) add('web_search');
    if (explicitPhone && phoneActionsEnabled) add('phone_action');
    if (explicitMemory && memoryEnabled) add('save_memory');

    if (webSearchEnabled && _wantsSearch(text)) add('web_search');
    if (phoneActionsEnabled && isAndroid && _containsAny(text, _phoneCues)) {
      add('phone_action');
    }
    if (memoryEnabled && _wantsMemory(text, modelId)) add('save_memory');

    for (final tool in available) {
      if (tool.name == 'web_search' ||
          tool.name == 'phone_action' ||
          tool.name == 'save_memory') {
        continue;
      }
      chosen.add(tool);
    }

    if (chosen.length <= budget.maxToolsPerTurn) return chosen;
    return chosen.take(budget.maxToolsPerTurn).toList();
  }

  static bool _wantsSearch(String text) {
    if (_containsAny(text, _searchCues)) return true;
    if (_isCasual(text)) return false;
    // An enabled search switch still offers search for an ordinary question.
    // Casual greetings and rewrites stay local so a short phone context is
    // not spent on a tool the question does not need.
    return text.trim().split(RegExp(r'\s+')).length >= 4;
  }

  static bool _wantsMemory(String text, String modelId) {
    if (modelId != 'nomad-lite-qwen-3.5-0.8b') return true;
    return _containsAny(text, _memoryCues);
  }

  static bool _isCasual(String text) {
    final trimmed = text.trim();
    if (trimmed.length <= 12) return true;
    return _casualCues.any(
      (cue) => trimmed == cue.trim() || trimmed.startsWith(cue),
    );
  }

  static bool _containsAny(String text, List<String> cues) {
    return cues.any(text.contains);
  }
}
