// Pure helpers for inspecting/normalizing model output text.
//
// Extracted from the chat screen so they can be unit-tested without a widget
// tree.

final _channelRegex = RegExp(
  r'<\|channel>([\s\S]*?)<channel\|>',
  dotAll: true,
);
final _thinkRegex = RegExp(
  r'<\|think\|>\s*\n?([\s\S]*?)(?:<\|turn>model|$)',
  dotAll: true,
);
final _legacyThinkRegex = RegExp(r'<think>([\s\S]*?)</think>', dotAll: true);

/// Extract the model's "thinking" text from the supported reasoning formats
/// (`<|channel>thought ... <channel|>`, `<|think|> ...`, `<think> ... </think>`).
/// Returns an empty string when no thinking content is present.
String extractThinking(String text) {
  final channelMatch = _channelRegex.firstMatch(text);
  if (channelMatch != null) {
    var content = channelMatch.group(1)!.trim();
    if (content.startsWith('thought')) {
      content = content.substring('thought'.length).trim();
    }
    if (content.isNotEmpty) return content;
  }

  final thinkMatch = _thinkRegex.firstMatch(text);
  if (thinkMatch != null) {
    final content = thinkMatch.group(1)!.trim();
    if (content.isNotEmpty) return content;
  }

  final legacyMatch = _legacyThinkRegex.firstMatch(text);
  if (legacyMatch != null) return legacyMatch.group(1)!.trim();

  return '';
}

final _stripChannelRegex = RegExp(r'<\|channel>[\s\S]*?<channel\|>', dotAll: true);
final _stripThinkRegex = RegExp(r'<\|think\|>\s*\n?[\s\S]*?(?:<\|turn>model|$)', dotAll: true);
final _stripLegacyThinkRegex = RegExp(r'<think>[\s\S]*?</think>', dotAll: true);

/// Remove thinking-tag wrappers, leaving only the visible reply text.
String stripThinkingTags(String text) {
  if (!text.contains('<')) return text.trim();
  return text
      .replaceAll(_stripChannelRegex, '')
      .replaceAll(_stripThinkRegex, '')
      .replaceAll(_stripLegacyThinkRegex, '')
      .trim();
}

/// Heuristic for whether a streamed reply looks like it was cut off mid-token
/// (trailing punctuation/hyphen or an unclosed code fence). Used to trigger a
/// follow-up generation pass.
bool looksTruncated(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return false;
  }
  if (trimmed.endsWith(',') ||
      trimmed.endsWith(':') ||
      trimmed.endsWith(';')) {
    return true;
  }
  if (trimmed.endsWith('-') || trimmed.endsWith('\u2014')) {
    return true;
  }
  if (trimmed.contains('```') && trimmed.split('```').length.isEven) {
    return true;
  }
  return false;
}

final _attachedFilePattern = RegExp(
  r'```file:([^\n\r]+)\n([\s\S]*?)```',
);

/// Character budget for one prompt slice: 55% of the context window at
/// Nomad's 3.5 chars/token estimate. Same rule as history trimming.
int contextCharBudget(int contextSize) {
  if (contextSize <= 0) return 0;
  return (contextSize * 3.5 * 0.55).round();
}

/// Shorten [content] so it fits [maxChars], keeping a truncation marker
/// inside the budget when there is room for it.
String clipToCharBudget(String content, int maxChars) {
  const marker = '\n\n[truncated]';
  if (maxChars <= 0) return '';
  if (content.length <= maxChars) return content;
  if (maxChars <= marker.length) return content.substring(0, maxChars);
  return '${content.substring(0, maxChars - marker.length)}$marker';
}

/// Fold plain-text attachments into the user message the model actually sees.
/// Each file is a fenced block tagged `file:<name>` so the chat bubble can
/// show the name without dumping the body.
///
/// [maxChars] is the shared budget for every file body. Later files are
/// dropped once that budget is spent, so a 4 GB phone (1,536 context) cannot
/// send a laptop-sized attachment.
String composeUserMessage(
  String question,
  Iterable<({String name, String content})> files, {
  int? maxChars,
}) {
  var remaining = maxChars;
  final blocks = <String>[];
  for (final file in files) {
    if (file.content.isEmpty) continue;
    var body = file.content.replaceAll('```', '` ` `');
    if (remaining != null) {
      if (remaining <= 0) break;
      body = clipToCharBudget(body, remaining);
      if (body.isEmpty) continue;
      remaining -= body.length;
    }
    blocks.add('```file:${file.name}\n$body\n```');
  }
  if (blocks.isEmpty) return question.trim();
  final body = blocks.join('\n\n');
  final trimmed = question.trim();
  return trimmed.isEmpty ? body : '$trimmed\n\n$body';
}

/// User-visible question, with attached-file fences removed.
String visibleUserText(String text) {
  return text.replaceAll(_attachedFilePattern, '').trim();
}

/// Filenames embedded by [composeUserMessage], in order.
List<String> attachedFileNames(String text) {
  return [
    for (final match in _attachedFilePattern.allMatches(text))
      match.group(1)!.trim(),
  ];
}

/// `14.2 tok/s • 1.1k/4k`. Either half is omitted when it is unknown.
String formatContextMeter({
  required double tokPerSec,
  required int usedTokens,
  required int contextLimit,
}) {
  final parts = <String>[];
  if (tokPerSec > 0) {
    parts.add('${tokPerSec.toStringAsFixed(1)} tok/s');
  }
  if (contextLimit > 0) {
    parts.add(
      '${compactTokenCount(usedTokens)}/${compactTokenCount(contextLimit)}',
    );
  }
  return parts.join(' • ');
}

/// 900 -> `900`, 1100 -> `1.1k`, 4000 -> `4k`.
String compactTokenCount(int count) {
  if (count < 1000) return '$count';
  final thousands = count / 1000;
  final nearest = thousands.roundToDouble();
  if ((thousands - nearest).abs() < 0.05 || thousands >= 10) {
    return '${nearest.round()}k';
  }
  return '${thousands.toStringAsFixed(1)}k';
}
