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

/// Runs a change stream that survives disconnects, following the server's
/// resume protocol: keep the latest token from every response, reconnect
/// with backoff after transient failures, and emit
/// `{'operationType': 'resync'}` when the server returns `OUT_OF_RANGE`.
///
/// [open] opens one server stream starting after `token` (null: from now).
/// Cancelling the returned stream cancels the server call at once.
Stream<Map<String, dynamic>> resumableWatch(
  Stream<WatchResponse> Function(List<int>? token) open, {
  required Map<String, dynamic> Function(ChangeEvent) toEvent,
  List<int>? resumeAfter,
  bool reconnect = true,
  void Function(List<int> token)? onResumeToken,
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
  StreamSubscription<WatchResponse>? current;
  Timer? retry;
  late final StreamController<Map<String, dynamic>> controller;

  void finish([Object? error]) {
    if (controller.isClosed) return;
    if (error != null) controller.addError(error);
    controller.close();
  }

  late void Function() connect;

  void ended(Object? error) {
    current = null;
    if (cancelled || controller.isClosed) return;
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

  connect = () {
    retry = null;
    if (cancelled) return;
    late final StreamSubscription<WatchResponse> sub;
    sub = open(token).listen(
      (resp) {
        attempt = 0;
        if (pendingResync) {
          pendingResync = false;
          controller.add({'operationType': 'resync'});
          if (cancelled || controller.isClosed) return;
        }
        final hasToken = resp.resumeToken.isNotEmpty;
        if (hasToken) token = resp.resumeToken;
        if (resp.hasEvent()) {
          final event = toEvent(resp.event);
          if (token != null) event['resumeToken'] = token;
          controller.add(event); // sync controller: delivered before we go on
          if (hasToken) onResumeToken?.call(token!);
          if (resp.event.operationType == ChangeEventType.INVALIDATE) {
            sub.cancel().ignore();
            current = null;
            finish();
          }
        } else if (hasToken) {
          onResumeToken?.call(token!);
        }
      },
      onError: (Object e) => ended(e),
      onDone: () => ended(null),
      cancelOnError: true,
    );
    current = sub;
  };

  controller = StreamController<Map<String, dynamic>>(
    sync: true,
    onListen: connect,
    onPause: () => current?.pause(),
    onResume: () => current?.resume(),
    onCancel: () {
      cancelled = true;
      retry?.cancel();
      current?.cancel().ignore();
      current = null;
    },
  );
  return controller.stream;
}
