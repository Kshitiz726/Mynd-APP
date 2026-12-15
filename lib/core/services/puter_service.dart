import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Voice-session lifecycle, surfaced to the talk UI for its orb animation.
enum PuterVoiceState { idle, listening, transcribing, thinking, speaking }

/// Voice plumbing for the coach: a local recorder page in a WebView, and the
/// device's own speech synthesizer.
///
/// The name is historical. This used to host Puter.js for chat, a model
/// picker and text to speech; all three are gone. Puter.js is no longer
/// loaded at all: an unauthenticated `txt2speech` call opens Puter's sign-in
/// window, which would have put a third-party account prompt in front of the
/// voice coach the first time a reviewer used it (Guideline 4.7, 5.1.1).
/// Replies are spoken by iOS (`AVSpeechSynthesizer` via flutter_tts), on
/// device, with no account and no network.
///
/// What is left of the WebView is a page served from the app's own assets
/// over loopback that records the microphone with `MediaRecorder` (a secure
/// context where getUserMedia works on every platform the app runs on) and
/// hands the bytes back; Dart sends them to Groq Whisper. The [PuterHost]
/// widget owns the `InAppWebView`, hands us the controller via
/// [attachController] and signals readiness.
class PuterService {
  PuterService._();
  static final PuterService instance = PuterService._();

  InAppWebViewController? _controller;
  final Completer<void> _ready = Completer<void>();
  Future<void> get ready => _ready.future;
  bool get isReady => _ready.isCompleted;

  // Shared WebView environment (Windows/WebView2). Created once so the bridge
  // keeps its session and storage across rebuilds.
  WebViewEnvironment? env;
  Future<void> ensureEnv() async {
    if (env != null || !Platform.isWindows) return;
    try {
      env = await WebViewEnvironment.create();
    } catch (e) {
      debugPrint('[puter] WebViewEnvironment.create failed: $e');
    }
  }

  // ── Local bridge server ──────────────────────────────────────────────────
  // The bridge HTML is served over a real loopback HTTP server (a SECURE
  // CONTEXT, so getUserMedia/mic works). We use dart:io's HttpServer on an
  // EPHEMERAL port instead of a fixed-port InAppLocalhostServer because the
  // latter is unreliable on Windows AND a fixed port collides when two app
  // instances run - both were the "refused to connect" error on the old
  // Connect screen.
  int? _serverPort;
  Completer<void>? _serverReady;

  /// The port the bridge HTML is served on (0 until [ensureServer] completes).
  int get serverPort => _serverPort ?? 0;

  /// Start the loopback asset server once. Safe to call repeatedly.
  Future<void> ensureServer() async {
    if (_serverReady != null) return _serverReady!.future;
    final ready = Completer<void>();
    _serverReady = ready;
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _serverPort = server.port;
      server.listen((req) async {
        try {
          var path = req.uri.path;
          if (path == '/' || path.isEmpty) path = '/bridge.html';
          final data = await rootBundle.load('assets/puter$path');
          final bytes =
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
          req.response
            ..statusCode = 200
            ..headers.contentType = _contentTypeFor(path)
            ..add(bytes);
          await req.response.close();
        } catch (_) {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });
      debugPrint('[puter] recorder page served on loopback port $_serverPort');
    } catch (e) {
      debugPrint('[puter] asset server bind failed: $e');
    } finally {
      if (!ready.isCompleted) ready.complete();
    }
  }

  ContentType _contentTypeFor(String path) {
    if (path.endsWith('.html')) return ContentType.html;
    if (path.endsWith('.js')) {
      return ContentType('application', 'javascript', charset: 'utf-8');
    }
    if (path.endsWith('.css')) {
      return ContentType('text', 'css', charset: 'utf-8');
    }
    return ContentType.binary;
  }

  // Voice
  final _voiceState = StreamController<PuterVoiceState>.broadcast();
  Stream<PuterVoiceState> get voiceState => _voiceState.stream;
  PuterVoiceState _state = PuterVoiceState.idle;
  PuterVoiceState get state => _state;

  // Speech output. Created on first use so nothing touches a platform channel
  // under `flutter test`, where there is no plugin to answer.
  FlutterTts? _tts;
  Completer<void>? _spoken;

  // Mic capture: the bridge records audio and hands the base64 clip back here;
  // Dart transcribes it with Groq Whisper. A live loudness stream drives the orb.
  Completer<String>? _audioCap;

  /// Resolves with null when the mic opened, or the browser's reason when it did
  /// not. Separate from [_audioCap] because a start failure arrives when no
  /// audio is pending.
  Completer<String?>? _recStart;
  final _levelCtrl = StreamController<double>.broadcast();
  Stream<double> get voiceLevel => _levelCtrl.stream;

  // ───────────────────────── Wiring (called by PuterHost) ─────────────────────

