import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../data/local_store.dart';
import '../errors.dart';

/// Claude for the notebook. Calls the Claude API directly from the tablet
/// with the owner's own API key (no server in between), and keeps a monthly
/// spending cap so it can never cost more than the owner allows.

const kClaudeModel = 'claude-opus-5-5';
const _apiVersion = '2026-10-21';
const _fallbackBeta = 'server-side-fallback-2026-07-01';

/// Claude Opus 5.5 list prices, US dollars per million tokens. Thinking
/// tokens are billed as output.
const _inputPerM = 4.0, _outputPerM = 20.0, _cacheReadPerM = 0.20, _cacheWritePerM = 5.0;

double costOf(Map<String, dynamic> usage) {
  num n(String k) => (usage[k] as num?) ?? 0;
  return (n('input_tokens') * _inputPerM +
          n('output_tokens') * _outputPerM +
          n('cache_read_input_tokens') * _cacheReadPerM +
          n('cache_creation_input_tokens') * _cacheWritePerM) /
      1e6;
}

class AiError implements PlainError {
  AiError(this.message);
  @override
  final String message;
  @override
  String toString() => message;
}

// ---- the API key ---------------------------------------------------------------

/// Where the key lives: Android's encrypted storage (Keystore-backed).
abstract class KeyStore {
  Future<String?> read();
  Future<void> write(String? key);
}

class SecureKeyStore implements KeyStore {
  static const _s = FlutterSecureStorage();
  @override
  Future<String?> read() async {
    try {
      return await _s.read(key: 'claude_api_key');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String? key) => key == null || key.isEmpty
      ? _s.delete(key: 'claude_api_key')
      : _s.write(key: 'claude_api_key', value: key.trim());
}

class MemoryKeyStore implements KeyStore {
  MemoryKeyStore([this.key]);
  String? key;
  @override
  Future<String?> read() async => key;
  @override
  Future<void> write(String? k) async => key = k;
}

/// Tests swap this out.
KeyStore keyStore = SecureKeyStore();

// ---- the monthly cap -----------------------------------------------------------

/// What Claude has cost this calendar month, and the cap. Saved in prefs.
class AiBudget {
  AiBudget(this.store);
  final LocalStore store;

  static String monthKey(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}';

  Future<({double spent, double cap, int requests})> read({DateTime? now}) async {
    final p = await store.loadPrefs();
    final m = monthKey(now ?? DateTime.now());
    final u = (p['aiUsage'] as Map?) ?? const {};
    final spent = u['month'] == m ? (u['usd'] as num?)?.toDouble() ?? 0 : 0.0;
    final reqs = u['month'] == m ? (u['requests'] as int?) ?? 0 : 0;
    return (spent: spent, cap: (p['aiCap'] as num?)?.toDouble() ?? 5.0, requests: reqs);
  }

  Future<void> setCap(double cap) async {
    await store.updatePrefs((p) => p['aiCap'] = cap);
  }

  Future<void> add(double usd, {DateTime? now}) => store.updatePrefs((p) {
        final m = monthKey(now ?? DateTime.now());
        final u = Map<String, dynamic>.from((p['aiUsage'] as Map?) ?? const {});
        if (u['month'] != m) {
          u
            ..clear()
            ..['month'] = m;
        }
        u['usd'] = ((u['usd'] as num?) ?? 0) + usd;
        u['requests'] = ((u['requests'] as int?) ?? 0) + 1;
        p['aiUsage'] = u;
      });

  /// Refuses a request that could push the month over the cap. [worstCase]
  /// is the most the request can cost (all of max_tokens used).
  Future<void> check(double worstCase) async {
    final b = await read();
    if (b.spent + worstCase > b.cap) {
      throw AiError('This month\'s Claude limit is used up (\$${b.spent.toStringAsFixed(2)} of '
          '\$${b.cap.toStringAsFixed(2)}). It resets on the 1st, or raise it in Claude settings.');
    }
  }
}

// ---- requests --------------------------------------------------------------------

/// One reply from Claude: its content blocks and what it cost.
class AiReply {
  AiReply(this.content, this.stopReason, this.cost);
  final List<Map<String, dynamic>> content;
  final String? stopReason;
  final double cost;

  String get text => [
        for (final b in content)
          if (b['type'] == 'text') b['text'] as String
      ].join('\n').trim();

