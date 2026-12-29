import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/secure_storage/api_key_store.dart';
import '../../services/sync/cloud_sync_service.dart';
import 'conversations_provider.dart';
import 'database_provider.dart';
import 'messages_provider.dart';
import 'ui_state_provider.dart';

class CloudSyncState {
  const CloudSyncState({
    this.enabled = false,
    this.url = '',
    this.syncing = false,
    this.lastSyncAtMs,
    this.lastError,
  });

  final bool enabled;
  final String url;
  final bool syncing;
  final int? lastSyncAtMs;
  final String? lastError;

  CloudSyncState copyWith({
    bool? enabled,
    String? url,
    bool? syncing,
    int? lastSyncAtMs,
    String? lastError,
    bool clearError = false,
  }) {
    return CloudSyncState(
      enabled: enabled ?? this.enabled,
      url: url ?? this.url,
      syncing: syncing ?? this.syncing,
      lastSyncAtMs: lastSyncAtMs ?? this.lastSyncAtMs,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

final StateNotifierProvider<CloudSyncStatusNotifier, CloudSyncState>
    cloudSyncStatusProvider =
    StateNotifierProvider<CloudSyncStatusNotifier, CloudSyncState>(
  (ref) => CloudSyncStatusNotifier(),
);

class CloudSyncStatusNotifier extends StateNotifier<CloudSyncState> {
  CloudSyncStatusNotifier() : super(const CloudSyncState());

  void setConfig({required bool enabled, required String url}) {
    state = state.copyWith(enabled: enabled, url: url);
  }

  void setSyncing(bool syncing) {
    state = state.copyWith(syncing: syncing);
  }

  void setLastSyncAt(int ms) {
    state = state.copyWith(lastSyncAtMs: ms, clearError: true);
  }

  void setError(String? error) {
    state = error == null
        ? state.copyWith(clearError: true)
        : state.copyWith(lastError: error);
  }
}

final Provider<CloudSyncService> cloudSyncServiceProvider =
    Provider<CloudSyncService>(
  (ref) {
    final db = ref.watch(appDatabaseProvider);
    final notifier = ref.read(cloudSyncStatusProvider.notifier);
    final service = CloudSyncService(
      settings: db.settingsRepository,
      conversations: db.conversationRepository,
      messages: db.messageRepository,
      readToken: ApiKeyStore.read,
      writeToken: ApiKeyStore.write,
      onRemoteConversations: () {
        ref.read(conversationsProvider.notifier).load();
      },
      onRemoteMessage: (convId) {
        final selected = ref.read(selectedConversationProvider);
        if (selected?.id == convId) {
          ref.read(messagesProvider.notifier).loadForConversation(convId);
        }
        ref.read(conversationsProvider.notifier).load();
      },
      onSyncingChanged: notifier.setSyncing,
      onSynced: (time) => notifier.setLastSyncAt(time.millisecondsSinceEpoch),
      onError: notifier.setError,
    );
    ref.onDispose(service.dispose);
    return service;
  },
);
