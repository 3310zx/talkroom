---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: c246678a38a94bf2e839f4ad8865f533_3ac0a957ebcc11f1961f525400f8a581
    ReservedCode1: ciqbi+/hdArfoZz/u991d9N1FBA+hrlS3kqpt9dlE+fhRUTf1GymZ4OQtBC3TVJLmcyREIWbhLNlvCDfu2OaxvqwtLzgfUC/e22XACSs1gaD/8eLK+rwjk5ibGsPzPn4+nFWtHHPwhd/7RS57jYu7YqPE/35Phsax0WQC3JxHfwC38phPSI6uElgaUA=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: c246678a38a94bf2e839f4ad8865f533_3ac0a957ebcc11f1961f525400f8a581
    ReservedCode2: ciqbi+/hdArfoZz/u991d9N1FBA+hrlS3kqpt9dlE+fhRUTf1GymZ4OQtBC3TVJLmcyREIWbhLNlvCDfu2OaxvqwtLzgfUC/e22XACSs1gaD/8eLK+rwjk5ibGsPzPn4+nFWtHHPwhd/7RS57jYu7YqPE/35Phsax0WQC3JxHfwC38phPSI6uElgaUA=
---

# macOS pkg 安装包构建

双击 pkg 由「安装器」直接覆盖 `/Applications/Talkroom.app`，无需先手动删除旧版。
不签名、不公证，也不改动任何用户数据。

## 用法

```bash
# 1) 先产出 Release 产物（版本号取自工程，脚本不会改版本）
flutter build macos --release

# 2) 打 pkg（默认输出到 build/macos/pkg/talkroom_v<版本>.pkg）
scripts/macos/build_macos_pkg.sh

# 指定输出目录
scripts/macos/build_macos_pkg.sh -o dist
```

## 组成

| 文件 | 作用 |
| --- | --- |
| `build_macos_pkg.sh` | `pkgbuild --component --install-location /Applications` 生成组件包；`productbuild --synthesize` 出 Distribution 模板并注入 `<title>Talkroom</title>`，再 `productbuild --distribution` 合成最终 pkg |
| `pkg_scripts/preinstall` | 安装前脚本：检测并退出运行中的 Talkroom（AppleScript quit → SIGTERM → SIGKILL），确保不算「应用程序正在使用」而替换失败 |

## 版本与标识

- pkg 版本 = `Talkroom.app` 的 `CFBundleShortVersionString`，并与 `pubspec.yaml` 的 `version` 交叉校验，不一致则构建失败。
- identifier：`com.example.llmChatApp.pkg`（源自 Bundle ID）。

## 数据安全

- `preinstall` 只做进程退出，无 `rm / rmdir / mv`，不删除、不迁移旧版与用户数据。
- 用户数据（`~/Library/Application Support/Talkroom`、Keychain 等）由应用自身管理，安装过程完全不触碰。
- 不执行 `pkgutil --forget`，卸载仍走常规方式。

## 核验

```bash
pkgutil --check-signature build/macos/pkg/talkroom_v<版本>.pkg   # 预期 no signature
pkgutil --payload-files   build/macos/pkg/talkroom_v<版本>.pkg   # 顶层应为 ./Talkroom.app
pkgutil --expand          build/macos/pkg/talkroom_v<版本>.pkg /tmp/x
cat /tmp/x/*/PackageInfo | grep install-location                 # 预期 /Applications
```

## 发版流程联动

pkg 与 dmg、apk 一同进入发版流程，一次 Release 上传三件产物：

```bash
flutter build macos --release          # macOS .app
scripts/macos/build_macos_pkg.sh       # 本脚本：build/macos/pkg/talkroom_v<版本>.pkg
flutter build apk --release            # Android APK

python3 scripts/release/create_github_release.py --dry-run   # 只校验三件产物是否齐全
python3 scripts/release/create_github_release.py            # 创建/复用 Release 并上传
```

- 发版脚本 [`../release/create_github_release.py`](../release/create_github_release.py) 默认按 `build/macos/pkg/talkroom_v<版本>.pkg` 查找 pkg，缺失时直接报错并提示先跑本脚本，不会静默只发 dmg/apk；需要临时降级时使用 `--no-pkg`。
- 应用内「设置 → 关于 → 检查更新」读取 Release 资产中的 `.pkg`：下载到用户「下载」目录（依赖 `com.apple.security.files.downloads.read-write` 授权，沙盒保持开启）后调用系统「安装器」覆盖安装；无 pkg 资产或安装器拉起失败时回退到打开 Releases 页。Android 端仍走原有 APK 下载链路。

*（内容由AI生成，仅供参考）*
