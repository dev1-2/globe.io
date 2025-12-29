import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:async/async.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as io;
import 'package:shelf_router/shelf_router.dart';

// Simple rotation manager
class RotationManager<T> {
  final List<T> items;
  int _idx = 0;
  RotationManager(this.items) : assert(items.isNotEmpty);
  T next() {
    final v = items[_idx % items.length];
    _idx = (_idx + 1) % items.length;
    return v;
  }
  bool get isEmpty => items.isEmpty;
}

class RunnerState {
  Map<String, int> nextAvailable = {}; // serviceId -> epoch seconds

  Map<String, dynamic> toJson() => {'nextAvailable': nextAvailable};
  static RunnerState fromJson(Map<String, dynamic> j) {
    final s = RunnerState();
    if (j['nextAvailable'] is Map) {
      (j['nextAvailable'] as Map).forEach((k, v) {
        s.nextAvailable[k] = v is int ? v : int.tryParse(v.toString()) ?? 0;
      });
    }
    return s;
  }
}

class GlobeRunner {
  final String profileUrl;
  final String videoUrl;
  final List<String> proxies;
  final List<String> apiKeys;
  final int concurrency;

  late RotationManager<String> _proxyRot;
  late RotationManager<String> _keyRot;

  final String configUrl = 'https://zefame-free.com/api_free.php?action=config';
  final String checkUrlBase = 'https://zefame-free.com/api_free.php';
  final String orderUrl = 'https://zefame-free.com/api_free.php?action=order';

  RunnerState state = RunnerState();
  final File stateFile;

  final _semaphore = AsyncSemaphore(1); // will set properly in init
  GlobeRunner({
    required this.profileUrl,
    required this.videoUrl,
    required this.proxies,
    required this.apiKeys,
    required this.concurrency,
    required this.stateFile,
  }) {
    _proxyRot = RotationManager(proxies.isEmpty ? [''] : proxies);
    _keyRot = RotationManager(apiKeys.isEmpty ? [''] : apiKeys);
  }

  Future<void> init() async {
    // init semaphore with concurrency
    _semaphore.acquire();
    _semaphore.release();
    await _loadState();
  }

  Future<void> _loadState() async {
    if (await stateFile.exists()) {
      try {
        final txt = await stateFile.readAsString();
        final j = json.decode(txt) as Map<String, dynamic>;
        state = RunnerState.fromJson(j);
      } catch (e) {
        print('Failed to load state: $e');
      }
    }
  }

  Future<void> _saveState() async {
    try {
      await stateFile.create(recursive: true);
      await stateFile.writeAsString(json.encode(state.toJson()));
    } catch (e) {
      print('Failed to save state: $e');
    }
  }

