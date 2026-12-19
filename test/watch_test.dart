import 'dart:async';

import 'package:grpc/grpc.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/mongorpc.pb.dart';
import 'package:mongorpc_dart/src/watch.dart';
import 'package:test/test.dart';

WatchResponse heartbeat(int t) => WatchResponse(resumeToken: [t]);
WatchResponse insert(int t) => WatchResponse(
  resumeToken: [t],
  event: ChangeEvent(operationType: ChangeEventType.INSERT),
);

/// Scripted server: each entry is the responses of one stream plus the
/// error that ends it (null: the stream then hangs).
class Script {
  final List<(List<WatchResponse>, Object?)> streams;
  final List<List<int>?> starts = [];
  Script(this.streams);

  Stream<WatchResponse> open(List<int>? token) async* {
    starts.add(token);
    if (streams.isEmpty) {
      await Completer<void>().future; // hang
    }
    final (resps, err) = streams.removeAt(0);
    for (final r in resps) {
      yield r;
    }
    if (err != null) throw err;
    await Completer<void>().future;
  }
}

Map<String, dynamic> toEvent(ChangeEvent e) => {
  'operationType': e.operationType == ChangeEventType.INSERT
      ? 'insert'
      : 'other',
};

void main() {
  const fast = Duration(milliseconds: 1);

  test('resumes from the last token, heartbeats included', () async {
    final s = Script([
      ([heartbeat(1), insert(2), heartbeat(3)], GrpcError.unavailable('down')),
      ([insert(4)], null),
    ]);
    final tokens = <int>[];
    final events = await resumableWatch(
      s.open,
      toEvent: toEvent,
      initialDelay: fast,
      onResumeToken: (t) => tokens.add(t.first),
    ).take(2).toList();
    expect(events.map((e) => e['resumeToken']), [
      [2],
      [4],
    ]);
    expect(s.starts, [
      null,
      [3],
    ]);
    expect(tokens, [1, 2, 3]);
  });

  test('emits resync and starts fresh on OUT_OF_RANGE', () async {
    final s = Script([
      ([insert(1)], GrpcError.outOfRange('gone')),
      ([insert(9)], null),
    ]);
    final events = await resumableWatch(
      s.open,
      toEvent: toEvent,
      initialDelay: fast,
    ).take(3).toList();
    expect(events.map((e) => e['operationType']), [
      'insert',
      'resync',
      'insert',
    ]);
    expect(s.starts[1], isNull);
  });

  test('emits resync only after the fresh stream answers', () async {
    final s = Script([
      ([], GrpcError.outOfRange('gone')),
      ([heartbeat(5)], null),
    ]);
    final first = await resumableWatch(
      s.open,
      toEvent: toEvent,
      initialDelay: fast,
    ).first;
    expect(first['operationType'], 'resync');
    expect(s.starts.length, 2);
  });

  test('throws OUT_OF_RANGE when reconnect is false', () async {
    final s = Script([([], GrpcError.outOfRange('gone'))]);
    await expectLater(
      resumableWatch(s.open, toEvent: toEvent, reconnect: false).toList(),
      throwsA(
        isA<GrpcError>().having((e) => e.code, 'code', StatusCode.outOfRange),
      ),
    );
    expect(s.starts.length, 1);
  });

  test('throws errors a reconnect cannot fix', () async {
    final s = Script([([], GrpcError.permissionDenied('no'))]);
    expect(
      resumableWatch(s.open, toEvent: toEvent, initialDelay: fast).toList(),
      throwsA(
        isA<GrpcError>().having(
          (e) => e.code,
          'code',
          StatusCode.permissionDenied,
        ),
      ),
    );
  });

  test('does not reconnect when reconnect is false', () async {
    final s = Script([([], GrpcError.unavailable('down'))]);
    await expectLater(
      resumableWatch(s.open, toEvent: toEvent, reconnect: false).toList(),
      throwsA(isA<GrpcError>()),
    );
    expect(s.starts.length, 1);
  });

  test('cancelling returns at once while only heartbeats arrive', () async {
    final controller = StreamController<WatchResponse>();
    var cancelled = false;
    controller.onCancel = () => cancelled = true;
    final sub = resumableWatch(
      (_) => controller.stream,
      toEvent: toEvent,
    ).listen((_) {});
    controller.add(heartbeat(1));
    await Future<void>.delayed(Duration.zero);
    await sub.cancel().timeout(const Duration(seconds: 1));
    expect(cancelled, isTrue);
  });

  test('reports a token only when an await-for body has finished', () async {
    final server = StreamController<WatchResponse>();
    final tokens = <int>[];
    final handled = <int>[];
    final release = Completer<void>();
    final done = () async {
      await for (final e in resumableWatch(
        (_) => server.stream,
        toEvent: toEvent,
        onResumeToken: (t) => tokens.add(t.first),
      )) {
        await release.future; // still handling the event
        handled.add((e['resumeToken'] as List<int>).first);
        if (handled.length == 2) break;
      }
    }();
    server.add(insert(1));
    server.add(heartbeat(2));
    server.add(insert(3));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(tokens, isEmpty); // event 1 is still being handled
    release.complete();
    await done;
    expect(handled, [1, 3]);
    expect(tokens, [1, 2]); // 3 waits for the next item
  });

  test('closing the client ends the stream instead of retrying', () async {
    var closed = false;
    var opens = 0;
    final events = resumableWatch(
      (_) {
        opens++;
        closed = true;
        return Stream<WatchResponse>.error(GrpcError.unavailable('down'));
      },
      toEvent: toEvent,
      initialDelay: const Duration(milliseconds: 1),
      isClosed: () => closed,
    );
    await expectLater(events.toList(), throwsA(isA<GrpcError>()));
    expect(opens, 1);
  });

  test('OUT_OF_RANGE calls onReset before the fresh open', () async {
    final s = Script([
      ([], GrpcError.outOfRange('gone')),
      ([heartbeat(5)], null),
    ]);
    var resets = 0;
    final first = await resumableWatch(
      (t) {
        if (s.starts.isNotEmpty) expect(resets, 1);
        return s.open(t);
      },
      toEvent: toEvent,
      initialDelay: const Duration(milliseconds: 1),
      onReset: () => resets++,
    ).first;
    expect(first['operationType'], 'resync');
    expect(resets, 1);
  });
}
