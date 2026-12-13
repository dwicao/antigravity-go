import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../remote/ssh_agy_runner.dart';
import '../../remote/ssh_host.dart';
import '../../state/hosts_state.dart';

class SshHostsPage extends ConsumerWidget {
  const SshHostsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hosts = ref.watch(hostsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('SSH 远程工作站'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('添加 SSH 主机'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Icons.smartphone),
              title: const Text('设备本机 (Android)'),
              subtitle: const Text('本地 Antigravity CLI 运行时'),
              trailing: hosts.isLocalActive
                  ? const Icon(Icons.check_circle, color: Colors.green)
                  : null,
              onTap: () => ref.read(hostsProvider.notifier).selectHost('local'),
            ),
          ),
          const SizedBox(height: 12),
          if (hosts.sshHosts.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                '添加你的 Linux、macOS 或 Windows SSH 工作站，从手机远程运行 `agy`。',
                textAlign: TextAlign.center,
              ),
            ),
          for (final h in hosts.sshHosts)
            Card(
              child: ListTile(
                leading: const Icon(Icons.computer),
                title: Text(h.name),
                subtitle: Text(
                  h.hostKeyFingerprint != null && h.hostKeyFingerprint!.isNotEmpty
                      ? '${h.username}@${h.hostname}:${h.port} · ${h.defaultWorkspace}\n已固定主机密钥：${h.hostKeyFingerprint}'
                      : '${h.username}@${h.hostname}:${h.port} · ${h.defaultWorkspace}',
                ),
                isThreeLine: h.hostKeyFingerprint != null &&
                    h.hostKeyFingerprint!.isNotEmpty,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hosts.activeHostId == h.id)
                      const Icon(Icons.check_circle, color: Colors.green),
                    PopupMenuButton<String>(
                      onSelected: (action) async {
                        if (action == 'test') {
                          await _testHost(context, ref, h);
                        } else if (action == 'edit') {
                          await _openEditor(context, ref, existing: h);
                        } else if (action == 'reset_key') {
                          await ref
                              .read(hostsProvider.notifier)
                              .clearHostFingerprint(h.id);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  '已清除固定的主机密钥——下次连接将信任新密钥。',
                                ),
                              ),
                            );
                          }
                        } else if (action == 'delete') {
                          await ref
                              .read(hostsProvider.notifier)
                              .removeHost(h.id);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'test', child: Text('测试 SSH')),
                        const PopupMenuItem(value: 'edit', child: Text('编辑')),
                        if (h.hostKeyFingerprint != null &&
                            h.hostKeyFingerprint!.isNotEmpty)
                          const PopupMenuItem(
                            value: 'reset_key',
                            child: Text('清除已固定主机密钥'),
                          ),
                        const PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
                  ],
                ),
                onTap: () => ref.read(hostsProvider.notifier).selectHost(h.id),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _testHost(
    BuildContext context,
    WidgetRef ref,
    SshHostConfig host,
  ) async {
    final (pwd, key) =
        await ref.read(hostsProvider.notifier).readCredentials(host.id);
    try {
      final result = await SshAgyRunner.instance.testConnection(
        host,
        password: pwd,
        privateKeyPem: key,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已连接：$result')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('SSH 错误：$e')),
        );
      }
    }
  }

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref, {
    SshHostConfig? existing,
  }) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final hostCtrl = TextEditingController(text: existing?.hostname ?? '');
    final portCtrl =
        TextEditingController(text: '${existing?.port ?? 22}');
    final userCtrl = TextEditingController(text: existing?.username ?? '');
    final dirCtrl =
        TextEditingController(text: existing?.defaultWorkspace ?? '~');
    final agyCtrl = TextEditingController(text: existing?.agyBinary ?? 'agy');
    final museCtrl =
        TextEditingController(text: existing?.museBinary ?? 'muse');
    final pwdCtrl = TextEditingController();
    final keyCtrl = TextEditingController();
    var clearFingerprint = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(existing == null ? 'Add SSH Host' : 'Edit SSH Host'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: '显示名称'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: hostCtrl,
                  decoration: const InputDecoration(labelText: '主机名 / IP'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: '用户名'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 84,
                      child: TextField(
                        controller: portCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '端口'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: dirCtrl,
                  decoration:
                      const InputDecoration(labelText: '工作区路径'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: agyCtrl,
                  decoration:
                      const InputDecoration(labelText: 'agy 可执行文件路径'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: museCtrl,
                  decoration: const InputDecoration(
                    labelText: 'muse 可执行文件路径（Muse 后端）',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: pwdCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: '密码（保存在 Android Keystore）',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: keyCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: '私钥 PEM（可选）',
                  ),
                ),
                if (existing?.hostKeyFingerprint != null &&
                    existing!.hostKeyFingerprint!.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          clearFingerprint
                              ? '保存后将清除已固定的主机密钥'
                              : '已固定密钥：${existing.hostKeyFingerprint}',
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ),
                      if (!clearFingerprint)
                        TextButton(
                          onPressed: () =>
                              setDialogState(() => clearFingerprint = true),
                          child: const Text('重置密钥'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );

    if (saved == true && hostCtrl.text.trim().isNotEmpty) {
      await ref.read(hostsProvider.notifier).addOrUpdateHost(
            SshHostConfig(
              id: existing?.id ?? '',
              name: nameCtrl.text.trim().isEmpty
                  ? hostCtrl.text.trim()
                  : nameCtrl.text.trim(),
              hostname: hostCtrl.text.trim(),
              port: int.tryParse(portCtrl.text.trim()) ?? 22,
              username: userCtrl.text.trim(),
              defaultWorkspace: dirCtrl.text.trim().isEmpty
                  ? '~'
                  : dirCtrl.text.trim(),
              agyBinary: agyCtrl.text.trim().isEmpty
                  ? 'agy'
                  : agyCtrl.text.trim(),
              museBinary: museCtrl.text.trim().isEmpty
                  ? 'muse'
                  : museCtrl.text.trim(),
              usePrivateKey: keyCtrl.text.trim().isNotEmpty ||
                  (existing?.usePrivateKey ?? false),
              hostKeyFingerprint:
                  clearFingerprint ? null : existing?.hostKeyFingerprint,
            ),
            password: pwdCtrl.text,
            privateKeyPem: keyCtrl.text,
          );
    }

    nameCtrl.dispose();
    hostCtrl.dispose();
    portCtrl.dispose();
    userCtrl.dispose();
    dirCtrl.dispose();
    agyCtrl.dispose();
    museCtrl.dispose();
    pwdCtrl.dispose();
    keyCtrl.dispose();
  }
}
