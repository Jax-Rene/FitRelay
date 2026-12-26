# 随练 AI · FitRelay

> **Pick up where you are.** — An adaptive AI fitness coach built for irregular lifters.  
> `Go` · `Flutter (Android-first)` · `SQLite` · `OpenAPI` · `GitHub Actions CI/CD`

FitRelay（中文名：随练 AI）是一款面向非规律训练者的自适应健身助手。
它不会要求用户追赶固定周计划，而是在用户真正准备训练时，根据训练历史、
当天时间、身体状态和现场变化，生成一份可以立即执行的单日计划。

## Product Preview

<table>
  <tr>
    <td align="center" width="50%">
      <img src="demo/audit/01-home.png" alt="FitRelay Home — Voice Check-in" width="100%" /><br/>
      <sub><b>1. Home · Voice Check-in</b> — 20 秒开口即练，无断签焦虑</sub>
    </td>
    <td align="center" width="50%">
      <img src="demo/audit/02-plan.png" alt="FitRelay Adaptive Daily Plan" width="100%" /><br/>
      <sub><b>2. Adaptive Daily Plan</b> — 按当下状态即时生成单日训练</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="demo/audit/03-workout.png" alt="FitRelay Live Set Tracker" width="100%" /><br/>
      <sub><b>3. Live Set Tracker</b> — 一键记组、即时替换动作</sub>
    </td>
    <td align="center" width="50%">
      <img src="demo/audit/04-summary.png" alt="FitRelay Recovery & Muscle Summary" width="100%" /><br/>
      <sub><b>4. Session Summary</b> — 训练复盘与肌群覆盖可视化</sub>
    </td>
  </tr>
</table>

## Architecture

```mermaid
flowchart LR
    Mobile["Flutter App (mobile/)"] <-->|"OpenAPI Contract (contracts/)"| API["Go API Service (services/api/)"]
    Mobile --> LocalDB["Client SQLite (schema/)"]
    API --> ServerDB["Server SQLite (schema/)"]
    Spec["PRODUCT_SPEC.md"] -.->|"Single Source of Truth"| Mobile
    Spec -.->|"Single Source of Truth"| API
```

## Repository layout

- `mobile/`：Flutter 客户端，Android-first
- `services/api/`：Go API 服务
- `contracts/`：OpenAPI 协议与示例
- `schema/`：客户端和服务端 SQLite schema
- `demo/`：交互式产品 Demo
- `deploy/`：本地部署配置
- `scripts/`：测试、审计和数据导入脚本
- `PRODUCT_SPEC.md`：唯一人工维护的产品与实施文档

## 自托管登录

新建数据库时不会写入通用邀请码。请在服务器环境变量中配置每人独立的随机邀请码。推荐通过 `INVITE_CODE_HASHES` 提供邀请码的 SHA-256 十六进制摘要，多个值用英文逗号分隔。也支持 `DEFAULT_INVITE_CODE` 和 `INVITE_CODES`。请将原始邀请码妥善保管，切勿提交到仓库。

已部署实例保留现有个人邀请码和训练数据。旧的公开演示码及其会话在生产环境停用。仅在隔离的开发环境可显式设置 `ALLOW_DEMO_INVITE=true` 开启演示码和状态页。移除环境变量不会删除数据库中已有的个人邀请码。

默认每个来源地址每小时可请求安装登录 30 次，由 `INSTALLATION_REQUESTS_PER_HOUR` 控制。仅在 API 只允许受信任的反向代理访问、且代理正确设置客户端地址时开启 `TRUST_PROXY_HEADERS=true`。移动端通过请求头发送访问令牌。

## CI/CD

推送到 `main` 后，GitHub Actions 会：

1. 运行 Go API 测试；
2. 运行 Flutter 静态检查和测试；
3. 构建正式签名的 Android APK，并将三个架构的安装包发布至 [latest-dev](https://github.com/Jax-Rene/FitRelay/releases/tag/latest-dev)；
4. 在全部检查通过后，通过 SSH 将 API 发布到腾讯云轻量应用服务器。

首次启用前需配置 GitHub `production` Environment 和以下 Secrets：

- `DEPLOY_HOST`
- `DEPLOY_USER`
- `DEPLOY_SSH_KEY`
- `DEPLOY_KNOWN_HOSTS`

可选仓库变量 `FITRELAY_API_BASE_URL` 用于覆盖 APK 内的 API 地址。

首次服务器引导脚本位于 `deploy/provision-server.sh`。它会安装 Docker、创建
`fitrelay` 部署用户和持久化目录，并在写入 FitRelay 反向代理之前备份现有
Caddy 配置。执行时须通过 `DEPLOY_PUBLIC_KEY` 传入专用 CI 公钥。

## Product principle

No streaks to protect, no missed workouts to repay—just the next session that
fits real life.
