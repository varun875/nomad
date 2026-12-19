import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

const _maxRequestBodyBytes = 2 * 1024 * 1024;

const _modelNames = <String, String>{
  'nomad-lite-qwen-3.5-0.8b': 'Nomad Lite',
  'nomad-steady-lfm3-2b': 'Nomad Steady',
  'nomad-smart-nanbeige43-3b': 'Nomad Smart',
  'nomad-pro-bonsai25-27b': 'Nomad Pro',
};

Future<void> main(List<String> args) async {
  final options = _parseArgs(args);
  final host = options['host'] ?? '127.0.0.1';
  final port = int.tryParse(options['port'] ?? '8787') ?? 8787;

  // Auth is required even on localhost: any local process - or any website via
  // the user's browser - can otherwise POST to the server and drive the model.
  final apiKey = Platform.environment['NOMAD_API_KEY'];
  if (apiKey == null || apiKey.isEmpty) {
    stderr.writeln(
        'Set NOMAD_API_KEY before starting the server. Without it any local '
        'process, or any website open in the browser, could call the model.');
    exitCode = 2;
    return;
  }

  // Optional browser origin allowed to make cross-origin requests. When unset
  // no Access-Control-Allow-* headers are sent, so browsers block cross-origin
  // calls to the API (non-browser clients are unaffected).
  final allowedOrigin = Platform.environment['NOMAD_ALLOWED_ORIGIN'];

  final modelDir = Directory(options['models-dir'] ?? _defaultModelsDirectory());
  await modelDir.create(recursive: true);
  final server = await HttpServer.bind(host, port);
  stdout.writeln(
      'Nomad Code API listening at http://${server.address.address}:${server.port}/v1');
  stdout.writeln('Models directory: ${modelDir.path}');
  await stdout.flush();
  final signals = <StreamSubscription<ProcessSignal>>[];
  // sigterm is not supported on Windows; subscribing to it kills the process.
  final signalsToWatch = Platform.isWindows
      ? [ProcessSignal.sigint]
      : [ProcessSignal.sigint, ProcessSignal.sigterm];
  for (final signal in signalsToWatch) {
    try {
      signals.add(signal.watch().listen((_) {
        server.close();
      }));
    } catch (error) {
      stderr.writeln('Ignoring unsupported process signal: $error');
    }
  }
  var inflight = 0;
  final drained = <Completer<void>>[];
  void track(Future<void> task) {
    inflight++;
    unawaited(task.catchError((Object _) {}).whenComplete(() {
      inflight--;
      if (inflight == 0) {
        for (final waiter in drained) {
          if (!waiter.isCompleted) waiter.complete();
        }
        drained.clear();
      }
    }));
  }

  Future<void> waitDrained() {
    if (inflight == 0) return Future<void>.value();
    final waiter = Completer<void>();
    drained.add(waiter);
    return waiter.future;
  }

  await for (final request in server) {
    // A disconnect can fail response.done before close() is awaited.
    request.response.done.ignore();
    // Health and model listing stay responsive while a completion runs.
    // Only chat completions take the single-flight lock, inside _serveRequest.
    track(_serveRequest(request, modelDir, apiKey, allowedOrigin));
  }
  await waitDrained();
  for (final subscription in signals) {
    await subscription.cancel();
  }
  await _releaseResident();
}

Map<String, String> _parseArgs(List<String> args) {
  final result = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg.startsWith('--') && i + 1 < args.length) {
      result[arg.substring(2)] = args[++i];
    }
  }
  return result;
}

String _defaultModelsDirectory() {
  final home = Platform.isWindows
      ? (Platform.environment['USERPROFILE'] ?? '.')
      : (Platform.environment['HOME'] ?? '.');
  return '$home${Platform.pathSeparator}Documents${Platform.pathSeparator}Nomad${Platform.pathSeparator}models';
}

Future<List<_AvailableModel>> _availableModels(Directory dir) async {
  final result = <_AvailableModel>[];
  for (final entry in _modelNames.entries) {
    final filename = '${entry.key}.gguf';
    var file = File('${dir.path}${Platform.pathSeparator}$filename');
    // Existing app installs used Documents/models before the shared folder was
    // introduced. Continue to discover those downloads without moving them.
    if (!await file.exists()) {
      final legacy = File('${dir.parent.parent.path}${Platform.pathSeparator}models${Platform.pathSeparator}$filename');
      if (await legacy.exists()) file = legacy;
    }
    if (await file.exists()) result.add(_AvailableModel(entry.key, entry.value, file.path));
  }
  return result;
}

