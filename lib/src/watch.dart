import 'dart:async';
import 'dart:math';

import 'package:grpc/grpc.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/mongorpc.pb.dart';

/// Error codes a reconnect cannot fix.
const _fatalCodes = {
  StatusCode.unauthenticated,
  StatusCode.permissionDenied,
  StatusCode.invalidArgument,
  StatusCode.unimplemented,
  StatusCode.notFound,
  StatusCode.failedPrecondition,
};

final _random = Random();

/// Wraps a server stream so that cancelling it returns at once. Cancelling a
/// grpc-dart [ResponseStream] waits for the call to finish, which for a
/// change stream that the server keeps open never happens, so
/// `subscription.cancel()` on a watch used to hang.
Stream<T> cancelWithoutWaiting<T>(ResponseStream<T> response) {
  StreamSubscription<T>? sub;
  late final StreamController<T> controller;
  controller = StreamController<T>(
    sync: true,
    onListen: () {
      sub = response.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
    },
    onPause: () => sub?.pause(),
    onResume: () => sub?.resume(),
    onCancel: () {
      // Neither call is awaited: returning nothing lets cancel() finish now.
      response.cancel();
      sub?.cancel().ignore();
    },
  );
  return controller.stream;
}

/// Marks the end of one server stream in the response queue.
class _Ended {
  final Object? error;
  _Ended(this.error);
}

/// Runs a change stream that survives disconnects, following the server's
/// resume protocol: keep the latest token from every response, reconnect
/// with backoff after transient failures, and emit
/// `{'operationType': 'resync'}` when the server returns `OUT_OF_RANGE`.
///
/// Items are handed over only while the listener is not paused, and a token
/// is reported to [onResumeToken] only when the listener is ready for more:
/// with `await for` (which pauses while its body runs) a reported token
/// never skips a change whose handling had not finished.
///
/// [open] opens one server stream starting after `token` (null: from now).
/// [isClosed] says whether the client was closed, which ends the stream
/// instead of retrying. [onReset] runs after `OUT_OF_RANGE`, before the
/// fresh stream opens, so the caller can drop any other start point (such as
/// `startAfter`) that the server rejected. Cancelling the returned stream cancels the server
/// call at once.
Stream<Map<String, dynamic>> resumableWatch(
  Stream<WatchResponse> Function(List<int>? token) open, {
  required Map<String, dynamic> Function(ChangeEvent) toEvent,
  List<int>? resumeAfter,
  bool reconnect = true,
  void Function(List<int> token)? onResumeToken,
  bool Function()? isClosed,
  void Function()? onReset,
  Duration initialDelay = const Duration(milliseconds: 500),
  Duration maxDelay = const Duration(seconds: 30),
  int? maxAttempts,
}) {
  var token = resumeAfter;
  var attempt = 0;
  var cancelled = false;
  // Set after OUT_OF_RANGE. The resync marker waits until the fresh stream
  // has answered, so a re-read that follows it cannot miss changes made
  // while the new stream was opening.
  var pendingResync = false;
  // The token of the last item handed over, reported once the listener is
  // ready for the next one.
  List<int>? unacked;
  // Responses and stream ends not yet processed, in order.
  final queue = <Object>[];
  StreamSubscription<WatchResponse>? current;
  Timer? retry;
  late final StreamController<Map<String, dynamic>> controller;

  bool done() => cancelled || controller.isClosed;

  void finish([Object? error]) {
    current?.cancel().ignore();
    current = null;
    queue.clear();
    if (controller.isClosed) return;
    if (error != null) controller.addError(error);
    controller.close();
  }

  late void Function() connect;

  void ended(Object? error) {
    if (done()) return;
    if (isClosed?.call() ?? false) {
      finish(error);
      return;
    }
    if (error is GrpcError && error.code == StatusCode.outOfRange) {
      if (!reconnect) {
        finish(error);
        return;
      }
      // The resume point left the oplog: start fresh, and tell the caller
      // once the new stream is open.
      token = null;
      attempt = 0;
      pendingResync = true;
      onReset?.call();
      unacked = null;
      connect();
      return;
    }
    if (error is GrpcError && _fatalCodes.contains(error.code)) {
      finish(error);
      return;
    }
    if (!reconnect) {
      finish(error);
      return;
    }
    attempt++;
    if (maxAttempts != null && attempt > maxAttempts) {
      finish(error ?? StateError('change stream closed'));
      return;
    }
    final base = min(
      maxDelay.inMicroseconds,
      initialDelay.inMicroseconds * pow(2, min(attempt - 1, 16)).toInt(),
    );
    retry = Timer(
      Duration(microseconds: base ~/ 2 + _random.nextInt(base ~/ 2 + 1)),
      connect,
    );
  }

  void process(WatchResponse resp) {
    // Called only while the listener is ready, so it has finished the item
    // before: that item's token is safe now.
    if (unacked != null) {
      onResumeToken?.call(unacked!);
      unacked = null;
    }
    final hasToken = resp.resumeToken.isNotEmpty;
    if (hasToken) token = resp.resumeToken;
    if (pendingResync) {
      pendingResync = false;
      controller.add({'operationType': 'resync'});
      if (resp.hasEvent()) {
        queue.insert(0, resp); // deliver it after the resync marker
      } else if (hasToken) {
        unacked = resp.resumeToken; // safe once the re-read is done
      }
      return;
    }
    if (resp.hasEvent()) {
      final event = toEvent(resp.event);
      if (token != null) event['resumeToken'] = token;
      if (hasToken) unacked = resp.resumeToken;
      controller.add(event); // sync controller: delivered before we go on
      if (resp.event.operationType == ChangeEventType.INVALIDATE) finish();
    } else if (hasToken) {
      onResumeToken?.call(resp.resumeToken);
    }
  }

  void pump() {
    while (queue.isNotEmpty && !controller.isPaused && !done()) {
      final item = queue.removeAt(0);
      if (item is _Ended) {
        ended(item.error);
      } else {
        process(item as WatchResponse);
      }
    }
  }

  connect = () {
    retry = null;
    if (done()) return;
    if (isClosed?.call() ?? false) {
      finish();
      return;
    }
    late final StreamSubscription<WatchResponse> sub;
    sub = open(token).listen(
      (resp) {
        attempt = 0;
        queue.add(resp);
        pump();
      },
      onError: (Object e) {
        if (identical(current, sub)) current = null;
        queue.add(_Ended(e));
        pump();
      },
      onDone: () {
        if (identical(current, sub)) current = null;
        queue.add(_Ended(null));
        pump();
      },
      cancelOnError: true,
    );
    current = sub;
    // Keep a paused listener paused across reconnects.
    if (controller.isPaused) sub.pause();
  };

  controller = StreamController<Map<String, dynamic>>(
    sync: true,
    onListen: connect,
    onPause: () => current?.pause(),
    onResume: () {
      pump();
      current?.resume();
    },
    onCancel: () {
      cancelled = true;
      retry?.cancel();
      current?.cancel().ignore();
      current = null;
      queue.clear();
    },
  );
  return controller.stream;
}
