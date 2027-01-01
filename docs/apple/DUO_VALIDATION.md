# HentaiPark-Duo 的 Xcode 验收手册

开发顺序与各阶段的完成条件见 [iPhone Duo 适配计划](DUO_PLAN.md)。

在同一次运行中，从外屏进入内屏，经过折叠、分屏或键盘变化后，用户应能继续原任务并返回。设计依据见 [iOS 设计准则](../design/IOS.md)，工程构建见[开发说明](../DEVELOPMENT.md)。以下是复现和验收方案。未附实际运行证据的项目均为待验证。

## 当前适配范围

在 iOS 17 及以上，四个标签各自持有路由。发现页的聚合搜索和分类搜索由 `NavigationSplitView` 管理结果与详情，普通下钻采用 `NavigationStack`。收藏、下载和我的沿用各自的列表与细节页面，由系统折叠分栏。iOS 15、16 及 macOS 保留原导航容器。站点内搜索、从其他页面打开的二级搜索和阅读器不套用发现页的分栏。

选择结果按站点与作品身份区分。改变窗口宽度或暂时切换标签要保留同一批检索结果和分页游标。显式返回、重新提交、切换无痕模式、改变范围及使旧结果失效的可见性或账号变更要分别检查。重开已退出的详情允许重新请求该作品。搜索栏保留显式提交，键盘的「完成」仅收起键盘。iOS 26 起在支持的 SDK 下使用系统玻璃主按钮，旧系统使用标准强调按钮。

iOS 17 及以上的[收藏](../../clients/apple/App/FavoriteShelf.swift)和[下载](../../clients/apple/App/DownloadQueue.swift)使用系统工具栏。收藏页用独立的 `UISearchBar` 在本地匹配作品名，提交后收起键盘。筛选表单只在确认后应用草稿，清除条件保留排序和徽标偏好。下载的列表与网格切换、并发设置、录制、导入和导出归入「更多」。行菜单负责单项分类和删除。批选时只对当前范围的可选作品操作，进入确认框时固定目标，取消后保留勾选。宽窗在没有已打开详情时可在另一列核对所选作品。

验收 D01 时先在离线演示数据中确认只有演示站点，再输入关键词。选择中部相邻两项，核对选中标记、详情身份、同一项返回前后的屏幕位置、分类选择及请求次数。另核对切回发现后重新打开同一项不会停在加载状态。D02 用窄屏大字检查键盘、工具栏与站点弹层。D03 让第一批响应晚于第二批。D08 切换无痕模式，确认隐藏标签的旧草稿已清除。各项仍需按照下文完整场景另测其余分支。

### 发现页回归

- **D11 主页**。用无历史和多媒体历史两组演示库对照。空库直接显示分类。历史较多时横滑到第二项，展开并进入小说，合上后核对段落和进度。返回后「查看全部」应能找到较早的记录。再从首页站点书架点进作品，依次展开、半开、合上，同一详情只请求一次。返回书架另选一项，核对标题和新增的一次请求。复测最大辅助字号、深色外观和从右到左的布局。
- **D11 主页缓存**。让三个站点成功返回首页后退出应用。将快照时间调到一天前，延迟刷新再冷启动。联网结果到达前应能看到上次的卡片，已缓存的封面可直接复用。结果相同的位置不动、不重写快照。只改一个标题时仅该栏目更新，成功返回空列表时清除旧卡片。断网保留可用快照并允许局部重试。检查屏蔽、账号或插件变化、无痕模式及清除主页数据缓存。缓存不得提供详情请求上下文或翻页游标。
- **D12 分类与站点**。预设只关注小说，临时切到另一分类再切回。展开多个站点，半开后合上，核对站点顺序。再试筛选无结果、重置、单站失败后重试、省流模式。刷新时用同一站点和作品的组合身份核对保留、新增和移除项。只有不同站点的同名作品时，不能误判为旧记录仍在。
- **D13 搜索与下钻**。展开后在提交前编辑参与站点，合上核对数量。从分类搜索进入全部停用的站点范围，恢复匹配项，确认其他分类保持原状。分别试取消、应用失败后重试、展开后按站点跳转，核对请求次数。顺次检查排行榜、订阅、全部站点和反搜的系统返回与边缘返回。用离线数据取消订阅编辑、删除确认和反搜历史，验证原内容仍在。
- **D14 返回位置与层级**。从「发现」直达站点，用边缘手势返回。再从「全部站点」进入「站点管理」，打开「分类顺序」，逐层返回并核对目录仍在。从搜索结果进入作品和章节，展开后逐层返回，检查关键词和滚动位置。另测历史续读、漫画、视频及「我的」分栏。竖栏启用时，每层只应有一个可操作的返回入口，位置跟随系统。滚动列表、半开、合上后重复检查。弹层覆盖的底层按钮应不可点击。
- **D15 从帖子返回**。用多页演示数据，分别从「发现」和「全部站点」进入站点。滚到第二页，记下帖子和相邻条目的位置，打开长帖读到文末再返回，重复一次。尺寸不变时原位显示，已加载的页面不重复请求，继续滚动能加载下一页。延迟下一页响应，在加载中打开详情并返回，检查旧内容可立即操作，分页只请求一次。另测站内搜索和封面网格。阅读中展开或合上，返回后原条目应在视野中。直接从首页卡片进入详情再返回，标题栏不应推移卡片或触发重新加载。更换关键词和主动刷新应正常请求新内容。
- **D16 边缘返回**。合上时从左边缘向右滑，分别从帖子、章节、播放页和历史详情退出，每次只返回一层。展开搜索后从侧栏所在的屏幕边缘起滑，依次返回作品详情、原搜索结果和首页。检查短滑取消、靠边纵向滚动、正文横向翻页和隐藏阅读工具栏。在站点设置里编辑显示名称，从弹层边缘起滑，第一次退出编辑，第二次关闭弹层。返回按钮禁用期间，手势也应禁用。右到左布局从右侧内容边缘复测。用 D15 的位置和请求次数检查返回后的列表。
- **D17 追加下一页**。用三页演示数据，第一页竖封面，第二页横封面，第三页再换回竖封面。在站点网格、帖子列表和站内搜索中，分别快速滚动和延迟响应。到页尾松手后记录可见条目、纵坐标和高度，追加时原条目应保持位置和尺寸，下一屏已有内容时不连续请求后续页。等待期间往回滑，以最后停留处为准。再测展开屏、进入详情后返回和更换关键词。首页横向预览追加后，检查卡片宽度和下方分类的位置。

