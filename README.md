# 网速（实时网速 + FPS）

原生 SwiftUI，iOS 17+。当前版本 v1.0.20261220-2326（设置底部显示，规则同幻音坊：每次改代码推送同步更新版本号，北京时间年月日-时分）。

## 功能
- 实时上下行网速：getifaddrs 网卡计数差分，Wi-Fi（en*）/蜂窝（pdp_ip*）分开，VPN/代理隧道（utun*）单独显示不重复计数；当前网络类型 NWPathMonitor。
- 历史曲线（最近约 2 分钟）、峰值、本次运行流量。
- 今日流量统计：Wi-Fi/蜂窝上下行，持久化；软件关闭期间流量下次打开补上（重启后计数清零补不回）。
- FPS：CADisplayLink 测本软件界面帧率（ProMotion 上限 120），当前/平均/最低/最高/帧时间/曲线。iOS 不允许读别的 App/游戏帧率。
- 灵动岛挂后台（正在播放办法）：后台循环无声音频保活，歌名位置每秒显示网速（如 ↓1.20MB/s ↑0.30MB/s，前台时带 FPS），切到别的 App 也能看，开关在网速页/设置。会占用正在播放，跟幻音坊等听歌软件冲突，谁后播谁占岛。
- 灵动岛/锁屏 Live Activity 显示网速+FPS；桌面/锁屏小组件显示最近一次网速和今日流量（App Group 共享）。

## LiveContainer 说明
主界面网速/FPS 在 LiveContainer 里正常用，灵动岛挂后台（正在播放办法）在 LC 里也能挂。真装版灵动岛（Live Activity）、小组件在 LC 里用不了（系统扩展不加载），代码保留不依赖；要用须 SideStore 真装（占一个免费名额）。

## 构建
GitHub Actions macos-latest 未签名 archive，打包 Wangsu-unsigned.ipa 并发到 Release `latest` 直接下载。图标以 base64 文本存仓库，构建时解码。
