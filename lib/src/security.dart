import 'dart:io' show InternetAddress;

import 'package:grpc/grpc.dart';

/// Whether [host] names this machine (`localhost`, `*.localhost`,
/// `127.0.0.0/8` or `::1`), so plaintext cannot leak credentials onto the
/// network.
bool isLoopbackHost(String host) {
  var h = host.toLowerCase();
  if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  if (h == 'localhost' || h.endsWith('.localhost')) return true;
  final ip = InternetAddress.tryParse(h);
  return ip != null && ip.isLoopback;
}

/// Splits `host:port` (or `[ipv6]:port`) into its parts.
(String, int) parseAddress(String address) {
  final i = address.lastIndexOf(':');
  if (i <= 0 || i == address.length - 1) {
    throw ArgumentError.value(address, 'address', 'expected host:port');
  }
  var host = address.substring(0, i);
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  final port = int.tryParse(address.substring(i + 1));
  if (port == null) {
    throw ArgumentError.value(address, 'address', 'invalid port');
  }
  return (host, port);
}

/// Chooses the channel credentials for [host].
///
/// [secure] `true` forces TLS and `false` forces plaintext. When it is null,
/// TLS is used unless [host] is a loopback address and no TLS setting
/// ([caCertificate], [serverName]) was given.
ChannelCredentials channelCredentials(
  String host, {
  bool? secure,
  List<int>? caCertificate,
  String? serverName,
}) {
  final wantsTls = caCertificate != null || serverName != null;
  if (secure == false) {
    if (wantsTls) {
      throw ArgumentError(
        'secure: false cannot be combined with caCertificate or serverName',
      );
    }
    return const ChannelCredentials.insecure();
  }
  if (secure == null && !wantsTls && isLoopbackHost(host)) {
    return const ChannelCredentials.insecure();
  }
  return ChannelCredentials.secure(
    certificates: caCertificate,
    authority: serverName,
  );
}
