#!/usr/bin/env bash
# watch 分支（作者官方手表版）32 位签名构建脚本
# 目标设备：OPPO Watch X3 等 armeabi-v7a 用户态手表
set -euo pipefail
cd /workspace/NGS-KG-watch

export PATH=/opt/flutter/bin:$PATH
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export PUB_HOSTED_URL=https://pub.flutter-io.cn
export ANDROID_HOME=/opt/android-sdk
export ANDROID_SDK_ROOT=/opt/android-sdk

echo ">>> 工作目录: $(pwd)"
flutter --version 2>/dev/null | head -2

# ─── versionCode 自动递增（更新包机制）───
# 已发布包 versionCode=321。每次构建 +1 保证单调递增，
# 系统识别为升级安装 → 直接覆盖安装，登录态/设置/缓存全部保留。
# 计数器持久化在 .version_code，跨构建不丢失。
VC_FILE="$PWD/.version_code"
[ -f "$VC_FILE" ] || echo 321 > "$VC_FILE"
VC=$(( $(cat "$VC_FILE") + 1 ))
echo "$VC" > "$VC_FILE"
# 同步写回 pubspec.yaml 的 buildNumber（保留 versionName）
sed -i "s/^version: \(.*\)+[0-9]*/version: \1+${VC}/" pubspec.yaml
echo ">>> versionCode: $VC（自动递增，可覆盖安装保留数据）"

echo ">>> 解析依赖"
flutter pub get 2>&1 | tail -5

echo ">>> 构建 32 位签名 release APK（armeabi-v7a）"
flutter build apk --release --target-platform android-arm 2>&1 | tail -30

APK=build/app/outputs/flutter-apk/app-release.apk
echo
echo ">>> 产物校验"
ls -lh "$APK"
/opt/android-sdk/build-tools/34.0.0/aapt2 dump badging "$APK" 2>/dev/null | grep -Ei "package:|sdkVersion|targetSdk|native-code|application-label:"
echo ">>> 签名校验:"
/opt/android-sdk/build-tools/34.0.0/apksigner verify --print-certs "$APK" 2>&1 | grep -E "Verifies|Verified using|certificate DN|SHA-256 digest" | head -8
echo ">>> so 架构:"
unzip -l "$APK" | grep "lib/" | head -8
