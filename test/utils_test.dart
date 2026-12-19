import 'dart:typed_data';

import 'package:mongorpc_dart/src/collection.dart' show toSortOrders;
import 'package:mongorpc_dart/src/gen/mongorpc/v1/document.pbenum.dart';
import 'package:mongorpc_dart/src/utils.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/value.pb.dart' as pb;
import 'package:test/test.dart';

void main() {
  group('sort', () {
    test('keeps key order and maps directions', () {
      final orders = toSortOrders({'a': 1, 'b': -1, 'c': 'desc'});
      expect(orders.map((o) => o.field_1), ['a', 'b', 'c']);
      expect(orders.map((o) => o.direction), [
        SortDirection.ASCENDING,
        SortDirection.DESCENDING,
        SortDirection.DESCENDING,
      ]);
    });

    test('null sort is empty', () => expect(toSortOrders(null), isEmpty));
  });

  group('value conversion', () {
    test('round-trips scalars, lists and maps', () {
      final values = <dynamic>[
        null,
        true,
        42,
        3.5,
        'hello',
        [1, 'two', null],
        {
          'a': 1,
          'nested': {'b': false},
        },
      ];
      for (final v in values) {
        expect(fromProtoValue(toProtoValue(v)), equals(v));
      }
    });
  });

  group('server values', () {
    test('reads int32 values, which the server sends for small integers', () {
      expect(fromProtoValue(pb.Value(int32Value: 7)), 7);
    });
  });

  group('document conversion', () {
    test('maps _id to ObjectId and back', () {
      final doc = {
        '_id': '65a1b2c3d4e5f60718293a4b',
        'name': 'Alice',
        'age': 30,
      };
      final pbDoc = toProtoDocument(doc);
      expect(pbDoc.id.hex, '65a1b2c3d4e5f60718293a4b');
      expect(pbDoc.fields.containsKey('_id'), isFalse);
      expect(fromProtoDocument(pbDoc), equals(doc));
    });
  });

  group('binary and time values', () {
    test('bytes and DateTime keep their type through a round trip', () {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final when = DateTime.utc(2026, 12, 19, 14, 30);
      expect(toProtoValue(bytes).hasBytesValue(), isTrue);
      expect(toProtoValue(when).hasTimestampValue(), isTrue);
      expect(fromProtoValue(toProtoValue(bytes)), isA<Uint8List>());
      expect(fromProtoValue(toProtoValue(bytes)), [1, 2, 3]);
      expect(fromProtoValue(toProtoValue(when)), when);
      // Plain lists are still arrays.
      expect(toProtoValue([1, 2]).hasArrayValue(), isTrue);
    });
  });
}