/// Compares two strings without early-exiting on the first differing byte, so
/// the API key cannot be recovered via response timing.
bool _constantTimeEquals(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  if (x.length != y.length) return false;
  var diff = 0;
  for (var i = 0; i < x.length; i++) {
    diff |= x[i] ^ y[i];
  }
  return diff == 0;
}

Future<void> _chatFlight = Future<void>.value();

class _RequestTooLarge implements Exception {
  const _RequestTooLarge();
}

/// One native context is shared, so chat completions run one at a time.
/// Auth, /health, and /v1/models do not take this lock.
Future<void> _withChatLock(Future<void> Function() action) {
  final previous = _chatFlight.catchError((Object _) {});
  final gate = Completer<void>();
  _chatFlight = gate.future;
  return previous.then((_) => action()).whenComplete(gate.complete);
}

Future<void> _serveRequest(HttpRequest request, Directory modelDir,
    String apiKey, String? allowedOrigin) {
  return _guard(
      request, () => _handle(request, modelDir, apiKey, allowedOrigin));
}

Future<void> _guard(HttpRequest request, Future<void> Function() handle) async {
  try {
    await handle();
  } catch (error) {
    stderr.writeln('Request failed: $error');
    try {
      await _error(request.response, HttpStatus.internalServerError,
          'Internal server error.');
    } catch (_) {
      // Headers may already be sent, or the client may be disconnected.
      try {
        await request.response.close();
      } catch (_) {}
    }
  }
}

Future<Uint8List> _readCappedBody(
  HttpRequest request,
  void Function(Future<void> Function() cancel) onCancel,
) {
  final builder = BytesBuilder(copy: false);
  var received = 0;
  final done = Completer<Uint8List>();
  // Subscribing is required. Dart withholds the response until the request
  // body is drained when nothing is listening, so a content-length check that
  // never touches the stream waits forever for the rest of a huge upload.
  late final StreamSubscription<Uint8List> sub;
  sub = request.listen(
    (chunk) {
      received += chunk.length;
      if (received > _maxRequestBodyBytes) {
        if (!done.isCompleted) {
          done.completeError(const _RequestTooLarge());
        }
        return;
      }
      builder.add(chunk);
    },
    onError: (Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    },
    onDone: () {
      if (!done.isCompleted) done.complete(builder.takeBytes());
    },
    cancelOnError: true,
  );
  onCancel(sub.cancel);
  if (!done.isCompleted && request.contentLength > _maxRequestBodyBytes) {
    done.completeError(const _RequestTooLarge());
  }
  if (done.isCompleted) sub.pause();
  return done.future;
}

Future<void> _handle(HttpRequest request, Directory modelDir, String apiKey,
    String? allowedOrigin) async {
  request.response.headers
      .set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');

  // Only echo CORS headers for the single configured origin. Defaults to none,
  // so a random website cannot read responses from (or drive) the server.
  final origin = request.headers.value('origin');
  if (allowedOrigin != null &&
      allowedOrigin.isNotEmpty &&
      origin != null &&
      origin == allowedOrigin) {
    request.response.headers
      ..set('access-control-allow-origin', allowedOrigin)
      ..set('access-control-allow-headers', 'Authorization, Content-Type')
      ..set('access-control-allow-methods', 'GET, POST, OPTIONS')
      ..set('vary', 'Origin');
  }

  if (request.method == 'OPTIONS') {
    request.response.statusCode = HttpStatus.noContent;
    await request.response.close();
    return;
  }

  // Health is the only unauthenticated endpoint; everything else requires the
  // bearer token, including requests from localhost.
  if (request.uri.path != '/health') {
    final authorization = request.headers.value(HttpHeaders.authorizationHeader);
    if (authorization == null ||
        !_constantTimeEquals(authorization, 'Bearer $apiKey')) {
      await _error(request.response, HttpStatus.unauthorized, 'Invalid API key.');
      return;
    }
  }

  if (request.uri.path == '/health' && request.method == 'GET') {
    request.response.write(jsonEncode({'status': 'ok'}));
  } else if (request.uri.path == '/v1/models' && request.method == 'GET') {
    final models = await _availableModels(modelDir);
    request.response.write(jsonEncode({
      'object': 'list',
      'data': [for (final model in models) {'id': model.id, 'object': 'model', 'created': 0, 'owned_by': 'nomad', 'name': model.name}],
    }));
  } else if (request.uri.path == '/v1/chat/completions' && request.method == 'POST') {
    await _withChatLock(() => _chatCompletion(request, modelDir));
  } else {
    await _error(request.response, HttpStatus.notFound, 'Unknown endpoint.');
    return;
  }
  await request.response.close();
}

