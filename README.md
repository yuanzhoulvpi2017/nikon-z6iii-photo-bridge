# 影桥 · PhotoBridge

影桥是一款面向 Nikon Z6III 的原生 iPhone 和 iPad App。用 USB-C 数据线直连相机，即可挑选并导入最近拍摄的原图，也可以在手机上取景、调整拍摄参数和控制录像。需要为新照片记录拍摄地点时，可以通过蓝牙把设备位置发送给相机。

## 设备要求

- **相机**使用 Nikon Z6III，准备一张含 JPEG 照片的存储卡，便于第一次验证导入。
- **移动设备**使用带 USB-C 接口的 iPhone 或 iPad，运行 iOS 17 或 iPadOS 17 及以上版本。
- **连接线**使用支持数据传输的 USB-C 对 USB-C 线。
- **从源码安装**需要一台 Mac，以及带 iOS 26 或更新 SDK 的 Xcode。工程使用系统框架，无需安装第三方依赖。[Xcode 26 SDK 说明](https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes)

USB 相机连接、遥控、录像和蓝牙定位需要在实际设备上验证。可用的控制项目取决于机身固件、拍摄模式和相机报告的能力。

## 从源码安装

下载或克隆仓库，进入仓库根目录，打开 Xcode 工程。

```sh
open PhotoBridge.xcodeproj
```

1. 在 Xcode 的 **Settings → Apple Accounts** 登录 Apple 账户。
2. 在仓库根目录创建 `Signing.local.xcconfig`，填入你的开发团队 ID 和该团队可用的 Bundle ID。Git 会忽略这个本机配置，Debug 和 Release 都会读取它。

   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   PRODUCT_BUNDLE_IDENTIFIER = com.example.photobridge
   ```

   Team ID 可在 Apple Developer 账户的会员详情中查看。使用个人团队时，可在 Xcode 的 **Apple Accounts → Manage Certificates** 创建或查看 Apple Development 证书，再到「钥匙串访问」查看该证书主体的「组织单位」（OU）。[Team ID 说明](https://developer.apple.com/help/glossary/team-id) · [证书字段说明](https://developer.apple.com/documentation/technotes/tn3161-inside-code-signing-certificates/)
3. 把 iPhone 或 iPad 连到 Mac，解锁设备并按提示信任电脑。首次运行开发版时，按系统提示开启「设置 → 隐私与安全性 → 开发者模式」。[开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
4. 在 Xcode 顶部选择 `PhotoBridge` 方案和刚连接的真机，点 **Run**。安装成功后，断开设备与 Mac 的连接。[Apple 真机运行指南](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)

只检查能否编译时，在仓库根目录执行无签名构建命令。

```sh
xcodebuild -project PhotoBridge.xcodeproj -scheme PhotoBridge \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## 首次连接并导入照片

1. 在 Z6III 上打开「网络菜单 → USB」，选择 **MTP/PTP**。
2. 给相机开机，用数据线连到已解锁的 iPhone 或 iPad，打开影桥。出现 USB 相机访问提示时，允许访问。
3. 打开「图库」，点「查看最近 10 张」，等 iOS 读取相机目录。存储卡文件较多时，这一步可能需要一些时间。
4. 点「选择」，勾选一张 JPEG，再点「导入」。想同时存入系统「照片」时，按提示允许影桥添加照片。
5. 在图库右上角打开「已导入」，查看导入结果并打开原文件。原文件也可从「文件 → 浏览 → 我的 iPhone／我的 iPad → 影桥 → Imports」访问。

