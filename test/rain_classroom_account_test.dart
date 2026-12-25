import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:course_helper/api/api_service.dart';
import 'package:course_helper/models/user.dart';
import 'package:course_helper/pages/courses/list.dart';
import 'package:course_helper/pages/presentation/presentation.dart';
import 'package:course_helper/platform.dart';
import 'package:course_helper/session/account.dart';
import 'package:course_helper/session/rain_group.dart';
import 'package:course_helper/setting/rain_link.dart';
import 'package:course_helper/session/cookie.dart';
import 'package:course_helper/utils/storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late _Client client;

  setUp(() async {
    client = _Client();
    SharedPreferences.setMockInitialValues({
      'current_platform': 'rainClassroom',
    });
    await StorageManager.initialize();
    await ApiService.initialize();
    await PlatformManager().setServer(RainClassroomServerType.yuketang);
    await PlatformManager().initialize();
    await AccountManager.initialize();
    for (final uid in ['A', 'B']) {
      await CookieManager.tempCookieJar.saveFromResponse(
        CookieManager.domainUri,
        [Cookie('sessionid', 'session-$uid')],
      );
      await AccountManager.addAccount(
        User.fromJson({'uid': uid, 'name': uid, 'platform': 'rainClassroom'}),
      );
    }
    expect(AccountManager.allAccounts, hasLength(2));
  });

  Future<void> openCourses(WidgetTester tester) async {
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(const MaterialApp(home: CoursesPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }, createHttpClient: (_) => client);
  }

  RainGroup group() => RainGroup(AccountManager.currentUser!);

  Future<void> enable({bool answer = false}) async {
    final config = group().settings;
    config.enabled = true;
    config.selected.add('B');
    if (answer) config.actions.add(RainAction.answer);
    await config.save();
  }

  testWidgets('多账号联动默认关闭，选中 B 后保存，关闭后保留选择', (tester) async {
    await openCourses(tester);
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byTooltip('多账号联动'));
    expect(find.text('仅操作当前账号'), findsOneWidget);
    await tap(find.text('开启多账号联动'));
    expect(find.byType(CheckboxListTile), findsOneWidget);
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
      false,
    );
    await tap(find.text('B'));
    expect(find.text('联动账号 · 已选 1 个'), findsOneWidget);
    await tap(find.text('同步提交答案'));
    await tap(find.text('保存'));
    await StorageManager.prefs.reload();
    expect(group().targets(RainAction.answer).map((u) => u.uid), ['A', 'B']);
    await tap(find.byTooltip('多账号联动'));
    await tap(find.text('开启多账号联动'));
    await tap(find.text('保存'));
    expect(group().settings.selected, {'B'});
    for (final action in RainAction.values) {
      expect(group().targets(action).map((u) => u.uid), ['A']);
    }
  });

  testWidgets('窄屏下可以滚动查看全部开关，失效账号不能勾选', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    AccountManager.getAccountById('B')!.setStatus(false);
    await openCourses(tester);
    await tester.tap(find.byTooltip('多账号联动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开启多账号联动'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
      isNull,
    );
    await tester.scrollUntilVisible(find.text('同步点名通知'), 180);
    await tester.pumpAndSettle();
    await tester.tap(find.text('同步点名通知'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(group().settings.actions.contains(RainAction.pick), isFalse);
    expect(group().linked, isEmpty);
  });

  testWidgets('删除联动账号后清除徽标，重新添加不会自动勾选', (tester) async {
    await enable();
    await openCourses(tester);
    expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isTrue);
    final b = AccountManager.getAccountById('B')!;
    await AccountManager.removeAccounts(['B']);
    await tester.pumpAndSettle();
    expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isFalse);
    await AccountManager.addAccount(b);
    expect(group().settings.selected, isEmpty);
    expect(group().linked, isEmpty);
  });

  testWidgets('返回不保存，单账号时没有默认关联', (tester) async {
    await AccountManager.removeAccounts(['B']);
    await openCourses(tester);
    await tester.tap(find.byTooltip('多账号联动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开启多账号联动'));
    await tester.pumpAndSettle();
    expect(find.text('暂无其他雨课堂账号'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(group().settings.enabled, isFalse);
  });

  test('五项操作分别控制，未勾选、其他平台和失效账号一律跳过', () async {
    final g = group();
    expect(g.settings.enabled, isFalse);
    expect(
      g.settings.actions,
      {...RainAction.values}..remove(RainAction.answer),
    );
    g.settings.enabled = true;
    expect(g.linked, isEmpty);
    AccountManager.allAccounts.addAll([
      User.fromJson({'uid': 'C', 'platform': 'rainClassroom'}),
      User.fromJson({'uid': 'D', 'platform': 'chaoxing'}),
      User.fromJson({'uid': 'E', 'platform': 'rainClassroom', 'status': false}),
    ]);
    g.settings.selected.addAll(['A', 'B', 'D', 'E', '不存在']);
    for (final enabled in RainAction.values) {
      g.settings.actions
        ..clear()
        ..add(enabled);
      for (final action in RainAction.values) {
        expect(g.targets(action).map((u) => u.uid), [
          'A',
          if (action == enabled) 'B',
        ]);
      }
      expect(g.notifyPick('A'), isTrue);
      expect(g.notifyPick('B'), enabled == RainAction.pick);
      expect(g.notifyPick('C'), isFalse);
    }
    AccountManager.getAccountById('B')!.setStatus(false);
    expect(g.linked, isEmpty);
  });

  test('切换主账号、服务器和重新登录均不会继承其他账号的联动', () async {
    await enable();
    final original = group();
    await AccountManager.setCurrentSession('B');
    expect(original.targets(RainAction.enter), isEmpty);
    expect(group().settings.enabled, isFalse);
    await AccountManager.setCurrentSession('A');
    await PlatformManager().setServer(RainClassroomServerType.pro);
    expect(original.targets(RainAction.enter), isEmpty);
    expect(group().settings.enabled, isFalse);
    await enable();
    await AccountManager.removeAccounts(['B']);
    expect(group().settings.selected, isEmpty);
    await PlatformManager().setServer(RainClassroomServerType.yuketang);
    expect(group().settings.selected, isEmpty);
    await AccountManager.removeAccounts(['A']);
    expect(RainLinkSettings.load('A').enabled, isFalse);
  });

  test('配置损坏时退回单账号', () async {
    await enable();
    final key = StorageManager.prefs.getKeys().singleWhere(
      (k) => k.startsWith('rain_links'),
    );
    for (final broken in [
      '{',
      '{}',
      '{"enabled":true,"selected":1,"actions":[]}',
    ]) {
      await StorageManager.prefs.setString(key, broken);
      expect(group().settings.enabled, isFalse);
      expect(group().targets(RainAction.answer), hasLength(1));
    }
  });

  for (final uid in ['A', 'B']) {
    testWidgets('从课程列表进入时只为 $uid 签到，要求扫码时停止连接', (tester) async {
      await AccountManager.setCurrentSession(uid);
      await openCourses(tester);
      await tester.tap(find.text('课程-$uid'));
      await tester.pumpAndSettle();
      expect(
        client.calls
            .where((c) => c.path.endsWith('/checkin'))
            .map((c) => c.uid),
        [uid],
      );
      expect(find.text('请先扫描动态二维码'), findsOneWidget);
      expect(
        tester
            .widget<PresentationPage>(find.byType(PresentationPage))
            .account
            .uid,
        uid,
      );
    });
  }

  void withNetwork(String name, Future<void> Function() run) {
    test(
      name,
      () => HttpOverrides.runZoned(run, createHttpClient: (_) => client),
    );
  }

  withNetwork('主账号签到失败后不带入其他账号', () async {
    await enable();
    final results = await group().enter('lesson-A');
    expect(results.single.error, '请先扫描动态二维码');
    expect(client.users('/checkin'), ['A']);
  });

  withNetwork('同步入课、位置和答案分别按账号携带课堂凭证，部分失败单独显示', () async {
    await enable();
    client.joined.addAll(['A', 'B']);
    final g = group();
    const lesson = 'lesson-A';
    final joined = await g.enter(lesson);
    expect(joined.successes, 2);
    expect(g.tokenFor(lesson), 'ws-A');
    expect(client.users('/checkin'), ['A', 'B']);
    expect((await g.location(lesson)).successes, 2);
    expect(client.users('/eligibility'), ['A', 'B']);
    expect(client.users('/submit'), ['A', 'B']);
    final first = await g.answer(
      lesson,
      'p1',
      1,
      retry: false,
      options: ['A'],
      imageUrls: [],
    );
    expect(first.successes, 1);
    expect(client.users('/answer'), ['A']);
    expect(client.bodies.last['result'], ['A']);
    g.settings.actions.add(RainAction.answer);
    client.denied.add('B');
    final retry = await g.answer(
      lesson,
      'p2',
      5,
      retry: true,
      time: 200,
      content: '文本',
      imageUrls: ['test.png'],
    );
    expect(retry.summary('提交'), '部分提交成功（1/2）');
    expect(retry.details, 'A：成功\nB：已截止');
    expect(client.users('/retry'), ['A', 'B']);
    expect(client.bodies.last['problems'][0]['result']['content'], '文本');
    expect(
      client.bodies.last['problems'][0]['result']['pics'][0]['pic'],
      'test.png',
    );
    for (var i = 2; i < client.calls.length; i++) {
      expect(client.auth[i], 'Bearer bearer-${client.calls[i].uid}');
    }
    expect((await g.location(lesson)).successes, 1);
    expect(client.users('/submit'), ['A', 'B', 'A']);
  });

  withNetwork('进课堂部分失败时，答题与位置签到跳过未入课账号', () async {
    await enable(answer: true);
    client.joined.add('A');
    final g = group();
    final entered = await g.enter('lesson-A');
    expect(entered.successes, 1);
    expect(entered.last.error, '请先扫描动态二维码');
    final sent = await g.answer(
      'lesson-A',
      'p',
      1,
      retry: false,
      options: ['B'],
      imageUrls: [],
    );
    expect(sent.last.error, contains('已跳过'));
    await g.location('lesson-A');
    expect(client.users('/answer'), ['A']);
    expect(client.users('/eligibility'), ['A']);
    expect(client.users('/checkin'), ['A', 'B']);
  });

  withNetwork('关闭同步进课堂时不补签，切换课堂后不复用其他课堂凭证', () async {
    await enable(answer: true);
    client.joined.addAll(['A', 'B']);
    final g = group();
    await g.enter('L1');
    g.settings.actions.remove(RainAction.enter);
    await g.enter('L2');
    expect(g.tokenFor('L1'), isNull);
    expect(g.tokenFor('L2'), 'ws-A');
    expect(client.users('/checkin'), ['A', 'B', 'A']);
    await g.location('L2');
    await g.answer('L2', 'p', 1, retry: false, options: ['C'], imageUrls: []);
    expect(client.users('/eligibility'), ['A']);
    expect(client.users('/answer'), ['A']);
    expect(client.users('/checkin'), ['A', 'B', 'A']);
  });

  withNetwork('同步扫码后进入同一节课不重复签到，单独关闭扫码后只处理主账号', () async {
    await enable();
    client.joined.addAll(['A', 'B']);
    client.verified.add('A');
    final results = await group().scan('test');
    expect(results.successes, 2);
    expect(client.users('/scan'), ['A', 'B']);
    expect(client.users('/verify'), ['A', 'B']);
    expect(client.bodies.last['ticket'], 'test');
    final g = group();
    await g.enter('lesson-A');
    expect(client.users('/checkin'), ['A', 'B']);
    g.settings.actions.remove(RainAction.scan);
    await g.scan('test');
    expect(client.users('/scan'), ['A', 'B', 'A']);
  });

  withNetwork('扫码请求途中切换账号，停止后续入课签到', () async {
    client.verified.add('A');
    client.joined.addAll(['A', 'B']);
    client.delayA = Completer<void>();
    final pending = group().scan('test');
    await AccountManager.setCurrentSession('B');
    client.delayA!.complete();
    await pending;
    expect(client.users('/scan'), ['A']);
    expect(client.users('/checkin'), isEmpty);
  });

  withNetwork('主账号签到过程中退出，不再给其他账号发起请求', () async {
    await enable();
    client.joined.addAll(['A', 'B']);
    client.delayA = Completer<void>();
    final g = group();
    final pending = g.enter('lesson-A');
    g.close();
    client.delayA!.complete();
    await pending;
    expect(client.users('/checkin'), ['A']);
    expect(g.notifyPick('B'), isFalse);
  });

  testWidgets('联动扫码的部分失败结果逐个列出，其他账号不受影响', (tester) async {
    await enable();
    client.joined.add('B');
    await openCourses(tester);
    final dynamic page = tester.state(find.byType(CoursesPage));
    page.handleScanContent(
      'https://www.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?code=test',
    );
    await tester.pumpAndSettle();
    expect(find.text('部分签到成功（1/2）'), findsOneWidget);
    expect(find.text('A：动态二维码过期\nB：成功'), findsOneWidget);
    expect(client.users('/checkin'), ['B']);
  });

  testWidgets('课堂连接使用主账号，页面显示联动账号，签到和手动提交按开关分发', (tester) async {
    await enable(answer: true);
    client.joined.addAll(['A', 'B']);
    final ws = _Socket();
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PresentationPage(
            account: AccountManager.currentUser!,
            title: '测试课',
            lessonId: 'lesson-A',
            connect: (_) async => ws,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }, createHttpClient: (_) => client);
    expect(ws.sent.single, {
      'op': 'hello',
      'role': 'student',
      'userid': 'A',
      'auth': 'ws-A',
      'lessonid': 'lesson-A',
    });
    ws.receive({
      'op': 'hello',
      'presentation': 'P',
      'slideindex': 1,
      'timeline': [
        {'type': 'problem', 'prob': 'p1', 'dt': 1000, 'si': 0, 'pres': 'P'},
      ],
    });
    await tester.pumpAndSettle();
    expect(client.users('/fetch'), ['A']);
    expect(find.text('联动 1'), findsOneWidget);
    await tester.tap(find.text('联动 1'));
    await tester.pumpAndSettle();
    expect(find.textContaining('联动账号：B'), findsOneWidget);
    expect(find.textContaining('同步提交答案：开'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    ws.receive({
      'op': 'notification',
      'notifications': [
        {'content': '位置签到', 'code': 'location_checkin_need_sign'},
      ],
    });
    await tester.pumpAndSettle();
    expect(client.users('/submit'), ['A', 'B']);
    expect(find.textContaining('签到成功（2/2）'), findsOneWidget);
    final radio = find.byType(Radio<String>).first;
    await tester.ensureVisible(radio);
    await tester.tap(radio);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
          .groupValue,
      'A',
    );
    final button = find.text('提交（2 个账号）');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(client.users('/answer'), ['A', 'B']);
    expect(find.text('提交成功（2/2）'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(ws.sent.last, {'op': 'leavelesson', 'lessonid': 'lesson-A'});
  });

  testWidgets('动态二维码只由当前账号扫描', (tester) async {
    await openCourses(tester);
    final dynamic page = tester.state(find.byType(CoursesPage));
    page.handleScanContent(
      'https://www.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?code=test',
    );
    await tester.pumpAndSettle();
    expect(
      client.calls.where((c) => c.path.endsWith('/scan')).map((c) => c.uid),
      ['A'],
    );
    expect(find.text('动态二维码过期'), findsOneWidget);
  });

  testWidgets('B 扫码后验证和签到均使用 B 的会话', (tester) async {
    await AccountManager.setCurrentSession('B');
    await openCourses(tester);
    client.calls.clear();
    final dynamic page = tester.state(find.byType(CoursesPage));
    page.handleScanContent(
      'https://www.yuketang.cn/api/v3/lesson/check-in/dynamic-qr-code?code=test',
    );
    await tester.pumpAndSettle();
    expect(client.calls, [
      (path: '/api/v3/app/scan', uid: 'B'),
      (path: '/api/v3/app/qr-code/verify', uid: 'B'),
      (path: '/api/v3/lesson/checkin', uid: 'B'),
    ]);
    expect(find.text('当前账号：B'), findsOneWidget);
  });

  testWidgets('切换到 B 后丢弃迟到的 A 课程列表', (tester) async {
    client.delayA = Completer<void>();
    await openCourses(tester);
    expect(client.calls.any((c) => c.uid == 'A'), isTrue);
    await AccountManager.setCurrentSession('B');
    await tester.pumpAndSettle();
    expect(find.text('课程-B'), findsOneWidget);
    client.delayA!.complete();
    await tester.pumpAndSettle();
    expect(find.text('课程-A'), findsNothing);
    expect(find.text('课程-B'), findsOneWidget);
  });

  testWidgets('打开过期的课堂页面不会替任一账号签到', (tester) async {
    final account = AccountManager.currentUser!;
    await AccountManager.setCurrentSession('B');
    await HttpOverrides.runZoned(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: PresentationPage(
            account: account,
            lessonId: 'lesson-A',
            title: '课程-A',
          ),
        ),
      );
      await tester.pumpAndSettle();
    }, createHttpClient: (_) => client);
    expect(client.calls, isEmpty);
    expect(find.textContaining('账号已切换'), findsOneWidget);
  });
}

