import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart' hide NotificationVisibility;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:disable_battery_optimization/disable_battery_optimization.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io' show WebSocket, File, Platform;

import '../../api/course.dart';
import '../../api/image.dart';
import '../../models/user.dart';
import '../../models/presentation.dart';
import '../../session/rain_group.dart';
import '../../setting/rain_link.dart';
import '../../platform.dart';
import '../../push/notification.dart';
import '../../utils/logger.dart';
import '../../utils/storage.dart';
import '../../utils/time.dart';
import '../widget/image_thumbnail.dart';

part 'connect.dart';
part 'timeline.dart';
part 'ppt_view.dart';

class PresentationPage extends StatefulWidget {
  final User account;
  final Future<WebSocket> Function(String url) connect;
  final String lessonId;
  final String title;

  const PresentationPage({
    super.key,
    this.connect = WebSocket.connect,
    required this.account,
    required this.lessonId,
    required this.title,
  });

  @override
  State<PresentationPage> createState() => _PresentationPageState();
}

abstract class _PresentationPageStateBase extends State<PresentationPage> {
  // 课件和 WebSocket 只使用主账号，其他操作按本节课的联动设置分发。
  late final RainGroup _group = RainGroup(widget.account);
  late final RCCourseApi _api = RCCourseApi(widget.account);
  bool get _isCurrentAccount => mounted && _group.isCurrent;
  List<RainResult> _entryResults = [];
  bool _submitting = false;

  String? _entryError;
  WebSocket? _ws;
  final ScrollController _scrollController = ScrollController();
  final PageController _pageController = PageController();

  int _currentSlideIndex = 0; // 当前浏览的页码
  int _currentLessonSlideIndex = 0; // 课堂播放的页码
  int _totalCount = 0;
  List<Map<String, dynamic>> _slides = [];
  String? _currentPresentationId;
  String? _currentPresentationTitle;
  final List<String> _unlockedProblemIds = [];

  bool _isLoading = false;
  bool _isInitialized = false;
  final List<TimelineEvent> _timeline = [];

  Problem? _currentProblem;
  String? _timelineProblemId; // 从timeline点击的题目
  final Map<String, String> _textAnswersByProblem = {};
  bool _isProblemExpanded = true;

  String? get _currentProblemId => _currentProblem?.problemId;

  List<String>? get _answer {
    final answers = _currentProblem?.answers;
    if (answers == null || answers.isEmpty) return null;
    return List<String>.from(answers);
  }

  set _answer(List<String>? value) {
    final problem = _currentProblem;
    if (problem == null) return;
    problem.answers
      ..clear()
      ..addAll(value ?? <String>[]);
  }

  String? get _textAnswer =>
      _currentProblemId == null ? null : _textAnswersByProblem[_currentProblemId];
  set _textAnswer(String? value) {
    final id = _currentProblemId;
    if (id == null) return;
    value == null ? _textAnswersByProblem.remove(id) : _textAnswersByProblem[id] = value;
  }

  // 图片选择相关
  final List<XFile> _selectedImages = [];
  static const int _maxImageCount = 9;
  final List<String> _uploadedImageUrls = []; // 已上传的图片 URL

  // 倒计时相关
  int? _countdownSeconds;
  Timer? _countdownTimer;

  // 全屏状态
  bool _isFullScreen = false;

  // 控件可见性
  bool _isControlsVisible = true;

  // 下载进度
  bool _isDownloading = false;
  int _downloadedCount = 0;
  int _downloadTotal = 0;

  void _toSlide(int slideIndex, {bool animate = true}) {
    final targetIndex = slideIndex - 1;
    if (targetIndex < 0) return;

    setState(() {
      _currentLessonSlideIndex = targetIndex;
      _currentSlideIndex = targetIndex;
      if (targetIndex < _slides.length) {
        _currentProblem = _slides[targetIndex]['problem'];
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients) return;

      if (animate) {
        _pageController.animateToPage(
          targetIndex,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeInOut
        );
      } else {
        _pageController.jumpToPage(targetIndex);
      }
    });
  }

  Future<void> _loadPresentation(String presentationId) async {
    if (!_isCurrentAccount || _isLoading || presentationId == _currentPresentationId) return;

    setState(() {
      _isLoading = true;
    });

    try {
      final pptData = await _api.getPresentation(presentationId);
      if (!_isCurrentAccount) return;
      if (pptData != null) {
        final presentation = Presentation.fromJson(pptData);
        setState(() {
          _slides = presentation.slides
              .map((slide) => {
                    'index': slide.index,
                    'cover': slide.cover,
                    'coverAlt': slide.coverAlt,
                    'thumbnail': slide.thumbnail,
                    'problem': slide.problem,
                  })
              .toList();
          _totalCount = presentation.slides.length;
          _currentPresentationId = presentationId;
          _currentPresentationTitle = presentation.title;
          if (_slides.isNotEmpty && _currentSlideIndex >= 0 && _currentSlideIndex < _slides.length) {
            _currentProblem = presentation.slides[_currentSlideIndex].problem;
          }
          _isLoading = false;
        });
      }
    } catch (e) {
      logger.e('加载 PPT 失败：$e');
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
    }
  }

