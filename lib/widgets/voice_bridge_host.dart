import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../core/services/voice_bridge_service.dart';
import '../core/utils/test_mode.dart';

/// Invisible, app-lifetime WebView that hosts the local recorder page for
/// [VoiceBridgeService].
///
/// Mounted once (in `main.dart`'s MaterialApp builder) so the bridge stays
/// alive across all routes. Kept 1×1 and off-screen. It records the mic and
/// nothing else: the page is served from the app's own assets, loads no
/// remote script, and has no way to open a window.
class VoiceBridgeHost extends StatefulWidget {
  const VoiceBridgeHost({super.key});

  @override
  State<VoiceBridgeHost> createState() => _VoiceBridgeHostState();
}

class _VoiceBridgeHostState extends State<VoiceBridgeHost> {
  static final _settings = InAppWebViewSettings(
    javaScriptEnabled: true,
    // Let getUserMedia() capture the mic without a tap inside the page.
    mediaPlaybackRequiresUserGesture: false,
    allowsInlineMediaPlayback: true,
    iframeAllow: 'microphone; camera; autoplay',
    transparentBackground: true,
  );

  // The bridge is served over the loopback interface - a SECURE CONTEXT, required for
  // navigator.mediaDevices.getUserMedia (mic). The server itself is owned by the
  // app-lifetime [VoiceBridgeService] (on an ephemeral port) so it survives this
  // widget rebuilding/disposing and never collides across two app instances.
  bool _ready = false;

  // Shared WebView environment lives on VoiceBridgeService so it survives rebuilds.
  WebViewEnvironment? get _env => VoiceBridgeService.instance.env;

  @override
  void initState() {
    super.initState();
    // Nothing to bridge to under `flutter test`: there is no webview platform,
    // and booting anyway stood up a real localhost asset server with a periodic
    // timer that outlived the test. Guarded here rather than only in build,
    // because initState is where the side effects are.
    if (kTestMode) return;
    _boot();
  }

  Future<void> _boot() async {
    await VoiceBridgeService.instance.ensureEnv();
    await VoiceBridgeService.instance.ensureServer();
    if (mounted) setState(() => _ready = true);
  }

  @override
  void dispose() {
    // The asset server is app-lifetime (owned by VoiceBridgeService) - don't close it.
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // There is no webview platform under `flutter test`, and building one
    // throws, which took the app's boot smoke test down with it. The bridge is
    // pure platform plumbing with nothing to assert about, so it sits this out
    // rather than every widget test having to stub a browser.
    if (kTestMode) return const SizedBox.shrink();

    // A 1×1 in the very top-left corner - present but effectively invisible
    // (the bridge page is an empty, transparent document). It is kept ON-screen
    // rather than pushed off at negative coordinates on purpose: Android
    // suspends the mic capture of a WebView it considers off-screen, which was
    // cutting voice recordings off after a few seconds. A composited 1px surface
    // keeps getUserMedia/MediaRecorder running for the whole dump.
    return Positioned(
      left: 0,
      top: 0,
      width: 1,
      height: 1,
      child: IgnorePointer(
        child: !_ready
            ? const SizedBox.shrink()
            : InAppWebView(
                webViewEnvironment: _env,
                initialUrlRequest:
                    URLRequest(url: WebUri('http://localhost:${VoiceBridgeService.instance.serverPort}/bridge.html')),
                initialSettings: _settings,
                onWebViewCreated: VoiceBridgeService.instance.attachController,
                onPermissionRequest: (controller, request) async => PermissionResponse(
                  resources: request.resources,
                  action: PermissionResponseAction.GRANT,
                ),
                onConsoleMessage: (_, msg) => debugPrint('[voice:js] ${msg.message}'),
              ),
      ),
    );
  }
}
