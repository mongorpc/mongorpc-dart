## Unreleased

- **Resumable `watch()`**: reconnects with exponential backoff after network failures and continues from the last resume token (including server heartbeats), so no change is missed. Emits `{'operationType': 'resync'}` when the server can no longer resume, once the fresh stream is open so a re-read after it misses nothing (with `reconnect: false` the `OUT_OF_RANGE` error is thrown instead). New parameters `resumeAfter`, `startAfter`, `reconnect` and `onResumeToken`; events carry `resumeToken` and `clusterTime`.
- `onSnapshot` and `onQuerySnapshot` re-read after a resync.
- Fixed: cancelling a `watch()`, `onSnapshot()` or `onQuerySnapshot()` subscription hung until the next change arrived, and kept the call open so `close()` hung too.
- Fixed: `onSnapshot` never reported changes; its `{'$oid': ...}` `$match` matched nothing.
- Fixed: 32-bit integers, bytes and timestamps from the server were read as `null`.

## 1.0.0

- **Initial Stable Release**.
- Feature: Added `AdminClient` for managing collections and indexes.
- Feature: Real-time support with `onQuerySnapshot`.
- Feature: Full CRUD implementation via gRPC.
- Fix: Resolved dependency conflicts with `protobuf` and `grpc` package versions.
