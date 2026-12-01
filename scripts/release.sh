#!/bin/bash
# 发布 GitHub Release：./scripts/release.sh [说明文件]
#   版本号取 Resources/Info.plist 的 CFBundleShortVersionString（发版前先改它并提交推送）。
#   生成 Twig-<版本>.zip 上传到 Release v<版本>，Twig 的「Check for Updates…」据此更新。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
REPO=$(/usr/libexec/PlistBuddy -c "Print :TwigUpdateRepository" Resources/Info.plist)
TAG="v$VERSION"
NOTES="${1:-}"

if [ -n "$(git status --porcelain)" ]; then echo "工作区有未提交改动，请先提交。" >&2; exit 1; fi
git fetch -q origin
if [ "$(git rev-parse HEAD)" != "$(git rev-parse '@{u}' 2>/dev/null)" ]; then echo "当前提交尚未推送到远端。" >&2; exit 1; fi
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then echo "$TAG 已发布，请先修改 Info.plist 的版本号。" >&2; exit 1; fi

./scripts/build.sh
APP="$ROOT/.build/app.noindex/Twig.app"
OUT="$ROOT/.build/release.noindex"
ZIP="$OUT/Twig-$VERSION.zip"
rm -rf "$OUT" && mkdir -p "$OUT"
/usr/bin/ditto -c -k --keepParent "$APP" "$ZIP"
rm -rf "$APP"

if [ -n "$NOTES" ]; then
    gh release create "$TAG" "$ZIP" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "Twig $VERSION" --notes-file "$NOTES"
else
    gh release create "$TAG" "$ZIP" --repo "$REPO" --target "$(git rev-parse HEAD)" --title "Twig $VERSION" --generate-notes
fi
rm -rf "$OUT"
echo "已发布 $TAG"
