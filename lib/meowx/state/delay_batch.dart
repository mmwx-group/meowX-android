import 'dart:async';
import 'dart:convert';

import 'package:meowx/clash/clash.dart';
import 'package:meowx/common/common.dart';
import 'package:meowx/enum/enum.dart';

typedef DelayBatchNode = ({String name, String url});

/// 同时测几个。与 meowC（Go 内核）一致；iOS 是 10，那是为扩展 50MB 内存上限收紧的。要改只改这里，内核照传过去的值开窗口。
const delayBatchConcurrency = 50;

/// 把一批节点一次交给内核测延迟（内核 core/src/delay_batch.rs，做法同 iOS 的 `GroupProbe.measureAll`）：内核滑动窗口限并发，
/// 每个节点的 5 秒从轮到它才算；测完一个经 `meowDelayBatch` 事件回一个（超时 / 失败是 -1）。整批只发一个马上返回的请求，不占 isolate。
///
/// 返回 true = 整批测完（没回结果的节点按超时算）；false = 没测完：换了配置、内核停了、没能开始，或者 [idle] 这么久没有动静
/// （每个节点至多 5 秒，正常测着不会这么久没有事件；服务进程重启丢了事件时靠它收场）。
Future<bool> runDelayBatch(
  List<DelayBatchNode> nodes, {
  required String mode,
  required void Function(DelayBatchNode node, int value) onResult,
  Future<String> Function(String data)? start,
  Stream<Map<String, Object?>>? messages,
  Duration idle = const Duration(seconds: 15),
}) async {
  final id = utils.id;
  final ended = Completer<bool>();
  void end(bool completed) {
    if (!ended.isCompleted) ended.complete(completed);
  }

  var watchdog = Timer(idle, () => end(false));
  // 先听再发：第一个结果可能比「已开始」的回包先到
  final sub = (messages ?? clashMessage.controller.stream).listen((message) {
    final data = message['data'];
    if (message['type'] != 'meowDelayBatch' || data is! Map || data['batch'] != id) return;
    watchdog.cancel();
    watchdog = Timer(idle, () => end(false));
    if (data['done'] == true) {
      end(data['canceled'] != true);
    } else {
      onResult((name: data['name'] as String, url: data['url'] as String), data['value'] as int);
    }
  });
  final request = json.encode({
    'batch': id,
    'nodes': [
      for (final n in nodes) {'name': n.name, 'url': n.url},
    ],
    'mode': mode,
    'timeout': httpTimeoutDuration.inMilliseconds,
    'concurrency': delayBatchConcurrency,
  });
  void failed(Object reason) {
    commonPrint.log('批量测速没能开始：$reason');
    end(false);
  }

  unawaited(
    (start ?? _start)(request).then((reason) {
      if (reason.isNotEmpty) failed(reason);
    }, onError: failed),
  );
  try {
    return await ended.future;
  } finally {
    watchdog.cancel();
    unawaited(sub.cancel());
  }
}

Future<String> _start(String data) =>
    clashCore.clashInterface.invoke<String>(method: ActionMethod.meowDelayBatch, data: data);
