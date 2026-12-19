import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:mongorpc_dart/mongorpc_dart.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/mongorpc.pb.dart' as pb;
import 'package:mongorpc_dart/src/security.dart';
import 'package:test/test.dart';

// test/testdata holds a test-only CA and a server certificate for localhost,
// 127.0.0.1 and mongorpc.test, valid until 2126.
List<int> _read(String name) => File('test/testdata/$name').readAsBytesSync();

void main() {
  group('isLoopbackHost', () {
    test('loopback hosts', () {
      for (final h in [
        'localhost',
        'LOCALHOST',
        'api.localhost',
        'localhost.',
        '127.0.0.1',
        '127.1.2.3',
        '::1',
        '[::1]',
      ]) {
        expect(isLoopbackHost(h), isTrue, reason: h);
      }
    });
    test('remote hosts', () {
      for (final h in [
        'example.com',
        'localhost.example.com',
        '10.0.0.1',
        '0.0.0.0',
        '::',
        '127.0.0.1.nip.io',
      ]) {
        expect(isLoopbackHost(h), isFalse, reason: h);
      }
    });
  });

  group('parseAddress', () {
    test('host and port', () {
      expect(parseAddress('api.example.com:443'), ('api.example.com', 443));
      expect(parseAddress('[::1]:50051'), ('::1', 50051));
    });
    test('rejects malformed addresses', () {
      expect(() => parseAddress('localhost'), throwsArgumentError);
      expect(() => parseAddress('localhost:x'), throwsArgumentError);
    });
  });

  group('channelCredentials', () {
    test('remote hosts default to TLS', () {
      expect(channelCredentials('api.example.com').isSecure, isTrue);
    });
    test('loopback defaults to plaintext', () {
      expect(channelCredentials('localhost').isSecure, isFalse);
      expect(channelCredentials('127.0.0.1').isSecure, isFalse);
    });
    test('secure: false is an explicit opt-out', () {
      expect(
        channelCredentials('api.example.com', secure: false).isSecure,
        isFalse,
      );
    });
    test('secure: true and TLS settings force TLS on loopback', () {
      expect(channelCredentials('localhost', secure: true).isSecure, isTrue);
      expect(
        channelCredentials('localhost', caCertificate: [1]).isSecure,
        isTrue,
      );
      expect(channelCredentials('localhost', serverName: 'x').isSecure, isTrue);
    });
    test('secure: false with TLS settings is an error', () {
      expect(
        () => channelCredentials('h', secure: false, caCertificate: [1]),
        throwsArgumentError,
      );
    });
  });

  group('TLS handshake', () {
    late Server server;

    setUp(() async {
      // No services: a call that completes the handshake gets UNIMPLEMENTED.
      server = Server.create(services: []);
      await server.serve(
        address: InternetAddress.loopbackIPv4,
        port: 0,
        security: ServerTlsCredentials(
          certificate: _read('server.pem'),
          privateKey: _read('server.key'),
        ),
      );
    });

    tearDown(() => server.shutdown());

    Future<int?> callCode(MongoRPC client) async {
      try {
        await client.client.listCollections(
          pb.ListCollectionsRequest(),
          options: client.options.mergedWith(
            CallOptions(timeout: const Duration(seconds: 5)),
          ),
        );
        return StatusCode.ok;
      } on GrpcError catch (e) {
        return e.code;
      }
    }

    test('trusts a custom CA', () async {
      final client = MongoRPC(
        'localhost:${server.port}',
        caCertificate: _read('ca.pem'),
        token: 'secret',
      );
      addTearDown(client.close);
      expect(await callCode(client), StatusCode.unimplemented);
    });

    test('server name override', () async {
      final client = MongoRPC(
        '127.0.0.1:${server.port}',
        caCertificate: _read('ca.pem'),
        serverName: 'mongorpc.test',
      );
      addTearDown(client.close);
      expect(await callCode(client), StatusCode.unimplemented);
    });

    test('rejects an untrusted server', () async {
      final client = MongoRPC('localhost:${server.port}', secure: true);
      addTearDown(client.close);
      expect(await callCode(client), StatusCode.unavailable);
    });

    test('admin client uses TLS', () async {
      final admin = MongoRPCAdminClient(
        AdminClientConfig(
          host: 'localhost',
          port: server.port!,
          adminKey: 'k',
          adminSecret: 's',
          caCertificate: _read('ca.pem'),
        ),
      );
      addTearDown(admin.close);
      await expectLater(
        admin.db('d').listCollections(),
        throwsA(
          isA<GrpcError>().having(
            (e) => e.code,
            'code',
            StatusCode.unimplemented,
          ),
        ),
      );
    });
  });
}
