import 'package:flutter_test/flutter_test.dart';
import 'package:nomad/core/utils/message_text.dart';

void main() {
  group('looksTruncated', () {
    test('is false for empty or complete text', () {
      expect(looksTruncated(''), isFalse);
      expect(looksTruncated('  '), isFalse);
      expect(looksTruncated('The answer is 42.'), isFalse);
      expect(looksTruncated('Hello'), isFalse);
    });

    test('detects trailing punctuation', () {
      expect(looksTruncated('word,'), isTrue);
      expect(looksTruncated('word:'), isTrue);
      expect(looksTruncated('word;'), isTrue);
    });

    test('detects trailing hyphen or em-dash', () {
      expect(looksTruncated('word-'), isTrue);
      expect(looksTruncated('word\u2014'), isTrue);
    });

    test('detects unclosed code fences', () {
      expect(looksTruncated('Here is the code:\n```\nvoid main'), isTrue);
    });

    test('is false for closed code fences', () {
      expect(looksTruncated('```\nvoid main() {}\n```'), isFalse);
    });
  });

  group('extractThinking', () {
    test('returns empty for plain text', () {
      expect(extractThinking('Just an answer.'), '');
      expect(extractThinking(''), '');
    });

    test('extracts legacy <think> blocks', () {
      expect(
        extractThinking('Before <think>inner reasoning</think> after'),
        'inner reasoning',
      );
    });

    test('extracts channel thought format and strips the label', () {
      expect(
        extractThinking('<|channel>thought my analysis<channel|>Answer'),
        'my analysis',
      );
    });

    test('extracts <|think|> up to the turn marker', () {
      expect(
        extractThinking('<|think|>\nstep-by-step reasoning<|turn>modelFinal'),
        'step-by-step reasoning',
      );
    });

    test('extracts <|think|> content to end of string when no turn marker', () {
      expect(extractThinking('<|think|>\nreasoning only'), 'reasoning only');
    });

    test('returns empty when thinking content is blank', () {
      expect(extractThinking('<think></think> answer'), '');
    });
  });

  group('stripThinkingTags', () {
    test('removes all supported reasoning formats and trims', () {
      final input =
          '<|think|>\nsteps<|turn>model<think>old</think>Final answer here.';
      expect(stripThinkingTags(input), 'Final answer here.');
    });

    test('removes channel thought blocks', () {
      expect(
        stripThinkingTags('<|channel>thought hidden<channel|>Visible reply'),
        'Visible reply',
      );
    });

    test('leaves plain text untouched', () {
      expect(stripThinkingTags('  just text  '), 'just text');
    });
  });

  group('text attachments', () {
    test('embeds a file fence and keeps the question visible', () {
      final message = composeUserMessage('What does this do?', [
        (name: 'main.dart', content: 'void main() {}'),
      ]);
      expect(visibleUserText(message), 'What does this do?');
      expect(attachedFileNames(message), ['main.dart']);
      expect(message, contains('```file:main.dart\nvoid main() {}\n```'));
    });

    test('a file with no question is still a message', () {
      final message = composeUserMessage('', [
        (name: 'notes.md', content: '# Hi'),
      ]);
      expect(visibleUserText(message), isEmpty);
      expect(attachedFileNames(message), ['notes.md']);
    });

    test('the file budget matches the history trim', () {
      expect(contextCharBudget(1536), 2957);
      expect(contextCharBudget(2500), 4813);
      expect(contextCharBudget(4096), 7885);
      expect(contextCharBudget(8192), 15770);
    });

    test('a long file is clipped to the shared context budget', () {
      final message = composeUserMessage(
        'Explain this',
        [
          (name: 'big.dart', content: 'a' * 20000),
          (name: 'also.dart', content: 'b' * 20000),
        ],
        maxChars: contextCharBudget(1536),
      );
      expect(visibleUserText(message), 'Explain this');
      expect(attachedFileNames(message), ['big.dart']);
      expect(message, contains('[truncated]'));
      expect(message.length, lessThan(4000));
    });
  });

  group('formatContextMeter', () {
    test('matches the chat badge', () {
      expect(
        formatContextMeter(
          tokPerSec: 14.2,
          usedTokens: 1100,
          contextLimit: 4000,
        ),
        '14.2 tok/s • 1.1k/4k',
      );
    });

    test('omits a half that is unknown', () {
      expect(
        formatContextMeter(tokPerSec: 0, usedTokens: 12, contextLimit: 2048),
        '12/2k',
      );
      expect(
        formatContextMeter(tokPerSec: 8, usedTokens: 0, contextLimit: 0),
        '8.0 tok/s',
      );
    });
  });
}
