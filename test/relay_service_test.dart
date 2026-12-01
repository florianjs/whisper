import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ndk/ndk.dart' show Nip01Event;
import 'package:whisper/data/db.dart';
import 'package:whisper/data/identity_store.dart';
import 'package:whisper/data/key_vault.dart';
import 'package:whisper/data/outbox.dart';
import 'package:whisper/data/relay_service.dart';
import 'package:whisper/logic/identity.dart';
import 'package:whisper/logic/relays.dart';

const vector12 =
    'leader monkey parrot ring guide accident before fence cannon height naive bean';

class FakeBackend implements RelayBackend {
  FakeBackend(this.relays);
  final List<String> relays;
  final controller = StreamController<Map<String, bool>>.broadcast(sync: true);
  int reconnects = 0;
  int subscriptions = 0;
  bool disposed = false;
  bool failPublish = false;
  final published = <(int, List<List<String>>)>[];

  /// Relays each signed event was sent to (null = our own).
  final signed = <List<String>?>[];

  /// Relays refusing every event (dead).
  final down = <String>{};

  /// Published inbox lists (kind 10050) by pubkey.
  final inboxes = <String, List<String>>{};

  @override
  Stream<Map<String, bool>> get connectivity => controller.stream;

  @override
  Future<void> reconnect() async => reconnects++;

  @override
  Future<void> publish({
    required int kind,
    required List<List<String>> tags,
    required String content,
  }) async {
    if (failPublish) throw StateError('rejected');
    published.add((kind, tags));
  }

  @override
  Future<void> publishSigned(Nip01Event event, {List<String>? relays}) async {
    signed.add(relays);
    if ((relays ?? this.relays).every(down.contains)) {
      throw StateError('no relay accepted the event');
    }
  }

  /// Relays of each REQ, in order, and those whose REQ was closed since.
  final subscribed = <String>[];
  final closed = <String>[];

  /// `since` of each REQ, in the same order.
  final sinces = <int>[];

  /// Test hook: gift wraps as each relay sends them.
  final wraps = <String, StreamController<Nip01Event>>{};

  @override
  Stream<Nip01Event> giftWraps({
    required String pubkey,
    required int since,
    required List<String> relays,
  }) {
    subscriptions++;
    final url = relays.single;
    subscribed.add(url);
    sinces.add(since);
    // A real controller: cancelling a `Stream.empty()` subscription returns a
    // root-zone future that never resolves inside fakeAsync.
    final c = StreamController<Nip01Event>(
      sync: true,
      onCancel: () => closed.add(url),
    );
    wraps[url] = c;
    return c.stream;
  }

  @override
  Future<List<String>> inboxRelaysOf(String pubkey) async =>
      inboxes[pubkey] ?? const [];

  @override
  Future<void> dispose() async => disposed = true;

  void emit(Map<String, bool> m) => controller.add(m);
}

class FakeWatch implements WatchBackend {
  FakeWatch(this.relays);
  final List<String> relays;
  final controller = StreamController<Map<String, bool>>.broadcast(sync: true);
  final wraps = StreamController<Nip01Event>.broadcast(sync: true);
  final watched = <String>[];
  int reconnects = 0;
  bool disposed = false;

  @override
  Stream<Map<String, bool>> get connectivity => controller.stream;

  @override
  Future<void> reconnect() async => reconnects++;

  @override
  Stream<Nip01Event> newGiftWraps(String pubkey) {
    watched.add(pubkey);
    return wraps.stream;
  }

  @override
  Future<void> dispose() async => disposed = true;

  void emit(Map<String, bool> m) => controller.add(m);
}

class FakeOutbox implements Outbox {
  /// Relays each event was offered to.
  final published = <List<String>>[];

  /// What the relays answer a lookup with.
  final held = <Nip01Event>[];
  final asked = <Map<String, Object?>>[];
  final down = <String>{};
  int resets = 0;

