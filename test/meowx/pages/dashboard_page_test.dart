import 'dart:math' as math;

import 'package:meowx/common/common.dart';
import 'package:meowx/controller.dart';
import 'package:meowx/enum/enum.dart';
import 'package:meowx/manager/window_manager.dart' show WindowHeader, WindowHeaderContainer;
import 'package:meowx/meowx/app/meow_tab.dart';
import 'package:meowx/meowx/pages/dashboard/dashboard_page.dart';
import 'package:meowx/meowx/pages/dashboard/hero_card.dart';
import 'package:meowx/meowx/pages/dashboard/info_cards.dart';
import 'package:meowx/meowx/pages/dashboard/speed_card.dart';
import 'package:meowx/meowx/pages/dashboard/speed_test_card.dart';
import 'package:meowx/meowx/pages/dashboard/takeover_card.dart';
import 'package:meowx/meowx/state/connection.dart';
import 'package:meowx/meowx/state/exit_ip.dart';
import 'package:meowx/meowx/state/mesh.dart';
import 'package:meowx/meowx/state/meow_settings.dart';
import 'package:meowx/meowx/state/status.dart';
import 'package:meowx/meowx/theme/m3.dart';
import 'package:meowx/meowx/theme/m3_kit.dart';
import 'package:meowx/meowx/theme/meow_theme.dart';
import 'package:meowx/models/models.dart';
import 'package:meowx/providers/providers.dart';
import 'package:meowx/state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/haptics.dart';
import '../support/release_frames.dart';

// 各 Notifier 换成不碰 globalState / 核心 / 网络的替身，页面本身的布局与交互保持真实。

class _Power extends PowerController {
  int toggles = 0;

  @override
  Future<void> toggle() async => toggles++;
}

class _Meow extends MeowSetting {
  _Meow(this.initial);
  final MeowSettings initial;

  @override
  MeowSettings build() => initial;

  @override
  void onUpdate(MeowSettings value) {}
}

class _Patch extends PatchClashConfig {
  _Patch(this.mode);
  final Mode mode;

  @override
  ClashConfig build() => ClashConfig(mode: mode);

  @override
  void onUpdate(ClashConfig value) {}
}

class _Vpn extends VpnSetting {
  _Vpn(this.access);
  final AccessControl access;

  @override
  VpnProps build() => VpnProps(accessControl: access);

  @override
  void onUpdate(VpnProps value) {}
}

class _Init extends Init {
  _Init(this.value);
  final bool value;

  @override
  bool build() => value;
}

class _RunTime extends RunTime {
  _RunTime(this.initial);
  final int? initial;

  @override
  int? build() => initial;

  @override
  void onUpdate(int? value) {}
}

class _Traffics extends Traffics {
  @override
  FixedList<Traffic> build() => FixedList(
    60,
    list: [for (var i = 0; i < 40; i++) Traffic(up: 1024 * (200 + i * 7 % 90), down: 1024 * 1024 * (1 + i % 5))],
  );

  @override
  void onUpdate(FixedList<Traffic> value) {}
}

class _TotalTraffic extends TotalTraffic {
  @override
  Traffic build() => Traffic(up: 90386381, down: 1524713390);

  @override
  void onUpdate(Traffic value) {}
}

class _Profiles extends Profiles {
  _Profiles(this.initial);
  final List<Profile> initial;

  @override
  List<Profile> build() => initial;

  @override
  void onUpdate(List<Profile> value) {}
}

class _ProfileId extends CurrentProfileId {
  _ProfileId(this.initial);
  final String? initial;

  @override
  String? build() => initial;

  @override
  void onUpdate(String? value) {}
}

class _CheckIpNum extends CheckIpNum {
  @override
  int build() => 0;

  @override
  void onUpdate(int value) {}
}

class _ExitIp extends ExitIpController {
  _ExitIp(this.initial);
  final ExitIpState initial;
  int refreshes = 0;

  @override
  ExitIpState build() => initial;

  @override
  Future<void> refresh({required bool running}) async => refreshes++;

  @override
  void clearGlobal() {}
}

class _Stats extends ConnStatsController {
  @override
  ConnStats build() => const ConnStats(total: 64, proxied: 23, direct: 41, memory: 60817408);

