# Keylane 全仓库功能跟踪

维护基线为 2026-11-21 的 `dev` 提交 [9e73f01](https://github.com/Acckion/Keylane/commit/9e73f014ea7b38ff0bff3c4f34010d73e865cbce)。长期目标是逐步覆盖 Raycast 的功能，优先跟进 macOS 桌面体验。核对范围包含当前 Raycast 官方手册、仓库实现、模块文档和在途 PR。

这份总表记录当前实现与剩余工作。[TODO](TODO.md) 继续保存细项差异、历史排期及验收用例，模块文档保存设计和验证证据。[历史功能清单](archive/FEATURES.csv) 保留原始计划。发现状态冲突时，核对代码和 PR 后更新本表，并在旧条目旁注明日期及新证据。

## 状态与维护方式

| 字段 | 含义 |
| --- | --- |
| 已实现 | 该行限定的能力已合入基线，证据列可定位到实现或模块说明 |
| 部分实现 | 已有可运行部分，剩余差异列继续追踪 |
| 未实现 | 已核对的文档明确列为未接入，或仍只有占位入口 |
| 待核对 | 已收录参考能力，尚无足够依据确认现状及完整差异 |
| 评估中 | 存在实验或方案，尚未形成当前基线中的可用功能 |
| 待合并 | 仅在在途 PR 中，合并后再核对实现状态 |
| 待确认范围 | 已收录长期目标，但涉及此前范围决定或额外平台，开发前确认 |

实现状态与验收状态分别记录。“已有验证记录”表示证据列有自动化或隔离原生验证，安装版、真实权限或账户的剩余场景仍看对应记录。“待核对”不等同于已经确认缺失。暂不计算整体完成百分比，表中各行的工作量不同。

每个功能保留稳定编号。后续 PR 在说明中引用编号，更新实现状态、剩余差异、验收证据和日期。只有合入目标基线后才能将“待合并”改为“已实现”或“部分实现”。完成一个入口时，同步核对主搜索、独立页面、设置、菜单、热键、权限和重启后的行为。

## 启动器、搜索与键盘

参考 [搜索](https://manual.raycast.com/search-bar)、[操作面板](https://manual.raycast.com/action-panel)、[别名与热键](https://manual.raycast.com/command-aliases-and-hotkeys)、[Hyper Key](https://manual.raycast.com/hyper-key) 和 [v2 功能](https://manual.raycast.com/new-in-v2)。

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| BASE-01 | 主搜索、应用/文件/命令统一检索 | 部分实现 | [命令与文件独立排名](ROOT-SEARCH-STREAMS.md)待合并与实机验收；持续核对排序、收藏、备用命令、中文输入与性能；查询合并及名称准备复用待合并；整行原生点击修复已合入；候选权限复用与后台排序已合入；普通命令行轻量点击、紧凑模式首屏建议预加载待合并，日用交互待验收 | 已有验证记录；[架构](LAUNCHER-ARCHITECTURE.md)、[查询调度](SEARCH-WORK-COALESCING.md)、[细项](TODO.md) |
| BASE-02 | 紧凑模式、展开/收起、横向页面切换 | 已实现 | 实际键盘、减少动态效果、多显示器回归 | 静止时玻璃间隙的窗口截图回归通过。前台动画节拍、固定展开视口与纵向滚动修复待合并，新版帧时间待验收；同一玻璃表面连续展开的修复待合并；窗口内空白点击保护待合并（[点击验证](LAUNCHER-CLICK-REGIONS.md)）；[交互](LAUNCHER-COMPACT-NAVIGATION.md)；草稿 #304 的脚本参数、共享表单动作与下载状态迁移待合并，见[公共 UI 验收](LAUNCHER-FORM-UI-PLAN.md) |
| BASE-03 | 标准操作面板、菜单搜索与键盘导航 | 部分实现 | 所有内置及第三方入口逐项接入公共组件；默认主题与返回按钮的中性玻璃修复待合并；表单菜单扩大和首次菜单外点击只收起菜单的修复待合并 | 已有验证记录；[架构](LAUNCHER-ARCHITECTURE.md) |
| BASE-04 | 命令别名、热键、启用状态 | 部分实现 | [通用录制器](MODIFIER-SHORTCUTS.md) 已合入 #293；Launcher「编辑命令」可改别名及快捷键并定位设置（#292 待合并），待验收实体键盘、IME、可见高亮及安装版快捷指令首次分组定位 | [命令设置](../Sources/Keylane/ShortcutSettingsPreferences.swift)、[Launcher 编辑器](../Sources/Keylane/CommandActionEditor.swift)、[隔离回归](../scripts/verify-command-action-editor.sh) |
| BASE-05 | Hyper Key、双击与导航绑定 | 部分实现 | F1–F12 作为 Hyper Key 来源待合并，Caps Lock 灰显；核对实际键盘与 Secure Input | [手势与 Hyper Key](MODIFIER-SHORTCUTS.md) 实机待验收；[历史清单](archive/FEATURES.csv) |
| BASE-06 | 设置全文搜索、定位到模块与命令 | 已实现 | 新增设置页持续补搜索关键词与定位锚点 | [设置入口](../Sources/Keylane/Settings.swift) |
| BASE-07 | 共用菜单栏条目与生命周期 | 已实现 | 新模块复用登记、更新、注销和可见性设置 | 已有实机及隔离记录；[菜单栏](MENU-BAR-CALENDAR.md) |
| BASE-08 | 主题与自定义主题导入/共享 | 待合并 | Theme Studio 三栏编辑、滚动交互预览、深浅色分配、JSON/链接导入共享已在功能分支实现；使用 Keylane 自有主题格式，完整安装版验收仍待完成 | [实现与验证](features/THEME-STUDIO.md)、[issue #196](https://github.com/Acckion/Keylane/issues/196)、[PR #220](https://github.com/Acckion/Keylane/pull/220)；已通过隔离交互、341 项 Swift 与 27 项脚本测试，本机安装与签名已核对；审查增加紧凑栏主题透明间隙与独立表面回归 |
| BASE-09 | 通用动态占位符及修饰符 | 部分实现 | 片段、快捷链接分别支持部分语法，核对共用解析与完整修饰符 | [片段](SNIPPETS.md)、[快捷链接](QUICKLINKS.md)、[参考](https://manual.raycast.com/dynamic-placeholders) |
| BASE-10 | 首次引导、权限、辅助使用与本地化 | 部分实现 | 持续核对默认状态、拒绝/撤销、VoiceOver、对比度和中文输入 | [协作规范](../AGENTS.md)、[架构](LAUNCHER-ARCHITECTURE.md) |
| BASE-11 | 启动/查询性能、内存与后台生命周期 | 部分实现 | 使用可重复工作负载，分别记录耗时、内存与功能回归；有界查询调度、动态元数据与公共缓存预算待合并；启动器滚动热路径与动画节拍已修复、待合并与实机验收；长期能耗与平均内存仍待验收 | [历史验证证据](evidence/)、[查询调度](SEARCH-WORK-COALESCING.md)、[细项](TODO.md) |

## 应用、文件与个人资料

各行仅记录指定能力。模块级“部分实现”还包含未闭环的使用场景，细项差异沿用 [TODO](TODO.md)。

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| APP-01 | 应用发现、拼音搜索、收藏及刷新 | 部分实现 | 新安装更新及共享实时监听修复待合并；外置/网络卷、扫描深度和失效路径继续验收 | [应用生命周期](APPLICATION-LIFECYCLE.md)、[Raycast](https://manual.raycast.com/applications) |
| APP-02 | 应用正常退出、卸载与残留预览 | 部分实现 | 应用差异、拒绝权限及残留范围逐项验收 | [卸载](UNINSTALL-PREVIEW.md) |
| APP-03 | 按应用闲置自动退出 | 部分实现 | 各应用保存对话框、退出拒绝和重启恢复实测 | [生命周期](APPLICATION-LIFECYCLE.md)、[Raycast](https://manual.raycast.com/auto-quit) |
| FILE-01 | 文件检索、筛选、预览与文件信息 | 部分实现 | 首页默认只查文件名并保留正文开关、文件页每批 100 项待合并；Spotlight 正文查询与移除自动补录已合入 #300，隔离回归已通过，安装版待复验；搜索范围、排序和大型目录继续对照；索引清理与事务计数已合入；重启恢复、正文队列和查询合并已合入；按卷启动恢复已合入 #247，短词查询提速已合入 #285，遮挡时延后刷新文件结果已合入 #286；动态元数据调度待合并；浅层增量写入去重、回放压缩、空历史扩窗和检查点归属修复待合并，安装版长期能耗待复验 | [细项](TODO.md)、[查询调度](SEARCH-WORK-COALESCING.md)、[增量写入](INDEX-INCREMENTAL-WRITES.md)、[启动恢复](FILE-INDEX-RESTART.md)、[Raycast](https://manual.raycast.com/file-search) |
| APP-03 | 按应用闲置自动退出 | 部分实现 | 无待退出应用时不再定时唤醒（待合并，AppKit 夹具）；各应用保存对话框、退出拒绝和重启恢复实测 | [生命周期](APPLICATION-LIFECYCLE.md)、[Raycast](https://manual.raycast.com/auto-quit) |
| FILE-01 | 文件检索、筛选、预览与文件信息 | 部分实现 | 首页默认只查文件名并保留正文开关、文件页每批 100 项待合并；Spotlight 正文查询与移除自动补录已合入 #300，隔离回归已通过，安装版待复验；搜索范围、排序和大型目录继续对照；索引清理与事务计数已合入；重启恢复和正文队列拆分已合入，查询调度待合并，安装版长期能耗待复验 | [细项](TODO.md)、[Raycast](https://manual.raycast.com/file-search) |
| FILE-02 | 文件打开方式、分享、复制、定位等动作 | 部分实现 | 真实分享服务、取消、权限与焦点验收 | [细项](TODO.md) |
| FILE-02-a | 文件列表拖出复制（文件搜索、剪贴板、下载） | 已实现，待合并 | 原生手势和临时文件隔离验证；安装版拖到 Finder 待验收 | [实现与验证](LIST-FILE-DRAG.md) |
| CLIP-01 | 剪贴板历史、持久化、搜索及 OCR | 部分实现 | OCR 候选查询优化待合并；真实跨应用粘贴、采集边界和隐私设置回归 | [实现](../Sources/Keylane/ClipboardActions.swift)、[细项](TODO.md)、[Raycast](https://manual.raycast.com/clipboard-history) |
| SHOT-01 | 截图/录屏管理、OCR、搜索与文件动作 | 部分实现 | 局部事件入架修复待合并；截图列表单项更新性能优化待合并；跨应用分享、粘贴、云盘和权限验收 | [截图](SCREENSHOTS.md)、[Raycast](https://manual.raycast.com/screenshots) |
| SHOT-02 | 截图捕获入口 | 已实现 | 核对不同捕获方式、快捷键及输出选择 | [截图](SCREENSHOTS.md) |
| SHOT-03 | 截图标注与图片编辑 | 待核对 | 原长期计划保留，先确认编辑器现状和工具清单 | [原计划](archive/FEATURES.csv) |
| SHOT-04 | 屏幕区域长截图 | 待合并 | 手动滚动自动识别与自动滚动已接入；#281 修复前台目标、控制条及导出恢复；固定栏须避开，安装版权限与跨应用验收待完成 | [滚动截图](SCROLLING-SCREENSHOTS.md) |
| CAL-01 | 日程浏览、筛选、菜单栏与入会 | 部分实现 | 会议客户端、实际邀请状态、自动入会及唤醒验收 | [日历](MENU-BAR-CALENDAR.md)、[差异](TODO.md)、[Raycast](https://manual.raycast.com/calendar) |
| CAL-02 | 新建/编辑日程、提醒、受邀人与空闲时间 | 部分实现 | 多账户邀请送达、重复事件和回复邀请动作 | [差异](TODO.md) |
| CONTACT-01 | 联系人搜索、字段动作及系统通讯录集成 | 部分实现 | 真机首次授权、编辑与删除等操作边界复核 | [模块](../Sources/Keylane/ContactsLauncherModule.swift) |
| NOTE-01 | Apple 备忘录搜索、新建与原生编辑 | 部分实现 | 常用账户、授权恢复和安装版快捷键验收 | [Apple 备忘录](APPLE-NOTES.md) |
| NOTE-02 | Raycast Notes 式独立笔记体验 | 待确认范围 | 现有选择是集成 Apple 备忘录，单独记录笔记/浮窗/同步差异 | [当前方案](APPLE-NOTES.md)、[Raycast Notes](https://manual.raycast.com/notes) |
| LINK-01 | 快捷链接集合、参数、标签、置顶及迁移 | 部分实现 | 网站图标、模板、浏览器标签及临时打开方式 | [快捷链接](QUICKLINKS.md)、[差异](TODO.md)、[Raycast](https://manual.raycast.com/quicklinks) |
| LINK-02 | Safari、Chrome、Edge 本机书签搜索 | 待合并 | 搜索、筛选、打开及复制网址；已安装版的 Safari 权限与浏览器打开待验收 | [浏览器书签](BROWSER-BOOKMARKS.md) |
| SNIP-01 | 文字片段、富文本、缩写与动态字段 | 部分实现 | 应用兼容性、中文输入法、Secure Input 与字段语法对照 | [片段](SNIPPETS.md)、[Raycast](https://manual.raycast.com/snippets) |

## 系统、工具和窗口

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| TOOL-01 | Apple 快捷指令发现、运行、别名及热键 | 部分实现 | 图标读取不再启动系统 App（修复待合并）；实际指令执行、授权撤销与输入输出边界待验收 | [细项](TODO.md)、[实现](../Sources/Keylane/NativeUtilities.swift) |
| TOOL-02 | 计算器、单位和汇率换算 | 部分实现 | 核对自然语言、金融与更多函数/数据能力 | [换算](CALCULATOR-CONVERSIONS.md)、[对照](CALCULATOR-PARITY.md)、[Raycast](https://manual.raycast.com/calculator) |
| TOOL-03 | 系统词典查询 | 部分实现 | 启用词库差异、真实按键与字典跳转 | [细项](TODO.md) |
| TOOL-04 | Emoji 与符号搜索、常用、复制/粘贴 | 部分实现 | 实体按键、组合字符和跨应用粘贴验收 | [细项](TODO.md)、[Raycast](https://manual.raycast.com/emoji-symbols) |
| TOOL-05 | 脚本命令发现、参数、输出、取消与超时 | 部分实现 | 编译 AppleScript、Inline 调度、备用命令与环境差异 | [脚本](SCRIPT-COMMANDS.md)、[差异](TODO.md)、[Raycast](https://manual.raycast.com/script-commands) |
| TOOL-06 | Run 独立快速运行能力 | 待核对 | 单独调查，现有脚本执行不直接代表覆盖 Run | [Raycast Run](https://manual.raycast.com/run) |
| TOOL-07 | 系统动作与系统设置入口 | 部分实现 | 对照完整命令目录，逐项核对系统版本和硬件限制 | [动作](SYSTEM-ACTIONS.md)、[设置](SYSTEM-SETTINGS.md)、[Raycast](https://manual.raycast.com/system-commands) |
| TOOL-08 | 应用自身命令、相机、更新日志 | 已实现 | 摄像头/跨设备相机与相关权限安装版验收 | [应用工具](APP-UTILITIES.md) |
| WIN-01 | 切换窗口、搜索当前应用菜单 | 部分实现 | 全屏、多显示器、Spaces 与不可访问菜单 | [导航](NAVIGATION.md)、[Raycast](https://manual.raycast.com/navigation) |
| WIN-02 | 分屏、跨屏、网格、间距和恢复 | 部分实现 | 实体多显示器、窗口最小尺寸和系统差异 | [窗口管理](WINDOW-MANAGEMENT.md)、[Raycast](https://manual.raycast.com/window-management) |
| WIN-03 | 自定义窗口命令、布局编辑及保存 | 部分实现 | 应用匹配、启动参数、恢复及布局导入格式对照 | [窗口管理](WINDOW-MANAGEMENT.md) |
| FOCUS-01 | 专注会话、应用/网站分类与临时放行 | 部分实现 | 菜单六行可见、共享搜索与菜单外点击修复待合并，安装版待验收；浏览器真实权限、版本兼容及恢复记录实机验收 | [Focus](FOCUS.md)、[Raycast](https://manual.raycast.com/focus) |
| FOCUS-02 | 系统专注过滤条件联动 | 部分实现 | 设置中的入口与真实系统触发待验证 | [Focus](FOCUS.md) |
| FOCUS-03 | Focus 的 AI、Shortcuts 动作和 deeplink | 未实现 | 模块说明明确尚未接入，逐项定义入口与确认行为 | [Focus 边界](FOCUS.md) |
| GAME-01 | Games | 待核对 | 先列出参考游戏与命令，再决定实施批次 | [Raycast Games](https://manual.raycast.com/games) |
| GAME-02 | Typing Practice | 待确认范围 | 此前用户明确排除，保留记录，开发前确认是否重新纳入 | [历史决定](TODO.md) |

## AI、翻译与听写

聊天、工具、上下文、提供商和扩展 API 的支持分别记录。内置模块工具可运行时，仍需单独确认第三方扩展工具和 MCP。

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| AI-01 | Quick AI、备用查询与聊天切换 | 部分实现 | 根搜索及全局热键、共享草稿、实际模型错误和取消验收 | [AI Chat](AI-CHAT.md)、[参考](https://manual.raycast.com/ai/quick-ai) |
| AI-02 | AI Chat、历史、分支、归档、搜索与导出 | 部分实现 | 按最新界面和运行层逐项核对，持续验证旧会话恢复 | [聊天清单](AI-CHAT-REFERENCE-CHECKLIST.md)、[参考](https://manual.raycast.com/ai/ai-chat) |
| AI-03 | 项目、指令、会话归组与附件目录 | 部分实现 | 项目跨会话上下文、自动归档和工作目录语义待对照 | [聊天清单](AI-CHAT-REFERENCE-CHECKLIST.md)、[参考](https://manual.raycast.com/ai/projects) |
| AI-04 | 附件、选中文字、日历及截图文字上下文 | 部分实现 | 统一上下文发现、来源权限与迟到结果处理；关注 PR #212 | [聊天清单](AI-CHAT-REFERENCE-CHECKLIST.md)、[在途 PR](https://github.com/Acckion/Keylane/pull/212) |
| AI-05 | Screen Awareness 的窗口/区域/整屏视觉上下文 | 待合并 | 图像文件、单窗口/窗口内区域的 AX+OCR+视觉模型已实现并合成验证；真实应用/权限待实机验收，整屏/跨窗口区域及 CLI 图像后续支持 | [PR #229](https://github.com/Acckion/Keylane/pull/229)、[视觉上下文](AI-VISUAL-CONTEXT.md)、[参考](https://manual.raycast.com/ai/screen-awareness) |
| AI-05-a | 辅助功能窗口文字与视觉传输 | 待合并 | 共享附件/历史和 HTTP 图像编码；独立 AX 文字入口不依赖屏幕录制；新增 4 项核心视觉测试、8 条模拟视觉协议与旧会话/听写回归通过；当前全集测试见 PR | [架构与验证](AI-VISUAL-CONTEXT.md) |
| AI-06 | AI 润色、摘要及自定义文本命令 | 部分实现 | 选区、输出替换、模型切换和命令导入完整验收 | [实现](../Sources/Keylane/AITextCommandLauncher.swift)、[参考](https://manual.raycast.com/ai/ai-commands) |
| AI-07 | 模型、API Key、自定义提供方和 YAML | 部分实现 | 特殊云资源和多凭据提供方的一键配置仍有缺口 | [提供方](AI-PROVIDERS.md)、[参考](https://manual.raycast.com/ai/custom-providers) |
| AI-08 | 自动发现/缓存模型、失效恢复与任务路由 | 已实现 | PR #302 的 API Key 保存后同步及目录访问检查待合并，真实账户及服务商差异继续验收 | [模型目录](AI-PROVIDER-CATALOG.md) |
| AI-09 | 本地模型 | 部分实现 | 已有 Ollama 等连接方式。PR #302 的自动发现与按需加入待合并，真实服务及模型能力待验收 | [提供方](AI-PROVIDERS.md)、[参考](https://manual.raycast.com/ai/local-models) |
| AI-10 | ChatGPT / Claude 订阅接入 | 部分实现 | 账户变化、CLI 版本、授权与实际使用量验收 | [提供方](AI-PROVIDERS.md)、[参考](https://manual.raycast.com/ai/bring-your-own-subscription) |
| AI-11 | 内置工具调用、结果展示与确认 | 部分实现 | 各模型协议及只读/有副作用工具的运行闭环 | [共享架构](AI-CONVERSATION-ARCHITECTURE.md)、[工具实现](../Sources/Keylane/AIBuiltinTools.swift) |
| AI-11-a | 共用会话按模块选择工具能力 | 待合并 | 草稿 #226 在已合入 #215/#217/#223/#224 的 dev `37dac2e` 上收敛增量；目录按选择过滤，发送前冻结、选择改变取消审批，真实模型及安装版待验收 | [PR #226](https://github.com/Acckion/Keylane/pull/226)、[契约](AI-CAPABILITY-CONTRACT.md) |
| AI-11-b | 统一资源身份、快照与显式重新读取 | 已实现 | #227 已以 `8e439420` 合入 dev；稳定 URI 仅作身份，快照固定，运行期 reader 显式刷新，历史不恢复权限；保持临时引用/路径/分页协议 | [PR #227](https://github.com/Acckion/Keylane/pull/227)、[资源契约](AI-RESOURCE-CONTRACT.md) |
| AI-11-c | 选中模块的静态 AI 指令注入 | 待合并 | 前序 #226/#227 已合入；工具与说明同批冻结，发送边界复核，空集/总关闭不注入；权限与审批保持执行器判定 | [PR #234](https://github.com/Acckion/Keylane/pull/234)、[模块指令](AI-MODULE-INSTRUCTIONS.md) |
| AI-11-d | 结构化工具影响与审批上下文 | 待合并／策略待定 | #234 已合入；类型化描述、不可降级合并与公共审批上下文接通，保持现行审批行为；日历/应用列表是否新增逐次确认无明确答复，不由 Ready 推断 | [PR #235](https://github.com/Acckion/Keylane/pull/235)、[影响模型](AI-ACTION-IMPACT.md) |
| AI-12 | 各模块统一 AI 动作、文件与剪贴板入口 | 部分实现 | 当前模块样板继续扩展，其他来源见在途 PR | [模块 AI](AI-MODULE-ACTIONS.md)、[参考](https://manual.raycast.com/ai/ai-extensions) |
| AI-12-a | 聊天中的剪贴板与文件搜索引用工具 | 待合并 | PR #217 同步 dev `fc44e8b`；按路径与按引用协议分离，逐次确认，运行内/五分钟引用及来源校验；403+5 项 Swift、合成文件工具/会话、即时排除及发送前撤销回归通过，真实服务未验收 | [PR #217](https://github.com/Acckion/Keylane/pull/217)、[验证](AI-READ-TOOLS-VALIDATION.md) |
| AI-13 | 通用文件读写、目录操作等基础工具 | 部分实现 | #215 已合入 dev `9a51fd9`；仅根内一级不覆盖创建，目录移动后的不确定结果有合成回归；实机/真实提供商待验收 | [PR #215](https://github.com/Acckion/Keylane/pull/215) |
| AI-13-a | 文件工具 PDF、私有结果续读与索引衔接 | 已实现 | #224 已合入，逐页确认与 #217 搜索引用分开保留；真实提供商及安装版待验收 | [PR #224](https://github.com/Acckion/Keylane/pull/224)、[合成验证](AI-FILE-READING.md) |
| AI-13-b | Office、显式本机 OCR 与 Grep 正则 | 已实现 | DOCX/XLSX/PPTX 共用读取层；授权根 PDF 可显式 OCR；正则可选，旧 Office 格式及安装版待验收 | [PR #228](https://github.com/Acckion/Keylane/pull/228)、[实现与验证边界](AI-FILE-READ-ENHANCEMENTS.md) |
| AI-13-c | 文件编辑、移动、废纸篓与恢复 | 待合并 | 普通文件、授权根一级、逐次审批与持久恢复；审查修复原始备份选择、满额恢复记账及移动后撤权恢复身份；外部竞态不宣称版本原子比较；真实废纸篓、外部卷及安装版待验收 | [PR #236](https://github.com/Acckion/Keylane/pull/236)、[架构与边界](AI-FILE-MUTATIONS.md) |
| AI-13-d | AI 本地命令首批 | 待合并 | Chat 与 Quick AI 共用审批、过程展示；固定只读命令，逐次确认、超时／取消、退出码与输出上限；安装版及真实提供方待验收 | [本地命令](AI-LOCAL-COMMANDS.md) |
| AI-13-e | AI 读取公开网页 | 待合并 | Chat / Quick AI 共用逐次确认；匿名 HTTPS、固定公网地址、无跳转、超时和体积上限；正文不可触发本轮后续工具，真实网站/提供方待验收 | [公开网页读取](AI-PUBLIC-WEB-READ.md) |
| AI-14 | 片段/备忘录 AI、Emoji 语义推荐 | 待合并 | PR #214 待合并；同步已合入 #212 的 dev，片段模板/成功结果校验、备忘录附加授权与 Emoji 导入关键词已保留；383 项核心与 5 项提供方测试、合成 AI/Emoji/注册表及签名原生窗口回归通过，真实服务未验收 | [PR #214](https://github.com/Acckion/Keylane/pull/214) |
| AI-15 | AI 上下文与命令发现、剪贴板/截图动作 | 待合并 | PR #212 与现有上下文功能合并后逐项更新 | [PR #212](https://github.com/Acckion/Keylane/pull/212) |
| AI-16 | 第三方 AI Extensions 与自动选择工具 | 待核对 | 内置模块适配不等于第三方扩展协议兼容 | [扩展边界](RAYCAST-COMPATIBILITY.md)、[参考](https://manual.raycast.com/ai/ai-extensions) |
| AI-17 | MCP 客户端及 Keylane MCP 服务端 | 待核对 | 两个方向分别调查传输、发现、授权及宿主动作 | [参考](https://manual.raycast.com/ai/model-context-protocol) |
| AI-17-a | AI MCP 只读资源基础 | 已实现 | 已合入 #268；Chat / Quick AI 共用逐次确认和撤销；静态单一文本资源，合成传输；生产默认不启用，真实服务范围待定 | [MCP 只读资源](AI-MCP-READ.md) |
| AI-17-b | MCP 匿名 HTTPS 适配器 | 待合并 | 2025-11-25 无状态只读；JSON／单次 POST SSE；默认未装配。真实端点、资源、接收模型与网络验收待定 | [PR #275](https://github.com/Acckion/Keylane/pull/275)、[MCP 传输边界](AI-MCP-READ.md) |
| AI-17-c | MCP 正文接收方许可 | 待合并 | 精确匹配 HTTPS 模型连接、端点与模型标识，提交正文时禁止重定向；生产仍未启用 | [PR #275](https://github.com/Acckion/Keylane/pull/275)、[接收方边界](AI-MCP-RECIPIENTS.md) |
| AI-17-d | MCP 多资源静态白名单 | 待合并 | 同一服务最多 16 项、逐项绑定接收方；每轮只公布当前模型获准项；不发现、不启用真实服务 | [PR #275](https://github.com/Acckion/Keylane/pull/275)、[MCP 只读资源](AI-MCP-READ.md) |
| AI-17-e | MCP 公网连接约束 | 待合并 | 批准后解析一次，私有/特殊/本机地址拒绝，固定公网 IPv4、保留 TLS 域名校验；禁止代理、重定向、地址回退 | [PR #275](https://github.com/Acckion/Keylane/pull/275) |
| AI-17-f | MCP 读取全程超时 | 待合并 | 独立计时覆盖首次授权复核、传输和交付前复核；测试合成权限回调停滞及丢弃正文 | [PR #275](https://github.com/Acckion/Keylane/pull/275) |
| AI-18 | Skills 发现、加载与执行 | 未实现 | 现有入口说明尚未接入，需实现运行层与权限 | [入口实现](../Sources/Keylane/AIChatCapabilitySection.swift)、[参考](https://manual.raycast.com/ai/skills) |
| AI-19 | Agents 可复用角色与配置 | 待合并 | Quick AI 与 AI Chat 共用本机角色配置、默认模型及工具白名单，沿用现行审批；无后台执行，安装版和真实模型待验收 | [基础 Agents](AI-AGENTS.md) |
| AI-20 | 定时/触发式 AI Automations | 待核对 | 调查持久调度、离线、重启、权限和结果通知 | [参考](https://manual.raycast.com/ai/automations) |
| AI-21 | 个性化 Profile 与跨会话 Memory | 待核对 | 分开记录用户主动配置、自动记忆及查看/删除入口 | [参考](https://manual.raycast.com/ai/personalization) |
| AI-22 | 长会话上下文压缩与自动续接 | 部分实现 | 已有 32 KB 提交上限与 64 KB UTF-8 正文窗口，只发送最近可容纳的完整轮次，不裁剪本地历史；双入口合成夹具覆盖边界、草稿与附件。未实现摘要、按模型 token 预算装配及自动续接，真实提供方待验收 | [共享会话架构](AI-CONVERSATION-ARCHITECTURE.md) |
| AI-23 | 双向实时语音对话 | 待核对 | 语音听写已接入；实时语音会话能力另行核对 | [聊天清单](AI-CHAT-REFERENCE-CHECKLIST.md)、[听写](DICTATION.md) |
| AI-24 | 扩展提供的模型与模型能力声明 | 待核对 | 独立核对扩展模型登记、任务能力与宿主路由 | [提供方](AI-PROVIDERS.md)、[参考](https://manual.raycast.com/ai/extension-models) |
| AI-25 | AI 数据、凭据及隐私控制 | 部分实现 | 已有本机凭据与账户范围控制，逐项核对内容保留、删除和云服务政策展示 | [提供方](AI-PROVIDERS.md)、[参考](https://manual.raycast.com/ai/raycast-ai-privacy-security) |
| TRANS-01 | 多服务商翻译、自动翻译与语言切换 | 部分实现 | 实际服务、语言检测、超时与订阅连接验收 | [翻译](TRANSLATOR.md)、[参考](https://manual.raycast.com/translate) |
| TRANS-02 | 自定义语言对命令与替换选中文字 | 部分实现 | 真实目标应用、选区变化及失败反馈 | [翻译](TRANSLATOR.md) |
| DICT-01 | 云端听写、模型配置、历史与重试 | 部分实现（OpenRouter 修复待合并） | 专用转写目录、能力识别与旧缓存补全已补齐；真麦克风、云端服务、跨应用输出和权限仍待验收 | [听写](DICTATION.md)、[参考](https://manual.raycast.com/ai/dictation) |
| DICT-02 | 术语、个性化、按应用/网站样式及统计 | 部分实现 | 实际应用识别、样式匹配和转写质量验收 | [听写](DICTATION.md) |
| DICT-03 | 本地离线听写 | 未实现 | 模块说明明确尚未接入，需确定识别引擎及资源生命周期 | [听写边界](DICTATION.md) |

## 扩展平台

参考 [扩展手册](https://manual.raycast.com/extensions) 和 [开发者 API](https://developers.raycast.com)。逐个公开 API 的进度以 CSV 为准，更新此总表时保留原始证据与状态。

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| EXT-01 | 扩展发现、安装、启用、卸载与生命周期 | 部分实现；目录快照事务已随 #223 合入 | 固定真实扩展样本持续回归；#222 商店与 macOS 运行迁移见 EXT-01-a，安装版待验收 | [兼容范围](RAYCAST-COMPATIBILITY.md) |
| EXT-01-a | 无 VM 的 macOS 扩展构建与运行迁移 | M1 已合入 #241，受限运行与商店集成待合并 #261 | 签名构建、Darwin依赖、schema2资源收据、受保护安装／更新／恢复完成；受限JSC，原Node仍blocked。M2 进展：无界面命令准入、真实签名 JavaScriptCore 进程与同宿主撤销已验证，签名测试宿主的统一调度和单配置互斥已验证，普通偏好、提示和文本复制的首方能力桥已验证，Launcher 与原生动作已接线，支持显式启用的传统钥匙串签名预览。扩展商店、首次配置确认和安装后命令登记已接线。正式签名配置、公开扩展安装与交互实测，以及跨宿主撤销转发待完成。M3–M5未开始，性能预算未验收。草稿 #261 已接入逐命令审核、受保护模型授权、逐次批准与一次性发送，尚无公开扩展获 AI 发送权限，真实模型和安装版待验收 | [设计](MACOS-EXTENSION-RUNTIME.md)、[M1终审](MACOS-BUILD-M1.md)；草稿 #304 的数字选值、键盘焦点、页面级反馈与日期控件迁移待合并，实机输入法与跨窗未验，见[公共 UI 验收](LAUNCHER-FORM-UI-PLAN.md) |
| EXT-02 | no-view / view / menu-bar 三类命令 | 部分实现；第 07 批菜单栏与生命周期待合并 | 固定 Work Time Countdown 和签名样板已覆盖，实际菜单交互与休眠计时未验收 | [第 07 批](MACOS-RAYCAST-API-PLAN.md#第-07-批菜单栏命令生命周期与深链) |
| EXT-03 | List / Grid / Detail / Form / Actions | 部分实现；第 05／06／08 批待合并 | 列表、详情、网格与表单已接入隔离运行路径；第 06 批补接原生焦点、字段重置、普通值记忆和 Markdown 编辑快捷键；第 08 批接通原生选择面板、提交及受限桌面动作，完整兼容和安装版实机待验收 | [API 表](RAYCAST-API-COVERAGE.csv)、[第 05 批](MACOS-RAYCAST-API-PLAN.md#第-05-批list-与-detail) |
| EXT-04 | 存储、网络、文件、系统工具和 Utilities | 部分实现 | 用公开契约和隔离运行证据缩小 partial 项 | [API 表](RAYCAST-API-COVERAGE.csv) |
| EXT-05 | 扩展 AI / Tool API | 未实现 | 当前兼容说明列为待覆盖，单独核对授权与执行 | [API 说明](RAYCAST-API-COVERAGE.md) |
| EXT-06 | OAuth 与依赖 OAuth 的命令 | 待确认范围 | 现有兼容目标明确列为例外，保留差异并在开发前确认范围 | [兼容目标](RAYCAST-COMPATIBILITY.md) |
| EXT-07 | 扩展商店、发布、更新与开发工具链 | 商店详情与单项重试、分类筛选与分组动作菜单、设置入口与统一命令管理待合并 | 分开调查本地开发、市场元数据、分发和版本更新 | [原型](EXTENSION-PROTOTYPE.md)、[开发者文档](https://developers.raycast.com) |

## 同步、发行与长期范围

| 编号 | 能力 | 实现状态 | 剩余差异与下一步 | 验收与证据 |
| --- | --- | --- | --- | --- |
| DATA-01 | Keylane 配置导出、预览冲突与恢复 | 部分实现 | 安装版恢复、旧数据和异常中断验收 | [配置迁移](CONFIGURATION-MIGRATION.md) |
| DATA-02 | Raycast 配置迁移 | 部分实现 | 基础配置已有；分类数据扩展见 DATA-02-a（待合并），尚非完整兼容 | [配置迁移](CONFIGURATION-MIGRATION.md)、[分类支持进度](RAYCAST-IMPORT-COVERAGE.md) |
| DATA-02-a | Raycast 分类数据导入、预览与启动恢复 | 待合并 | 片段、文本剪贴板、AI 只读历史/命令、Emoji、专注分类；笔记暂缓，未支持内容不保存；实际导入/重启/撤销待验收 | [PR #219](https://github.com/Acckion/Keylane/pull/219)；补充 12 个强制退出恢复场景及附件轮次回归；[范围及验证](RAYCAST-IMPORT-COVERAGE.md) |
| DATA-02-b | 分类迁移：校验与安装之间的目标占用保护 | 待合并 | 将校验快照中的目标缺失状态传入安装；意外出现的合法库拒绝覆盖并保留恢复记录；实机场景待验收 | [PR #225](https://github.com/Acckion/Keylane/pull/225)、[实现 d27da3f](https://github.com/Acckion/Keylane/commit/d27da3f)、[竞态回归与验证](RAYCAST-IMPORT-COVERAGE.md#校验至安装之间的目标占用竞态) |
| DATA-03 | 跨设备设置、聊天与剪贴板同步 | 待合并 | iCloud Drive 方案 PR #201，合并前不计为已有云同步 | [PR #201](https://github.com/Acckion/Keylane/pull/201)、[Raycast Cloud Sync](https://manual.raycast.com/cloud-sync) |
| DATA-04 | 完整用户数据备份与恢复 | 待核对 | 配置备份之外，核对聊天、历史、附件及冲突恢复范围 | [配置边界](CONFIGURATION-MIGRATION.md)、[原计划](archive/FEATURES.csv) |
| RELEASE-01 | GitHub 更新检查、测试版渠道与更新日志 | 部分实现 | 真实下载/替换/重启、签名迁移和失败恢复验收 | [应用工具](APP-UTILITIES.md)、[发行](CI-RELEASE.md) |
| RELEASE-02 | Developer ID、公证与可信自动更新发行 | 部分实现 | 流程已有实现，实际凭据配置、发行包及端到端更新需独立验证 | [签名](SIGNING.md)、[发行](CI-RELEASE.md) |
| RELEASE-03 | Apple Silicon / Intel 双架构发行 | 待核对 | 当前常用包为 ARM64；Intel 与通用包需分别构建、运行及验收 | [原计划](archive/FEATURES.csv)、[发行](CI-RELEASE.md) |
| PLATFORM-01 | iOS 应用、键盘、Widgets、分享和 Shortcuts | 待确认范围 | 先记录独立移动客户端与桌面功能的依赖，开发批次待定 | [Raycast iOS](https://manual.raycast.com/ios) |
| PLATFORM-02 | Windows 版本 | 待确认范围 | Keylane 当前为 macOS 原生项目，跨平台目标单独确定 | [Raycast 平台说明](https://manual.raycast.com/) |
| PLATFORM-03 | iPhone 镜像应用发现/启动 | 评估中 | PR #109 / #125 为调查与实验，不等同于原生 iOS 客户端 | [PR #109](https://github.com/Acckion/Keylane/pull/109)、[PR #125](https://github.com/Acckion/Keylane/pull/125) |
| TEAM-01 | 组织共享、角色与私有扩展 | 待确认范围 | 此前暂不纳入当前批次，长期目标中保留，开发前确认 | [历史决定](TODO.md)、[Raycast Teams](https://manual.raycast.com/teams) |
| TEAM-02 | 企业 SSO、SCIM、MDM 和管理控制 | 待确认范围 | 调查所需服务、身份及设备管理基础设施，再确定批次 | [Raycast 企业功能目录](https://manual.raycast.com/) |
| SERVICE-01 | 账号、计费与 AI Credits | 待确认范围 | Keylane 当前以用户自己的模型连接为主，商业服务方案另定 | [提供方](AI-PROVIDERS.md)、[Raycast AI Credits](https://manual.raycast.com/ai/ai-credits) |
| EXTRA-01 | 暂存架、内容投放与桌面管理 | 部分实现 | 网格管理、显式关闭空架后保留、搜索中横向选卡待合并；真实 Finder 拖放待验收 | [暂存架](DROP-SHELF.md)、[PR #211](https://github.com/Acckion/Keylane/pull/211) |
| EXTRA-02 | 下载扩展及截图/下载自动入架 | 部分实现；独立分组、窗口避让和监听延迟优化已合入 | 真实下载完成识别、首次授权及自动投放安装版验收 | [下载联动](DOWNLOADS-SHELF.md) |

## 下一步执行

1. 开始一个模块前，先核对本表、对应模块文档、最新 dev 和未合并 PR，避免重复开发。
2. 从“部分实现”行的剩余差异拆出可验收任务，引用编号创建 Issue/PR。同一编号的独立子项可追加后缀，例如 `CAL-02-a`。
3. 对“待核对”行先调查官方手册及当前实现，再写清可观察的差异。需要产品决定的默认行为在开发前澄清。
4. 每次合并后，更新受影响的行、关联证据及下方维护记录。一次局部更新只调整已核对行，整表复核时再推进顶部基线。
5. 实机验收注明提交/版本、系统、入口、结果和剩余问题，链接脱敏证据。发布说明引用本次确实交付的条目。
6. 定期复查官方手册目录、新功能和更新日志，补充新能力及参考日期。功能总表、API 覆盖表和模块文档各自保留明确的核对范围。

## 维护记录

| 日期 | 范围 | 基线与证据 |
| --- | --- | --- |
| 2026-11-21 | 建立全仓库总表，纳入 macOS 功能、AI、扩展、同步、平台及长期项目 | dev `9e73f01`；Raycast 官方手册目录及专项页面；仓库模块文档；PR #201/#211/#212/#214/#215 当前均未合并 |
| 2026-11-21 | AI-13-a：新增 PDF 公共提取、请求内结果快照与续读、根内索引查询；保持待合并并记录 #215/#217 依赖 | 原批次基线 dev `2ad472e` + #215 `c87e260`（已被下方按 dev `9a51fd9` 的重整记录取代）；定向与合成验证见 [读取与续读](AI-FILE-READING.md)，无安装版/真实模型验收 |
| 2026-11-21 | DATA-02 / DATA-02-a：扩展 Raycast 分类迁移，独立列出待合并能力与未支持项目；PR #219 审查补充新库原子发布与附件轮次边界修复，12 个强制退出场景及同步 dev `8bacfa8` 后全量 349+3 项 Swift 测试通过，仍待合并 | 实现 `ca498f3`；全量 342 项 Core + 3 项 ProviderConfig、补充 14 项迁移专项、27 项 ReleaseTests、隔离原生流程与签名包校验通过；真实备份仅只读核对，未实机导入 |
| 2026-11-21 | EXTRA-01 暂存架网格审查修复待合并 | [PR #211](https://github.com/Acckion/Keylane/pull/211)，覆盖空架后续裁剪及存档恢复、搜索时横向选择；验收结果见 PR |

| 2026-11-21 | BASE-08：Theme Studio 及设置颜色隔离，标记待合并 | 功能分支 `feat/theme-studio`，[PR #220](https://github.com/Acckion/Keylane/pull/220)，`d414663` / `d8e5c96`；自动化与本机安装证据见 [模块记录](features/THEME-STUDIO.md)，用户最终验收仍待完成 |
维护记录：2026-11-21，BASE-01/BASE-11 搜索模块定向失效与逐条评分复用待合并；330 项 Swift 测试、27 项脚本测试、搜索集成及完整构建通过，实机性能待验收。见 [记录](SEARCH-INVALIDATION.md)。

维护记录：2026-11-21，AI-13 / PR #215 修复 Grep 的 CRLF 换行识别；使用文件后部匹配及混合换行合成样本回归；23 项定向 Swift 测试、27 项脚本测试通过，未安装验收。
| 2026-11-21 | BASE-08：修复紧凑自定义主题连成整块背景的审查问题 | [PR #220](https://github.com/Acckion/Keylane/pull/220)；原生窗口透明像素、独立表面、点击、减少透明度和展开渐显回归；旧行为对照能复现失败 |

维护记录：2026-11-21，BASE-03 页面 ActionSnapshot 公共契约及词典/文件/Emoji/表单样板、替代 Return 与页面会话作用域见 [PR #221](https://github.com/Acckion/Keylane/pull/221)（20a170c），待合并、未安装；完整构建、动作/会话、文件与 Emoji 隔离回归通过；见 [页面动作契约](PAGE-ACTION-CONTRACT.md)。

维护记录：2026-11-21，AI-13-a / PR #224 修复索引根目录 `.` 的披露验证及续读错误提前消费游标；新增失败后重试、满额替换与根目录分页回归，47 项定向 Swift 测试通过。
维护记录：2026-11-21，DATA-02-b：从 dev `8b2fa648` 独立提交 SQLite 安装预期状态修复，原 #219 的实现不重复携带。旧逻辑在隔离合成库中确定性复现覆盖；补丁不改变附件轮次处理；实现 `d27da3f`，独立补丁 [PR #225](https://github.com/Acckion/Keylane/pull/225) 已同步 dev `2ad472e`，全量 356+3 项 Swift、18 项迁移专项、12 个强制退出场景和 27 项 ReleaseTests 通过。验证结果见 [分类支持进度](RAYCAST-IMPORT-COVERAGE.md)。

维护记录：2026-11-21，AI-13 / PR #215 同步 dev `d99d1d9`，澄清仅不覆盖创建、授权目录对象身份与移动后结果不确定的边界；补测提交前拒绝、发布前后移动、目标竞争和不支持系统调用；28 项定向 Swift、6 组集成、27 项脚本测试通过，无真实模型/用户资料/安装验收。

维护记录：2026-11-21，AI-13 / AI-13-a：确认 #215 已合入 dev `9a51fd9`，#224 重整为 PDF/结果续读/受限索引增量；保留 #215 目录身份、不覆盖及结果不确定语义，补测续读取消与创建边界，54 项定向 Swift / 8 组隔离集成 / 27 项脚本测试通过；#226 的工具命名及待整合点见 [读取与续读](AI-FILE-READING.md)。

维护记录：2026-11-21，AI-13-a / PR #224 同步 dev `426b844`（#212），保留共享 AISettings 装配及 #215 最终创建范围；补强每页独立审批、拒绝后重试与审批期间撤权的合成回归，54 项定向 Swift、8 组文件工具集成、27 项脚本测试通过。准确整合提交与 CI 见 PR，不代表安装版或真实模型验收。
维护记录：2026-11-21，AI-14 / PR #214 同步 dev `426b844`（#212 已合入），剔除已进入基线的等价改动，仅保留片段、备忘录、Emoji 及必要公共结果支持；保留 Emoji 导入关键词共用加载和附件来源/权限代次检查。383 项核心 + 5 项提供方、27 项发行保障及合成 AI/Emoji/注册表/签名原生窗口回归通过，结果见 PR；不访问真实备忘录、模型或用户文件，未安装、未合并、未发布。

维护记录：2026-11-21，AI-13-a / PR #224 在验证期间跟随 dev 更新到 `886dcda`；仅保留已合入 #214 的源码与进度记录并解决总表冲突，不修改其他功能分支。此前 `e7f5821` 在 `426b844` 上的 Checks 已通过，新整合提交另行复验。

维护记录：2026-11-21，BASE-01/BASE-11 搜索模块定向失效与逐条评分复用已随 #218 合入 dev；330 项 Swift 测试、27 项脚本测试、搜索集成及完整构建通过，实机性能待验收。见 [记录](SEARCH-INVALIDATION.md)。

维护记录：2026-11-21，EXT-01/BASE-11 第三批 [PR #223](https://github.com/Acckion/Keylane/pull/223)（b55cca4，草稿）目录快照与运行激活分层，动态声明插入/替换/卸载及验证失败保留旧目录开发完成，待合并及安装版验收。前序 #218、#221，见 [目录事务](CATALOG-TRANSACTIONS.md)。

维护记录：2026-11-21，EXT-01 / PR #223 在 dev `fc44e8b` 上修复生命周期期间注册事件丢失的 P2，保留防重入并协调瞬时撤权、服务清理和最终状态；403 项 Swift、27 项脚本及目录集成通过。仍待合并，非安装版验收；见 [目录事务审查记录](CATALOG-TRANSACTIONS.md)。
维护记录：2026-11-21，AI-12-a / PR #217 同步 dev `fc44e8b`，去除 #212/#214 等价差异，保留已合入 #224 的 PDF/续读/受限索引工具。搜索引用使用独立名称和请求/五分钟有效期；补测暂停索引后即时排除目录的元数据隔离。#224/#226 分支未改，未访问真实文件、剪贴板或模型，未安装/合并/发布。

维护记录：2026-11-21，EXT-01 / PR #223 整合 dev `7f6a01b`（#217），保留 AI 工具运行域引用和功能代次快照，以及目录替换／卸载／重新启用的激活撤销；新增合成工具租约回归，验证结果见目录事务记录。仍待合并及安装版验收。

维护记录：2026-11-21，EXT-01-a / BASE-11：基于 dev `37dac2e` 与 #222 `c7b4197` 形成无 VM 的 macOS 扩展体系设计；区分 OS 沙箱可行性、模块生命周期、资源预算与兼容性，列出 M0–M5 迁移门槛。本次仅文档，未修改 #222/运行器、未实测或安装。

维护记录：2026-11-21，EXT-01-a / BASE-11：M0 首方 Apple Development 签名 helper/Node 探针生成 blocked 报告，保留共享容器与进程树失败；清理探针后代并记录未覆盖项。未接通第三方执行、未删除 VM，M1 暂不进入；验证与复验命令见设计第12节。

维护记录：2026-11-21，EXT-01-a / BASE-11 第二批 M0：固定签名槽位与posix_spawn候选完成合成实测，保留旧失败基线；新增用例确认跨槽位文件拒绝、FD关闭和普通组退出，但槽位复用残留、进程准入和detached逃离仍blocked。用户已确认继续严格隔离目标；不转受信模式、不恢复VM、不进入M1，见设计第13节。
维护记录：2026-11-21，DICT-01：`fix/openrouter-dictation`（实现 `a8ecc59`）补齐 OpenRouter 专用转写目录、能力元数据、旧缓存自动刷新与 JSON 音频上传，待合并。404 项 Swift、27 项发布脚本、听写及共享 AI 集成、arm64 Release 构建与 Apple Development 签名包校验通过，尚未安装；公开目录经共享运行时和选择器确认 30 个转写模型，未读取用户密钥或发送用户录音；验证边界见 [听写](DICTATION.md)。

维护记录：2026-11-21，EXT-01-a / BASE-11 第三批 M0：在dev `036cfd7` 上新增第一方受限JS对照，18项子检查通过，整体incomplete；记录启动约束与EOF监督正/负对照和Node兼容差异，不修改API覆盖计数、产品引擎或#222。保持严格隔离，M1未开始，见 [第三批记录](RESTRICTED-JS-M0.md)。

### 2026-11-21 图标与设置分组补齐（本分支）

涉及 BASE-03、BASE-06、BASE-08、APP-02、CLIP-01、SHOT-01、CAL-01、CONTACT-01、NOTE-01、LINK-01、TOOL-01、TOOL-02、TOOL-07、TOOL-08、AI-06、DICT-01、DICT-02、EXTRA-02。AI 设置移入内置扩展首位，补充下载与主题入口，并按命令用途区分图片。图标资源、映射、验证和后续预备资源登记于 [美术资源](ARTWORK.md)。安装版验收随该功能 PR 跟进。

维护记录：2026-11-21，AI-11-a / 草稿 #226 以已合入依赖的 dev `37dac2e` 重整，移除依赖等价差异；保留 `keylane_read_searched_file`、路径授权、PDF/分页及目录生命周期边界，仅新增会话模块能力选择与发送前冻结。隔离验证与精确头 CI 见原 PR，不安装/合并/发布。

维护记录：2026-11-21，AI-05 / AI-05-a / [PR #229](https://github.com/Acckion/Keylane/pull/229) 从 dev `37dac2e` 实现共享视觉附件、AX 窗口文字、单窗口/窗口内区域图像及 OCR 补充。纯合成验证，不读取真实应用/屏幕、不调用模型，未安装/合并/发布；边界见 [视觉上下文](AI-VISUAL-CONTEXT.md)。

维护记录：2026-11-21，AI-11-b / 草稿 PR #227（实现 49d08d0）在独立工作树推进统一资源身份/快照/重新读取；前序 #218/#221/#223/#226，快照固定与显式刷新语义经用户确认。精确测试/CI 证据在新 PR；未安装/合并/发布。

维护记录：2026-11-21，DICT-01：`fix/openrouter-dictation`（实现 `a8ecc59`）补齐 OpenRouter 专用转写目录、能力元数据、旧缓存自动刷新与 JSON 音频上传，待合并。404 项 Swift、27 项发布脚本、听写及共享 AI 集成、arm64 Release 构建与 Apple Development 签名包校验通过，尚未安装；公开目录经共享运行时和选择器确认 30 个转写模型，未读取用户密钥或发送用户录音；验证边界见 [听写](DICTATION.md)。

维护记录：2026-11-21，AI-05 / AI-05-a / PR #229 同步 dev `036cfd7`，保留 #230 的 OpenRouter 听写目录、上传协议与测试依赖；视觉请求和权限检查继续复用公共运行时，冲突仅合并进度记录与测试源码清单。当前集成验证见 PR。

维护记录：2026-11-21，AI-13-b / [PR #228](https://github.com/Acckion/Keylane/pull/228)，实现 `9e0c43e`：从 dev `37dac2e` 新建读取增强分支，Office/本机显式 OCR/行级正则共用现有授权、接收方确认与私有续读；保留 #215/#217/#224 行为，414+3 项全量、最终 12 项增强及文本框审查修复后的 66 项定向复验、9 组基础文件集成、签名隔离引用测试及 27 项发行保障检查通过；准确提交与 Checks 见 PR，未安装或调用真实模型。

维护记录：2026-11-22，EXT-01-a / BASE-11 第四批 M0：基于 dev `5c6d6aa4` 新增最小有界broker，17项签名双进程子检查通过；根仍为合成安装记录，不冒充Store收据验证。补测读／写撤权阶段、重放、限额和进程退出，整体incomplete；保留旧Node阻塞和严格隔离目标，未接产品运行器、未进入M1。见 [第四批记录](BROKER-M0.md)。

维护记录：2026-11-22，EXT-01-a / BASE-11 第五批 M0：修复截断头被当成正常EOF、截断回复后继续使用通道的缺口；新增19项首方签名异常传输／有界内存子检查及4项CI测试。17项broker与18项受限JS复测通过子集，整体仍incomplete。只读核对#222真实收据准入边界，未接产品、未进入M1；本分支待合并，见 [第五批记录](TRANSPORT-PRESSURE-M0.md)。

维护记录：2026-11-22，EXT-01-a / BASE-11 第六批M0（前序 `ea1980b6`）：原样编译#222 `c7b4197` 收据／注册表算法，20项签名首方制品及撤权子检查通过；禁用／替换须先确认旧helper退出，CAS失败不能恢复旧lease。修复内存采样退出竞态并保留存活观测失败拒绝，整体incomplete；本分支待合并，产品未接通、M1未开始，见 [第六批记录](RECEIPT-BRIDGE-M0.md)。

维护记录：2026-11-21，AI-13-c：用户明确本批包含直接编辑原件、移动与废纸篓；从 dev `37dac2e` 独立实现，保留旧不覆盖创建接口和逐次确认，新修改使用原生协调、版本检查、持久快照及不确定状态。实现 `3a04fde`，验证及 [PR #236](https://github.com/Acckion/Keylane/pull/236) 见下方与模块文档，未安装或访问用户资料。

维护记录：2026-11-21，AI-13-c 在工作期间同步 dev `01cee5a`（#228/#230 已合入），保留 Office/OCR/正则、OpenRouter 听写和现有审批结构；新增文件操作仍为独立增量，整合后的验证另行记录。

维护记录：2026-11-21，AI-13-c / PR #236 在 dev `e23edf81` 上完成整合；保留 #233 已验收图标。全量436+3、最终78项定向及完整应用构建、10组文件工具集成、签名隔离引用/附件及28项发行保障检查通过；真实废纸篓、用户资料、外部卷和提供方未验收，未安装/合并/发布。

维护记录：2026-11-23，EXT-01-a / BASE-11，前序 `c0a8ecb1`：同步dev `d6a3074c` 保留#226/#236；用户明确改用受限JSC候选。M0统一首方可行性验收通过，原Node复验仍blocked，兼容差异不改CSV计数。8组证据及后续阶段边界见 [M0终审](M0-ACCEPTANCE.md)；本分支待合并，未安装、未启动第三方或进入M1。
维护记录：2026-11-21，EXTRA-02 文件夹观察设置与普通截图自动入架提速，见 [下载与暂存架联动](DOWNLOADS-SHELF.md)。

维护记录：2026-11-23，SHOT-04 屏幕区域长截图，手动自动识别与自动滚动；见 [滚动截图](SCROLLING-SCREENSHOTS.md)。
维护记录：2026-11-21，AI-05 / AI-05-a / PR #229 同步 dev `01cee5a`，保留 #228 的 Office/本机 OCR/正则能力。仅进度表维护记录有冲突，公共 OCR API 原样复用；当前构建与集成验证以 PR 记录为准。

维护记录：2026-11-23，FILE-01：实机发现增量扫描结束后反复全表统计。改用事务内增删／类型变化触发计数，旧索引首次打开初始化一次，后续读取单行汇总。451 项 Swift 测试及真实文件事件集成通过，覆盖旧索引、多连接、回滚和动态更新；Apple Development 签名安装已完成，后台 CPU 与长期能耗正在复验。

维护记录：2026-11-23，FILE-01：`fix/file-index-restart-recovery` 基于 dev `5b4378ce` 增加持久事件位置、配置/授权/根身份校验与后台恢复，取消启动无条件全扫。453 项 Swift、30 项脚本、原有文件集成及新增真实重启/权限失败局部恢复/注入丢事件回退验证通过；仍待合并；最终 Apple Development 签名版本已安装，本机约 33 万项索引已验证重启复用并单独保留 774 项待重试路径，45 秒末 CPU 0.3%、物理内存快照约 120 MB，长期能耗与平均低于 100 MB 未验收。见 [重启恢复](FILE-INDEX-RESTART.md)。
维护记录：2026-11-23，BASE-03 / BASE-06：主搜索的命令默认图标统一复用设置列表的带背景 SettingsIcon，Wi-Fi、蓝牙、网络、VPN 等系统设置入口采用同一显示方式。编译与现有回归结果见本分支 PR，安装版界面验收待完成。

维护记录：2026-11-23，FILE-01 / #243 启动恢复补修：Launcher 显示设置不使索引签名失效，兼容旧显示值；取消或配置变更不会滞留旧恢复状态。补齐 SQLite 游标与索引写入边界，旧进程提交使游标作废，空闲推进不会复活已丢失游标。运行期事件断点退役旧监听，阻止旧回调/写入，回绕仅使用已进入的新编号区间；跨进程历史身份仍未验证，当前候选启动时保留按当前规则可搜索的旧结果，首个普通搜索或显式重新启用触发一次后台全量对账，不保存主机游标；之后实时仍增量。仅使用自建文件和索引验证，不更新安装版。

维护记录：2026-11-25，BASE-03 / BASE-08：修复 #220 在默认主题中显式传播强调色导致返回按钮变蓝。默认系统材质不覆盖 tint，公共 LauncherBackButton 清除继承染色；代码修复待合并，安装版待验收。

维护记录：2026-11-25，AI-05 / AI-05-a / PR #229 修复共享会话两条审查：重试请求预检通过后才创建分支；模型提示复用实际有界历史。同步 dev `862bf06c` 保留 #250，#227 未合并代码不带入。合成回归与当前头 Checks 见原 PR；真实权限交互／模型及安装版仍未验收。

维护记录：2026-11-25，AI-11-b / PR #227 修复 P1：附加命令首次不可用即永久撤销保留 reader，旧快照不丢、新选择有效，读取中撤权拒绝晚到结果且不误取消其他来源。同步 dev `862bf06c`；456 项 Swift、30 项脚本与生产路由/真实按钮的签名隔离验证通过，安装版/真实用户资料未验收。

维护记录：2026-11-25，AI-11-b / PR #227 后续 P1：独立聊天会话统一持有全局 AI reader 代次，覆盖文件选择器和上下文选择器；首次关闭永久撤销旧权限，快照/草稿保留，重开后须重新选择。生产对象签名隔离界面与 Checks 同路径回归覆盖读取中撤权和新选择；未安装、未调用真实模型或使用用户资料，精确最终检查见 PR。

维护记录：2026-11-25，AI-11-c / #234 同步最新 dev `8e439420`，逐项保留资源 reader 撤权、文件读取与审批、目录、图标及主题实现，只保留模块说明与冻结目录的增量；未合入 #235 或其他未合并分支。代表性回归及精确新头 Checks 见 PR；未占用前台、使用真实资料/模型、安装或发布。

维护记录：2026-11-25，AI-05 / AI-05-a / PR #229 整合 dev `8e439420`（#227）。保留共享图像预览／资源刷新、关闭重开后的 reader 永久撤权与固定快照、预检拒绝不创建重试分支及有界历史模型判定；修复真实配置 `@Published` 回放旧关闭值误撤销新代次。两组组合回归复用远端 CI 和本机离屏签名生产对象；精确提交与检查结果见原 PR。本机不占前台、不读取用户资料或调用模型；系统面板／安装版仍待验收。

维护记录：2026-11-25，EXTRA-02 / `fix/drop-shelf-automatic-grouping`：截图与下载独立滚动分组，自动新架避让已打开暂存架。隔离 AppKit 窗口夹具及截图、下载监听夹具通过。实际截图/下载和设置页在安装版的验收未执行。

维护记录：2026-11-25，AI-11-c / #234 再次整合最新 dev `cba26fcc`（#229 已合入），仅处理公共会话与进度记录两处新增冲突。保留图片／采集来源、有界历史与重试预检、真实 Published reader 撤权回归，并将选中模块说明／工具目录冻结接入同一发送预检；审批策略不变。全程后台合成验证，精确结果见原 PR。

维护记录：2026-11-23，EXT-01-a / BASE-11，前序 `4fd73ff1`：M1第一批在新分支整合当前dev `b09c5dd`（#231），新增有界构建数据契约／固定配方／结果资源摘要和取消协调；17项真实签名首方构建检查通过，整体M1仍incomplete，正式profile、#222适配与安装事务未交付，见 [M1记录](MACOS-BUILD-M1.md)。未安装／推送／修改#222，M2–M5未开始。

维护记录：2026-11-23，EXT-01-a / BASE-11，前序 `00a23eba`：完整M1复用#222 `c7b4197` 的纯Core底座，接通真实签名构建／新profile保护／Darwin依赖／schema2资源收据和统一安装器；修复候选更新、禁用快照、卸载候选清理及head提交发布恢复。553项Swift、72项Python、两组43项首方签名观察及Apple Development签名ARM64 DMG通过，详见 [M1终审](MACOS-BUILD-M1.md)。待合并，未安装/推送/发布，M2–M5未开始；没有恢复VM、启用运行或改API统计。
维护记录：2026-11-23，FILE-01：实机发现增量扫描结束后反复全表统计。改用事务内增删／类型变化触发计数，旧索引首次打开初始化一次，后续读取单行汇总。451 项 Swift 测试及真实文件事件集成通过，覆盖旧索引、多连接、回滚和动态更新；Apple Development 签名安装已完成，后台 CPU 与长期能耗正在复验。

维护记录：2026-11-23，EXT-01-a 完整M1提交 `71e4e3e8`，随后以 `f79d081d` 整合dev `5b4378ce` 的#238/#237/#240。保留索引能耗和真实打包产物路径修复；556项Swift、72项Python与43项签名首方观察通过，运行仍关闭，见 [整合复验](MACOS-BUILD-M1.md#最新dev整合复验)。

维护记录：2026-11-23，EXT-01-a / PR #241，前序 `732c64f4`：新增来源攻击实测推翻旧ACL方案，改为Data Protection Keychain v2与已授权的准确应用访问组，拒绝采用旧记录及无权限宿主。48项真实签名观察、558项Swift、80项Python和Apple Development ARM64包通过；同时修复嵌套发行时间戳、无证书隔离打包（无扩展组合）及生命周期变化残留候选。详见 [来源修复与PR验收](MACOS-BUILD-M1.md#配置来源补测与pr-241修复)。仅首方测试宿主使用现有匹配描述文件，普通Keylane仍缺配置仅浏览；待合并，未安装／合并／发布。

维护记录：2026-11-23，PR #241 来源修复 `82dff3d1` 后整合dev `99c7a373`（#239），整合提交 `80e98416`；无Swift／签名组合实现变化，元数据提取和CI脚本增量的80项Python及最终Apple Development包验证通过。

维护记录：2026-11-23，PR #241 CI失败定位为手动Core编译缺少包名。18个全量Core集成脚本统一包名而不放宽package可见性，CI同款AI文件工具脚本10组本机临时数据测试通过；产品源码与签名包字节未变，远端Checks按新头重新运行。

维护记录：2026-11-25，EXT-01-a / PR #241 同步 dev `4be3fdf2` 后修复两条审查意见。旧首装暂存可在新修订验证后原子替换，受保护恢复和已确认更新快照不变；依赖归档运行声明不符锁图时在构建前拒绝。95 项离线定向 Swift 和 80 项脚本检查通过，应用和构建助手仅编译，未启用扩展执行或覆盖安装。详见 [#241 后续审查](MACOS-BUILD-M1.md#241-后续审查2026-11-25)。

维护记录：2026-11-25，EXT-01-a / PR #241 在 `5aee858d` 上补齐旧更新候选的比较并交换替换：同时冻结已确认安装与被观察候选，构建成功后原子核对／发布；保留精确修订恢复、失败／取消原状态及并发变更拒绝。仅 build-only；离线实际 coordinator／registry 回归与 CI 见原 PR，不涉及签名私钥、第三方运行、真实资料、安装或发布。

维护记录：2026-11-25，EXT-01-a / PR #241 续修匹配 pending 更新的只读恢复：绑定精确候选和已预留目标代次，active-only 候选替换检查保持；补齐原启用／停用状态、第三修订／旧代次拒绝、取消与独立 head 提交前后发布中断的实际 coordinator／registry 合成重启回归。状态矩阵和精确检查见 [M1 记录](MACOS-BUILD-M1.md)，不涉及真实资料、签名私钥、第三方执行、前台、安装或发布。

维护记录：2026-11-23，FILE-01 / 第二批：`fix/file-content-pipeline` 在最新 dev `41dcc4cd` 上承接 PR #243，分离元数据事务与持久化正文待办，单工作线程、小批次回写、过期结果和生命周期保护。458 项 Swift、30 项脚本及阻塞正文/原有文本与 PDF 集成通过；已用本机 Apple Development 签名安装，实机自有文件的名称/正文更新通过；五轮同组文件元数据提交约减少 98%，完整提取 CPU 中位数约增加 4.4%，不宣称长期能耗达标。PR #243 与 #245 已合入；详见 [正文队列](FILE-CONTENT-PIPELINE.md)。

维护记录：2026-11-25，FILE-01 / PR #245：重叠范围迁移正文待办时换发任务代次；正式提取前核对当前授权范围、文件身份和版本，旧任务缺少证明需扫描重新登记。已合入；隔离自动化见 [正文队列](FILE-CONTENT-PIPELINE.md)，本轮未复验安装版。

维护记录：2026-11-23，BASE-01 / BASE-11 / FILE-01 第三批：`fix/search-work-coalescing` 承接 #243 / #245，普通重复查询去重、单运行加单待办调度、可取消评分/合并，以及根搜索名称准备复用。465 项 Core、30 项脚本及根搜索、快捷链接、文件/正文/重启/调度集成通过；待合并，安装和 CPU 对照的最终证据见本批 PR。长期能耗与 60% 后台 / 40% 前台平均内存低于 100 MB 未验收。见 [查询调度](SEARCH-WORK-COALESCING.md)。

维护记录：2026-11-25，PR #246 同步已含 #245 的 dev `d62b31f8`。新增真实 FSEvents 三阶段隔离观测，区分事件收到、索引元数据提交与查询发布。扫描中收到的事件在结束后处理；扫描中即时更新是后续批次，不将本夹具或旧安装记录视为当前版实机验收。

维护记录：2026-11-25，FILE-01：文件搜索的主列表、目录行与详情共用路径显示格式，将 iCloud Drive 的系统目录前缀缩短并保留实际子目录。真实路径、复制与搜索行为不变。待合并与安装版验收。

维护记录：2026-11-23，BASE-11 / FILE-01 最后一批 `fix/index-resource-budget` 承接 #246：流式元数据枚举、64 项枚举/256 项纯记录事务、活动扫描 epoch 的实时补丁与删除保护、范围正确的恢复、九类缓存预算与后台/压力回收。469 项 Core 和阻塞基线的真实文件事件、嵌套目录、重命名/删除及缓存回收隔离验证通过；待合并，最终安装、CPU 对照和时间平均采样见本批 PR。见 [实现与验收边界](INDEX-RESOURCE-BUDGET.md)。

维护记录：2026-11-24，FILE-01 / BASE-11 第一批写入去重与有界诊断，基于 PR #247 提交 7927463 的独立分支开发，待合并。同代次相同元数据与相同正文跳过写入，旧库 FTS 触发器按需升级，队列完成/取消/恢复语义保留；扫描与数据库计数不记录用户路径或正文。自动化证据与边界见 [说明](INDEX-WRITE-DIAGNOSTICS.md)。尚未安装，长期读写与能耗未验收。

维护记录：2026-11-24，FILE-01 / BASE-11 第二批独立扫描标记开发完成，待合并。`file_seen` 与正文行分离，schema 1→2 事务迁移，旧版明确拒绝混写；保留正文、FTS、队列和恢复点。474 项 Core、真实文件事件、重启恢复及正文生命周期验证通过。基准与回退边界见 [独立扫描标记](INDEX-SEEN-MARKERS.md)。尚未安装，长期能耗/读写和平均内存目标未验收。

维护记录：2026-11-24，FILE-01 / BASE-11 第三批文件事件范围收敛开发完成，统一追加 PR #247；第一、二批已整合，#248/#249 关闭收拢。普通目录/根通知不再无条件展开整树，父子路径按递归意图合并，局部 MustScan 与忽略规则变化局部恢复；真实丢事件、权限与待修复子树保留递归保护。安装版与长期性能尚未验收；详见 [事件范围](INDEX-EVENT-SCOPE.md)。

维护记录：2026-11-24，FILE-01 / BASE-11 第四批正文失败分类、持久化指数退避、事件唤醒及旧正文安全复用已实现，统一追加 PR #247，待合并。schema 3 队列迁移不清库；未验证的旧正文被搜索屏蔽，完全相同的验证结果不再清空/重建 FTS。478 项 Core、正文/文件控制器与新增权限等待/通知唤醒/真实修改复用集成通过；同组五轮局部 WAL 约 -78.33%，不宣称长期能耗达标。#248 实际整合目标为 #247 功能分支，并未进入 dev，已修正说明。详见 [正文重试与复用](CONTENT-RETRY-REUSE.md)；尚未安装。

维护记录：2026-11-25，FILE-01 / BASE-11：新版真实后台仍高能耗，调用栈与真实只读执行计划确认局部对账退化为整根索引遍历。独立工作树修复 rowid 候选与归属过滤位置，保护读取改按 rowid 游标推进，新增根规模不增加 VM 步数的回归；479 项 Core、真实文件事件及重启/权限恢复通过，统一追加 PR #247，待合并与安装版长期验收。同时更正临时 CPU 采样器 Mach tick/纳秒单位错误，过去低 CPU 结论作废，磁盘/内存/WAL及 clock/getrusage 基准不受影响。见 [执行计划与测量更正](INDEX-RECONCILE-PLAN.md)。

维护记录：2026-11-25，FILE-01 / BASE-11：查询计划修复实机复测继续捕捉到旧失败路径恢复期间 readIgnoreRules 的 Foundation 属性查询等待。改为有界原生描述符读取，保留规则格式与已授权根别名，拒绝规则链接/特殊文件并限制实际字节，schema 3 不变；483 项 Core、文件控制器及规则变更/局部恢复集成通过。五轮本地已有规则 CPU 约 -28.77%，缺失规则大体持平，不能外推 Cloud 等待或整机能耗。统一追加 PR #247，待最终安装/长期验收。见 [规则 I/O](IGNORE-RULE-IO.md)。

维护记录：2026-11-25，FILE-01 / BASE-11：PR #247 收敛待修复子树唤醒，保留浅扫描下的未完成修复，按增量批次复用忽略规则，并去掉保留行祖先检查的隐式文件系统查询。待合并与长期验收。见 [索引修复唤醒](INDEX-REPAIR-WAKE.md)。

维护记录：2026-11-25，FILE-01 / BASE-11：实机重现完整 Library 范围内的系统数据库及偏好文件事件触发高频增量扫描，移除索引统计写回反馈，合并常驻系统服务目录的普通事件和空闲游标写入。权限修复和普通文件仍优先处理。待合并，见 [事件节奏与现场证据](INDEX-EVENT-CADENCE.md)。

维护记录：2026-11-25，FILE-01：默认文件搜索建议改为桌面、文稿、下载、应用程序、iCloud Drive 和其他云盘目录；不会建议整个用户主目录或 Library，也不会自动授权。启用首个已授权范围后保留其他建议，现有手动范围和忽略规则不迁移。

维护记录：2026-11-25，FILE-01 / BASE-11：基于实机 iCloud 目录属性通知触发 6,668 条扫描的样本，收紧增量递归条件。普通 inode 变更仅更新当前目录，权限损失保存待修复路径，权限恢复、移动、规则和事件丢失继续按范围补扫。待合并与安装版复测。

维护记录：2026-11-25，FILE-01 / PR #247 同步已包含 #243–#246 的 dev。保留未核实冷启动只返回缓存文件名、授权正文校验、事件代次和保守恢复。已建立基线后的并行增量诊断检查真实通知、索引提交与自动结果发布。当前候选尚未安装或测量，新的运行结果以精确提交和检查为准。

维护记录：2026-11-26，FILE-01 / BASE-11：PR #247 全量对账标记改为写连接的临时行 ID，真实变更才写正式 WAL，原检查点和权限/正文凭据边界保留。3 万无变化记录的隔离 Release 对照从 5,174,752 字节 WAL 降至 0，待合并与安装版复测。见 [临时扫描标记](INDEX-TRANSIENT-SEEN.md)。

维护记录：2026-11-26，FILE-01：按卷监听、历史回放屏障及分根 SQLite 游标在独立分支 `fix/file-index-volume-recovery` 实现（待合并）。本机 Data 卷回放与无历史 APFS 镜像回退分开验证，生产启动接入和长期能耗均待验收。详见 [重启恢复](FILE-INDEX-RESTART.md)。

维护记录：2026-11-26，FILE-01：`fix/file-index-volume-recovery` 将可验证的原生设备历史接到首次文件搜索，按授权根选择增量回放或局部对账；检查真实设备锚点、嵌套范围与根内挂载，兼顾缓存文件名和正文可见性。待合并及安装版长时能耗复验。详见 [重启恢复](FILE-INDEX-RESTART.md)。
维护记录：2026-11-26，FILE-02-a / PR #251 合入 dev `db4fb3ad` 解决验证脚本冲突，保留最新索引、按范围授权和拖出复制。文件搜索、剪贴板、下载及拖拽离屏回归、603 项 Swift 和 80 项发行脚本测试通过。待合并；Finder、真实 Launcher 隐藏和系统授权撤销仍未实测，见 [拖拽验证](LIST-FILE-DRAG.md)。

维护记录：2026-11-25，AI-11-d / #235 在原工作树整合最新 dev `4be3fdf2`（#229/#234 已合入），保留图片／快照撤权、冻结模块说明、文件修改原生审批参数；类型化影响只描述现有范围，新文件修改类别保持未声明，不错标为只读。未找到日历／应用列表逐次确认问题的明确用户答复，现行条件原样保留。仅后台合成验证，精确头和 Checks 见原 PR，未合并／发布。

维护记录：2026-11-28，EXTRA-01：截图/下载入架显示不激活暂存架，Launcher 与暂存架统一提高窗口层级，Quick Look 打开期间临时置于两者之上，结束后恢复。#255 / `fix/window-focus-shelf` 待合并；真实跨应用层级与焦点待验收，见 [暂存架](DROP-SHELF.md)。

维护记录：2026-11-30，EXTRA-01 / `fix/drop-shelf-double-click`：浮动暂存架支持双击用默认应用打开文件，收起态多项双击展开，功能待合并。合成 AppKit 夹具验证列表、网格及收起态的点击路由和拖动取消打开；未覆盖安装或启动默认应用实测。

维护记录：2026-11-30，EXTRA-01 / `feat/drop-shelf-context-menu`：浮动暂存架内容新增文件右键菜单，移除只处理对应暂存记录，待合并。

维护记录：2026-12-02，EXTRA-01 / `fix/drop-shelf-loading-appearance`：文件承诺接收期间用中央文件图标与转圈替代文字状态及临时扩窗；保留旧内容和失败反馈；移除旧文案和 246 点反馈尺寸，待合并。

维护记录：2026-12-02，EXTRA-01 / `fix/drop-shelf-click-drag-threshold`：桌面暂存架网格和收起态按下后移动达到 6 点才发起文件拖动，低于阈值的指针抖动不打断双击。列表保留原生交互；待合并。

维护记录：2026-12-05，EXTRA-01 / #265：重叠文件承诺批次保留尚未展示的错误，待其余批次结束后在原尺寸架内显示；新增先失败、后成功的离屏回归，待合并。

维护记录：2026-12-02，EXTRA-01 / `fix/drop-shelf-runtime-cleanup`：移除缩略图的遗留拖入回调，保留整架、窗口兜底、列表排序和刘海投放；参考未变时不重建列表/网格，排序仅在写盘成功后显示成功，待合并。

- 2026-11-26（APP-03，`fix/auto-quit-deadline`，待合并）：自动退出按最近截止时间或媒体保护检查调度，无待退出应用时不保留定时器。AppKit 合成应用回归覆盖录制保护、正常退出与退出后撤销调度。安装版能耗待复测。

维护记录：2026-12-02，FILE-01 / APP-03 / #247：装机集成构建 `b2a0d04a` 基于 dev `9abca16b`，保留已验证的按卷恢复和自动退出空转修复。合成多进程与 AppKit 回归通过。本机 Apple Development 签名 DMG 校验通过，现有 schema 3 索引未清空，首次对账 87.5 秒、293,007 项，随后两轮小批量增量均完成。实时更新后日用库未保留恢复游标，尚不能保证下次重启跳过全量扫描；长期能耗、平均内存与旧版降级未验收。

维护记录：2026-12-02，FILE-01 / #247 审查补修：目录权限元数据通知只唤醒该授权范围下待权限恢复的认证正文任务，保留旧证明与修订代次；普通递归对账不唤醒。正常增量成功时保留此前已验证的设备位置，不推进主机事件位置。待合并，未替换安装版。

维护记录：2026-12-02，FILE-01 / #247：补齐父目录恢复与未提交权限失败的交错。恢复仅记录当前有界正文批次中相同授权归属的后代，旧权限失败不能重新挂起，新的提取仍重新校验授权和证明。确定性屏障复现旧行为失败，修复后通过；未替换日用安装版。

维护记录：2026-11-28，EXTRA-02 / `fix/drop-shelf-listener-latency`：缩短自动入架监听延迟，截图复查仅探测候选，下载按最早稳定期限复查。合成验证见 [下载与暂存架联动](DOWNLOADS-SHELF.md)，未覆盖安装。

维护记录：2026-12-02，TOOL-01：移除读取图标时启动系统「快捷指令」的路径，图标请求仅发送给已运行的进程；关闭时继续通过系统命令行读取目录，显示缓存图标或默认图标。修复分支 `fix/shortcuts-passive-launch`。605 项 Swift、80 项发布脚本测试与快捷指令合成目录／文件夹／执行回归通过；实机确认命令行可在系统 App 关闭时读取目录，修复版尚未安装，冷启动界面待验收。
维护记录：2026-12-02，BASE-02 / `fix/compact-glass-gap`：紧凑栏停稳前逐步关闭玻璃融合，保留展开和收起的过渡。隔离原生窗口截图确认默认深浅外观和两种自定义主题的间隙透明，圆钮点击回归通过；待合并，未安装。

维护记录：2026-12-02，BASE-02 / `fix/compact-glass-gap`：紧凑栏进入带筛选的扩展页时，筛选控件等待圆钮融合后随窗口淡入，完全显示后才接收点击或辅助功能焦点。待合并，安装版动画待验收。

维护记录：2026-11-23，EXT-01-a / M2 从 PR #241 的已验证提交 `7b1c4639` 开始。复用受保护注册表与签名收据，在注册表锁内为无界面命令签发一次性票据。定向回归验证单运行槽、停用时撤销、等待驱动退出及重启用后拒绝旧代次。测试驱动模拟退出延迟，真实签名运行器、跨宿主协调及能力代理仍待交付。

维护记录：2026-11-23，EXT-01-a / M2 前序 `499c613c`。真实签名运行器与共用进程监督通过 10 项首方检查，含运行中停用及旧代次拒绝，M1 签名组合回归通过。阶段仍未完成，见 [运行证据](evidence/macos-runtime-m2/native-no-view.json)。

维护记录：2026-11-23，EXT-01-a / M2 前序 `01d63f94`。签名配置绑定运行辅助程序，共用安装服务调度。验证同一配置竞争拒绝、宿主终止和辅助程序退出后的接管。仍待普通应用接入与能力代理。

维护记录：2026-11-23，EXT-01-a / M2 前序 `801f46a2`。按收据授权绑定普通偏好，提示与文本复制在成功退出后由宿主复核票据再提交，18 项签名观察通过。输出在首方宿主捕获，M2 整体待验收。

维护记录：2026-11-23，EXT-01-a / M2 前序 `19ecc25`。已验证的运行配置接入 Launcher 模块与现有原生反馈／复制。签名首方夹具验证旧 Launcher 代次拒绝。普通产品交互仍待正式签名与商店配置。

维护记录：2026-11-23，EXT-01-a / M2 前序 `f71e859d`。正式打包与测试宿主共用签名入口，验证证书、描述文件、准确应用 ID 及助手摘要。测试宿主运行验证与默认签名包通过，测试描述文件无法为正式应用生成运行包。当前 Mac 缺少正式应用匹配的描述文件，正式验收未完成。

维护记录：2026-11-23，EXT-01-a / M2 基于 `0f0a0ec8` 增加显式启用的传统钥匙串开发签名预览。正式包仍要求专属访问组授权。预览使用独立服务名，关闭该选项后需重新登记正式配置。81 项 Python 检查、561 项核心 Swift 测试及 3 项提供方配置测试通过。两种钥匙串方案的签名首方宿主分别通过 7 项运行观察，预览 ARM64 DMG 的 Apple Development 签名与包内容校验通过。商店与正式安装版第三方扩展交互验收仍待完成。见 [运行设计](MACOS-EXTENSION-RUNTIME.md#m2-传统钥匙串预览)。

维护记录：2026-11-23，EXT-01-a / M2 接通 Launcher 扩展商店、首次运行配置及安装状态到 Launcher 模块目录的更新。102 项 M2 和 Store 定向 Swift 测试通过，传统钥匙串签名测试宿主的 7 项观察通过，ARM64 Apple Development 调试预览 DMG 校验通过。真实商店扩展的下载、安装、运行与重启复验仍待完成。

维护记录：2026-11-23，EXT-01-a / M2，商店预览安装版已确认能加载 Raycast 官方目录，且 UUID Generator 因当前运行兼容限制未进入安装。仅含不支持命令的制品现在会在构建前拒绝。102 项定向 Swift 测试通过。传统钥匙串 Apple Development 签名首方样板通过 12 项观察，覆盖登记、构建安装、运行、新进程重开后再运行、停用及启用、卸载以及重启后确认清除。首方样板走真实安装协调器和签名 JavaScriptCore 进程，公开目录中符合当前兼容子集的第三方扩展成功运行仍待实机核验。

维护记录：2026-11-23，EXT-01-a / M2 修复预览升级后旧配置绑定不同构建摘要而反复重试的问题。对明确的构建摘要冲突提供重新配置入口，只在新配置成功打开后切换并记录旧选择，保留旧钥匙串记录和扩展目录。102 项定向 Swift 测试、Apple Development 签名安装包校验及本机启动通过，实机已看到重新配置的确认提示，等待用户确认创建。

维护记录：2026-11-23，EXT-01-a / M2 接通官方 UUID Generator 固定修订 `886cbd73fe377ad1d8f0c17083e6cd4c96748a33` 的 Format UUID。只接入该命令所用的偏好读取、文本复制和反馈，复用宿主能力票据，正式安装收据只登记这条命令。签名测试宿主以真实官方源码通过安装、运行、重启后运行和卸载，核对复制内容与提示效果，未写入用户剪贴板。15 项签名商店观察、21 项签名运行器观察和 102 项定向 Swift 测试通过。

维护记录：2026-11-23，EXT-01-a / M2，共用审核表接入固定修订的 Format UUID 和 Silent Mention / Copy Zero Width Space。商店、构建、签名和启动器从同一份记录读取已审核命令，兼容层共用复制和旧版提示调用。两款官方源码用同一签名宿主通过 16 项观察，包含安装、运行和卸载，UUID 另有重启回归。测试捕获复制效果，无实际剪贴板写入。102 项定向 Swift 测试通过。此批未安装到本机。

维护记录：2026-11-23，EXT-01-a / M2，固定版本 Lorem Ipsum 的 Generate Markdown 加入共用审核表，限定复制输出。受控关闭窗口支持清空根查询，仅在用户仍处于启动命令时的页面上下文时应用。签名测试宿主验证官方源码和锁定 npm 依赖的构建、安装、运行和卸载，同时捕获关闭、复制 Markdown 和成功提示，未修改真实窗口或剪贴板。Format UUID、Silent Mention 同轮回归通过，共 17 项签名观察。102 项定向 Swift 测试通过，本批未安装到本机。

维护记录：2026-11-24，EXT-01-a / M2 扩展 Lorem Ipsum 的固定版本兼容范围，新增 HTML、段落、句子和单词生成。数量参数可省略，旧 Markdown 安装收据仍可验证。使用已下载的官方源文件和锁定依赖，通过 esbuild 与 JavaScriptCore 验证五条命令的八种调用。102 项定向 Swift 测试通过。签名商店验收在 GitHub 下载限流处停止，未替换本机安装版。

维护记录：2026-11-24，EXT-01-a / M2，UUID Generator 新增 Pack TypeID 和 Parse TypeID，宿主支持按名称传递多个参数，JavaScriptCore 提供纯 UTF‑8 编码。旧版单命令安装收据继续可验证。正式下载路径的临时签名验收通过，覆盖 UUID Generator 三条命令的安装、运行、重启及卸载，Silent Mention 与 Lorem Ipsum 五条命令同轮通过。17 项签名观察、102 项定向 Swift 测试通过。

维护记录：2026-11-24，EXT-01-a / M2 迁移旧运行器的 Icon、Color、Image.Mask、Keyboard.Shortcut.Common 和 LaunchType 常量。比对旧、新导出对象的值，验证 JavaScriptCore 实际导入及前台启动参数。102 项定向 Swift 测试和 17 项签名验收通过，签名宿主覆盖 UUID Generator 三条、Silent Mention 两条和 Lorem Ipsum 五条命令。本批尚未安装到 Mac。

维护记录：2026-11-24，EXT-01-a / M2 迁移前台无界面命令的 environment。作者、扩展名和入口名来自已验证命令标识，并提供旧命令名、模式别名。canAccess 检查当前调用是否获得复制、反馈或关闭窗口能力。JavaScriptCore 验证字段、授权判断和无效元数据拒绝，102 项定向 Swift 测试和 17 项签名宿主观察通过，覆盖三款官方扩展十条命令。本批未安装到本机。

维护记录：2026-11-24，EXT-01-a / M2，启动器与商店执行入口向扩展传递外观和字号快照，恢复 environment.appearance、theme 和 textSize。跟随系统模式使用窗口实际外观，保留旧适配的字号映射，小和标准映射 medium，大映射 large。正式构建、102 项定向 Swift 测试、21 项签名运行器检查通过，其中异步命令验证收到冻结的外观和字号。未安装到本机。

维护记录：2026-11-24，EXT-01-a / M2 迁移 clearSearchBar 与 popToRoot，保留可选滚动到顶部及可选清空查询行为。两项能力分别授权，有效作用域在提交整批效果前复核。102 项 Swift 定向测试及 21 项签名运行器检查通过，包含异步命令的导航效果顺序和未授权拒绝。商店命令尚未启用这两项能力，本批未安装到本机。

维护记录：2026-11-24，EXT-01-a / M2 将旧版 `specialKeys` 及其 16 个键名迁移到 JavaScriptCore。测试命令从兼容模块导入对象，逐项比对旧运行器的键名和值并验证对象冻结。102 项 Swift 定向测试通过。此批待合并，安装版和商店扩展兼容数量待核对。

维护记录：2026-11-24，EXT-01-a / M2 新增 16 项旧兼容清单条目：Alert 动作样式族 6 项、PopToRootType 常量族 4 项、@raycast/utils 链接构造族 6 项。以默认 Raycast URL 格式生成链接。运行器测试导入两个包，对照旧实现的常量和链接输出，覆盖中文、保留字符和有序参数。102 项 Swift 定向测试通过。待合并，安装版待验收；弹窗、导航行为和链接打开均沿用现有宿主能力范围。

维护记录：2026-11-25，EXT-01-a / M2，在独立工作树迁移或补齐 37 项旧兼容清单条目：提示反馈 10 项、纯工具和随机 ID 5 项、Cache 10 项、窗口关闭模式 1 项、LocalStorage 11 项。定向运行验证覆盖 Toast 更新与隐藏、两类存储授权、导航模式和工具输出。现有商店命令授权保持原样，待合并与安装版验收。

维护记录：2026-11-25，EXT-01-a / 非 OAuth 接入第 00 批。固定 1,007 项非 OAuth 基线，统一审核命令的构建、清单与收据授权校验；用 Apple Development 签名临时宿主复验三款真实扩展十条命令构建、安装、运行、新进程重新运行及卸载。19 项签名商店观察、21 项签名运行器观察、108 项 Swift 定向测试和 81 项发布脚本测试通过。待合并，未替换本机安装版。见 [第 00 批验收](MACOS-RAYCAST-API-PLAN.md#第-00-批验收记录)。

维护记录：2026-11-25，EXT-01-a / 非 OAuth 接入第 01 批。补齐环境宿主版本和当前授权判断。在真实打包接口上验证 579 项导出及成员，其中 478 个图标值逐项对照固定官方 SDK。23 项签名运行器、19 项签名商店、108 项相关 Swift 和 81 项发布脚本测试通过。待合并，未替换本机安装版。见 [第 01 批验收](MACOS-RAYCAST-API-PLAN.md#第-01-批验收记录)。

维护记录：2026-11-25，EXT-01-a / 非 OAuth 接入第 02 批，完成 Cache 与 LocalStorage 的原子双写和旧数据读取、普通偏好与旧元数据、独立授权的设置路由和有限本机诊断。27 项签名运行器、19 项签名商店、109 项 Swift 定向和 81 项发布脚本检查通过。资源与支持目录、缓存目录、敏感偏好和完整诊断仍待接入。待合并，未替换本机安装版。见 [第 02 批验收](MACOS-RAYCAST-API-PLAN.md#第-02-批验收记录)。

维护记录：2026-11-25，EXT-01-a / 非 OAuth 接入第 03 批阶段进展。接通受监督的双向页面帧和修订号事件队列，首方签名样本在同一 JavaScriptCore 进程验证 Detail 数据更新、返回、失效动作和撤权，补齐显式 HUD 返回选项。32 项签名运行器、19 项签名商店、109 项相关 Swift 和 81 项发布脚本检查通过。第 03 批未完成，React 与启动器 UI、动作菜单和交互反馈待接入。见 [第 03 批阶段验收](MACOS-RAYCAST-API-PLAN.md#第-03-批阶段验收记录)。

维护记录：2026-11-25，EXT-01-a / 第 02 批补接制品只读资源和按安装持久保存的支持目录，支持有界同步／Promise 文件读写及原子提交。35 项签名运行器、20 项签名商店、110 项相关 Swift、81 项发布脚本检查通过。Cache 目录、敏感和选择型偏好、完整诊断仍待接入，未替换本机安装版。见 [第 02 批资源与支持目录补验](MACOS-RAYCAST-API-PLAN.md#第-02-批补验资源与支持目录)。

维护记录：2026-11-25，EXT-01-a / 第 02 批补齐 Cache 虚拟目录、授权选择值、受保护密码和本机诊断界面。36 项签名运行器、15 项受保护配置、20 项签名预览商店、115 项 Swift 定向及 81 项发布脚本检查通过。诊断按原生进程指标提供，保留 Raycast JS 堆和远端上报的差异；安装版设置交互待验收。见 [第 02 批 Cache 目录、偏好与诊断](MACOS-RAYCAST-API-PLAN.md#第-02-批补验cache-目录偏好与诊断)。

维护记录：2026-11-25，EXT-01-a / 第 03 批继续验证真实 React 挂载与状态保持，增加静态子菜单、模态选择与 Toast 按钮的有界事件协议。115 项相关 Swift 和 32 项签名运行器检查通过；生产 React 适配、启动器原生交互和商店视图准入仍待实现。见 [第 03 批 React 与反馈](MACOS-RAYCAST-API-PLAN.md#第-03-批补验react-挂载与交互反馈)。

维护记录：2026-11-25，EXT-01-a / 第 03 批生产路径接通。受监督 React Detail 从签名构建和注册表进入 Launcher，复用页面、动作菜单、快捷键与返回，补齐动态菜单、确认及 Toast 双按钮。首方签名试验验证交互、撤权和越权拒绝。三款原有公开扩展的十条命令回归通过。待合并，未替换 Mac 安装版，公开 view 命令和实际原生交互待验收。见 [第 03 批生产路径](MACOS-RAYCAST-API-PLAN.md#第-03-批续验生产-react-路径与启动器)。

维护记录：2026-11-25，EXT-01-a / 第 04 批首轮。接入真实 React 的 Promise、分页、缓存状态、本地存储、频率排序和通用缓存包装。视图只在现有缓存／存储授权有效时提交有界快照。HTTP、SQLite 和依赖它们的五项接口待接入，未覆盖安装版。见 [第 04 批首轮](MACOS-RAYCAST-API-PLAN.md#第-04-批首轮promise-与安装内数据)。

维护记录：2026-11-25，EXT-01-a / 第 04 批剩余五项已接入限定范围的宿主数据桥。受控 HTTP 支持二进制响应和在途取消，JSON 可分页消费，favicon 采用同源描述符，SQLite 仅在隔离进程读取签名资源。51 项签名样板回归通过。公网成功路径、商店和安装版仍待验收，未增授公开命令权限。见 [第 04 批收口](MACOS-RAYCAST-API-PLAN.md#第-04-批收口受控-http-与只读-sqlite)。

维护记录：2026-11-25，EXT-01-a／EXT-03，第 05 批接通 List／Detail 的 23 项，包含原生筛选、分页、异步详情、元数据、受控图片和旧别名。固定 CHMOD Lookup 源码经临时签名验证，未增加商店授权。待合并、未替换安装版，IME、真实滚动和公网资源待复验。见 [第 05 批](MACOS-RAYCAST-API-PLAN.md#第-05-批list-与-detail)。

维护记录：2026-11-25，EXT-01-a／EXT-03，第 06 批接通原生 Grid／Form、日期与提交动作、旧别名和 useForm。文件选择暂不开放，原生输入和滚动待实机验证。未新增商店授权，待合并。见 [第 06 批](MACOS-RAYCAST-API-PLAN.md#第-06-批grid-与-form)。

维护记录：2026-11-25，EXT-01-a／EXT-02，第 07 批接通受控菜单栏与命令生命周期，复验固定 Work Time Countdown。应用的安装版深链、实际休眠和空闲能耗仍待验证。未替换安装版。Form.FilePicker 保持第 08 批。

维护记录：2026-12-02，EXT-01-a／EXT-03，第 08 批从第 07 批 `ecb83ae4` 续接。接通文件选择和提交、剪贴板与文件动作、受控文件读取。保留现有商店授权。详见 [第 08 批证据和限制](MACOS-RAYCAST-API-PLAN.md#第-08-批-文件选择剪贴板与桌面动作)。

维护记录：2026-12-02，EXT-01-a／EXT-03，第 08 批续接剪贴板文本和 HTML 历史、最多八项的废纸篓以及完成回调。需要当前手势和独立权限，用户确认前不读取历史、不移动文件；不扩大公开商店授权。

维护记录：2026-12-02，EXT-01-a／EXT-03，第 08 批补接用户启动的无界面桌面操作以及系统完成回执，共用剪贴板、文件、Finder 与应用查询宿主。后台不开放新桌面操作，安装版实机待验。

维护记录：2026-12-02，EXT-01-a／第 00 批续作，草稿 #261。接通逐命令签名授权、旧收据兼容及不合格命令排除；同一构建计划按入口区分无界面、视图和菜单栏。自动准入、逐条编译诊断和混合扩展安装版验收待做。

维护记录：2026-12-02，EXT-01-a／第 04 批通用能力续作，草稿 #261。接通独立授权下的 HTTPS 写请求、受控请求头和有界正文，保持同站跳转、地址校验及取消。公网解析仍返回保留地址，公网 TLS 成功、流式响应、显式认证及用户授权 SQLite 待验或接入。

维护记录：2026-12-02，EXT-01-a／第 04 批续作，草稿 #261。显式 HTTP Basic／Bearer 请求头已接入独立 HTTPS 认证权限，仍要求原读／写授权。携带认证头的 hooks 不持久缓存；不访问系统凭据或扩大商店默认授权。

维护记录：2026-12-02，EXT-01-a／第 04 批续作，草稿 #261。为 GET 顶层 JSON 数组接入按需拉取和增量解析；验证首块在完整响应前返回、分块解析、响应额度及撤权。嵌套 dataPath、大文件和安装版公网验收仍有限。

维护记录：2026-12-02，EXT-01-a／第 04 批续作，草稿 #261。视图命令可通过当前文件选择引用查询独立只读 SQLite，扩展不接触原始路径和数据库字节。默认商店权限未扩展；安装版原生选择器、实时数据库和公网 TLS 尚未验收。

维护记录：2026-12-02，EXT-03／第 06 批原生交互续作，草稿 #261。原生表单接通 `onFocus`、`onBlur`、字段 `ref.current.focus()` 与 `useForm().focus()`；焦点事件与编辑、提交经过同一页面会话，密码仍只在显式提交时发送。安装版 Tab、输入法及各控件实际聚焦待实机验收。

维护记录：2026-12-02，EXT-03／第 06 批原生交互续作，草稿 #261。接通字段重置、受现有缓存授权约束的普通字段记忆，及表单文本区 Markdown 快捷键。密码和文件不持久化，实时高亮与安装版按键待续。

维护记录：2026-12-02，EXT-03／第 03、07、08 批原生交互续作，草稿 #261。接通确认框图标与选择记忆、原生 Option 备用菜单项和展开更新路径、剪贴板单文件历史引用以及 Finder 定位回执。右键与不可验证的文件／富文本粘贴成功回执尚未接入，未替换安装版。
维护记录：2026-12-02，CLIP-01：剪贴板历史每次进入页面或隐藏后重新唤起 Launcher 时，默认选择当前过滤列表第一条，并重新加载对应预览；普通后台刷新保留浏览中的选择。`fix/clipboard-reopen-selection` 待合并，安装版重开及滚动定位待验收。
验证记录：该分支完整 Debug 编译、605 项 Swift 测试及专用测试剪贴板集成回归通过；覆盖取消在途预览后重开、Launcher 重显的选择重置入口和普通刷新保留选择。尚未安装或进行前台 UI 验收。

维护记录：2026-12-02，EXT-03／第 07、08 批续作，草稿 #261。从 dev `bbee4c88` 保留双方记录并同步。接通菜单右键协议和原生视图、无界面临时文件的 Keylane Quick Look／打开方式桥；原版 Raycast 无界面命令无对应的 JSX 动作。文件和部分富文本粘贴完成判定、Markdown 高亮继续保留差异。

维护记录：2026-12-03，EXT-01-a／第 09 批首段，草稿 #261。接通当前焦点窗口及有界可见窗口的隔离只读查询。保留独立命令授权、系统辅助功能和窗口模块开关。预览不安装；窗口写入、桌面枚举和浏览器连接待续。

维护记录：2026-12-03，EXT-01-a／第 09 批续作，草稿 #261。按独立授权接通位置、大小及进入全屏，要求当次临时身份仍匹配聚焦窗口，原生回读后才报告成功。桌面枚举、跨桌面写入及浏览器连接未接，安装版待复验。

维护记录：2026-12-03，EXT-01-a／第 09 批续作，草稿 #261。浏览器只读桥仅用合成连接验证，未接真实浏览器；公开接口无法可靠枚举虚拟桌面，保留未支持。修复窗口宿主撤权和无界面合法授权组合的传输上限。

维护记录：2026-12-03，EXT-01-a／第 10 批首段，草稿 #261。同步 dev `78eaa5f3`，合成工具验证声明、默认拒绝、调用确认、安装隔离以及撤权、取消和超时。未接签名 Tool 入口、原生批准和模型调度，不修改商店授权或兼容计数。见 [第 10 批证据与缺口](MACOS-RAYCAST-API-PLAN.md#第-10-批首段扩展-tool-注册与监督契约)。

维护记录：2026-12-03，EXT-01-a／第 10 批续作，草稿 #261。首方签名 Tool 复用隔离运行助手和 AIToolRun 逐次确认，通过 9 项允许、拒绝、授权失效、结果交付保护及进程回收用例。商店与产品对话未开放 Tool，未安装或联网。见 [第 10 批签名与确认](MACOS-RAYCAST-API-PLAN.md#第-10-批续作签名-tool-进程与逐次确认)。

维护记录：2026-12-03，EXT-01-a／第 10 批续作，草稿 #261。受审核 Tool 的商店构建、签名收据、默认关闭的授权和对话工具目录已接线，12 项合成签名商店检查通过。生产审核清单为空，没有扩大普通扩展权限；异步 Tool、扩展确认导出和安装版验收仍未完成。见 [第 10 批商店 Tool](MACOS-RAYCAST-API-PLAN.md#第-10-批续作商店登记用户授权与对话发现)。

维护记录：2026-12-03，EXT-01-a／第 10 批续作，草稿 #261。异步 Tool 支持仅依赖 JavaScript 微任务的 Promise 文本结果。合成签名工具和商店验证分别 16、13 项通过。Codex 输出及完成边界继续校验授权。未开放生产 Tool 清单、来宾确认或外部异步能力。见 [第 10 批异步 Tool](MACOS-RAYCAST-API-PLAN.md#第-10-批续作异步-tool-与撤权后输出)。

维护记录：2026-12-03，EXT-01-a／第 10 批续作，草稿 #261。审核后的扩展可在单独的签名进程提供本次工具的确认文字。原生批准仍每次必需，撤权后不接受旧确认。17 项首方商店签名检查通过，未开放生产清单或替换安装版。见 [第 10 批确认说明](MACOS-RAYCAST-API-PLAN.md#第-10-批续作扩展确认说明)。

维护记录：2026-12-03，EXT-01-a／第 10 批续作，草稿 #261。仅含 Tool 的审核包经签名构建安装，默认关闭授权，只进入 AI 工具目录。20 项首方签名检查与 17 项混合包回归通过，生产审核清单未开放。Codex 思考摘要的交付补上撤权检查。见 [第 10 批仅 Tool 的扩展](MACOS-RAYCAST-API-PLAN.md#第-10-批续作仅含-tool-的扩展)。

维护记录：2026-12-03，EXT-01-a／第 10 批原型，草稿 #261。审核视图的显式动作可通过原生逐次同意调用合成 AI.ask。端点与模型绑定到当前审批，取消、撤权及过期结果走同一有界视图通道。集成版复验通过，未接真实网络、凭据或 useAI。见 [第 10 批 AI.ask 原型](MACOS-RAYCAST-API-PLAN.md#第-10-批原型视图动作触发-aiask)。

维护记录：2026-12-04，EXT-01-a／第 10 批原型，草稿 #261。受限 useAI 复用合成 AI.ask 和原生逐次批准，只在当前页面动作重试，渲染不发送。10 项签名合成场景覆盖 React 生命周期和撤权。生产桥仍关闭，未接真实模型、网络或账户。见 [第 10 批手动非流式 useAI](MACOS-RAYCAST-API-PLAN.md#第-10-批原型手动非流式-useai)。

维护记录：2026-12-04，EXT-01-a／第 10 批原型，草稿 #261。视图公开冻结的 182 个 AI.Model 符号名称，只有一个内存假提供方映射；未映射不回退，改配和撤权废弃旧请求。25 项签名回归通过。生产桥关闭，不证明真正的模型或安装版可用。见 [第 10 批模型映射](MACOS-RAYCAST-API-PLAN.md#第-10-批原型模型符号与显式映射)。

维护记录：2026-12-04，EXT-01-a／第 10 批原型，草稿 #261。新增只供宿主调用的 OpenAI 兼容非流式传输，精确绑定用户批准的地址与模型，禁止重定向和工具应答，复核发送及交付状态。新传输仅作离线验收，原 25 项签名场景独立复验。未接应用设置、真实凭据、网络或安装版。见 [第 10 批宿主传输](MACOS-RAYCAST-API-PLAN.md#第-10-批原型宿主-http-接收方绑定)。

维护记录：2026-12-04，EXT-01-a／第 10 批原型，草稿 #261。扩展 Launcher 视图预接显式模型选择和原生逐次批准。配置变更立即使当前访问失效，每次批准只允许一次发送。普通商店运行不注入，真实模型、设置入口和安装版待验收。见 [第 10 批 Launcher 模型与确认](MACOS-RAYCAST-API-PLAN.md#第-10-批原型launcher-模型选择与逐次确认)。

维护记录：2026-12-04，EXT-01-a／第 10 批续作，草稿 #261。仅逐命令签名审核的视图可在已安装扩展详情选定连接。授权写入受保护收据，撤销、重新授权和生命周期变化不恢复旧页面。尚未审核任何公开扩展的 AI 发送权限，真实模型和安装版待验收。[安装收据与模型授权](MACOS-RAYCAST-API-PLAN.md#第-10-批续作安装收据与模型授权入口)。

维护记录：2026-12-04，EXT-01-a／第 10 批续作，草稿 #261。修正隔离视图的 AI 可用性查询，选定 Duck Facts 的单一视图命令作为公开候选。候选仍待适配显式动作、模型映射及请求选项。[公开样板审查](MACOS-RAYCAST-API-PLAN.md#第-10-批续作公开扩展样板审查)

维护记录：2026-12-04，EXT-01-a／第 11 批首段，草稿 #261。接通快捷链接与文字片段的原生草稿入口及旧动作别名，保存复用原编辑器。待构建、签名样板与安装交互验证。 [创建动作](MACOS-RAYCAST-API-PLAN.md#第-11-批首段快捷链接与文字片段草稿)

维护记录：2026-12-04，EXT-01-a／第 11 批续作，草稿 #261。扩展的 MCP 安装动作与旧别名可通过原生确认登记无凭据 HTTPS 服务。扩展详情可查看或移除配置，真实传输待 AI-17。 [MCP 服务登记](MACOS-RAYCAST-API-PLAN.md#第-11-批续作mcp-服务登记)

维护记录：2026-12-02，FILE-01 / BASE-11，`fix/index-incremental-redundant-writes`（基线 dev `bbee4c88`）：浅层文件事件使用临时标记，按卷恢复不重写完全相同的历史检查点。功能分支待合并，日用安装版未更换，实机峰值与能耗仍待复验。见 [实现与验收](INDEX-INCREMENTAL-WRITES.md)。

维护记录：2026-12-03，FILE-01 / BASE-11，`fix/bounded-volume-index-replay`：启动恢复按索引归属过滤普通历史通知、压缩同路径同标记的重复事件，并对空历史窗口有界扩窗。保留真实锚点、丢事件回退和正文授权保护。待合并，日用版未更换。见 [按卷恢复](FILE-INDEX-RESTART.md)。

维护记录：2026-12-03，FILE-01 / BASE-11，`fix/index-cold-start-integration` 将浅层增量写入去重与启动历史压缩合到 dev `49c97bd4` 基线。独立进程复验两根有效时不遍历目录、单根失效时只补扫该根，浅层通知后重启仍可恢复。日用版未替换，家目录与 iCloud 仍缺检查点，长时能耗待验收。

维护记录：2026-12-03，FILE-01 / BASE-11，修正跨范围实时补丁及自动排除变化导致的按卷检查点丢失。保留真实事件、授权及安全回退检查，功能分支待合并，日用版未替换。见 [按卷恢复](FILE-INDEX-RESTART.md)。

维护记录：2026-12-04，FILE-01 / BASE-11，按卷启动探测增加稀疏锚点的受限扩窗，保留窄窗口已核实结果和失效回退。实机只读探测三范围各 8 个锚点，未安装，长期锚点保鲜仍待验收。见 [按卷恢复](FILE-INDEX-RESTART.md)。

维护记录：2026-12-04，FILE-01 / BASE-11，混合启动补扫分离正文重认证与元数据强制写入，同时使用临时标记。合成入队阶段 WAL 写入约降 58.2%；真实 9 GB 场景尚未用修复版复测。见 [增量写入](INDEX-INCREMENTAL-WRITES.md)。

维护记录：2026-12-04，BASE-02 / BASE-11，`fix/launcher-foreground-frame-pacing` 在日用索引候选 `09f7c98a` 上独立处理启动器前台热路径。655 项 Swift、80 项发布脚本测试及紧凑模式原生夹具通过。待合并，未替换安装，真实触控板与帧时间未验收。见 [前台流畅度记录](LAUNCHER-COMPACT-NAVIGATION.md#前台流畅度)。

维护记录：2026-12-04，BASE-02 / BASE-11，`fix/launcher-foreground-frame-pacing` 后续批次：已安装的 `668eee30` 经实际重复展开/收起，采样定位同步窗口布局与启动器根视图刷新。新变更把每帧状态与列表挂载/底栏门槛分离；保留真实窗口尺寸、时长及交互。待合并、待安装对照，见 [窗口展开实机采样](LAUNCHER-COMPACT-NAVIGATION.md#窗口展开实机采样)。

维护记录：2026-12-04，BASE-02 / BASE-11：将 Launcher 的实际窗口边界和 SwiftUI 画布分离。原生窗口夹具在 90% / 100% / 110% 三个比例下逐步改变窗口高度，旧结构向 SwiftUI 传递 31 个尺寸，新结构始终为 1 个。656 项 Swift 测试及紧凑模式点击和主题回归通过；待合并，正式实机长帧仍待对照。

维护记录：2026-12-04，BASE-02 / BASE-11：高频采样会扰动展开体验，新增默认关闭的轻量动画计时。只储存有界回调间隔及同步调整耗时，静置后后台汇总。实机必须分开无采样体感和轻量计时数据；详见 [实机对照](LAUNCHER-COMPACT-NAVIGATION.md#低开销实机对照)。

维护记录：2026-12-05，BASE-02 / BASE-11：轻量复测观察到未完成展开中的约 100 毫秒原生调整尖峰；独立玻璃、反向与视觉裁剪夹具未复现。诊断版加动画代次、请求时刻与慢调用起止区间，待用实机确认先后；不改变动画参数或后台策略。

维护记录：2026-12-05，BASE-02 / BASE-11：实机 4 次近百毫秒调整前均已收到清空反向请求。启动器在原生调整前检查目标，返回后校验回调归属，避免旧帧误调整或结束新动画。不改视觉与动画时长；同动作的安装版长帧对照待复验。

维护记录：2026-12-04，EXT-01-a／第 11 批续作，草稿 #261。完成 `useExec` 的首方签名离线原型，验证动作门槛、输出解析、失败、超时、模拟撤权和过期结果。正式运行器仍明确报告不可用。 [离线原型](MACOS-RAYCAST-API-PLAN.md#第-11-批续作useexec-离线原型)

维护记录：2026-12-04，EXT-01-a／第 12 批首段，草稿 #261。核对目录、签名收据、命令启动就绪及核心操作的证据边界。固定四种入口样本并分别标记待验路径和实现缺口。 [商店状态与固定样本](MACOS-RAYCAST-API-PLAN.md#第-12-批首段商店状态与固定公开样本)

维护记录：2026-12-04，EXT-01-a／第 12 批续作，草稿 #261。Work Time Countdown 预审确认其最小菜单栏能力，并发现商店运行按钮缺少 Launcher 菜单栏会话。修复该入口和核对新增 SDK 对旧收据的影响后，再做固定修订准入与安装版验收。 [Countdown 准入预审](MACOS-RAYCAST-API-PLAN.md#第-12-批续作work-time-countdown-准入预审)

维护记录：2026-12-05，EXT-01-a／第 12 批续作，草稿 #261。商店菜单栏命令接到既有 Launcher 入口。定向回归确认直接加入 SDK 1.43.2 会触发受保护收据的迁移要求，旧数据保持原值；本轮暂不扩大审核集合，安装版待验。 [菜单栏入口与 SDK 绑定](MACOS-RAYCAST-API-PLAN.md#第-12-批续作商店菜单栏入口与-sdk-绑定核对)

维护记录：2026-12-05，EXT-01-a／第 12 批续作，草稿 #261。实现仅扩增 SDK 集合的旧保护头迁移，再加入 1.43.2。离线验收确认旧已安装签名命令仍能读取和调度、回滚拒绝及写入冲突后重试。构建/运行制品变化与真实安装版仍需另验。 [旧收据迁移](MACOS-RAYCAST-API-PLAN.md#第-12-批续作旧收据迁移与-sdk-1432)

维护记录：2026-12-05，EXT-01-a／第 12 批续作，草稿 #261。仅审核固定版本 Work Time Countdown 的 `index` 菜单栏命令。离线已验证商店构建计划、测试签名收据及旧收据回归。安装版运行、刷新和睡眠唤醒待验。 [Countdown 逐命令准入](MACOS-RAYCAST-API-PLAN.md#第-12-批续作work-time-countdown-逐命令准入)

维护记录：2026-12-05，EXT-01-a／第 12 批续作，草稿 #261。接通并审核固定 CHMOD Lookup 的可选视图参数；原始源码离线构建、参数优先级、空参示例和旧收据回归通过，安装版待验。 [CHMOD 视图参数](MACOS-RAYCAST-API-PLAN.md#第-12-批续作chmod-lookup-视图参数)

维护记录：2026-12-05，EXT-01-a／第 12 批续作，草稿 #261。逐命令审核 CHMOD Lookup 与 Duck Facts Tool，收口基于审核和能力的商店安装入口。离线核对 SDK 升级、固定 Tool 模型请求与撤权、无 VM 发行回退。实机、真实模型和安装包签名验收暂缓。 [Duck Facts 与商店收口](MACOS-RAYCAST-API-PLAN.md#第-12-批续作duck-facts-tool-与商店兼容收口)

维护记录：2026-12-05，EXT-01-a／草稿 #261 安全复审。标准 HTTP 工具回合在各次输出与完成前复核授权，撤权后丢弃临时正文和进度，未完成输出不写入聊天记录。真实模型及安装版复验留待后续。

维护记录：2026-12-05，EXT-01-a／第 13 批首段。UUID 生成参数、随机桥和限额基础已实现，固定依赖在离线 JSC 夹具通过。生成命令准入和同修订更新未接通，安装版待验。 [UUID 生成基础](MACOS-RAYCAST-API-PLAN.md#第-13-批首段uuid-生成基础)

维护记录：2026-12-05，BASE-02 / `fix/continuous-launcher-surface` 基于 #271 合并提交 `fdc7c09c`。折叠和展开共用同一个 SwiftUI 玻璃表面和圆角，去掉两层玻璃交叉淡入淡出。保留 #271 的固定列表画布、帧驱动及反向切换保护。完整构建和原生夹具通过，包含四种高度的玻璃覆盖、圆钮点击及三档缩放的固定视口。未安装，实际动画观感和帧时间待验收。

维护记录：2026-12-05，BASE-02 / `fix/continuous-launcher-surface`：实际窗口边界负责裁切，AppKit 应用每帧窗口尺寸后才发布新的表面高度；收起接近末尾时才淡出结果。固定列表视口和反向切换保护保留，修复待合并，安装版待验收。

维护记录：2026-12-05，BASE-02 / `fix/continuous-launcher-surface`：Launcher 让液态玻璃自身绘制轮廓，关闭额外的系统窗口阴影，避免四角出现第二道边线。保留与实际窗口边界同步的圆角裁切。

维护记录：2026-12-05，BASE-02 / `fix/continuous-launcher-surface`：展开 Launcher 随高度渐显一层内侧渐变高光，沿用玻璃圆角，不增加外部描边或窗口阴影。折叠及减少透明度状态不绘制高光，安装版观感待验收。

维护记录：2026-12-05，APP-01 / SHOT-01 / BASE-11，`fix/file-event-consumers` 合并实时监听传输，应用目录不再被连续事件饿死，读取当前安装清单，截图快路径不用全库遍历。文件索引持久恢复保持独立。已合入 `dev`（#273），待安装版日用检查，见 [监听架构](FILE-EVENT-CONSUMERS.md)。

维护记录：2026-12-05，APP-01 / SHOT-01，PR #273 审查补齐安装包直接 `Contents` 替换和非点名前缀隐藏属性检查。新增真实文件事件和隐藏属性对照夹具，未替换安装。

维护记录：2026-12-05，SHOT-01 / BASE-11，PR #273 补齐脚本同路径替换重新挂载及截图页关闭后的 AI 目录局部更新。保留隐藏、授权及稳定验证，未替换安装。

维护记录：2026-12-05，SHOT-01 / BASE-11，PR #273 背景图库接收目录可见性变化；对子树增量同步已隐藏和恢复的数据，普通时间戳和单文件截图不触发整库枚举，恢复既有截图不入架。未替换安装。

维护记录：2026-12-05，EXTRA-01 / `feat/drop-shelf-file-actions`：按顺序补齐复制到、打开方式、系统分享、显示信息和同卷移动到。复制与移动不覆盖同名，私有资产不可移动；已合入 `dev`（#272）。

维护记录：2026-12-05，EXT-01-a／第 13 批续段。固定 UUID Generator 新增五条复制与历史写入命令。离线验证同修订旧收据从 1 条／3 条命令升级到 8 条，保留安装 ID 及设置。暂缓实机；历史页及粘贴未放行。

维护记录：2026-12-05，EXT-01-a／第 14 批，草稿 #261。固定 UUID Generator 增加历史页，支持读取、复制、单条删除和确认清空。离线核对生成与历史共享、重新启动后持久化及同修订更新，安装版待验。 [UUID 历史页](MACOS-RAYCAST-API-PLAN.md#第-14-批uuid-历史页)

维护记录：2026-12-05，EXT-01-a／第 15 批，草稿 #261。逐条接入 Unix Timestamp 的无界面复制与两个转换表单，沿用已启用 SDK。Base64 和 JSON Format 仅完成逐命令预审，未放行。安装版待验。 [扩大商店样本](MACOS-RAYCAST-API-PLAN.md#第-15-批扩大商店样本)

维护记录：2026-12-05，EXT-01-a／第 16 批首段，草稿 #261。Safari 单标签页桥完成离线样板，真实原生连接未进入安装包。已审核 AI 视图可绑定单一显式模型符号，旧授权仍兼容。 [Safari 与 AI 授权](MACOS-RAYCAST-API-PLAN.md#第-16-批首段safari-单标签与扩展-ai-模型授权)

维护记录：2026-12-05，EXT-01-a／第 16 批续作，草稿 #261。Safari 原生消息入口与宿主中转按系统配置文件绑定，加入双端 XPC 签名检查、撤销、超时和防旧回复。待接已签名的服务注册及启动器访问；安装版未启用。 [Safari 原生中转](MACOS-RAYCAST-API-PLAN.md#第-16-批续作safari-原生消息与按配置文件隔离)

维护记录：2026-12-05，EXT-01-a／第 16 批续作，草稿 #261。Safari 已接入开发签名预览包和启动器逐命令授权入口，不改变默认包或公开扩展名单。离线校验临时预览包，实际服务注册与 Safari 实机验收暂缓。 [Safari 签名预览](MACOS-RAYCAST-API-PLAN.md#第-16-批续作签名-safari-预览包与启动器入口)

维护记录：2026-12-05，EXT-01-a／第 16 批续作，草稿 #261。开发预览包加入首方「预览 Safari 当前标签页」命令，批准后读取一次并撤销，退出清空正文。没有扩大公开扩展授权；实际 Safari 验收暂缓。 [首方预览命令](MACOS-RAYCAST-API-PLAN.md#第-16-批续作首方-safari-预览命令)

维护记录：2026-12-05，AI-17-f，PR #275 将 MCP 读取的超时与权限轮询分离。首次检查停滞不会启动传输，正文到达后检查停滞也不会返回正文。生产仍未启用，真实服务与安装版未验收。

维护记录：2026-12-05，AI-19，PR #275：在公共会话接入本机角色、自定义指令、精确模型连接和工具白名单；复用审批并覆盖切换聊天入口、保存恢复及撤权。不涉及 MCP、后台执行、安装或发布。

维护记录：2026-12-05，CLIP-01：后台自动图片文字识别通过独立子进程执行，同一批任务复用进程，空闲 20 秒退出。OCR 使用原有准确度设置，图片和结果仅通过本地连接传递，不传文件路径、授权书签或剪贴板句柄。模块停用、关闭自动识别或修改准确度时取消后台批次；通信故障最多重试一次。手动识别、识别驱动的剪贴板搜索、二维码及超出 64 MiB 的图片保留原路径。原生测试和命名剪贴板集成通过，覆盖子进程复用、退出、崩溃恢复、超时与取消。分支 `fix/clipboard-ocr-worker` 待合并，安装版 60% 后台、40% 前台内存对照待验收。

维护记录：2026-12-05，CLIP-01 / SHOT-01：剪贴板手动 OCR、文字搜索、二维码，以及截图文字搜索、复制和 AI 截图文字统一复用一个空闲可退出的图像识别子进程。AI 聊天从授权图像文件提取文字也复用该进程。截图搜索保持 2560 像素缩略图与版本复核，缩略图构建移入子进程。权限、云盘和历史持久化仍留在各模块；IPC 仅传图像数据。未迁移视觉采集的内存图像和 PDF OCR，文件索引不变。分支 `fix/clipboard-ocr-worker` 待合并，安装版内存和批量延迟待验收。

维护记录：2026-12-05，AI-22，`test/ai-long-context-regression` 补充 Quick AI / AI Chat 长对话合成回归。覆盖 UTF-8 预算、附件超限不发送且保留草稿、旧轮次不外发且可从历史完整重开。仅改测试与总表，不变更运行时行为或历史格式。

维护记录：2026-12-06，SHOT-04 从原会话恢复长截图实现并同步最新 dev，重新验证后提交 PR；实机验收仍待完成。

维护记录：2026-12-06，SHOT-04／PR #281 修复当前前台优先、失活控制条、导出失败继续、初始化／关闭清理和前台切换在途帧失效。13 项定向 Swift、81 项发布检查通过；完整 Swift 中失败的隔离测试组正常权限复验 57 项通过；真实交互待验收。

维护记录：2026-12-06，EXT-01-a／EXT-03，草稿 #261 本地续验。同步 `dev 4eb2b9f`，补列表、表单、复制及菜单栏样板的停用、重启用旧入口和卸载后拒绝。60 项签名夹具通过，未改商店准入或日用版。 [验收记录](MACOS-RAYCAST-API-PLAN.md#续验列表表单复制和菜单栏的安装生命周期)

维护记录：2026-12-06，EXT-01-a／EXT-03，草稿 #261。首方签名样板跨两个宿主进程验证复原，包含启用未激活、仅恢复一个已激活项、停用不恢复、过时代次拒绝及表单安装隔离。原生状态栏实际显示与已安装版重启仍待验。 [跨进程验收](MACOS-RAYCAST-API-PLAN.md#续验退出后的扩展菜单与表单恢复)

维护记录：2026-12-05，FILE-01：按卷启动恢复复用已验证的本地正文。正文和对应的文件、根目录身份证明在同一事务提交，恢复时必须重新证明路径、文件版本及可读权限。旧库无证明、文件变更、失去权限、跳过读取和手动重建不走复用。正文后台批次按处理耗时让出 CPU，低电量模式进一步放缓，不影响文件名增量索引。同一合成负载下，1000 个未变化且已验证的文件从 1000 项正文重读降到 0，文件条目数保持一致。本地验证覆盖相同 mtime、相同大小的原地修改和父目录权限变化。分支 `fix/index-body-reuse-budget` 待合并，安装版能耗与首次升级补录成本待验收。

维护记录：2026-12-05，FILE-01：新增独立的合成文件写入归因夹具，分开对照文件名、已验证正文和旧库补录。512 项旧库补录没有改写正文，但执行 64 次提交，三轮中位磁盘写入 6.53 MB（含结算）；保留 SQLite 缓存没有改善本夹具的结果。未改变产品索引行为，日用安装和 Tinycast 同负载对照待验收。详见 [文件索引写入归因](FILE-INDEX-WRITE-ATTRIBUTION.md)。

维护记录：2026-12-05，FILE-01：第二批候选合并普通后台正文提交，保留小组读取、文件身份与读取权限复核，取消仍整批回退。512 条旧库补录五轮中位写入下降 44%，CPU 时间增加 13%，未证明日用能耗下降；保持独立工作树，待同机长测。详见 [正文合并提交](FILE-INDEX-GROUPED-COMMIT.md)。

维护记录：2026-12-05，FILE-01：第三批把事件递归补扫的 seen 标记改成临时存储，并使显式文件事件核验已有正文凭据。103 项不变目录补扫的持久标记写入由 103 降为 0，重复事件未重新提取正文，保持按卷安全恢复。仅独立工作树，安装版长期开销待测。详见 [无变化的增量对账](FILE-INDEX-NOOP-RECONCILIATION.md)。

维护记录：2026-12-06，FILE-01：第四批对照纯文件名模式后，仅调整全量建库时的临时 WAL 阈值，不切换索引格式或引入扫描 helper。65,600 项构建并结算后的物理写入从 1.48 GB 降至 0.92 GB，已验证阈值恢复和回滚；待安装版验收。详见 [冷建库写入](FILE-INDEX-COLD-WAL.md)。

维护记录：2026-12-06，FILE-01 / CLIP-01：共享内嵌文件预览绕开 Quick Look 文本插件导致的布局重入。合成文本切换和缩放验证通过，完整安装版首次搜索仍待复验。详见 [内嵌文本预览](FILE-INLINE-TEXT-PREVIEW.md)。

维护记录：2026-12-06，FILE-01：诊断版实机确认主目录在处理 21,665 条历史通知时触及 8,192 条待处理缓冲上限，应用程序与 iCloud 正常恢复。按页汇总精确目标，在历史屏障、原见证及卷身份验证通过后才交给扫描器；仍对真正丢事件和资源预算做局部安全补扫。6 项专项测试通过，21,665 条合成通知覆盖过线、后续丢事件和计划超限；隔离多进程集成以真实 FSEvents 完成 4 个阶段，不遍历已证实的根。未替换日用安装，待实机验收。

维护记录：2026-12-06，FILE-01 / #279：正文队列验证区分默认、前台和低电量 8 项与普通后台显式上限 32 项；使用 45 项夹具验证取消整批回滚和成功提交后的精确剩余项。不改变运行时策略或替换安装版。

维护记录：2026-12-06，BASE-01 / BASE-02，`fix/launcher-click-regions`：启用结果行在图标、文字、右侧空白及属性栏使用同一原生点击层，展开窗口空白有无动作接收目标；保留禁用、右键、滚动和文件拖动行为，紧凑透明间隙不加矩形层。676 项 Swift、80 项脚本检查、247 条后台原生断言及既有文件拖动合成检查通过；Release 和 Apple Development 签名 DMG 只读校验通过。修复待合并，未安装、未操作真实应用／用户前台。见 [点击验证](LAUNCHER-CLICK-REGIONS.md)。

维护记录：2026-12-06，LINK-02，`feat/browser-bookmark-search` 增加本地浏览器书签搜索。使用独立页面按需读取，不进入根搜索。686 项 Swift 与 81 项发布脚本测试通过，尚未安装验收；支持范围见 [浏览器书签](BROWSER-BOOKMARKS.md)。

维护记录：2026-12-07，LINK-02／EXT-01-a，草稿 #261 同步含 #284 的 `dev f1f4fa37`。核对书签搜索与签名 Safari 预览的单次登记及独立路由。合成文件验证同名书签刷新保留目标、重开后身份稳定、Safari 文件拒读不影响 Chrome；修正 Foundation 包装的拒读原因。38 项定向 Swift 和 3 项 Safari 模拟通过；未访问真实浏览器或验证安装版。 [集成记录](MACOS-RAYCAST-API-PLAN.md#续验与书签搜索集成)

维护记录：2026-12-06，BASE-01 / BASE-02，`fix/launcher-click-regions`：启用结果行在图标、文字、右侧空白及属性栏使用同一原生点击层，展开窗口空白有无动作接收目标；保留禁用、右键、滚动和文件拖动行为，紧凑透明间隙不加矩形层。676 项 Swift、80 项脚本检查、247 条后台原生断言及既有文件拖动合成检查通过；Release 和 Apple Development 签名 DMG 只读校验通过。修复待合并，未安装、未操作真实应用／用户前台。见 [点击验证](LAUNCHER-CLICK-REGIONS.md)。

维护记录：2026-12-07，BASE-01 / BASE-02，PR #282 窗内滚轮补修：原生行、SwiftUI 宿主和外层裁剪宿主明确投递到本窗口的滚动视图；空载／边界不外传，保留惯性阶段并防止回传递归。加载前／中／后、三档缩放共 66 条投递探针与既有 247 条点击断言通过；690 项 Swift、81 项发布检查、文件拖动／下载隔离用例及最终开发签名 DMG 只读校验通过。投递探针不等于真实列表位移或 WindowServer 验收，未安装。见 [点击与滚轮验证](LAUNCHER-CLICK-REGIONS.md)。

维护记录：2026-12-07，FILE-01（fix/file-query-match-first，待合并）。文件搜索先检查短词是否匹配文件名或正文，再对候选检查路径。16,384 条合成记录中命中同一条，路径检查从 16,384 次降至 1 次。真实控制器的隔离测试覆盖换词取消和结束等待；日用安装版仍待复验。

维护记录：2026-12-07，FILE-01（fix/file-query-match-first，待合并）。独立文件搜索先显示短词文件名命中，再补充正文。索引读连接可复用最近一次双字符查询的文本候选（最多 4,096 个行号），范围、数据库变化与取消受约束，路径规则每次重新核对。控制器隔离测试覆盖两次「进程」查询间清空输入、先出文件名及最终正文命中。

维护记录：2026-12-07，FILE-01（fix/file-query-match-first，待合并）。双字符检索在同一读快照中完成文件名排名，再按修改时间从非空正文中补足可见结果；同时间戳保留既有路径排序与候选上限。5,000 个命中项的夹具对照原查询，覆盖权限过滤、旧文件名优先和并列分数。文件名预览与最终结果的发布分别核验。

维护记录：2026-12-07，FILE-01：启动器不可见时合并索引触发的结果刷新，重新可见时查询当前索引。覆盖新增、删除及取消查询。安装版长期能耗待复测。

维护记录：2026-12-07，FILE-01 / #279 与 dev `ce3b91fa` 组合验证。698 项 Swift 测试、文件查询调度、真实文件事件、正文分组提交与回滚、文件名 WAL 及文本预览夹具通过。用同一份 310,303 条记录（155,152 条非空正文）的合成旧库做四轮交替对照，每次从独立副本开始。首次打开并建立 `files_recent_body` 的中位数为 dev 109 ms、组合版 109.5 ms，两者均读取约 58.74 MB、写入 42.92 MB。已有索引时单独重开读取 48 KiB、写入 32 KiB。稳定索引暂停后台写入后，经文件搜索控制器输入「进程」，dev 首批 / 完整发布中位数为 90.5 / 125.5 ms，组合版为 91 / 126 ms；均先出 9 项、最终 200 项且顺序一致，查询阶段进程读取中位数 50.33 MB，写入 0。日用能耗未测。

维护记录：2026-12-07，FILE-01 / #279：修复无扩展名目录的系统预览路由；文件搜索和剪贴板共用后台元数据，切换选中项时按 URL 匹配。待合并。

2026-12-08，SHOT-01（`fix/screenshot-incremental-list`，待合并）。截图记录在读取元数据时缓存标准路径，单项变更只增删受影响的路径键。隔离的 2,048 项图库中，两轮各新增和删除 30 次，优化前主线程更新 P95 为 37–50 ms；优化后新增 P95 低于 0.08 ms，删除低于 0.28 ms。真实文件事件验证覆盖新增、移出、原子改名、同名重建、隐藏和恢复目录。日用动画帧率待验收。

维护记录：2026-12-08，BASE-01 / BASE-02（`fix/launcher-search-permission-checks`）。紧凑展开期间的主线程样本同时包含根搜索候选枚举与界面布局。此分支仅在一次候选枚举中复用同一权限对象的被动检查；每次新枚举和命令执行仍核对当前授权。隔离用例覆盖共享同一权限的静态、动态候选和撤权。修复后的日用展开回调与实际呈现帧率待验收。

维护记录：2026-12-08，BASE-01、BASE-02（待合并）。根搜索在主线程收集候选，后台匹配、排序并按当前查询发布；显示候选时短时复用已声明的权限状态及本地化系统设置条目，执行命令时重新核对权限。可选计时记录候选收集和窗口布局。实机首次结果提前，展开长帧仍在调查。

2026-12-08，CLIP-01（`fix/clipboard-ocr-candidate-index`，待合并）。旧库首次打开时建立 OCR 候选部分索引。隔离落盘库中 50,000 条文本和 2 个候选的查询缺页由 7,475 降至 7；普通文本插入 WAL 大小持平。日用读取峰值的来源待实机核对。

维护记录：2026-12-08，BASE-02，`fix/launcher-glass-input`：#274 将玻璃移入 SwiftUI 后，空白处的滚轮可能在到达 Launcher 之前送给后方进程。展开窗增加按原生边界裁圆的低透明度输入底层，保留紧凑间隙；双进程系统事件对照验证加载中和加载完成均滚动前方结果列表。待合并，未安装。见 [点击与滚轮验证](LAUNCHER-CLICK-REGIONS.md)。

维护记录：2026-12-08，BASE-04／BASE-05 新增可绑定修饰键手势、Fn 长按释放、右 Command 与右 Option Hyper Key 来源。待合并；实体键盘和听写流程仍待验收。

维护记录：2026-12-08，BASE-04／BASE-05 修饰键双击按左右独立绑定，补左右 Shift 双击及同按；Caps Lock Hyper Key 灰显且不再拦截按键。待合并及实机验收。

维护记录：2026-12-08，BASE-05 允许右侧 Hyper Key 与同类左右同按同时配置，在改写按键之前识别左右同按，并保持一次按压的选择直至松开。实体键盘待验收。

维护记录：2026-12-08，BASE-04／BASE-05 统一纯修饰键手势及侧别键帽，加入 Fn 组合、独立 F13–F18，右侧 Hyper 来源只与普通键组合时增强。待合并及实体键盘验收。

维护记录：2026-12-08，BASE-05 扩展 Hyper Key 到左右八枚修饰键，保留纯修饰键事件并处理 Shift 来源的可选 Shift 设置；待合并和实体键盘验收。

维护记录：2026-12-08，BASE-04 快捷键录入空闲时轮换组合和双击示例，实际录入后才显示键帽与相关冲突；待合并。

维护记录：2026-12-08，BASE-04 录入锁定后支持点击修饰键切换左／右／通用，匹配和冲突判断保留侧别；字符键保留物理键位，待合并及实体键盘验收。

维护记录：2026-12-08，BASE-04 / `feat/modifier-shortcut-gestures` 移除独立的双击左侧修饰键唤起设置及监听。双击通过 Keylane 热键录制，迁移旧设置时不覆盖自定义绑定或其他命令的手势。23 项定向 Swift 回归和 81 项发布脚本测试通过，待合并及安装版验收。

维护记录：2026-12-08，BASE-05 / `feat/modifier-shortcut-gestures` 改用标准 F1–F12 作为 Hyper Key 来源，停用旧的左右修饰键来源，保留灰显 Caps Lock 和普通快捷键侧别。24 项定向 Swift 回归及 81 项发布脚本测试通过，待合并及安装版验收。

维护记录：2026-12-08，BASE-04 / `feat/modifier-shortcut-gestures` 放大共享命令列表列标题，快捷键控件仅在悬停或录制时显示背景，已绑定时仅悬停显示清除按钮；独立录制控件样式不变。长组合留在快捷键列内。应用编译和 16 项快捷键回归通过，安装版视觉与键鼠交互待验收。

维护记录：2026-12-08，BASE-04 / `feat/modifier-shortcut-gestures` 键盘页和快捷键页中的「Keylane 热键」复用悬停样式，默认隐藏背景与清除图标，保留点击录制。「添加快捷键」沿用系统文本框的占位文字颜色。安装版视觉待验收。

维护记录：2026-12-08，BASE-04／BASE-05 在 dev `d8b1fb85` 上统一整理快捷键录制、侧别手势、F1–F12 Hyper Key 及列表和独立热键的显示，作为同一 PR 待合并。80 项相关 Swift 用例及 81 项发布脚本通过。全量及实体键盘的验收状态见 PR。

维护记录：2026-12-09，EXT-01 / EXT-07，基于 #261 与 dev 的集成版。商店安装收据登记设置侧栏；扩展设置页和全局快捷键页共用命令声明。商店详情的回车和动作菜单共用主要操作，停用保留设置入口。注册表集成回归 31 项通过；ARM64 Apple Development 安装版已校验并启动，设置侧栏和商店的真实键鼠交互待验收。

维护记录：2026-12-09，EXT-07。扩展详情登记为商店子页，沿用启动器窗口材质。作者、安装数、截图、描述和更新时间取自公开商店，仅供展示；安装与命令继续使用已审核版本。已离屏核对 Chmod Lookup 的三张截图与双栏，并完成 Apple Development 签名安装校验。实际窗口键鼠和材质观感待复验。
2026-12-08，BASE-01 / BASE-02（`fix/lightweight-command-row`，原型）。根搜索普通命令使用整行 SwiftUI 按钮，可拖文件仍使用原生接收视图。两进程合成窗口经系统事件验证非活动首击、行内空白点击、滚轮及拖放文件内容。

维护记录：2026-12-08，BASE-01/BASE-02 紧凑启动器显示时预挂载最多五条建议。当前查询出现匹配项后原位更新，等待时的建议不参与点击、回车和辅助功能选择。模块失效与重新打开已通过隔离搜索回归。

维护记录：2026-12-08，BASE-01/BASE-02 连续编辑根查询时保留上一轮结果的正常亮度及关键词高亮，当前结果就绪后原位替换；清空后重新使用建议。

维护记录：2026-12-08，BASE-01 连续改词期间，保留列表选中行、底部主操作标题和宽度，等待中的历史结果仅供显示。

维护记录：根搜索的文件分组在命令提前返回时保留上一轮显示，独立文件搜索沿用已显示文件的选中行和详情，当前查询结束后正常清除失效结果。

维护记录：2026-12-09，BASE-01 / #294 等待文件时保持旧列表，回车按当前查询和选择执行。

维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 维护者集成以贡献者头 `fb6335f5` 和已合入 #293 的 dev `5a223a4f` 为父提交，保留原贡献者提交、菜单及设置定位。Launcher 复用新版录制器：Enter／保存明确提交，Esc／返回取消，关闭不触发保存或冲突复确认。保存失败保留草稿并显示错误，既有设置页语义不变。34 项定向 Swift、81 项发行脚本和 6 组无窗口合成回归通过（包括录制按键不下发、取消与关闭、真实模型保存、失败反馈、Fn 与右侧草稿、设置页面和行请求）。未验收真实键盘派发、原生滚动及可见高亮、IME、VoiceOver 或安装版。


维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 复审修复由 `4f8687d5` 快进追加。打开命令设置前仅清理目标页的工具栏搜索，覆盖 System 的 Bluetooth → Wi-Fi 同页、跨页、重复定位，普通导航不清搜索。撤掉固定高度列表的拆分布局；与 dev 比对，列宽、行高、分隔线及固定虚拟化实现完全相同。固定长列表用不占布局空间的锚点滚到真实行，可变行高只在指定定位时预先挂载目标，真实行滚入后才回报高亮。11 组隔离回归通过（含 180 项固定列表、140 项可变列表、重复滚入和真实缺行回退），另有 34 项 Swift 和 81 项发行脚本通过。隐藏窗口从未显示或获得焦点。共享列表仍有定位逻辑变更，不能代替安装版对照；保留审查 4841955697，待授权在隔离图形会话安装后对照应用程序、快捷指令、截图的行高、对齐和分隔线。

维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 复审 4842270459：快捷链接与系统／快捷指令页共用目标页搜索登记，Launcher 定位清该页过滤，之后重新搜索结束本次定位，不会给原生行再插入回退。核对 27 个共用命令列表调用点：应用程序选择有独立的应用设置路由，快捷键总览搜索不属于 Launcher 命令定位；系统、快捷指令和快捷链接是受影响的页面内命令搜索。系统快捷指令、AI 自定义命令、翻译自定义命令、自定义窗口动作及动态列表统一显式提供命令 ID 键路径，与显示行 ID（含 UUID 和命名空间前缀）解耦。普通字符串／CommandID 行继续沿用行 ID。

验证：36 项定向 Swift、81 项发行脚本及 13 组隔离集成通过。隐藏窗口内实际快捷链接列表验证同页／跨页／重复定位、搜索恢复、真实行声明和「管理快捷链接」无原生行才回退；180 项 UUID 列表、140 项可变高度列表覆盖远处的真实行。未显示窗口、未签名、未安装。P1 4841955697 继续开放；未签名候选仅备包，临时签名视觉预览也不等同于 Apple Development 安装版验收，待独立测试会话获授权后对照应用程序、快捷指令和截图。

维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 复审 4842510091：Launcher 定位「显示键盘快捷键」时在判定缺行前临时展开 Keylane 组；只让目标组绕过折叠、隐藏和分类筛选，不写隐藏或分组展开偏好。清除目标页文字筛选，用户再次筛选、折叠或隐藏目标组时结束本次定位；新请求不受前一次异步视图更新影响。其他共用命令行披露只折叠详情，真实命令行仍在列表中，沿用既有定位。无真实行仍显示回退。

验证：36 项定向 Swift、81 项发行脚本及 17 组隔离集成通过。新增真实快捷键页隐藏窗口夹具，覆盖初始折叠、手动折叠、隐藏、非目标分类、清除过滤、同页重复、结束定位及缺行回退；未显示测试窗口。用户回报已旁装的 `641de2e3` 手动验收通过，此记录仅对应该提交。当前修复头另有未签名隔离候选，未安装或进行真实交互；安装版审查 4841955697 保留。

维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 复审 4842881880：定位滚动的消费状态由设置容器持有，以每次请求的 occurrence 划分。估算锚点单次移动，真实行滚入并确认后，两种锚点都不能再滚动同一请求。更换、取消或离开目标时废弃旧的排队滚动、高亮及回退回调；同一命令的新请求仍正常居中和高亮。临时披露、结束搜索过滤和真实缺行回退语义保留。

验证：36 项定向 Swift、81 项发行脚本及 20 组隔离集成通过。180 行隐藏原生列表回归实际滚动并确认首次高亮、目标出 overscan 后被回收、高亮到期后从边缘滚回不跳、新请求再次居中和过期请求不压新请求，同时复验折叠分组与搜索退出。用户此前在 `641de2e3` 通过应用程序、快捷指令和截图的手动对照，本轮未签名、安装或操作前台。最新头仅需相应安装对照和本轮滚动复验，审查 4841955697 在覆盖最新变更前继续开放。

维护记录：2026-12-08，BASE-04 / [PR #292](https://github.com/Acckion/Keylane/pull/292) 复审 4843118135。快捷指令首次读取文件夹时照常显示平铺列表，Launcher 定位等待最终分组再滚动或判定缺行。读取失败或达到时限即允许按平铺列表定位，离页取消读取，重新进入可重试。后续刷新不会重新消费已完成的定位。目标在远处的小分组时，先滚动到分组中的估算位置，实际行滚入后才确认本次定位。

验证：25 组隔离集成通过，其中 5 组使用同一批 180 条合成快捷指令，覆盖首次分组前不滚动、目标大幅移位、后续分组刷新不抢手动滚动、末尾单条分组的新请求、无分组、读取失败、超时和离页取消后重进。隐藏窗口未显示或获得焦点。

安装版边界：Acckion 已关闭旧审查 4841955697。此前三页对照仅针对 `641de2e3`。本轮未签名、安装或操作前台。新版只需补验快捷指令页冷启动时从 Launcher 定位分组后的远处命令，以及用户手动滚动后等待下一次刷新不跳回。

维护记录：2026-12-09，BASE-01 / BASE-02，#294 同步 dev d5eeeb22。保留 #292 菜单编辑与设置定位，隔离验证覆盖当前查询回车、过渡结果、点击滚动、文件拖拽载荷及快捷链接。

维护记录：2026-12-09，BASE-01：从子页返回主搜索时，恢复原查询和列表选择，并在搜索框全选恢复的查询，便于直接键入替换。仅可见的返回切页触发选区变化，普通刷新和快捷键重新唤起不触发。分支 `fix/launcher-back-select-query` 待合并，安装版快捷键、鼠标返回和输入法交互待验收。
验证记录：本分支完整编译、718 项 Swift 测试与 81 项发行脚本测试通过。使用本机 Apple Development 签名安装并启动 Keylane 1.0.2 (27)，核对已安装二进制包含返回时的查询全选逻辑。真实键盘、鼠标返回和输入法交互仍待实机验收。

同步记录：PR #295 合入 dev `46b710cf`，保留 #292 菜单编辑、#294 当前查询回车与结果展示延迟及两侧记录。返回后的全选改由 Launcher 搜索框自己的选区绑定执行，校验原查询未被新输入替换，并跳过未聚焦或正在组字的情况。无窗口定向检查覆盖完整 Unicode 选区、失焦、IME、快速改词及空查询，720 项 Swift、81 项发行脚本测试通过。Esc 策略及点击返回共用导航入口已核对。未操作前台、未签名或安装，真实交互仍待验收。

维护记录：2026-12-09，EXT-07。商店列表沿用现有结果行与窗口材质，可见行补充官方商店安装数、作者头像及已声明的工具能力。详情动作菜单将运行、配置、卸载与网页操作分组，启停在设置中管理。链接打开和复制共用扩展商店地址。 34 项启动器回归通过，已离屏核对 Chmod Lookup 的列表行。安装包校验通过；本机启动返回系统安全策略错误 163，实际菜单键鼠交互待验收。

维护记录：2026-12-09，FILE-01 / #283 在 #279 合入 dev（8a643010）后完成组合复验。6 项按卷恢复测试通过；独立进程使用真实文件系统事件和临时数据库验证重启恢复、无效游标回退及同路径替换。未测日用索引的能耗变化。

维护记录：2026-12-05，FOCUS-01 / BASE-03，`fix/focus-picker-interaction`：表单菜单使用整个 Launcher 内容区布局，标准窗口显示六行并保留搜索；点击菜单外的空白、返回或底部按钮首次只收起菜单，不触发按钮、不隐藏 Launcher。图标、时长和模式共用宿主；原生隔离夹具覆盖焦点、草稿、Esc、左右键及 90%/100%/110% 缩放，680 项 Swift 与 80 项发布脚本检查通过。Release 与 Apple Development 签名 DMG（含系统专注元数据）只读校验通过。修复待合并，未安装，真实日用窗口仍待验收。

维护记录：2026-12-05，FOCUS-01 / BASE-03，PR #278 审查补修：目标菜单外点／Esc 归还行内输入焦点且不因恢复焦点立即展开；公共菜单选择后重置实际高亮，并约束缩短后的列表索引。32 项定向测试、后台原生 UI 夹具及共享边界透传回归通过，详见 [Focus](FOCUS.md)。仍为草稿待合并，未操作用户前台、安装或重新打包。

维护记录：2026-12-09，FOCUS-01 / BASE-03，PR #278 重置高亮时同步滚动首行，覆盖长列表连续回车、短列表缩减、鼠标与共享单选。同步 dev 并保留 #295。见 [Focus](FOCUS.md)。

维护记录：2026-12-09，EXT-01-a／EXT-03／EXT-07，PR #261 同步 dev b4e893f0。补入[非 OAuth 接口状态快照](MACOS-RAYCAST-API-STATUS.md)，逐项核对 1,007 个唯一接口与原批次清单一致。商店按固定修订和命令审核，6 个扩展共 21 条普通命令，Duck Facts 另有 1 个 AI 工具。14b3ca17 使用更新后的 Apple Development 签名完成本地安装与启动复核，前述 163 未再出现。此结果不涵盖后续合并版本的装机与完整交互验收。

维护记录：2026-12-06，FOCUS-02：专注过滤器合并重叠查询、限制普通激活兜底，并跳过未改变的联动状态保存。合成启动与 40 次激活由 41 次查询降为 1 次；真实高读峰值栈主要是按卷索引恢复，不归入本修复。待合并与安装复验。

维护记录：2026-12-09，FILE-01（`e7d716ab`，待合并）。文件搜索默认使用 Keylane 文件名索引与 Spotlight 正文查询。新配置和重置默认开启内容搜索，已保存的关闭选择保持不变。仅查询已授权范围，正文命中须通过本地索引归属、忽略规则和可读性校验。系统索引未覆盖或尚未更新时可能缺少正文结果。包括 .noindex 在内，文件名扫描和实时更新均不再提取或补录正文。正文开关只影响查询，不触发文件名重建。保留底层提取与存储接口供后续图片与 PDF 使用。沿用体验版独立库，保留旧全文库供回退。 Swift 测试 841 项，跳过 8 项，零失败。10 组隔离集成测试覆盖真实 FSEvents、按卷恢复和模拟 Spotlight 命中。最终版本未安装验证，系统收录延迟和日用磁盘变化待测。

维护记录：2026-12-09，BASE-01，a2ba6d51。根搜索按来源分开缓存和排名，保留只读过渡行。新增连续 100 批文件发布、快速退格与选择保护回归，待合并和实机复验。

维护记录：2026-12-09，EXT-07，`fix/store-navigation-categories` 基于 #261。商店列表和详情共用圆形返回按钮。分类按[官方清单](https://www.raycast.com/schemas/extension.json)和商店 AI 分组排列，已安装单列。随包索引由 `python3 scripts/update-store-categories.py` 刷新，仅作筛选，可能滞后于在线目录。列表 ⌘↩ 根据安装状态请求安装或展开命令。网页、源码和反馈动作分组，Fork 进入 GitHub 仓库派生页。35 项启动器集成、86 项发布相关测试和 ARM64 Release 构建通过，实机键鼠与外观待验收。

维护记录：2026-12-09，EXT-07，PR #296。目录已加载但单个扩展清单暂时失败时，详情页提供单项重试。普通滚动不重复请求，取消、切页或被替代的请求不能覆盖当前结果。7 项离线目录测试通过，包含模拟 503 后显式重试恢复标题、描述和作者。未连接真实商店或操作安装版。

维护记录：2026-12-09，EXT-01-a / EXT-07，第 17 批。以已合入 #261 的 dev 为基线，补回 #296 的商店 UI 和单项重试。商店和构建共用固定修订命令查询，新增离线候选诊断工具。未新增任何可安装命令。见 [第 17 批](MACOS-RAYCAST-API-PLAN.md#第-17-批候选诊断和准入整理)。

维护记录：2026-12-09，EXT-01-a，PR #299 第 18 批首段。无界面运行助手加入仅前台显式授权的短计时器。首方测试覆盖延迟、完成和撤销边界，生产准入保持不变。实时 Toast 和真实骰子命令仍未验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 18 批续作。受审核的前台无界面命令可经专用回执通道即时更新提示，失败或撤销只清理该次运行的提示。8 项首方助手测试通过，尚未验证签名安装版或扩大商店范围。

维护记录：2026-12-09，EXT-01-a／EXT-07，PR #299 第 18 批收尾。固定版本加入抛硬币、六面骰及日期生成三条命令。真实源码、临时签名收据、实际隔离助手和模拟回执完成离线验证。自定义骰子仍不开放，实机验收跳过。

维护记录：2026-12-09，EXT-01-a／EXT-07，PR #299 第 19 批首段。补前台无界面命令的单次文本读取和同版本写回保护。3 项 Core 测试及 5 个隔离助手场景通过。Base64 和 Slugify 尚未准入，实机跳过。

维护记录：2026-12-09，EXT-01-a／EXT-07，PR #299 第 19 批续作。固定版本加入 Base64 编码、解码及 Slugify Clipboard。逐命令收据、停用旧代次和模拟剪贴板离线通过，严格模式通过共用选择器设置。两款视图与 Base64 Tool 尚未开放，实机跳过。

维护记录：2026-12-09，EXT-01-a，PR #299 第 20 批首段。新增显式授权的前台选区快照与精确粘贴回执。4 项选区测试与 3 项剪贴板回归通过，未操作真实选区或扩大商店准入。

维护记录：2026-12-09，EXT-01-a，PR #299 第 20 批第二段。宿主支持单文本来源快照和一次受约束写回，固定 Change Case 版本的 21 条无界面命令及 5 条读写场景通过隔离样板验证。尚未接入该扩展的商店安装、收据或真实桌面操作。

维护记录：2026-12-09，EXT-01-a，PR #299 第 20 批第三段。Change Case 固定版本 21 条无界面命令进入商店逐条审核，安装默认关闭，在扩展设置逐条启用。固定源码的离线构建、收据、隔离运行和卸载通过；视图、Markdown to Plain Text 和安装版实机未验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 20 批收尾。Markdown to Plain Text 固定版本接入商店，八份归档、临时收据及四条运行助手场景通过离线验证。第 20 批未验真实剪贴板、真实粘贴与安装版。

维护记录：2026-12-09，FILE-01，PR #300 同步 #298。按关键词合取文件名或正文，中文复合词保留字面匹配并允许系统分词全部命中。正文先按修改时间排序再限额，根搜索预览与最终结果相同时仍通知完成。原生 Spotlight 临时目录实测混合命中和正文分散命中各一项，缺词项未命中，205 项中正确返回最新 200 项。未安装此审查修订。

维护记录：2026-12-09，FILE-01，`feat/file-search-pages` 待合并。首页未设置时只搜文件名，保留已保存的正文偏好。文件页按滚动位置加载，每次增加 100 个名额，距离底部约 2400 点时自动预取，类型筛选后不足 20 行时自动补页。文件名填满当前页时延后正文查询，Spotlight 负责按修改时间降序、路径次序排列候选，Keylane 从停止更新的查询中分批读取，权限过滤不足时补取。系统不支持降序时保留完整排序回退，翻页复用同一批候选，收集期间允许提前请求后续页。已核验的当前文件名可先操作，正文预览仍待排序完成。隔离调度验证 235 个文件名加 1 个正文结果、235 个模拟正文结果、重复滚动与换词取消。实际滚动和日用能耗待复验。

原生分页复验（2026-12-09，FILE-01）：在支持 Spotlight 的临时目录设置 `KEYLANE_SPOTLIGHT_TEST_PARENT`，使用 `KEYLANE_FILE_TEST_SOURCE=Tests/Integration/file-spotlight-pages-main.swift bash scripts/verify-files.sh`。235 项真实正文命中首批提取 100 项，已验证过滤补取、尾页顺序和取消。独立控制器 + 原生 Spotlight 在 525 个合成文件中排除 200 个，325 项跨页无遗漏。不能据此推算日用耗电。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共表单 UI-00／UI-01 首段。专注分类、新建联系人和扩展表单接入公共布局及单行输入。Debug 构建、5 项表单协议测试与专注离屏夹具通过，待合并。官方示例实机、主题及性能对照待验收。见[公共表单建设与验收](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共表单续作。备忘录、日历与扩展共用多行输入、复选框及相应字段样式。Debug 构建、5 项表单协议测试、专注与合成扩展表单离屏验证通过。改动待合并，真实示例交互待验收。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-02 首段。集中顶栏模式与扩展局部取消优先级，备忘录 Esc 回归宿主偏好并保留显式返回首页。Debug 构建、5 项表单协议与签名离屏回归通过。真实备忘录及扩展确认的 Esc 与动作派发仍待验收。见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-02 动作续作。扩展共用动作快照，签名离屏验证单行回车提交一次、多行仅换行。模块夹具覆盖当前选择、动作可用性及备用回车身份。待合并，实际扩展安装版待验收。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-03。日历、脚本和专注单选与扩展单选、多选共用浮层。9 项定向测试、签名离屏单选与连续多选通过，待合并和安装版验收。见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-04 首段。共享日期、安全输入、窗口尺寸和文件选择呈现，11 项协议及签名离屏回归通过。未改变文件授权或系统面板路径；待合并与安装版验收。见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-04 动态字段续作。扩展表单按 ID 定位替换字段和校验错误，内置脚本创建保留参数身份并将错误定位到输入控件。签名离屏验证通过，待合并和安装版验收。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-05 首段。词典、书签及扩展共用行布局，扩展保留附件类型和网格副标题。5 项协议与合成点击、滚动回归通过，待合并。真实扩展视觉和性能待验收。

维护记录：2026-12-09，BASE-02／EXT-01-a，阶段验收回修。专注与日历下拉锚定字段，日历时长可搜索和输入，脚本与扩展共用全宽分割线。扩展表单补齐选项图标、占位、说明首行对齐和紧凑勾选项。待合并及安装版复验。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-05 续作。Emoji、书签与扩展复用结果状态和网格媒体，分页保留当前项。11 项定向测试和 Emoji 离屏验证通过；待合并及安装版复验。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-06。内置与扩展共用阅读宿主、信息行和 Markdown。链接策略和文件预览离屏回归通过，扩展链接仍经原授权入口，待合并与安装版复验。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-07。内置 AI 与扩展共用确认呈现，系统短提示和扩展通知复用反馈语义。16 项协议与独立离屏渲染通过，签名窗口键鼠复验待补。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-08。扩展偏好和 AI 授权复用设置行／开关／子选项。20 项偏好、安装代次及权限回归通过；未改变存储或授权，安装版待验。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI-09。主题预览使用实际网格、表单、下拉、确认与反馈；浅色和深色离屏、26 项定向测试通过。样例不改变真实设置，签名窗口交互、主题对比与性能待验。

维护记录：2026-12-09，AI-08 / AI-09，PR #302。添加 API Key 检查凭据或目录访问，保存后自动同步。Ollama 自动发现当前 Host，只将用户选择的模型加入目录。离线回归覆盖受限模型 Key、目录失败后自动重试和 Ollama 手动选入，真实账户与 Ollama 服务待验收。

维护记录：2026-12-09，BASE-02／EXT-01-a，公共 UI 离屏验收。下拉、Esc 焦点恢复、合成输入法组字、确认与通知动作，以及结果行点击与滚动路由通过；危险确认改为红色。尚未替换或验收日用安装版。

维护记录：2026-12-10，BASE-02／EXT-01-a，九批公共 UI 待合并。阶段回修包含表单下拉跨窗与最低高度、日历提醒多选、Emoji 完整拟合、渐淡分割线及 Return 提交隔离。配对离屏测试和实机边界见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。不改变扩展安装准入和日历保存策略。

维护记录：2026-12-10，BASE-02／EXT-01-a，内置 UI 迁移追加至 PR #304，待合并。日历与扩展表单共享确认式日期控件，快捷链接、脚本、动态参数及专注标签接入公共字段；剪贴板、截图和快捷链接复用结果状态，窗口表单动作、设置分组、权限文案与主题预览复用公共组件。原业务草稿、提交、系统确认与权限授权路径保留。自动化证据及安装版延期范围见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-09，EXT-01-a，PR #299 第 21 批首段。JSON Format 固定版本单独审核字符串表单，支持本安装存储和复制。离线验证 SDK 1.81.2 不破坏旧版 Base64 签名收据。其余五条命令未准入，未做安装版验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 21 批次段。JSON Format 固定版本新增当前剪贴板的严格 JSON 格式化，复制默认、粘贴独立设置，写回需要成功回执。同版更新和表单存储保留已离线验证，真实剪贴板与安装版待验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 21 批第三段。JSON Format 固定版本新增选区严格 JSON 格式化，选区与剪贴板来源独立。两种旧安装的同版收据升级、存储与偏好保留通过离线验证。未操作真实选区或更换安装。

维护记录：2026-12-09，EXT-01-a，PR #299 第 21 批第四段。JSON Lines 表单接入严格全数组验证、详情预览和有回执的复制或粘贴。三种旧安装同版升级保留表单内容、选区和剪贴板偏好，离线夹具通过。其余两条 JSON Format 视图与实机验收待完成。

维护记录：2026-12-09，EXT-01-a，PR #299 第 21 批收尾。JSON Format 的普通表单与显式读取选区后的只读预览接入，累计同一固定版本六条命令。五种旧收据原地更新及离线交互通过；选区预览不自动读取、不支持粘贴或上游树状交互。安装版和真实桌面待验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 22 批首段。Dice & Coin 新增默认关闭的自定义骰子命令，支持整数范围、实时反馈和命令副标题。两命令旧安装同版更新及运行助手回归已离线通过。未新增扩展或做实机验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 22 批离线收尾。自定义骰子的无效范围提示提供直达该命令偏好的原生入口。固定命令、授权与代次重查及旧收据升级已离线验证，三条 Dice & Coin 命令均已接入。真实点击与安装版未验收。

维护记录：2026-12-09，EXT-01-a，PR #299 第 23 批首段。官方 API Examples 的 15 条命令已登记，13 条非 OAuth 使用锁定源码跑过隔离断言，OAuth 两条未运行。替身、真实缺口和实机验收分开记录，未调整运行权限或商店准入。

维护记录：2026-12-09，EXT-01-a，PR #299。新增「设置 → 开发者」与固定 API Examples 显式导入，五条示例复用签名安装和命令登记。测试通过固定源码摘要、生产构建、临时收据、命令输出及停用；不纳入商店兼容数量，不安装、不通过开发者模式扩大运行权限。

维护记录：2026-12-11，BASE-02／EXT-01-a，草稿 #304 同步已合入 dev 的 #299。Slugify 根搜索和商店详情 Run 的生产参数控件及提交门通过带替身的离屏分流验证，保留日历与扩展下拉回归。完整夹具仍复现旧基线危险确认显式点击失败，真实输入法和运行时未验收。详见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-11，BASE-02／EXT-01-a，草稿 #304 的危险确认离屏夹具改用生产 Launcher 宿主并按实际按钮坐标点击，覆盖首次确认、取消后重开、裸 Return 与单次派发；签名安装版未验。详见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。

维护记录：2026-12-11，BASE-02／EXT-01-a，草稿 #304 审查回修。选择器不再搜索内部序号，修复 Slugify 数字倒选；扩展字段键盘焦点接到实际触发器，脚本运行和扩展日期动作继续复用现有控件。扩展页面统一反馈，下载区分加载、失败与空结果，迁移剩余普通表单主动作到快照。详见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)；真实安装版交互未验。

维护记录：2026-12-11，BASE-02／EXT-01-a，草稿 #304 收口 LauncherPage 旧动作接线，补脚本保存别名并迁移剩余内置列表。书签错误与空结果区分、部分来源失败保留其余结果。主动作与菜单以当前快照解析，根搜索 Provider 和原权限流程保留。详见[公共 UI 记录](LAUNCHER-FORM-UI-PLAN.md)。
