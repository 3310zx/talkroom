import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform.dart';
import '../../data/secure_storage/api_key_store.dart';
import '../../services/sync/sync_engine.dart';
import 'conversations_provider.dart';
import 'database_provider.dart';
import 'messages_provider.dart';
import 'ui_state_provider.dart';

/// 客户端同步引擎实例。
/// server 角色：桌面端与 Android（可被 Web 客户端直连）；Web 端恒为客户端。
final Provider<SyncEngine> syncEngineProvider = Provider<SyncEngine>(
  (ref) {
    final db = ref.watch(appDatabaseProvider);
    final notifier = ref.read(syncStatusProvider.notifier);
    return SyncEngine(
      settings: db.settingsRepository,
      messages: db.messageRepository,
      conversations: db.conversationRepository,
      cursors: db.syncCursorRepository,
      apiConfigs: db.apiConfigRepository,
      writeApiKey: ApiKeyStore.write,
      isServerRole: AppPlatform.isServerCapable,
      onRemoteMessage: (msg) {
        final selected = ref.read(selectedConversationProvider);
        if (selected?.id == msg.conversationId) {
          ref.read(messagesProvider.notifier).loadForConversation(msg.conversationId);
        }
        ref.read(conversationsProvider.notifier).load();
      },
      onRemoteConversations: () {
        ref.read(conversationsProvider.notifier).load();
      },
      onConnectionChanged: (connected) {
        notifier.setConnected(connected);
      },
      onEndpointChanged: (host, port, usingFallback) {
        notifier.setEndpoint(host, port, usingFallback: usingFallback);
      },
      onSynced: (time) {
        notifier.setLastSyncAt(time.millisecondsSinceEpoch);
      },
      onConflict: (count, summary) {
        notifier.setConflict(count, summary);
      },
    );
  },
);

/// 局域网同步状态（设置页「局域网同步」入口与连接配置页共用）。
class SyncState {
  const SyncState({
    this.enabled = false,
    this.host = '',
    this.port = 0,
    this.usingFallback = false,
    this.connected = false,
    this.lastSyncAtMs,
    this.lastError,
    this.pendingConflicts = 0,
    this.lastConflictText,
  });

  final bool enabled;
  final String host;
  final int port;
  final bool usingFallback;
  final bool connected;
  final int? lastSyncAtMs;
  final String? lastError;

  /// 最近一次同步中检测到的双端写冲突条数（R15，v1.0.15）。
  final int pendingConflicts;

  /// 冲突提示文本（R15，v1.0.15）：如「检测到 2 条双端修改冲突，已按电脑优先合并」。
  final String? lastConflictText;

  SyncState copyWith({
    bool? enabled,
    String? host,
    int? port,
    bool? usingFallback,
    bool? connected,
    int? lastSyncAtMs,
    String? lastError,
    int? pendingConflicts,
    String? lastConflictText,
  }) {
    return SyncState(
      enabled: enabled ?? this.enabled,
      host: host ?? this.host,
      port: port ?? this.port,
      usingFallback: usingFallback ?? this.usingFallback,
      connected: connected ?? this.connected,
      lastSyncAtMs: lastSyncAtMs ?? this.lastSyncAtMs,
      lastError: lastError ?? this.lastError,
      pendingConflicts: pendingConflicts ?? this.pendingConflicts,
      lastConflictText: lastConflictText ?? this.lastConflictText,
    );
  }
}

final syncStatusProvider =
    StateNotifierProvider<SyncStatusNotifier, SyncState>(
  (ref) => SyncStatusNotifier(),
);

class SyncStatusNotifier extends StateNotifier<SyncState> {
  SyncStatusNotifier() : super(const SyncState());

  void setConnected(bool connected) {
    state = state.copyWith(connected: connected);
  }

  void setEndpoint(String host, int port, {bool usingFallback = false}) {
    state = state.copyWith(
      host: host,
      port: port,
      usingFallback: usingFallback,
    );
  }

  void setLastSyncAt(int ms) {
    state = state.copyWith(lastSyncAtMs: ms);
  }

  void setEnabled(bool enabled) {
    state = state.copyWith(enabled: enabled);
  }

  void setError(String? error) {
    state = state.copyWith(lastError: error);
  }

  /// R15：记录双端写冲突提示（数量 + 摘要），供设置页/连接页醒目展示。
  void setConflict(int count, String summary) {
    state = state.copyWith(
      pendingConflicts: count,
      lastConflictText: summary,
    );
  }
}
