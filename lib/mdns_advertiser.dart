import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/net/mdns.dart';

/// Advertises this relay on the local network as `_soty._tcp.local`, so a
/// Soty client on the same Wi-Fi can offer it without any central directory.
///
/// The TXT record carries the relay's pinned Ed25519 key, which the client
/// verifies against `/status`; a hostile responder therefore cannot redirect
/// a client to its own relay. Advertising is best-effort: if multicast cannot
/// be joined the relay still starts normally.
class MdnsAdvertiser {
  MdnsAdvertiser({
    required this.port,
    required this.edPubKeyHex,
    required this.version,
    this.path = '/ws',
    this.hostLabel = 'soty-relay',
    this.service = '_soty._tcp.local',
  });

  final int port;
  final String edPubKeyHex;
  final String version;
  final String path;
  final String hostLabel;
  final String service;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;
  bool _stopped = false;

  bool get isRunning => _socket != null;

  Future<void> start() async {
    if (_socket != null) return;
    final RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        5353,
        reuseAddress: true,
      );
    } on SocketException catch (error) {
      stderr.writeln('mdns unavailable (port 5353): $error');
      return;
    }
    _socket = socket;
    socket.multicastHops = 255;
    try {
      for (final interface in await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      )) {
        if (!_usefulInterface(interface.name)) continue;
        try {
          socket.joinMulticast(_group, interface);
        } on SocketException {
          // An interface without multicast support is simply skipped.
        }
      }
    } on SocketException {
      // No enumerable interfaces (sandboxed host): answer unicast only.
    }
    _subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final queries = <Datagram>[];
      Datagram? datagram;
      while ((datagram = socket.receive()) != null) {
        if (mdnsQueriesService(datagram!.data, service)) {
          queries.add(datagram);
        }
      }
      if (queries.isNotEmpty && _allowAnswer()) {
        unawaited(_answer(socket, queries));
      }
    });
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    final socket = _socket;
    _socket = null;
    await _subscription?.cancel();
    _subscription = null;
    socket?.close();
  }

  Future<void> _answer(RawDatagramSocket socket, List<Datagram> queries) async {
    final addresses = await _localAddresses();
    if (addresses.isEmpty) return;
    final answer = advertisement(addresses, ttl: 120);
    for (final query in queries) {
      try {
        socket.send(answer, query.address, query.port);
      } on SocketException {
        // The asker went away; nothing to do.
      }
    }
  }

  /// The DNS-SD answer a client parses: PTR, SRV, TXT and one A per address.
  /// Public so the encoding is testable without opening a socket.
  Uint8List advertisement(List<String> addresses, {int ttl = 120}) {
    final instance = 'Soty relay.$service';
    final host = '$hostLabel.local';
    final server = <int>[
      0, 0, // priority
      0, 0, // weight
      port >> 8,
      port & 0xFF,
      ...dnsName(host),
    ];
    final txtData = <int>[];
    for (final entry in <String>[
      'ed=$edPubKeyHex',
      'v=$version',
      'path=$path',
    ]) {
      final bytes = entry.codeUnits;
      if (bytes.length > 255) continue;
      txtData
        ..add(bytes.length)
        ..addAll(bytes);
    }
    return mdnsAnswer(<MdnsAnswerRecord>[
      MdnsAnswerRecord(
        name: service,
        type: 12,
        data: dnsName(instance),
        ttl: ttl,
      ),
      MdnsAnswerRecord(name: instance, type: 33, data: server, ttl: ttl),
      MdnsAnswerRecord(name: instance, type: 16, data: txtData, ttl: ttl),
      for (final address in addresses)
        MdnsAnswerRecord(
          name: host,
          type: 1,
          data: address.split('.').map(int.parse).toList(growable: false),
          ttl: ttl,
        ),
    ]);
  }

  Future<List<String>> _localAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final seen = <String>{};
      for (final interface in interfaces) {
        if (!_usefulInterface(interface.name)) continue;
        for (final address in interface.addresses) {
          if (!address.isLoopback && !address.address.startsWith('169.254.')) {
            seen.add(address.address);
          }
        }
      }
      return seen.take(4).toList(growable: false);
    } on SocketException {
      return const <String>[];
    }
  }

  /// Container bridges are not the LAN a phone could reach.
  static bool _usefulInterface(String name) =>
      !name.startsWith('docker') &&
      !name.startsWith('podman') &&
      !name.startsWith('veth') &&
      !name.startsWith('virbr') &&
      !name.startsWith('wan') &&
      !name.startsWith('pppoe') &&
      !name.startsWith('wwan') &&
      !name.startsWith('tun') &&
      !name.startsWith('wg') &&
      name != 'lxcbr0' &&
      !_dockerBridge.hasMatch(name);

  /// Docker names its bridges `br-<12 hex>`; the router's LAN bridge is
  /// `br-lan` and must stay discoverable.
  static final RegExp _dockerBridge = RegExp(r'^br-[0-9a-f]{12}$');

  int _windowStart = 0;
  int _answers = 0;

  /// At most [maxAnswersPerSecond] responses, so a query flood cannot turn the
  /// relay into a packet amplifier or keep the LAN busy.
  bool _allowAnswer() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _windowStart >= 1000) {
      _windowStart = now;
      _answers = 0;
    }
    if (_answers >= maxAnswersPerSecond) return false;
    _answers++;
    return true;
  }

  static const int maxAnswersPerSecond = 20;

  static final InternetAddress _group = InternetAddress('224.0.0.251');
}
