# 知行 ZhiXing · 邮箱助手

本地运行的个人邮件 Agent：将多个邮箱中的往来信息整理成可追溯的回答、待办、日程和回复草稿，经用户最终确认后发送，并提供执行 Trace 与费用记录。

[邮件问答评测与优化](docs/RAG_ANSWER_EVALUATION.md) · [RAG 检索排序实验](docs/RAG_RANKING_EXPERIMENT.md)

现已开始开发 iPhone 原生 App。首期支持免登录配置邮箱和自选模型、关键词检索、待办、日程及邮件跟进；同步服务可另行配对联调。

[原生 iOS 开发指南](docs/IOS_DEVELOPMENT.md) · [手机交互原型](docs/design/ios-agenda-preview.html) · [系统架构图](docs/design/system-architecture.html) · [知行产品确认稿与开发进度](docs/releases/ios-sync-v1/PRODUCT_REVIEW_DRAFT.md)。

网页版支持自动识别手机屏幕和手动切换布局，操作见[手机与电脑布局](docs/WEB_MOBILE.md)。

适用于 Windows 单机、单用户，支持 QQ、163 和通用 IMAP/SMTP 邮箱。当前是可运行的 MVP；工程回归通过不等于真实邮箱权限、主模型质量或长期稳定性已经验收。

> 邮件、凭证和索引保存在本机。**使用真实模型时，选中的邮件/附件文本、记忆及相关上下文会发送给你配置的模型服务。** 本地 RAG 不代表全链路离线。邮箱凭证使用 Windows 当前用户 DPAPI 加密。

## 核心功能

- **多邮箱与可控收取**：账号独立游标；首次连接只建立基线；历史邮件先预览、再按时间和累计额度导入，支持暂停、继续、取消。
- **本地过滤与线程**：默认由感知 API 判断分类和垃圾程度，白名单和用户明确过滤规则优先；模糊或行动冲突的邮件待复核，可切回规则模式。误过滤可恢复，不删除远端邮件；依据 References / In-Reply-To 关联线程。
- **带来源的混合检索**：SQLite FTS5 中文分词 + E5 嵌入 + Qdrant local，按查询类型保守融合；保留 RRF 与 MiniLM 重排序对照模式。模型不可用时明确标记关键词降级。
- **主动邮件感知**：逐账号显式开启后，新邮件进入有每小时额度的分析队列，输出垃圾评分、分类、一句话摘要、理由、待办和日程候选、回复需求及优先级；也可对单封邮件手动分析。模型分数未经校准，仅在高分、较高自评置信度且无白名单或明确行动时自动移入可恢复的本地过滤箱。人工纠正默认只覆盖当前邮件且不会被重新分析覆盖；用户明确选择后才生成待确认的偏好记忆。
- **分类反馈与效果验证**：人工纠正和抽查保存版本化确认标注，后续分析可参考同账号的有限相似案例；对比只看邮件、加入偏好及加入案例的效果。提示词候选由优化集生成，经独立保留集评测与人工确认发布，可回滚。该机制不训练模型参数；演示模式不生成虚构指标。
- **今日工作台**：首页聚合今日新邮件、重要邮件、待办、日程、回复跟进、待核实建议和邮箱守护状态，并提供限定邮箱范围的 Agent 快捷问答。页面、邮箱、Agent 范围及收件箱筛选会在本机保留。
- **统一收件箱**：默认汇总真实邮箱，测试数据按需显示；支持今天、未读、需要行动、待分析及分类筛选，并提供智能、最新和最早排序。收件箱只保留待处理邮件，完成后进入归档箱；待复核与疑似垃圾进入独立过滤视图，本地移除的邮件可从回收站恢复。
- **待办、日程与摘要**：证据和时间可核对的本地待办、日程自动保存；含糊或冲突的事项进入“待核实建议”。待办与日程会同步派生本地提醒，完成、重开和改期时联动更新。单封摘要随感知生成，今日概览随新邮件更新，每日快照复用已有结果，不重复调用模型。
- **有界邮件 Agent**：最多 6 轮决策、3 次检索、24,000 输入 Token 预算，按需查邮件、附件、历史交互和任务，生成草稿或提出动作。服务端校验账号范围。
- **记忆与人工确认**：长期记忆经确认生效，运行冻结快照；发送绑定账号、草稿版本和最终确认内容，修改后重新确认；外部结果不明时禁止自动重发。
- **工作台闭环**：待办与跟进、日程、通知未读、发送确认、运行记录；Trace 串联 Agent、确认和工具结果，可查看模型用量、缓存统计与计价，并导出 JSON。
- **本地记录管理**：邮件、未提交草稿、通知和其他可恢复资料可移入回收站；待办、日程和提醒可直接移入本地回收站并停用关联提醒，恢复时重新建立；运行记录只能隐藏，Trace 与审计保留。高级管理页可盘点旧项目数据并先生成独立备份；旧 `email` 来源不能凭字段认定为测试邮件，不会自动清理。
- **文本附件**：支持 PDF、DOCX、TXT 的文本解析，设有大小和处理超时限制；不包含 OCR 或发送附件。

