/// Keep the routing inputs in sync with COMPILED_KEYS in core/src/control.rs.
/// Android can also compile this file independently at startup or on reload.
Map<String, dynamic> androidTunConfig(
  Map<String, dynamic> clashConfig,
  Map<String, String> selected,
) {
  // The Rust VPN answers DNS on its dedicated /32.
  return <String, dynamic>{
    'android-dns-port': 10053,
    if (clashConfig['tun'] case final Map tun)
      'tun': {
        'disable-icmp-forwarding': tun['disable-icmp-forwarding'] ?? false,
      },
    // The remaining global TLS keys configure the app's inbound listeners.
    if (clashConfig['tls'] case final Map tls)
      'tls': {
        for (final key in ['custom-certifactes', 'custom-certificates'])
          if (tls.containsKey(key)) key: tls[key],
      },
    for (final key in const [
      'mode',
      'proxies',
      'proxy-groups',
      'rules',
      'priority-rules',
      'rule-providers',
      'proxy-providers',
      'sub-rules',
      'dns',
      'hosts',
      'unified-delay',
      'global-ua',
      'ipv6',
      'tcp-concurrent',
      'sniffer',
      'global-client-fingerprint',
    ])
      if (clashConfig[key] != null &&
          !(clashConfig[key] is Map && (clashConfig[key] as Map).isEmpty))
        key: clashConfig[key],
    'selected-map': selected,
  };
}
