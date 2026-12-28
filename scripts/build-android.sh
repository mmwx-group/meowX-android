#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ANDROID_HOME:?设置 Android SDK 目录}" "${JAVA_HOME:?设置 JDK 17 路径}"
export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-"$ANDROID_HOME/ndk/28.2.13676358"}
rustup target add aarch64-linux-android
# 内核在子模块 core/（mmwx-group/meowX-rust-core）
if [[ ! -f core/Cargo.toml ]]; then
  [[ -e .git ]] || { echo '请先按 SOURCE.md 获取公开内核' >&2; exit 1; }
  git submodule update --init core
fi
# 订阅等请求的 User-Agent 里带应用版本
MEOWX_APP_VERSION=$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml)
export MEOWX_APP_VERSION
bash core/build.sh
flutter pub get
if [[ ! -f lib/models/generated/meow.g.dart || ! -f lib/models/generated/meow.freezed.dart ]]; then
  dart run build_runner build -d
fi
# APP_ASSET_SUFFIX 要和 CI（.github/workflows/build.yaml）一致：App 内更新按它在 latest.json 里挑包，
# 不传的话本机打的包检查更新时挑不到包，只能「去下载」跳浏览器（用户实报「又不能直接更新」）。
# 不传 APP_ENV=stable：本机包仍算预览版，与 CI 的正式包区分。
flutter build apk --release --target-platform android-arm64 --no-pub \
  --dart-define=APP_ASSET_SUFFIX=android-arm64-v8a.apk
python3 scripts/android_source.py verify build/app/outputs/flutter-apk/app-release.apk
