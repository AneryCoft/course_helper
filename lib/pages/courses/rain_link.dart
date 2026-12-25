import 'package:flutter/material.dart';

import '../../models/user.dart';
import '../../session/account.dart';
import '../../session/rain_group.dart';
import '../../setting/rain_link.dart';

class RainLinkPage extends StatefulWidget {
  final User owner;
  const RainLinkPage({super.key, required this.owner});

  @override
  State<RainLinkPage> createState() => _RainLinkPageState();
}

class _RainLinkPageState extends State<RainLinkPage> {
  late final _group = RainGroup(widget.owner);
  RainLinkSettings get _settings => _group.settings;
  bool _saving = false;

  Future<void> _save() async {
    if (_saving) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!_group.isCurrent) {
      messenger.showSnackBar(const SnackBar(content: Text('账号已变更，请返回重试')));
      return;
    }
    setState(() => _saving = true);
    bool saved;
    try {
      saved = await _settings.save();
    } catch (_) {
      saved = false;
    }
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, true);
    } else {
      setState(() => _saving = false);
      messenger.showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final others = AccountManager.allAccounts.where(
      (u) => u.isRainClassroom && u.uid != widget.owner.uid,
    );
    final selectedCount = others
        .where((user) => user.status && _settings.selected.contains(user.uid))
        .length;
    final color = Theme.of(context).colorScheme;
    Widget heading(String label) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        label,
        style: Theme.of(
          context,
        ).textTheme.titleSmall?.copyWith(color: color.primary),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('多账号联动'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: const Text('保存'),
          ),
        ],
      ),
      body: SafeArea(
        child: AbsorbPointer(
          absorbing: _saving,
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              SwitchListTile(
                title: const Text('开启多账号联动'),
                subtitle: Text('当前账号：${widget.owner.name}\n仅对当前账号和服务器生效'),
                value: _settings.enabled,
                onChanged: (value) => setState(() => _settings.enabled = value),
              ),
              if (!_settings.enabled)
                const ListTile(
                  leading: Icon(Icons.person_outline),
                  title: Text('仅操作当前账号'),
                  subtitle: Text('关闭后保留已选账号和联动选项。'),
                )
              else ...[
                const Divider(),
                heading('联动账号 · 已选 $selectedCount 个'),
                if (others.isEmpty)
                  const ListTile(
                    title: Text('暂无其他雨课堂账号'),
                    subtitle: Text('请先在「账号」页添加账号。'),
                  ),
                for (final user in others)
                  CheckboxListTile(
                    key: ValueKey('link-${user.uid}'),
                    title: Text(user.name),
                    subtitle: Text(
                      'UID ${user.uid}${user.status ? "" : " · 已失效，请重新登录"}',
                    ),
                    value: _settings.selected.contains(user.uid),
                    onChanged:
                        !user.status && !_settings.selected.contains(user.uid)
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _settings.selected.add(user.uid);
                            } else {
                              _settings.selected.remove(user.uid);
                            }
                          }),
                  ),
                if (_group.linked.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Text('当前仅操作主账号。请选择有效账号和联动操作。'),
                  ),
                const Divider(),
                heading('联动操作'),
                for (final action in RainAction.values)
                  SwitchListTile(
                    title: Text(action.label),
                    subtitle: switch (action) {
                      RainAction.enter => const Text('主账号成功进入后，再为勾选的账号签到。'),
                      RainAction.scan => const Text('扫描动态二维码时，各账号分别验证并签到。'),
                      RainAction.location => const Text('仅处理已进入本课堂的账号。'),
                      RainAction.answer => const Text(
                        '点击提交时，向已入课堂的账号提交相同答案和图片。',
                      ),
                      RainAction.pick => const Text('收到课堂点名消息时，提醒被点到的联动账号。'),
                    },
                    value: _settings.actions.contains(action),
                    onChanged: (value) => setState(() {
                      if (value) {
                        _settings.actions.add(action);
                      } else {
                        _settings.actions.remove(action);
                      }
                    }),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
