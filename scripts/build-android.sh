#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ANDROID_HOME:?设置 Android SDK 目录}" "${JAVA_HOME:?设置 JDK 17 路径}"
export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-"$ANDROID_HOME/ndk/28.2.13676358"}
rustup target add aarch64-linux-android
bash android/rust-core/build.sh
flutter pub get
flutter build apk --release --target-platform android-arm64 --no-pub
