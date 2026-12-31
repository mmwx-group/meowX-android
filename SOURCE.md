# 取得和构建 MeowX 客户端

## Windows 和 Linux

桌面端与 Android 使用同一份 Miu v3 内核。取得桌面客户端源码后，在仓库根目录运行以下命令，随后按 README.md 中对应平台的步骤构建。

    git submodule sync -- core
    git submodule update --init -- core
    test "$(git rev-parse HEAD:core)" = "$(git -C core rev-parse HEAD)"

## Android 源码包

Android release APK 自带本次客户端源码。用 ZIP 工具打开 APK，解压 assets/source/android-client.zip，再把安装包中 assets/flutter_assets/assets/ 的内容复制到源码根目录的 assets/，保留子目录结构。SOURCE.json 记录应用版本、构建号、客户端文件 SHA-256、本次实际内核提交 coreCommit、公开源码提交 publicCoreCommit、随包内核许可文件及 ARM64 原生库 SHA-256。资源沿用 APK 中的文件以免重复打包。

也可以从上述源码目录运行下面的命令。请把路径换成本机保留的原 APK。该命令只用 Python 标准库，检查资源及源文件摘要后生成一份含资源的独立源码 ZIP，无需访问客户端仓库。已经取得独立源码包时，直接解压即可。

    python3 scripts/android_source.py restore /path/to/MeowX.apk android-sources.zip

## 内核版本

本地测试版附带同一提交的 `meowX-core-rs.bundle`。公开仓库合入修复前，请在新检出的客户端目录运行以下命令获取这份内核。

    git clone --branch codex/linux-desktop-tproxy ../meowX-core-rs.bundle core

发布后，[内核源码](https://github.com/mmwx-group/meowX-core-rs/tree/eece42e6662af3cc884cb2269eae9ebf1bd74e98) 包含 Miu v3、Xwan 和 naive 客户端。请按 SOURCE.json 的 coreCommit 检出完整提交。公开分支 main 可能继续更新，构建使用固定提交。无需私有仓库、服务端、上传工具或发行密钥。

    git clone https://github.com/mmwx-group/meowX-core-rs.git core
    git -C core switch --detach eece42e6662af3cc884cb2269eae9ebf1bd74e98

## 构建

使用 Flutter 3.44.9、Python 3.9 或更高版本、JDK 17、Gradle 8.13、Android SDK 平台 35 和 36、NDK 28.2.13676358 和 Rust。配置 JAVA_HOME、ANDROID_HOME。Android 工程的 Gradle 启动器由 Flutter 工具链提供。首次获取公开依赖需要网络。

    flutter pub get
    dart run build_runner build -d
    bash scripts/build-android.sh

输出为 build/app/outputs/flutter-apk/app-release.apk，适用于 Android 9 或更高版本的 ARM64 设备。没有发行凭据时使用本机调试签名。构建环境、版本标记和签名可能影响二进制摘要。许可证见 LICENSE 和 NOTICE.md。此源码包仅含 Android 需要的客户端内容。
