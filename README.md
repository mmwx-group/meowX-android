# MeowX Android、Windows 和 Linux

共享 Flutter 界面通过 Dart FFI 调用 Rust 代理内核 meowx-core。内核在单独的仓库 [mmwx-group/meowX-core-rs](https://github.com/mmwx-group/meowX-core-rs)，以 git 子模块放在本仓库的 `core/`。当前内核版本为 0.0.1r，「关于」从运行中的动态库读取版本。Android 的 VPN 服务通过 JNI 交付 TUN 描述符，出站套接字使用系统底层网络。Linux 和 Windows 的本地 HTTP / SOCKS5 代理在 UI 进程中加载 Rust 动态库。构建入口不依赖原工程目录。

| 位置 | 内容 |
|---|---|
| `core/` | 子模块：Rust 内核（meowX-core-rs），代理协议、分流、DNS、组网及控制接口 |
| `lib/meowx/`、`lib/clash/` | 跨平台 UI 与 Rust FFI 接口 |
| `android/`、`linux/`、`windows/` | 平台入口、VPN 生命周期与原生打包 |
| `cmake/RustCore.cmake` | 桌面 Rust 动态库的编译与安装 |
| `dist/` | 本次构建的 APK、校验和与验收记录 |

## 取代码

Android release 安装包自带客户端源码。解压 APK 中的 assets/source/android-client.zip，再复制 APK 中的 assets/flutter_assets/assets/ 到源码的 assets/。SOURCE.json 记录构建版本和摘要。也可按 [SOURCE.md](SOURCE.md) 导出完整客户端源码 ZIP。无需访问客户端私库。应用打包与导出脚本使用 Python 3.9 或以上版本。

客户端使用公开的 [meowX-core-rs 提交 `eece42e`](https://github.com/mmwx-group/meowX-core-rs/tree/eece42e6662af3cc884cb2269eae9ebf1bd74e98)，其中包含 Miu v3、Xwan 和 naive 客户端。APK 源码包的内核获取方法见 [SOURCE.md](SOURCE.md)。有客户端仓库权限时可按子模块指针检出。

```sh
git clone --recurse-submodules https://github.com/mmwx-group/meowX-android.git
# 已有副本升级时先同步公开仓库地址
git submodule sync -- core
git submodule update --init -- core
```

CI 按 `HEAD:core` 检出固定版本。升级子模块时同步更新源码说明、许可页、打包校验和测试中的提交号。

## Android

安装 Flutter、JDK 17、Android SDK 平台 35 和 36、NDK 28.2.13676358、Rust 及其 Android ARM64 目标后，设置 `JAVA_HOME`、`ANDROID_HOME`。在工程根目录运行：

```sh
bash scripts/build-android.sh
flutter test --no-pub
cargo test --locked --release --manifest-path core/Cargo.toml
```

APK 生成在 `build/app/outputs/flutter-apk/app-release.apk`。本项目的 Android 包名为 `com.miaomiaowux.app.rust`，最低 Android 9，ABI 为 `arm64-v8a`。未配置发行凭据时，Release 构建使用本机 Android 调试证书，适合并行联调。

## 桌面

在安装了 GTK 3、Flutter Linux 构建依赖、Rust 和项目插件开发库的 Linux 构建机执行：

```sh
flutter pub get
flutter build linux --release
bash linux/packaging/package_linux.sh arm64 --no-appimage
```

Windows 需要 Flutter、Visual Studio C++ 桌面开发工具和对应架构的 Rust MSVC 工具链。在 Windows 上运行 `flutter pub get` 与 `flutter build windows --release`。Rust DLL 会随可执行文件安装。Windows 和 Linux 支持本地混合代理、系统代理和系统级 TUN。首页的「虚拟网卡（TUN）」通过系统授权创建网卡。Windows 随包提供 Wintun，Linux 需要 polkit、iproute2 和 /dev/net/tun。断开后撤销所安装的路由。

## 规则集

配置可使用 rule-providers、proxy-providers、RULE-SET 和 sub-rules。在节点页的「节点视图」手动更新远端规则集或节点集。更新失败会保留上一份有效缓存。

## 兼容范围

支持的配置、协议和限制见内核仓库的 `README.md`（`core/README.md`）。实测项目见 `dist/验收记录.md`。仓库中的 LICENSE、NOTICE 与各组件原有的版权声明随源码保留。

## 沿用的开源项目与致谢

本客户端最初从 [Bettbox](https://github.com/appshubcc/Bettbox) v1.19.2（commit `b2d8734`）的快照开始开发，Bettbox 又是 [FlClash](https://github.com/chen08209/FlClash) 的分支。代理内核后来换成了我们自己写的 Rust 内核，界面的页面也重新做过，但下面这些部分仍然沿用自 Bettbox / FlClash 的代码（在原有代码上修改，原作者的版权声明与文件头保留）：

- **应用骨架与起停流程**：`lib/main.dart`、`lib/application.dart`、`lib/controller.dart`（启动 / 停止、配置下发）、`lib/state.dart`（全局状态）
- **配置模型与状态**：`lib/models`、`lib/providers`、`lib/enum`
- **平台管理器**：`lib/manager`（托盘、快捷键、窗口、系统代理、VPN、快捷设置磁贴等）
- **通用工具**：`lib/common`（窗口初始化、请求、延迟测试、外部控制等）
- **与内核通信的那层**：`lib/clash`（结构沿用，已改为调用 Rust 内核）
- **Android 原生层**：`android/app/src/main/kotlin` 下的 VPN 服务、快捷设置磁贴、开机自启、通知与各个平台插件（包名、类名已改为本应用的）
- **Windows 启动外壳**：`windows/runner`
- **插件**：`plugins/proxy`（系统代理）、`plugins/window_ext`（窗口扩展）；`plugins/wifi_ssid`（读 Wi-Fi 名称）移植自 FlClash 的同名插件（MIT）

对 Bettbox 的修改记录见 `CHANGES-FROM-BETTBOX.md`，其它第三方组件的声明见 `NOTICE.md`。本项目与上述两个项目一样以 GPL-3.0 发布。

感谢 Bettbox 与 FlClash 的作者和贡献者：没有他们打下的跨平台客户端基础（多平台的 VPN / 系统代理接入、托盘与窗口管理、配置与状态管理），就没有现在的 MeowX。

## Linux 透明代理

在「内核配置 → 通用 → 端口 → 更多」设置 TProxy 端口。默认 0 关闭。开启前请关闭 TUN，确认内核进程拥有透明代理权限，并配置 nftables 及策略路由。仅接管 IPv4 TCP 和 UDP，默认出站标记为十进制 666。详见[内核说明](https://github.com/mmwx-group/meowX-core-rs/tree/eece42e6662af3cc884cb2269eae9ebf1bd74e98#linux-桌面-tproxy)。
