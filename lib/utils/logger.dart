import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

final AppLogOutput appLogOutput = AppLogOutput();

final Logger logger = Logger(
  filter: ProductionFilter(),
  printer: PrettyPrinter(
    methodCount: 0,
    errorMethodCount: 8,
    lineLength: 120,
    colors: false,
    printEmojis: false,
    dateTimeFormat: DateTimeFormat.dateAndTime
  ),
  output: appLogOutput
);

Future<void> initLogger() => appLogOutput.init();


Future<bool?> exportLog() async {
  try {
    await appLogOutput.flush();
    final file = appLogOutput.file;
    if (file == null || !await file.exists()) {
      logger.e('导出日志失败: 日志文件不存在');
      return false;
    }

    final shareResult = await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/plain')],
        subject: 'CourseHelper log',
        text: 'CourseHelper log'
      ),
    );

    if (shareResult.status == ShareResultStatus.dismissed) {
      return null;
    } // 取消分享
    return true;
  } catch (e) {
    logger.e('导出日志失败: $e');
    return false;
  }
}

class AppLogOutput extends LogOutput {
  static const int maxLines = 3000;
  static const int maxLogFileSize = 5 * 1024 * 1024;

  final List<String> _buffer = [];
  File? _file;
  Future<void> _writeChain = Future<void>.value();

  File? get file => _file;

  Future<void> flush() => _writeChain;

  @override
  Future<void> init() async {
    final dir = await _resolveLogDirectory();
    _file = File('${dir.path}${Platform.pathSeparator}logs${Platform.pathSeparator}app.log');
    try {
      await _file!.parent.create(recursive: true);
    } catch (_) {}
    await _loadHistory();
    await _maybeRotate();
  }

  @override
  void output(OutputEvent event) {
    for (final line in event.lines) {
      debugPrint(line);
    }
    _buffer.addAll(event.lines);
    if (_buffer.length > maxLines) {
      _buffer.removeRange(0, _buffer.length - maxLines);
    }
    _enqueueAppend(event.lines);
  }

  Future<Directory> _resolveLogDirectory() async {
    try {
      final external = await getExternalStorageDirectory();
      if (external != null) return external;
    } catch (_) {}
    return getApplicationSupportDirectory();
  }

  Future<void> _loadHistory() async {
    final file = _file;
    if (file == null) return;
    try {
      if (!await file.exists()) return;
      final lines = await file.readAsLines();
      _buffer
        ..clear()
        ..addAll(
          lines.length > maxLines ? lines.sublist(lines.length - maxLines) : lines,
        );
    } catch (_) {}
  }

  void _enqueueAppend(List<String> lines) {
    _writeChain = _writeChain.then((_) => _appendToFile(lines));
  }

  Future<void> _appendToFile(List<String> lines) async {
    final file = _file;
    if (file == null) return;
    try {
      await file.writeAsString('${lines.join('\n')}\n', mode: FileMode.append, flush: true);
      await _maybeRotate();
    } catch (_) {}
  }

  Future<void> _maybeRotate() async {
    final file = _file;
    if (file == null) return;
    try {
      if (!await file.exists()) return;
      final length = await file.length();
      if (length <= maxLogFileSize) return;
      final rotated = File('${file.path}.1');
      if (await rotated.exists()) {
        await rotated.delete();
      }
      await file.rename(rotated.path);
      await file.create();
    } catch (_) {}
  }
}
