import 'package:bett_box/models/clash_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('存着以前的缺省地址（appshubcc/bett-rules）的换成现在的缺省，自己改过的不动', () {
    final url = GeoXUrl.safeFormJson({
      'mmdb': 'https://github.com/appshubcc/bett-rules/releases/download/latest/geoip.metadb',
      'asn': 'https://github.com/appshubcc/bett-rules/releases/download/latest/GeoLite2-ASN.mmdb',
      'geosite': 'https://example.com/my-geosite.dat',
    });
    expect(url.mmdb, defaultGeoXUrl.mmdb);
    expect(url.asn, defaultGeoXUrl.asn);
    expect(url.geosite, 'https://example.com/my-geosite.dat');
    expect(defaultGeoXUrl.mmdb, startsWith('https://github.com/MetaCubeX/meta-rules-dat/'));
  });

  test('没存过或存坏了用缺省', () {
    expect(GeoXUrl.safeFormJson(null), defaultGeoXUrl);
    expect(GeoXUrl.safeFormJson({'mmdb': 1}), defaultGeoXUrl);
  });
}
