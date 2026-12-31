import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/common/task.dart';
import 'package:meowx/meowx/config/android_tun.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('Android 隧道保留下载域名嗅探、指纹、规则和商店别名', () async {
    const profile = {
      'sniffer': {
        'enable': true,
        'parse-pure-ip': true,
        'sniff': {
          'TLS': {
            'ports': ['443'],
            'override-destination': true,
          },
          'QUIC': {
            'ports': [443],
          },
        },
      },
      'global-client-fingerprint': 'chrome',
      'rules': ['DOMAIN-SUFFIX,gvt1.com,Google', 'MATCH,DIRECT'],
      'hosts': {'services.googleapis.cn': 'services.googleapis.com'},
      'dns': {'enhanced-mode': 'redir-host'},
    };
    const selected = {'Google': 'test'};
    final yaml = await encodeCompactYamlTask(
      androidTunConfig(profile, selected),
    );
    final config = loadYaml(yaml);
    for (final entry in profile.entries) {
      expect(config[entry.key], equals(entry.value), reason: entry.key);
    }
    expect(config['android-dns-port'], 10053);
    expect(config['selected-map'], selected);
  });

  test('不强开嗅探，也不把控制器、监听端口和入站私钥交给 TUN', () {
    final profile = <String, dynamic>{
      'tun': {'enable': true, 'disable-icmp-forwarding': true},
      'tls': {
        'private-key': 'fixture',
        'custom-certificates': ['ca'],
      },
      'sniffer': {'enable': false},
      'hosts': {},
      'secret': 'fixture',
      'external-controller': ':9090',
      'tproxy-port': 9888,
      'mixed-port': 7890,
    };
    expect(androidTunConfig(profile, {}), {
      'tun': {'disable-icmp-forwarding': true},
      'tls': {
        'custom-certificates': ['ca'],
      },
      'sniffer': {'enable': false},
      'android-dns-port': 10053,
      'selected-map': {},
    });
    expect(androidTunConfig({}, {}), isNot(contains('sniffer')));
  });
}