// 在 HTTP 层记录 CookieInterceptor 设置的身份，不访问真实课堂。
class _Client extends Fake implements HttpClient {
  final calls = <({String path, String uid})>[];
  final joined = <String>{};
  final verified = <String>{};
  final denied = <String>{};
  final bodies = <Map<String, dynamic>>[];
  final auth = <String?>[];
  List<String> users(String path) =>
      calls.where((c) => c.path.endsWith(path)).map((c) => c.uid).toList();
  Completer<void>? delayA;

  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = Duration.zero;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    return _Request((headers, data) async {
      final uid = headers.values['x-uid']!;
      calls.add((path: url.path, uid: uid));
      bodies.add(data.isEmpty ? {} : jsonDecode(utf8.decode(data)));
      auth.add(headers.values['authorization']);
      if (headers.values['sessionid'] != 'session-$uid') {
        throw StateError('cookie mismatch');
      }
      if (uid == 'A') await delayA?.future;
      final body = switch (url.path) {
        '/api/v3/lesson/presentation/fetch' => {
          'data': {
            'title': '测试课',
            'slides': [
              {
                'index': 1,
                'problem': {
                  'problemId': 'p1',
                  'problemType': 1,
                  'body': '选择一项',
                  'options': [
                    {'key': 'A', 'value': '第一个'},
                    {'key': 'B', 'value': '第二个'},
                  ],
                },
              },
            ],
          },
        },
        '/v/course_meta/learning_list/' => {
          'data': [
            {'course_id': uid, 'course_name': '课程-$uid'},
          ],
        },
        '/api/v3/classroom/on-lesson' => {
          'code': 0,
          'data': {
            'onLessonClassrooms': [
              {'courseId': uid, 'lessonId': 'lesson-$uid'},
            ],
          },
        },
        '/api/v3/lesson/checkin' when joined.contains(uid) => {
          'code': 0,
          'data': {'lessonToken': 'ws-$uid'},
        },
        '/api/v3/lesson/checkin' => {'code': 50070},
        '/api/v3/lesson/location-checkin/eligibility' => {
          'data': {
            'signed': false,
            'needLocationSignIn': true,
            'canSign': !denied.contains(uid),
            'session': {'centerLat': 0, 'centerLng': 0, 'locationName': 'test'},
          },
        },
        '/api/v3/lesson/location-checkin/submit' => {'code': 0},
        '/api/v3/lesson/problem/answer' || '/api/v3/lesson/problem/retry' =>
          denied.contains(uid) ? {'code': 1, 'msg': '已截止'} : {'code': 0},
        '/api/v3/app/scan' when uid == 'A' && !verified.contains(uid) => {
          'code': 51203,
        },
        '/api/v3/app/scan' => {
          'code': 0,
          'data': {'value': 'lesson-A'},
        },
        '/api/v3/app/qr-code/verify' => {
          'code': 0,
          'data': {'ticket': 'test'},
        },

        _ => throw StateError('unexpected request: $url'),
      };
      return _Response(body)..headers.values['set-auth'] = 'bearer-$uid';
    });
  }
}

