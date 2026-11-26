import 'dart:convert';
import 'package:bett_box/clash/clash.dart';
import 'package:flutter/material.dart';
import '../../../state/format.dart';

class TrafficHistoryPage extends StatefulWidget {
  const TrafficHistoryPage({super.key});
  @override
  State<TrafficHistoryPage> createState() => _TrafficHistoryState();
}

class _TrafficHistoryState extends State<TrafficHistoryPage> {
  late Future<List<Map>> rows = _read();
  String? day;
  String search = '';
  String _size(int bytes) => bytes < 1024 ? '$bytes B' : fmtSize(bytes);
  Future<List<Map>> _read() async {
    final reply = await clashCore.clashInterface.getCoreStatus(
      trafficHistory: true,
    );
    return ((jsonDecode(reply) as Map)['traffic'] as List? ?? [])
        .whereType<Map>()
        .toList();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('历史流量'),
      actions: [
        IconButton(
          icon: const Icon(Icons.refresh),
          tooltip: '刷新',
          onPressed: () => setState(() => rows = _read()),
        ),
      ],
    ),
    body: FutureBuilder<List<Map>>(
      future: rows,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const Center(child: Text('读取历史流量失败'));
        final all = snapshot.data;
        if (all == null) {
          return const Center(child: CircularProgressIndicator());
        }
        if (all.isEmpty) return const Center(child: Text('最近 30 天暂无流量记录'));
        final days = all.map((r) => r['day'] as String).toSet().toList()
          ..sort((a, b) => b.compareTo(a));
        final selected = days.contains(day) ? day : days.first;
        final visible = all
            .where(
              (r) =>
                  r['day'] == selected &&
                  ['app', 'node', 'via', 'network'].any(
                    (k) =>
                        (r[k] as String? ?? '').toLowerCase().contains(search),
                  ),
            )
            .toList();
        int bytes(Map r) => (r['up'] as int) + (r['down'] as int);
        visible.sort((a, b) => bytes(b).compareTo(bytes(a)));
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            children: [
              Row(
                children: [
                  DropdownButton<String>(
                    value: selected,
                    items: [
                      for (final d in days)
                        DropdownMenuItem(value: d, child: Text(d)),
                    ],
                    onChanged: (v) => setState(() => day = v),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      decoration: const InputDecoration(hintText: '搜索应用、节点或网络'),
                      onChanged: (v) =>
                          setState(() => search = v.trim().toLowerCase()),
                    ),
                  ),
                ],
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: (_, i) {
                    final r = visible[i];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(r['app'] == '' ? '未知应用' : r['app']),
                      subtitle: Text(
                        [
                          if (r['node'] != '') r['node'],
                          if (r['via'] != '') '经 ${r['via']}',
                          r['network'] == '' ? '未知网络' : r['network'],
                          "${r['flows']} 条连接",
                        ].join(' · '),
                      ),
                      trailing: Text(
                        '↑ ${_size(r['up'])}\n↓ ${_size(r['down'])}',
                        textAlign: TextAlign.end,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
