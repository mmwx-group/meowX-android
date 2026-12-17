import 'package:meowx/meowx/config/mesh_config.dart';
import 'package:meowx/meowx/state/tun_routes.dart';
import 'package:meowx/models/models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('认得两族与单个地址，去重；写错的、排除全部的跳过', () {
    expect(
      profileRouteExcludes({
        'route-exclude-address': ['10.1.2.3/8', '10.0.0.0/8', '203.0.113.9', 'fd00::/8', 'nonsense', '0.0.0.0/0', '::/0', null],
      }),
      ['10.0.0.0/8', '203.0.113.9/32', 'fd00::/8'],
    );
    expect(profileRouteExcludes({'route-exclude-address': '10.0.0.0/8'}), ['10.0.0.0/8']);
    expect(profileRouteExcludes({'stack': 'mixed'}), isEmpty);
    expect(profileRouteExcludes(null), isEmpty);
  });

  test('桌面：并进「绕过私有网络」那份，不盖掉、不重复', () {
    const tun = Tun(routeExcludeAddress: ['192.168.0.0/16', '10.0.0.0/8']);
    expect(withRouteExcludes(tun, const ['203.0.113.0/24', '10.0.0.0/8']).routeExcludeAddress,
        ['192.168.0.0/16', '10.0.0.0/8', '203.0.113.0/24']);
    expect(withRouteExcludes(tun, const []), tun);
    expect(withRouteExcludes(const Tun(), const ['203.0.113.0/24']).routeExcludeAddress, ['203.0.113.0/24']);
  });

  test('换了配置，运行中的 TUN 参数跟着变', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    addTearDown(() => captureRouteExcludes(const []));
    expect(container.read(routeExcludesProvider), isEmpty);
    captureRouteExcludes(const ['203.0.113.0/24']);
    expect(container.read(routeExcludesProvider), ['203.0.113.0/24']);
    captureRouteExcludes(const []);
    expect(container.read(routeExcludesProvider), isEmpty);
  });
}
