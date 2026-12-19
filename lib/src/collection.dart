import 'dart:async';

import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import 'package:mongorpc_dart/src/client.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/mongorpc.pbgrpc.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/value.pb.dart' as pb;
import 'package:mongorpc_dart/src/gen/mongorpc/v1/aggregation.pb.dart' as agg;
import 'package:mongorpc_dart/src/gen/mongorpc/v1/document.pb.dart' as doc;
import 'package:mongorpc_dart/src/gen/mongorpc/v1/document.pbenum.dart'
    as docenum;
import 'package:mongorpc_dart/src/gen/mongorpc/v1/query.pb.dart' as q;
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:protobuf/well_known_types/google/protobuf/wrappers.pb.dart'
    show Int64Value;
import 'package:mongorpc_dart/src/utils.dart';
import 'package:mongorpc_dart/src/watch.dart';

class Collection {
  final MongoRPC client;
  final String database;
  final String name;

  Collection(this.client, this.database, this.name);

  Future<Map<String, dynamic>?> findById(String id) async {
    try {
      final response = await client.client.getDocument(
        GetDocumentRequest(
          database: database,
          collection: name,
          id: pb.ObjectId(hex: id),
        ),
        options: client.options,
      );
      return fromProtoDocument(response.document);
    } catch (e) {
      // TODO: Handle not found errors gracefully
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> find(
    Map<String, dynamic> filter, {
    int? limit,
    int? skip,
    Map<String, dynamic>? sort,
  }) async {
    // RunQuery supports sort, skip and limit on every server version.
    final query = q.Query(
      database: database,
      collection: name,
      filter: toProtoFilter(filter),
      sort: toSortOrders(sort),
    );
    if (skip != null && skip > 0) query.skip = Int64(skip);
    if (limit != null && limit > 0) {
      query.limit = Int64Value(value: Int64(limit));
    }

    final stream = client.client.runQuery(
      RunQueryRequest(query: query),
      options: client.options,
    );
    return [
      await for (final r in stream)
        if (r.hasDocument()) fromProtoDocument(r.document),
    ];
  }

  Future<Map<String, dynamic>?> findOne(Map<String, dynamic> filter) async {
    final results = await find(filter, limit: 1);
    if (results.isEmpty) return null;
    return results.first;
  }

  /// Writes take an optional [idempotencyKey]: a v2.0 server applies a write
  /// with a given key at most once and returns the first result to retries,
  /// so `\$inc` and `\$push` are safe to retry. Use a new random key per
  /// logical write and resend it on retry.
  Future<String> insertOne(
    Map<String, dynamic> document, {
    String? idempotencyKey,
  }) async {
    final response = await client.client.createDocument(
      CreateDocumentRequest(
        database: database,
        collection: name,
        document: toProtoDocument(document),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
    return response.document.id.hex;
  }

  Future<List<String>> insertMany(
    List<Map<String, dynamic>> documents, {
    String? idempotencyKey,
  }) async {
    final response = await client.client.insertMany(
      InsertManyRequest(
        database: database,
        collection: name,
        documents: documents.map((d) => toProtoDocument(d)),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
    return response.insertedIds.map((id) => id.hex).toList();
  }

  Future<void> updateOne(
    Map<String, dynamic> filter,
    Map<String, dynamic> update, {
    String? idempotencyKey,
  }) async {
    // Naive implementation: find first, then update by ID.
    // Real implementation should probably use UpdateMany with limit if supported,
    // or FindOne then UpdateDocument.
    final doc = await findOne(filter);
    if (doc != null && doc.containsKey('_id')) {
      await updateById(
        doc['_id'] as String,
        update,
        idempotencyKey: idempotencyKey,
      );
    }
  }

  Future<void> updateById(
    String id,
    Map<String, dynamic> update, {
    String? idempotencyKey,
  }) async {
    await client.client.updateDocument(
      UpdateDocumentRequest(
        database: database,
        collection: name,
        id: pb.ObjectId(hex: id),
        update: toProtoUpdate(update),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
  }

  Future<void> updateMany(
    Map<String, dynamic> filter,
    Map<String, dynamic> update, {
    String? idempotencyKey,
  }) async {
    await client.client.updateMany(
      UpdateManyRequest(
        database: database,
        collection: name,
        filter: toProtoFilter(filter),
        update: toProtoUpdate(update),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
  }

  Future<void> deleteById(String id, {String? idempotencyKey}) async {
    await client.client.deleteDocument(
      DeleteDocumentRequest(
        database: database,
        collection: name,
        id: pb.ObjectId(hex: id),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
  }

  Future<void> deleteOne(
    Map<String, dynamic> filter, {
    String? idempotencyKey,
  }) async {
    final doc = await findOne(filter);
    if (doc != null && doc.containsKey('_id')) {
      await deleteById(doc['_id'] as String, idempotencyKey: idempotencyKey);
    }
  }

  Future<void> deleteMany(
    Map<String, dynamic> filter, {
    String? idempotencyKey,
  }) async {
    await client.client.deleteMany(
      DeleteManyRequest(
        database: database,
        collection: name,
        filter: toProtoFilter(filter),
        idempotencyKey: idempotencyKey,
      ),
      options: client.options,
    );
  }

  Future<int> countDocuments(Map<String, dynamic> filter) async {
    final response = await client.client.countDocuments(
      CountDocumentsRequest(
        database: database,
        collection: name,
        filter: toProtoFilter(filter),
      ),
      options: client.options,
    );
    return response.count.toInt();
  }

  Future<List<Map<String, dynamic>>> aggregate(
    List<Map<String, dynamic>> pipeline,
  ) async {
    final stages = pipeline.map((stage) {
      final mapValue = pb.MapValue();
      mapValue.fields.addAll(stage.map((k, v) => MapEntry(k, toProtoValue(v))));
      return agg.PipelineStage(raw: mapValue);
    }).toList();

    final responseStream = client.client.aggregate(
      AggregateRequest(
        pipeline: agg.AggregationPipeline(
          database: database,
          collection: name,
          stages: stages,
        ),
      ),
      options: client.options,
    );

    final results = <Map<String, dynamic>>[];
    await for (final resp in responseStream) {
      if (resp.hasDocument()) {
        results.add(fromProtoDocument(resp.document));
      }
    }
    return results;
  }

  /// Watches the collection for changes.
  ///
  /// The stream is resumable: after a network failure it reconnects with
  /// exponential backoff (0.5s doubling to 30s, with jitter) and continues
  /// from the last resume token it received. Each event carries
  /// its `resumeToken`; pass one as [resumeAfter] to continue a stream from a
  /// previous session, and use [onResumeToken] to persist the latest token
  /// (it also receives heartbeat tokens). Consumed with `await for`, a token
  /// is reported only once the change before it was handled.
  ///
  /// When the server can no longer resume (the client was away longer than
  /// the oplog window), the stream emits `{'operationType': 'resync'}`:
  /// re-read your data. A resumed stream can repeat the last change, so
  /// apply changes idempotently by `documentKey`.
  Stream<Map<String, dynamic>> watch({
    List<Map<String, dynamic>>? pipeline,
    int? batchSize,
    String? fullDocument,
    List<int>? resumeAfter,
    List<int>? startAfter,
    bool reconnect = true,
    void Function(List<int> token)? onResumeToken,
  }) {
    final req = WatchRequest(database: database, collection: name);

    if (pipeline != null) {
      req.pipeline.addAll(
        pipeline.map((stage) {
          final mapValue = pb.MapValue();
          mapValue.fields.addAll(
            stage.map((k, v) => MapEntry(k, toProtoValue(v))),
          );
          return agg.PipelineStage(raw: mapValue);
        }),
      );
    }

    req.options = ChangeStreamOptions();
    if (batchSize != null) req.options.batchSize = batchSize;
    if (fullDocument != null) {
      switch (fullDocument) {
        case 'updateLookup':
          req.options.fullDocument = FullDocument.UPDATE_LOOKUP;
          break;
        case 'whenAvailable':
          req.options.fullDocument = FullDocument.WHEN_AVAILABLE;
          break;
        case 'required':
          req.options.fullDocument = FullDocument.REQUIRED;
          break;
        default:
          req.options.fullDocument = FullDocument.FULL_DOCUMENT_UNSPECIFIED;
      }
    }
    if (startAfter != null) req.options.startAfter = startAfter;

    return resumableWatch(
      (token) {
        if (token != null) {
          req.options.resumeAfter = token;
          req.options.clearStartAfter();
        } else {
          req.options.clearResumeAfter();
        }
        return cancelWithoutWaiting(
          client.client.watch(req, options: client.options),
        );
      },
      resumeAfter: resumeAfter,
      reconnect: reconnect,
      onResumeToken: onResumeToken,
      isClosed: () => client.isClosed,
      onReset: () => req.options.clearStartAfter(),
      toEvent: _toEvent,
    );
  }

  Map<String, dynamic> _toEvent(ChangeEvent e) {
    final event = <String, dynamic>{
      'operationType': _opTypeToString(e.operationType),
    };
    if (e.hasDocumentKey()) {
      event['documentKey'] = {'_id': e.documentKey.hex};
      event['_id'] = {'_id': e.documentKey.hex}; // Approximate
    }
    if (e.hasFullDocument()) {
      event['fullDocument'] = fromProtoDocument(e.fullDocument);
    }
    if (e.hasClusterTime()) {
      // Seconds, with the oplog increment in nanos.
      event['clusterTime'] = {
        'seconds': e.clusterTime.seconds.toInt(),
        'increment': e.clusterTime.nanos,
      };
    }
    event['ns'] = {'db': e.database, 'coll': e.collection};
    return event;
  }

  String _opTypeToString(ChangeEventType type) {
    switch (type) {
      case ChangeEventType.INSERT:
        return 'insert';
      case ChangeEventType.UPDATE:
        return 'update';
      case ChangeEventType.REPLACE:
        return 'replace';
      case ChangeEventType.DELETE:
        return 'delete';
      case ChangeEventType.DROP:
        return 'drop';
      case ChangeEventType.RENAME:
        return 'rename';
      case ChangeEventType.DROP_DATABASE:
        return 'dropDatabase';
      case ChangeEventType.INVALIDATE:
        return 'invalidate';
      default:
        return 'unknown';
    }
  }

  /// Streams real-time updates for a specific document.
  ///
  /// First emits the current state of the document, then emits updates
  /// whenever the document is modified, replaced, or deleted.
  ///
  /// Example:
  /// ```dart
  /// final stream = collection.onSnapshot('docId');
  /// await for (final snapshot in stream) {
  ///   if (snapshot.exists) {
  ///     print('Document: ${snapshot.data}');
  ///   } else {
  ///     print('Document does not exist');
  ///   }
  /// }
  /// ```
  Stream<DocumentSnapshot> onSnapshot(String docId) {
    // Validate docId (24 character hex string)
    if (docId.length != 24 || !RegExp(r'^[a-fA-F0-9]+$').hasMatch(docId)) {
      throw ArgumentError(
        'Invalid document ID: must be 24 character hex string',
      );
    }

    DocumentSnapshot? fromEvent(Map<String, dynamic> event) {
      final opType = event['operationType'] as String?;
      final key = event['documentKey'] as Map<String, dynamic>?;
      if (opType != 'invalidate' && key?['_id'] != docId) return null;
      switch (opType) {
        case 'insert':
        case 'update':
        case 'replace':
          final fullDoc = event['fullDocument'] as Map<String, dynamic>?;
          return DocumentSnapshot(
            id: docId,
            data: fullDoc,
            exists: fullDoc != null,
          );
        case 'delete':
        case 'invalidate':
          return DocumentSnapshot(id: docId, data: null, exists: false);
      }
      return null;
    }

    Future<DocumentSnapshot> read() async {
      Map<String, dynamic>? doc;
      try {
        doc = await findById(docId);
      } on GrpcError catch (e) {
        // Only a confirmed miss means the document is gone; other errors
        // end the listener rather than report a false delete.
        if (e.code != StatusCode.notFound) rethrow;
        doc = null;
      }
      return DocumentSnapshot(id: docId, data: doc, exists: doc != null);
    }

    // Watch the collection and keep this document's changes. (A \$match on
    // documentKey._id would need an ObjectId value, which a map cannot
    // express.)
    return _live<DocumentSnapshot>(
      initial: read,
      onEvent: (event, emit) async {
        if (event['operationType'] == 'resync') {
          // Changes may have been missed: re-read the document.
          emit(await read());
          return false;
        }
        final snap = fromEvent(event);
        if (snap != null) emit(snap);
        return event['operationType'] == 'invalidate';
      },
    );
  }

  /// Emits [initial]'s result, then lets [onEvent] turn change events into
  /// snapshots. Events that arrive before the initial read are held until
  /// it is emitted. [onEvent] returns true to end the stream. Cancelling the
  /// returned stream stops the watch at once.
  Stream<S> _live<S>({
    required Future<S> Function() initial,
    required Future<bool> Function(
      Map<String, dynamic> event,
      void Function(S) emit,
    )
    onEvent,
  }) {
    StreamSubscription<Map<String, dynamic>>? sub;
    late final StreamController<S> controller;
    void emit(S s) {
      if (!controller.isClosed) controller.add(s);
    }

    var chain = Future<void>.value();
    var ready = false;
    final held = <Map<String, dynamic>>[];

    void fail(Object e) {
      // A failed read leaves a gap we cannot fill: report it and stop.
      sub?.cancel().ignore();
      sub = null;
      held.clear();
      if (!controller.isClosed) {
        controller.addError(e);
        controller.close();
      }
    }

    void handle(Map<String, dynamic> event) {
      // Handle events one at a time, in order.
      chain = chain.then((_) async {
        if (controller.isClosed) return;
        try {
          if (await onEvent(event, emit)) {
            await sub?.cancel();
            await controller.close();
          }
        } catch (e) {
          fail(e);
        }
      });
    }

    controller = StreamController<S>(
      onListen: () {
        sub = watch(fullDocument: 'updateLookup').listen(
          (event) => ready ? handle(event) : held.add(event),
          onError: (Object e) {
            if (!controller.isClosed) controller.addError(e);
          },
          onDone: () {
            chain.then((_) {
              if (!controller.isClosed) controller.close();
            });
          },
        );
        initial().then((s) {
          emit(s);
          ready = true;
          held.forEach(handle);
          held.clear();
        }, onError: fail);
      },
      onPause: () => sub?.pause(),
      onResume: () => sub?.resume(),
      onCancel: () {
        sub?.cancel().ignore();
        sub = null;
      },
    );
    return controller.stream;
  }
}

/// Represents the current state of a document.
class DocumentSnapshot {
  /// The document's unique identifier.
  final String id;

  /// The document's data. Null if the document doesn't exist.
  final Map<String, dynamic>? data;

  /// Whether the document exists.
  final bool exists;

  DocumentSnapshot({
    required this.id,
    required this.data,
    required this.exists,
  });

  @override
  String toString() => 'DocumentSnapshot(id: $id, exists: $exists)';
}

/// Represents the current state of a query result.
class QuerySnapshot {
  /// Documents currently matching the query.
  final List<Map<String, dynamic>> documents;

  /// Number of documents in the result.
  int get count => documents.length;

  QuerySnapshot({required this.documents});

  @override
  String toString() => 'QuerySnapshot(count: $count)';
}

extension QuerySnapshotExtension on Collection {
  /// Streams real-time updates for a filtered query.
  ///
  /// First emits the initial matching documents, then emits updates
  /// whenever documents enter or leave the result set.
  ///
  /// Note: Uses broad watch with client-side filtering for accuracy.
  ///
  /// Example:
  /// ```dart
  /// final stream = collection.onQuerySnapshot({'status': 'active'});
  /// await for (final snapshot in stream) {
  ///   print('Count: ${snapshot.count}');
  ///   for (final doc in snapshot.documents) {
  ///     print(doc);
  ///   }
  /// }
  /// ```
  Stream<QuerySnapshot> onQuerySnapshot(Map<String, dynamic> filter) {
    // Local state: map of ID -> Document
    final state = <String, Map<String, dynamic>>{};

    Future<QuerySnapshot> load() async {
      final docs = await find(filter);
      state.clear();
      for (final doc in docs) {
        final id = doc['_id'] as String?;
        if (id != null) state[id] = doc;
      }
      return QuerySnapshot(documents: state.values.toList());
    }

    return _live<QuerySnapshot>(
      initial: load,
      onEvent: (event, emit) async {
        final opType = event['operationType'] as String?;
        if (opType == 'resync') {
          // Changes may have been missed: re-run the query.
          emit(await load());
          return false;
        }
        final fullDoc = event['fullDocument'] as Map<String, dynamic>?;
        final docKey = event['documentKey'] as Map<String, dynamic>?;
        final docId =
            (docKey?['_id'] as String?) ?? (fullDoc?['_id'] as String?);
        var changed = false;

        switch (opType) {
          case 'insert':
          case 'update':
          case 'replace':
            if (docId == null) break;
            if (fullDoc != null && _matchesFilter(fullDoc, filter)) {
              state[docId] = fullDoc;
              changed = true;
            } else {
              changed = state.remove(docId) != null;
            }
            break;
          case 'delete':
            if (docId != null) changed = state.remove(docId) != null;
            break;
          case 'drop':
          case 'invalidate':
            changed = state.isNotEmpty;
            state.clear();
            break;
        }
        if (changed) emit(QuerySnapshot(documents: state.values.toList()));
        return opType == 'invalidate';
      },
    );
  }

  /// Simple filter matching for top-level field equality.
  bool _matchesFilter(Map<String, dynamic> doc, Map<String, dynamic> filter) {
    if (filter.isEmpty) return true;

    for (final entry in filter.entries) {
      if (!doc.containsKey(entry.key)) return false;
      if (doc[entry.key].toString() != entry.value.toString()) return false;
    }
    return true;
  }
}

/// Converts `{'field': 1, 'other': -1}` to sort orders, keeping key order.
List<doc.SortOrder> toSortOrders(Map<String, dynamic>? sort) => [
  for (final e in (sort ?? const {}).entries)
    doc.SortOrder(
      field_1: e.key,
      direction:
          (e.value is num && e.value < 0) ||
              (e.value is String &&
                  (e.value as String).toLowerCase().startsWith('desc'))
          ? docenum.SortDirection.DESCENDING
          : docenum.SortDirection.ASCENDING,
    ),
];
