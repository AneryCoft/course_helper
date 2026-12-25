import 'dart:convert';

import '../platform.dart';
import '../utils/storage.dart';

enum RainAction {
  enter('同步进入课堂'),
  scan('同步扫码签到'),
  location('同步位置签到'),
  answer('同步提交答案'),
  pick('同步点名通知');

  final String label;
  const RainAction(this.label);
}

/// 每个服务器和主账号分别保存，切换账号时不反向联动。
class RainLinkSettings {
  final String ownerId;
  final RainClassroomServerType server;
  bool enabled = false;
  final Set<String> selected = {};
  final Set<RainAction> actions = {...RainAction.values}
    ..remove(RainAction.answer);

  static const _prefix = 'rain_links_v1.';
  String get _key => '$_prefix${server.name}.$ownerId';

  RainLinkSettings._(this.ownerId, this.server);

  factory RainLinkSettings.load(
    String ownerId, [
    RainClassroomServerType? server,
  ]) {
    final settings = RainLinkSettings._(
      ownerId,
      server ?? PlatformManager().currentServer,
    );
    final raw = StorageManager.prefs.get(settings._key);
    if (raw is! String) return settings;
    try {
      final data = jsonDecode(raw);
      if (data is! Map ||
          data['selected'] is! List ||
          data['actions'] is! List) {
        return settings;
      }
      settings.selected.addAll(
        (data['selected'] as List).whereType<String>().where(
          (id) => id.isNotEmpty && id != ownerId,
        ),
      );
      settings.actions
        ..clear()
        ..addAll(
          RainAction.values.where((a) => data['actions'].contains(a.name)),
        );
      settings.enabled = data['enabled'] == true;
    } on FormatException {
      // 损坏的配置保持关闭。
    }
    return settings;
  }

  Future<bool> save() => StorageManager.prefs.setString(
    _key,
    jsonEncode({
      'enabled': enabled,
      'selected': selected.toList(),
      'actions': actions.map((a) => a.name).toList(),
    }),
  );

  static Future<void> forgetUsers(List<String> ids) async {
    final prefs = StorageManager.prefs;
    for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
      final suffix = key.substring(_prefix.length);
      final split = suffix.indexOf('.');
      if (split < 0) continue;
      final owner = suffix.substring(split + 1);
      if (ids.contains(owner)) {
        await prefs.remove(key);
        continue;
      }
      final server = RainClassroomServerType.values
          .where((s) => s.name == suffix.substring(0, split))
          .firstOrNull;
      if (server == null) continue;
      final settings = RainLinkSettings.load(owner, server);
      if (settings.selected.any(ids.contains)) {
        settings.selected.removeAll(ids);
        await settings.save();
      }
    }
  }
}