## 快速开始

### 环境要求

- Windows 10/11、现有 Anaconda；脚本默认使用 `D:\Anaconda`，安装在其他位置时需调整 `scripts/install.ps1`。
- 独立 Python 3.11 环境，由安装脚本创建，不向 Anaconda base 安装业务依赖。
- Node.js `20.19+`（20.x）或 `22.12+`，用于前端构建。

建议将仓库放在 E 盘等非 C 盘。脚本将 Python 环境和缓存放在仓库父目录的 `.envs/zhixing`、`.cache`，将数据库、模型、日志和临时文件放在项目内；环境变量仅影响当前进程及子进程。

### 先体验演示模式

在项目根目录 PowerShell 执行：

```powershell
.\scripts\install.ps1
.\scripts\start.ps1
```

首次安装会从 `.env.example` 创建本地 `.env`，默认 `ZHIXING_MODE=demo`；已有 `.env` 不会被覆盖。打开 **http://127.0.0.1:8000**，点击“导入演示邮件”。演示使用固定决策流程，发送明确显示模拟结果，不调用主模型或收发真实邮件。未下载检索模型时会显示关键词降级。

### 启用完整本地检索和真实模型

```powershell
. .\scripts\env.ps1
& $ZhiXingPython scripts\download_mail_models.py
```

下载脚本将模型、版本号与哈希保存在 `data/models`。首次下载需要网络；后续默认复用记录的版本。

在本地 `.env` 配置 `ZHIXING_MODE=live`、`ZHIXING_MODEL_BASE_URL`、`ZHIXING_MODEL_NAME`、`ZHIXING_MODEL_API_KEY`，按需调整超时与每日调用预算，然后重启服务。主模型需兼容 OpenAI Chat Completions 和项目使用的结构化输出契约。

在“邮箱账号”添加授权码、测试连接，再明确启用收取。新账号默认关闭自动分析；历史导入和自动分析分别控制。达到每小时额度的邮件不会自动补分析，可在邮件详情手动分析；手动操作仍受全局模型预算限制。详细说明见 [多邮箱配置](docs/MAIL_SETUP.md)。

**导入后没有摘要？** 历史导入默认只入库和索引。到“收取与导入”查看 Agent 处理数量，点击“分析待处理邮件”；新批次可勾选“导入后分析放行邮件”（本批最多 20 封）。摘要在收件箱，明确的本地待办和日程会自动保存，不确定的建议在“待办与跟进”的“待核实建议”中核实。分析会调用已配置的模型并受预算约束。

**下一步工作**把本地待办、邮件跟进、待核实建议和提醒分开展示。证据明确的低风险本地事项自动保存；对外发送仍由用户在草稿页最终确认。在“邮箱账号”可创建含 14 封合成邮件的测试账号，完整规则与练习路径见 [邮件工作项与审批边界](docs/MAIL_WORK_AUTOMATION.md)。

**AI 判断有误？** 在邮件详情“调整 AI 判断”纠正或确认抽查结果，再到“设置与计价 → 分类反馈与效果验证”管理标注及对比。长期偏好单独确认，发布优化需要真实 API 保留集证据；详见 [分类反馈与版本管理](docs/MAIL_CLASSIFICATION_FEEDBACK.md)。

### 一次完整操作

