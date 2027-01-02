# ePickle

多源视频播放器 — Windows、iOS 和 Android 共用 Flutter 工程

## 版本

应用名为 **GaN**，版本以 [mobile/pubspec.yaml](mobile/pubspec.yaml) 的 `version` 字段为准。

**发布说明 / 版本对照：** 见 [CHANGELOG.md](./CHANGELOG.md)

> 本仓库是 **ePickle**（原 PHUB Player）。隐私浏览器是**另一个项目**，勿与本应用显示名/发布文案混用。

**[2.8.91 移动端更新](docs/releases/v2.8.91.md)**　优化首页与列表正则解析开销、大页面后台 Isolate DOM 解析、拖动进度条节流刷新及图标解码内存占用。

**移动端升级提醒**　2.8.91 沿用「冷启动自动重置」选项，默认为开启。每次完全退出后重启（含升级后首次冷启动）会清除历史、搜索、喜欢、登录状态、自定义平台、设置和缓存。如需保留，可在首页最后一张卡片下方关闭此选项。之前已关闭且保留了应用数据的用户无需重复关闭。切回前台不会触发重置。

Android 使用调试证书。若与旧版证书不同，将无法覆盖安装。卸载会清除本机数据，请先保存重要内容。

### Windows x64

Windows 2.8.87 修订版使用 `windows-2.8.87-fixes` 分支。首页不再预热各平台和后续视频。自动画质优先高清，原生播放器显示解码尺寸及接收速率。点播未获取到视频源时可手动重试或打开网页。

从 [Releases](https://github.com/wfygefjgd1-eng/ePickle/releases/tag/v2.8.87) 下载 GaN-Windows-x64.exe，双击运行。程序自动解压到临时目录，包含播放器、解码器及 VC 运行库。网页播放使用系统 Microsoft Edge WebView2。设置和历史记录保存在当前用户目录。

鼠标拖动翻页，视频根据实际宽高等比显示，左下角按钮每次顺时针旋转 90°。Windows 开发环境使用 Flutter、Visual Studio 的 C++ 桌面开发工具和 NSIS，执行 `flutter build windows --release`，便携版打包步骤见 GitHub Actions。

### GaN
- 在首页搜索所有启用的点播和直播平台。中文站点保留原词，其他站点按需翻译。站点访问限制和房间状态会影响结果。
- 首页「历史记录」和「喜欢」入口可在「设置 → 外观与布局」中隐藏。两份列表也可通过「设置 → 隐私」访问。点击标题播放后，返回会保留原列表。
- 仅记录点播历史，最多 100 条。点播和直播均可点爱心加入喜欢。记录保存在本机，缺少中文的点播标题会按需提交给现有的 Google 翻译服务。

```bash
cd mobile
flutter pub get
flutter run
```

打包 APK：
```bash
flutter build apk --release
```

打包 IPA：
```bash
flutter build ios --release
```


## 目录结构

```
├── mobile/                 # Flutter 三端共用工程
│   ├── windows/
│   ├── lib/
│   │   ├── main.dart
│   │   ├── screens/        # 推荐 / 搜索 / 播放
│   │   ├── services/       # API 抓取与解析
│   │   └── widgets/
│   ├── android/
│   └── ios/
└── README.md
```

## 功能

- 推荐列表 / 热门 / 亚洲分类浏览
- 中文搜索，移动端按平台选择原词或译词
- HLS 多清晰度播放
- 标题按需翻译（Google 免费接口）

## 免责声明

- 本软件仅供学习、研究和技术交流目的使用。
- 使用者须自行遵守所在地法律法规，自行解决网络访问问题。
- 所有视频内容来自第三方网站，版权归原作者或相关权利人所有。
- 开发者不对软件的使用后果承担任何责任，包括但不限于数据丢失、设备损坏或法律纠纷。
- 严禁将本软件用于任何商业用途或非法目的。
- 成人内容请勿上架任何应用商店，仅限个人侧载自用。
- 如您不同意以上条款，请立即停止使用并删除本软件。