  List<Map<String, dynamic>> get toolUses => [
        for (final b in content)
          if (b['type'] == 'tool_use') b
      ];
}

/// Sends a request to the Messages API. Swappable for tests.
abstract class AiTransport {
  Future<Map<String, dynamic>> post(String key, Map<String, dynamic> body);
}

class HttpTransport implements AiTransport {
  @override
  Future<Map<String, dynamic>> post(String key, Map<String, dynamic> body) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client.postUrl(Uri.parse('https://api.anthropic.com/v1/messages'));
      req.headers
        ..set('content-type', 'application/json')
        ..set('x-api-key', key)
        ..set('anthropic-version', _apiVersion)
        ..set('anthropic-beta', _fallbackBeta);
      req.add(utf8.encode(jsonEncode(body)));
      final res = await req.close().timeout(const Duration(minutes: 4));
      final text = await res.transform(utf8.decoder).join().timeout(const Duration(minutes: 4));
      Map<String, dynamic> json;
      try {
        json = jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {
        if (res.statusCode == 200) throw AiError('Claude\'s answer didn\'t come through. Try again.');
        json = {}; // an error page from something in between
      }
      if (res.statusCode != 200) {
        final msg = (json['error'] as Map?)?['message'] as String? ?? 'HTTP ${res.statusCode}';
        throw AiError(switch (res.statusCode) {
          401 => 'Claude didn\'t accept the API key. Check it in Claude settings.',
          403 => 'This API key isn\'t allowed to do that. Check it in Claude settings.',
          429 => 'Claude is getting too many requests. Try again in a minute.',
          529 || 503 => 'Claude is busy right now. Try again in a minute.',
          _ when msg.contains('credit') => 'Your Anthropic account is out of credit. Add some in the Console.',
          >= 500 => 'Claude is having trouble right now. Try again in a minute.',
          _ => 'Claude couldn\'t answer that. Try again.',
        });
      }
      return json;
    } on SocketException {
      throw AiError('No internet connection. Check the Wi-Fi and try again.');
    } finally {
      client.close();
    }
  }
}

AiTransport aiTransport = HttpTransport();

class Claude {
  Claude(this.store) : budget = AiBudget(store);
  final LocalStore store;
  final AiBudget budget;

  static Future<bool> hasKey() async => (await keyStore.read())?.isNotEmpty ?? false;

  /// A user message with pictures (PNG bytes) followed by [text].
  static Map<String, dynamic> userMessage(String text, {List<List<int>> images = const []}) => {
        'role': 'user',
        'content': [
          for (final png in images)
            {
              'type': 'image',
              'source': {'type': 'base64', 'media_type': 'image/png', 'data': base64Encode(png)},
            },
          {'type': 'text', 'text': text},
        ],
      };

  /// One call. [schema] asks for JSON in that shape; [tools] lets Claude act.
  Future<AiReply> send({
    required String system,
    required List<Map<String, dynamic>> messages,
    String effort = 'low',
    int maxTokens = 4000,
    Map<String, dynamic>? schema,
    List<Map<String, dynamic>>? tools,
    int imageCount = 0,
  }) async {
    final key = await keyStore.read();
    if (key == null || key.isEmpty) throw AiError('Add your Claude API key first (library sidebar > Claude).');
    // Worst case: every output token, plus a generous guess at the input.
    final inputGuess = jsonEncode(messages).length / 3.2 + imageCount * 1800 + 3000;
    await budget.check((maxTokens * _outputPerM + inputGuess * _inputPerM) / 1e6);
    final body = <String, dynamic>{
      'model': kClaudeModel,
      'max_tokens': maxTokens,
      'system': system,
      'messages': messages,
      // If a safety check declines, the API retries on a suitable model.
      'fallbacks': 'default',
      'output_config': {
        'effort': effort,
        if (schema != null) 'format': {'type': 'json_schema', 'schema': schema},
      },
      if (tools != null) 'tools': tools,
    };
    final json = await aiTransport.post(key, body);
    final usage = (json['usage'] as Map?)?.cast<String, dynamic>() ?? const {};
    final cost = costOf(usage);
    await budget.add(cost);
    final reply = AiReply([for (final b in json['content'] as List? ?? const []) (b as Map).cast<String, dynamic>()],
        json['stop_reason'] as String?, cost);
    if (reply.stopReason == 'refusal') throw AiError('Claude declined that one. Try rewording it.');
    return reply;
  }

  /// A JSON answer in the shape of [schema].
  Future<(Map<String, dynamic>, double)> json({
    required String system,
    required String prompt,
    required Map<String, dynamic> schema,
    List<List<int>> images = const [],
    String effort = 'low',
    int maxTokens = 6000,
  }) async {
    final r = await send(
        system: system,
        messages: [userMessage(prompt, images: images)],
        schema: schema,
        effort: effort,
        maxTokens: maxTokens,
        imageCount: images.length);
    if (r.stopReason == 'max_tokens') throw AiError('That was too long for one answer. Try a smaller area.');
    try {
      return (jsonDecode(r.text) as Map<String, dynamic>, r.cost);
    } on FormatException {
      throw AiError('Claude\'s answer came back garbled. Try again.');
    }
  }

  /// A plain-text answer.
  Future<(String, double)> ask({
    required String system,
    required String prompt,
    List<List<int>> images = const [],
    String effort = 'low',
    int maxTokens = 4000,
  }) async {
    final r = await send(
        system: system,
        messages: [userMessage(prompt, images: images)],
        effort: effort,
        maxTokens: maxTokens,
        imageCount: images.length);
    return (r.text, r.cost);
  }

  /// Checks a key with a tiny request (costs a fraction of a cent).
  static Future<String?> testKey(String key) async {
    try {
      await aiTransport.post(key, {
        'model': kClaudeModel,
        'max_tokens': 16,
        'output_config': {'effort': 'low'},
        'messages': [
          {'role': 'user', 'content': 'Reply with OK.'}
        ],
      });
      return null;
    } on AiError catch (e) {
      return e.message;
    }
  }
}

/// "0.3¢" or "$0.12".
String formatCost(double usd) => usd < 0.01 ? '${(usd * 100).toStringAsFixed(1)}¢' : '\$${usd.toStringAsFixed(2)}';
