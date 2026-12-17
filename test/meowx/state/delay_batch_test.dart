import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:meowx/meowx/state/delay_batch.dart';

const _url = 'https://test.example/204';

void main() {
  late StreamController<Map<String, Object?>> messages;
  late Map<String, dynamic> request;
  late List<(String, int)> results;
  var reply = Future.value('');

  setUp(() {
    messages = StreamController.broadcast();
    request = {};
    results = [];
    reply = Future.value('');
  });

  Future<bool> run({Duration idle = const Duration(seconds: 15)}) => runDelayBatch(
    const [(name: 'A', url: _url), (name: 'B', url: _url)],
    idle: idle,
    mode: 'url',
    messages: messages.stream,
    start: (data) {
      request = json.decode(data) as Map<String, dynamic>;
      return reply;
    },
    onResult: (node, value) => results.add((node.name, value)),
  );

  void push(Map<String, Object?> data, {String? batch, String type = 'meowDelayBatch'}) =>
      messages.add({'type': type, 'data': {'batch': batch ?? request['batch'], ...data}});

  test('整批只发一个请求，带上并发数；结果逐个回，收到 done 才结束', () async {
    var ended = false;
    final done = run().then((v) {
      ended = true;
      return v;
    });
    expect(request['nodes'], [
      {'name': 'A', 'url': _url},
      {'name': 'B', 'url': _url},
    ]);
    expect(request['concurrency'], delayBatchConcurrency);
    expect(request['mode'], 'url');

    push({'name': 'B', 'url': _url, 'value': 80});
    await pumpEventQueue();
    expect(results, [('B', 80)]);
    expect(ended, isFalse);

    push({'name': 'A', 'url': _url, 'value': -1});
    push({'done': true, 'canceled': false});
    expect(await done, isTrue);
    expect(results, [('B', 80), ('A', -1)]);
  });

  test('健康检查推的 delay、别的批次的结果都不算这一批的', () async {
    final done = run();
    push({'name': 'A', 'url': _url, 'value': 5}, type: 'delay');
    push({'name': 'A', 'url': _url, 'value': 6}, batch: 'other');
    push({'done': true, 'canceled': false}, batch: 'other');
    await pumpEventQueue();
    expect(results, isEmpty);
    push({'done': true, 'canceled': false});
    expect(await done, isTrue);
  });

  test('事件比「已开始」的回包先到也不丢', () async {
    final late = Completer<String>();
    reply = late.future;
    final done = run();
    push({'name': 'A', 'url': _url, 'value': 12});
    push({'done': true, 'canceled': false});
    expect(await done, isTrue);
    expect(results, [('A', 12)]);
    late.complete('');
  });

  test('换配置 / 停核心取消了这一批：返回 false', () async {
    final done = run();
    push({'done': true, 'canceled': true});
    expect(await done, isFalse);
  });

  test('没能开始（核心报错、通道断了）：返回 false', () async {
    reply = Future.value('{"error":"no active profile"}');
    expect(await run(), isFalse);
    reply = Future.error(StateError('closed'));
    expect(await run(), isFalse);
  });

  test('一直有结果就一直等；够久没有动静才放弃', () async {
    bool? completed;
    final done = run(idle: const Duration(milliseconds: 300)).then((v) => completed = v);
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      push({'name': 'A', 'url': _url, 'value': 1});
    }
    await pumpEventQueue();
    expect(completed, isNull);
    expect(await done, isFalse);
  });
}
