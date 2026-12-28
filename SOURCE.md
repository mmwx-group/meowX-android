# 取得和构建 MeowX 客户端

## Windows 和 Linux 桌面候选

在桌面客户端根目录准备配套的 rust-core-3618e7ed-42c7846c.bundle，从[公开基线](https://github.com/mmwx-group/meowX-rust-core/tree/cf90869eb77b5a100bde69a4954cb8deb3e5686d)和该增量还原内核。下列命令使用新的 core 目录，要求 Git 仓库中的子模块指针与还原提交一致。增量由内部测试资料提供，本说明不假设该提交已公开。

    git clone --no-checkout https://github.com/mmwx-group/meowX-rust-core.git core
    git -C core bundle verify ../rust-core-3618e7ed-42c7846c.bundle
    git -C core fetch --no-tags ../rust-core-3618e7ed-42c7846c.bundle refs/heads/desktop-1229/rust-core
    git -C core switch --detach 42c7846caa488b857954bc4b20b25e160e5ba9d7
    test "$(git rev-parse HEAD:core)" = "$(git -C core rev-parse HEAD)"

## Android 源码包

Android release APK 自带本次客户端源码。用 ZIP 工具打开 APK，解压 assets/source/android-client.zip，再把安装包中 assets/flutter_assets/assets/ 的内容复制到源码根目录的 assets/，保留子目录结构。SOURCE.json 记录应用版本、构建号、客户端文件 SHA-256、本次实际内核提交 coreCommit、公开源码提交 publicCoreCommit、随包内核许可文件及 ARM64 原生库 SHA-256。资源沿用 APK 中的文件以免重复打包。

也可以从上述源码目录运行下面的命令。请把路径换成本机保留的原 APK。该命令只用 Python 标准库，检查资源及源文件摘要后生成一份含资源的独立源码 ZIP，无需访问客户端仓库。已经取得独立源码包时，直接解压即可。

    python3 scripts/android_source.py restore /path/to/MeowX.apk android-sources.zip

## 内核版本

Android 脚本校验的[公开内核源码](https://github.com/mmwx-group/meowX-rust-core/tree/cf90869eb77b5a100bde69a4954cb8deb3e5686d) 包含 Xwan 和 naive 客户端。请按 SOURCE.json 的 coreCommit 检出完整提交。公开分支 feat/android-mobile 可能继续更新，构建使用固定提交。无需私有仓库、服务端、上传工具或发行密钥。

    git clone https://github.com/mmwx-group/meowX-rust-core.git core
    git -C core switch --detach cf90869eb77b5a100bde69a4954cb8deb3e5686d

## 构建

使用 Flutter 3.44.9、Python 3.9 或更高版本、JDK 17、Gradle 8.13、Android SDK 平台 35 和 36、NDK 28.2.13676358 和 Rust。配置 JAVA_HOME、ANDROID_HOME。Android 工程的 Gradle 启动器由 Flutter 工具链提供。首次获取公开依赖需要网络。

    flutter pub get
    dart run build_runner build -d
    bash scripts/build-android.sh

输出为 build/app/outputs/flutter-apk/app-release.apk，适用于 Android 9 或更高版本的 ARM64 设备。没有发行凭据时使用本机调试签名。构建环境、版本标记和签名可能影响二进制摘要。许可证见 LICENSE 和 NOTICE.md。此源码包仅含 Android 需要的客户端内容。
