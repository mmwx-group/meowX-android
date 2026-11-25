# MeowX Android、Windows 和 Linux

共享 Flutter 界面通过 Dart FFI 调用本仓库的 Rust 代理内核 meowx-core。当前内核版本为 0.0.1r，「关于」从运行中的动态库读取版本。Android 的 VPN 服务通过 JNI 交付 TUN 描述符，出站套接字使用系统底层网络。Linux 和 Windows 的本地 HTTP / SOCKS5 代理在 UI 进程中加载 Rust 动态库。构建入口不依赖原工程目录。

| 位置 | 内容 |
|---|---|
| `android/rust-core/` | Rust 源码、依赖锁、代理协议、分流、DNS、组网及控制接口 |
| `lib/meowx/`、`lib/clash/` | 跨平台 UI 与 Rust FFI 接口 |
| `android/`、`linux/`、`windows/` | 平台入口、VPN 生命周期与原生打包 |
| `cmake/RustCore.cmake` | 桌面 Rust 动态库的编译与安装 |
| `dist/` | 本次构建的 APK、校验和与验收记录 |

## Android

安装 Flutter、JDK 17、Android SDK 平台 35 和 36、NDK 28.2.13676358、Rust 及其 Android ARM64 目标后，设置 `JAVA_HOME`、`ANDROID_HOME`。在工程根目录运行：

```sh
bash scripts/build-android.sh
flutter test --no-pub
cargo test --locked --release --manifest-path android/rust-core/Cargo.toml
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

支持的配置、协议和限制见 `android/rust-core/README.md`。实测项目见 `dist/验收记录.md`。仓库中的 LICENSE、NOTICE 与各组件原有的版权声明随源码保留。

