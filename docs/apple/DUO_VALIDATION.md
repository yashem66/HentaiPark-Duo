# HentaiPark-Duo 的 Xcode 验收手册

开发顺序与各阶段的完成条件见 [iPhone Duo 适配计划](DUO_PLAN.md)。

在同一次运行中，从外屏进入内屏，经过折叠、分屏或键盘变化后，用户应能继续原任务并返回。设计依据见 [iOS 设计准则](../design/IOS.md)，工程构建见[开发说明](../DEVELOPMENT.md)。以下是复现和验收方案。未附实际运行证据的项目均为待验证。

## 当前适配范围

在 iOS 17 及以上，四个标签各自持有路由。发现页的聚合搜索和分类搜索由 `NavigationSplitView` 管理结果与详情，普通下钻采用 `NavigationStack`。收藏、下载和我的沿用各自的列表与细节页面，由系统折叠分栏。iOS 15、16 及 macOS 保留原导航容器。站点内搜索、从其他页面打开的二级搜索和阅读器不套用发现页的分栏。

选择结果按站点与作品身份区分。改变窗口宽度或暂时切换标签要保留同一批检索结果和分页游标。显式返回、重新提交、切换无痕模式、改变范围及使旧结果失效的可见性或账号变更要分别检查。重开已退出的详情允许重新请求该作品。搜索栏保留显式提交，键盘的「完成」仅收起键盘。iOS 26 起在支持的 SDK 下使用系统玻璃主按钮，旧系统使用标准强调按钮。

验收 D01 时先在离线演示数据中确认只有演示站点，再输入关键词。选择中部相邻两项，核对选中标记、详情身份、同一项返回前后的屏幕位置、分类选择及请求次数。另核对切回发现后重新打开同一项不会停在加载状态。D02 用窄屏大字检查键盘、工具栏与站点弹层。D03 让第一批响应晚于第二批。D08 切换无痕模式，确认隐藏标签的旧草稿已清除。各项仍需按照下文完整场景另测其余分支。

## 原版对照

基线为 `platform/iphone-duo` 分支的 `9a4bc37`，核对日期为 2026-12-16。以下结论来自源码，风险需在设备上复现。

| 检查点 | 已有基础和可复查的位置 | 优先验证的风险 |
| --- | --- | --- |
| 根导航 | [ParkApp.swift](../../clients/apple/App/ParkApp.swift) 的 `fitsColumns`、`compact` 和 `choose`。已有四项 `TabView`，宽布局受 `.pad` 和 740/1024 pt 门槛限制。紧凑布局由外层 `NavigationView` 和隐藏链接驱动，部分详情隐藏系统导航栏 | Duo 不进入现有 iPad 专用分栏。切换标签会清空共享 `destination`。验证折叠后当前详情、系统返回、列表定位和分栏选择 |
| 搜索 | [AggregateSearchPage.swift](../../clients/apple/App/AggregateSearchPage.swift) 的 `aggregate-keyword`、`aggregate-submit`、`aggregate-domain`。返回、输入和多个操作在自定义横排里 | 只有进入系统栏的项目才参与系统收纳。外屏横向开键盘和大字时核对输入、范围与取消 |
| 漫画 | [ParkApp.swift](../../clients/apple/App/ParkApp.swift) 的 `reading-canvas` 把双页各分一半宽，`reader-progress` 管理拖动 | 半开时检查两页内侧、页码和拖动柄。双页翻回单页后原始页不变，不能重复写历史 |
| 小说 | [NovelReader.swift](../../clients/apple/App/NovelReader.swift) 已跟踪视口和 `sourcePosition`。[NovelScrollView.swift](../../clients/apple/App/NovelScrollView.swift) 的亮度路径引用 `UIScreen.main` | 调整字号、换屏、切后台后按同一文字定位，核对亮度恢复和场景归属 |
| 媒体 | [MovieReader.swift](../../clients/apple/App/MovieReader.swift) 使用 `VideoPlayer`，也有网页播放路径。检查 `playback.close()` 和 `deck.reset()` 所在的消失回调 | 重组视图可能触发清理。检验同一媒体继续、暂停不误播、退出后真正停止，不能用截图替代播放断言 |
| 主题与辅助功能 | [ParkDesignSystem.swift](../../clients/apple/App/ParkDesignSystem.swift) 已有自定义调色板、触觉、骨架和减弱动态效果处理。`ParkFilterPill` 为单行，最小视觉高度 34 pt | 检查实际命中区、长译文、系统高对比度及玻璃背后的明暗变化。没有手写 `glassEffect` 不能证明系统玻璃缺失 |
| 场景与保护 | [ParkApp.swift](../../clients/apple/App/ParkApp.swift) 已处理 `WindowGroup`、`scenePhase`、`privacyObscured`、通知和下载 | 同窗口重排不等于离开。核实失活后弹层、快照和辅助功能树的遮罩，恢复后不能跳错详情或重复触发通知 |

