# 构建 Undula

工程保留了早期的内部名称 `Qifu`。在 Xcode 中打开 [Qifu.xcodeproj](../Qifu.xcodeproj)，选择 **Qifu** 和 **My Mac**。仓库里已包含工程文件，直接构建即可。

这次发布使用 Xcode 27.3 和 macOS 27.3 SDK。主应用的最低系统版本为 macOS 26.0，ActivityKit 扩展的最低版本为 macOS 27.3。架构为 arm64。

## 命令行构建

在仓库根目录运行。

```sh
xcodebuild -project Qifu.xcodeproj -scheme Qifu \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build build
```

产物位于 `.build/Build/Products/Release/Undula.app`。工程默认使用临时签名。若已安装发行版，先退出再启动本地构建。两者有相同的应用标识，会共用偏好设置。签名变化后，macOS 可能再次询问是否允许访问「文稿」。

如需使用自己的签名身份，可在构建命令末尾附加 `CODE_SIGN_IDENTITY="证书名称"`。不要将证书、私钥或本机签名配置提交到仓库。使用固定身份时，可运行 `bash Validation/verify-update-signing.sh 旧版/Undula.app 新版/Undula.app` 检查主程序、扩展和辅助程序的签名是否相互兼容。

## 项目结构

| 路径 | 内容 |
| --- | --- |
| [App](../App) | SwiftUI 界面、AppKit 窗口、系统采样、任务与清理 |
| [Activity](../Activity) · [Shared](../Shared) | 实时活动扩展及共用的数据类型 |
| [FanGuard](../FanGuard) | 风扇调速会话的监护进程 |
| [Resources/MacFanPro](../Resources/MacFanPro) | 可选的第三方调速程序及许可 |
| [Vendor/Mole](../Vendor/Mole) | 用于扫描预览的脚本和隔离配置 |
| [Tests](../Tests) · [Validation](../Validation) | XCTest 及独立验证脚本 |

添加源文件或改动目标配置后，修改 [project.yml](../project.yml) 并在仓库根目录运行 `xcodegen generate`。普通构建无需安装 XcodeGen。

## 测试

Testing 配置使用独立的应用标识和偏好设置。下面的例子运行快捷键和面板测试，其中几项会临时注册组合键，热键事件在测试进程内发送。

```sh
xcodebuild -project Qifu.xcodeproj -scheme Qifu \
  -configuration Testing -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build -parallel-testing-enabled NO \
  -only-testing:QifuTests/GlobalHotKeyTests \
  -only-testing:QifuTests/ShortcutTests \
  -only-testing:QifuTests/QuickPanelTests test
```

风扇服务的安装与回滚测试使用临时目录和替代程序。会话测试使用模拟的风扇与传感器接口。它们不会安装服务或调节真实风扇。

```sh
python3 Validation/test-fan-service.py
bash Validation/test-fan-session.sh
```

## 打包 DMG

在仓库根目录完成 Release 构建后，运行以下命令。只有打包时需要 Python 的两个依赖。脚本将应用复制进临时镜像并放置「应用程序」链接。生成只读镜像后会重新挂载，核验签名、文件内容和 Finder 布局。

```sh
python3 -m venv .build/packaging
source .build/packaging/bin/activate
python3 -m pip install ds_store==1.3.1 mac_alias==2.2.2
bash scripts/make-dmg.sh .build/Build/Products/Release/Undula.app .build/Undula.dmg
```

脚本不会覆盖已存在的 DMG，也不会修改应用签名或提交公证。
