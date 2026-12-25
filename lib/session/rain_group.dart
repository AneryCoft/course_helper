import '../api/course.dart';
import '../models/user.dart';
import '../platform.dart';
import '../setting/rain_link.dart';
import 'account.dart';

/// 原接口按 UID 缓存令牌。只有本次登录、服务器、课堂和令牌都一致时才可复用。
class _LessonApi extends RCCourseApi {
  _LessonApi(User super.user, this.group);
  final RainGroup group;

  static final _access =
      Expando<
        ({RainClassroomServerType server, String lesson, String token})
      >();

  bool hasAccess(String lesson) {
    final access = _access[user!];
    return access != null &&
        access.server == PlatformManager().currentServer &&
        access.lesson == lesson &&
        access.token == lessonToken &&
        bearerToken?.isNotEmpty == true;
  }

  // scan() 验证成功后也会调用此方法，从而记录扫码所进入的课堂。
  @override
  Future<int?> checkIn(String lessonId, {String? ticket}) async {
    // 扫码和二维码验证之间可能切换账号。发起最终签到前再核对一次。
    if (!group._canUse(user!)) return null;
    final server = PlatformManager().currentServer;
    final code = await super.checkIn(lessonId, ticket: ticket);
    if (code == 0 && lessonToken?.isNotEmpty == true) {
      _access[user!] = (server: server, lesson: lessonId, token: lessonToken!);
    }
    return code;
  }
}

class RainResult {
  final User user;
  final String? error;
  const RainResult(this.user, this.error);
  bool get ok => error == null;
}

extension RainResults on List<RainResult> {
  int get successes => where((r) => r.ok).length;
  String get details =>
      map((r) => '${r.user.name}：${r.error ?? "成功"}').join('\n');
  String summary(String operation) {
    if (length == 1) return first.error ?? '$operation成功';
    final label = successes == length
        ? '$operation成功'
        : successes == 0
        ? '$operation失败'
        : '部分$operation成功';
    return '$label（$successes/$length）';
  }
}

class RainGroup {
  final User owner;
  final RainLinkSettings settings;
  bool _closed = false;

  RainGroup(this.owner) : settings = RainLinkSettings.load(owner.uid);

  bool get isCurrent =>
      !_closed &&
      PlatformManager().isRainClassroom &&
      settings.server == PlatformManager().currentServer &&
      owner == AccountManager.currentUser &&
      owner.isRainClassroom &&
      owner.status;

  void close() => _closed = true;

  List<User> get linked {
    if (!isCurrent || !settings.enabled || settings.actions.isEmpty) return [];
    return AccountManager.allAccounts
        .where(
          (u) =>
              u.isRainClassroom &&
              u.status &&
              u.uid != owner.uid &&
              settings.selected.contains(u.uid),
        )
        .toList();
  }

  List<User> targets(RainAction action) => !isCurrent
      ? []
      : [owner, if (settings.actions.contains(action)) ...linked];

  bool notifyPick(String uid) =>
      targets(RainAction.pick).any((u) => u.uid == uid);

  String? tokenFor(String lesson) {
    final api = _LessonApi(owner, this);
    return isCurrent && api.hasAccess(lesson) ? api.lessonToken : null;
  }

  bool _canUse(User user) =>
      isCurrent &&
      user == AccountManager.getAccountById(user.uid) &&
      user.status;

  Future<RainResult> _run(
    User user,
    Future<String?> Function(_LessonApi api) task,
  ) async {
    if (!_canUse(user)) {
      return RainResult(user, '账号已切换或失效');
    }
    try {
      return RainResult(user, await task(_LessonApi(user, this)));
    } catch (_) {
      return RainResult(user, '请求失败，请重试');
    }
  }

  static String? _checkInError(int? status) => switch (status) {
    0 => null,
    50070 => '请先扫描动态二维码',
    51203 => '动态二维码过期',
    null => '签到失败，请重试',
    _ => '签到失败（错误码：$status）',
  };

  Future<List<RainResult>> scan(String url) => Future.wait(
    targets(RainAction.scan).map(
      (user) => _run(user, (api) async => _checkInError(await api.scan(url))),
    ),
  );

  Future<List<RainResult>> enter(String lesson) async {
    final users = targets(RainAction.enter);
    if (users.isEmpty) return [];
    Future<RainResult> join(User user) => _run(user, (api) async {
      if (api.hasAccess(lesson)) return null;
      final error = _checkInError(await api.checkIn(lesson));
      if (error != null) return error;
      return api.hasAccess(lesson) ? null : '未获取到课堂凭证';
    });

    // 主账号需要扫码、签到失败或页面已退出时，不能代其他账号进课堂。
    final first = await join(owner);
    if (!first.ok || !isCurrent) return [first];
    return [first, ...await Future.wait(users.skip(1).map(join))];
  }

  // 关闭同步进课堂时，位置签到和提交答案不会隐式带入其他账号。
  Future<List<RainResult>> _inLesson(
    RainAction action,
    String lesson,
    Future<String?> Function(_LessonApi api) task,
  ) => Future.wait(
    targets(action).map(
      (user) => _run(user, (api) async {
        if (!api.hasAccess(lesson)) return '未进入本课堂，已跳过';
        return task(api);
      }),
    ),
  );

  Future<List<RainResult>> location(String lesson) =>
      _inLesson(RainAction.location, lesson, (api) async {
        final result = await api.getCheckIn();
        if (result?['signed'] == true) return null;
        final session = result?['session'];
        if (result?['needLocationSignIn'] != true ||
            result?['canSign'] == false ||
            session == null) {
          return '无法签到';
        }
        if (!_canUse(api.user!) || !api.hasAccess(lesson)) {
          return '账号或课堂已变化';
        }
        final response = await api.submitLocationCheckIn(
          lesson,
          (session['centerLat'] as num).toDouble(),
          (session['centerLng'] as num).toDouble(),
          session['locationName'],
        );
        return response?['code'] == 0 ? null : '签到失败';
      });

  Future<List<RainResult>> answer(
    String lesson,
    String problemId,
    int type, {
    required bool retry,
    int? time,
    List<String>? options,
    String? content,
    required List<String> imageUrls,
  }) => _inLesson(RainAction.answer, lesson, (api) async {
    final response = await api.answer(
      problemId,
      type,
      retry: retry,
      time: time,
      options: options,
      content: content,
      imageUrls: imageUrls,
    );
    return response?['code'] == 0
        ? null
        : response?['msg']?.toString() ?? '提交失败';
  });
}
