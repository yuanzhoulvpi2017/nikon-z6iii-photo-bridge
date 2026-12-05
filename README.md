# 影桥

影桥是面向 Nikon Z6III 的原生 iPhone 和 iPad App，最低支持 iOS 17 和 iPadOS 17。连接页使用 ImageCaptureCore 查找 USB 相机，图库显示相机卡内的 JPEG、HEIF（含 `.HIF`）和 NEF。可以选择单张或多张照片，查看导入进度与逐张结果。

## 打开与编译

在仓库目录中打开 Xcode 工程文件。

```sh
open PhotoBridge.xcodeproj
```

无签名编译可使用以下命令。安装到 iPhone 时，在 Xcode 的 **Signing & Capabilities** 为 `PhotoBridge` 目标选择你的开发团队。

```sh
xcodebuild -project PhotoBridge.xcodeproj -scheme PhotoBridge \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## 原图保存位置

导入时会将原图添加到 iPhone 的系统「照片」，同时在影桥的「已导入」和「文件 → 我的 iPhone → 影桥 → Imports」保留原文件。影桥核对相机报告的大小后保存，遇到同名文件会附加序号。若照片权限或格式导致系统「照片」无法接收，导入结果会显示原因，影桥里的原文件可以继续预览和分享。

## 大卡读取与相机控制

启动、插线和重连时只识别 USB 相机。点击「图库 → 读取存储卡」或「控制 → 读取相机状态」才打开会话。打开会话后，ImageCaptureCore 可能需要读取机身的存储目录。影桥只在图库可见时整理照片，按需加载可见缩略图。图库可组合按拍摄日期和 JPEG、HEIF、NEF 筛选。

首次在「控制」中点击「读取相机状态」，按系统提示授权。影桥根据相机返回的命令和参数描述决定哪些操作可用，参数写入后会重新读取机身状态。在「设置 → 控制界面」可选 UI1 卡片台或 UI2 弧形取景。UI2 的弧线直接显示在取景画面上，沿弧线滑动，松手后写入机身，几秒无操作时自动收起。取景菜单可在「铺满取景区」和「完整画面」之间切换。

## 拍摄位置同步

在「设置 → 拍摄位置同步」搜索并选择相机蓝牙。在机身「网络菜单 → 连接至智能设备 → 配对（蓝牙）→ 开始配对」操作并确认配对码。蓝牙就绪后开启「发送拍摄位置」，并允许使用 App 时访问精确位置。影桥在前台通过蓝牙发送近期定位，通过 USB 控制相机。需在新拍照片的「位置数据」中检查相机是否记录了定位。

## 代码结构

- `PhotoBridge/Camera/` 负责 USB 发现、会话、卡内目录、缩略图和下载。
- `PhotoBridge/BridgeModel.swift` 协调相机、选片和批量导入进度。
- `PhotoBridge/Import/` 负责检查并保存原文件，以及读取导入目录。
- `PhotoBridge/Views/` 按连接、图库、已导入和预览拆分 SwiftUI 页面。

## Z6III 真机验收

1. 在同一台带 USB-C 的 iPhone 上运行影桥。先装好 App，再将 iPhone 的 USB-C 端口让给相机。
2. 确认 Z6III 卡内有至少一张 JPEG。设置「网络菜单 → USB → MTP/PTP」，用 USB-C 数据线接上相机和已解锁的 iPhone。出现权限提示时允许访问。
3. 确认连接页显示相机型号及「已识别相机」，进入「图库」点击「读取存储卡」，确认卡内文件名和缩略图可见。
4. 选中一张 JPEG 并导入。检查系统「照片」里是否新增了这张照片，在影桥的「已导入」打开原文件。若可读取卡内同一文件，可比对两端的 SHA-256。
5. 拔下并重新插入 USB-C 数据线，确认能再次浏览。JPEG 通过后，继续验证多张导入、HEIF 和 NEF，分别记录传输和预览结果。首次验证 NEF 建议选择机身的无损压缩 RAW，便于在 iOS 18 上验证预览。 [Apple 的 iOS 18 RAW 支持说明](https://support.apple.com/en-ie/120534)

尼康把 MTP/PTP 列为电脑和 Android 的 USB 模式，并把机身的「iPhone」模式用于 NX MobileAir。影桥使用 MTP/PTP 的可用性需要上面的真机验收。若影桥未识别到相机，可用同一台 iPhone 的系统「照片」和同一条线核查 PTP 导入入口。 [尼康 Z6III USB 手册](https://onlinemanual.nikonimglib.com/z6III/zh-cn-prc/nwm_usb_data_connection_376.html) [Apple 的 iPhone 导入指南](https://support.apple.com/zh-cn/guide/iphone/iph480caa1f3/ios)