  void set(ConnStats value) => state = value;
}

final _profile = Profile(
  id: 'p1',
  label: '妙妙屋 · 主力订阅（名字特别长的那种套餐，用来挤一挤右边的用量）',
  url: 'https://example.com/sub',
  lastUpdateDate: DateTime.now().subtract(const Duration(hours: 3)),
  autoUpdateDuration: const Duration(days: 1),
  subscriptionInfo: const SubscriptionInfo(upload: 1073741824 * 8, download: 129278519706, total: 1073741824 * 500, expire: 1798718400),
);

const _node = CurrentNode(group: '节点选择', path: ['节点选择', '自动选择'], leaf: '🇭🇰 香港 01 · IEPL 专线（名字很长很长很长的节点）');

List<Override> _overrides({
  required bool running,
  bool wide = false,
  bool twoPane = false,
  Mode mode = Mode.rule,
  List<String> hidden = const [],
  Profile? profile,
  CurrentNode? node = _node,
  AccessControl access = const AccessControl(),
  _ExitIp? exitIp,
  bool inited = true,
  bool tun = true,
  bool proxy = false,
  bool tunWarn = false,
}) => [
  initProvider.overrideWith(() => _Init(inited)),
  isRunningProvider.overrideWithValue(running),
  isWideLayoutProvider.overrideWithValue(wide),
  isTwoPaneProvider.overrideWithValue(twoPane),
  connPhaseProvider.overrideWithValue(running ? ConnPhase.on : ConnPhase.off),
  powerEnabledProvider.overrideWithValue(profile != null),
  hasProfileProvider.overrideWithValue(profile != null),
  currentNodeProvider.overrideWithValue(node),
  currentNodeDelayProvider.overrideWithValue(node == null ? null : 38),
  declaredDnsModeProvider.overrideWithValue('fake-ip'),
  tunEnabledProvider.overrideWithValue(tun),
  systemProxyEnabledProvider.overrideWithValue(proxy),
  tunHintProvider.overrideWithValue((tunWarn ? '虚拟网卡未生效，请检查系统授权' : '接管全部应用的流量 · 服务已就绪', tunWarn)),
  currentProfileProvider.overrideWithValue(profile),
  meowSettingProvider.overrideWith(() => _Meow(MeowSettings(homeHiddenCards: hidden))),
  patchClashConfigProvider.overrideWith(() => _Patch(mode)),
  vpnSettingProvider.overrideWith(() => _Vpn(access)),
  runTimeProvider.overrideWith(() => _RunTime(running ? 8076000 : null)),
  trafficsProvider.overrideWith(_Traffics.new),
  totalTrafficProvider.overrideWith(_TotalTraffic.new),
  profilesProvider.overrideWith(() => _Profiles([?profile])),
  currentProfileIdProvider.overrideWith(() => _ProfileId(profile?.id)),
  checkIpNumProvider.overrideWith(_CheckIpNum.new),
  connStatsProvider.overrideWith(_Stats.new),
  exitIpProvider.overrideWith(
    () =>
        exitIp ??
        _ExitIp(
          running
              ? ExitIpState(
                  domestic: IpInfo(ip: '2408:8207:1234:5678:9abc:def0:1234:5678', countryCode: 'CN'),
                  global: IpInfo(ip: '198.51.100.7', countryCode: 'HK'),
                  globalVia: '🇭🇰 香港 01 · IEPL',
                )
              : ExitIpState(domestic: IpInfo(ip: '203.0.113.24', countryCode: 'CN')),
        ),
  ),
];

/// 按给定窗口尺寸与文字缩放摆出来（溢出、intrinsic 断言都会作为异常让用例失败）。
Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required Size size,
  required List<Override> overrides,
  double textScale = 1.4,
  bool desktopWindow = false,
  double bottomInset = 0,
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
  ThemeData? theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  // 收掉页面里的定时器（出口 IP 的延迟重查）
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  // 同一个用例里换一组 override 再摆一次：先拆掉上一棵，ProviderScope 才会按新的 override 重建
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: theme ?? ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            padding: EdgeInsets.only(bottom: bottomInset),
            disableAnimations: disableAnimations,
          ),
          child: desktopWindow ? WindowHeaderContainer(desktopControls: true, child: child!) : child!,
        ),
        home: Scaffold(body: child),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