### 工具链与兼容性

[Park.xcconfig](../../clients/apple/Park.xcconfig) 当前为 iOS 15、macOS 12，设备族为 iPhone 与 iPad。保留最低部署版本是本轮建议。分别核对**编译所用 SDK、运行系统、最低部署版本**，不能由其中一个推断另外两个。

| 层次 | 选择和兼容策略 |
| --- | --- |
| 编译 SDK | [Apple 的 SDK 对比](https://developer.apple.com/iphone-duo/prepare/)说明，iOS 26 及更早 SDK 在内屏兼容显示，27.0 SDK 仍预留状态区，27.1 及以上才启用全面铺展和新版竖栏。用 27.3 做本轮目标。CI 的 [macos-15 标签](../../.github/workflows/ios.yml) 本身不能证明 SDK 达标 |
| iOS 15 | 现有导航作为回退，保留相同任务和数据身份。旧 OS 验证用实际可用的运行时或兼容真机。没有设备就标未测 |
| iOS 16 起 | 优先迁移到 `NavigationStack` 与 `NavigationSplitView`。共用路由数据，分开处理容器。[迁移指南](https://developer.apple.com/documentation/swiftui/migrating-to-new-navigation-types) |
| iOS 26 起 | 标准系统组件与 `.glassEffect`、`GlassEffectContainer`、`safeAreaBar` 等。旧系统回退到标准控件和语义背景 |
| iOS 27.0 起 | `visibilityPriority`、`ToolbarOverflowMenu`、`topBarPinnedTrailing`、`presentationPlacement` 等。竖栏适配另需满足下一行 |
| iOS 27.1 起 | `toolbarVerticalEdge`、`toolbarVerticalCompressionBehavior`、`axisBehavior`、`toolbarVerticalBehavior`、`ArrangementView` 和 `reservedRegions`。以实际上下文和区域为准 |
| 测试工具 | [Xcode 27.3 发布说明](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes)列出 Duo 预览、预览变体选择和 `XCUIHinge`。UI 测试工具版本与 App 的最低系统版本独立 |

上表按 iOS 写，版本通过本机 SDK 声明交叉核对。Apple 端共享源码，iOS 专用符号先做 `#if os(iOS)` 隔离，再用 `if #available(iOS 27.1, *)` 等判断运行版本。旧 SDK 不认识新声明，仅做运行时判断仍可能编译失败。应明确开发和 CI 的 SDK，继续支持旧工具链时还要隔离新符号并实际编译各路径。

## 第一步，确认可以运行

在仓库根目录检查以下项目，任何一项不满足都要记录具体原因。命令中的 `DUO_UDID` 指本次选定的测试模拟器标识，取自目的地清单。不要自动选第一台已开机的设备。

```sh
xcode-select -p
xcodebuild -version
xcodebuild -checkFirstLaunchStatus
xcrun --sdk iphoneos --show-sdk-version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun simctl list runtimes
xcrun simctl list devices available
python3 -c 'import inspect,pathlib,sys; print(sys.version); assert "newline" in inspect.signature(pathlib.Path.write_text).parameters'
node --version
pnpm --version
rustup show active-toolchain
rustup target list --installed
```

1. 使用完整 Xcode，首次启动由使用者阅读并接受许可，完成平台组件安装。打开 Xcode → Open Developer Tool → Device Hub，或运行目标菜单中的 Manage Devices。侧栏「+」选择 Simulators，再选 iPhone Duo 与可用运行时。运行时缺失时从 Xcode 设置的 Components 安装。保留一台普通 iPhone 和一台 iPad 作为对照。[管理设备](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) · [命令行工具](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference)
2. 依照[项目构建工作流](../../.github/workflows/build.yml)准备 Node（[版本文件](../../clients/web/.nvmrc)）、pnpm 10.33.2、Rust stable 和 Python 3.10 或更高版本。[构建脚本](../../tools/build_apple_core.py)的 `Path.write_text(..., newline=...)` 在 Python 3.9 不可用。使用[资源脚本](../../clients/web/scripts/build-polyfills.mjs)需要安装 Web 工作区依赖。
3. 首次构建或 Rust、绑定、资源、版本发生变化时执行以下命令。生成器会构建五个 Rust 目标，核对绑定，生成 XCFramework、Swift 文件、版本和资源，在临时工程里验证 macOS、iOS 设备和模拟器 Debug 构建。它不启动 App。只改 SwiftUI 时直接在现有工程迭代，日常验收不需要打 IPA。

```sh
pnpm --dir clients/web install --frozen-lockfile
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios aarch64-apple-darwin x86_64-apple-darwin
python3 tools/build_apple_core.py
xcodebuild -project clients/apple/Park.xcodeproj -scheme HentaiPark -showdestinations
```

打开 [Park.xcodeproj](../../clients/apple/Park.xcodeproj)，选 `HentaiPark` → iPhone Duo 模拟器 → Product → Run（⌘R）。确认是这个工作区构建出的 App，能通过启动、首次提示和四个主入口。只用隔离的演示资料。真机原应用和本项目沿用同一个 Bundle ID，避免覆盖个人安装或存量数据。使用独立测试设备与合适的开发签名。

如果 Xcode 在 Apple 芯片上只为当前模拟器编译了 ParkCore，却又要求应用加载另一架构的模块，先检查实际运行目标与两端的编译架构。工程的 Debug 配置只对 `iphonesimulator` 设置 `ONLY_ACTIVE_ARCH = YES`，使应用与依赖采用相同的活动架构。不要在 Release 或真机目标上全局排除架构。

## 第二步，在 Xcode 看和操作

首次运行先用系统默认设置记录基线。尚无 UI 测试目标时，也可在 Device Hub 启动专用演示模拟器后，从命令行构建和启动当前工作区。只在专用模拟器安装，不对个人设备执行。以下示例在子 shell 中遇错即停。截图须在页面就绪后另行触发。

```sh
(
  set -e
  : "${DUO_UDID:?请先指定已启动的演示模拟器}"
  data="$PWD/test/duo/DerivedData"
  xcodebuild -project clients/apple/Park.xcodeproj -scheme HentaiPark \
    -configuration Debug -destination "platform=iOS Simulator,id=$DUO_UDID" \
    -derivedDataPath "$data" build
  app="$data/Build/Products/Debug-iphonesimulator/HentaiPark.app"
  xcrun simctl bootstatus "$DUO_UDID"
  xcrun simctl install "$DUO_UDID" "$app"
  xcrun simctl launch "$DUO_UDID" com.hentaipark.hentaiPark
)
```

首次启动成功只说明进程已创建。检查实际界面和可操作性。Duo 有多个显示屏，先用 `xcrun simctl help io` 检查当前参数。若未指定显示屏，按工具返回的清单选择当前亮起的屏幕。此次在 Xcode 27.3 上观察到外屏为 `1`、内屏为 `3`，换设备后重新核对。以下命令在页面就绪后使用，先将 `DUO_DISPLAY` 设为核对过的编号。

```sh
xcrun simctl io "${DUO_UDID:?请指定模拟器}" screenshot \
  --display="${DUO_DISPLAY:?请指定显示屏}" "test/duo/$(date +%Y%m%d-%H%M%S).png"
```

| 工具 | 具体操作 | 可以得出什么结论 |
| --- | --- | --- |
| Canvas | 给无网络依赖的页面添加 `#Preview` 和固定演示模型，Show Canvas → iPhone Duo，切换外屏、内屏和半开变体。对照明暗、默认及最大辅助字号、长标题、空态与失败态 | 快速判定布局、截断、颜色和缺少的操作。独立预览不能证明展开时保留状态 |
| Device Hub | 在同一次运行里点边框下方 Closed、Partially Open、Open。按住 Option 拖滑块连续折叠，正反向慢拖和快速往返各一次，再用 Controls → Rotate Left / Rotate Right 复查 | 核实系统栏落位、碰撞、跳动、选中及返回，检查中间角度而非只看端点 |
| 多任务 | 内屏横向从主屏幕指示条把应用拖至一侧，再换到另一侧。内屏竖向把演示画中画视频停靠上方。重复弹键盘、滚到底、打开 Sheet 和长按菜单 | 核实左右安全区、可用高度、菜单收纳、焦点和紧凑回退 |
| Xcode 调试 | 在问题姿态暂停，使用 Debug View Hierarchy 看容器、遮罩和命中区域。在路由选择、进度写入、播放器创建和销毁处设置断点，比较同一任务前后 | 定位是重建、异步回写、重复边距还是绘制遮挡。断点下的帧率不作为性能结论 |
| Device Hub 留证 | 在 Settings → Capture 选择本次 `test/duo/` 下的目录。Screenshot 留定帧，模拟器用 Record 或 Controls → Record Screen 录连续过程。捕获前仅保留可公开的演示数据 | 记录展开前、半开、展开后、合上返回四个状态。录屏若因换屏中断，分段并标缺口，补状态断言 |

操作依据见 [Canvas 预览](https://developer.apple.com/documentation/xcode/adding-previews-to-your-interface-files)、[Device Hub 手势与姿态](https://developer.apple.com/documentation/xcode/interacting-with-your-app-in-device-hub)、[截图与录制](https://developer.apple.com/documentation/xcode/capturing-screenshots-and-videos-from-devices) 和 [Duo 多任务演示](https://developer.apple.com/videos/play/tech-talks/111461/)。

**可选的 Codex 集成**。若需要在编辑器外直接调用 Xcode 工具，Apple 提供 [Xcode MCP](https://developer.apple.com/documentation/xcode/giving-external-agents-access-to-xcode)。在 Xcode → Settings → Intelligence 中可将 Allow External Agents to Use Xcode Tools 限为 While Xcode is Open，客户端通过 `xcrun mcpbridge` 接入。先确认工具实际可见、工程窗口正确，再试 `RenderPreview` 的 Inner Display Partially Open 变体，对照一次真实模拟器运行。单独注册服务不能证明工具可用，需要验证握手、打开项目、列出方案和正确的运行目标。没有 MCP 仍可使用命令行构建、测试和读取结果。

在 Xcode 27.3 上，先调用 `XcodeOpenWorkspace`，将返回的 `workspaceIdentifier` 传给后续工具。直接传工程文件路径可能导致 `RunProject` 不能识别工作区。用 `XcodeListSchemes` 和 `XcodeListRunDestinations` 确认 `HentaiPark`、专用模拟器名称和 `isSimulator`。更换目标或重载工程后重新检查，再依次执行 `BuildProject` 与 `RunProject`，用界面断言复核启动结果。

## 第三步，固定可重复的回归用例

使用本地生成的演示封面、带编号段落、已知页序、可观察时间码的短片和可控制的假搜索响应。准备成功、延迟、空、部分失败、离线五类结果。避免真实账号、站点请求、备份和个人书库。需要注入的测试数据入口尚待实现，不能把演示模式编入对外版本。

| 编号 | 在同一任务中操作 | 通过条件与证据 |
| --- | --- | --- |
| D01 导航 | 外屏选择发现，搜索演示词，滚到中段打开 A。展开，改选 B，合上，边缘返回一次，再切收藏并切回 | 内屏选中 B，合上仍是 B。一次返回见原查询、范围和位置。同一请求未重复发送，切回标签可继续。记录选择、返回深度、请求次数和录屏 |
| D02 竖栏 | 外屏横向大字，左右各分屏一次，开键盘和筛选 Sheet，再展开菜单 | 四个入口可到达。返回、取消、确认、批选及低频命令均可操作。工具栏无重复溢出、错误镜像和不可点击图标 |
| D03 搜索竞态 | 输入法组词时展开，提交甲后立即改搜乙，令甲最后完成，再试一个来源失败 | 组词不触发正式搜索，乙的范围与结果保留，甲不能覆盖。部分成功可继续，不把失败显示成空 |
| D04 漫画 | 固定从示例第 7 页进入，打开支持双页的模式。单页 → 双页 → 书式半开 → 合上。左右阅读方向、拆分大图、缩放和拖动取消各测一次 | 当前原页可见且无漏页、倒序、重复跳页或重复写入。关闭控制后画面锚点不动，重新进入恢复正确 |
| D05 小说 | 在带编号的第 37 段切换字号，折叠并换方向，模拟字体就绪，再后台恢复 | 原文锚点仍在可见段落，标点与字形不截断，亮度恢复符合用户设定。分页与连续滚动分别验证 |
| D06 视频 | 同一演示片播放中慢折、平放、展开，再暂停于已知时间点，快速往返三次。测试实际退出和切到下一条 | 播放中时间连续，暂停仍暂停，音轨唯一，字幕和进度可读可点。真正退出才按策略释放。分别记录原生、网页和短视频路径 |
| D07 下载与编辑 | 批选两项，横向分屏，发起删除后取消。输入草稿时半开，再收键盘和关闭 Sheet | 选择、队列、草稿与撤销语义正确，没有重复任务或误删，键盘不挡确认按钮 |
| D08 隐私 | 用演示数据启用保护，在详情、弹层和播放页分别切任务、返回及触发测试捕获 | 按保护设置核对遮挡、焦点和授权恢复。隐藏内容不可朗读、不可触摸，无痕场景冷启没有新增历史。隐私检查只留脱敏结论 |
| D09 普通设备 | 同一版本在普通 iPhone 和 iPad 重放 D01、D04、D06，macOS 编译并做导航冒烟测试 | 无竖栏或无折叠区域时正常工作，旧路径不丢功能。按实际测试设备、OS 和目标分别报告 |

每次涉及根导航至少跑 D01、D02、D08、D09。媒体或输入改动追加对应场景。合并前覆盖全部相关路径。默认字号先走完全程，再用最大辅助字号、阿拉伯语、长译文和深色外观覆盖最拥挤的组合。每次改变单个辅助功能并记录差异，最后组合复测。八语言均核对可发现性、文案和占位符。

## 第四步，把重复检查接入 UI 测试

**当前缺口**。[工程文件](../../clients/apple/Park.xcodeproj/project.pbxproj)只有应用目标，[共享方案](../../clients/apple/Park.xcodeproj/xcshareddata/xcschemes/HentaiPark.xcscheme)没有 TestAction，[Swift 包](../../clients/apple/Package.swift)没有测试目标。以下为接入主工程的方案。若已在本地建立独立的模拟器测试工程，可直接用 Bundle ID 驱动已安装的 App，不会改变主工程的测试覆盖。

1. 在 Xcode 的 File → New → Target 添加 iOS UI Testing Bundle，选择 HentaiPark 为受测应用。建议命名 `HentaiParkUITests`。Edit Scheme → Test 添加共享测试计划，把 UI 测试限定在 iOS 模拟器。独立的单元测试覆盖路由折叠、字符锚点、双页映射和过期结果丢弃。新增目录时注意构建脚本暂存的是选定工程文件，复查临时构建和包产物。[添加测试](https://developer.apple.com/documentation/xcode/adding-tests-to-your-xcode-project)
2. 每个测试只启动一次 App，使用隔离的演示库，测试计划区分语言、地区与配置。已有标识包括 `aggregate-keyword`、`aggregate-submit`、`shelf-search`、`reader-viewport`、`reader-page-7`（双页时）、`reader-progress`、`novel-show-controls`、`movie-player`。优先给缺失的返回、列表选中、详情和进度增加稳定的非敏感标识。不要用屏幕坐标、用户标题或文本语言定位。[测试计划与本地化截图](https://developer.apple.com/documentation/xcode/creating-screenshots-of-your-app-for-localizers)
3. 以 [XCUIAutomation](https://developer.apple.com/documentation/xcuiautomation) 驱动。模拟器可用 [XCUIHinge](https://developer.apple.com/documentation/xcuiautomation/xcuihinge) 改变角度，单位是弧度。先在 Device Hub 校准样本，保留初始值。每步都要等待真实 UI 达到目标状态，再断言内容和操作。普通设备没有铰链，Duo 专项未运行时记为跳过。指定 Duo 的回归任务若拿不到铰链，报告环境失败。不要用读回角度代替布局断言。
4. 下例仅示意 **Xcode 27.3、XCTest、Duo 模拟器** 中的姿态驱动部分。调用方先进入演示任务，并在 `verify` 内等待该姿态特有的可见结果、检查同一对象和返回动作。用 `waitForExistence`、谓词等待和 `isHittable`，不要固定休眠。只在演示场景附截图。本机 SDK 的 `XCUIHinge.h` 特别提示，不能在闭合真机上以程序打开铰链，否则测试失败。

```swift
import XCTest

@MainActor
func exerciseDuo(verify: (String) throws -> Void) throws {
    #if targetEnvironment(simulator)
    let hinge = try XCTUnwrap(XCUIDevice.shared.hinge)
    let original = hinge.angle
    defer { hinge.angle = original }
    let poses: [(String, CGFloat)] = [
        ("closed", 0), ("open", .pi), ("partial", .pi / 2), ("closed-again", 0)
    ]
    for (name, angle) in poses {
        hinge.angle = angle
        try verify(name)
    }
    #else
    throw XCTSkip("此用例仅在 Duo 模拟器执行")
    #endif
}
```

例如 D01 在展开时等待列表和详情同时可见，选择 B 后核对选中语义。合上后等待 B 的返回按钮可操作，点击后检查搜索框值和原结果锚点。D06 需要可控的播放时间与实例计数，单凭 `movie-player` 存在无法证明没有重播。诊断值只对演示测试开放。

**运行与复查**。接入测试计划后使用 Product → Test（⌘U）或以下命令。先将 `DUO_UDID` 设为上文查到的模拟器标识。运行目录保持唯一。即使测试失败也要查看生成的结果包，构建中止而无结果包时单独记录。

```sh
(
  set -e
  : "${DUO_UDID:?请先选定 Duo 模拟器}"
  mkdir -p "$PWD/test/duo"
  run_dir=$(mktemp -d "$PWD/test/duo/run-XXXXXXXX")
  result="$run_dir/Duo.xcresult"
  rc=0
  xcodebuild test -project clients/apple/Park.xcodeproj -scheme HentaiPark \
    -destination "platform=iOS Simulator,id=$DUO_UDID" \
    -derivedDataPath "$PWD/test/duo/DerivedData" \
    -resultBundlePath "$result" -only-testing:HentaiParkUITests || rc=$?
  if [ -d "$result" ]; then
    xcrun xcresulttool get test-results summary --path "$result" || exit 1
  else
    echo "没有生成测试结果包" >&2
    exit 1
  fi
  exit "$rc"
)
```

在 Report Navigator 或打开 `.xcresult` 查看失败的第一步、附件和重复次数。比对测试进程退出码、发现的测试数、失败数与跳过数，防止零用例被误报通过。脚本化时保留 `xcodebuild` 自己的退出码。参见 [运行测试和解释结果](https://developer.apple.com/documentation/xcode/running-tests-and-interpreting-results) 和 [xcresulttool](https://developer.apple.com/documentation/xcode-release-notes/xcode-16_3-release-notes)。

## 第五步，补上自动断言看不到的问题

- **读屏**。Xcode → Open Developer Tool → Accessibility Inspector，选择应用，在列表、详情、收纳菜单、Sheet、阅读控制打开与关闭时分别 Run Audit。UI 测试在稳定画面调用 `try app.performAccessibilityAudit()`。再用 VoiceOver 实际按顺序导航、激活、返回并跨姿态恢复焦点。支持时用 [XCUIVoiceOverService](https://developer.apple.com/documentation/xcuiautomation/xcuivoiceoverservice) 检查焦点朗读。自动审计无法证明整条任务可完成。[官方审计流程](https://developer.apple.com/documentation/accessibility/performing-accessibility-audits-for-your-app)
- **玻璃**。同一位置换白底、黑底、密集封面与明暗交替短片。逐项切系统玻璃色调、降低透明度、增强对比度、减弱动态效果，比较滚动前、中、末尾以及控件按下、禁用、选中。检查文字对比、双重遮暗、叠层、截断和手指遮挡。动态折射区域不用全图逐像素一致作为唯一标准。
- **性能**。Product → Profile（⌘I），用 Release 配置和相同真机、系统、演示数据，先录旧版基线，再录新版。使用 SwiftUI 模板查看 Update Groups、Long View Body Updates 和 Hitches，结合 Time Profiler 定位主线程工作。用 Allocations 或 Memory Graph 检查多次开合、进入和退出后的播放器、图片与网页对象。固定重放次数，记录卡顿、峰值内存、退出后稳定内存及存活实例数，注明冷热缓存。出现随轮次持续增长或新增可复现卡顿时先定位再验收。[SwiftUI 性能分析](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance)
- **真机**。人工开合并检查单手可达性、折痕处可读性与触摸、真实亮度、动效、触觉、音频中断、画中画、热量和保护行为。无法获得设备时注明只验到模拟器。[Apple 对模拟器与真机的分工](https://developer.apple.com/documentation/xcode/device-hub)

## 结果记录与复测

每次先复现再修改，重跑原步骤及相邻场景。建议用 `test/duo/<运行编号>/` 保存脱敏结论、截图、录屏、测试结果包和性能轨迹。此路径受 Git 忽略，仍不得记录真实凭据、会话、个人内容或原始生产日志。

| 记录项 | 填写内容 |
| --- | --- |
| 环境 | 提交、未提交差异、Xcode 构建号、编译 SDK、运行时、模拟器或真机、语言、字号、外观和保护设置 |
| 复现 | 用例编号、演示数据版本、起始任务、操作顺序、方向、姿态、左右窗口、预计保留的状态 |
| 结果 | 预期、实际、首次分歧、修复后结果、证据相对路径、通过／失败／阻塞／跳过／未测 |
| 范围 | 哪些仅做预览、哪些经模拟器操作、哪些有 UI 断言、哪些由真机确认，剩余风险与未覆盖设备 |

第一轮建议先跑 D01 并保留现有问题的证据，打通一个自动回归后再调整根导航。随后验证阅读、媒体、隐私与无障碍，最后细调自定义玻璃和动效。每一步都能单独回退和比较。