  @override
  Future<void> publish(Nip01Event event, List<String> relays) async {
    published.add(relays);
    if (relays.every(down.contains)) {
      throw StateError('no relay accepted the event');
    }
  }

  @override
  Future<List<Nip01Event>> fetch(
    Map<String, Object?> filter,
    List<String> relays, {
    Duration timeout = Duration.zero,
  }) async {
    asked.add(filter);
    return held;
  }

  @override
  void reset() => resets++;
}

Nip01Event wrap(String content) =>
    Nip01Event(pubKey: 'cd' * 32, kind: 1059, tags: const [], content: content);

void main() {
  late IdentityStore identity;
  late MemoryDocStore db;
  late List<FakeBackend> backends;

  RelayService makeService() => RelayService(
    identity: identity,
    db: db,
    random: Random(0),
    backendFactory: (id, urls) {
      final b = FakeBackend(urls);
      backends.add(b);
      return b;
    },
  );

  setUp(() {
    identity = IdentityStore(
      MemoryKeyVault(),
      derive: (m) async => deriveIdentity(m),
    );
    db = MemoryDocStore();
    backends = [];
  });

  test('no identity, no connection', () {
    fakeAsync((async) {
      final s = makeService();
      async.flushMicrotasks();
      expect(backends, isEmpty);
      expect(s.relays, isEmpty);
    });
  });

  test('connects to default relays once an identity exists', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();

      expect(backends, hasLength(1));
      expect(backends.single.relays, defaultRelays);
      expect(s.health, RelayHealth.connecting);

      backends.single.emit({defaultRelays.first: true});
      expect(s.health, RelayHealth.online);
      expect(s.connectedCount, 1);
    });
  });

  test('uses the relay list saved in settings', () {
    fakeAsync((async) {
      db.putDoc('settings', {
        'id': 'relays',
        'urls': ['wss://mine.example'],
      });
      makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      expect(backends.single.relays, ['wss://mine.example']);
    });
  });

  test('goes offline after the settle timeout, then retries with backoff', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;

      async.elapse(const Duration(seconds: 10));
      expect(s.health, RelayHealth.offline);
      expect(b.reconnects, 0);

      async.elapse(const Duration(milliseconds: 2400)); // attempt 0: ~2s
      expect(b.reconnects, 1);
      async.elapse(const Duration(milliseconds: 4800)); // attempt 1: ~4s
      expect(b.reconnects, 2);

      b.emit({defaultRelays[1]: true});
      expect(s.health, RelayHealth.online);
      async.elapse(const Duration(minutes: 5));
      expect(b.reconnects, 2, reason: 'no retries while online');
    });
  });

  test('network loss after being online triggers retries', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;
      b.emit({defaultRelays.first: true});
      b.emit({defaultRelays.first: false});
      expect(s.health, RelayHealth.offline);
      async.elapse(const Duration(seconds: 3));
      expect(b.reconnects, 1);
    });
  });

  test('reconnectNow skips the backoff wait', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 10));
      s.reconnectNow();
      async.flushMicrotasks();
      expect(backends.single.reconnects, 1);
    });
  });

  test('publishes inbox relays once, and not again next launch', () {
    fakeAsync((async) {
      makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      backends.single.emit({defaultRelays.first: true});
      backends.single.emit({defaultRelays[1]: true});
      async.flushMicrotasks();

      final published = backends.single.published;
      expect(published, hasLength(1));
      expect(published.single.$1, RelayService.inboxRelaysKind);
      expect(
        published.single.$2,
        containsAll([
          for (final u in defaultRelays) ['relay', u],
        ]),
      );

      // Same relay set on a later start: nothing re-published.
      makeService();
      async.flushMicrotasks();
      backends.last.emit({defaultRelays.first: true});
      async.flushMicrotasks();
      expect(backends.last.published, isEmpty);
    });
  });

  test('failed inbox publish is retried on the next connection', () {
    fakeAsync((async) {
      makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single..failPublish = true;
      b.emit({defaultRelays.first: true});
      async.flushMicrotasks();
      expect(b.published, isEmpty);

      b.failPublish = false;
      b.emit({defaultRelays.first: false});
      b.emit({defaultRelays.first: true});
      async.flushMicrotasks();
      expect(b.published, hasLength(1));
    });
  });

  test('wiping the identity disconnects and stops retrying', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;
      async.elapse(const Duration(seconds: 10));

      identity.wipe();
      async.flushMicrotasks();
      expect(b.disposed, isTrue);
      expect(s.relays, isEmpty);

      async.elapse(const Duration(minutes: 5));
      expect(b.reconnects, 0);
    });
  });

  test('reroute (Tor switched on or off) drops every socket and '
      'reconnects', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final before = backends.single;
      before.emit({for (final r in defaultRelays) r: true});
      async.flushMicrotasks();
      expect(s.connectedCount, defaultRelays.length);

      s.reroute();
      async.flushMicrotasks();

      expect(before.disposed, isTrue, reason: 'old sockets must not live on');
      expect(backends, hasLength(2));
      expect(backends.last.disposed, isFalse);
      expect(s.connectedCount, 0, reason: 'nothing is connected yet');
    });
  });

  test('each relay gets its REQ when it connects, and only that one', () {
    fakeAsync((async) {
      makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;
      final [r0, r1, r2, ...] = defaultRelays;
      void settle() => async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();
      expect(b.subscribed, isEmpty, reason: 'no relay up yet');

      // Tor finishes bootstrapping: relays connect one after another.
      b.emit({r0: true});
      b.emit({r1: true});
      settle();
      expect(b.subscribed, [r0, r1]);

      // Nothing new → no churn.
      b.emit({r0: true});
      settle();
      expect(b.subscribed, [r0, r1]);

      // One more connects: the others are not asked again (each REQ makes
      // its relay send two days of gift wraps once more).
      b.emit({r2: true});
      settle();
      expect(b.subscribed, [r0, r1, r2]);
      expect(b.closed, isEmpty);

      // A relay drops and comes back: its REQ is closed, it alone gets a
      // new one.
      b.emit({r1: false});
      async.flushMicrotasks();
      expect(b.closed, [r1]);
      b.emit({r1: true});
      settle();
      expect(b.subscribed, [r0, r1, r2, r1]);
    });
  });

  test('a relay back after days is asked from when it was last heard', () {
    fakeAsync((async) {
      var now = DateTime.utc(2026, 12, 1);
      int unix() => now.millisecondsSinceEpoch ~/ 1000;
      const window = 49 * 3600;
      RelayService make() => RelayService(
        identity: identity,
        db: db,
        random: Random(0),
        now: () => now,
        backendFactory: (id, urls) {
          final b = FakeBackend(urls);
          backends.add(b);
          return b;
        },
      );
      void settle() => async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();
      final [r0, r1, r2, ...] = defaultRelays;

      var s = make();
      identity.restore(vector12);
      async.flushMicrotasks();
      var b = backends.single;
      b.emit({r0: true, r1: true});
      settle();
      expect(b.sinces, [0, 0], reason: 'first sync: all they hold');

      // Both have been listening for a while when r1 drops.
      now = now.add(const Duration(days: 1));
      b.emit({r1: false});
      async.flushMicrotasks();
      final r1LastHeard = unix();

      // Five days on, r0 never left; r1 comes back.
      now = now.add(const Duration(days: 5));
      b.emit({r1: true});
      settle();
      expect(b.subscribed, [r0, r1, r1]);
      expect(b.sinces.last, r1LastHeard - window);

      // A relay never heard before starts from the last time any was: now,
      // since the others are listening.
      now = now.add(const Duration(hours: 1));
      b.emit({r2: true});
      settle();
      expect(b.subscribed.last, r2);
      expect(b.sinces.last, unix() - window);

      // All of it survives a restart: r0 from its own last time.
      now = now.add(const Duration(minutes: 5));
      b.emit({r0: true});
      async.flushMicrotasks();
      final r0LastHeard = unix();
      s.dispose();
      async.flushMicrotasks();
      now = now.add(const Duration(days: 3));
      s = make();
      async.flushMicrotasks();
      b = backends.last;
      b.emit({r0: true});
      settle();
      expect(b.sinces, [r0LastHeard - window]);
    });
  });

  test('checkpoint saves where a quiet relay stands', () {
    fakeAsync((async) {
      var now = DateTime.utc(2026, 12, 1);
      RelayService make() => RelayService(
        identity: identity,
        db: db,
        random: Random(0),
        now: () => now,
        backendFactory: (id, urls) {
          final b = FakeBackend(urls);
          backends.add(b);
          return b;
        },
      );
      final r0 = defaultRelays.first;
      var s = make();
      identity.restore(vector12);
      async.flushMicrotasks();
      backends.single.emit({r0: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();

      // Hours without a connection coming or going, then the app is left
      // and killed.
      now = now.add(const Duration(hours: 6));
      s.checkpoint();
      final left = now.millisecondsSinceEpoch ~/ 1000;
      async.flushMicrotasks();
      s.dispose();
      async.flushMicrotasks();

      now = now.add(const Duration(hours: 1));
      s = make();
      async.flushMicrotasks();
      backends.last.emit({r0: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();
      expect(backends.last.sinces, [left - 49 * 3600]);
    });
  });

  test('a subscription just opened is not yet "listening"', () {
    fakeAsync((async) {
      var now = DateTime.utc(2026, 12, 1);
      final s = RelayService(
        identity: identity,
        db: db,
        random: Random(0),
        now: () => now,
        backendFactory: (id, urls) {
          final b = FakeBackend(urls);
          backends.add(b);
          return b;
        },
      );
      identity.restore(vector12);
      async.flushMicrotasks();
      final r0 = defaultRelays.first;
      backends.single.emit({r0: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();

      // Killed while the relay is still sending what it held: next time,
      // everything again, not just the last two days.
      now = now.add(const Duration(seconds: 20));
      backends.single.emit({r0: false});
      async.flushMicrotasks();
      s.dispose();
      async.flushMicrotasks();

      RelayService(
        identity: identity,
        db: db,
        random: Random(0),
        now: () => now,
        backendFactory: (id, urls) {
          final b = FakeBackend(urls);
          backends.add(b);
          return b;
        },
      );
      async.flushMicrotasks();
      backends.last.emit({r0: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();
      expect(backends.last.sinces, [0]);
    });
  });

  test('a gift wrap held by several relays is passed on once', () {
    fakeAsync((async) {
      final s = makeService();
      final got = <String>[];
      s.incoming.listen((w) => got.add(w.content));
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;
      final [r0, r1, ...] = defaultRelays;
      b.emit({r0: true, r1: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();

      final a = wrap('a');
      b.wraps[r0]!.add(a);
      b.wraps[r1]!.add(a);
      b.wraps[r1]!.add(wrap('b'));
      async.flushMicrotasks();
      expect(got, ['a', 'b']);
    });
  });

  test('gift wraps arriving before anyone listens are kept for them', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      final b = backends.single;
      final r0 = defaultRelays.first;
      b.emit({r0: true});
      async
        ..elapse(const Duration(seconds: 3))
        ..flushMicrotasks();

      // The message store is still reading its history from the DB.
      b.wraps[r0]!.add(wrap('early'));
      async.flushMicrotasks();

      final got = <String>[];
      s.incoming.listen((w) => got.add(w.content));
      async.flushMicrotasks();
      b.wraps[r0]!.add(wrap('late'));
      async.flushMicrotasks();
      expect(got, ['early', 'late']);
    });
  });

  test('relays outside our list do not count as ours', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      backends.single.emit({'wss://extra.example': true});
      expect(s.relays.containsKey('wss://extra.example'), isFalse);
      expect(s.connectedCount, 0);
    });
  });

  test('vanish request: kind 62 to all relays, refused when offline', () {
    fakeAsync((async) {
      final s = makeService();
      identity.restore(vector12);
      async.flushMicrotasks();
      Object? error;
      s.requestVanish().catchError((Object e) => error = e);
      async.flushMicrotasks();
      expect(error, isA<StateError>());

      final b = backends.single;
      b.emit({defaultRelays.first: true});
      s.requestVanish();
      async.flushMicrotasks();
      final vanish = b.published.where((p) => p.$1 == 62).single;
      expect(vanish.$2, [
        ['relay', 'ALL_RELAYS'],
      ]);
    });
  });

  group('spare relays', () {
    const tick = Duration(minutes: 10);
    final dead = defaultRelays[1];

    /// Everything up but [dead].
    Map<String, bool> allBut(String relay) => {
      for (final u in defaultRelays) u: u != relay,
    };

    test('a relay dead for 6h while others work is swapped for a spare', () {
      fakeAsync((async) {
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        backends.single.emit(allBut(dead));

        async.elapse(deadRelayAfter - tick);
        expect(backends, hasLength(1));
        async.elapse(tick);
        async.flushMicrotasks();

        expect(backends, hasLength(2));
        final relays = backends.last.relays;
        expect(relays[1], spareRelays.first);
        expect(relays, isNot(contains(dead)));
        expect(s.relays.keys, relays);
        final saved = db.getDoc('settings', 'relays');
        async.flushMicrotasks();
        saved.then((doc) {
          expect(doc!['auto'], isTrue);
          expect((doc['spares'] as List).last, dead);
        });
        async.flushMicrotasks();

        // New list → new inbox list (10050) published for senders.
        backends.last.emit({relays.first: true});
        async.flushMicrotasks();
        final inbox = backends.last.published.single;
        expect(inbox.$1, RelayService.inboxRelaysKind);
        expect(inbox.$2.map((t) => t[1]), contains(spareRelays.first));
      });
    });

    test('phone offline (every relay down) never kills a relay', () {
      fakeAsync((async) {
        makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        async.elapse(deadRelayAfter * 2);
        expect(backends, hasLength(1));
      });
    });

    test('a relay coming back resets its downtime', () {
      fakeAsync((async) {
        makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.emit(allBut(dead));
        async.elapse(deadRelayAfter - tick);
        b.emit({dead: true});
        async.elapse(tick);
        b.emit({dead: false});
        async.elapse(deadRelayAfter - tick);
        expect(backends, hasLength(1));
      });
    });

    test('the reset is saved too: a restart does not revive old downtime', () {
      fakeAsync((async) {
        var s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        backends.single.emit(allBut(dead));
        async.elapse(deadRelayAfter - tick);
        backends.single.emit({dead: true});
        async.flushMicrotasks();
        s.dispose();

        s = makeService();
        async.flushMicrotasks();
        backends.last.emit(allBut(dead));
        async.elapse(tick * 3);
        expect(backends.last.relays, contains(dead));
        s.dispose();
      });
    });

    test('downtime survives a restart', () {
      fakeAsync((async) {
        var s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        backends.single.emit(allBut(dead));
        async.elapse(deadRelayAfter - tick);
        s.dispose();

        s = makeService();
        async.flushMicrotasks();
        backends.last.emit(allBut(dead));
        async.elapse(tick);
        async.flushMicrotasks();
        expect(backends.last.relays, isNot(contains(dead)));
        s.dispose();
      });
    });

    test("the user's own list is never replaced", () {
      fakeAsync((async) {
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.setRelays(defaultRelays);
        async.flushMicrotasks();
        backends.last.emit(allBut(dead));
        async.elapse(deadRelayAfter * 2);
        expect(backends.last.relays, defaultRelays);
      });
    });
  });

  group('delivery follows a contact to new relays', () {
    final peer = 'b' * 64;
    Nip01Event wrap() => Nip01Event(
      pubKey: 'a' * 64,
      kind: 1059,
      tags: [
        ['p', peer],
      ],
      content: '',
    );

    test('QR hint first, then their published list wins', () {
      fakeAsync((async) {
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.inboxes[peer] = ['wss://new.example'];
        s.rememberInboxRelays(peer, ['wss://old.example']);

        s.deliver(wrap());
        async.flushMicrotasks();
        s.deliver(wrap());
        async.flushMicrotasks();
        expect(b.signed, [
          ['wss://old.example'],
          ['wss://new.example'],
        ]);
      });
    });

    test('their list is saved: no lookup to wait for after a restart', () {
      fakeAsync((async) {
        var s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        backends.single.inboxes[peer] = ['wss://theirs.example'];
        s.deliver(wrap());
        async.flushMicrotasks();
        s.dispose();
        async.flushMicrotasks();

        // Next launch. A lookup would now answer "no list".
        s = makeService();
        async.flushMicrotasks();
        s.deliver(wrap());
        async.flushMicrotasks();
        expect(backends.last.signed, [
          ['wss://theirs.example'],
        ]);
      });
    });

    test('a saved list past an hour answers at once, and is refreshed for '
        'the next message', () {
      fakeAsync((async) {
        final then = DateTime.now().subtract(const Duration(hours: 3));
        db.putDoc('inbox_relays', {
          'id': peer,
          'relays': ['wss://saved.example'],
          'at': then.millisecondsSinceEpoch ~/ 1000,
        });
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.inboxes[peer] = ['wss://moved.example'];

        s.deliver(wrap());
        async.flushMicrotasks();
        s.deliver(wrap());
        async.flushMicrotasks();
        expect(b.signed, [
          ['wss://saved.example'],
          ['wss://moved.example'],
        ]);
      });
    });

    test('a saved list past a week is looked up again first', () {
      fakeAsync((async) {
        final then = DateTime.now().subtract(const Duration(days: 30));
        db.putDoc('inbox_relays', {
          'id': peer,
          'relays': ['wss://saved.example'],
          'at': then.millisecondsSinceEpoch ~/ 1000,
        });
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.inboxes[peer] = ['wss://moved.example'];

        s.deliver(wrap());
        async.flushMicrotasks();
        expect(b.signed, [
          ['wss://moved.example'],
        ]);
      });
    });

    test('the QR hint is saved too', () {
      fakeAsync((async) {
        var s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.rememberInboxRelays(peer, ['wss://hint.example']);
        async.flushMicrotasks();
        s.dispose();
        async.flushMicrotasks();

        s = makeService();
        async.flushMicrotasks();
        s.deliver(wrap());
        async.flushMicrotasks();
        expect(backends.last.signed, [
          ['wss://hint.example'],
        ]);
      });
    });

    test('all their relays refuse: look again past the cache, retry once', () {
      fakeAsync((async) {
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.inboxes[peer] = ['wss://old.example'];
        s.deliver(wrap());
        async.flushMicrotasks();

        // They failed over; our cached list is stale.
        b.down.add('wss://old.example');
        b.inboxes[peer] = ['wss://spare.example'];
        Object? error;
        s.deliver(wrap()).catchError((Object e) => error = e);
        async.flushMicrotasks();
        expect(error, isNull);
        expect(b.signed.last, ['wss://spare.example']);
      });
    });

    test('same list after the lookup: the failure stands', () {
      fakeAsync((async) {
        final s = makeService();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.inboxes[peer] = ['wss://old.example'];
        b.down.add('wss://old.example');
        Object? error;
        s.deliver(wrap()).catchError((Object e) => error = e);
        async.flushMicrotasks();
        expect(error, isA<StateError>());
        expect(b.signed, hasLength(1));
      });
    });
  });

  group('watching the inbox while locked', () {
    late List<FakeWatch> watches;
    late List<String> order;

    RelayService makeWatched() {
      watches = [];
      order = [];
      return RelayService(
        identity: identity,
        db: db,
        random: Random(0),
        backendFactory: (id, urls) {
          order.add('open main');
          final b = FakeBackend(urls);
          backends.add(b);
          return b;
        },
        watchFactory: (urls) {
          order.add('open watch');
          final w = FakeWatch(urls);
          watches.add(w);
          return w;
        },
      );
    }

    test('lock: key-less watch on the same relays, after the main backend '
        'is gone', () {
      fakeAsync((async) {
        final s = makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        final pubkey = identity.identity!.publicKey;

        s.watchInbox();
        expect(s.watching, isTrue);
        identity.forget();
        async.flushMicrotasks();

        expect(backends.single.disposed, isTrue);
        expect(watches.single.relays, defaultRelays);
        expect(watches.single.watched, [pubkey]);
        expect(s.relays, isEmpty, reason: 'the app sees no account online');
      });
    });

    test('reroute while locked: the watch reconnects too', () {
      fakeAsync((async) {
        final s = makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        final pubkey = identity.identity!.publicKey;
        s.watchInbox();
        identity.forget();
        async.flushMicrotasks();
        final before = watches.single;

        s.reroute();
        async.flushMicrotasks();

        expect(before.disposed, isTrue);
        expect(watches, hasLength(2));
        expect(watches.last.watched, [pubkey]);
        expect(s.watching, isTrue);
        expect(backends, hasLength(1), reason: 'still locked: no account');
      });
    });

    test('each gift wrap reported once, even from several relays', () {
      fakeAsync((async) {
        final s = makeWatched();
        final seen = <String>[];
        s.sealedArrivals.listen(seen.add);
        identity.restore(vector12);
        async.flushMicrotasks();
        s.watchInbox();
        identity.forget();
        async.flushMicrotasks();

        final w = watches.single;
        w.wraps.add(wrap('a'));
        w.wraps.add(wrap('a'));
        w.wraps.add(wrap('b'));
        async.flushMicrotasks();
        expect(seen, [wrap('a').id, wrap('b').id]);
      });
    });

    test('relays connecting later get the REQ; offline retries', () {
      fakeAsync((async) {
        final s = makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.watchInbox();
        identity.forget();
        async.flushMicrotasks();
        final w = watches.single;
        expect(w.watched, hasLength(1));

        w.emit({defaultRelays[0]: true});
        expect(w.watched, hasLength(2));
        w.emit({defaultRelays[0]: true});
        expect(w.watched, hasLength(2), reason: 'nothing new');

        w.emit({defaultRelays[0]: false});
        async.elapse(const Duration(minutes: 2));
        expect(w.reconnects, greaterThan(0));
      });
    });

    test('unlock: watch closed before the main backend reopens', () {
      fakeAsync((async) {
        final s = makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.watchInbox();
        identity.forget();
        async.flushMicrotasks();

        identity.hydrate();
        async.flushMicrotasks();
        expect(s.watching, isFalse);
        expect(watches.single.disposed, isTrue);
        expect(order, ['open main', 'open watch', 'open main']);
        expect(backends, hasLength(2));
      });
    });

    test('stopWatching (panic while locked) closes it for good', () {
      fakeAsync((async) {
        final s = makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.watchInbox();
        identity.forget();
        async.flushMicrotasks();

        s.stopWatching();
        identity.wipe();
        async
          ..flushMicrotasks()
          ..elapse(const Duration(minutes: 5));
        expect(watches.single.disposed, isTrue);
        expect(watches, hasLength(1));
        expect(watches.single.reconnects, 0);
      });
    });

    test('no watch unless asked before the identity goes', () {
      fakeAsync((async) {
        makeWatched();
        identity.restore(vector12);
        async.flushMicrotasks();
        identity.forget();
        async.flushMicrotasks();
        expect(watches, isEmpty);
      });
    });
  });

  group('through the outbox', () {
    final peer = 'b' * 64;
    late FakeOutbox outbox;
    late Set<String> forged;

    setUp(() {
      outbox = FakeOutbox();
      forged = {};
    });

    RelayService makeIsolated() => RelayService(
      identity: identity,
      db: db,
      random: Random(0),
      outbox: outbox,
      verify: (e) async => !forged.contains(e.id),
      backendFactory: (id, urls) {
        final b = FakeBackend(urls);
        backends.add(b);
        return b;
      },
    );

    Nip01Event wrapFor(String recipient) => Nip01Event(
      pubKey: 'a' * 64,
      kind: 1059,
      tags: [
        ['p', recipient],
      ],
      content: '',
    );

    Nip01Event list(String author, List<String> relays, {int at = 1000}) =>
        Nip01Event(
          pubKey: author,
          kind: 10050,
          tags: [
            for (final r in relays) ['relay', r],
          ],
          content: '',
          createdAt: at,
        );

    test('a gift wrap for someone else never uses the inbox connections', () {
      fakeAsync((async) {
        final s = makeIsolated();
        identity.restore(vector12);
        async.flushMicrotasks();
        outbox.held.add(list(peer, ['wss://theirs.example']));

        s.deliver(wrapFor(peer));
        async.flushMicrotasks();

        expect(outbox.published, [
          ['wss://theirs.example'],
        ]);
        expect(outbox.asked.single['authors'], [peer]);
        expect(backends.single.signed, isEmpty);
      });
    });

    test('no list published: our relays, still through the outbox', () {
      fakeAsync((async) {
        final s = makeIsolated();
        identity.restore(vector12);
        async.flushMicrotasks();
        s.deliver(wrapFor(peer));
        async.flushMicrotasks();
        expect(outbox.published, [defaultRelays]);
        expect(backends.single.signed, isEmpty);
      });
    });

    test('a list not signed by the contact is ignored', () {
      fakeAsync((async) {
        final s = makeIsolated();
        identity.restore(vector12);
        async.flushMicrotasks();
        final fake = list(peer, ['wss://forged.example'], at: 3000);
        forged.add(fake.id);
        outbox.held.addAll([
          list('e' * 64, ['wss://trap.example'], at: 2000),
          fake,
          list(peer, ['wss://theirs.example']),
        ]);

        s.deliver(wrapFor(peer));
        async.flushMicrotasks();
        expect(outbox.published, [
          ['wss://theirs.example'],
        ]);
      });
    });

    test('our own copy: later, to a few of our relays, on the inbox '
        'connections', () {
      fakeAsync((async) {
        final s = makeIsolated();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        b.emit({for (final r in defaultRelays) r: true});
        async.flushMicrotasks();

        s.deliver(wrapFor(identity.identity!.publicKey));
        async.flushMicrotasks();
        expect(b.signed, isEmpty, reason: 'not right behind the peer copy');

        async.elapse(const Duration(seconds: 61));
        expect(outbox.published, isEmpty);
        expect(b.signed.single, hasLength(3));
        expect(defaultRelays, containsAll(b.signed.single!));
      });
    });

    test('a copy still waiting is dropped with the account', () {
      fakeAsync((async) {
        final s = makeIsolated();
        identity.restore(vector12);
        async.flushMicrotasks();
        final b = backends.single;
        s.deliver(wrapFor(identity.identity!.publicKey));
        async.flushMicrotasks();

        identity.wipe();
        async
          ..flushMicrotasks()
          ..elapse(const Duration(minutes: 2));
        expect(b.signed, isEmpty);
        expect(outbox.resets, greaterThan(0), reason: 'its sockets go too');
      });
    });
  });
}
