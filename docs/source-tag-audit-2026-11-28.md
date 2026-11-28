# 分类标签检查（2026-11-28）

检查范围是站点分类目录中的每个标签，不是底部导航条。测试与应用共用
SiteTagFeed 路由，加载每个分类第一页并检查是否解析出内容。

最终目录共 721 个标签：639 个成功加载，82 个受上游访问限制，未标记为通过。

| 站点 | 标签数 | 加载成功 | 未通过 |
| --- | ---: | ---: | ---: |
| Pornhub | 61 | 61 | 0 |
| Xvideos | 66 | 66 | 0 |
| 黄果 | 8 | 8 | 0 |
| XNXX | 56 | 56 | 0 |
| XHamster | 69 | 69 | 0 |
| RedTube | 80 | 80 | 0 |
| Eporner | 41 | 41 | 0 |
| Tnaflix | 38 | 38 | 0 |
| 91MD | 20 | 20 | 0 |
| qiAV | 63 | 63 | 0 |
| 85ro | 32 | 32 | 0 |
| 啪啪啦 | 30 | 30 | 0 |
| fangsung | 28 | 0 | 28 |
| Stripchat | 75 | 75 | 0 |
| Chaturbate | 54 | 0 | 54 |

## 目录更新

- 黄果移除已返回 410 的 AI换脸、AI魔改；新增官网的黄果原创、最近上新、热门推荐。
- qiAV 旧分类有 7 个无法解析；旧分类分组整体换成官网当前 site/7 分类入口，保留可访问的热搜标签。
- Stripchat 根据官网 tags 页补充 24 个主题，移除目录已不再列出的 tattoo；性别组继续使用专用 API。
- 91MD 的 20 个分类与官网菜单一致；85ro 的 32 个标签均可在官网标签索引对照。
- 其他已配置分类逐个检查；没有把首页/热门页的成功冒充为分类成功。

## 访问限制与播放边界

fangsung 首页及分类请求返回 Cloudflare 验证页（403）；Chaturbate 也遇到
Cloudflare 拦截，部分主题请求无法取得可解析的房间列表。这些分类保留，
避免将环境限制误当成上游永久删除；本次无法证明其可正常访问。

标签加载成功不代表标签内每条视频都能播放。媒体抽查中 Pornhub 有样本
返回 410，Tnaflix 有样本返回 404，也均有成功样本。Stripchat 房间列表
可访问，真实 WebRTC 音视频仍需 Android/iOS 设备验证。

## 复现

在 mobile 目录设置 DIRECTORY_AUDIT=1，运行：

    flutter test test/directory_audit_test.dart --reporter expanded

可选 DIRECTORY_SITE_IDS 为逗号分隔的站点 ID；DIRECTORY_REPORT_PREFIX
可区分多轮报告。逐标签结果和官网链接清单输出到仓库本地的 _scratchaudit。
该联网测试仅在显式启用时运行，遇到任何空目录或访问失败均返回失败。

媒体抽查设置 LIVE_SOURCE_TEST=1 后运行 test/live_source_probe_test.dart；
LIVE_SITE_IDS 可限制站点。HLS 检查递归至媒体分片，MP4 检查字节响应，
拒绝 HTML 播放页和 JSON 索引。WebRTC 仅报告房间列表，单独注明需设备验证。