  void attachController(InAppWebViewController controller) {
    _controller = controller;
    controller
      ..addJavaScriptHandler(
          handlerName: 'onReady',
          callback: (args) {
            if (!_ready.isCompleted) _ready.complete();
            debugPrint('[puter] bridge ready');
          })
      ..addJavaScriptHandler(
          handlerName: 'onLog',
          callback: (args) {
            debugPrint('[puter:log] ${args.first}');
          })
      ..addJavaScriptHandler(
          handlerName: 'onError',
          callback: (args) {
            final d = args.first as Map;
            debugPrint('[puter] error: ${d['error'] ?? 'puter error'}');
          })
      ..addJavaScriptHandler(
          handlerName: 'onVoiceState',
          callback: (args) {
            final st = ((args.first as Map)['state'] ?? 'idle') as String;
            _emitState(switch (st) {
              'listening' => PuterVoiceState.listening,
              'transcribing' => PuterVoiceState.transcribing,
              'speaking' => PuterVoiceState.speaking,
              _ => PuterVoiceState.idle,
            });
          })
      ..addJavaScriptHandler(
          handlerName: 'onAudio',
          callback: (args) {
            final d = args.first as Map;
            final err = d['error'];
            if (err != null) debugPrint('[voice] recorder error: $err');
            _audioCap?.complete((d['b64'] ?? '') as String);
            _audioCap = null;
          })
      ..addJavaScriptHandler(
          handlerName: 'onRecStarted',
          callback: (args) {
            final d = args.first as Map;
            final ok = d['ok'] == true;
            if (!ok) debugPrint('[voice] mic open failed: ${d['error']}');
            if (_recStart?.isCompleted == false) {
              _recStart!.complete(ok ? null : '${d['error']}');
            }
          })
      ..addJavaScriptHandler(
          handlerName: 'onVoiceLevel',
          callback: (args) {
            final lvl = ((args.first as Map)['level'] ?? 0) as num;
            if (!_levelCtrl.isClosed) _levelCtrl.add(lvl.toDouble());
          });
  }

  void _emitState(PuterVoiceState s) {
    _state = s;
    if (!_voiceState.isClosed) _voiceState.add(s);
  }

  Future<void> _eval(String js) async {
    await ready;
    await _controller?.evaluateJavascript(source: js);
  }

  // ───────────────────────────── Voice API ─────────────────────────────────────

  /// Start capturing the mic in the bridge WebView (a secure localhost context
  /// where getUserMedia works). Loudness arrives on [voiceLevel] meanwhile.
  ///
  /// Waits for the recorder to confirm the mic actually opened, and throws with
  /// the browser's reason if it did not. Firing the JS and returning was the
  /// bug behind "it never listens": `_eval` succeeds as long as the script runs,
  /// so a refused getUserMedia still looked like a successful start, and the
  /// only symptom was an empty transcript a minute later.
  Future<void> startCapture() async {
    _recStart = Completer<String?>();
    final fut = _recStart!.future;
    await _eval('window.omRecStart();');
    final err = await fut.timeout(
      const Duration(seconds: 10),
      onTimeout: () => 'the recorder did not respond',
    );
    _recStart = null;
    if (err != null) throw StateError(err);
  }

  /// Stop capturing and resolve with the recorded audio bytes (empty on
  /// failure). The caller sends these to Groq Whisper to get text.
  Future<List<int>> stopCapture() async {
    _audioCap = Completer<String>();
    final fut = _audioCap!.future;
    await _eval('window.omRecStop();');
    final b64 = await fut.timeout(const Duration(seconds: 20), onTimeout: () {
      _audioCap = null;
      return '';
    });
    if (b64.isEmpty) return const [];
    try {
      return base64.decode(b64);
    } catch (_) {
      return const [];
    }
  }

  /// Abandon the current capture without returning audio.
  void cancelCapture() {
    _audioCap = null;
    _eval('window.omRecCancel();');
  }

  Future<FlutterTts> _speech() async {
    final existing = _tts;
    if (existing != null) return existing;
    final tts = FlutterTts();
    // Playback category so the reply is audible with the ring switch on
    // silent, the way a voice call is; ducking rather than stopping whatever
    // else is playing, since the focus music may be on.
    await tts.setSharedInstance(true);
    await tts.setIosAudioCategory(
      IosTextToSpeechAudioCategory.playback,
      [IosTextToSpeechAudioCategoryOptions.duckOthers],
    );
    await tts.setLanguage('en-US');
    await tts.setSpeechRate(0.5);
    void done() {
      _emitState(PuterVoiceState.idle);
      final c = _spoken;
      _spoken = null;
      if (c != null && !c.isCompleted) c.complete();
    }
    tts.setCompletionHandler(done);
    tts.setCancelHandler(done);
    tts.setErrorHandler((msg) {
      debugPrint('[voice] speech failed: $msg');
      done();
    });
    _tts = tts;
    return tts;
  }

  /// Speaks [text] aloud on the device; resolves when playback ends.
  Future<void> speak(String text) async {
    final c = Completer<void>();
    _spoken = c;
    _emitState(PuterVoiceState.speaking);
    try {
      final tts = await _speech();
      await tts.speak(text);
    } catch (e) {
      debugPrint('[voice] speak failed: $e');
      _emitState(PuterVoiceState.idle);
      if (!c.isCompleted) c.complete();
      _spoken = null;
      return;
    }
    return c.future.timeout(const Duration(seconds: 90), onTimeout: () {
      _spoken = null;
      _emitState(PuterVoiceState.idle);
    });
  }

  void stopSpeaking() {
    final c = _spoken;
    _spoken = null;
    if (c != null && !c.isCompleted) c.complete();
    _emitState(PuterVoiceState.idle);
    unawaited(_tts?.stop());
  }

  void resetVoice() => _emitState(PuterVoiceState.idle);
}
