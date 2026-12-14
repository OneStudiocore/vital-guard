# vital-guard

Three-device night watch for your own body: an Apple Watch collects, an iPhone judges and raises the alarm, a Mac displays and analyses. Built for the case where you are ill, sleeping alone, and want something that actually wakes you up.

**What it watches:** body temperature, heart rate, blood oxygen — plus cough and nose-blowing counts picked up from the watch microphone, so someone in another room can tell how the night went.

Everything runs on your own devices. No account, no cloud, no analytics. The only network traffic is HTTP on your local Wi-Fi.

---

## 三端守夜

### 1. 腕上守夜 · `watch/`

Apple Watch Series 11（watchOS 27+）上的采集端，App 名「腕上守夜」。

- 持续读取手腕皮温、心率、血氧，组成一包 JSON
- 双通道投递：优先 HTTP POST 到 Mac；同时用 Bonjour 发现同一 Wi-Fi 下的 iPhone，直接一条 TCP 一行 JSON 推过去
- 离线不丢：队列最多缓存 120 包，等网络回来再补发
- 内置麦克风监听：按电平阈值判定事件，时长 < 0.7 秒算一次咳嗽，更长算一次擤鼻涕；音频只在本地处理，不保存、不上传
- 越线时本机蜂鸣 + 震动，同时通知 iPhone

`WKWatchOnly` + `WKBackgroundModes=workout-processing`，靠体能训练会话拿到后台运行权限，整夜不掉。

### 2. 体温桥 · `iphone/`

iPhone 上的接收、判定与报警端，App 名「体温桥」。

- 局域网直收优先：监听 TCP 8790，广播 `_vitalsync._tcp`，手表连上就直接收包，20 秒新鲜期内不再问 Mac
- 局域网不可用时兜底：每 3 秒 `GET /latest` 从 Mac 取快照
- HealthKit 兜底：手表手动测的血氧、心电图、心率会写进健康库，观察者捕获后一并纳入判定
- 两级判定：体温走融合模型（手腕皮温 + 个人偏移 + 环境温度 + 心率基线），心率 / 血氧走硬阈值（≥130 或 <45 bpm、SpO₂ ≤90% 直接报）
- 三层报警：系统闹钟（AlarmKit，锁屏和静音都响）→ 连排本地通知 → App 内循环铃声 + 反复震动
- 打开即自动开始守夜，配合 `UIBackgroundModes=audio` 的后台音频保活，锁屏后轮询与报警都不会被系统掐掉
- 自己也能把读数转发给 Mac，两端各做一次 AI 分析

### 3. 夜间守护 · `mac/`

Mac 上的显示与分析端，App 名「夜间守护」，纯 Swift 手写 HTTP 服务 + SwiftUI 面板。

- 端口 8787（占用则退到 8788），同时监听 `0.0.0.0` 与 mDNS `*.local`
- `GET /` 内网网页面板，样式与 iPhone App 一致，三选项卡：守夜 / 声音 / 记录，2 秒轮询 `/latest`
- 体温校准：20 分钟内手量值优先，否则用手腕皮温 + 学出来的个人偏移；偏置钳在 −0.5…2.5℃，跨次累积，界面上直接写清「手腕 36.2 + 1.3 = 37.5℃（第 N 次）」
- 今晚的声音：咳嗽 / 擤鼻涕累计次数与最近一次事件
- AI 分析走本地 Ollama（`gemma4:e2b` → `qwen2.5:0.5b` → `deepseek-r1:1.5b`），`think: false`

## HTTP 接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/` | 内网网页面板 |
| GET | `/health` | 存活检查 |
| GET / POST | `/vitals` | 上报读数，query 或 JSON。支持 `hr` `spo2` `wabs` `wdev` `temp` `amb` `cough` `nose` `evt` |
| GET | `/latest` | 最新快照，供 iPhone 轮询 |
| POST | `/analyze` | 拿当前读数让本地模型做一次分析 |

`/vitals` 还支持一个 `only=<设备号>` 参数：把这一包只发给指定设备，用来单独测试某一台手机的报警，不影响全局读数。

## 编译

**Mac**

```bash
cd mac
./build.sh          # 产物在 build/夜间守护.app
```

**iPhone / Apple Watch**

```bash
open iphone/HealthBridge/HealthBridge.xcodeproj
open watch/WristGuard/WristGuard.xcodeproj
```

两个工程都是自动签名，真机运行需要改掉 `PRODUCT_BUNDLE_IDENTIFIER` 并选自己的 Team。免费个人证书七天到期，到期重签重装即可。

Mac 端要放行本地网络与通知权限；iPhone 端首次启动会依次申请健康数据、通知、闹钟三项权限，三项都同意才能锁屏叫醒。

## 已知边界

- WatchConnectivity 无法跨 bundle 配对（手表 App 与手机 App 是两个 bundle），所以手表到手机走局域网或经 Mac 中转
- 第三方 App 读不到 Apple Watch 的传感器原始数据，只能读 HealthKit 里已有的样本
- 免费证书七天后失效；App Store 发布需要付费开发者账号

## License

MIT
