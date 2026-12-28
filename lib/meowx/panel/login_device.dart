import '../config/subscription_device.dart';
import 'models.dart';

/// 登录时没有自动导入的订阅时，也可通过一次受管订阅 GET 登记本机。
/// 只处理本次登录返回的订阅，不导入、不切换配置。主控返回设备 ID 后停止。
Future<void> registerLoginDevice({
  required String base,
  required Iterable<RemoteSubscription> subscriptions,
  required SubscriptionDevices devices,
  required bool Function() isCurrent,
  required Future<bool> Function() enabled,
  required Future<String> Function() subscriptionToken,
  required Future<String?> Function(String url, Map<String, String> headers)
  get,
}) async {
  if (!isCurrent() || devices.platform != 'android') return;
  final candidates = subscriptions.where(
    (s) =>
        (s.expireAt == null || s.expireAt!.isAfter(DateTime.now())) &&
        (s.filename.isNotEmpty || s.subscriptionPath.isNotEmpty) &&
        subscriptionDeviceOrigin(
              s.downloadUrl(base, subscriptionToken: ''),
              base,
            ) !=
            null,
  );
  if (candidates.isEmpty) return;

  // 旧主控没有能力查询接口。不尝试手动创建设备，也不影响正常登录。
  try {
    if (!await enabled()) return;
  } catch (_) {
    return;
  }
  String? token;
  for (final sub in candidates) {
    if (!isCurrent()) return;
    var url = sub.downloadUrl(base, subscriptionToken: '');
    final uri = Uri.parse(url);
    if (!sub.subscriptionPath
            .replaceFirst(RegExp(r'^/'), '')
            .startsWith('x/') &&
        !(uri.queryParameters['token']?.isNotEmpty ?? false)) {
      token ??= await subscriptionToken();
      if (!isCurrent() || token.isEmpty) return;
      url = sub.downloadUrl(base, subscriptionToken: token);
      if (Uri.parse(url).queryParameters['token'] != token) continue;
    }
    final headers = await devices.headers(url, base, null);
    if (!isCurrent() ||
        headers == null ||
        !headers.containsKey(deviceKeyHeader)) {
      return;
    }
    final id = await get(url, headers);
    if ((int.tryParse(id ?? '') ?? 0) > 0) return;
  }
}
