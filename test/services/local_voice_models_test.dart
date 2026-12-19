import 'package:flutter_test/flutter_test.dart';
import 'package:nomad/core/services/local_voice_models.dart';

void main() {
  test('British locales use Kokoro Emma and everything else uses af', () {
    expect(kokoroSpeakerForLocale('en-GB'), 7);
    expect(kokoroSpeakerForLocale('en_GB'), 7);
    expect(kokoroSpeakerForLocale('en-UK'), 7);
    expect(kokoroSpeakerForLocale('en-US'), 0);
    expect(kokoroSpeakerForLocale('en-IN'), 0);
    expect(kokoroSpeakerForLocale('hi-IN'), 0);
  });
}
