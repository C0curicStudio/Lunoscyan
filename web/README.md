# 网页模块

这个文件夹里的网页会被 App 下载到手机上运行，改完推到 GitHub，App 打开或回到前台就会更新（GitHub 缓存约 5 分钟）。没网时用缓存。

## 加一个模块

1. 新建文件夹，比如 `web/timer/`，放 `index.html`（可以再放 js、css、图片）。
2. 在 `manifest.json` 的 `modules` 里加一项：

```json
{ "id": "timer", "title": "番茄钟", "icon": "timer", "entry": "timer/index.html",
  "files": ["timer/index.html", "timer/app.js"], "tab": false }
```

- `icon`：SF Symbols 名字。
- `files`：所有要下载的文件，相对路径可以互相引用。
- 想放到底栏：在 `config/remote.json` 的 `ui.tabs` 里加 `"web:timer"`。
- 每次改完把 `version` 加 1（不加也会更新，加了方便看）。

## `window.luno` 接口

每个调用都返回 Promise，失败时抛出中文错误。

| 调用 | 作用 |
|---|---|
| `luno.ai.ask(text, {capture, image, mediaId, system, history, stream, requestId, speak, prep})` | 用当前选的厂商/模型提问，返回答案文本。`capture:true` 先用眼镜拍照；`image` 传 base64；`stream:true` 时通过 `luno.on('ai.delta')` 收到逐字输出 |
| `luno.ai.chat(text, {capture})` | 发到「助手」对话里（有历史、按设置朗读） |
| `luno.ai.models()` | 当前厂商、模型、可选预设 |
| `luno.glasses.status()` | `{ready, battery, charging, counts, model, …}` |
| `luno.glasses.capture()` | 蓝牙拍照，返回 `{base64, bytes}` |
| `luno.glasses.video()` / `audio()` | 开始/停止录像、录音 |
| `luno.glasses.sync()` | 立即用本地网络同步 |
| `luno.voice.speak(text)` / `stop()` / `listen({maxSeconds, glasses})` | 朗读、停止、听写 |
| `luno.media.list(kind)` | 媒体列表；图片可直接 `<img src="lunomedia://m/文件名">` |
| `luno.media.read(id)` / `save(base64, kind, name)` / `enhance(id, "auto"\|"homework")` / `remove(id)` | 读、存、增强、删 |
| `luno.notes.add(title, body, tags)` / `list()` | 笔记 |
| `luno.store.get(key)` / `set(key, value)` | 模块自己的存储（JSON） |
| `luno.settings.get(key)` / `set(key, value)` | 读改 App 设置（不含密钥） |
| `luno.haptic("light"\|"heavy"\|"success"\|"error")` | 震动 |
| `luno.open(url)` / `share(text)` / `log(msg)` | 打开链接、分享、写日志 |
| `luno.on(event, cb)` | 事件：`status` `wake` `glassesPhoto` `media` `ai.delta` |
| `luno.theme` | `{accent, scheme, glass}`；CSS 变量 `--luno-accent` |

页面背景是透明的，用 `backdrop-filter` 就能做出玻璃效果。`alert` / `confirm` / `prompt` 会弹原生对话框。

调试：设置 → 远程配置 → 打开「允许 Safari 网页检查器调试」，Mac 上用 Safari 开发菜单连接。

**注意**：模块能用你的 AI Key 发请求（读不到 Key 本身），只放你自己写的代码。