DashboardPage _page() => const DashboardPage();

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});   // 宽屏的「网络测速」卡读测速记录
  });

  testWidgets('桌面标题栏：首页标题、刷新、布局和窗口按钮同行，滚动后各自响应点击', (tester) async {
    const channel = MethodChannel('window_manager');
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final power = _Power();
    await _pump(
      tester,
      _page(),
      size: const Size(899, 610),
      overrides: [
        ..._overrides(running: true, wide: true, profile: _profile),
        powerProvider.overrideWith(() => power),
      ],
      desktopWindow: true,
    );
    tester.view.physicalSize = const Size(760, 480);
    await tester.pump();

    final header = find.byType(WindowHeader);
    final viewport = find.byType(Scrollable).first;
    final powerButton = find.byType(M3PowerButton);
    final minimize = find.descendant(of: header, matching: find.widgetWithIcon(IconButton, Icons.remove));
    final bounds = tester.getRect(header);
    final layout = find.byTooltip('首页卡片');
    final layoutBounds = tester.getRect(layout);
    final title = find.text('首页');
    final refresh = find.byTooltip('重新查询出口 IP');
    final titleBounds = tester.getRect(title);
    expect(titleBounds.center.dy, closeTo(bounds.center.dy, 0.1));
    expect(tester.getCenter(refresh).dy, closeTo(bounds.center.dy, 0.1));
    expect(titleBounds.right, lessThanOrEqualTo(tester.getTopLeft(refresh).dx));
    expect(tester.getTopRight(refresh).dx, lessThan(tester.getTopLeft(layout).dx));
    expect(layoutBounds.center.dy, closeTo(bounds.center.dy, 0.1));
    for (final button in [refresh, layout]) {
      final face = tester.getRect(button);
      expect(face.size, const Size.square(36));
      expect(face.top - bounds.top, greaterThanOrEqualTo(6));
      expect(bounds.bottom - face.bottom, greaterThanOrEqualTo(6));
    }
    expect(bounds.left - layoutBounds.right, closeTo(10, 0.1));
    expect(tester.getRect(viewport).top, greaterThanOrEqualTo(bounds.bottom));

    // 把电源键滚到列表顶边，复现它最靠近最小化 / 最大化按钮的位置。
    final scroll = tester.state<ScrollableState>(viewport).position;
    scroll.jumpTo(tester.getTopLeft(powerButton).dy - tester.getTopLeft(viewport).dy);
    await tester.pump();
    expect(scroll.pixels, greaterThan(0));
    expect(tester.getRect(header), bounds);
    expect(tester.getRect(layout), layoutBounds);
    expect(tester.getRect(title), titleBounds);
    expect(tester.getRect(powerButton).top, closeTo(bounds.bottom, 0.1));
    await tester.tap(powerButton);
    await tester.pump();
    expect(power.toggles, 1);
    expect(calls, isNot(contains('minimize')));
    await tester.tap(minimize);
    await tester.pump();
    expect(calls.where((method) => method == 'minimize'), hasLength(1));
    expect(power.toggles, 1);
    // 圆钮上方的留白也在原来的 48 高点击区域内。
    await tester.tapAt(layoutBounds.topCenter - const Offset(0, 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('自定义主页卡片'), findsOneWidget);
  });

  testWidgets('手机 · 已连接：窄屏 1.4 倍字号不溢出；主卡 / 当前节点 / 网速 / 订阅 / 指标 / 出口 IP', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(320, 1400),
      overrides: _overrides(running: true, profile: _profile),
      bottomInset: 96,
    );

    expect(find.text('MeowX'), findsOneWidget);
    expect(find.text('规则模式 · 保护中'), findsOneWidget);
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('已运行 02:14:36'), findsOneWidget);
    // 当前节点：名字连国旗原样显示，路径是组链
    // 当前节点：国旗在图标块里，名字不重复写国旗；另一面是国际出口 IP 的归属地国旗
    expect(find.text('🇭🇰'), findsNWidgets(2));
    expect(find.text('香港 01 · IEPL 专线（名字很长很长很长的节点）'), findsOneWidget);
    expect(find.text('节点选择 › 自动选择'), findsOneWidget);
    expect(find.text('38 ms'), findsOneWidget);
    expect(find.text('会话 1.42 GB'), findsOneWidget);
    expect(find.text('会话 86.2 MB'), findsOneWidget);
    expect(find.text('已用 128.4 / 500 GB · 到期 2026-12-31'), findsOneWidget);
    expect(find.text('3 小时前更新'), findsOneWidget);
    expect(find.text('23'), findsOneWidget);
    expect(find.text('41'), findsOneWidget);
    expect(find.text('58.0 MB'), findsOneWidget);
    expect(find.text('Fake-IP'), findsOneWidget);
    // 出口 IP 标题以地区中文名开头（同 iOS）
    expect(find.text('香港 · 经 🇭🇰 香港 01 · IEPL'), findsOneWidget);
    expect(find.text('中国大陆 · 直连出口'), findsOneWidget);
    expect(find.text('198.51.100.7'), findsOneWidget);
    // 长的 IPv6 折成两行完整显示
    expect(find.text('2408:8207:1234:5678:\n9abc:def0:1234:5678'), findsOneWidget);
    // 手机端没有「接管方式」
    expect(find.byType(HomeTakeoverCard), findsNothing);
    // 悬浮底栏的高度让进了列表底部留白
    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.padding, const EdgeInsets.fromLTRB(16, 0, 16, 16 + 96));
  });

  testWidgets('不在首页：每秒的数据（网速 / 运行时长 / 计数）不带着首页重建、不要帧；切回首页那一帧就是最新的', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(412, 1400),
      overrides: [
        ..._overrides(running: true, profile: _profile),
        meowTabProvider.overrideWith((ref) => MeowTab.proxies),
      ],
      textScale: 1,
      // 首页网速图在首页时逐帧重画（下一个用例单独测它）；这里要看的是数据写入会不会带出重建，关掉动画免得它一直要帧
      disableAnimations: true,
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(DashboardPage)));
    // 首次构建用的是当时的值
    expect(find.text('已运行 02:14:36'), findsOneWidget);
    expect(find.text('会话 1.42 GB'), findsOneWidget);
    expect(find.text('会话 86.2 MB'), findsOneWidget);
    expect(find.text('23'), findsOneWidget);

    useReleaseProviderFrames();
    await tester.pump();
    // 和控制器一样的写法：每秒 read(notifier) 再写
    void tick(int second) {
      container.read(runTimeProvider.notifier).value = 8076000 + second * 1000;
      container.read(totalTrafficProvider.notifier).value = Traffic(up: 1024 * 1024 * (200 + second), down: 1524713390);
      container.read(trafficsProvider.notifier).addTraffic(Traffic(up: 1024 * second, down: 1024 * 1024 * 9));
      (container.read(connStatsProvider.notifier) as _Stats).set(ConnStats(total: 70, proxied: 30 + second, direct: 40, memory: 60817408));
    }

    for (var second = 1; second <= 3; second++) {
      tick(second);
      await expectNoFrameRequested(tester, reason: '第 $second 秒');
      await tester.pump();
    }
    expect(find.text('已运行 02:14:36'), findsOneWidget);
    expect(find.text('会话 1.42 GB'), findsOneWidget);
    expect(find.text('会话 86.2 MB'), findsOneWidget);
    expect(find.text('23'), findsOneWidget);

    // 切回首页：这一帧就是最新值（数据一直在 provider 里攒着），之后照常每秒跟
    container.read(meowTabProvider.notifier).state = MeowTab.home;
    await tester.pump();
    expect(find.text('已运行 02:14:39'), findsOneWidget);
    expect(find.text('会话 1.42 GB'), findsOneWidget);
    expect(find.text('会话 203.0 MB'), findsOneWidget);
    expect(find.text('33'), findsOneWidget);
    expect(container.read(trafficsProvider).list.last.up.value, 1024 * 3);
    tick(4);
    await tester.pump();
    expect(find.text('已运行 02:14:40'), findsOneWidget);
    expect(find.text('会话 1.42 GB'), findsOneWidget);
    expect(find.text('会话 204.0 MB'), findsOneWidget);
    expect(find.text('34'), findsOneWidget);

    // 运行时长有两路在写，同一秒里的第二次写入不重建
    await tester.pump();
    container.read(runTimeProvider.notifier).value = 8080400;
    await expectNoFrameRequested(tester, reason: '同一秒的第二次写入');
  });

  testWidgets('网速折线：在首页且已连接时按节拍重画（连续滚动），切到别的页就停、不再要帧', (tester) async {
    await _pump(tester, _page(), size: const Size(412, 1400), overrides: _overrides(running: true, profile: _profile), textScale: 1);
    final container = ProviderScope.containerOf(tester.element(find.byType(DashboardPage)));
    useReleaseProviderFrames();
    for (var second = 1; second <= 3; second++) {
      container.read(trafficsProvider.notifier).addTraffic(Traffic(up: 1024 * second, down: 1024 * 1024 * second));
      await tester.pump(const Duration(milliseconds: 500));
    }
    // 两次推送之间没有数据变化，折线照样在动：按 24 帧/秒的节拍要帧（不跟着屏幕刷新率每个 vsync 要，120Hz 屏上省掉八成的帧）
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.binding.delayed(const Duration(milliseconds: 50));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: '在首页：折线按节拍重画');

    container.read(meowTabProvider.notifier).state = MeowTab.proxies;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.binding.delayed(const Duration(milliseconds: 100));
    await expectNoFrameRequested(tester, reason: '离开首页：折线停下');
  });

  testWidgets('不在首页时起停：主卡照常跟上（连接状态不是每秒数据）', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(412, 1400),
      overrides: [
        ..._overrides(running: false, profile: _profile),
        meowTabProvider.overrideWith((ref) => MeowTab.me),
        // 这两个在 _overrides 里是定值，这里要跟着 runTime 走
        isRunningProvider.overrideWith((ref) => ref.watch(runTimeProvider.select((t) => t != null))),
        connPhaseProvider.overrideWith((ref) => ref.watch(isRunningProvider) ? ConnPhase.on : ConnPhase.off),
      ],
      textScale: 1,
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(DashboardPage)));
    expect(find.text('点右边的按钮开始连接'), findsOneWidget);

    // 别的页上点了连接（侧栏电源键 / 通知栏开关）
    container.read(runTimeProvider.notifier).value = 0;
    await tester.pump();
    expect(find.text('已连接'), findsOneWidget);
    expect(find.text('已运行 00:00:00'), findsOneWidget);

    // 又断开：运行时长那行在隐藏时停在旧值，回到首页的那一帧改正
    container.read(runTimeProvider.notifier).value = null;
    await tester.pump();
    expect(find.text('未连接'), findsWidgets);
    container.read(meowTabProvider.notifier).state = MeowTab.home;
    await tester.pump();
    expect(find.text('点右边的按钮开始连接'), findsOneWidget);
    expect(find.textContaining('已运行'), findsNothing);
  });

  testWidgets('刚启动、核心还没装载代理组：当前节点行显示「正在加载…」而不是「没有代理组」', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(running: false, node: null, profile: _profile, inited: false),
      textScale: 1,
    );

    expect(find.text('正在加载…'), findsOneWidget);
    expect(find.text('没有代理组'), findsNothing);
  });

  testWidgets('手机 · 未连接 / 没有订阅 / 深色', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(running: false, node: null),
      textScale: 1,
      brightness: Brightness.dark,
    );

    expect(find.text('未连接'), findsWidgets);
    expect(find.text('未配置'), findsOneWidget);
    expect(find.text('先到「我的」导入订阅'), findsOneWidget);
    expect(find.text('没有代理组'), findsOneWidget);
    expect(find.text('正在加载…'), findsNothing);
    expect(find.text('还没有订阅'), findsOneWidget);
    expect(find.text('国际 · 代理出口'), findsOneWidget);   // 还没查到：照旧写「国内 / 国际」
    expect(find.text('中国大陆 · 直连出口'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);   // 内存
  });

  testWidgets('直连模式：当前节点行给直连文案，不画地区码和延迟', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(running: true, profile: _profile, mode: Mode.direct),
      textScale: 1,
    );

    expect(find.text('直连模式 · 保护中'), findsOneWidget);
    expect(find.text('全部流量不经过代理'), findsOneWidget);
    expect(find.text('38 ms'), findsNothing);
  });

  testWidgets('首页卡片开关：关掉的格子 / 列 / 折线不出现，出口 IP 关掉后不查也没有重查钮', (tester) async {
    final exitIp = _ExitIp(const ExitIpState());
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(
        running: true,
        profile: _profile,
        hidden: const ['upload', 'chart', 'direct', 'memory', 'ip'],
        exitIp: exitIp,
      ),
      textScale: 1,
    );

    expect(find.text('上传'), findsNothing);
    expect(find.text('下载'), findsOneWidget);
    expect(find.textContaining('会话'), findsOneWidget);   // 只剩下载那一列的会话累计
    expect(find.text('代理连接'), findsOneWidget);
    expect(find.text('直连连接'), findsNothing);
    expect(find.text('内存'), findsNothing);
    expect(find.text('Fake-IP'), findsOneWidget);
    expect(find.byType(HomeExitIp), findsNothing);
    expect(find.byTooltip('重新查询出口 IP'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(exitIp.refreshes, 0);

    // 网速三项全关：整张网速卡不出现（Windows 上折线恒在，卡还在）
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(running: true, profile: _profile, hidden: const ['upload', 'download', 'chart']),
      textScale: 1,
    );
    expect(find.byType(HomeSpeedCard), isDesktopUi ? findsOneWidget : findsNothing);
  });

  testWidgets('首页卡片设置（回弹对话框）：「代理应用」只在 Android 上列出（这里不是 Android）', (tester) async {
    await _pump(tester, _page(), size: const Size(412, 892), overrides: _overrides(running: true, profile: _profile), textScale: 1);
    await tester.tap(find.byTooltip('首页卡片'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.descendant(of: find.widgetWithText(M3ListRow, '代理连接'), matching: find.byType(Switch)), findsOneWidget);
    expect(find.widgetWithText(M3ListRow, '代理应用'), findsNothing);
    expect(HomeCard.apps.label, '代理应用');
  });

  testWidgets('标题行的重查钮立即重查出口 IP，轻震一下', (tester) async {
    final haptics = recordHaptics();
    final exitIp = _ExitIp(const ExitIpState());
    await _pump(
      tester,
      _page(),
      size: const Size(412, 892),
      overrides: _overrides(running: true, profile: _profile, exitIp: exitIp),
      textScale: 1,
    );
    final before = exitIp.refreshes;   // 进页面那一次
    await tester.tap(find.byTooltip('重新查询出口 IP'));
    expect(exitIp.refreshes, before + 1);
    expect(haptics, [kLight]);
  });

  testWidgets('两列 · 够高：整页一屏不滚动，没有「活跃连接」；「网络测速」在右列撑满，两列底边对齐', (tester) async {
    for (final hidden in [const <String>[], const ['chart']]) {
      await _pump(
        tester,
        _page(),
        size: const Size(868, 820),
        overrides: _overrides(running: true, wide: true, twoPane: true, profile: _profile, hidden: hidden),
        textScale: 1,
      );

      expect(find.text('首页'), findsOneWidget);
      expect(find.text('活跃连接'), findsNothing);
      expect(find.text('核心内存'), findsOneWidget);
      expect(find.text('DNS · 跟随订阅'), findsOneWidget);
      // 一屏放得下：不能滚
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
      expect(scroll.position.maxScrollExtent, 0);
      // 「网络测速」在右列（订阅卡下面），左列最后是网速卡；两张卡的底边都贴着内容区底部留白
      final test = tester.getRect(find.byType(HomeSpeedTestCard));
      final speed = tester.getRect(find.byType(HomeSpeedCard));
      expect(test.left, greaterThan(speed.right), reason: 'hidden=$hidden');
      expect(test.top, greaterThan(tester.getRect(find.byType(HomeSubscriptionCard)).bottom));
      expect(test.bottom, closeTo(820 - 16, 0.5), reason: 'hidden=$hidden');
      expect(speed.bottom, closeTo(820 - 16, 0.5), reason: 'hidden=$hidden');
      // 「开始测速」贴在卡片底部
      expect(tester.getRect(find.text('开始测速')).bottom, greaterThan(test.bottom - 40));
    }
  });

  testWidgets('默认窗口尺寸（Windows）：首页两列连同接管方式卡、喵窝卡一屏放得下，不出滚动条', (tester) async {
    // 默认窗口去掉标题栏（40）与完整侧栏（232）后的内容区；按 Windows 的界面密度、应用自己的主题
    const window = Size(1100, 690);
    expect(Size(defaultWindowProps.width, defaultWindowProps.height), window);
    final content = Size(window.width - 232, window.height - 40);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      for (final (running, mesh) in [(false, false), (true, false), (true, true)]) {
        // 矮视口：按内容高度排、整页滚动，内容总高 = 视口 + 可滚距离
        await _pump(
          tester,
          _page(),
          size: Size(content.width, 300),
          overrides: [
            ..._overrides(running: running, wide: true, twoPane: true, profile: _profile),
            meshVisibleProvider.overrideWithValue(mesh),
          ],
          textScale: 1,
          theme: meowThemeData(brightness: Brightness.light),
        );
        final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
        final page = 300 + scroll.position.maxScrollExtent;
        RenderBox column(Type card) =>
            tester.renderObject<RenderBox>(find.ancestor(of: find.byType(card), matching: find.byType(Column)).first);
        final l = column(HomeHeroCard), r = column(HomeSubscriptionCard);
        final left = l.getMaxIntrinsicHeight(l.size.width), right = r.getMaxIntrinsicHeight(r.size.width);
        final leftWidth = tester.getSize(find.byType(HomeHeroCard)).width;
        // 接管方式卡只在 Windows / Linux 上进左列（这里的平台判断是测试机的），按左列宽度单独量
        await _pump(
          tester,
          Align(alignment: Alignment.topLeft, child: SizedBox(width: leftWidth, child: const HomeTakeoverCard())),
          size: content,
          overrides: _overrides(running: running),
          textScale: 1,
          theme: meowThemeData(brightness: Brightness.light),
        );
        final takeover = tester.getSize(find.byType(HomeTakeoverCard)).height;
        final needed = page - math.max(left, right) + math.max(left + takeover + 12, right);
        expect(needed, lessThanOrEqualTo(content.height), reason: 'running=$running mesh=$mesh');
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('两列 · 不够高（矮窗口、1.4 倍字号）：按内容高度排、整页滚动，不溢出', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(800, 440),
      overrides: _overrides(running: true, wide: true, twoPane: true, profile: _profile),
    );

    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    expect(find.text('网络测速'), findsOneWidget);
    // 手机横屏那种更矮的也一样
    await _pump(
      tester,
      _page(),
      size: const Size(800, 380),
      overrides: _overrides(running: false, wide: true, twoPane: true),
    );
    expect(find.text('未连接'), findsWidgets);
  });

  testWidgets('有侧栏的单列（700–899 宽）', (tester) async {
    await _pump(
      tester,
      _page(),
      size: const Size(600, 1500),
      overrides: _overrides(running: true, wide: true, profile: _profile),
    );

    expect(find.text('首页'), findsOneWidget);
    expect(find.text('网络测速'), findsOneWidget);
    expect(find.text('活跃连接'), findsNothing);
  });

  for (final (enabled, proxy, warning, expected, title) in [
    (true, false, true, '虚拟网卡未生效', '内核运行中'),
    (false, false, false, '仅手动代理', '内核运行中'),
    (true, false, false, '规则模式 · 保护中', '已连接'),
    (false, true, false, '规则模式 · 保护中', '已连接'),
    (true, true, true, '虚拟网卡未生效', '已连接'),
  ]) {
    testWidgets('Windows 接管状态 $enabled/$proxy/$warning', (tester) async {
      await _pump(
        tester,
        const HomeHeroCard(dense: true),
        size: const Size(320, 520),
        theme: ThemeData(platform: TargetPlatform.windows),
        overrides: _overrides(running: true, profile: _profile, tun: enabled, proxy: proxy, tunWarn: warning),
      );
      expect(find.text(expected), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      if (warning || (!enabled && !proxy)) {
        expect(find.textContaining('保护中'), findsNothing);
      }
    });
  }

  testWidgets('接管方式卡（Windows）：窄列大字号不溢出', (tester) async {
    await _pump(
      tester,
      const Align(alignment: Alignment.topLeft, child: SizedBox(width: 300, child: HomeTakeoverCard())),
      size: const Size(400, 400),
      overrides: _overrides(running: true),
    );

    expect(find.text('接管方式'), findsOneWidget);
    expect(find.text('接管全部应用的流量 · 服务已就绪'), findsOneWidget);
    expect(find.text('127.0.0.1:7890'), findsOneWidget);
    final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
    expect([for (final s in switches) s.value], [true, false]);
  });

  testWidgets('代理应用入口（Android）：摘要跟着分应用代理的设置走', (tester) async {
    Future<void> pump(AccessControl access) => _pump(
      tester,
      const Align(alignment: Alignment.topLeft, child: SizedBox(width: 288, child: HomeProxyAppsRow())),
      size: const Size(320, 300),
      overrides: _overrides(running: true, access: access),
    );

    await pump(const AccessControl());
    expect(find.text('全部应用都走代理'), findsOneWidget);

    await pump(const AccessControl(enable: true, mode: AccessControlMode.acceptSelected, acceptList: ['a', 'b', 'c']));
    expect(find.text('白名单 · 只代理选中的 3 个应用'), findsOneWidget);

    await pump(const AccessControl(enable: true, rejectList: ['a', 'b']));
    expect(find.text('黑名单 · 2 个应用不走代理'), findsOneWidget);
  });

  testWidgets('连接主卡：底色和其它卡片一样，连上时大字换成主题色', (tester) async {
    Future<void> pump({required bool running}) => _pump(
      tester,
      const SingleChildScrollView(child: HomeHeroCard()),
      size: const Size(412, 892),
      overrides: _overrides(running: running, profile: _profile),
      textScale: 1,
      theme: meowThemeData(brightness: Brightness.light),
    );
    BoxDecoration card() => tester
            .widget<AnimatedContainer>(find.descendant(of: find.byType(HomeHeroCard), matching: find.byType(AnimatedContainer)).first)
            .decoration!
        as BoxDecoration;

    final cs = MeowColors.scheme(MeowColors.brandSeed, Brightness.light);
    Color? status(String text) => tester.widget<Text>(find.text(text)).style?.color;
    await pump(running: true);
    expect(card().color, cs.card);
    expect(status('已连接'), cs.primary);
    await pump(running: false);
    expect(card().color, cs.card);
    expect(status('未连接'), cs.onSurface);
  });

  // 放在最后：要给 globalState 装一个真的 AppController（切模式经它改配置），装上就撤不掉
  testWidgets('出站模式分段：用户换了才震；点当前那段、别处改的模式都不震', (tester) async {
    final haptics = recordHaptics();
    await _pump(
      tester,
      Consumer(
        builder: (context, ref, _) {
          globalState.appController = AppController(context, ref);
          return const SingleChildScrollView(child: HomeHeroCard());
        },
      ),
      size: const Size(412, 892),
      overrides: _overrides(running: true, profile: _profile),
      textScale: 1,
    );
    // 切模式之后真实实现会防抖推一次配置给核心，测试里没有核心
    addTearDown(() {
      debouncer.cancel(FunctionTag.updateClashConfig);
      debouncer.cancel(FunctionTag.updateGroups);
    });
    final container = ProviderScope.containerOf(tester.element(find.byType(HomeHeroCard)));
    Mode mode() => container.read(patchClashConfigProvider).mode;

    await tester.tap(find.text('规则'));
    await tester.pump();
    expect(haptics, isEmpty);

    await tester.tap(find.text('直连'));
    await tester.pump();
    // 切模式排了两次防抖（推配置、刷新代理组），下面 pumpAndSettle 会走掉那 600ms：先撤掉。
    // 否则会真去推配置（取下载目录，Linux CI 上直接抛 UnsupportedError）、刷新代理组（测试里没有 appState）
    debouncer.cancel(FunctionTag.updateClashConfig);
    debouncer.cancel(FunctionTag.updateGroups);
    expect(mode(), Mode.direct);
    expect(haptics, [kSelection]);

    // 别处改的（直连档自动切、托盘）：分段跟着变，不震
    container.read(patchClashConfigProvider.notifier).updateState((s) => s.copyWith(mode: Mode.global));
    await tester.pumpAndSettle();
    expect(haptics, [kSelection]);
  });
}
