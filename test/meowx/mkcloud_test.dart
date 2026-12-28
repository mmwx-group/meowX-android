import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/state/mkcloud.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('accept only product ids or Mkcloud API links', () {
    expect(mkcloudId(' 12 '), '12');
    expect(mkcloudId('index.php?m=provincewhitelist&hosting_id=2'), '2');
    expect(
      mkcloudId(
        'https://www.mkcloud.net/index.php?m=provincewhitelist&hosting_id=93',
      ),
      '93',
    );
    for (final value in [
      '0',
      '-1',
      '123&x=2',
      'https://other.invalid/index.php?m=provincewhitelist&hosting_id=93',
    ]) {
      expect(mkcloudId(value), isNull);
    }
  });
  test('encrypted at rest, opt-in, manual retry and removal', () async {
    final store = MkcloudStore(getSecret: () async => List.filled(32, 3));
    final calls = <Map>[];
    final model = MkcloudReporter(
      store: store,
      send: (input) async {
        calls.add(jsonDecode(input) as Map);
        return '{"ok":true,"ip":"8.8.8.8","removed_ip":"1.1.1.1/32"}';
      },
    );
    addTearDown(model.dispose);
    model.start();
    await model.load();
    expect(await model.put('34', 'pwl_12345678'), isTrue);
    expect(calls, isEmpty);
    expect(
      (await SharedPreferences.getInstance()).getString(MkcloudStore.slot),
      isNot(contains('pwl_')),
    );
    expect((await store.read())?['products'], {'34': 'pwl_12345678'});
    await model.toggle(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls.single['hosting_id'], '34');
    expect(model.results['34'], contains('1.1.1.1/32'));
    await model.report(checkOnly: true);
    expect(calls.last['skip_ip'], '8.8.8.8');
    await model.report();
    expect(calls.last.containsKey('skip_ip'), isFalse);
    await model.remove('34');
    expect(model.enabled, isFalse);
    expect(await store.read(), isNull);
  });
}
