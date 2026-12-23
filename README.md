# unipus-auto

用 Chrome DevTools Protocol 驱动一个已登录的浏览器，把 U校园（Unipus / U校园 5.0 AI 版）课程里每个 required 学习单元（叶子）按 **1× 真实播放** 补到目标秒数（默认 1220 秒）。

平时大家管这个叫刷课、刷时长、刷网课、挂机——本质都是把「播放」这件事交给脚本按真实速度走完。

单文件、零第三方依赖，Windows PowerShell 5.1+ 或 PowerShell 7 直接跑。

## 快速上手

先决条件：Chrome 用固定配置目录 + 调试端口启动（参数见 [前置条件](#前置条件)），并且已登录 U校园。

```powershell
# 1. 下载：仓库根目录的 unipus-auto.ps1，或 release 附件
# 2. 自检：端口通不通、标签在不在课程页
.\unipus-auto.ps1 doctor

# 3. 看缺口：三门课各差多少分钟
.\unipus-auto.ps1 check

# 4. 开跑：1× 播放补时长，到点自己收工
.\unipus-auto.ps1 run -MaxMinutes 180
```

`check` 打出 `总缺口 0m` 就是全好了。

> 每一步的完整说明、输出样例、账本判读和九种故障的处理方式，都在 **[docs/教程.md](docs/教程.md)**；没账号想先验证能不能跑通，用 [本地验证](#本地验证) 那节的仿真后端。

## 目录

- [快速上手](#快速上手)
- [它做什么](#它做什么)
- [为什么必须走 AI 版实例](#为什么必须走-ai-版实例)
- [图形界面（不需要命令行）](#图形界面不需要命令行)
- [用法](#用法)
- [前置条件](#前置条件)
- [日志与账本](#日志与账本)
- [本地验证](#本地验证)
- [已知边界](#已知边界)

## 它做什么

1. 在页面内直接调 `learningDetail/studyRecord` 两个接口，递归取所有 `required` 叶子，算出每个单元还差多少秒。
2. 挑缺口最大优先的顺序，整页加载对应的课件 URL（含实例 ID），`Page.bringToFront` 后播放。
3. 每隔一段时间复核账本：达标就换下一个叶子；音频播完但没到目标，就重开同一个叶子继续。
4. 全程 `playbackRate = 1`，不改课程内容、不提交作业答案。

## 为什么必须走 AI 版实例

同一门课在 U校园里可能挂着两套课件实例（旧课件包 + AI 版 `uai.unipus.cn` 加载的实例）。实测：旧实例播放不触发计时上报，账本不动；换成 AI 版实例后 1:1 入账。所以脚本里每门课的 `Pkg` 是实例 ID，不是课程 ID：

| 字段 | 含义 |
|---|---|
| `courseResourceId` | 课程 ID，URL 查询参数 |
| `pkg` | 实例 ID，URL hash 里的 `course-v2:<pkg>` |

## 图形界面（不需要命令行）

不想开 PowerShell 就用这个：从 [Releases](../../releases) 下载 `UnipusAuto.exe`，双击运行。

- 单文件自包含，63 MB，**不用另装 .NET**，Windows 10/11 x64 直接跑
- 左侧选课程、填目标秒数/端口/最长运行时间；右侧是滚动日志；底部五个按钮：自检 / 查缺口 / 开始补时长 / 停止 / 保存日志
- 右上角常驻状态灯：`端口 9222 已连接 · 页面 2 个`（红字就是没连上）
- 一键「启动 Chrome（防节流参数）」—— 自动带齐第二节那九条参数，省得手打
- 内置脚本启动时自动释放到 `%LOCALAPPDATA%\unipus-auto\unipus-auto.ps1`，想用改过的版本点「选择运行脚本…」换

界面本质上是个壳：它调用的还是同一个 `unipus-auto.ps1`，所以命令行能做的它都能做，日志和命令行输出一字不差。源码在 [`gui/`](gui/)，自己编译：

```bash
cd gui
dotnet publish -c Release -r win-x64 --self-contained true \
  -p:PublishSingleFile=true -p:EnableCompressionInSingleFile=true -o publish
```

## 用法

```powershell
.\unipus-auto.ps1 doctor    # 环境自检：调试端口、Chrome、标签页、计划任务
.\unipus-auto.ps1 login     # SSO 重登（复用 runner8.ps1 里的登录段，不落明文密码）
.\unipus-auto.ps1 check     # 三门课缺口报表，追加写 credit.csv
.\unipus-auto.ps1 run       # 自动补时长，直到全部达标或超时
.\unipus-auto.ps1 keep      # 保活一次，给计划任务每 5 分钟调一次
```

常用参数：

```
-Course vls1        只处理一门（rw1 / vls1 / vls2）
-Target 1220        达标阈值（秒）
-Port 9222          DevTools 端口
-MaxMinutes 180     run 的最长运行时间，0 = 不限
-ApiBase  / -PageBase   接口与课件页基址（默认官方域名，调试时指向本地仿真）
-NoLaunch           端口没起来时不自动拉 Chrome
```

## 前置条件

Chrome 用固定配置目录 + 调试端口启动，防节流 flag 不能省（少了这些，切到后台标签后计时会停）：

```bat
chrome.exe ^
  --user-data-dir=C:\u5auto ^
  --remote-debugging-port=9222 ^
  --autoplay-policy=no-user-gesture-required ^
  --disable-background-timer-throttling ^
  --disable-backgrounding-occluded-windows ^
  --disable-renderer-backgrounding ^
  --disable-background-media-suspend ^
  --disable-features=CalculateNativeWinOcclusion,IntensiveWakeUpThrottling ^
  --no-first-run --no-default-browser-check
```

计划任务示例：

```bat
schtasks /Create /TN UnipusKeep  /SC MINUTE /MO 5  /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\path\unipus-auto.ps1 keep"
schtasks /Create /TN UnipusCheck /SC MINUTE /MO 20 /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\path\unipus-auto.ps1 check"
```

## 日志与账本

- `auto.log`：每一步动作，含缺口、叶子、账本秒数
- `credit.csv`：`时间,读写1,视听说1,视听说2,总缺口`，`check` 每次追加一行，能直接看出「涨了 / 不动 / 冻结」

## 本地验证

仓库自带一个仿真后端，不需要真实账号就能跑通整条链路（Linux 上用 `pwsh` + `chromium` 即可）：

```bash
python3 demo/mock_unipus.py &                       # 127.0.0.1:8099
chromium --headless=new --no-sandbox --remote-debugging-port=9222 \
         --user-data-dir=/tmp/u5demo \
         --autoplay-policy=no-user-gesture-required --mute-audio about:blank &

pwsh ./unipus-auto.ps1 check -Target 60 -ApiBase http://127.0.0.1:8099 -PageBase http://127.0.0.1:8099 -NoLaunch
pwsh ./unipus-auto.ps1 run   -Target 60 -MaxMinutes 4 -ApiBase http://127.0.0.1:8099 -PageBase http://127.0.0.1:8099 -NoLaunch -Course vls1
```

仿真页每播放满 1 秒才回一次 tick，所以账本上的秒数就是真实播放时长——音频不动，数字不动。

![demo](demo/player.png)

## 已知边界

- 登录段从 `runner8.ps1` 的 `$loginJs` 抽取，仓库里不含账号密码；没有该文件时退回同目录 `_login.js`。
- 叶子跳转依赖接口返回的 `node.path`；某门课该字段为空时会直接停，不会猜路径。
- 只在 Windows + Chrome 上验证过真实站点；Linux 只在仿真后端上验证。
