import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

const navy = Color(0xFF071426);
const panel = Color(0xFF10243D);
const blue = Color(0xFF2878FF);
const cyan = Color(0xFF45C7FF);

void main() => runApp(const MysApp());

class MysApp extends StatelessWidget {
  const MysApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'MYS AI Studio',
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: navy,
      colorScheme: ColorScheme.fromSeed(seedColor: blue, brightness: Brightness.dark),
      useMaterial3: true,
      inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: panel,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
      ),
    ),
    home: const HomePage(),
  );
}

class Attachment {
  final String name;
  final String mime;
  final Uint8List bytes;
  final bool image;
  Attachment(this.name, this.mime, this.bytes, this.image);
}

class ChatMessage {
  final String role;
  final String text;
  final List<Attachment> files;
  ChatMessage(this.role, this.text, [this.files = const []]);
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _secure = const FlutterSecureStorage();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _picker = ImagePicker();
  final List<ChatMessage> _messages = [];
  final List<Attachment> _pending = [];
  String _baseUrl = 'https://api.openai.com/v1';
  String _model = 'gpt-4o-mini';
  String _apiKey = '';
  bool _busy = false;
  bool _agentMode = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await _secure.read(key: 'api_key') ?? '';
    if (!mounted) return;
    setState(() {
      _baseUrl = prefs.getString('base_url') ?? _baseUrl;
      _model = prefs.getString('model') ?? _model;
      _apiKey = key;
    });
  }

  Future<void> _settings() async {
    final base = TextEditingController(text: _baseUrl);
    final model = TextEditingController(text: _model);
    final key = TextEditingController(text: _apiKey);
    final form = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      backgroundColor: panel,
      title: const Text('إعدادات الاتصال'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: base, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'عنوان API الأساسي')),
        const SizedBox(height: 12),
        TextField(controller: model, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'اسم النموذج')),
        const SizedBox(height: 12),
        TextField(controller: key, obscureText: true, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'API Key')),
        const SizedBox(height: 8),
        const Text('استخدم مزودًا متوافقًا مع OpenAI Chat Completions. المفتاح يُحفظ في التخزين الآمن على الجهاز.', style: TextStyle(color: Colors.white60, fontSize: 12)),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('حفظ')),
      ],
    ));
    if (form == true) {
      final normalized = base.text.trim().replaceAll(RegExp(r'/+$'), '');
      if (normalized.isEmpty || model.text.trim().isEmpty) {
        setState(() => _error = 'أدخل عنوان API واسم النموذج.');
      } else {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('base_url', normalized);
        await prefs.setString('model', model.text.trim());
        await _secure.write(key: 'api_key', value: key.text.trim());
        setState(() {
          _baseUrl = normalized; _model = model.text.trim(); _apiKey = key.text.trim(); _error = null;
        });
      }
    }
    base.dispose(); model.dispose(); key.dispose();
  }

  Future<void> _pickImage() async {
    try {
      final x = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 85, maxWidth: 1800);
      if (x == null) return;
      final bytes = await x.readAsBytes();
      setState(() => _pending.add(Attachment(x.name, _mime(x.name), bytes, true)));
    } catch (e) { setState(() => _error = 'تعذر اختيار الصورة: $e'); }
  }

  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(withData: true, allowMultiple: false);
      if (result == null || result.files.isEmpty) return;
      final f = result.files.single;
      final bytes = f.bytes ?? (f.path != null ? await File(f.path!).readAsBytes() : null);
      if (bytes == null) { setState(() => _error = 'تعذر قراءة الملف.'); return; }
      final isText = _isText(f.name);
      if (!isText) {
        setState(() => _error = 'الإصدار الحالي يقرأ الملفات النصية والصور فقط.'); return;
      }
      setState(() => _pending.add(Attachment(f.name, mime, bytes, false)));
    } catch (e) { setState(() => _error = 'تعذر فتح الملف: $e'); }
  }

  String _mime(String name) {
    final n = name.toLowerCase();
    if (n.endsWith('.png')) return 'image/png';
    if (n.endsWith('.webp')) return 'image/webp';
    if (n.endsWith('.gif')) return 'image/gif';
    return 'image/jpeg';
  }
  bool _isText(String name) => RegExp(r'\.(txt|md|csv|json|xml|log|yaml|yml)$', caseSensitive: false).hasMatch(name);

  Future<void> _send() async {
    final text = _input.text.trim();
    if (_busy || (text.isEmpty && _pending.isEmpty)) return;
    if (_apiKey.isEmpty) { setState(() => _error = 'أضف API Key من الإعدادات أولًا.'); await _settings(); return; }
    final files = List<Attachment>.from(_pending);
    final userText = text.isEmpty ? 'حلّل المرفقات التالية.' : text;
    setState(() {
      _messages.add(ChatMessage('user', userText, files));
      _pending.clear(); _input.clear(); _busy = true; _error = null;
    });
    _jumpDown();
    try {
      final history = <Map<String, dynamic>>[
        {'role': 'system', 'content': _agentMode
          ? 'أنت MYS AI Agent، مساعد تنفيذي متعدد المجالات. حلّل الهدف، ضع خطوات عملية، اذكر الافتراضات والمخاطر، ولا تدّع تنفيذ أي إجراء خارجي لم تنفذه.'
          : 'أنت MYS AI Studio، مساعد ذكي واضح ودقيق. أجب بلغة المستخدم، وادعم العربية.'}
      ];
      for (final m in _messages.take(_messages.length - 1)) {
        history.add({'role': m.role, 'content': m.text});
      }
      final content = <Map<String, dynamic>>[{'type': 'text', 'text': userText}];
      for (final a in files) {
        if (a.image) {
          content.add({'type': 'image_url', 'image_url': {'url': 'data:${a.mime};base64,${base64Encode(a.bytes)}'}});
        } else {
          content.add({'type': 'text', 'text': '\n\n[محتوى الملف: ${a.name}]\n${utf8.decode(a.bytes, allowMalformed: true)}'});
        }
      }
      history.add({'role': 'user', 'content': content});
      final uri = Uri.parse('$_baseUrl/chat/completions');
      final response = await http.post(uri,
        headers: {'Authorization': 'Bearer $_apiKey', 'Content-Type': 'application/json'},
        body: jsonEncode({'model': _model, 'messages': history, 'temperature': 0.6}),
      ).timeout(const Duration(seconds: 90));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('HTTP ${response.statusCode}: ${_short(response.body)}');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final answer = data['choices']?[0]?['message']?['content'];
      final answerText = answer is String ? answer : (answer is List ? answer.map((e) => e['text'] ?? '').join('\n') : null);
      if (answerText == null || answerText.toString().trim().isEmpty) throw Exception('استجابة النموذج فارغة أو غير مفهومة.');
      setState(() => _messages.add(ChatMessage('assistant', answerText.toString())));
    } on SocketException {
      setState(() => _error = 'لا يوجد اتصال بالإنترنت. تحقق من الشبكة ثم أعد المحاولة.');
    } catch (e) {
      setState(() => _error = 'فشل الاتصال: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) { setState(() => _busy = false); _jumpDown(); }
    }
  }

  String _short(String value) => value.length > 500 ? '${value.substring(0, 500)}…' : value;
  void _jumpDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    });
  }

  @override
  void dispose() { _input.dispose(); _scroll.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Directionality(textDirection: TextDirection.rtl, child: Scaffold(
    appBar: AppBar(
      backgroundColor: navy, titleSpacing: 16,
      title: Row(children: [
        Container(width: 38, height: 38, decoration: BoxDecoration(gradient: const LinearGradient(colors: [blue, cyan]), borderRadius: BorderRadius.circular(12)), child: const Icon(Icons.auto_awesome, color: Colors.white)),
        const SizedBox(width: 10),
        const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('MYS AI Studio', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          Text('مساحة الذكاء الاصطناعي', style: TextStyle(fontSize: 11, color: Colors.white60)),
        ]),
      ]),
      actions: [
        IconButton(onPressed: () => setState(() => _agentMode = !_agentMode), tooltip: 'تبديل وضع الوكيل', icon: Icon(Icons.hub, color: _agentMode ? cyan : Colors.white70)),
        IconButton(onPressed: _settings, icon: const Icon(Icons.tune)),
      ],
    ),
    body: Column(children: [
      Container(
        margin: const EdgeInsets.fromLTRB(14, 4, 14, 10), padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(16), border: Border.all(color: Colors.white10)),
        child: Row(children: [
          Icon(_agentMode ? Icons.smart_toy : Icons.chat_bubble_outline, color: cyan),
          const SizedBox(width: 9),
          Expanded(child: Text(_agentMode ? 'وضع الوكيل • تحليل وتخطيط وتنفيذ إرشادي' : 'وضع المحادثة • $_model', style: const TextStyle(fontSize: 12, color: Colors.white70))),
          if (_apiKey.isEmpty) const Text('إعداد مطلوب', style: TextStyle(color: Colors.orangeAccent, fontSize: 11)),
        ]),
      ),
      if (_error != null) Container(
        margin: const EdgeInsets.symmetric(horizontal: 14), padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Colors.red.withOpacity(.12), borderRadius: BorderRadius.circular(12)),
        child: Row(children: [const Icon(Icons.error_outline, color: Colors.orangeAccent, size: 18), const SizedBox(width: 8), Expanded(child: Text(_error!, style: const TextStyle(fontSize: 12))), IconButton(onPressed: () => setState(() => _error = null), icon: const Icon(Icons.close, size: 17))]),
      ),
      Expanded(child: _messages.isEmpty ? _welcome() : ListView.builder(
        controller: _scroll, padding: const EdgeInsets.fromLTRB(14, 8, 14, 18),
        itemCount: _messages.length + (_busy ? 1 : 0),
        itemBuilder: (context, i) {
          if (i == _messages.length) return const Align(alignment: Alignment.centerRight, child: Padding(padding: EdgeInsets.all(12), child: Row(mainAxisSize: MainAxisSize.min, children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 8), Text('يفكر...', style: TextStyle(color: Colors.white60))])));
          return _bubble(_messages[i]);
        },
      )),
      if (_pending.isNotEmpty) SizedBox(height: 64, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: _pending.map((a) => Container(
        margin: const EdgeInsets.only(left: 8, top: 8, bottom: 8), padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [Icon(a.image ? Icons.image : Icons.description, color: cyan, size: 18), const SizedBox(width: 6), SizedBox(width: 100, child: Text(a.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))), IconButton(onPressed: () => setState(() => _pending.remove(a)), icon: const Icon(Icons.close, size: 16))]),
      )).toList())),
      _composer(),
    ]),
  ));

  Widget _welcome() => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [
    Container(width: 76, height: 76, decoration: BoxDecoration(gradient: const LinearGradient(colors: [blue, cyan]), borderRadius: BorderRadius.circular(24)), child: const Icon(Icons.auto_awesome, size: 38, color: Colors.white)),
    const SizedBox(height: 20),
    const Text('ابدأ فكرتك مع MYS', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
    const SizedBox(height: 8),
    const Text('اسأل، حلّل الملفات والصور، أو فعّل وضع الوكيل للحصول على خطوات تنفيذية.', textAlign: TextAlign.center, style: TextStyle(color: Colors.white60, height: 1.6)),
    const SizedBox(height: 18),
    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: ['حلّل فكرة مشروع', 'اكتب خطة عمل', 'اشرح ملفًا'].map((s) => ActionChip(label: Text(s), onPressed: () => _input.text = s)).toList()),
  ])));

  Widget _bubble(ChatMessage m) {
    final mine = m.role == 'user';
    return Align(alignment: mine ? Alignment.centerRight : Alignment.centerLeft, child: Container(
      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * .88),
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: mine ? const Color(0xFF174A86) : panel, borderRadius: BorderRadius.circular(17), border: Border.all(color: Colors.white10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (m.files.isNotEmpty) ...m.files.map((a) => Padding(padding: const EdgeInsets.only(bottom: 6), child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(a.image ? Icons.image : Icons.attach_file, size: 15, color: cyan), const SizedBox(width: 5), Text(a.name, style: const TextStyle(fontSize: 11, color: Colors.white70))]))),
        SelectableText(m.text, style: const TextStyle(height: 1.55, fontSize: 14)),
      ]),
    ));
  }

  Widget _composer() => SafeArea(top: false, child: Container(
    padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
    decoration: const BoxDecoration(color: Color(0xFF0A1B30), border: Border(top: BorderSide(color: Colors.white10))),
    child: Column(children: [
      Row(children: [
        IconButton(onPressed: _busy ? null : _pickImage, icon: const Icon(Icons.image_outlined, color: cyan), tooltip: 'إرفاق صورة'),
        IconButton(onPressed: _busy ? null : _pickFile, icon: const Icon(Icons.attach_file, color: cyan), tooltip: 'إرفاق ملف نصي'),
        Expanded(child: TextField(controller: _input, minLines: 1, maxLines: 5, textInputAction: TextInputAction.newline, decoration: const InputDecoration(hintText: 'اكتب رسالتك...', contentPadding: EdgeInsets.symmetric(horizontal: 15, vertical: 12)))),
        const SizedBox(width: 8),
        Container(decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [blue, cyan])), child: IconButton(onPressed: _busy ? null : _send, icon: const Icon(Icons.arrow_upward, color: Colors.white))),
      ]),
    ]),
  ));
}
