# 签名密钥说明

## 现状（为何变化）

手表端 32 位包自 `1122-N` 系列起改用本仓库内密钥签名：

| 项 | 值 |
|---|---|
| 密钥库 | `android/app/ngskg-release.jks` |
| alias | `ngskg` |
| 口令 | `ngskg2026`（见 `android/key.properties`） |
| 旧密钥 | `android/upload-keystore.jks`（alias `upload`，原上传密钥，**仍保留**） |

**变化原因**：为 OPPO Watch X3 等 32 位手表持续出包时，本地构建链生成并固定了
`ngskg-release.jks`，与历史 `upload-keystore.jks` 非同一密钥。新旧签名指纹不同，
**跨签名覆盖安装会失败**（需卸载重装）。

## 影响

- 用 `ngskg-release.jks` 签名的 APK（1122-N 系列及之后）之间可正常覆盖升级
- 与旧 `upload-keystore.jks` 签名的历史包**不可**互相覆盖
- 同一密钥下 versionCode 必须单调递增（`build_watch.sh` 自动维护 `.version_code`）

## 后续方案

1. **短期**：手表 32 位构建继续使用 `ngskg-release.jks`，保证已装用户可覆盖升级
2. **发布安全**：密钥与口令即将移入 GitHub Actions Secrets / 本地私有环境，
   仓库内明文密钥将移除；`build-watch-apk.yml` 工作流改用 `secrets.SIGNING_*`
3. **如需统一签名**：若决定回归 `upload-keystore.jks`，需在 CHANGELOG 公告
   「签名变更，需卸载重装」，并连续一个版本周期双通道分发
4. **密钥轮换**：任何泄露场景立即换发新 jks 并公告，旧包停止分发

## 构建入口

```bash
bash build_watch.sh   # 自动递增 versionCode 并按 key.properties 签名
```
