import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// macOS pkg 安装包的应用内下载服务。
///
/// pkg 由系统「安装器」覆盖安装到 `/Applications`，无需用户先手动删除旧版
/// （详见 `scripts/macos/build_macos_pkg.sh`），因此桌面端更新改为
/// 「应用内下载 pkg → 拉起系统安装器」。
///
/// 落盘位置优先选择用户「下载」目录：应用开启 App Sandbox 后只能自由写自身
/// 容器，而「安装器」是另一个进程，读不到容器内的文件；因此需要
/// `com.apple.security.files.downloads.read-write` 授权。授权缺失或写入失败时
/// 自动回退到应用容器目录（此时安装器可能无法读取，由界面提示改为前往
/// Releases 页下载）。
class PkgDownloader {
  PkgDownloader({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// 下载 pkg 到磁盘。
  ///
  /// [url] 为 GitHub Release 资产下载链接；[fileName] 为落盘文件名；
  /// [onProgress] 回调已接收字节数与总字节数（总字节数可能为 null）；
  /// 传入 [cancelToken] 可中断下载（中断抛 [DioExceptionType.cancel]）。
  /// 返回最终 pkg 绝对路径。
  Future<String> downloadPkg({
    required String url,
    required String fileName,
    required void Function(int received, int? total) onProgress,
    CancelToken? cancelToken,
  }) async {
    final candidates = <Directory>[];
    final downloads = await _downloadsDir();
    if (downloads != null) candidates.add(downloads);
    candidates.add(await _containerDir());

    Object? firstError;
    for (final dir in candidates) {
      try {
        return await _downloadTo(
          directory: dir,
          url: url,
          fileName: fileName,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      } catch (e) {
        if (e is DioException) {
          if (e.type == DioExceptionType.cancel) rethrow;
          if (e.response != null ||
              e.type == DioExceptionType.connectionTimeout ||
              e.type == DioExceptionType.sendTimeout ||
              e.type == DioExceptionType.receiveTimeout ||
              e.type == DioExceptionType.connectionError) {
            // 服务端错误或网络错误：换目录重试无意义，直接抛出。
            rethrow;
          }
        }
        firstError ??= e;
      }
    }
    throw firstError ?? StateError('pkg 下载失败：没有可写的目标目录');
  }

  Future<String> _downloadTo({
    required Directory directory,
    required String url,
    required String fileName,
    required void Function(int received, int? total) onProgress,
    CancelToken? cancelToken,
  }) async {
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    final savePath = '${directory.path}/$fileName';
    final response = await _dio.download(
      url,
      savePath,
      cancelToken: cancelToken,
      options: Options(
        headers: {'User-Agent': 'talkroom-update-download'},
        followRedirects: true,
      ),
      onReceiveProgress: (received, total) => onProgress(received, total),
    );
    if (response.statusCode != null &&
        (response.statusCode! < 200 || response.statusCode! >= 300)) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        type: DioExceptionType.badResponse,
      );
    }
    final file = File(savePath);
    if (!await file.exists() || await file.length() == 0) {
      throw StateError('pkg 下载结果为空文件：$savePath');
    }
    return savePath;
  }

  /// 用户「下载」目录（沙盒下需 downloads 读写授权）。
  Future<Directory?> _downloadsDir() async {
    try {
      return await getDownloadsDirectory();
    } catch (_) {
      return null;
    }
  }

  /// 应用容器内目录（作为下载目录不可用时的兜底）。
  Future<Directory> _containerDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/updates');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }
}

/// macOS pkg 安装器：调用系统「安装器」打开已下载的 pkg。
///
/// 与双击 pkg 等价，安装过程由系统接管（覆盖 `/Applications/Talkroom.app`，
/// 安装前由 pkg 的 preinstall 脚本退出运行中的旧进程）。
class PkgInstaller {
  /// 拉起系统安装器；返回 true 表示已请求系统打开。
  static Future<bool> install(String pkgPath) async {
    if (!Platform.isMacOS) return false;
    final file = File(pkgPath);
    if (!await file.exists()) return false;
    try {
      final ok = await launchUrl(
        Uri.file(pkgPath),
        mode: LaunchMode.externalApplication,
      );
      if (ok) return true;
    } catch (_) {
      // 拉不起来时回退到 `open` 命令。
    }
    try {
      final result = await Process.run('open', [pkgPath]);
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
