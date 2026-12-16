# Uaena Music

面向 iPhone 与 iPad 的原生 SwiftUI 音乐客户端。当前版本 **0.5.16**（构建号见
`Sources/iOS&iPadOS/Config/Shared.xcconfig` 的 `CURRENT_PROJECT_VERSION`）。

- 手机版包名：`app.uaena.music`（设备族 iPhone + iPad）
- iPad 版包名：`app.uaena.music.ipad`（设备族仅 iPad，与手机版分开签名、同版本号同步发布）
- 最低系统：iOS / iPadOS 16.0
- 许可：GNU AGPL-3.0（见 [LICENSE](LICENSE) 与 [COPYING](COPYING)）

## 来源与致谢

本项目是融合二次开发版，基座来自 [91vrvd/Coda](https://github.com/91vrvd/Coda)
（其上游为 [Wow-CaiCai/Coda](https://github.com/Wow-CaiCai/Coda)），动态歌词舞台
融合自 [chthollyphile/folia-major](https://github.com/chthollyphile/folia-major)。
上游的许可与致谢声明完整保留，请勿删除。上游原版说明见
[docs/UPSTREAM-README.md](docs/UPSTREAM-README.md)、[README_EN.md](README_EN.md)
与 [CHANGELOG.md](CHANGELOG.md)。

## 功能清单

基座功能（音效 DSP、10 段均衡器、K 歌、升降调/变速、动态歌词舞台、高潮速听、
全平台收藏、听歌识曲等）保留不动，融合版在此之上增加：

- **五插件预置**：汽水、波点、网易、酷狗、QQ 五个平台插件随包预置在
  `Sources/Coda/Core/Plugins/BundledPlugins/`，开箱可用，不用手动导入。
- **智能聚合音源**：多家聚合源实时竞速，音质选最高档、同等最高音质挑速度最快，
  备源待命、断点续播切换。
- **一起听**：6 位房间码 / 二维码邀请，双方切歌、暂停、拖进度、点歌进队列；
  只同步歌曲标识与播放状态，不传音频、不传 Cookie、不传登录态，各端用自己的
  账号本地解析。悬浮胶囊 + 悬浮窗形态，往边缘一滑隐藏。插件开关式，可远程关闭。
  中继自建见 [docs/together-relay.md](docs/together-relay.md)。
- **相声**：郭德纲、于谦相声专区，插件开关式（默认开，可远程关）。
- **K 歌与音效**：用基座的 K 歌录音棚与 38 套 DSP 音效 + 10 段 EQ。
- **自定义背景**：一键全局背景（全部页面显示），可选图裁剪 + 自动适配，
  高透明毛玻璃界面。
- **底栏二合一**：静止时上下两栏（迷你播放栏 + 导航栏），滑动合并为一栏保持
  约 5 秒，左右滑切歌。
- **开屏**：深红「一起」→ 黑金 UAENA 双画面，短文案每天随机。
- **每日推荐通知**：固定艺人 / 随机 / 关闭三选项（默认关闭），自定义时段内
  不定时推送一次。
- **更新分级**：软公告弹窗 / 大更新重装可稍后 / 强更新（多条件同时满足才生效，
  拉不到远程配置绝不强更）；半透明毛玻璃更新弹窗，按钮为「下载 IPA / 跳转商店 /
  稍后」。
- **全步骤日志**：用户操作与运行步骤脱敏记录，便于排查闪退、发热、卡顿。

新增功能一律做成插件模式（预置、可开关、可远程关），不往核心里塞；改核心前
先对照上游与最近新增排查。

## 源码结构

```
Config/AppIdentity.xcconfig        应用名、包名等身份配置（勿放签名凭据）
Sources/Coda/                      核心与功能代码
  Core/                            播放、插件、音源、存储、日志等
  Core/Plugins/BundledPlugins/     五个预置插件（.codaplugin）
  DesignSystem/                    玻璃拟态等设计系统
  Features/                        各页面与功能
  Features/Uaena/                  融合版新增：一起听、相声、自定义背景、
                                   开屏、每日推荐、公告等
Sources/iOS&iPadOS/                iOS 入口与配置
  Config/Shared.xcconfig           版本号 MARKETING_VERSION、构建号
                                   CURRENT_PROJECT_VERSION、包名、部署目标
ios/CodaIOS.xcworkspace            iOS 工程入口（Xcode 打开这个）
ios/CodaIOS.xcodeproj              iOS 工程
PluginSDK/                         插件开发 SDK 与指南
Scripts/                           构建、源生成等脚本
Tests/                             单元测试
docs/                              架构、开发、发布文档
remote-config.json                 远程开关配置样例（更新分级、一起听开关等）
```

## 本地构建教程

环境：macOS + Xcode 26.3（CI 使用版本；本地 26.x 一般可编，产物兼容性以真机
验证为准）。

1. 克隆仓库后用 Xcode 打开 `ios/CodaIOS.xcworkspace`，Scheme 选 `CodaIOS`。
2. 身份配置在 `Config/AppIdentity.xcconfig`：`CODA_APP_NAME`、
   `CODA_BUNDLE_IDENTIFIER`（默认 `app.uaena.music`）。不要把签名凭据写进仓库。
3. 版本号与构建号在 `Sources/iOS&iPadOS/Config/Shared.xcconfig`：
   `MARKETING_VERSION` 为版本号，`CURRENT_PROJECT_VERSION` 为构建号，
   每次出包递增构建号。
4. 签名：工程默认 `CODE_SIGN_STYLE = Automatic`、`DEVELOPMENT_TEAM` 为空。
   真机调试时在 Xcode 里选自己的 Team；出未签名 IPA 时关签名（见下）。
5. iPad 版与手机版同工程、不同构建参数：包名 `app.uaena.music.ipad`、
   设备族仅 iPad（`TARGETED_DEVICE_FAMILY=2`），其余相同。

命令行出未签名双端 IPA（与 CI 相同做法）：

```bash
# 手机版
xcodebuild -workspace ios/CodaIOS.xcworkspace -scheme CodaIOS \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/ios-dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
mkdir -p /tmp/payload/Payload
cp -R /tmp/ios-dd/Build/Products/Release-iphoneos/CodaIOS.app /tmp/payload/Payload/
(cd /tmp/payload && zip -qry UaenaMusic-iPhone.ipa Payload)

# iPad 版（包名分开、设备族只 iPad）
xcodebuild -workspace ios/CodaIOS.xcworkspace -scheme CodaIOS \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/ios-dd-ipad \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODA_BUNDLE_IDENTIFIER=app.uaena.music.ipad TARGETED_DEVICE_FAMILY=2 build
mkdir -p /tmp/payload2/Payload
cp -R /tmp/ios-dd-ipad/Build/Products/Release-iphoneos/CodaIOS.app /tmp/payload2/Payload/
(cd /tmp/payload2 && zip -qry UaenaMusic-iPad.ipa Payload)
```

未签名 IPA 需用自己的证书签名后安装。发布包必须是干净包：不带任何账号、
登录态、Cookie、证书、日志与个人数据。

## GitHub Actions 构建教程

工作流：`.github/workflows/ios-test-ipa.yml`，**仅手动触发**
（`workflow_dispatch`，push 不会自动构建）。

1. 出包前先递增 `Shared.xcconfig` 的 `CURRENT_PROJECT_VERSION` 并提交推送。
2. 在 GitHub 仓库 Actions 页选择 “Uaena iOS IPA (unsigned)” → Run workflow。
3. 运行环境为 macos-26-intel 单池，Xcode 26.3（缺失时回退最新 26.x），
   一次构建同时产出手机版与 iPad 版两个未签名 IPA。
4. 构建完成后在该次运行的 Artifacts 下载 `UaenaMusic-unsigned-macos-26-intel`，
   内含 `UaenaMusic-iPhone.ipa` 与 `UaenaMusic-iPad.ipa`。
5. 下载后核对大小与 sha256、包名、Assets.car、五插件预置，再签名/上架。

注意：私有仓库的 Actions 分钟按 macOS 10 倍扣费，单池手动触发就是为省额度；
不要改回双池或 push 自动触发。

## 一起听中继自建

一起听需要一个轻量中继服务同步房间状态。协议与自建方法见
[docs/together-relay.md](docs/together-relay.md)。客户端通过远程配置
`together: {enabled, baseUrl}` 指向中继地址；中继只存房间状态，不存账号与音频。

## 统一源上架说明

商店源为 AltStore 风格的 source.json，条目结构可参考
`Scripts/altstore-source.sh` 生成的格式。每个应用一条，关键字段：

```jsonc
{
  "name": "Uaena Music",
  "bundleIdentifier": "app.uaena.music",       // iPad 版为 app.uaena.music.ipad
  "developerName": "Uaena",
  "versions": [{
    "version": "0.5.16",                        // 与 MARKETING_VERSION 一致
    "buildVersion": "152",                      // 与 CURRENT_PROJECT_VERSION 一致
    "date": "2026-12-17",
    "localizedDescription": "更新说明",
    "downloadURL": "https://<托管域名>/<路径>/UaenaMusic-0.5.16-152-iPhone.ipa",
    "size": 22924502                            // IPA 准确字节数，须与文件一致
  }]
}
```

上架流程：IPA 上传到托管服务器 → 更新 source.json 对应条目（只换目标应用，
其余条目不动）→ 部署后公网回读 source.json 并对下载 URL 做 HEAD 核对大小。
版本号、构建号、size 任一与 IPA 不符，商店都会给出错误更新提示。

## 常见问题

- **构建号在哪里改？** `Sources/iOS&iPadOS/Config/Shared.xcconfig` 的
  `CURRENT_PROJECT_VERSION`，每次出包递增；版本号改 `MARKETING_VERSION`。
- **手机版和 iPad 版为什么分开？** 包名与设备族不同、分开签名，版本号保持同步，
  商店里是两条独立条目。
- **插件在哪里？** 预置插件在 `Sources/Coda/Core/Plugins/BundledPlugins/`；
  自行开发插件看 `PluginSDK/GUIDE.md`。
- **一起听连不上？** 先查远程配置 `together.enabled` 与 `baseUrl`，再查中继
  `/health` 接口；协议见 docs/together-relay.md。
- **强更新会不会把用户挡在门外？** 不会。强更新需多条件同时满足才生效，
  拉不到远程配置时绝不强更，默认不强制。
- **包里能带自己的账号数据吗？** 不能。发布包必须干净，不带账号、登录态、
  Cookie、证书、日志。

## 许可

GNU AGPL-3.0，见 [LICENSE](LICENSE)。基座与上游的版权与致谢声明保留在
仓库与文档中，分发时请一并保留。