### 书库与下载回归

使用同一组不含真实标题或站点信息的演示数据。书库、分类、队列和偏好变更都应留在隔离环境。把系统分屏、应用内双栏和单纯旋转分开记录。

- **D07 浏览历史**。优先在 iPhone Duo 上用跨两天的演示书库核对漫画页码、小说百分比和视频时间。外屏切换网格，展开、半开、合上，确认卡片按可用宽度重排。打开小说后重复开合，核对首段与进度，返回仍是网格。输入只匹配一条记录的关键词，保持键盘可见并重复开合。进入批选时，键盘收起后操作栏应回到底部，查询仍在，全选只选中一项。左滑或批选后取消移除，确认记录和勾选仍在。最后只移除匹配项，重置筛选并重新进入，其余记录应保留。另测内容范围、站点和辅助功能字号。
- **D10 应用设置**。在 Duo 外屏从「我的」进入「应用设置」，逐项核对目录能跳到相应分组。跳到「语言」后展开，从侧栏选择「阅读设置」，半开、合上后检查标题和控件仍在视口内。边缘返回一次应回到「我的」。换主题、强调色后开合并重启，检查勾选、颜色名和入口摘要一致。再测增强对比度、阿拉伯语及最大辅助字号，滚动到触感开关并检查标题完整。
- **反馈与动效**。在「我的 → 应用设置 → 外观」切换「触感反馈」，重启后检查开关状态。该偏好只保存在本机。真机分别验证单项勾选、取消批选、详情收藏、列表长按收藏与撤销。保存失败、切换标签和开合不应重复振动。模拟器只能检查触发条件和画面。打开减弱动态效果后复测按压、勾选、计数和阅读控制显隐。
- **搜索与详情**。已提交一次搜索后清空输入，确认原结果仍可打开，输入新词后再提交。用有封面、长标题与多章的演示作品核对主操作在介绍之前，收藏和下载互相独立。模拟封面加载失败后单独重试，检查正文位置和模糊封面偏好。

- **D02**。从外屏打开收藏、下载。默认字号下首屏应可见首条记录。辅助字号和从右向左的语言下观察取消、筛选、更多及主标签的可达性。先试默认外观，再换深色、高对比度等。
- **D07 批选**。列表和网格分别选相邻两项，点第一项不应改变同一行的其他项。展开核对清单，确认框中检查目标数量或名称，取消后半开、合上并检查勾选。最后退出批选，核对数据仍存在。对筛选后的下载复测，选择目标不得包含被过滤和不可操作的任务。
- **D07 编辑**。改筛选词并取消，原范围应不变。确认后核对结果、无匹配提示和清除。分类表单在键盘显示时换屏，提交重名值后应可在原草稿继续编辑。取消单项分类变更，再次打开核对旧值。
- **D08**。收藏本地搜索和发现页联网搜索分别保留一个演示查询。切到「我的」进入无痕，再回到两个标签检查旧词与路由已清除。恢复原有模式。存储、任务快照和语音朗读保护另测。

### 阅读与媒体回归

