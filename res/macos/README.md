# RustDesk macOS 安装包

在 macOS 上构建并签好包含 service 的 RustDesk.app 后，从仓库根目录执行以下命令。第三个参数可传原版 VBCable_MACDriver_Pack108.zip，省略时从 VB-Audio 下载。脚本校验固定摘要和原厂安装包签名，构建后完整解包并验证应用、驱动和安装脚本。

```sh
bash res/macos/build-pkg.sh flutter/build/macos/Build/Products/Release/RustDesk.app RustDesk.pkg
installer -showChoicesXML -pkg RustDesk.pkg -target /
```

本机测试可生成无外层签名的 PKG。发布需要在构建钥匙串导入 Developer ID Application 和 Developer ID Installer 证书及私钥，并配置 MACOS_INSTALLER_IDENTITY。发布工作流只把完成公证的 PKG 加到发行版，保留 DMG 供现有自动更新使用。

## 安装与修复

- 先结束远程会话并退出 RustDesk。PKG 将应用更新到 /Applications/RustDesk.app，保留用户目录里的配置。应用包内的文件会整体替换。
- 覆盖安装会重新启动已注册且启用的系统服务和当前用户的后台进程，等待各自的 IPC 就绪。没有登录用户时，后台进程将在登录时启动。安装器不会新建启动项或覆盖系统的停用设置。
- 在已安装的 macOS 应用中，停止服务会暂停远程连接并保留启动项。点击“启动服务”会检查后台进程，必要时请求管理员授权以安装或修复服务。请允许系统弹出的授权请求。
- 安装器默认补齐缺失的标准版 VB-CABLE。已有完整驱动时默认跳过，可以在“自定义”中勾选修复。原厂脚本会重启 Core Audio 并打开致谢页。安装器会等待 VB-Cable 的输入和输出通道出现。
- 使用手机麦克风时，在接收声音的应用里选择 VB-Cable 作为输入。无需改变系统默认扬声器。可在 RustDesk 的“设置 → 音频与录制”里重新检测输入。
- [VB-Audio 的 VB-CABLE](https://www.vb-cable.com/) 是 Donationware，欢迎捐助。请遵守[分发与专业使用条款](https://vb-audio.com/Services/licensing.htm)。其他应用可能共用驱动，移除 RustDesk 时不自动删除它。
