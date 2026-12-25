<div align="center">

<img src="docs/images/icon.png" width="128" alt="">

# Token Ledger

**你的 AI 订阅，按 API 价格值多少钱。**

macOS 菜单栏应用，支持 Claude、Codex 和 Antigravity。所有数据都留在你的 Mac 上。

[English](README.md) · 简体中文

<img src="docs/images/panel.png" width="400" alt="浅色面板，演示数据"> <img src="docs/images/panel-dark.png" width="400" alt="深色面板，演示数据">

</div>

订阅每月付固定的钱。Token Ledger 告诉你，同样的 token 按公开的 API 标价要花多少：今天、近 7 天、近 30 天，以及从第一条日志开始的总计。

- **读取你已有的日志。** Claude Code、Codex 和 Antigravity 都会在 Mac 上记录真实的 token 数，不需要任何设置。
- **算上对话和其他设备。** 登录是可选的，登录后可以加上 claude.ai 对话、云端 Claude Code，以及你在其他电脑上用的 Codex。
- **不知道的就直说。** 实测、官方给出和估算的金额分开标注，估算可以关掉。
- **同时显示套餐额度。** 5 小时和每周额度用了多少、什么时候重置。
- **生成值得一晒的卡片。** 不含对话标题和账号信息。
- **11 种语言、约 30 种货币。** 日期和数字跟随你所在地区的格式。

默认语言是英文，可以在「设置 → 通用」里改成中文。

<div align="center"><img src="docs/images/share.png" width="360" alt="分享卡片，演示数据"></div>

## 安装

需要 macOS 15 或更新的系统，以及 Xcode 26 或更新的版本。目前没有签名的安装包，请自行编译：

```bash
./scripts/build-app.sh --install
```

**Token Ledger** 会装到 `~/Applications` 并启动，图标是菜单栏里带美元符号的仪表盘。

目前只在搭载 Apple 芯片的 macOS 27 上测试过。它也能为 macOS 15 和 Intel 编译，但还没有人实际试过，欢迎反馈。

## 数字从哪来

| | 来源 | 性质 |
|---|---|---|
| Claude Code、Cowork | 本机日志里的 token 数，按标价计算 | 实测 |
| 云端 Claude Code、新版对话 | Claude 为每个会话给出的标价费用（需登录）。还在运行的一轮按单次调用逐笔累加 | 官方给出，运行中的部分为估算 |
| 旧版对话 | 按正文重新推算 | 估算 |
| 其他设备上的 Claude | 每周额度减去以上能解释的部分 | 估算 |
| Codex | 本机日志里的 token 数，按标价计算 | 实测 |
| 其他设备上的 Codex | 账号用量减去这台 Mac（近 90 天需登录） | 误差约 10%，更早的为估算 |
| Antigravity | 本机会话库里的 token 数，按标价计算 | 实测 |

计算方法和已知的遗漏见 [How it is calculated](docs/ACCURACY.md)（英文）。

## 隐私

没有账号、没有统计、没有服务器。用量数据只存在 `~/Library/Application Support/TokenLedger`。只有登录后，App 才会访问 claude.ai 和 chatgpt.com；只有选了美元以外的货币，才会访问欧洲央行。读取的每个文件和访问的每个地址都列在 [What is read and sent](docs/PRIVACY.md)（英文）。

## 参与

最需要的是更新价格、增加语言，以及跟进日志格式的变化。见 [CONTRIBUTING.md](CONTRIBUTING.md)（英文）。

## 说明

这是独立项目，与 Anthropic、OpenAI、Google 没有关联，也未获其认可，产品名称归各自所有者所有。金额是和标价的对比，不是账单。

日志格式和账号页面都不是公开文档里的接口，随时可能变化，App 跟上之前可能会缺数字。使用前请确认符合服务商的条款。

[MIT 许可证](LICENSE)
