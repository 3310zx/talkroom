import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/active_tasks_provider.dart';
import '../../application/providers/api_configs_provider.dart';
import '../../application/providers/conversations_provider.dart';
import '../../application/providers/database_provider.dart';
import '../../application/providers/memories_provider.dart';
import '../../application/providers/prompt_templates_provider.dart';
import '../../application/providers/settings_provider.dart';
import '../../core/constants.dart';
import '../../data/database/app_database.dart';
import '../../services/backup/backup_file.dart';
import '../../services/backup/backup_models.dart';
import '../../services/backup/backup_service.dart';

/// 设置页「数据备份」分区（v1.2.14）。
///
/// - 导出备份：生成 .talkroom-backup.json（不含 API Key 真身与同步凭据）；
/// - 导入备份：自动识别本应用备份 JSON 或 Chatbox 备份 zip，
///   解析后展示摘要确认，事务性写入并汇报结果。
class BackupSection extends ConsumerWidget {
  const BackupSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      children: [
        const Divider(),
        _sectionHeader(context, '数据备份'),
        ListTile(
          leading: const Icon(Icons.file_upload_outlined),
          title: const Text('导出备份'),
          subtitle: const Text(
            '将会话、消息、模型配置、Prompt 模板、全局设置与主动任务导出为备份文件（不含 API Key 与同步凭据）',
          ),
          onTap: () => _exportBackup(context, ref),
        ),
        ListTile(
          leading: const Icon(Icons.file_download_outlined),
          title: const Text('导入备份'),
          subtitle: const Text(
            '支持导入本应用备份（.talkroom-backup.json）或 Chatbox 备份（.zip）',
          ),
          onTap: () => _importBackup(context, ref),
        ),
      ],
    );
  }

  Widget _sectionHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------

  Future<void> _exportBackup(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final db = ref.read(appDatabaseProvider);
      final jsonMap = await BackupService.buildBackupJson(
        settingsRepository: db.settingsRepository,
        apiConfigRepository: db.apiConfigRepository,
        conversationRepository: db.conversationRepository,
        messageRepository: db.messageRepository,
        promptTemplateRepository: db.promptTemplateRepository,
        activeTaskRepository: db.activeTaskRepository,
      );
      final jsonText = const JsonEncoder.withIndent('  ').convert(jsonMap);
      final suggested =
          'llm_chat_backup_${DateTime.now().millisecondsSinceEpoch}$kBackupFileSuffix';
      final path = await BackupFileIO.exportBackup(jsonText, suggestedName: suggested);
      if (path == null) return; // 用户取消保存
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('备份已导出：$path')));
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('导出备份失败：$e')));
    }
  }

  // ---------------------------------------------------------------
  // 导入
  // ---------------------------------------------------------------

  Future<void> _importBackup(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    Uint8List bytes;
    try {
      final picked = await BackupFileIO.pickBackupFile();
      if (picked == null) return; // 用户取消
      bytes = picked;
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('选择备份文件失败：$e')));
      return;
    }

    try {
      // 单次解压/解析，并放到后台 Isolate（Web 端回退主线程），避免大备份卡住 UI
      final result = await compute(
        _parseBackupInBackground,
        bytes,
      );
      final db = ref.read(appDatabaseProvider);
      switch (result.type) {
        case BackupFileType.talkroom:
          final backup = result.talkroomData!;
          if (!context.mounted) return;
          final confirmed = await _confirmTalkroom(context, ref, backup);
          if (confirmed != true || !context.mounted) return;
          await _runImport(context, ref, db, backup, isChatbox: false);
        case BackupFileType.chatboxZip:
          final chatbox = result.chatboxData!;
          if (chatbox.sessions.isEmpty) {
            messenger
              ..hideCurrentSnackBar()
              ..showSnackBar(const SnackBar(content: Text('备份中未找到会话数据')));
            return;
          }
          final localConfigs = ref.read(apiConfigsProvider);
          final localGlobalPrompt =
              (ref.read(settingsProvider)[AppConstants.settingGlobalPrompt] ??
                      '')
                  .trim();
          final attachmentsSkipped = _countChatboxFiles(chatbox);
          if (!context.mounted) return;
          final options = await _confirmChatbox(
            context,
            chatbox,
            attachmentsSkipped,
            defaultImportSoul: localGlobalPrompt.isEmpty,
          );
          if (options == null || !context.mounted) return;
          final mapped = BackupService.mapChatboxToBackup(
            chatbox,
            localConfigs,
            includeCopilots: options.includeCopilots,
            includeAgentSoul: options.includeAgentSoul,
            includeAgentMemories: options.includeAgentMemories,
          );
          await _runImport(context, ref, db, mapped,
              isChatbox: true, attachmentsSkipped: attachmentsSkipped);
        case BackupFileType.unknown:
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(
              content: Text('无法识别的备份文件：请选择本应用备份或 Chatbox 备份'),
            ));
      }
    } catch (e) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('解析备份失败：$e')));
    }
  }

  static BackupDetectResult _parseBackupInBackground(Uint8List bytes) {
    return BackupService.detectAndParseBackup(bytes);
  }

  static int _countChatboxFiles(ChatboxZip chatbox) {
    var total = 0;
    for (final s in chatbox.sessions) {
      for (final m in s.messages) {
        total += m.files.length + m.imagePartCount;
      }
    }
    return total;
  }

  Future<bool?> _confirmTalkroom(
    BuildContext context,
    WidgetRef ref,
    BackupData backup,
  ) {
    final messageCount = backup.conversations
        .fold<int>(0, (sum, c) => sum + c.messages.length);
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('导入备份'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('识别为 Talkroom 备份（schema v${backup.schemaVersion}）'),
              const SizedBox(height: 12),
              _statRow('会话', backup.conversations.length),
              _statRow('消息', messageCount),
              _statRow('模型配置', backup.apiConfigs.length),
              _statRow('Prompt 模板', backup.promptTemplates.length),
              _statRow('全局设置', backup.settings.length),
              _statRow('主动任务', backup.activeTasks.length),
              const SizedBox(height: 12),
              const Text(
                '导入不会删除现有数据；同名模型配置 / 模板 / 会话将自动跳过。'
                '导入的模型配置不含 API Key，需在「服务商管理」中手动重填。',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
  }

  Future<({bool includeCopilots, bool includeAgentMemories, bool includeAgentSoul})?>
      _confirmChatbox(
    BuildContext context,
    ChatboxZip chatbox,
    int attachmentsSkipped, {
    required bool defaultImportSoul,
  }) {
    final providerNames = chatbox.providers.toList()..sort();
    var includeCopilots = chatbox.copilots.isNotEmpty;
    var includeAgentMemories = chatbox.agentMemories.isNotEmpty;
    var includeAgentSoul =
        (chatbox.agentSoul?.isNotEmpty ?? false) && defaultImportSoul;
    final resolvedAttachments = chatbox.resolvedAttachmentsCount;

    return showDialog<
        ({bool includeCopilots, bool includeAgentMemories, bool includeAgentSoul})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('导入 Chatbox 备份'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '识别为 Chatbox 备份'
                  '${chatbox.formatVersion != null ? '（v${chatbox.formatVersion}）' : ''}：'
                  '${chatbox.sessions.length} 个会话，${chatbox.messagesCount} 条消息',
                ),
                if (providerNames.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text('涉及服务商：${providerNames.join('、')}'),
                ],
                if (resolvedAttachments > 0) ...[
                  const SizedBox(height: 6),
                  Text(
                    '包含 $resolvedAttachments 个实体附件（图片/文本），将随消息一并导入。',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
                if (attachmentsSkipped > 0) ...[
                  const SizedBox(height: 6),
                  Text(
                    '另有 $attachmentsSkipped 个无实体数据的文件/图片引用，导入时将跳过。',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
                if (chatbox.copilots.isNotEmpty)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: includeCopilots,
                    onChanged: (v) =>
                        setState(() => includeCopilots = v ?? false),
                    title: Text('导入 ${chatbox.copilots.length} 个角色为 Prompt 模板'),
                  ),
                if (chatbox.agentMemories.isNotEmpty)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: includeAgentMemories,
                    onChanged: (v) =>
                        setState(() => includeAgentMemories = v ?? false),
                    title:
                        Text('导入 ${chatbox.agentMemories.length} 条全局记忆到记忆库'),
                  ),
                if (chatbox.agentSoul?.isNotEmpty ?? false)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: includeAgentSoul,
                    onChanged: (v) =>
                        setState(() => includeAgentSoul = v ?? false),
                    title: const Text('导入 Agent Soul 为全局提示词'),
                    subtitle: defaultImportSoul
                        ? null
                        : const Text('本机已有全局提示词，勾选将会覆盖'),
                  ),
                const SizedBox(height: 8),
                const Text(
                  '会话将映射到本地服务商配置（未匹配到相同服务商时使用默认配置），'
                  '导入不会删除现有数据。',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(null),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop((
                includeCopilots: includeCopilots,
                includeAgentMemories: includeAgentMemories,
                includeAgentSoul: includeAgentSoul,
              )),
              child: const Text('确认导入'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statRow(String label, int value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label),
          Text('$value', style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Future<void> _runImport(
    BuildContext context,
    WidgetRef ref,
    AppDatabase db,
    BackupData backup, {
    required bool isChatbox,
    int attachmentsSkipped = 0,
  }) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    // 导入期间显示阻塞式进度
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('正在导入…'),
              ],
            ),
          ),
        ),
      ),
    );

    ImportReport report;
    try {
      report = await BackupService.importBackup(
        db,
        backup,
        isChatbox: isChatbox,
      );
      if (attachmentsSkipped > 0) {
        report.attachmentsSkipped = attachmentsSkipped;
      }
      // 刷新各状态源
      await Future.wait([
        ref.read(apiConfigsProvider.notifier).load(),
        ref.read(settingsProvider.notifier).load(),
        ref.read(conversationsProvider.notifier).load(),
        ref.read(promptTemplatesProvider.notifier).load(),
        ref.read(activeTasksProvider.notifier).load(),
      ]);
      ref.invalidate(allMemoriesProvider);
      ref.invalidate(globalMemoriesProvider);
    } catch (e) {
      navigator.pop(); // 关闭进度框
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('导入失败（已回滚）：$e')));
      return;
    }

    if (navigator.mounted) navigator.pop(); // 关闭进度框
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('导入完成'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(report.summarize()),
              const SizedBox(height: 8),
              Text(
                '会话去重跳过：${report.conversationsSkipped} · '
                '模型配置跳过：${report.apiConfigsSkipped} · '
                '模板跳过：${report.promptTemplatesSkipped}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              if (report.notes.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Divider(height: 1),
                for (final note in report.notes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      '· $note',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Colors.orange,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }
}
