#!/bin/bash
# 构建 Twig.app：./scripts/build.sh [--install]
#   产物暂存在 .build/app.noindex/Twig.app（.noindex 目录不进 Spotlight）；
#   --install 复制到 ~/Applications、注册 twig:// 链接并删除暂存副本，本机只保留一份。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/.build/app.noindex/Twig.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
INSTALL=false
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=true ;;
        -h|--help) echo "用法：./scripts/build.sh [--install]"; exit 0 ;;
        *) echo "未知参数：$arg" >&2; exit 2 ;;
    esac
done

if $INSTALL && pgrep -xq Twig; then
    echo "Twig 正在运行，请先退出后再安装。" >&2
    exit 1
fi

cd "$ROOT"
swift build -c release --product Twig
BIN="$(swift build -c release --show-bin-path)/Twig"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Twig"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/twig "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --sign - "$APP" >/dev/null
codesign --verify "$APP"
echo "已生成 $APP"

if $INSTALL; then
    DEST="$HOME/Applications/Twig.app"
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    "$LSREGISTER" -f "$DEST"
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
    rm -rf "$APP"
    echo "已安装到 ${DEST}，并注册 twig:// 链接。"
    echo "命令行（可选）：ln -sf \"$DEST/Contents/Resources/twig\" /usr/local/bin/twig"
fi
