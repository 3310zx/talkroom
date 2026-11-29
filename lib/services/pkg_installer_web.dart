import 'package:dio/dio.dart';

/// Web 平台没有 pkg 安装通道：这里只保留与 IO 版本一致的签名，
/// 由界面在非 macOS 平台直接隐藏「下载并安装」入口。
class PkgDownloader {
  PkgDownloader({Dio? dio});

  Future<String> downloadPkg({
    required String url,
    required String fileName,
    required void Function(int received, int? total) onProgress,
    CancelToken? cancelToken,
  }) async {
    throw UnsupportedError('当前平台不支持 pkg 安装包下载');
  }
}

/// Web 平台不支持拉起系统安装器。
class PkgInstaller {
  static Future<bool> install(String pkgPath) async => false;
}
