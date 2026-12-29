import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 零依赖纯 Dart 局域网 UDP 自动发现（Talkroom v2）。
///
/// 电脑端在启动 `LocalServerService` 时监听 UDP [discoveryPort]，
/// 手机端广播 `TALKROOM_DISCOVER` 即可在 1.5s 内自动发现同网段电脑，
/// 无需引入原生 mDNS 插件（兼容无完整 Xcode/签名的桌面与移动端构建）。
const int talkroomDiscoveryPort = 8788;
const String talkroomDiscoverProbe = 'TALKROOM_DISCOVER';

class DiscoveredLanServer {
  const DiscoveredLanServer({
    required this.host,
    required this.port,
    required this.serverDeviceId,
    this.protocolVersion = 2,
  });

  final String host;
  final int port;
  final String serverDeviceId;
  final int protocolVersion;
}

/// 向当前局域网广播发现探测包，返回在 [timeout] 内响应的电脑服务器列表。
Future<List<DiscoveredLanServer>> discoverLanServers({
  int discoveryPort = talkroomDiscoveryPort,
  Duration timeout = const Duration(milliseconds: 1500),
}) async {
  final found = <String, DiscoveredLanServer>{};
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;
    final completer = Completer<void>();

    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final dg = socket?.receive();
      if (dg == null) return;
      try {
        final raw = utf8.decode(dg.data);
        final data = jsonDecode(raw);
        if (data is! Map || data['service'] != 'llm_chat_local_server') return;
        final port = (data['port'] as num?)?.toInt() ?? 0;
        if (port <= 0) return;
        final host = dg.address.address;
        final id = data['server_device_id'] as String? ?? '$host:$port';
        found[id] = DiscoveredLanServer(
          host: host,
          port: port,
          serverDeviceId: id,
          protocolVersion: (data['protocol_version'] as num?)?.toInt() ?? 2,
        );
      } catch (_) {
        // 忽略无关 UDP 响应
      }
    });

    final probeBytes = utf8.encode(talkroomDiscoverProbe);
    socket.send(probeBytes, InternetAddress('255.255.255.255'), discoveryPort);
    // 250ms 后补发一次，降低无线网络丢包率
    final retryTimer = Timer(const Duration(milliseconds: 250), () {
      try {
        socket?.send(
          probeBytes,
          InternetAddress('255.255.255.255'),
          discoveryPort,
        );
      } catch (_) {}
    });
    final endTimer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
    retryTimer.cancel();
    endTimer.cancel();
  } catch (_) {
    // 无网络或系统限制 UDP 广播时静默返回空列表
  } finally {
    socket?.close();
  }
  return found.values.toList();
}
