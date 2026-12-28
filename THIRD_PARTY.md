# 第三方组件与参考资料

Undula · Copyright © 2026 ZIJIU522  
Undula 自有代码采用 [GNU GPL 3.0](LICENSE)（SPDX `GPL-3.0-only`）。以下组件保留原作者署名和各自的许可证。

## Mole CLI 1.78.0

[Tw93 与 Mole 贡献者](https://github.com/tw93/Mole/tree/4dd5c5a7cd04e9e3d9f1d7a4c912fc546a0b938b) · [GPL-3.0](Vendor/Mole/LICENSE) · [集成说明](Vendor/Mole/NOTICE.md) · [商标条款](Vendor/Mole/TRADEMARK.md)

应用以独立进程运行扫描预览。原始脚本和 Undula 的预览包装脚本随应用分发，位于源码的 `Vendor/Mole` 和应用的 `Contents/Resources/Mole`。文件选取、复查和移入废纸篓由 Undula 执行。Undula 与 Mole 是独立项目。

## MacFanPro 0.2.3.68

[发行版与源代码](https://github.com/macfanpro/macfanpro/releases/tag/v0.2.3.68) · [MIT](Resources/MacFanPro/MacFanPro-LICENSE.txt) · [上游署名](Resources/MacFanPro/MacFanPro-NOTICE.md) · [Swift Argument Parser 许可](Resources/MacFanPro/MacFanPro-swift-argument-parser-LICENSE.txt)

`Resources/MacFanPro/macfanpro-arm64.bin` 是上游 arm64 程序，保留原始签名。其 SHA-256 为 `48919c27df527aa1aa908562f603ff7230141a696daa4c43c04a82fabc20be6d`。只有在风扇页选择安装服务并完成系统授权后，Undula 才会安装后台服务。

## 参考资料

硬件传感器命名参考 [Stats](https://github.com/exelban/stats/blob/15584a028df8278ac7941f8afa215fb946d40d9a/Modules/Sensors/values.swift)。键鼠统计参考 [KeyStats](https://github.com/debugtheworldbot/keyStats)。运行 Undula 无需安装这两个项目。
