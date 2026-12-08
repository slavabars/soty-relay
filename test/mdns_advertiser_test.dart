import 'dart:io';
import 'dart:typed_data';

import 'package:dtm_app/core/net/mdns.dart';
import 'package:dtm_host/mdns_advertiser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const ed =
      'fad55cc762eda3f6cbc9c6522030ce8ec29e87143c9c78f452038d24143a4e82';

  MdnsAdvertiser advertiser() => MdnsAdvertiser(
        port: 3100,
        edPubKeyHex: ed,
        version: '1.7.23+41',
      );

  test('the advertisement carries the pin, port, path and address', () {
    final answer = advertiser().advertisement(['192.168.1.1']);

    final services = MdnsPacket.parse(answer).services('_soty._tcp.local');

    expect(services, hasLength(1));
    expect(services.single.port, 3100);
    expect(services.single.txt['ed'], ed);
    expect(services.single.txt['v'], '1.7.23+41');
    expect(services.single.txt['path'], '/ws');
    expect(services.single.addresses, ['192.168.1.1']);
  });

  test('several addresses are advertised for one instance', () {
    final answer = advertiser().advertisement(['192.168.1.1', '10.0.0.5']);

    final services = MdnsPacket.parse(answer).services('_soty._tcp.local');

    expect(services.single.addresses, ['192.168.1.1', '10.0.0.5']);
  });

  test('a goodbye keeps the same records with a zero TTL', () {
    final answer = advertiser().advertisement(['192.168.1.1'], ttl: 0);

    // The parser ignores the TTL, so the record set must still be intact.
    final services = MdnsPacket.parse(answer).services('_soty._tcp.local');
    expect(services.single.addresses, ['192.168.1.1']);
    expect(_ttls(answer), everyElement(0));
  });

  test('the advertisement is a response, not a query', () {
    final answer = advertiser().advertisement(['192.168.1.1']);

    expect(mdnsQueriesService(answer, '_soty._tcp.local'), isFalse);
    expect(
      mdnsQueriesService(mdnsQuery('_soty._tcp.local'), '_soty._tcp.local'),
      isTrue,
    );
  });

  group('interfaces', () {
    test('a link listed once per address is joined once', () {
      expect(
        MdnsAdvertiser.joinPlan(['ens3', 'ens3', 'lo', 'ens3']),
        ['ens3'],
      );
    });

    test('the LAN bridge is used, container bridges are skipped', () {
      expect(
        MdnsAdvertiser.joinPlan(
          ['br-lan', 'br-1a2b3c4d5e6f', 'docker0', 'veth12a', 'eth0'],
        ),
        ['br-lan', 'eth0'],
      );
    });

    test('only private, link-local and CGNAT addresses are local', () {
      expect(MdnsAdvertiser.isLanAddress('192.168.1.1'), isTrue);
      expect(MdnsAdvertiser.isLanAddress('10.20.30.40'), isTrue);
      expect(MdnsAdvertiser.isLanAddress('172.20.3.4'), isTrue);
      expect(MdnsAdvertiser.isLanAddress('172.32.3.4'), isFalse);
      expect(MdnsAdvertiser.isLanAddress('100.100.1.2'), isTrue);
      expect(MdnsAdvertiser.isLanAddress('169.254.1.2'), isTrue);
      // A public VPS address must not put multicast on the internet uplink.
      expect(MdnsAdvertiser.isLanAddress('77.246.145.113'), isFalse);
      expect(MdnsAdvertiser.isLanAddress('8.8.8.8'), isFalse);
    });

    test('a repeated link never makes the join throw', () async {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      addTearDown(socket.close);
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      if (interfaces.isEmpty) return; // sandboxed host without a link

      // The relay host lists `ens3` twice, once per address; joining the same
      // group on the same link a second time answers OSError EADDRINUSE.
      final repeated = <NetworkInterface>[...interfaces, ...interfaces];

      expect(
        () => MdnsAdvertiser.joinGroup(
          socket,
          InternetAddress('224.0.0.251'),
          repeated,
        ),
        returnsNormally,
      );
    });
  });
}

/// Reads the TTL of every answer in a packet built by [mdnsAnswer].
List<int> _ttls(Uint8List data) {
  final out = <int>[];
  var offset = 12;
  final answers = (data[4] << 8) | data[5];
  for (var i = 0; i < answers; i++) {
    while (offset < data.length && data[offset] != 0) {
      if ((data[offset] & 0xC0) == 0xC0) {
        offset += 2;
        break;
      }
      offset += data[offset] + 1;
    }
    if (offset < data.length && data[offset] == 0) offset++;
    offset += 2; // type
    offset += 2; // class
    out.add((data[offset] << 24) |
        (data[offset + 1] << 16) |
        (data[offset + 2] << 8) |
        data[offset + 3]);
    offset += 4;
    final length = (data[offset] << 8) | data[offset + 1];
    offset += 2 + length;
  }
  return out;
}
