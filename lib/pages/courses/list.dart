import 'package:flutter/material.dart';
import 'dart:async';
import 'package:dio/dio.dart';
import 'package:collection/collection.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../platform.dart';
import '../../api/course.dart';
import '../../api/api_service.dart';
import '../../session/account.dart';
import '../../session/rain_group.dart';
import 'rain_link.dart';
import '../../models/course.dart';
import '../../models/user.dart';
import '../../models/active.dart';
import '../../utils/logger.dart';
import '../widget/scan.dart';
import '../widget/avatar.dart';
import '../actives/sign_in/sign_in.dart';
import '../actives/topic_discuss.dart';
import '../actives/quiz.dart';
import '../actives/evaluate.dart';
import '../actives/vote.dart';
import '../actives/questionnaire.dart';
import '../actives/pick.dart';
import 'content.dart';
import '../presentation/presentation.dart';
import '../push/groups.dart';
import '../../push/easemob.dart';
import '../../push/notification.dart';


class CoursesPage extends StatefulWidget {
  const CoursesPage({super.key});

  @override
  State<CoursesPage> createState() => _CoursesPageState();

  static void navigateToActive(BuildContext context, Active active, String courseId, String classId, String cpi) {
    if (!active.status) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该活动已结束')),
      );
      return;
    }

    switch (active.activeType) {
      case ActiveType.signIn:
      case ActiveType.signOut:
      case ActiveType.scheduledSignIn:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => SignInPage(
              active: active,
              courseId: courseId,
              classId: classId,
              cpi: cpi
            ),
          ),
        );
        break;
      
      case ActiveType.topicDiscuss:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => TopicDiscussPage(active: active),
          ),
        );
        break;
      
      case ActiveType.quiz:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => QuizPage(
              active: active,
              courseId: courseId,
              classId: classId
            ),
          ),
        );
        break;
      
      case ActiveType.evaluation:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => EvaluatePage(
              active: active,
              courseId: courseId,
              classId: classId
            ),
          ),
        );
        break;
      
      case ActiveType.vote:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => VotePage(
              active: active,
              courseId: courseId,
              classId: classId
            ),
          ),
        );
        break;

      case ActiveType.questionnaire:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => QuestionnairePage(
              active: active,
              courseId: courseId,
              classId: classId
            ),
          ),
        );
        break;

      case ActiveType.pick:
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => PickPage(active: active),
          ),
        );
        break;

      default:
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('该活动类型暂不支持'),
          ),
        );
    }
  }
}

final GlobalKey coursesPageKey = GlobalKey();

class _CoursesPageState extends State<CoursesPage> with WidgetsBindingObserver {
  List<Course> _courses = [];
  User? _courseOwner;
  RainClassroomServerType? _courseServer;
  bool _scanning = false;
  int _loadId = 0;
  bool _isLoading = true;
  StreamSubscription? _accountChangeSubscription;
  StreamSubscription? _messageStoreSubscription;
  Timer? _refreshTimer;
  List<dynamic> _lastOnLessonCourses = [];
  bool _hasInitialOnLessonData = false;
  bool _isVisible = false;

  void refreshCourses() {
    _loadCourses();
  }

  void onVisibilityChanged(bool visible) {
    _isVisible = visible;
    if (visible) {
      _startPeriodicRefresh();
    } else {
      _refreshTimer?.cancel();
    }
  }