Future<void> _chatCompletion(HttpRequest request, Directory modelDir) async {
  final Map<String, dynamic> json;
  Future<void> Function()? releaseBody;
  try {
    // Decode after draining the body so invalid UTF-8 cannot cancel the socket.
    // Stop once the body passes 2 MB instead of buffering without a limit.
    // The body subscription stays open until the status line is written;
    // cancelling it first drops the socket and the client never sees 413.
    final body = await _readCappedBody(request, (cancel) => releaseBody = cancel);
    final decoded = jsonDecode(utf8.decode(body));
    if (decoded is! Map<String, dynamic>) throw const FormatException();
    json = decoded;
  } on _RequestTooLarge {
    await _error(request.response, HttpStatus.requestEntityTooLarge,
        'Request body exceeds 2 MB.');
    // Drop the unread upload only after the 413 has been written. Cancelling
    // the body earlier closes the socket and the status never leaves.
    await releaseBody?.call();
    return;
  } on FormatException {
    await _error(request.response, HttpStatus.badRequest, 'Request body must be a JSON object.');
    return;
  }
  final modelId = json['model'];
  if (modelId is! String || modelId.trim().isEmpty) {
    await _error(request.response, HttpStatus.badRequest, 'model must be a non-empty string.');
    return;
  }
  final rawMessages = json['messages'];
  if (rawMessages is! List || rawMessages.isEmpty) {
    await _error(request.response, HttpStatus.badRequest, 'messages must be a non-empty array.');
    return;
  }
  final messages = <LlamaChatMessage>[];
  try {
    for (final raw in rawMessages) {
      final message = raw as Map<String, dynamic>;
      final role = LlamaChatRole.values.byName(message['role'] as String);
      messages.add(LlamaChatMessage.fromText(
        role: role,
        text: _textContent(message['content']),
      ));
    }
  } catch (error) {
    // Log the detail server-side; do not return parser internals to clients.
    stderr.writeln('Invalid messages payload: $error');
    await _error(request.response, HttpStatus.badRequest, 'Invalid messages array.');
    return;
  }

  final temperature = json['temperature'] ?? 0.7;
  if (temperature is! num || !temperature.isFinite) {
    await _error(request.response, HttpStatus.badRequest, 'temperature must be a finite number.');
    return;
  }
  final maxTokens = json['max_tokens'] ?? 2048;
  if (maxTokens is! num || !maxTokens.isFinite ||
      maxTokens <= 0 || maxTokens.toInt() != maxTokens) {
    await _error(request.response, HttpStatus.badRequest, 'max_tokens must be a positive integer.');
    return;
  }
  final stop = json['stop'] ?? const <String>[];
  if (stop is! String &&
      (stop is! List || stop.any((value) => value is! String))) {
    await _error(request.response, HttpStatus.badRequest, 'stop must be a string or an array of strings.');
    return;
  }
  final stream = json['stream'] ?? false;
  if (stream is! bool) {
    await _error(request.response, HttpStatus.badRequest, 'stream must be a boolean.');
    return;
  }
  final params = GenerationParams(
    temp: temperature.toDouble(),
    maxTokens: maxTokens.toInt(),
    stopSequences: stop is String ? [stop] : List<String>.from(stop as List),
  );

  final available = await _availableModels(modelDir);
  _AvailableModel? model;
  for (final candidate in available) {
    if (candidate.id == modelId) {
      model = candidate;
      break;
    }
  }
  if (model == null) {
    await _error(request.response, HttpStatus.notFound, 'Model is not available. Check GET /v1/models.');
    return;
  }

  var responseStarted = false;
  try {
    final engine = await _engineFor(model);
    final id = 'chatcmpl-${DateTime.now().millisecondsSinceEpoch}';
    final created = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (stream) {
      request.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream; charset=utf-8');
      request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      responseStarted = true;
      await for (final chunk in engine.create(messages, params: params)) {
        final text = chunk.choices.isEmpty ? null : chunk.choices.first.delta.content;
        if (text == null || text.isEmpty) continue;
        request.response.write('data: ${jsonEncode({'id': id, 'object': 'chat.completion.chunk', 'created': created, 'model': model.id, 'choices': [{'index': 0, 'delta': {'content': text}, 'finish_reason': null}]})}\n\n');
        await request.response.flush();
      }
      request.response.write('data: ${jsonEncode({'id': id, 'object': 'chat.completion.chunk', 'created': created, 'model': model.id, 'choices': [{'index': 0, 'delta': {}, 'finish_reason': 'stop'}]})}\n\ndata: [DONE]\n\n');
    } else {
      final output = StringBuffer();
      await for (final chunk in engine.create(messages, params: params)) {
        if (chunk.choices.isNotEmpty) output.write(chunk.choices.first.delta.content ?? '');
      }
      request.response.write(jsonEncode({'id': id, 'object': 'chat.completion', 'created': created, 'model': model.id, 'choices': [{'index': 0, 'message': {'role': 'assistant', 'content': output.toString()}, 'finish_reason': 'stop'}]}));
    }
  } catch (error) {
    // Keep internal paths / native error text out of client responses.
    stderr.writeln('Inference failed: $error');
    if (!responseStarted) {
      await _error(request.response, HttpStatus.internalServerError, 'Inference failed.');
    }
  }
}