  http.Client _httpClientWithProxy(String proxy) {
    // If proxy is empty, return default client
    if (proxy.isEmpty) return http.Client();

    final uri = Uri.parse('http://${proxy.replaceAll('http://', '')}');
    final ioClient = HttpClient();
    ioClient.findProxy = (uri) => 'PROXY ${uri.authority}';
    // If proxy contains credentials/host:port we set environment accordingly
    // Note: more advanced parsing may be required for authenticated proxies.
    return IOClient(ioClient);
  }

  Future<Map<String, dynamic>?> fetchConfig() async {
    try {
      final client = _httpClientWithProxy(_proxyRot.next());
      final resp = await client.get(Uri.parse(configUrl)).timeout(Duration(seconds: 15));
      client.close();
      if (resp.statusCode == 200) return json.decode(resp.body) as Map<String, dynamic>;
    } catch (e) {
      print('fetchConfig error: $e');
    }
    return null;
  }

  Future<String?> checkVideoId() async {
    try {
      final client = _httpClientWithProxy(_proxyRot.next());
      final body = {
        'action': 'checkVideoId',
        'link': videoUrl,
      };
      final resp = await client.post(Uri.parse(checkUrlBase), body: body).timeout(Duration(seconds: 15));
      client.close();
      if (resp.statusCode == 200) {
        final j = json.decode(resp.body) as Map<String, dynamic>;
        if (j['success'] == true && j['data'] is Map && j['data']['videoId'] != null) {
          return j['data']['videoId'].toString();
        }
      }
    } catch (e) {
      print('checkVideoId error: $e');
    }
    return null;
  }

  Future<Map<String, dynamic>?> placeOrder(String serviceId, String videoId) async {
    try {
      final key = _keyRot.next();
      final proxy = _proxyRot.next();
      final client = _httpClientWithProxy(proxy);
      final body = {
        'action': 'order',
        'service': serviceId,
        'link': videoId,
        if (key.isNotEmpty) 'key': key,
      };
      final resp = await client.post(Uri.parse(orderUrl), body: body).timeout(Duration(seconds: 15));
      client.close();
      if (resp.statusCode == 200) return json.decode(resp.body) as Map<String, dynamic>;
    } catch (e) {
      print('placeOrder error: $e');
    }
    return null;
  }

  Future<void> runOnce() async {
    final cfg = await fetchConfig();
    if (cfg == null) return;
    // Attempt to read tiktok services
    final data = cfg['data'] as Map<String, dynamic>?;
    final tiktok = data?['tiktok'] as Map<String, dynamic>?;
    final services = (tiktok?['services'] as List?) ?? [];
    final videoId = await checkVideoId();
    if (videoId == null) return;

    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    for (final s in services) {
      final sid = s['id'].toString();
      final timer = (s['timerSeconds'] is int) ? s['timerSeconds'] as int : int.tryParse(s['timerSeconds'].toString()) ?? 0;
      final next = state.nextAvailable[sid] ?? 0;
      if (next <= now) {
        // Acquire concurrency semaphore
        await _semaphore.withResource(() async {
          print('Placing order for service $sid, video $videoId');
          final res = await placeOrder(sid, videoId);
          print('Order response: $res');
          // Set nextAvailable according to timer
          state.nextAvailable[sid] = now + timer;
          await _saveState();
        });
      } else {
        // skip, not yet available
      }
    }
  }
}

void main(List<String> args) async {
  final env = Platform.environment;
  final profileUrl = env['PROFILE_URL'] ?? args.isNotEmpty ? args[0] : '';
  final videoUrl = env['VIDEO_URL'] ?? (args.length > 1 ? args[1] : '');
  final proxiesRaw = env['PROXIES'] ?? '';
  final apiKeysRaw = env['API_KEYS'] ?? '';
  final concurrency = int.tryParse(env['CONCURRENCY'] ?? '4') ?? 4;
  final interval = int.tryParse(env['SCHEDULE_INTERVAL_SEC'] ?? '15') ?? 15;

  final proxies = proxiesRaw.isEmpty ? <String>[] : proxiesRaw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  final apiKeys = apiKeysRaw.isEmpty ? <String>[] : apiKeysRaw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  final stateFile = File(p.join(Directory.current.path, 'globe_state.json'));

  final runner = GlobeRunner(
    profileUrl: profileUrl,
    videoUrl: videoUrl,
    proxies: proxies,
    apiKeys: apiKeys,
    concurrency: concurrency,
    stateFile: stateFile,
  );

  await runner.init();

  // Background loop
  Timer.periodic(Duration(seconds: interval), (t) async {
    try {
      await runner.runOnce();
    } catch (e, st) {
      print('Background loop error: $e\n$st');
    }
  });

  // HTTP server for health & control
  final router = Router();

  router.get('/health', (Request req) {
    return Response.ok(json.encode({'status': 'ok', 'time': DateTime.now().toIso8601String()}), headers: {'content-type': 'application/json'});
  });

  router.get('/state', (Request req) async {
    return Response.ok(json.encode(runner.state.toJson()), headers: {'content-type': 'application/json'});
  });

  router.post('/trigger', (Request req) async {
    // Trigger a manual run
    unawaited(runner.runOnce());
    return Response.ok(json.encode({'status': 'scheduled'}), headers: {'content-type': 'application/json'});
  });

  final handler = const Pipeline().addMiddleware(logRequests()).addHandler(router);

  final port = int.tryParse(env['PORT'] ?? Platform.environment['PORT'] ?? '8080') ?? 8080;
  final server = await io.serve(handler, InternetAddress.anyIPv4, port);
  print('Serving at http://${server.address.address}:${server.port}');
}
