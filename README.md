# mongorpc_dart

Dart client for MongoRPC - a gRPC proxy for MongoDB.

## Installation

Add dependencies to your `pubspec.yaml`:

```yaml
dependencies:
  mongorpc_dart:
    git:
      url: https://github.com/mongorpc/mongorpc-dart.git
      ref: v1.0.0
```

## Quick Start

```dart
import 'package:mongorpc_dart/mongorpc_dart.dart';

void main() async {
  // Connect
  final client = MongoRPC('localhost:50051');

  final users = client.database('mydb').collection('users');

  // Insert
  final id = await users.insertOne({
    'name': 'Alice',
    'age': 30,
  });

  // Find by ID
  final doc = await users.findById(id);
  print(doc);

  // Find with filter
  final results = await users.find({
    'age': {'$gte': 21},
  });

  // Update
  await users.updateById(id, {
    '\$set': {'verified': true},
  });

  // Delete
  await users.deleteById(id);

  await client.close();
}
```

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
