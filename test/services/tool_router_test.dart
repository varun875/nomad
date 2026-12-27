import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:nomad/core/services/memory_service.dart';
import 'package:nomad/core/services/search_service.dart';
import 'package:nomad/core/services/tool_router.dart';

void main() {
  final search = SearchService.webSearchTool;
  final memory = MemoryService.saveMemoryTool;
  final phone = ToolDefinition(
    name: 'phone_action',
    description: 'phone',
    parameters: const [],
    handler: (params) async => 'ok',
  );

  test('desktop does not offer phone actions', () {
    final tools = ToolRouter.selectTools(
      userMessage: 'open the clock app',
      modelId: 'nomad-steady-lfm3-2b',
      isAndroid: false,
      webSearchEnabled: false,
      memoryEnabled: false,
      phoneActionsEnabled: true,
      available: [phone],
    );
    expect(tools, isEmpty);
  });

  test('search stays off when the search switch is off', () {
    final tools = ToolRouter.selectTools(
      userMessage: 'search for today weather',
      modelId: 'nomad-steady-lfm3-2b',
      isAndroid: true,
      webSearchEnabled: false,
      memoryEnabled: false,
      phoneActionsEnabled: false,
      available: [search],
    );
    expect(tools, isEmpty);
  });

  test('Lite keeps a greeting local and offers memory for a remember cue', () {
    final greeting = ToolRouter.selectTools(
      userMessage: 'hello',
      modelId: 'nomad-lite-qwen-3.5-0.8b',
      isAndroid: true,
      webSearchEnabled: true,
      memoryEnabled: true,
      phoneActionsEnabled: false,
      available: [search, memory],
    );
    expect(greeting.map((tool) => tool.name), isEmpty);

    final remember = ToolRouter.selectTools(
      userMessage: 'remember that my name is Sam',
      modelId: 'nomad-lite-qwen-3.5-0.8b',
      isAndroid: true,
      webSearchEnabled: true,
      memoryEnabled: true,
      phoneActionsEnabled: false,
      available: [search, memory],
    );
    expect(remember.map((tool) => tool.name), contains('save_memory'));
  });

  test('Lite caps the offered tools at two', () {
    final tools = ToolRouter.selectTools(
      userMessage: 'search today and open settings and remember my name',
      modelId: 'nomad-lite-qwen-3.5-0.8b',
      isAndroid: true,
      webSearchEnabled: true,
      memoryEnabled: true,
      phoneActionsEnabled: true,
      available: [search, phone, memory],
    );
    expect(tools, hasLength(2));
    expect(tools.map((tool) => tool.name), ['web_search', 'phone_action']);
  });
}
