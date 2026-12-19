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

`watch()` reconnects on its own after network failures and resumes where it
left off. Keep the last resume token to continue after a restart:

```dart
final sub = users
    .watch(
      resumeAfter: savedToken,                 // optional
      onResumeToken: (t) => savedToken = t,    // persist durably
    )
    .listen((change) {
      if (change['operationType'] == 'resync') {
        reloadEverything(); // offline longer than the oplog window
        return;
      }
      print('${change['operationType']} ${change['documentKey']}');
    });

await sub.cancel(); // stops the server stream at once
```

A resumed stream can repeat the last change, so apply changes idempotently.