  /// 使用在线课堂数据更新课程列表
  void updateWithOnLessonCourses(List<Map<String, dynamic>>? onLessonCourses) {
    _loadCourses(onLessonCourses);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isVisible = true;
    _loadCourses();

    // 消息未读变化时重绘
    _messageStoreSubscription =
        ActivityMessageStore().changes.listen((_) {
          if (mounted) setState(() {});
        });

    // 监听账户变更事件
    _accountChangeSubscription =
        AccountChangeNotifier().accountChanges.listen((_) {
          ActivityMessageStore().clearAll();
          if (mounted) {
            _lastOnLessonCourses = [];
            _hasInitialOnLessonData = false;
            _loadCourses();
          }
          _startPeriodicRefresh();
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _refreshTimer?.cancel();
    if (state == AppLifecycleState.resumed) {
      _startPeriodicRefresh();
    }
  }

  void _startPeriodicRefresh() {
    if (!_isVisible || PlatformManager().isChaoxing) return;

    if (_refreshTimer != null && _refreshTimer!.isActive) return;

    _refreshTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      final owner = AccountManager.currentUser;
      final server = PlatformManager().currentServer;
      if (!mounted || owner == null || !PlatformManager().isRainClassroom) return;

      try {
        final onLessonCourses = await RCCourseApi.getOnLesson();
        if (onLessonCourses != null && mounted &&
            owner == AccountManager.currentUser && server == PlatformManager().currentServer) {
          if (!const DeepCollectionEquality().equals(_lastOnLessonCourses, onLessonCourses)) {
            final newCourseIds = _hasInitialOnLessonData ?
            _diffNewCourseIds(_lastOnLessonCourses, onLessonCourses) : <String>[];
            _lastOnLessonCourses = onLessonCourses;
            _hasInitialOnLessonData = true;
            await _loadCourses(onLessonCourses);
            if (newCourseIds.isNotEmpty && mounted &&
                owner == AccountManager.currentUser && server == PlatformManager().currentServer) {
              _notifyNewLessons(newCourseIds);
            }
          }
        }
      } catch (e) {
        logger.e('Periodic refresh error: $e');
      }
    });
  }

  List<String> _diffNewCourseIds(List<dynamic> previous, List<dynamic> current) {
    final previousIds = previous
        .map((e) => (e['courseId'] ?? '').toString())
        .toSet();
    return current
        .where((e) => !previousIds.contains((e['courseId'] ?? '').toString()))
        .map((e) => (e['courseId'] ?? '').toString())
        .toList();
  }

  void _notifyNewLessons(List<String> courseIds) {
    for (final courseId in courseIds) {
      final course = _courses.firstWhereOrNull((c) => c.courseId == courseId);
      final name = course?.name;
      NotificationService().show(
        title: '课堂开始',
        body: '$name 开始上课了',
        androidDetails: const AndroidNotificationDetails(
          'lesson_start_channel',
          '课堂开始',
          channelDescription: '雨课堂课堂开始上课通知',
          importance: Importance.high,
          priority: Priority.high,
          visibility: NotificationVisibility.public
        ),
      );
    }
  }

  Future<void> _loadCourses([List<dynamic>? onLessonCourses]) async {
    final loadId = ++_loadId;
    final server = PlatformManager().currentServer;
    final owner = AccountManager.currentUser;
    setState(() => _isLoading = true);

    List<Course>? courses;
    try {
      if (owner != null) {
        courses = PlatformManager().isChaoxing
            ? await CXCourseApi.getCoursesList()
            : await RCCourseApi.getCoursesList(onLessonCourses);
      }
    } catch (e) {
      logger.e('加载课程失败：$e');
    }

    // 切换账号后，旧请求可能比新账号的课程列表更晚返回。
    if (!mounted || loadId != _loadId || owner != AccountManager.currentUser ||
        server != PlatformManager().currentServer) {
      return;
    }
    setState(() {
      _courseOwner = owner;
      _courseServer = server;
      _courses = courses ?? [];
      _isLoading = false;
    });
  }

