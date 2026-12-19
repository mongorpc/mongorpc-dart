# mongorpc_dart

Dart and Flutter client for [MongoRPC](https://github.com/mongorpc/mongorpc), the open-source API layer for the MongoDB you already run. Docs: [mongorpc.github.io/docs](https://mongorpc.github.io/docs/).

## Installation

```bash
dart pub add mongorpc_dart   # or: flutter pub add mongorpc_dart
```

The package is on [pub.dev](https://pub.dev/packages/mongorpc_dart). It speaks gRPC over HTTP/2, so it works in Flutter apps on iOS, Android, macOS, Windows and Linux, and in Dart servers and CLIs. For Flutter web, call the server through [`@mongorpc/client`](https://github.com/mongorpc/mongorpc-js) or the Connect JSON API.

## Quick Start

```dart
import 'package:mongorpc_dart/mongorpc_dart.dart';

void main() async {
  // Connect. The JWT comes from your identity provider; the server
  // verifies it (--jwt-secret) and its `sub` is `auth.userId` in rules.
  final client = MongoRPC('localhost:50051', token: jwt);
  // Remote hosts use TLS automatically: MongoRPC('api.example.com:443', token: jwt)

  final users = client.database('mydb').collection('users');

  // Insert
  final id = await users.insertOne({
    'name': 'Alice',
    'age': 30,
  });

  // Find by ID
  final doc = await users.findById(id);
  print(doc);

  // Find with filter, sort and limit
  final results = await users.find(
    {
      'age': {'\$gte': 21},
    },
    sort: {'age': -1},
    limit: 10,
  );

  // Update
  await users.updateById(id, {
    '\$set': {'verified': true},
  });

  // Delete
  await users.deleteById(id);

  await client.close();
}
```

## Connecting securely

The client uses TLS with the system trust store for every host except loopback addresses (`localhost`, `127.0.0.1`, `::1`), so API keys and tokens are never sent in plaintext over the network. A local dev server needs no setup.

```dart
// Remote server: TLS by default.
final client = MongoRPC('api.example.com:443', token: jwt);

// Server with a private or self-signed CA.
final client = MongoRPC(
  'mongorpc.internal:50051',
  caCertificate: File('/etc/mongorpc/ca.pem').readAsBytesSync(),
  token: jwt,
);

// Plaintext to a non-loopback host, e.g. a dev server on your LAN.
// Credentials travel unencrypted.
final client = MongoRPC('192.168.1.20:50051', secure: false);
```

`secure: true` forces TLS on loopback too, and `serverName:` checks the certificate against a different name than the one you dial. `AdminClientConfig` takes the same `secure`, `caCertificate` and `serverName` options.

## Real-time updates

`watch()` reconnects on its own after network failures and resumes from the
last resume token it received. Keep that token to continue after a restart.
Use `await for`, which waits for each change to be handled before taking the
next one: `onResumeToken` then reports a token only after the change before
it was fully handled, so a saved token never skips unfinished work.

```dart
await for (final change in users.watch(
  resumeAfter: savedToken,                     // optional
  onResumeToken: (t) => savedToken = t,        // persist durably
)) {
  if (change['operationType'] == 'resync') {
    await reloadEverything(); // offline longer than the oplog window
    continue;
  }
  await apply(change); // finish before the next change is delivered
}
```

Leaving the loop (or cancelling a `listen` subscription) stops the server
stream at once, and `client.close()` ends any watch that is waiting to
reconnect. With a plain `listen` callback, tokens are reported as changes are
delivered, not when your async work finishes.

A resumed stream can repeat the last change, so apply changes idempotently.

## Retry-safe writes

Every write takes an optional `idempotencyKey`. A v2.0 server applies a write with a given key at most once and returns the first result to retries, so `$inc` is safe to retry:

```dart
final key = const Uuid().v4(); // or any unique string
await counters.updateById(id, {'\$inc': {'views': 1}}, idempotencyKey: key);
```

## Examples

See [mongorpc/examples](https://github.com/mongorpc/examples/tree/master/dart) for a runnable app.
