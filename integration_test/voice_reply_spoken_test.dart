import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:ourmynd/core/services/voice_bridge_service.dart';

/// The one thing widget tests cannot prove: that a coach reply is actually
/// spoken by the device, end to end, with no account prompt in the way.
///
/// Run on a booted simulator or a phone:
///   flutter test integration_test/voice_reply_spoken_test.dart -d <device>
///
/// The service completes speak() only when the synthesizer reports the
/// utterance finished, so the elapsed time is the evidence: a sentence this
/// long cannot have been "spoken" in under a second, and a failure path
/// (no synthesizer, an error, a prompt) completes immediately.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a coach reply is spoken on the device, no sign-in', (tester) async {
    final svc = VoiceBridgeService.instance;
    final seen = <VoiceState>[];
    final sub = svc.voiceState.listen(seen.add);
    final sw = Stopwatch()..start();
    await svc.speak(
      'Hello. This is OurMynd build twenty eight, speaking on the device.',
    );
    sw.stop();
    await sub.cancel();
    // ignore: avoid_print
    print('[voice-check] spoken in ${sw.elapsed.inMilliseconds} ms, states: $seen');
    expect(seen, contains(VoiceState.speaking));
    expect(svc.state, VoiceState.idle);
    expect(sw.elapsed, greaterThan(const Duration(seconds: 1)));
    expect(sw.elapsed, lessThan(const Duration(seconds: 60)));
  });

  testWidgets('the voice bridge page loads nothing from the network', (tester) async {
    final html = await rootBundle.loadString('assets/voice_bridge/bridge.html');
    expect(html.toLowerCase().contains('puter'), isFalse);
    expect(RegExp(r'<script[^>]+src\s*=\s*"https?://').hasMatch(html), isFalse);
    expect(html.contains('window.open'), isFalse);
  });
}
