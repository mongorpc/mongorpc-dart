import 'package:grpc/grpc.dart';
import 'package:mongorpc_dart/src/gen/mongorpc/v1/mongorpc.pbgrpc.dart';

import 'collection.dart';
import 'security.dart';

class MongoRPC {
  final ClientChannel _channel;
  late final MongoRPCClient _client;
  final CallOptions _options;

  /// Connects to the server at [address] (`host:port`).
  ///
  /// The connection uses TLS with the system trust store unless the host is a
  /// loopback address (`localhost`, `127.0.0.1`, `::1`), so credentials are
  /// never sent in plaintext over the network.
  ///
  /// * [secure]: `true` forces TLS (also on loopback); `false` sends traffic,
  ///   including [apiKey] and [token], in plaintext to any host. Leave it null
  ///   for the default.
  /// * [caCertificate]: PEM bytes of a private or self-signed CA to trust
  ///   instead of the system store.
  /// * [serverName]: name to check the server certificate against, when it
  ///   differs from the host you dial (e.g. when connecting by IP).
  MongoRPC(
    String address, {
    bool? secure,
    List<int>? caCertificate,
    String? serverName,
    String? apiKey,
    String? token,
  }) : this._(
         parseAddress(address),
         secure: secure,
         caCertificate: caCertificate,
         serverName: serverName,
         apiKey: apiKey,
         token: token,
       );

  MongoRPC._(
    (String, int) hostPort, {
    bool? secure,
    List<int>? caCertificate,
    String? serverName,
    String? apiKey,
    String? token,
  }) : _channel = ClientChannel(
         hostPort.$1,
         port: hostPort.$2,
         options: ChannelOptions(
           credentials: channelCredentials(
             hostPort.$1,
             secure: secure,
             caCertificate: caCertificate,
             serverName: serverName,
           ),
         ),
       ),
       _options = CallOptions(
         metadata: {
           'x-api-key': ?apiKey,
           if (token != null) 'authorization': 'Bearer $token',
         },
       ) {
    _client = MongoRPCClient(_channel);
  }

  var _closed = false;

  /// Whether [close] was called. Watches end instead of reconnecting.
  bool get isClosed => _closed;

  MongoRPCClient get client => _client;
  CallOptions get options => _options;

  Database database(String name) {
    return Database(this, name);
  }

  Future<void> close() async {
    _closed = true;
    await _channel.shutdown();
  }
}

class Database {
  final MongoRPC _client;
  final String name;

  Database(this._client, this.name);

  Collection collection(String name) {
    return Collection(_client, this.name, name);
  }
}
