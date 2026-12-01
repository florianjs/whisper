import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ndk/ndk.dart' show Nip01Event, Nip01EventModel;
import 'package:whisper/data/outbox.dart';

import 'support/fake_network.dart';

/// Minimal relay: answers EVENT with OK, REQ with what it [holds] then EOSE.
class FakeRelay {
  late HttpServer server;
  final sockets = <WebSocket>[];
  final published = <String>[];
  final reqs = <List<Object?>>[];
  final closes = <String>[];

  /// Every message type received, in order.
  final received = <String>[];
  final holds = <Map<String, dynamic>>[];
  bool accept = true;

  /// Sends a NIP-42 challenge on connect and refuses events until answered.
  bool wantsAuth = false;

  /// Never answers anything.
  bool silent = false;

  String get url => 'ws://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final ws = await WebSocketTransformer.upgrade(req);
      sockets.add(ws);
      if (wantsAuth) ws.add(jsonEncode(['AUTH', 'challenge']));
      ws.listen((data) {
        final msg = jsonDecode(data as String) as List;
        received.add(msg[0] as String);
        if (silent) return;
        switch (msg[0]) {
          case 'EVENT':
            final id = (msg[1] as Map)['id'] as String;
            if (wantsAuth) {
              ws.add(jsonEncode(['OK', id, false, 'auth-required: who?']));
            } else {
              if (accept) published.add(id);
              ws.add(jsonEncode(['OK', id, accept, '']));
            }
          case 'REQ':
            reqs.add(msg);
            for (final e in holds) {
              ws.add(jsonEncode(['EVENT', msg[1], e]));
            }
            ws.add(jsonEncode(['EOSE', msg[1]]));
          case 'CLOSE':
            closes.add(msg[1] as String);
        }
      }, onDone: () => sockets.remove(ws));
    });
  }
}

Nip01Event wrap(String content) => Nip01Event(
  pubKey: 'cd' * 32,
  kind: 1059,
  tags: [
    ['p', 'b0' * 32],
  ],
  content: content,
  createdAt: 1700000000,
);

void main() {
  late List<FakeRelay> relays;
  late RelayOutbox outbox;

  Future<void> start(int count) async {
    relays = [for (var i = 0; i < count; i++) FakeRelay()];
    for (final r in relays) {
      await r.start();
    }
  }

  List<String> urls() => [for (final r in relays) r.url];
  Iterable<FakeRelay> having(Nip01Event e) =>
      relays.where((r) => r.published.contains(e.id));

  setUp(() {
    relays = [];
    outbox = RelayOutbox(
      random: Random(1),
      okTimeout: const Duration(seconds: 2),
      connectTimeout: const Duration(seconds: 2),
    );
  });

  tearDown(() async {
    outbox.dispose();
    for (final r in relays) {
      await r.server.close(force: true);
    }
  });

  test('sends to a few relays only, and keeps to them', () async {
    await start(6);
    final a = wrap('a'), b = wrap('b');

    await outbox.publish(a, urls());
    await quiet();
    expect(having(a), hasLength(3), reason: 'fanout, not the whole list');
    expect(outbox.connected, hasLength(3));

    await outbox.publish(b, urls());
    await quiet();
    expect(having(b).toSet(), having(a).toSet(), reason: 'warm sockets first');
    expect(relays.where((r) => r.sockets.isNotEmpty), hasLength(3));
  });

  test('done at the first OK, without waiting for a mute relay', () async {
    await start(3);
    relays[0].silent = true;
    final a = wrap('a');
    final watch = Stopwatch()..start();
    await outbox.publish(a, urls());
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(having(a), isNotEmpty);
  });

  test('relays that refuse: the next ones get it', () async {
    await start(5);
    for (final r in relays.take(4)) {
      r.accept = false;
    }
    final a = wrap('a');
    await outbox.publish(a, urls());
    expect(having(a).single, relays[4]);
  });

  test('too few accepted in a round: more relays are tried', () async {
    await start(6);
    // Two relays accept, four refuse. Whatever the order, a round of three
    // only reaches `copies` if it holds both: the rounds go on until then.
    for (final r in relays.skip(2)) {
      r.accept = false;
    }
    final a = wrap('a');
    await outbox.publish(a, urls());
    await until(() => having(a).length == 2);
  });

  test('nobody accepts: an error', () async {
    await start(2);
    for (final r in relays) {
      r.accept = false;
    }
    await expectLater(outbox.publish(wrap('a'), urls()), throwsStateError);
    await expectLater(outbox.publish(wrap('a'), const []), throwsStateError);
  });

  test('unreachable relays count as refusals', () async {
    await start(1);
    final dead = relays.single.url;
    await relays.single.server.close(force: true);
    await expectLater(outbox.publish(wrap('a'), [dead]), throwsStateError);
  });

  test('never answers an authentication challenge', () async {
    await start(1);
    relays.single.wantsAuth = true;
    await expectLater(outbox.publish(wrap('a'), urls()), throwsStateError);
    await quiet();
    expect(relays.single.received, ['EVENT'], reason: 'no AUTH sent back');
  });

  group('fetch', () {
    Map<String, dynamic> json(Nip01Event e) =>
        Nip01EventModel.fromEntity(e).toJson();

    test('gathers what the relays hold, once each, then closes', () async {
      await start(2);
      final a = wrap('a'), b = wrap('b');
      relays[0].holds.addAll([json(a), json(b)]);
      relays[1].holds.add(json(a));

      final got = await outbox.fetch({
        'kinds': [1059],
      }, urls());
      expect(got.map((e) => e.id).toSet(), {a.id, b.id});
      expect(got, hasLength(2));
      await until(() => relays.every((r) => r.closes.length == 1));
      expect(relays[0].reqs.single[2], {
        'kinds': [1059],
      });
    });

    test('nothing held is an answer; nobody answering is an error', () async {
      await start(2);
      expect(await outbox.fetch({}, urls()), isEmpty);

      for (final r in relays) {
        r.silent = true;
      }
      await expectLater(
        outbox.fetch({}, urls(), timeout: const Duration(milliseconds: 300)),
        throwsStateError,
      );
    });

    test('one relay answering is enough', () async {
      await start(2);
      relays[0].silent = true;
      relays[1].holds.add(json(wrap('a')));
      final got = await outbox.fetch(
        {},
        urls(),
        timeout: const Duration(milliseconds: 300),
      );
      expect(got.single.content, 'a');
    });
  });

  test('reset closes every connection; the next send reconnects', () async {
    await start(2);
    await outbox.publish(wrap('a'), urls());
    await until(() => relays.every((r) => r.sockets.isNotEmpty));

    outbox.reset();
    await until(() => relays.every((r) => r.sockets.isEmpty));
    expect(outbox.connected, isEmpty);

    final b = wrap('b');
    await outbox.publish(b, urls());
    expect(having(b), isNotEmpty);
  });

  test('an idle connection is closed', () async {
    outbox.dispose();
    outbox = RelayOutbox(idleClose: const Duration(milliseconds: 200));
    await start(1);
    await outbox.publish(wrap('a'), urls());
    expect(relays.single.sockets, hasLength(1));
    await until(() => relays.single.sockets.isEmpty);
    expect(outbox.connected, isEmpty);
  });
}
