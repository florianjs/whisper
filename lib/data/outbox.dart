import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ndk/ndk.dart' show Nip01Event, Nip01EventModel;

/// How gift wraps for other people, and the lookups about them, leave the
/// phone: apart from the account's own connections. Abstract for tests.
abstract class Outbox {
  /// Sends [event] to a few of [relays]. Completes as soon as one accepted
  /// it; throws if none did.
  Future<void> publish(Nip01Event event, List<String> relays);

  /// Events matching [filter] held by a few of [relays], unverified. Throws
  /// if none of them answered.
  Future<List<Nip01Event>> fetch(
    Map<String, Object?> filter,
    List<String> relays, {
    Duration timeout,
  });

  /// Closes every connection; the next use opens new ones. For when the
  /// account goes (lock, wipe) or the route to the network changed.
  void reset();
}

/// A deliberately small NIP-01 client: EVENT / OK and REQ / EOSE, with no
/// account.
///
/// The inbox subscription tells each relay which public key is listening on
/// its connection. A gift wrap for a contact sent on that same connection
/// tells the relay who wrote to whom, which is exactly what the wrap's
/// throwaway signing key is there to hide. So everything about other people
/// goes through here instead: connections that carry no subscription of
/// ours, never answer an authentication challenge (there is no key to
/// answer with), and, given an HTTP client with its own Tor isolation, come
/// from other circuits than the inbox.
///
/// What it does not hide: a relay that sees a gift wrap arrive for A a
/// moment after one for B can still guess they belong together.
class RelayOutbox implements Outbox {
  RelayOutbox({
    HttpClient Function()? httpClient,
    Random? random,
    this.fanout = 3,
    this.copies = 2,
    this.connectTimeout = const Duration(seconds: 20),
    this.okTimeout = const Duration(seconds: 10),
    this.idleClose = const Duration(seconds: 90),
  }) : _httpClient = httpClient ?? HttpClient.new,
       _random = random ?? Random();

  final HttpClient Function() _httpClient;
  final Random _random;

  /// Relays tried at once. A contact reads every relay of their list, so a
  /// few are enough: sending to all nine multiplied every upload, and every
  /// download on their side, by nine.
  final int fanout;

  /// Relays that should hold the event before the others are left alone.
  /// Fewer accepted it in a round: the next relays get it too.
  final int copies;

  final Duration connectTimeout;
  final Duration okTimeout;

  /// A connection unused for this long is closed.
  final Duration idleClose;

  HttpClient? _client;
  final Map<String, _OutConn> _conns = {};
  int _queries = 0;

  /// Order of preference among relays, drawn once per run: every phone
  /// favouring the head of the same default list would put all the traffic,
  /// and all the trust, on the same three relays.
  final Map<String, double> _rank = {};

  /// Connected relays (for tests and diagnostics).
  Iterable<String> get connected =>
      _conns.entries.where((e) => e.value.isOpen).map((e) => e.key);

  /// Relays already connected first (no handshake to pay), then by rank.
  List<String> _ordered(List<String> relays) {
    final unique = {...relays}.toList();
    for (final url in unique) {
      _rank.putIfAbsent(url, _random.nextDouble);
    }
    int warm(String url) => (_conns[url]?.isOpen ?? false) ? 0 : 1;
    return unique..sort((a, b) {
      final byWarm = warm(a).compareTo(warm(b));
      return byWarm != 0 ? byWarm : _rank[a]!.compareTo(_rank[b]!);
    });
  }

  _OutConn _conn(String url) =>
      _conns.putIfAbsent(url, () => _OutConn(this, url));

  @override
  Future<void> publish(Nip01Event event, List<String> relays) {
    final order = _ordered(relays);
    if (order.isEmpty) return Future.error(StateError('no relay to send to'));
    final message = jsonEncode([
      'EVENT',
      Nip01EventModel.fromEntity(event).toJson(),
    ]);
    final done = Completer<void>();
    unawaited(() async {
      var accepted = 0;
      for (var i = 0; i < order.length && accepted < copies; i += fanout) {
        await Future.wait([
          for (final url in order.skip(i).take(fanout))
            _conn(url).send(message, okFor: event.id).then((ok) {
              if (!ok) return;
              accepted++;
              if (!done.isCompleted) done.complete();
            }),
        ]);
      }
      if (!done.isCompleted) {
        done.completeError(StateError('no relay accepted the event'));
      }
    }());
    return done.future;
  }

  @override
  Future<List<Nip01Event>> fetch(
    Map<String, Object?> filter,
    List<String> relays, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final order = _ordered(relays).take(fanout).toList();
    if (order.isEmpty) throw StateError('no relay to ask');
    final answers = await Future.wait([
      for (final url in order)
        _conn(url).query('q${_queries++}', filter, timeout),
    ]);
    if (answers.every((a) => a == null)) throw StateError('no relay answered');
    final byId = <String, Nip01Event>{};
    for (final events in answers) {
      for (final e in events ?? const <Nip01Event>[]) {
        byId[e.id] = e;
      }
    }
    return byId.values.toList();
  }

