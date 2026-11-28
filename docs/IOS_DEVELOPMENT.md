# 知行 iOS 和同步服务：开发与联调

原生 SwiftUI App 的部署目标是 **iOS 17+**。打开默认进入「今天」和本机空间，五个入口是今天、邮件、日历、检索、设置。可以先在 [交互原型](design/ios-agenda-preview.html) 看产品设计；原型中的知行账号和共享范围选择是后续设计。最终范围见[已确认的产品方案](releases/ios-sync-v1/PRODUCT_REVIEW_DRAFT.md)。

在 Windows 上给真机安装已发布版本，见[下载、侧载和续签说明](IOS_WINDOWS_SIDELOAD.md)。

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
2. 当前支持直接 TLS（常见 IMAP 993、SMTP 465），还不支持 STARTTLS 或 OAuth 登录。SMTP 按钮只认证，不发信。在邮箱设置选「导入起始日」，默认导入最近 30 天。手机在前台自动收信，每批最多 20 封，保持打开即可补齐旧信；再次打开会从本机进度继续。在「邮件」页也可以下拉收信。改晚起始日会保留已导入的缓存。只保存邮件头和设备可解析的正文短摘录，不改变服务端已读状态，不渲染 HTML、不加载外部图片、不提取附件；这不是邮箱全文归档。同步空间的本机预览仍为最近 20 封。
3. 在 **邮件** 执行优先级排序或按时间看、标记优先级和「需要回复」。邮件详情可用这封邮件新建待办、日程或「等待对方回复」，在事项详情可回原邮件。本机事项可编辑标题与时间，日程可编辑地点。填对方邮箱时，同邮箱、同线程中来自该人且晚于关联邮件的新来信可标为「待核实」；拒绝的一封不会再提示。只有用户确认收到才结案，可调整检查时间或复制催办草稿。
4. **检索** 支持主题、发件人与正文摘录的关键词检索，多个词用空格分开，主题命中优先。无需模型。到 **设置 → 模型 API** 配置兼容 Chat Completions 的 HTTPS Base URL、模型名与 API Key。测试连接只发送固定测试文本。实际问答先选最多 5 封邮件，确认后发送问题和所选证据；点击引用可回原邮件。手机会校验引文，但回答仍需结合原信判断。邮件详情仍可单封手动确认并采用建议。想自动处理，在每个邮箱开启「自动感知」并选「感知起始日」（默认今天），保存后会自动分析范围内已下载、有正文摘录且尚未感知的邮件。它独立于导入起始日，例如导入最近 30 天，只感知最近 7 天。模型会收到主题、发件人、收件时间和短摘录，每邮箱每小时最多发起 20 次；旧结果和人工标记会保留。更改模型后需要在该邮箱确认继续。感知给出优先级、需回复、摘要、分类和原文依据；重要邮件会上「今天」，转成待办或日程仍需手动确认。邮箱凭证和 API Key 分开存设备钥匙串。前台收信和模型感知无需知行账号；锁屏或离开 App 后暂停。
5. **设置 → 通知与系统联动** 可开启普通通知。待办和邮件跟进默认按设定时间提醒；日程默认提前 30 分钟，若设置时已过提前时点则在开始时提醒。

## 苹果日历、提醒事项与一次性闹钟

- **自动写入**：在本机空间的 **设置 → 通知与系统联动** 分别开启苹果日历或苹果提醒事项。授权完整访问后，确认目标账户；如有本机账户，默认优先选本机。也可手动选择系统中可写的 CalDAV 账户（例如 iCloud），它是否在其他设备同步由该账户决定。功能不要求知行账号或服务器。
- **写入范围**：每种类型在所选账户下有独立的「知行」日历或清单。开启时默认不批量写旧事项，可挑选已有事项，或在详情里单独加入。日程写入标题、时间和地点，未指定结束时间时只写一个时间点；待办和回复跟进写入标题、期限与完成状态。系统联动不会附上邮件内容。普通通知和闹铃在锁屏使用通用标题。
- **更新规则**：知行改期会更新同一条系统记录；完成待办或确认收到回复会更新对应系统提醒事项。取消时只移除仍由知行管理的对应记录。系统中改过或删掉的记录会提示核对，不会覆盖或重建，也不会把你的系统改动反向导入。暂停联动保留已有系统记录；重新开启可挑选暂停期间新建的事项。新安装遇到已有同名容器时会要求先核对，避免自动建重。
- **提醒方式**：打开有时间的本机事项 → **提醒方式**，可选普通通知、关闭，或在 iOS 26 及更新版本选系统闹钟。日程可选开始时或提前 10、30、60 分钟。选择系统闹钟才申请闹钟权限，同一时点使用一种提醒；排定失败且普通通知已获授权时会提示降级。普通通知点开直达事项；待办和跟进的通知菜单或到期后的事项详情可选「15 分钟后提醒」，截止时间不变。改期、完成和取消会撤下对应的旧提醒。

实现上，`DevicePlanning.swift` 负责提醒时间、系统写入字段和冲突判断，`AppleAgendaBridge.swift` 负责按关联 ID 写入 EventKit，`DeviceReminderCenter.swift` 管理 UserNotifications 和 AlarmKit。邮件解析、模型调用与同步服务仍是三条独立路径，系统联动目前只读取本机空间。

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

Swift 检查覆盖独立缓存、MIME 解析、关键词排序、回复核实、模型引用、普通提醒计划与苹果联动的外部改动保护。需要测试 Swift 的联调配对、快照、增量和撤销时，启动合成同步服务，再运行 `ZHIXING_CHECK_URL=http://127.0.0.1:8765 ZHIXING_CHECK_KEYS=.local/sync/demo/keys.json bash scripts/check-ios-sync.sh`。

iPhone 17 Pro 模拟器覆盖免配对使用及重启恢复、合成 TLS 收信和带原文依据问答；系统测试还会直接读取模拟器的 EventKit 存储，验证只写选中项、同 ID 更新、重启复用、取消、完成、暂停与外部编辑保护。请用专用的 `ZhiXing QA` 模拟器。回环环境见 [Loopback 测试](../ios/Checks/Loopback/README.md)。

系统测试请先在专用模拟器安装知行。把下面的 `QA_SIM` 填成 `xcrun simctl list devices available` 中专用设备的 ID：

```bash
QA_SIM='专用模拟器 UDID'
xcrun simctl privacy "$QA_SIM" grant calendar app.zhixing.mobile
xcrun simctl privacy "$QA_SIM" grant reminders app.zhixing.mobile
TEST_RUNNER_ZHIXING_SYSTEM_TEST=1 xcodebuild test \
  -project ios/ZhiXing.xcodeproj -scheme ZhiXing \
  -destination "id=$QA_SIM" -parallel-testing-enabled NO \
  -only-testing:ZhiXingDeviceTests
```

`LocalWorkspaceTests/testConfigureDeviceAgenda` 可跑设置和普通通知授权流程；`LocalWorkspaceTests/testConfigureAndCancelAlarm` 可跑单条事项的闹钟授权和设置。普通通知和闹钟的排程测试分别通过 `TEST_RUNNER_ZHIXING_ALERT_TEST=1` 和 `TEST_RUNNER_ZHIXING_ALARM_TEST=1` 开启，先在专用模拟器的 App 里允许相应权限。不要在个人设备上运行这些用例，测试会调度合成提醒。

下一步真机验收：测试邮箱及模型、拒绝后到系统设置恢复权限、锁屏点击跳转及稍后提醒、专注模式下的闹钟到点和取消。正式知行账号、跨端写入和生产部署暂缓；服务保持本机开发联调形态。
