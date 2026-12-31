# iOS 设计准则

与[公共设计准则](../DESIGN.md)配合使用。系统能力及安装限制见[平台说明](../PLATFORMS.md#ios)。[Xcode 验收手册](../apple/DUO_VALIDATION.md)列出工程现状、构建前提和回归步骤。

2026-12-16 核对 Apple HIG、开发文档、Tech Talks、WWDC 和 Xcode 27.3 SDK。下文标有来源的段落概括 Apple 指南。页面选择和验收标准是本分支的设计目标，具体实现边界见 [Xcode 验收手册](../apple/DUO_VALIDATION.md)。

## Duo 默认品牌配色

「发现」以黑猫图标的玫红为主色，琥珀金只标记「继续看」进度。折叠和展开共用同一套语义。

- 标题旁展示黑猫图标。浏览历史、排行榜、全部站点、订阅和继续播放使用玫红实底与白色符号。图片搜索、当前导航入口沿用主色，保留系统导航材质和形态。
- 图标主色为 `#EC0F51`。分类选中项用 `#E80D50` 配白字和勾选标记。小字号文字按背景调整明度，避免粉色底叠粉色字。
- 「继续看」用约 4 pt 的 `#FFBB2D` 细条表示已完成部分，旁边保留进度数值。内容类型、站点占位符、辅助操作用中性色。保留封面及站点原图的颜色。
- 收藏、下载、我的等页面沿用默认主色。保留用户自选主题、系统语义色和阅读器独立设置。在「外观」的强调色中选择「默认」可切回品牌色。浅色和深色使用自适应背景及文字，检查提高对比度时的辨识度。

验收时对照外屏和内屏的浅色、深色页面，核对标题收起、分类切换、继续阅读及自选主题恢复。选中和进度信息均须能通过符号或文字识别。

## 先让一个任务跨屏完成

优先验证这一条路径。在外屏从「发现」搜索，滚到中段，打开一项详情。展开后，结果列表和同一项详情可以并排查看。换一项，合上后仍显示新详情。返回时回到相应结果，查询、分类、站点范围和滚动位置都还在。此时再切换「收藏」并返回，原任务仍能继续。每一次尺寸变化都不应被当作新搜索、退出或新会话。

Apple 将 Duo 定义为能连续调整布局的 iPhone。外屏和内屏共用信息架构，增加空间时可同时展示多层信息。任何姿态都有相同功能。参考 [Designing for iPhone Duo](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo) 和 [Design for iPhone Duo](https://developer.apple.com/videos/play/tech-talks/111466/)。

### 窗口与姿态

| 场景 | 系统行为或约束 | 本项目应呈现的结果 |
| --- | --- | --- |
| 合上，外屏竖向 | 通常宽紧凑、高常规，系统栏在侧边 | 单栈，正文按非对称安全区对齐，返回、搜索和标签均可到达 |
| 合上，外屏横向 | 宽高均紧凑，竖栏可换边，可用高度短 | 列表和表单可滚到底，键盘、实时活动占位后仍能完成任务 |
| 全开，内屏横向 | 全屏通常宽高均常规，系统栏仍可在侧边 | 列表与详情分栏，或重新排列内容，避免单列卡片等比放大 |
| 全开，内屏竖向 | 全屏通常宽高均常规，恢复水平栏 | 根据内容宽度并排或上下排列，检查顶部、底部和画中画停靠后的剩余高度 |
| 半开，像书一样握持 | 中间可能出现竖向折叠区域 | 双页各在一侧，保留原页序。重要按钮、选择浮层和文字重点避开弯折处 |
| 半开，平放桌面 | 折叠区域可横向分隔上下部分 | 可把媒体置上、控制置下。展开后继续原进度，不因半开新增独占功能 |
| 内屏系统分屏 | 两个窗口各自使用外侧边缘，左窗的栏可在左边 | 依据本窗口重新评估列数和安全区。左右换位时保留选中项和键盘焦点 |

以上是测试起点。运行时以当前视图的 horizontal/vertical size class、容器提议尺寸、布局边距与安全区为准。内屏可不遵循应用声明的方向限制，方向请求失败要能继续阅读。不要以 `.pad`、物理方向、屏幕型号、固定宽度或 `UIScreen.main.bounds` 判断布局。亮度等必须访问屏幕的操作从当前窗口场景获取，随屏幕切换重查。参见 [Prepare your app](https://developer.apple.com/videos/play/tech-talks/111461/)。

### 三种不同的分割

1. **系统分屏**改变一个 scene 的可用空间。按窗口隔离标签、路由、选中项、草稿和滚动锚点，区分当前窗口与全局共享的下载、资料库和账号。先支持单窗口连续缩放，再判断同一应用双窗口是否有价值。若启用多窗口，核对通知归属、锁屏遮罩、播放所有权及外屏无法新建窗口的回退。[多显示器与场景](https://developer.apple.com/videos/play/tech-talks/111464/)
2. **应用内导航分栏**表示列表与详情的父子关系。优先用 `NavigationSplitView`，由选择和路径驱动折叠、展开与返回。保留一套内容身份，选中项用稳定 ID，合上时显示当前最深任务。没有选中项时回列表，宽窗显示简短的选择提示。不要自动打开首项或触发播放、已读。
3. **内容排布**处理同一任务中的两块视图。iOS 27.1 起可用 `ArrangementView`。`.split` 按容器形状左右或上下排列，可限制轴。`.overlay` 在平展时将主视图叠在次视图上，遇到分隔时主视图在后侧或下方，所以视频示例应以控件为主、画面为次。导航容器包住排布，避免在列表行或滚动内容中嵌套整个排布。参见 [Preparing your app for iPhone Duo](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo) 和 [Strike a pose](https://developer.apple.com/videos/play/tech-talks/111463/)。

### 安全区与折叠区

- 用系统容器先排一次。背景、装饰主图和非滚动全屏媒体可延伸至边缘，前景文字和可操作元素遵守各边独立的安全区与布局边距。不要把一边的留白对称复制到另一边，也不要给已避让系统栏的容器再加一份。必要时用 `backgroundExtensionEffect()` 延展背景。滚动内容首尾都应能滚到不受遮挡的位置。
- 安全区描述边缘，内部的折叠区和遮挡区另行处理。系统菜单、提醒、Sheet、分栏通常能自行避让。仅在自定义布局里用 `GeometryProxy.reservedRegions(kind: .division)` 查询活动分隔，用 `.occlusion` 查询摄像头等遮挡。UIKit 对应用 `UIView.reservedRegions(kind:options:)`。用当前视图坐标判断相交，区域为空即回到普通排布，允许多个区域。外摄像头区可因灵动岛扩大，内摄像头激活时才占位。
- 让重要按钮、字幕、页码和拖动柄做最小必要位移。可滚动内容允许穿过折叠区。网格宽度够时优先偶数列，仍须核对中缝、字号与卡片最小可读宽度。不要永久留黑条，也不要随每一度铰链角重建布局或触发网络请求。角度适合交互效果，布局依据系统给出的区域。[Apple 的布局与分隔说明](https://developer.apple.com/videos/play/tech-talks/111463/)

## 系统导航、工具栏与搜索

### 导航层级

保留「发现、收藏、下载、我的」四个稳定入口，每个有本地化标签、SF Symbol 和独立浏览状态。空内容用解释和下一步承接。标签切换目的地，按钮执行动作。默认由 `TabView` 处理底栏及侧边竖栏，信息密集且宽度充足时再评估可展开侧栏。侧栏有独立层级，系统竖栏只改变控件排列，两者不重复展示同一套入口。[Tab bars](https://developer.apple.com/design/human-interface-guidelines/tab-bars)

外层标签按任务持有自己的导航状态。发现用自适应内容，收藏、下载及结果页优先列表与详情，设置用分组表单。由 `NavigationStack` 处理普通下钻，系统返回与边缘返回手势保持一致。沉浸阅读或播放可暂时覆盖标签，退出时恢复原路径。返回手势取消、点另一标签、关闭 Sheet、窗口缩放和真正退出是五个事件，分别处理。

Duo 使用竖向工具栏时，当前页面只保留一个可操作的返回按钮。普通入栈页面使用系统返回。阅读器、播放器和页内下钻需要自行处理退出时，将返回操作交给当前导航容器，随系统切换边缘。展开搜索后由详情列提供返回操作，依次退出章节、作品详情和搜索结果。弹层打开时，返回只作用于最上层。横向工具栏和旧系统保留原有导航方式。

iOS 18 起，自定义返回页面支持从内容起始边缘向内滑动，中文布局从左侧开始，右到左布局镜像。竖栏占据起始边缘时，从竖栏与正文的交界处也能起滑。手势和按钮共用当前层的返回操作，短滑取消时保持原页和阅读进度。正文区域的翻页、列表滚动与控件拖动保留各自的操作。

### 发现页的信息层级

把「找作品」「接着看」「按分类浏览」分成三个区域。搜索和反搜并列，快捷入口在窄屏放到下一行，宽屏让出更多纵向空间。续读只展示最近六项可见记录，按媒体显示页码、百分比或播放时间。「查看全部」打开完整历史。没有进度时省略这一整段，保留快捷入口中的「浏览历史」。横向书架按作品对齐，纵向滚动浏览不同分类。[滚动视图](https://developer.apple.com/design/human-interface-guidelines/scroll-views)

分类条上的临时选择独立于「首页兴趣」偏好。内容范围、媒体类型和重置影响整个发现页。展开站点、分类搜索、分类历史和首选站点属于分类标题。每个站点单独成组，站点名称进入浏览页，旁边的菜单提供设置和预览开关。预览失败仅在对应站点提示，允许局部重试。省流时仍能展开分类和访问站点。

排行榜、订阅、全部站点和图片反搜使用发现导航栈的返回操作。订阅更新、订阅目标和通知选项分组呈现。选图、选择服务、确认上传分开，改变姿态或关闭弹层不能触发上传。

### 让工具栏能转向和收纳

| 目的 | 系统接口与项目选择 |
| --- | --- |
| 放置操作 | 在导航容器上声明 `.toolbar`。优先系统返回。模态取消用 `.cancellationAction`，确认用 `.confirmationAction`。需要固定的重要完成操作可评估 `.topBarPinnedTrailing`。分栏时通常仅详情列参与竖栏，检查器及其他列保留水平布局 |
| 提供表示 | 用 `Label` 同时给出本地化标题和图标，窄栏可显示图标，溢出菜单显示两者。分段控件、输入框和独立文字信息留在横向空间，键盘附件跟随键盘。相关项目保持同轴，必要时用 `axisBehavior(_:)` |
| 收纳优先级 | 系统默认从下往上收纳。先按组再按项目设 `visibilityPriority(_:)`。高频、状态徽标优先，低频管理项进 `ToolbarOverflowMenu`。避免并列两个省略号菜单。工具栏有余量才用间隔，避免固定空白挤走命令 |
| 导航与任务竞争 | 默认自动。发现等浏览页可试 `toolbarVerticalCompressionBehavior(.prefersTabBar)`，批量选取页可试 `.prefersToolbarItems`。低高度时四个入口都须经系统栏、滚动或系统收纳入口到达 |
| 自定义控件 | `toolbarVerticalEdge` 给出当前上下文偏好的边，隐藏栏时也可能有值。UIKit 对应 `verticalBarEdge`。不得据此判断实际可见性或写死右边。竖栏跟随物理边缘，阿拉伯语下仍交给系统决定 |
| 滚动 | 先看系统滚动边缘效果。长内容可评估导航栏随滚动收起，关键按钮和返回路径必须能立即找回。批选、编辑和播放进度调整期间避免让关键命令突然消失 |

参见 [HIG 工具栏](https://developer.apple.com/design/human-interface-guidelines/toolbars)、[Raise the bar](https://developer.apple.com/videos/play/tech-talks/111462/)、[竖栏边缘](https://developer.apple.com/documentation/swiftui/environmentvalues/toolbarverticaledge)、[竖栏压缩 API](https://developer.apple.com/documentation/swiftui/view/toolbarverticalcompressionbehavior%28_%3A%29) 和 [WWDC26 SwiftUI](https://developer.apple.com/videos/play/wwdc2026/269/)。API 拼写与版本以当前 SDK 为准。

### 搜索与弹层

- 发现页的搜索入口优先于其他快捷操作，图片反搜保持独立。聚合搜索和站点内搜索使用相同的输入与提交方式，各自保留范围。进入搜索页时保留标签和站点选择的可达性，点输入框后再打开键盘。清除输入只改草稿，键盘「完成」只收起键盘，按「搜索」才提交。中文组词、取消联想不替换已有结果。收藏过滤只匹配本地书库。[Search fields](https://developer.apple.com/design/human-interface-guidelines/search-fields)
- 站点选择器只在可见范围内全选或取消全选，显示整个搜索范围内已启用的数量。取消丢弃草稿，应用后更新范围。即使一个分类的所有站点都停用，也能直接重新选择。内屏提交搜索前，详情列列出参与站点并提供编辑入口。提交后，未选择作品时可在同一位置查看各站点的加载进度、数量和失败状态。定位站点只移动结果列表，避免重复提交。[搜索](https://developer.apple.com/design/human-interface-guidelines/searching)
- 短任务如筛选、排序、阅读设置用系统菜单或 Sheet。关闭、取消、完成含义清晰，可拖动关闭时保护未保存修改。外屏 Sheet 默认可使用竖栏。内屏居中或前侧一般为横栏，靠后侧时可竖排。优先默认呈现，单一关闭项且内容被挤压时才评估 `toolbarVerticalBehavior(.disabled)`。较长表单允许滚动和展开，键盘不盖住当前输入或确认动作。[Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets) · [Duo 呈现规则](https://developer.apple.com/documentation/technologyoverviews/preparing-your-app-for-iphone-duo)

## Liquid Glass 如何选

先用最新 SDK 跑原有标准控件，逐项去掉遮住系统效果的导航背景、硬编码阴影和重复遮罩，再判断哪里确实需要自定义。Apple 将导航和控制放在内容上方，内容本身保持清楚。[Materials](https://developer.apple.com/design/human-interface-guidelines/materials) · [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) · [Meet Liquid Glass](https://developer.apple.com/videos/play/wwdc2025/219/)

| 表面或操作 | 首选 | 验收重点 |
| --- | --- | --- |
| 标签、系统返回、导航栏、菜单、Sheet、弹窗 | 标准 SwiftUI / UIKit 组件获得系统材质，不额外包玻璃 | 过渡、触摸、高亮、文字颜色和滚动边缘随系统变化 |
| 列表行、卡片、封面、正文、聊天气泡、表单、空态 | 语义背景、分组、留白与分隔。确需内容分层时才使用标准 Material | 静止与快速滚动时层级清楚，整屏没有成排反光。`.regularMaterial` 与 `Glass.regular` 是两类材质 |
| 筛选、切换、进度 | 优先 `Picker`、`Menu`、`Toggle`、`Slider`、`ProgressView`，让系统提供交互中的高亮 | 人能辨别当前值、选中和禁用状态，拖动无需穿过折叠区 |
| 独立浮动的常用操作 | 优先标准 `Button` 和 `.buttonStyle(.glass)`。同一操作区最重要的动作才考虑 `.glassProminent` 或语义着色 | 仅有一处明确主次，工具栏中不重复添加自绘胶囊 |
| 多个自定义阅读控件 | 有文字或画面亮度多变时优先 `.regular`，相关控件由同一 `GlassEffectContainer` 协调 | 不叠两层玻璃，不让相邻独立按钮静止时意外融合。正文在控件出现时不跳页 |
| 照片、视频上的少量自定义图标 | 只有希望透出丰富画面且能保证对比度时试 `.clear`。同组统一变体 | 测全白、暗场、快速明暗切换。亮底可从 Apple 建议的 35% 黑色遮暗试起。暗底或自带遮暗的 AVKit 控件无需重复叠加 |

**自定义实现顺序**。先给按钮完整语义和命中区，再设布局、内边距、形状，最后用 `glassEffect(_:in:)`。确实可触摸的自定义控件才用 `.interactive()`。形状优先系统按钮、胶囊或与容器同心的 `ConcentricRectangle`。控制容器间距决定是否融合，显隐变形有对应关系时才引入 `glassEffectID(_:in:)` 和稳定命名空间。自定义固定栏优先试 `safeAreaBar`，仅补系统未覆盖的滚动边缘效果。不要为每个网格单元创建玻璃容器。[Applying Liquid Glass to custom views](https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views)

**主题与动效**。保持系统栏默认单色。品牌色用于关键选择或主操作，站点色局限在来源识别。系统外观、玻璃色调、降低透明度、增强对比度和减弱动态效果都要单独试。自绘层需要可读的实色回退，减少装饰变形、视差与循环闪动，保留明确的状态变化。图标可另用 Icon Composer 校验默认、深色、透明和着色外观，交由系统渲染折射和光影。图标更新独立于导航迁移。[Apple 设计资源](https://developer.apple.com/design/resources/) · [WWDC26 的系统外观更新](https://developer.apple.com/videos/play/wwdc2026/269/)

### 动效与触感

- 只动发生变化的元素。按下卡片时局部缩小，抬手或拖走时平滑复位。批选只更新勾选和计数，阅读控制层的显隐不能带动正文排版。封面先占好位置，新图片解码后淡入，缓存命中直接显示。开启「减弱动态效果」后保留明暗、符号和文本反馈。[Motion](https://developer.apple.com/design/human-interface-guidelines/motion)
- 触感随用户动作的结果触发。批选变化用选择反馈，应用内收藏或屏蔽保存成功后用成功反馈。打开确认框、取消、保存失败、自动刷新、换屏和恢复状态不应产生成功触感。已有系统反馈的开关和菜单无需再加一次。关闭应用触感后仍应看得见选择、保存结果和撤销入口。[Playing haptics](https://developer.apple.com/design/human-interface-guidelines/playing-haptics)

## 各页面要保留什么

[应用设置](https://developer.apple.com/design/human-interface-guidelines/settings)在 Duo 外屏通过工具栏目录定位分组，展开后也能从「我的」侧栏直接定位。两处操作滚动同一张表单，保留当前编辑状态。主题显示预览和选中标记，强调色显示名称和勾选。在「我的」与设置中，六种预设[颜色](https://developer.apple.com/design/human-interface-guidelines/color)随深浅外观和增强对比度变化，继续保存原有颜色值。辅助字号下纵向列出选项，允许名称换行。

浏览历史按本地日期分组，时间和进度分别显示。列表点标题进入详情，点续读按钮回到原位置。网格优先续读，长按可看详情。Duo 开合时按可用宽度调整列数，保留查询、勾选和阅读位置。搜索与筛选叠加后，[工具栏](https://developer.apple.com/documentation/swiftui/view/searchpresentationtoolbarbehavior(_:))里的批选仍应可用。全选和移除只作用于当前结果，变更查询或范围时退出批选。单行左滑先显示操作，[确认](https://developer.apple.com/design/human-interface-guidelines/alerts)前显示数量和代表性标题，取消保留原选择。

点漫画页码或小说进度可以打开[面板](https://developer.apple.com/design/human-interface-guidelines/sheets)。用[滑块](https://developer.apple.com/design/human-interface-guidelines/sliders)快速定位，用加减按钮逐页或逐个百分点微调。面板只预览，确认跳转才更新阅读位置。小说外观则即时生效，主题保存成功时用勾选和一次轻触感反馈，关闭触感仍能判断当前主题。

| 页面 | 空间变大时 | 折叠、返回、失败时 |
| --- | --- | --- |
| 发现、站点、搜索 | 自适应网格和文章流沿用各自内容语义，站点范围和筛选移到合适的菜单 | 保留查询和可见作品 ID，迟到响应不覆盖新查询。空、部分失败、离线和结束分开反馈 |
| 收藏、下载、历史 | 列表与所选详情并排。批选命令保持就近，下载进度与暂停可辨识 | 选中集合和进行中的任务不因重排变化。删除先表明范围，取消后不丢选择 |
| 详情 | 主图与资料可并排，长标题完整换行。面向当前内容的主操作是继续阅读或播放 | 详情切换不重复入栈，返回保留列表位置。区分本地收藏、原站收藏和下载 |
| 漫画、相册 | 仅在用户阅读模式允许且可读宽度足够时并排。双页按实际分隔区域布局，单张跨页图保留完整观看方式 | 用作品、章节、原始页和半页位置恢复。界面 RTL、作品翻页方向和缩放手势各自独立。旋转不算翻页，触摸取消不记进度 |
| 小说 | 控制行长，按字体与可读宽度重排，可试双栏。将折叠区放在栏间 | 以原文字符锚点重排，不以旧页号定位。字体到达、控制层显隐和方向请求失败不能改变阅读段落 |
| 视频、短视频、音声 | 优先 AVKit，画面按原比例，允许用户调整显示。单集和多集视频的独立播放器占满窗口，半开时由 AVKit 处理分隔。返回键悬浮在右侧，右到左布局镜像。单集下方提供信息入口，多集提供切集与选集。播放时自动收起，轻点画面唤回。音声和作者队列可并排或上下排列 | 自定义控件及手势避开原生音量、投放和进度条。保留媒体身份、时间、暂停意图、字幕与倍速。换布局不重开流，真的切出短视频才停播。退出和失败各自释放资源，网页播放单独测 |
| 对话、表单、设置 | 会话列表与正文可分栏，输入附件留在键盘旁。设置使用分组表单，主题和强调色可直接点选 | 草稿、焦点和回看位置保留，流式更新不强制滚底。授权被拒后就近给出可继续的路径 |

依据 [Designing for iOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-ios)、[Playing video](https://developer.apple.com/design/human-interface-guidelines/playing-video) 和本仓库公共任务约束。原生系统交互还包括行滑动、长按菜单、系统分享、文件选取、撤销与取消。给仅靠手势才能发现的关键操作提供可见替代。轻触反馈只跟随已经发生的变化。

## 无障碍、语言与隐私

- **排版**。优先系统文本样式和 Dynamic Type。Apple 列出的 iOS 默认字号为 17 pt，最小为 11 pt。正文用 `.body`，辅助信息不要长期贴着下限。最大辅助字号下允许换行、横排转竖排和减少列数。正文与图标尽量支持至少 200% 放大。简繁中文、英语、日语、韩语、西班牙语、俄语和阿拉伯语均校验长标题、复数和占位符。[Typography](https://developer.apple.com/design/human-interface-guidelines/typography) · [RTL](https://developer.apple.com/design/human-interface-guidelines/right-to-left)
- **触摸与对比度**。Apple 的 iOS 默认控件尺寸为 44 × 44 pt，最小为 28 × 28 pt。本项目常用触控目标优先至少 44 × 44 pt，视觉图标可小，命中区不重叠。用 Accessibility Inspector 对照普通小字 4.5∶1、大字或粗体 3∶1 的指导值。玻璃下要覆盖最不利背景，进度和选择同时用文字、符号或值表达。[Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- **读屏与动作**。提供本地化名称、值、选中状态和可执行动作。装饰图隐藏，避免重复朗读。折叠后焦点回到同一对象或最近的有效父级。用 VoiceOver 完成搜索、选择、翻页、暂停和返回。测试粗体、无颜色区分、减弱动态效果、降低透明度、增强对比度及视频闪光调暗。
- **隐私**。真正使用时才请求相册、通知或生物识别权限。按应用锁与安全屏幕设置，窗口失活、捕获和任务切换时核对正文、弹层、辅助功能树和触摸是否同步隐藏或禁用。无痕任务只保留必要的临时状态，不因恢复场景把敏感词、历史或媒体地址持久化。演示数据之外的内容不进入截图或测试附件。[Privacy](https://developer.apple.com/design/human-interface-guidelines/privacy)

## 分发需要另行评估

[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) 与 HIG 解决不同问题。按当前成人内容聚合定位，1.1.4 和 1.2 是进入 App Store 的实质障碍，年龄确认、内容过滤和原生外观都无法单独解决。若规划 App Store 分发，还需独立评估用户内容治理、动态代码和插件（2.5.2、4.7）、第三方内容及媒体下载授权（5.2）、隐私与数据使用（5.1）。本文不判定审核通过，也不改变现有签名和安装方式。