  Future<void> handleScanContent(String result) async {
    if (!AccountManager.hasActiveSession()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        showDialog(
          context: context,
          builder: (BuildContext context) {
            return AlertDialog(
              title: const Text('二维码内容'),
              content: SelectableText(result),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
              ],
            );
          },
        );
      });
      return;
    }
  
    if (result.startsWith('http')) {
      try {
        final uri = Uri.parse(result);
        final baseUrl = uri.origin + uri.path;
        final params = uri.queryParameters;
  
        // 判断是否为签到 URL
        if (baseUrl == 'https://mobilelearn.chaoxing.com/widget/sign/e') {
          if (!PlatformManager().isChaoxing) {
            await PlatformManager().setPlatform(PlatformType.chaoxing);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('自动切换平台为学习通')),
            );
          }
          if (!AccountManager.hasActiveSession()) {
            if (!mounted) return;
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  title: const Text('提示'),
                  content: const Text('没有可用账号'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('确定'),
                    ),
                  ],
                );
              },
            );
            return;
          }
  
          final activeId = params['id'];
          if (activeId != null) {
            final response = await ApiService.sendRequest(result, responseType: ResponseType.plain, allowRedirects: false);
            if (response == null) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('请求失败')),
              );
              return;
            }
            if (!mounted) return;
            final locationUrl = response.headers['location']?.first;

            final uri = Uri.parse(locationUrl!);
            final params = uri.queryParameters;

            final classId = params['classId'] ?? '';
            final decodedRcode = Uri.decodeComponent(params['rcode']!);
            RegExp encRegex = RegExp(r'enc=([^&\s]+)');
            Match? match = encRegex.firstMatch(decodedRcode);

            if (match != null) {
              final enc = match.group(1);

              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SignInPage(
                    active: Active(
                        type: 2,
                        id: activeId,
                        name: '二维码签到',
                        description: '',
                        startTime: 0,
                        url: locationUrl,
                        attendNum: 0,
                        status: true,
                        signType: SignType.qrCode
                    ),
                    courseId: '',
                    classId: classId,
                    cpi: '',
                    enc: enc
                  ),
                ),
              );
            } else {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('未找到 enc 参数')),
              );
            }
          }
        } else if (baseUrl.contains('.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code')){
          if (!PlatformManager().isRainClassroom) {
            await PlatformManager().setPlatform(PlatformType.rainClassroom);
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('自动切换平台为雨课堂')),
            );
          }
          await _scanRainClassroom(result);
        } else if (baseUrl.contains("weixin.qq.com/q/")){
          WidgetsBinding.instance.addPostFrameCallback((_) {
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  title: const Text('扫描到链接'),
                  content: SelectableText("$result\n\n这似乎是雨课堂的静态二维码，你无需扫描，从课堂列表进入课堂即可完成签到"),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                );
              },
            );
          });
        }
        else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            showDialog(
              context: context,
              builder: (BuildContext context) {
                return AlertDialog(
                  title: const Text('扫描到链接'),
                  content: SelectableText(result),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                );
              },
            );
          });
        }
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('URL 解析失败：$e')),
        );
      }
    } else {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('扫描结果：$result')),
      );
    }
  }

  Future<void> _scanRainClassroom(String qrCodeUrl) async {
    if (_scanning) return;
    final user = AccountManager.currentUser;
    if (user == null || !user.isRainClassroom || !user.status) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('没有可用的雨课堂账号')),
      );
      return;
    }
    final group = RainGroup(user);
    setState(() => _scanning = true);
    final results = await group.scan(qrCodeUrl);
    if (!mounted) return;
    setState(() => _scanning = false);
    if (!group.isCurrent || results.isEmpty) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(results.summary('签到')),
        content: Text(results.length == 1 ? '当前账号：${user.name}' : results.details),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  List<Course> _sortedCourses() {
    final unread = _courses
        .where((c) => ActivityMessageStore().countOf(c.courseId, c.classId) > 0)
        .toList();
    final rest = _courses
        .where((c) => ActivityMessageStore().countOf(c.courseId, c.classId) == 0)
        .toList();
    return [...unread, ...rest];
  }

  @override
  Widget build(BuildContext context) {
    final courses = _sortedCourses();
    final owner = _courseOwner;
    final server = _courseServer;
    final current = AccountManager.currentUser;
    final count = current == null || !PlatformManager().isRainClassroom
        ? 0 : RainGroup(current).linked.length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('课程'),
        backgroundColor: Theme.of(context).colorScheme.primary,
        foregroundColor: Colors.white,
        actions: [
          if (PlatformManager().isRainClassroom && current != null)
            IconButton(
              tooltip: '多账号联动',
              icon: Badge.count(
                count: count,
                isLabelVisible: count > 0,
                child: const Icon(Icons.group_outlined),
              ),
              onPressed: _scanning ? null : () async {
                final saved = await Navigator.push<bool>(
                  context,
                  MaterialPageRoute(builder: (_) => RainLinkPage(owner: current)),
                );
                if (mounted && saved == true) setState(() {});
              },
            ),
          if (PlatformManager().isChaoxing)
            IconButton(
              icon: const Icon(Icons.group),
              tooltip: '群聊',
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const GroupsPage(),
                  ),
                );
              },
            ),
          IconButton(
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scanning ? null : () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => ScanPage(
                    onScanResult: handleScanContent,
                  ),
                ),
              );
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadCourses,
        child: _isLoading || _scanning
            ? const Center(child: CircularProgressIndicator())
            : _courses.isEmpty
            ? Center(
                child: Text(
                  PlatformManager().isRainClassroom ? '暂无正在上课的课程' : '暂无内容',
                  style: const TextStyle(fontSize: 18, color: Colors.grey),
                ),
              )
            : ListView.builder(
                itemCount: courses.length,
                itemBuilder: (context, index) {
                  final course = courses[index];
                  final count = ActivityMessageStore().countOf(course.courseId, course.classId);

                  Widget avatar;
                  if (course.image.isNotEmpty) {
                    avatar = AvatarWidget(
                      imageUrl: course.image,
                      size: 50,
                      borderRadius: 6,
                      iconSize: 25,
                    );
                  } else {
                    avatar = Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.secondaryContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Center(
                        child: Icon(
                          Icons.school,
                          color: Theme.of(context).colorScheme.onSecondaryContainer,
                          size: 25,
                        ),
                      ),
                    );
                  }

                  final card = Card(
                    margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: InkWell(
                      onTap: () {
                        if (owner == null || owner != AccountManager.currentUser ||
                            server != PlatformManager().currentServer) {
                          _loadCourses();
                          return;
                        }
                        ActivityMessageStore().clear(course.courseId, course.classId);
                        Navigator.push(
                          context,
                          PlatformManager().isChaoxing ?
                          MaterialPageRoute(
                            builder: (context) => CourseContentPage(
                              courseId: course.courseId,
                              courseName: course.name,
                              classId: course.classId,
                              cpi: course.cpi!
                            ),
                          ) : MaterialPageRoute(
                            builder: (context) => PresentationPage(
                              account: owner,
                              lessonId: course.lessonId!,
                              title: course.name
                            ),
                          ),
                        );
                      },
                      child: Stack(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (count > 0)
                                      Badge(
                                        label: Text('$count'),
                                        child: avatar
                                      )
                                    else
                                      avatar,
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            course.name,
                                            style: const TextStyle(
                                              fontSize: 16,
                                              fontWeight: FontWeight.bold,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            course.teacher,
                                            style: const TextStyle(
                                              fontSize: 14,
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
          
                                const SizedBox(height: 5),
                                if (course.note != null)
                                  Text(
                                    course.note!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey,
                                    ),
                                  ),
                                if (course.schools != null)
                                  Text(
                                    course.schools!,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey,
                                    ),
                                  ),
                                if (course.beginDate != null && course.endDate != null)
                                  Text(
                                    '开课时间：${course.beginDate} 至 ${course.endDate}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Positioned(
                            right: 16,
                            top: 0,
                            bottom: 0,
                            child: Align(
                              alignment: Alignment.center,
                              child: Icon(
                                Icons.chevron_right,
                                color: Colors.grey[400],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                  return card;
                },
              ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _accountChangeSubscription?.cancel();
    _messageStoreSubscription?.cancel();
    _refreshTimer?.cancel();
    super.dispose();
  }
}
