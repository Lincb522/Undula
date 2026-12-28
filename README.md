<p align="center">
  <img src="docs/images/undula.png" alt="Undula 应用图标" width="108">
</p>
<h1 align="center">Undula</h1>
<p align="center">
  Mac 系统监控、进程管理和负载回看<br>
  <sub>Apple 芯片 · macOS 26 及以上 · SwiftUI + AppKit</sub>
</p>
<p align="center">
  <strong><a href="https://github.com/Lincb522/Undula/releases/download/v0.12.1/Undula-0.12.1-arm64.dmg">下载 0.12.1 · DMG</a></strong>　·　<a href="https://github.com/Lincb522/Undula/releases">版本记录</a>　·　<a href="docs/guide.md">使用手册</a>　·　<a href="docs/build.md">从源码构建</a>
</p>

![主窗口同时显示 CPU、内存、网络和电池](docs/images/overview.png)

拖动窗口底部的时间刻度，CPU、内存、网络和电池读数会一起停在同一秒。松开鼠标，读数就回到现在。没有内置电池的 Mac 会在右下角显示可用磁盘空间。

## 安装

打开 [Undula-0.12.1-arm64.dmg](https://github.com/Lincb522/Undula/releases/download/v0.12.1/Undula-0.12.1-arm64.dmg)，把 **Undula** 拖到「应用程序」。更新前请用 ⌘Q 退出旧版。

发行包使用本机签名，未经 Apple 公证。如果 macOS 提示无法验证开发者，请先核对[文件校验值](https://github.com/Lincb522/Undula/releases/download/v0.12.1/SHA256SUMS.txt)，再按 [Apple 的说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac) 操作。系统实时活动需要 macOS 27.3 或更高版本。

## 从端口找到进程

开发服务器启动时提示 `EADDRINUSE`，到「工具 → 端口地图」输入 `:3000`。选中卡片就能复制监听地址，点「定位进程」会在任务管理里固定它的详情。

<p align="center">
  <a href="docs/images/ports.png"><img src="docs/images/ports.png" width="49%" alt="端口地图中选中了监听 3000 端口的 node 进程"></a>
  <a href="docs/images/tasks.png"><img src="docs/images/tasks.png" width="49%" alt="任务管理的进程分组、CPU 和常驻内存"></a>
</p>

端口地图只列出当前用户可见的 TCP 监听端口。任务管理里，每个核心满载记作 100%，多线程进程可能超过 100%。

## 回看一次构建

按 <kbd>⌘</kbd> <kbd>D</kbd> 打开 24 小时时间轴。点「CPU 峰值」跳到所选时段负载最高的一刻。再点「构建体检」，查看当时正在跑的 Xcode 构建。

![24 小时时间轴，休眠期间的曲线留白](docs/images/timeline.png)

「Xcode → 构建对照」会把这次耗时与近期同一方案的成功构建作比较。工程放在「文稿」里时，可以在 Xcode 页单独授权。休眠和停采的时段会留白。

## 不打开主窗口时

<p align="center">
  <img src="docs/images/notch.png" width="46%" alt="展开的刘海面板">　
  <img src="docs/images/floating.png" width="44%" alt="可拖动的悬浮窗">
</p>

鼠标移到刘海上就能看曲线。抓住底部横条往下拖，面板会变成悬浮窗。也可以只在菜单栏保留一个图标，点一下查看当前读数。

<p align="center">
  <img src="docs/images/status.png" width="38%" alt="菜单栏状态小窗">　
  <img src="docs/images/quick.png" width="52%" alt="支持搜索与收藏的快捷操作窗">
</p>

| 默认组合键 | 操作 |
| --- | --- |
| <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>Esc</kbd> | 呼出任务管理 |
| <kbd>⌃</kbd> <kbd>⇧</kbd> <kbd>空格</kbd> | 打开快捷操作，输入 `renwu` 或 `port` 后按回车 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>F</kbd> | 展开或收起任务管理、清理窗口 |
| <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>B</kbd> | 查看充电记录 |

前两组是全局快捷键。关闭窗口时选「后台运行」就能继续用，完全退出后释放。可以在[设置 → 快捷键](docs/images/shortcuts.png)里更改或清除。

## 数据与权限

- **历史记录**保存在本机。时间轴滚动保留 24 小时，可以在「设置 → 数据与隐私」里关闭和清空。键鼠统计只记次数和可选的移动距离，不保存输入内容。
- **充电记录**默认在达到 80% 且停止充电时结束。这个数值只用来划分记录，不改变 Mac 的充电上限。
- **清理**先列出文件，勾选并确认后才移到废纸篓。Mole 用于扫描预览。清理系统文件缓存需要管理员授权，释放的空间可能很快又被占用。
- **风扇**可直接查看转速。手动调速需要另行安装 MacFanPro 服务并授权。真机调速和异常恢复尚未验证，详情见[风扇调速](docs/guide.md#风扇调速)。

## 源码

用 Xcode 27.3 打开 [Qifu.xcodeproj](Qifu.xcodeproj)，选择 **Qifu → My Mac**。编译得到的应用名为 Undula。工程默认使用临时签名，详见[构建与测试](docs/build.md)。

[GPL-3.0](LICENSE) · [第三方组件与参考资料](THIRD_PARTY.md) · [报告问题](https://github.com/Lincb522/Undula/issues)

<sub>ZIJIU522 · 截图取自原生界面，使用示例数据。</sub>