收取或导入邮件 → 在“邮件智能检索助手”选择账号范围并提问 → 核对回答依据与草稿 → 在草稿页最终确认发送 → 在“Trace 与运行”查看执行过程 → 在“通知与提醒”确认结果。

最终确认不等于执行成功，SMTP 接受不等于对方已收到。到期提醒当前在 Web 通知中心展示，不是系统桌面推送。

## 技术与结构

后端采用 FastAPI、Pydantic、SQLAlchemy 和 SQLite；Agent 工具循环保存决策状态，LangGraph 负责动作检查点和审批恢复。API 与 Worker 分进程运行。Qdrant 使用本地嵌入式模式，无需 Docker、Redis 或额外部署数据库服务。

```text
backend/
  main.py / worker.py     部署兼容入口
  app/core/               配置、本地安全边界与共享异常
  app/persistence/        SQLite Store 与事务
  app/api/                系统级路由和应用装配
  app/agent/              LangGraph、决策、工具、策略与模型调用
  app/integrations/       IMAP、SMTP 等外部协议适配器
  app/modules/mail/       邮件领域；内部按 routes/services/repositories 分层
  app/observability/      Trace、模型用量与计价
  app/workers/            调度器和持久邮件任务
frontend/src/
  app/                    工作台装配和跨页面状态
  features/               按首页、收件箱、Agent、草稿等业务拆分
  shared/                 API 客户端、OpenAPI 类型和共享类型
  styles/                 全局与工作台样式
scripts/                 安装、启停、备份、迁移和评测
tests/                  后端与故障恢复回归
```

业务数据与全文索引存于 SQLite，向量索引存于 Qdrant；SQLite 同时保留可重建的向量缓存。旧版 UI 与旧单邮箱直发已移除，审批、审计、账本、计价等能力继续复用。

## 测试、备份与验证范围

```powershell
.\scripts\stop.ps1     # 停止项目服务
.\scripts\backup.ps1   # 停服后备份
.\scripts\start.ps1    # 启动 API + Worker
.\scripts\test.ps1     # 完整工程回归并留档
```

浏览器测试需要测试浏览器；首次可在加载 `scripts/env.ps1` 后进入 `frontend` 执行 `npx playwright install chromium`，浏览器缓存将使用项目进程配置的目录。

最近完整工程验证归档于 `artifacts/test-runs/20260924-115510-274000`：**281 项后端测试、评测脚本、TypeScript/Vite 构建、7 条浏览器流程通过**。测试主要使用合成数据和模拟外部服务；另有配置模型处理 13 封合成邮件的独立留档 `artifacts/live-verification/20260924-scenario-mail/`。真实邮箱收发与长期运行仍需单独验证。本地检索已有真实模型实验，尚不能据此宣称混合检索普遍优于关键词。

每轮命令、日志、源码快照、JUnit、测试数据库、浏览器截图/录像与 Trace 保存在 `artifacts/test-runs/`，包含失败轮次。本机 `.env`、数据、凭证、模型、日志、备份、测试归档和本地资料均由 `.gitignore` 排除；公开仓库保留源码、配置模板、合成测试和必要文档。

## 文档

- [左侧导航 15 个模块的功能、实现与调试指南](docs/modules/README.md)

- [后端模块职责](backend/README.md) · [脚本分类](scripts/README.md) · [测试地图](tests/README.md)

- [工作台使用、代码地图与调试实验](docs/WORKSPACE_GUIDE.md)
- [代码结构与开发规范](docs/CODE_STRUCTURE.md) · [后端代码地图](backend/README.md) · [前端代码地图](frontend/README.md)
- [系统架构](docs/ARCHITECTURE.md) · [多邮箱配置](docs/MAIL_SETUP.md)
- [RAG 与分层记忆](docs/MAIL_RAG_MEMORY.md) · [计价与缓存统计](docs/PRICING.md)
- [分类反馈、API 评测与版本发布](docs/MAIL_CLASSIFICATION_FEEDBACK.md)
- [测试报告](docs/TESTING_MAIL_AGENT.md) · [测试研究留档](docs/MAIL_TESTING.md)
- [产品评估与局限](docs/PRODUCT_REVIEW.md) · [迁移与恢复](docs/MAIL_MIGRATION.md)

## 许可证

[MIT](LICENSE)。
