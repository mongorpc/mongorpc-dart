## Unreleased

- **Security: TLS by default.** `MongoRPC` and `MongoRPCAdminClient` defaulted to plaintext (`secure: false`), so tokens and admin secrets crossed the network unencrypted unless you opted in. `secure` is now nullable: left null, TLS is used for every host except loopback. `secure: false` is the explicit plaintext opt-in. **Behaviour change:** plaintext to a non-loopback host now needs `secure: false`.
- Added `caCertificate` (PEM bytes of a private CA) and `serverName` to `MongoRPC` and `AdminClientConfig`.
- Fixed: IPv6 addresses such as `[::1]:50051` are parsed correctly.
- Fixed: `find()` ignored `sort` and `skip`. It now runs through `RunQuery`, which applies sort, skip and limit on every server version.
- README: install from pub.dev, sign in with a JWT.

## 2.0.0

Released 2026-12-19.

- **Idempotent writes.** `insertOne`, `insertMany`, `updateById`, `updateOne`, `updateMany`, `deleteById`, `deleteOne` and `deleteMany` take an optional `idempotencyKey`; a v2.0 server applies a write with a given key once and returns the first result to retries. Generated code regenerated with protoc_plugin 25; `protobuf` now `^6.1.0`.
- **Resumable `watch()`**: reconnects with exponential backoff after network failures and continues from the last resume token it received (including server heartbeats). With `await for`, `onResumeToken` reports a token only after the change before it was handled. Emits `{'operationType': 'resync'}` when the server can no longer resume, once the fresh stream is open so a re-read after it misses nothing (with `reconnect: false` the `OUT_OF_RANGE` error is thrown instead). New parameters `resumeAfter`, `startAfter`, `reconnect` and `onResumeToken`; events carry `resumeToken` and `clusterTime`.
- `onSnapshot` and `onQuerySnapshot` re-read after a resync. A failed read now ends the listener with the error instead of reporting the document as deleted or stalling.
- `client.close()` ends watches that are waiting to reconnect.
- Bytes are returned as `Uint8List` and `DateTime` values are sent as timestamps, so both round-trip.
- Fixed: cancelling a `watch()`, `onSnapshot()` or `onQuerySnapshot()` subscription hung until the next change arrived, and kept the call open so `close()` hung too.
- Fixed: `onSnapshot` never reported changes; its `{'$oid': ...}` `$match` matched nothing.
- Fixed: 32-bit integers, bytes and timestamps from the server were read as `null`.

## 1.0.0

- **Initial Stable Release**.
- Feature: Added `AdminClient` for managing collections and indexes.
- Feature: Real-time support with `onQuerySnapshot`.
- Feature: Full CRUD implementation via gRPC.
- Fix: Resolved dependency conflicts with `protobuf` and `grpc` package versions.
