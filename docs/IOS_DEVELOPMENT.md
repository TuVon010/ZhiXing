# 知行 iOS 和同步服务：开发与联调

原生 SwiftUI App 的部署目标是 **iOS 17+**。打开默认进入「今天」和本机空间，五个入口是今天、邮件、日历、检索、设置。可以先在 [交互原型](design/ios-agenda-preview.html) 看产品设计；原型中的知行账号、共享选择和苹果系统联动是后续设计。最终范围见[已确认的产品方案](releases/ios-sync-v1/PRODUCT_REVIEW_DRAFT.md)。

## 在这台 Mac 上启动

2026 年 11 月 26 日已用 **Xcode 26.4（17E192）** 和 **iOS 26.4（23E244）** 的 iPhone 17 Pro 模拟器构建并启动，设备模拟运行时已安装。

在项目根目录打开工程：

```bash
open ios/ZhiXing.xcodeproj
```

在 Xcode 顶部选择 `ZhiXing` 和 iPhone 模拟器，按 **⌘R**。基本试用不需要运行桌面端、Docker 或同步服务。在其他 Mac 上缺少模拟器时，从 **Xcode → Settings → Components** 安装需要的 iOS Runtime。真机运行需要在 **Signing & Capabilities** 选择自己的 Apple Team，必要时换成可签名的 Bundle ID。真机的通知和邮箱授权需另外测试。

| 工具 | 用途 |
| --- | --- |
| Xcode / Simulator | 原生界面、断点、设备日志和 UI 测试。⌘R 运行、⌘U 测试。 |
| Swift 命令行工具 | `bash scripts/check-ios-sync.sh` 运行共享逻辑检查；`swift run --package-path ios ZhiXingApp` 是 macOS 调试版。 |
| Python / FastAPI | 启动合成同步工作区，浏览 `/docs`，或调试线上的同类同步协议。 |
| Docker Compose 与 PostgreSQL | 可选的部署学习环境。建议先跑通本机同步服务。 |

## 在手机本机使用

1. 进入 **设置 → 添加邮箱**。选择 QQ、163 或通用 IMAP。QQ 和 163 会预填服务器；通用邮箱使用服务商提供的 IMAP/SMTP 主机名和端口。需要服务商已开启 IMAP，通常要填客户端授权码。用「保存配置」可以先存参数；「验证授权并收信」会验证并保存授权码，然后收取邮件。
2. 当前支持直接 TLS（常见 IMAP 993、SMTP 465），还不支持 STARTTLS 或 OAuth 登录。SMTP 按钮只认证，不发信。每次手动读取最近 20 封的邮件头和有限的 MIME 数据；仅保留设备可解析的正文短摘录，不改变服务端已读状态，不渲染 HTML、不加载外部图片、不提取附件。有些邮件只能显示邮件头。保存的是本机缓存，可离线检索，不是整个邮箱或服务端全文归档。
3. 在 **邮件** 执行优先级排序或按时间看、标记优先级和「需要回复」。邮件详情可登记「等待对方回复」。填对方邮箱时，同邮箱、同线程中来自该人且晚于关联邮件的新来信可标为「待核实」；拒绝的一封不会再提示。只有用户确认收到才结案，可调整检查时间或复制催办草稿。
4. **检索** 支持主题、发件人与正文摘录的关键词检索，多个词用空格分开，主题命中优先。无需模型。到 **设置 → 模型 API** 配置兼容 Chat Completions 的 HTTPS Base URL、模型名与 API Key。测试连接只发送固定测试文本。实际问答先选最多 5 封邮件，确认后发送问题和所选证据；点击引用可回原邮件。手机会校验引文，但回答仍需结合原信判断。邮件的模型感知同样需要手动确认，预览后可采用或自行标记。邮箱凭证和 API Key 分开存设备钥匙串，调整服务地址时不会把旧凭证发给新地址。
5. **设置 → 通知与提醒** 开启本机通知。待办截止、邮件跟进按检查时间；未来日程默认提前 30 分钟，若设置时已过提前时点则在开始时提醒。完成、取消或改期会更新计划。通知目前没有系统闹钟或苹果日历、提醒事项联动；这些是下一阶段的真机功能。

