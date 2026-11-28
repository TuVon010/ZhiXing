# 在 Windows 上给 iPhone 安装知行

知行的 [GitHub Releases](https://github.com/TuVon010/ZhiXing/releases) 提供未签名的 `ZhiXing-iOS-<版本>-unsigned.ipa`。适用于 iOS 17 或以上。GitHub 上的包不带设备签名；需要先用自己的 Apple 账号签名后才能安装。使用 Windows 和免费 Apple 账号即可完成。

1. 在 Windows 上按 [AltStore Classic 官方 Windows 指南](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows) 安装 AltServer 及其所需的 Apple 组件。用 USB 接上并解锁 iPhone，按提示信任电脑，然后用 AltServer 把 AltStore Classic 装到手机上。若手机提示启用开发者模式，按官方指南操作。
2. 在 iPhone 用 Safari 从 Release 的 **Assets** 下载 `.ipa`，保存到「文件」。打开 AltStore Classic，到 **My Apps → ＋** 选择该文件，等候签名安装。若提示登录，请在 AltStore 的界面使用自己的 Apple 账号。
3. 免费签名有效期为 7 天。到期前让 Windows 上的 AltServer 运行，连接 iPhone，然后在 AltStore Classic 的 **My Apps → Refresh All** 续签。日常打开知行不用连电脑；若 AltStore Classic 自己也已过期，先在 Windows 用 AltServer 重新安装 AltStore Classic，再刷新知行。

如果之前通过 Xcode 安装过知行，侧载工具可能使用不同的应用标识或签名。先保留原 App，确认新版能打开并检查邮箱、待办和日程后再决定怎么迁移。不要为了安装先删除旧版；本机数据不保证跨签名或应用标识保留。

在 Windows 可选校验：在下载目录用 PowerShell 执行 `Get-FileHash .\ZhiXing-iOS-<版本>-unsigned.ipa -Algorithm SHA256`，把输出与 Release 附带的 `.ipa.sha256` 比较。不需要解压 `.ipa`。

以后要发新版，把改动提交到包含发布工作流的分支，给它打 `ios-v<主版本>.<次版本>.<修订号>` 标签并推送，例如 `git tag ios-v0.1.1` 和 `git push origin ios-v0.1.1`。GitHub Actions 会在 macOS 上编译并上传新包。这两条 Git 命令在 Windows 也能运行。使用 Mac 本机打包可执行 `bash scripts/package-ios-ipa.sh 0.1.1 .local/ios-release`。