  @override
  void reset() {
    for (final c in _conns.values.toList()) {
      c.close();
    }
    _conns.clear();
  }

  void dispose() {
    reset();
    _client?.close(force: true);
    _client = null;
  }
}

class _OutConn {
  _OutConn(this.box, this.url);

  /// Most events one relay may answer a lookup with: it asks for one list.
  static const _maxEvents = 32;

  final RelayOutbox box;
  final String url;
  WebSocket? _socket;
  Future<WebSocket?>? _opening;
  bool _closed = false;
  Timer? _idle;
  final Map<String, Completer<bool>> _oks = {};
  final Map<String, (List<Nip01Event>, Completer<List<Nip01Event>?>)> _subs =
      {};

  bool get isOpen => _socket != null;

  Future<WebSocket?> _open() {
    final socket = _socket;
    if (socket != null) return Future.value(socket);
    return _opening ??= () async {
      final connecting = WebSocket.connect(
        url,
        customClient: box._client ??= box._httpClient(),
      );
      try {
        final ws = await connecting.timeout(box.connectTimeout);
        if (_closed) {
          unawaited(ws.close());
          return null;
        }
        _socket = ws;
        ws.listen(
          _onMessage,
          onDone: () => _onDown(ws),
          onError: (Object _) => _onDown(ws),
          cancelOnError: true,
        );
        return ws;
      } on TimeoutException {
        // Still connecting behind our back: close it when it gets there.
        unawaited(
          connecting.then((ws) => ws.close()).catchError((Object _) => null),
        );
        return null;
      } catch (_) {
        return null;
      } finally {
        _opening = null;
      }
    }();
  }

  void _touch() {
    _idle?.cancel();
    _idle = Timer(box.idleClose, () {
      if (_oks.isEmpty && _subs.isEmpty) {
        box._conns.remove(url);
        close();
      } else {
        _touch();
      }
    });
  }

  /// True once the relay accepted the event with [okFor] as id.
  Future<bool> send(String message, {required String okFor}) async {
    final ws = await _open();
    if (ws == null) return false;
    _touch();
    final ok = _oks.putIfAbsent(okFor, Completer<bool>.new);
    ws.add(message);
    return ok.future.timeout(
      box.okTimeout,
      onTimeout: () {
        _oks.remove(okFor);
        // No answer: more likely a dead socket than a slow relay.
        _drop();
        return false;
      },
    );
  }

  /// Null when the relay didn't answer (unreachable, refused, too slow).
  Future<List<Nip01Event>?> query(
    String id,
    Map<String, Object?> filter,
    Duration timeout,
  ) async {
    final ws = await _open();
    if (ws == null) return null;
    _touch();
    final answer = Completer<List<Nip01Event>?>();
    _subs[id] = (<Nip01Event>[], answer);
    ws.add(jsonEncode(['REQ', id, filter]));
    final events = await answer.future.timeout(timeout, onTimeout: () => null);
    if (_subs.remove(id) != null && _socket == ws) {
      ws.add(jsonEncode(['CLOSE', id]));
    }
    return events;
  }

  void _onMessage(Object? data) {
    if (data is! String) return;
    final Object? msg;
    try {
      msg = jsonDecode(data);
    } catch (_) {
      return;
    }
    if (msg is! List || msg.length < 2 || msg[1] is! String) return;
    final id = msg[1] as String;
    switch (msg[0]) {
      case 'OK' when msg.length >= 3:
        // A refusal asking to authenticate stays a refusal: there is no
        // account here, by design.
        final ok = _oks.remove(id);
        if (ok != null && !ok.isCompleted) ok.complete(msg[2] == true);
      case 'EVENT' when msg.length >= 3 && msg[2] is Map:
        final sub = _subs[id];
        if (sub == null || sub.$1.length >= _maxEvents) return;
        try {
          sub.$1.add(Nip01EventModel.fromJson(msg[2] as Map));
        } catch (_) {}
      case 'EOSE':
        final sub = _subs[id];
        if (sub != null && !sub.$2.isCompleted) sub.$2.complete(sub.$1);
      case 'CLOSED':
        final sub = _subs[id];
        if (sub != null && !sub.$2.isCompleted) sub.$2.complete(null);
      // 'AUTH' challenges are never answered.
    }
  }

  /// [of]: the socket reporting its own end. One already replaced must not
  /// take the new one's pending answers down with it.
  void _onDown([WebSocket? of]) {
    if (of != null && _socket != of) return;
    _socket = null;
    for (final ok in _oks.values) {
      if (!ok.isCompleted) ok.complete(false);
    }
    _oks.clear();
    for (final sub in _subs.values) {
      if (!sub.$2.isCompleted) sub.$2.complete(null);
    }
  }

  /// Forgets a socket that stopped answering; the next use reconnects.
  void _drop() {
    final ws = _socket;
    if (ws == null) return;
    _onDown();
    unawaited(ws.close().catchError((Object _) => null));
  }

  void close() {
    _closed = true;
    _idle?.cancel();
    _drop();
  }
}