从「继续看」和下载列表分别进入同一个离线章节。在 iOS 17 及以上核对阅读期间的可用区域、返回入口，以及回到列表后的选择。记录窗口方向和内容区域尺寸，不能只用应用外框的宽高判断页面朝向。系统分隔区没有激活时，页面中间不应预留固定空隙。

- **D04 漫画**。先用未拆分的竖页和一张有左右标记的宽页。首页单独显示，从第 7 页打开，检查第 6、7 页的位置及阅读方向。双页至少需要两块各 280 点宽的可读区域。核对「关闭」「横屏时」「总是」三种偏好。切换到拆分宽页，停在后半页，展开看完整图再合上。对比双击缩放和隐藏控件前后的画布、当前原页、半页位置及实际历史写入次数。取消进度拖动和完成一次拖动要分别检查。
- **D04 连续阅读与缩放**。混排长图、横图和竖图，延迟返回前几页的真实尺寸。跳到第 10 页并滚到页中，等图片补齐，再展开、半开和合上。核对视口上方 10% 处仍是同页同一位置。连续翻页、取消跳页和短滑取消返回后，检查页码及重新进入时的历史页。分别在单页、双页和条漫中双指放大、平移、缩小，检查 1–5 倍范围、双击切换 2 倍与原尺寸，以及缩放时不误翻页、还原后控件恢复原显示状态。
- **D04 无痕阅读**。用未收藏、未下载的作品切换翻页方向，换章和开合后保留选择，退出再进入时恢复原设置。检查书库没有新增作品或历史。另用普通模式保存过单本方向的作品复测「跟随默认」，无痕操作不得覆盖原设置。只有主动选择「设为默认」才应改变全局方向。
- **D04、D05 阅读进度**。点漫画页码或小说进度，在面板里拖动后用加减按钮微调。展开、半开再合上，检查预览值不变。取消后应留在原页或原段，再次打开时不应带入草稿。确认跳转并退出重进，检查新位置。漫画的底部滑块另测。
- **D05 小说**。用中英文、组合字符和表情混排的离线章节，按原文 UTF-16 偏移定位第 37 段。分页检查实际绘制文字和下一页首字符，连续滚动另查首个可见行。用外观面板改字号、切换主题，核对选中标记，显隐工具栏时正文不跳动。字体就绪、半开、转向和前后台切换后，分别比对原文和画面。模拟字体到达的结果单列。真机另测当前窗口所在屏幕的亮度、用户手动调节以及多窗口切换。
- **D06 媒体**。用带秒数的本地视频和两条可切换曲目，记录活动播放项数量、播放器实例、曲目、时间和播放状态。在系统分隔区激活时操作播放区外的按钮。验证字幕定位、拼接时间轴、暂停时换轨、播放时换轨、退出与播放失败。未播放曲目的字幕只能来自已读缓存。原生离线、网页、短视频、作者播放列表和后台音频的结果分开记录。
- **D06 详情播放**。只打开详情时不应播放。分别在单集、多集和帖子视频上只点一次「播放」，原生播放器就绪后等待 5 秒，核对画面时间码、进度条和暂停按钮。退出后再点「播放」，检查从上次的集数和时间继续。播放中和暂停时分别切集、换线、开合屏幕，确认状态保持。加载中退出或切到后台时不得自行起播。网页内要求的用户手势单独记录。
- **D06 在线返回**。暂停后在合上和展开状态下分别点击返回键，核对可点击区域至少为 44 × 44 点、原详情恢复且活动播放项归零。分别记录自动化等待界面空闲的时间、触摸送达和退出回调。仅定位到按钮或直接调用回调都不能代替点击。
- **D06 视频画面**。单集和多集均用带音轨的横屏和竖屏计时片，在合上、展开、半开及再次合上时核对播放器边界与窗口一致，画面保留原比例。半开时另记 AVKit 对画面和原生控件的排布。轻点唤回控件，确认返回键在右侧且位置一致，逐一检查悬浮按钮与原生音量、投放、快进和进度条的点击区域。实际点按音量键，确认没有误退或切集，再恢复初始状态。控件显隐和错误提示都应保持播放器尺寸与位置。另测长按倍速、VoiceOver 和镜像布局。
- **D06 单集视频**。分别从作品详情、历史、下载和只有一个视频附件的帖子进入，检查没有常驻标题栏、分集按钮和多余翻页入口。轻点信息按钮查看片名和可用线路。上下滑动保持当前视频，浮层收起后边缘返回仍回到原来的页面。
- **D06 短剧切集**。用四集演示剧，分集 ID 与目录顺序不同。合上时点「下一集」，展开后打开「选集」，等几秒再跳到末集，半开时点「上一集」。核对首尾按钮、选中标记、进度、暂停意图和侧滑返回。原生画面另测浮层收起后上滑、下滑、短滑取消和边缘返回。半开后暂停，拖动原生进度条，再切到下一集并切回，核对时间码、滑块和保存秒数一致。只看过第 1、4 集时，从历史续播第 4 集应能切到第 3 集。延迟或拒绝下一集，检查原集仍可操作，退出后不会因响应到达重新打开播放器。下载仅在本地可用剧集之间切换。

