import 'package:flutter/material.dart';

import '../widgets/marquee_text.dart';

import 'package:file_picker/file_picker.dart';

import '../app_state.dart';
import '../report_store.dart';

/// 报告 AI 对话：以本次课堂转写为上下文回答问题。
class ReportChatPage extends StatefulWidget {
  const ReportChatPage({super.key, required this.transcript});

  final Map<String, dynamic> transcript;

  @override
  State<ReportChatPage> createState() => _ReportChatPageState();
}

class _ReportChatPageState extends State<ReportChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<Map<String, String>> _msgs = [];
  bool _busy = false;
  final List<Map<String, String>> _attachments = []; // {name, text}

  static const _presets = [
    '这节课的提问质量怎么样？',
    '学生在哪些环节参与度低？',
    '给我三条可操作的改进建议',
    '证据不足的地方有哪些？',
  ];

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _attach() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['txt', 'md', 'csv', 'json', 'log'],
      );
      if (files.isEmpty) return;
      final f = files.first;
      final bytes = await f.readAsBytes();
      final text = String.fromCharCodes(bytes);
      if (!mounted) return;
      setState(() => _attachments.add({'name': f.name, 'text': text}));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('附件读取失败：$e')));
    }
  }

  Future<void> _export() async {
    if (_msgs.isEmpty) return;
    final buf = StringBuffer();
    for (final m in _msgs) {
      buf.writeln(m['role'] == 'user' ? '问：${m['text']}' : '答：${m['text']}');
    }
    await ReportStore.save(ReportRecord(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: 'AI 对话记录 ${DateTime.now().month}/${DateTime.now().day}',
      createdAt: DateTime.now(),
      total: null,
      coverage: 0,
      level: '对话',
      dimensions: const [],
      transcript: widget.transcript,
    ));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已保存到报告历史')),
    );
  }

  Future<void> _send(String q) async {
    if (q.trim().isEmpty || _busy) return;
    setState(() {
      _msgs.add({'role': 'user', 'text': q.trim()});
      _busy = true;
    });
    _input.clear();
    _scrollBottom();
    try {
      final attachText = _attachments
          .map((a) => '【附件 ${a['name']}】\n${a['text']}')
          .join('\n\n');
      final question = attachText.isEmpty ? q.trim() : '$q.trim()\n\n$attachText';
      final answer = await api.chatReport(transcript: widget.transcript, question: question);
      if (!mounted) return;
      setState(() => _msgs.add({'role': 'ai', 'text': answer}));
    } catch (e) {
      if (!mounted) return;
      setState(() => _msgs.add({'role': 'ai', 'text': '出错了：$e'}));
    } finally {
      if (mounted) setState(() => _busy = false);
      _scrollBottom();
    }
  }

  void _scrollBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('课堂 AI 对话')),
      body: Column(
        children: [
          Expanded(
            child: _msgs.isEmpty
                ? ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const Text('可以直接问，也可以点下面的问题：',
                          style: TextStyle(color: Colors.grey, fontSize: 12)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _presets
                            .map((p) => ActionChip(label: Text(p), onPressed: () => _send(p)))
                            .toList(),
                      ),
                    ],
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(16),
                    itemCount: _msgs.length,
                    itemBuilder: (_, i) {
                      final m = _msgs[i];
                      final mine = m['role'] == 'user';
                      return Align(
                        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.all(12),
                          constraints: const BoxConstraints(maxWidth: 520),
                          decoration: BoxDecoration(
                            color: mine
                                ? Theme.of(context).colorScheme.primaryContainer
                                : Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(m['text'] ?? '', style: const TextStyle(fontSize: 13)),
                        ),
                      );
                    },
                  ),
          ),
          if (_attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(
                spacing: 6,
                children: _attachments
                    .map((a) => Chip(
                          label: Text(a['name']!, style: const TextStyle(fontSize: 11)),
                          onDeleted: () => setState(() => _attachments.remove(a)),
                        ))
                    .toList(),
              ),
            ),
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      decoration: const InputDecoration(
                        hintText: '问点什么…',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onSubmitted: _send,
                    ),
                  ),
                  IconButton(
                    tooltip: '添加文本附件',
                    onPressed: _attach,
                    icon: const Icon(Icons.attach_file),
                  ),
                  IconButton(
                    tooltip: '导出对话到报告历史',
                    onPressed: _msgs.isEmpty ? null : _export,
                    icon: const Icon(Icons.save_alt),
                  ),
                  const SizedBox(width: 4),
                  IconButton.filled(
                    onPressed: _busy ? null : () => _send(_input.text),
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