「MTP/PTP」是影桥使用的 USB 模式。尼康手册中的「iPhone」模式用于尼康影速传（NX MobileAir），开启时会停用机身网络功能。[尼康 Z6III USB 手册](https://onlinemanual.nikonimglib.com/z6III/zh-cn-prc/nwm_usb_data_connection_376.html)

### 图库范围与原图保存

- 图库最多显示最近 **10 个可导入的文件**，支持 JPEG（`.jpg`、`.jpeg`）、HEIF（`.hif`、`.heif`、`.heic`）和 Nikon RAW（`.nef`）。以 RAW＋JPEG 拍摄时，两个文件分别计数。日期和格式筛选只作用于当前这批文件。
- 点照片可预览缩略图，捏合可调整网格密度。进入「选择」后，可以逐张勾选，也可以从一张照片上横向起滑，再拖动批量选中或取消。
- 影桥先保存原图。相机提供文件大小时，影桥会核对下载大小。同名文件会加编号，相机卡上的原件会保留。
- 原图保存成功后，影桥再尝试添加到系统「照片」。权限不足或系统无法识别格式时，原图仍可从「已导入」分享，失败原因会显示在逐张结果中。预览取决于当前系统支持的格式。

## 拍摄与有线监看

### 拍照和实时取景

在「拍摄」页点「准备拍摄」，等待机身就绪。可用时，点「开始取景」查看实时画面，用 **AF-ON** 自动对焦，调整相机开放的参数，或用底栏快门拍照。设置定时后，再点快门可取消倒计时。「我的 → 拍摄布局」可在卡片和弧形取景之间切换。

### 视频监看和录像

1. 保持 USB 连接，在机身切到视频档。准备拍摄后，从页面顶部进入「监视器」。
2. 横屏使用底栏工具，包括亮度波形和直方图、假色、斑马纹、峰值对焦、构图参考和 2 倍中心放大。点「LUT → 导入」可从「文件」选取 `.cube` 格式的 3D LUT。
3. 用监视器的录像按钮开始或停止录像。视频由相机写入存储卡，等机身写卡灯熄灭后再拔线。
4. 顶部「全屏取景」可按原比例显示 USB 取景画面。轻点画面可呼出切换栏，切回「监视器」可继续使用辅助工具。

曝光辅助分析的是相机传来的 JPEG 取景帧。施加 LUT 后，可在 LUT 菜单中选择用调色前或调色后的预览亮度计算。LUT 只影响设备上的预览。尼康提供适用于 N-Log／Rec.2020 输入的 Rec.709 转换 LUT 和 RED 创意 LUT。[尼康 N-Log LUT 下载](https://downloadcenter.nikonimglib.com/zh-cn/download/sw/258.html)

## 拍摄位置同步

1. 在影桥打开「我的 → 拍摄位置同步」，开启「发送拍摄位置」。
2. 在机身打开「网络菜单 → 连接至智能设备 → 配对（蓝牙）→ 开始配对」。回到影桥，点「搜索蓝牙相机」，选中相机并按提示确认配对码。
3. 允许影桥在使用期间访问位置，并开启「精确位置」。让影桥保持在前台，等到出现「相机蓝牙已确认写入」，再拍一张新照片，在机身的「位置数据」中确认是否记录了定位。

蓝牙用于发送位置。相机控制和原图导入使用 USB。若接线时机身的蓝牙选项不可用，可以先拔线完成配对，再接回 USB。

## 常见问题

| 现象 | 排查方法 |
| --- | --- |
| 找不到相机 | 确认机身开机并设为 MTP/PTP、iPhone 或 iPad 已解锁、线材支持数据。可在「我的 → 相机连接」重连，也可用同一根线检查系统「照片」能否识别相机。[Apple 相机导入说明](https://support.apple.com/zh-cn/guide/iphone/iph480caa1f3/26/ios/26) |
| 识别成功，但图库还在加载 | 等待 iOS 读完目录。可在图库或「我的 → 相机连接」查看读取进度。 |
| 「照片」里没有导入的文件 | 先打开「已导入」查看原图和逐张结果。如果提示权限不足，可在「我的 → 系统照片权限」打开系统设置。 |
| NEF 已导入，但无法预览 | 可从「已导入」分享原文件。预览取决于 iOS/iPadOS 对相机型号和 RAW 压缩方式的支持。[Apple 的 iOS 18 RAW 支持说明](https://support.apple.com/en-gb/120534) |

## Z6III 真机验收

- 按首次连接流程导入一张 JPEG，检查系统「照片」和「已导入」。如果也能读取存储卡上的原件，可比对两个文件的 SHA-256。
- 拔插 USB 后再次打开图库，检查最近照片、缩略图和选片。接着分批验证多张导入、HEIF 和 NEF 的保存及预览结果。
- 分别尝试触发快门、开始与停止录像、为新照片写入拍摄位置。在反馈中注明机身固件、iOS/iPadOS 版本和失败的操作步骤。

## 代码结构

| 路径 | 职责 |
| --- | --- |
| [`PhotoBridge/Camera/`](PhotoBridge/Camera/) | USB 相机发现、PTP 会话、目录、下载、拍摄控制和蓝牙定位 |
| [`PhotoBridge/Import/`](PhotoBridge/Import/) | 校验并保存原图、写入系统「照片」 |
| [`PhotoBridge/Views/`](PhotoBridge/Views/) | SwiftUI 拍摄、图库、预览、监看和设置界面 |
| [`PhotoBridge/BridgeModel.swift`](PhotoBridge/BridgeModel.swift) | 协调相机状态、选片和批量导入 |
