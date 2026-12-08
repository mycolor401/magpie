magpie 的 iOS 越狱版。**Sileo 装完即用，不需要终端、不需要额外配置。**

## 安装

1. 下载 `magpie-ios.deb`
2. 在 Sileo 里安装（或 Filza 里点开选 Sileo）
3. 桌面出现 magpie 图标，点开就是全屏界面（key 已内置）

## 包里有什么

| 路径 | 作用 |
| --- | --- |
| `/Applications/magpie.app` | 前端：全屏 WKWebView，不 spawn 任何进程 |
| `/usr/bin/magpie` | 网关本体（platform=iOS 的 Go 二进制） |
| `/usr/bin/magpie-bun` | 插件运行时 Bun（已改成 iOS 平台） |
| `/usr/bin/bunshim.dylib` | 补 macOS 专有符号，bun 通过 `@loader_path` 硬依赖它 |
| launchd `ai.usemagpie.gateway` | 后端常驻：`ProcessType=Interactive`，随越狱启动、崩溃自动拉起 |

`postinst` 会自己完成 `ldid` 签名、生成 daemon（wrapper 放 `/rootfs/private/var/mobile/bin/magpie-gateway`，越狱重启换成新 jbroot 哈希也不失效）、`uicache` 注册 app。

## 地址

- 页面：`http://127.0.0.1:3430/?k=magpie-ios-gateway`
- 网关：`http://127.0.0.1:3425`（OpenAI 兼容，API key 填 `magpie`）
- 日志：`/var/mobile/Documents/magpie.log`

## 插件

「发现」页直接点安装即可，内部走 `/usr/bin/magpie-bun`，不需要手动跑 `bun add`。装上的插件出现在「内置 / 已安装」。

## 为什么是 daemon + app 两部分

iOS 不允许 app 进程 `exec` 二进制（即使带 `no-sandbox` 也是 EPERM），所以后端网关只能由 launchd 的 daemon 提供，app 只负责显示页面。两者缺一不可，卸载会一起清掉。

## 已知限制

- daemon 空闲常驻约 100 MB。设置 `ProcessType=Interactive` 后不再受 jetsam 单进程限额影响；万一被杀，launchd 会秒级拉起（期间连接会断一下）
- 对话上下文特别大（几十万 token）时，单次请求内存会飙升，可能触发 jetsam；开新对话可立即缓解
- 插件宿主也是独立进程（每个约 65 MB），只启用需要的插件更稳

## 卸载

Sileo 里卸载 `ai.usemagpie.app`（`prerm` 会 bootout daemon 并删除 plist）。

---

构建说明：`ios-ipa` 分支。二进制由 `ios-ipa.yml`（macOS）产出，只改维护者脚本时由 `repack.yml`（纯 ubuntu，不排队）重打包。