class _Headers extends Fake implements HttpHeaders {
  final values = <String, String>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    action('content-type', ['application/json']);
    values.forEach((name, value) => action(name, [value]));
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.respond);
  final Future<HttpClientResponse> Function(_Headers, List<int>) respond;
  final data = <int>[];
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = false;
  @override
  int maxRedirects = 0;
  @override
  bool persistentConnection = false;
  @override
  Future<void> addStream(Stream<List<int>> stream) =>
      stream.forEach(data.addAll);
  @override
  Future<HttpClientResponse> close() => respond(headers, data);
}

class _Response extends Fake implements HttpClientResponse {
  _Response(this.body);
  final Object body;
  @override
  final _Headers headers = _Headers();
  @override
  int get statusCode => 200;
  @override
  String get reasonPhrase => 'OK';
  @override
  bool get isRedirect => false;
  @override
  List<RedirectInfo> get redirects => [];
  @override
  Stream<R> cast<R>() => Stream.value(utf8.encode(jsonEncode(body))).cast<R>();
}

class _Socket extends Fake implements WebSocket {
  final sent = <Map<String, dynamic>>[];
  final messages = StreamController<dynamic>();

  void receive(Map<String, dynamic> message) =>
      messages.add(jsonEncode(message));

  @override
  void add(dynamic data) => sent.add(jsonDecode(data));

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => messages.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> close([int? code, String? reason]) => messages.close();
}
