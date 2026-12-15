# Lunoscyan

xk one Pro / TuneBuds（AB Mate 协议）智能眼镜的 iOS 原生 App，用 SwiftUI 写成。思路来自 [CyanBridge](https://github.com/FerSaiyan/Alternative-HeyCyan-App-and-SDK)（Apache-2.0），没有付费墙，也不含本地模型。

## 能做什么

| 功能 | 怎么实现 |
|---|---|
| **免手机拍题** | 按眼镜 AI 键：照片走蓝牙直传 → 发给 AI → 答案通过眼镜读出来。手机锁屏也能用（蓝牙后台模式 + 状态恢复）。 |
| **语音提问** | 先说眼镜自带的唤醒词（或做 AI 手势），App 通过**蓝牙接收眼镜麦克风**（Opus），然后说「这道题 / 翻译 / 看看」或直接提问。关键词、提示词都能改。 |
| **蓝牙极速照片** | 协商最大包长，用无响应写入，并显示传输速度。 |
| **视频空闲自动同步** | 一段时间没操作时，自动切到本地网络（眼镜连 iPhone 个人热点）。支持并行下载、断点续传、重试、跳过已下载。 |
| **个人信息与音色** | 资料和常用词会写进提示词，也会交给语音识别；个人音色在手机上算声纹，可以设置「只回答我的声音」。 |
| **AI 厂商** | Claude（默认），以及 DeepSeek、通义千问、Kimi、智谱、豆包、硅基流动、OpenAI、Gemini、OpenRouter 和自建服务器。每家的 Key 分开保存在钥匙串里。 |
| 录音 / 笔记 | 课堂录音在手机上转写，可选 AI 总结。 |
| 日志页 | 出错时一键复制，方便排查。 |

## 安装（不需要 Mac）

1. 推送代码后，GitHub → Actions → 最新一次运行 → Artifacts → 下载 `Lunoscyan-ipa`，解压得到 `Lunoscyan.ipa`。
2. 在 Windows 上用 Sideloadly 拖入 ipa，填免费 Apple ID 安装。7 天后需要重装。
3. iPhone：设置 → 通用 → VPN与设备管理 → 信任；第一次安装还要打开 设置 → 隐私与安全性 → 开发者模式。
4. 打开 App → 眼镜 → 扫描连接。先关掉官方 App，避免抢蓝牙。
5. 设置 → AI：选厂商，填 Key，点「测试连接」。
6. 设置 → 传输：填个人热点名称和密码（同步视频时用）。

## 自建服务器（以后连你自己的机器）

AI 选「自建服务器」，地址填 `http://你的机器IP:端口/ask`，Key 会作为 `Authorization: Bearer` 发送。

请求（POST JSON）：
```json
{"system": "...", "model": "...", "messages": [{"role": "user", "text": "...", "image_base64": "可选"}]}
```
返回 `{"text": "答案"}`，或直接返回纯文本。

## 已知限制

- Claude App 的订阅账户不能给第三方 App 用。这里用的是 API Key，按量计费。
- iOS 不允许 App 给微信提供虚拟摄像头，所以没法在微信视频里直接用眼镜画面。
- 用免费签名时，App 无法自动加入眼镜热点，所以默认让眼镜连 iPhone 的个人热点。
- 声纹是简易算法（MFCC），门槛需要自己在设置里调。

## 远程配置（不用重装就能改）

改仓库里的 `config/remote.json`，App 打开或回到前台时自动拉取（GitHub 缓存约 5 分钟），没网时用本地缓存。

| 字段 | 作用 | 何时生效 |
|---|---|---|
| `ui.tabs` | 底栏显示哪些页、顺序：`glasses` `assistant` `media` `recordings` `settings`（设置页总会保留） | 立即 |
| `ui.showTabLabels` / `ui.glass` / `ui.accent` | 底栏文字、液态玻璃、主题色 | 立即 |
| `notice` | 首页公告，空字符串隐藏 | 立即 |
| `update` | `build` 大于 App 的构建号（= Actions 运行编号）时提示更新 | 立即 |
| `presets` | 追加 AI 厂商：`{name, provider: openai/anthropic/custom, baseURL, model, visionModel, note}` | 立即 |
| `settings` | 任意设置项（键名同 设置 → 备份 导出的 JSON） | `version` 变大时应用一次 |
| `commands` | 替换语音指令：`{name, keywords, takesPhoto, prompt, enabled}` | `version` 变大时应用一次 |

仓库是公开的：**不要放 API Key 或密码**。