/// Same steps the desktop app uses. Phones pick a smaller window; this server
/// only runs where that memory is available.
int _desktopContextSize(int fileSizeMB) {
  if (fileSizeMB < 300) return 4096;
  if (fileSizeMB < 1000) return 6144;
  return 8192;
}

LlamaEngine? _residentEngine;
String? _residentModelId;

Future<void> _releaseResident() async {
  final engine = _residentEngine;
  _residentEngine = null;
  _residentModelId = null;
  if (engine == null) return;
  try {
    await engine.dispose();
  } catch (error) {
    stderr.writeln('Failed to release the loaded model: $error');
  }
}

Future<LlamaEngine> _engineFor(_AvailableModel model) async {
  final resident = _residentEngine;
  if (resident != null && _residentModelId == model.id) return resident;
  // Drop the previous model before the next load. Two large GGUFs must not
  // be resident at the same time.
  await _releaseResident();
  final engine = LlamaEngine(LlamaBackend());
  try {
    final bytes = await File(model.path).length();
    final contextSize = _desktopContextSize(bytes ~/ (1024 * 1024));
    await engine.setModel(
      LlamaModel(ModelSource.path(model.path)),
      params: ModelParams(contextSize: contextSize),
    );
    _residentEngine = engine;
    _residentModelId = model.id;
    stdout.writeln('Loaded ${model.id} with context $contextSize.');
    return engine;
  } catch (_) {
    try {
      await engine.dispose();
    } catch (_) {}
    rethrow;
  }
}

/// A string, or a list of `{type: text, text: ...}` parts. Images and tools
/// are rejected so a client does not silently drop them.
String _textContent(Object? content) {
  if (content is String) return content;
  if (content is! List || content.isEmpty) {
    throw const FormatException('Only text message content is supported currently.');
  }
  final parts = <String>[];
  for (final raw in content) {
    if (raw is! Map) {
      throw const FormatException('Only text message content is supported currently.');
    }
    if (raw['type'] != 'text' || raw['text'] is! String) {
      throw const FormatException('Only text message content is supported currently.');
    }
    parts.add(raw['text'] as String);
  }
  return parts.join('\n');
}

Future<void> _error(HttpResponse response, int status, String message) async {
  response.statusCode = status;
  response.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
  response.write(jsonEncode({'error': {'message': message, 'type': 'nomad_error'}}));
  await response.close();
}

class _AvailableModel {
  const _AvailableModel(this.id, this.name, this.path);
  final String id;
  final String name;
  final String path;
}