这些场景的诊断与样例只用于独立的测试副本。恢复主工程后再运行导航冒烟，并确认产物不含样例、启动开关和测试探针。

### 综合验收与复测

在列表和详情分别检查文本标签、单个带搜索条件的标签和分组标签。点击后应保留原始关键词和筛选值，标签顺序与命名空间应保持一致。缺少名称或分组结构错误时应报告解析错误。

每轮保留改动前的 App 源码副本，使用同一组离线数据、构建配置和模拟器重放。单列入口、应用内分栏、系统分屏分别记录。一次单项复测只能更新对应场景的结论。

| 场景 | 检查方法 |
| --- | --- |
| D02 八语言 | 四个标签逐一进入后返回搜索。核对站点选择、取消和返回的本地化名称。部分语言的「我的」和工具栏「更多」同名，应根据控件所属容器或标识定位。检查发现页的翻译和刷新操作没有截字或重叠，刷新图标有读屏名称。收藏的未读数、下载状态应与徽标设置一致 |
| D02 多语言搜索 | 外屏横向、最大辅助字号。打开[目标语言表单](../../clients/apple/App/AggregateSearchPage.swift)，滚过完整的翻译说明，切换列表中部的语言。iOS 27 起检查滚动后取消和确认仍然可用。确认前改变姿态，模拟保存失败，确认可继续修改。取消后仍显示原查询。离线验证须阻止真实翻译请求 |
| D03 部分失败 | 在同一次提交里让一个来源失败，另一个返回结果。在失败区重试，再从成功区打开作品，核对成功来源的请求次数和详情身份 |
| D08 窗口保护 | 分别在搜索详情、下载设置、批量删除确认框及播放中触发保护。[窗口遮挡](../../clients/apple/App/ParkApp.swift)由当前窗口管理。核对正文、弹层和输入在画面、触摸和辅助功能树中都不可用。恢复后应能取消删除并保留勾选，视频保持暂停。模拟捕获状态、实际录屏、后台快照和应用锁认证各自记录 |
| D08 无痕冷启 | 在隔离库预置第 7 页，进入无痕读到第 8 页，退出后终止进程。冷启必须打开原来的测试库，禁用重新填充样例，核对第 7 页及写入次数 |
| D09 普通设备 | 在没有铰链的普通 iPhone 上边缘返回，在 iPad 上改选相邻作品，两者切标签再返回。单独记录阅读、播放以及 macOS 宽窄窗口的结果，区分直接驱动路由和点击操作 |

辅助功能审计需要逐项核对问题清单与实际画面。用例收集了审计问题后正常结束，仍应单列未解决的提示。折叠性能抽样可在同一详情上重复全开、半开、合上，检查选中标记、详情和请求次数，再比较峰值内存与 CPU 时间。计时包含自动化等待，真机流畅度和持续负载按下文的性能步骤另测。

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

首次启动成功只说明进程已创建。检查实际界面和可操作性。在 Xcode 27.3 和全新 iOS 27.3 模拟器上，使用 `CODE_SIGNING_ALLOWED=NO` 构建后安装，首次启动仅显示「重试」。保留上例的默认模拟器签名后能显示首次提示。仅编译检查时使用的无签名产物不用于交互验收。

Duo 有多个显示屏，先用 `xcrun simctl help io` 检查当前参数。若未指定显示屏，按工具返回的清单选择当前亮起的屏幕。此次在 Xcode 27.3 上观察到外屏为 `1`、内屏为 `3`，换设备后重新核对。以下命令在页面就绪后使用，先将 `DUO_DISPLAY` 设为核对过的编号。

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
2. 使用隔离的演示库，测试计划区分语言、地区与配置。同一次开合往返只启动一次 App。D08 冷启用例应在终止进程后重新打开同一演示库。已有标识包括 `aggregate-keyword`、`aggregate-submit`、`search-translation-en`、`search-translation-confirm`、`shelf-search`、`shelf-select`、`shelf-filter`、`download-select`、`download-delete`、`category-name`、`reader-viewport`、`reader-page-7`（双页时）、`reader-progress`、`novel-show-controls`、`movie-player`。优先给缺失的返回、列表选中、详情和进度增加稳定的非敏感标识。不要用屏幕坐标、用户标题或文本语言定位。[测试计划与本地化截图](https://developer.apple.com/documentation/xcode/creating-screenshots-of-your-app-for-localizers)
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