  void _startCountdown(int seconds) {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      setState(() {
        if (_countdownSeconds != null && _countdownSeconds! > 0) {
          _countdownSeconds = _countdownSeconds! - 1;
        } else {
          timer.cancel();
        }
      });
    });
  }

  void _addTimelineEvents(List timeline) {
    for (var event in timeline) {
      final type = event['type'];
      final code = event['code'];
      final title = event['title'];
      final dt = event['dt'];
      final si = event['si'];
      final total = event['total'];
      final limit = event['limit'];
      final prob = event['prob'];
      final pres = event['pres'];

      if (type != null) {
        String eventType = type;
        String eventTitle = title ?? '';

        if (type == 'event' && code != null) {
          if (code == 'RANDOM_PICK') {
            eventType = 'randompick';
            eventTitle = title ?? '随机点名';
          }
        }

        if (eventType == 'slide') {
          continue;
        }

        setState(() {
          _timeline.add(TimelineEvent(
            type: eventType,
            code: code,
            title: eventTitle,
            slideIndex: si,
            total: total,
            limit: limit,
            timestamp: DateTime.fromMillisecondsSinceEpoch(dt),
            problemId: prob,
            presentationId: pres,
            problemDt: dt
          ));

          if (eventType == 'problem' && prob != null && !_unlockedProblemIds.contains(prob)) {
            _unlockedProblemIds.add(prob);
          }
        });
      }
    }

    _scrollTimelineToBottom();
  }

  /// 时间线滚动到底部
  void _scrollTimelineToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  String _getProblemTypeLabel(int type) {
    return ProblemType.fromId(type).label;
  }
}

class _PresentationPageState extends _PresentationPageStateBase
    with _ConnectMixin, _TimelineMixin, _PptViewMixin {
  @override
  void initState() {
    super.initState();
    _initialize();
  }

  @override
  void dispose() {
    _group.close();
    // 发送离开课堂消息
    if (_ws != null) {
      final leaveData = {
        "op": "leavelesson",
        "lessonid": widget.lessonId
      };
      _ws?.add(jsonEncode(leaveData));
    }

    _countdownTimer?.cancel();
    _ws?.close();
    _pageController.dispose();
    _scrollController.dispose();
    if (_ws != null && (Platform.isAndroid || Platform.isIOS)) _stopForegroundService();

    // 恢复方向与系统栏
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    super.dispose();
  }

  Future<void> _initialize() async {
    const changed = '账号已切换或失效，请返回课程列表重新进入';
    if (!_isCurrentAccount) {
      _entryError = changed;
      return;
    }

    try {
      final results = await _group.enter(widget.lessonId);
      if (!mounted) return;
      final token = _group.tokenFor(widget.lessonId);
      if (!_isCurrentAccount || token == null || results.isEmpty || !results.first.ok) {
        setState(() => _entryError = !_isCurrentAccount ? changed :
            results.firstOrNull?.error ?? '未获取到课堂凭证，请返回重试');
        return;
      }
      setState(() => _entryResults = results);
      if (results.successes != results.length) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(results.summary('签到')), action: SnackBarAction(
            label: '查看详情', onPressed: _showLinks,
          )),
        );
      }
      await _connectWebSocket(token);
    } catch (e) {
      logger.e('进入课堂失败：$e');
      if (mounted) setState(() => _entryError = '进入课堂失败，请返回重试');
    }
  }

  void _showLinks() {
    if (!_isCurrentAccount) return;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('本节课的联动设置'),
        content: Text([
          '当前账号：${widget.account.name}',
          '联动账号：${_group.linked.map((u) => u.name).join("、")}',
          '',
          for (final action in RainAction.values)
            '${action.label}：${_group.settings.actions.contains(action) ? "开" : "关"}',
          if (_entryResults.isNotEmpty) ...['', '进入课堂', _entryResults.details],
        ].join('\n')),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_isFullScreen,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _isFullScreen) {
          _toggleFullScreen();
        }
      },
      child: Scaffold(
        appBar: _isFullScreen ? null : AppBar(
          title: Text(widget.title),
          actions: [
            if (_group.linked.isNotEmpty)
              TextButton.icon(
                onPressed: _showLinks,
                icon: const Icon(Icons.group_outlined),
                label: Text('联动 ${_group.linked.length}'),
              ),
          ],
        ),
      body: _entryError != null
          ? Center(child: Text(_entryError!))
          : _isLoading
          ? const Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text(
                    '加载 PPT 中...',
                    style: TextStyle(color: Colors.grey),
                  ),
                ],
              ),
            )
          : !_isInitialized
              ? const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text(
                        '等待课堂数据...',
                        style: TextStyle(color: Colors.grey),
                      ),
                    ],
                  ),
                )
              : _isFullScreen
                  ? ColoredBox(
                      color: Colors.black,
                      child: _buildFullScreenPPT(),
                    )
                  : Column(
                  children: [
                    _buildSlideViewer(),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            if (_currentProblem != null)
                              _buildProblemPanel(),
                            _buildTimelineList(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}