实现上，`ios/Sources/SyncCore/PhoneWorkspace.swift` 负责本机事项与跟进状态，`MailMIME.swift` / `MailConnection.swift` 处理 IMAP 与摘录，`MailAssistant.swift` 管模型请求和引用验证。`AppModel.swift` 管设备存储、工作区切换和通知；SwiftUI 页面按事项、邮件和设置拆分。模型、邮箱、同步是三条独立网络路径。

## 用合成工作区联调同步服务

在已有项目虚拟环境里执行：

```bash
.venv/bin/python -m sync_service.dev
```

新检出可先用 `python3 -m venv .venv` 建环境，安装 `.venv/bin/python -m pip install -r sync_service/requirements-dev.txt`。开发服务仅绑定回环地址 `http://127.0.0.1:8765`。健康检查 `/healthz`，互动 API 文档 `/docs`。设备工作区配对码从该命令的本机终端或 `.local/sync/demo/keys.json` 读取 `pair`；只用于演示。停止服务按 **Control+C**。

在模拟器的 **设置 → 知行账号与云同步** 填服务地址和 `pair`。可用两台模拟器分别配对，查看同一组示例邮箱、待办、日程和待核实回复。完成一条事项后，在另一台下拉刷新。真机上的 `127.0.0.1` 指向手机，真机联调用设备可访问、证书受信任的 **HTTPS** 地址；不要把开发端口直接公开。

配对码是现有的开发入口；生产账号注册、登录和换机恢复尚未完成。本机、同步两个空间各有自己的缓存与邮箱授权，登录或切换不会自动上传本机记录。当前可在同步空间编辑邮箱配置，并手动共享最近 20 封的邮件头；所收正文、附件、授权码与模型 Key 不会上送给同步服务。退出同步设备会清理云缓存，本机事项、邮箱和提醒仍可用。

```mermaid
flowchart LR
  Phone[iPhone] <-->|TLS：验证和收信| Mail[邮箱服务商]
  Phone <-->|HTTPS：经确认的邮件证据| Model[用户选的模型]
  Phone <-->|HTTPS：同步空间| Sync[同步 API]
  Desktop[桌面知行] -->|手动导出所选配置和摘录| Sync
  Sync <--> Store[(同步数据库)]
```

### 导入桌面已有结果（默认只预览）

已有知行网页端的 `data/zhixing.db` 和云数据库独立。`<邮箱记录ID>` 是桌面账号的内部 ID（可查看其 `/api/mail/accounts` 响应）。下列操作默认只输出投影数量：

```bash
.venv/bin/python -m sync_service.export_mac --db data/zhixing.db --account '<邮箱记录ID>'
```

加 `--include-clips` 才包含正文短摘录和感知数据。`--send-to` 与 `--keys` 是明确的写入操作，先用合成工作区联调；实际数据用 `sync_service.dev --empty --port 8766` 创建独立工作区。导出不携带正文全文、附件、索引、授权码或 API Key。当前桌面适配器只读，手机端修改留在同步库，还没有回写原网页版。

## 验证

```bash
bash scripts/check-ios-sync.sh
.venv/bin/python -m pytest -q tests/test_phone_sync.py
```

Swift 检查覆盖独立缓存、事项重启恢复、MIME 纯文本/HTML 摘录、关键词排序、回复核实与拒绝、模型引用验证。启动合成同步服务后，可使用 `ZHIXING_CHECK_URL=http://127.0.0.1:8765 ZHIXING_CHECK_KEYS=.local/sync/demo/keys.json bash scripts/check-ios-sync.sh` 验证 Swift 的 HTTP 配对、快照、增量和撤销。

2026 年 11 月 26 日，`ZhiXingUITests` 在 iPhone 17 Pro 模拟器通过两个用例：免配对使用及重启恢复；TLS 收信、关键词定位、模型问答和原文引用。测试模型验证只有被选中的一封被发送。测试会在模拟器中新建合成记录；建议单独建一台 `ZhiXing QA` 模拟器，避免与自己日常调试的数据混用。普通运行会跳过需要回环服务器的用例。回环合成测试说明见 [Loopback 测试](../ios/Checks/Loopback/README.md)。

真机上用你自己选的测试邮箱和模型验证服务商兼容性、授权撤回及到点提醒。下一阶段接苹果日历、提醒事项和 iOS 26 闹钟，随后才是正式知行账号、按范围恢复跨端数据，以及 Agent/RAG 评测与部署。容器配置在 `sync_service/compose.yaml`；上线前需补 PostgreSQL 集成、备份恢复、账户权限和运维验收。
