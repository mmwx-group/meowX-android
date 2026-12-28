#!/usr/bin/env bash
# MeowX Linux 打包：把 `flutter build linux --release` 的产物打成 deb 与 AppImage，放到 dist/。
#
# 用法：linux/packaging/package_linux.sh <amd64|arm64> [--no-appimage]
# 前置：已经 `flutter build linux --release`；
#       打 AppImage 要 PATH 里有 appimagetool（CI 里现下载，见 build.yaml）。
#
# 安装布局（deb）：程序目录 /usr/share/meowx-rust/（MeowX 主程序 + Rust 动态库 + data/ + lib/），
# /usr/bin/meowx-rust 指向主程序，桌面入口与图标按 freedesktop 规范放。
# 包名、路径、桌面入口、图标、应用 ID 都带 rust：Go 内核版（meowC）的 deb 叫 meowx、装在 /usr/share/meowx，
# 两个可以同时装。
set -euo pipefail

ARCH="${1:?用法：package_linux.sh <amd64|arm64> [--no-appimage]}"
WITH_APPIMAGE=1
[[ "${2:-}" == "--no-appimage" ]] && WITH_APPIMAGE=0

case "$ARCH" in
  amd64) FLUTTER_ARCH=x64; APPIMAGE_ARCH=x86_64 ;;
  arm64) FLUTTER_ARCH=arm64; APPIMAGE_ARCH=aarch64 ;;
  *) echo "未知架构：$ARCH" >&2; exit 1 ;;
esac

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

VERSION="$(sed -nE 's/^version:[[:space:]]*([^+[:space:]]+).*/\1/p' pubspec.yaml)"
[[ -n "$VERSION" ]] || { echo "pubspec.yaml 里没找到 version" >&2; exit 1; }
BUNDLE="build/linux/$FLUTTER_ARCH/release/bundle"
[[ -x "$BUNDLE/MeowX" ]] || { echo "没找到 $BUNDLE/MeowX：先跑 flutter build linux --release" >&2; exit 1; }
[[ -f "$BUNDLE/lib/libmeow_rust_tunnel.so" ]] || { echo "没找到 $BUNDLE/lib/libmeow_rust_tunnel.so：先跑 flutter build linux --release" >&2; exit 1; }

APP_ID="com.miaomiaowux.app.rust"
PKG_NAME="meowx-rust"
APP_NAME="MeowX Rust"
FILE_PREFIX="MeowX-Rust"
ICON="assets/images/icon_256.png"
DIST="$ROOT/dist"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$DIST"

# 桌面入口：Exec 由调用方给（deb 写 /usr/bin/meowx，AppImage 写主程序名）。
# MimeType 登记深链（网页「登录客户端」miaomiaowu://、订阅一键导入 clash:// / clashmeta://），网址经 %u 交给程序；
# 已经开着时由 GApplication 转给开着的那个（linux/my_application.cc）。
# AppImage 里这份只给 AppImageLauncher 之类集成工具用，平时由程序启动时自己登记（lib/meowx/app/linux_url_scheme.dart）
desktop_entry() {
  cat <<EOF
[Desktop Entry]
Type=Application
Name=$APP_NAME
GenericName=Proxy Client
GenericName[zh_CN]=代理客户端
Comment=MeowX proxy client (Rust core)
Comment[zh_CN]=MeowX 代理客户端（Rust 内核）
Exec=$1 %u
Icon=$PKG_NAME
Terminal=false
Categories=Network;
Keywords=proxy;vpn;clash;mihomo;
StartupNotify=true
StartupWMClass=$APP_ID
MimeType=x-scheme-handler/miaomiaowu;x-scheme-handler/clash;x-scheme-handler/clashmeta;
EOF
}

# ---------------------------------------------------------------- deb
PKG="$WORK/deb"
mkdir -p "$PKG/DEBIAN" "$PKG/usr/share/$PKG_NAME" "$PKG/usr/bin" \
  "$PKG/usr/share/applications" "$PKG/usr/share/icons/hicolor/256x256/apps"
cp -a "$BUNDLE/." "$PKG/usr/share/$PKG_NAME/"
ln -s "../share/$PKG_NAME/MeowX" "$PKG/usr/bin/$PKG_NAME"
desktop_entry "/usr/bin/$PKG_NAME" > "$PKG/usr/share/applications/$PKG_NAME.desktop"
cp "$ICON" "$PKG/usr/share/icons/hicolor/256x256/apps/$PKG_NAME.png"

INSTALLED_KB="$(du -sk "$PKG/usr" | cut -f1)"
# 运行时依赖：GTK 3（Ubuntu 24.04 起改名 libgtk-3-0t64）、托盘（ayatana appindicator）、全局快捷键（keybinder）、
# EGL / GLES（Flutter 引擎启动时 dlopen，ldd 查不出来；最小化系统没有就直接 abort）。Mesa 的驱动桌面都有，写成推荐
cat > "$PKG/DEBIAN/control" <<EOF
Package: $PKG_NAME
Version: $VERSION
Architecture: $ARCH
Maintainer: MeowX <noreply@meowx.net>
Installed-Size: $INSTALLED_KB
Depends: libgtk-3-0t64 | libgtk-3-0, libayatana-appindicator3-1, libkeybinder-3.0-0, libsecret-tools, libegl1, libgles2
Recommends: libgl1-mesa-dri
Section: net
Priority: optional
Homepage: https://meowx.net
Description: MeowX proxy client (Rust core)
 Desktop client for MeowX with the Rust core: rule-based proxy with a local mixed HTTP/SOCKS5 proxy.
 Can be installed alongside the Go-core MeowX package (meowx).
EOF
cat > "$PKG/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
if command -v update-desktop-database >/dev/null 2>&1; then update-desktop-database -q /usr/share/applications || true; fi
if command -v gtk-update-icon-cache >/dev/null 2>&1; then gtk-update-icon-cache -q -t /usr/share/icons/hicolor || true; fi
exit 0
EOF
chmod 755 "$PKG/DEBIAN/postinst"
DEB="$DIST/$FILE_PREFIX-$VERSION-linux-$ARCH.deb"
dpkg-deb --root-owner-group -Zxz --build "$PKG" "$DEB"
echo "deb: $DEB"

# ---------------------------------------------------------------- AppImage
if [[ "$WITH_APPIMAGE" == 1 ]]; then
  APPDIR="$WORK/MeowX.AppDir"
  mkdir -p "$APPDIR/usr/share/$PKG_NAME"
  cp -a "$BUNDLE/." "$APPDIR/usr/share/$PKG_NAME/"
  desktop_entry "MeowX" > "$APPDIR/$PKG_NAME.desktop"
  cp "$ICON" "$APPDIR/$PKG_NAME.png"
  cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/usr/share/meowx-rust/MeowX" "$@"
EOF
  chmod 755 "$APPDIR/AppRun"
  APPIMAGE="$DIST/$FILE_PREFIX-$VERSION-linux-$ARCH.AppImage"
  # CI 里没有 FUSE：让 appimagetool 自己解开再跑
  ARCH="$APPIMAGE_ARCH" APPIMAGE_EXTRACT_AND_RUN=1 appimagetool --no-appstream "$APPDIR" "$APPIMAGE"
  echo "AppImage: $APPIMAGE"
fi
