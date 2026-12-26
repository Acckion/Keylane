# Keylane macOS Raycast 扩展接入计划

2026-11-25 · EXT-01-a · 待实施

## 目标与基线

交付目标是让现有清单中每个非 OAuth 接口都有可验证的 macOS 接入，最终让商店扩展按实际依赖自动判断能否构建、安装和运行。范围冻结在仓库现有的 `@raycast/api 2.11.1`、`@raycast/utils 2.3.3` 公共声明清单。已验证样本可能使用其他版本，例如 Lorem Ipsum 使用 `@raycast/api 2.12.1`。各版本按实际使用的接口及语义独立验收。冻结基线之后新增的接口另做版本差异表，不能以旧版通过推断新版全量兼容。

- 基线共 1,051 项，其中 **1,007 项纳入计划**，覆盖 `@raycast/api` 980 项与 `@raycast/utils` 27 项。44 项 OAuth 例外包括 `OAuth`、`OAuthService`、`getAccessToken`、`withAccessToken`。其余扩展偏好、敏感字段、用户授予的 macOS 权限、普通 HTTP 请求及 AI 提供方配置仍在计划内。
- 基线上的 696 项 supported、97 项 partial、214 项 missing 是旧兼容状态。逐项表保留这一列，macOS 的源码、运行、商店验收另登记。上轮确认的 37 项也须保留已知语义差异和安装版待验收项。
- 远端 `dev` 核对为 `41dcc4cd`，#222 和 #241 仍开放时制定本计划。当前工作树保留未合入的签名运行器、商店预览和兼容适配。首批整合时刷新前序 PR 和远端状态，保留已有工作，避免把历史证据当作当前产品就绪。
- 沿用受限 JavaScriptCore、进程隔离、宿主按能力代理和撤权机制。代码兼容、扩展命令兼容和外部服务可达性分别验收。扩展自带的 Node 包和原生模块另外建立依赖矩阵。商店中一个扩展可有多个命令，每个命令单独判定。

[基线清单](RAYCAST-API-COVERAGE.csv) · [逐项批次清单](MACOS-RAYCAST-API-BATCHES.csv) · [macOS 运行设计](MACOS-EXTENSION-RUNTIME.md) · [旧运行器行为与证据](RAYCAST-API-COVERAGE.md)

## 批次与验收

表中数字是该批**负责的清单行数**，包括已迁接口的复验、常量成员和旧版别名。一个 PR 按同一接口族交付，代理任务以独立行为及测试为单位，避免为凑条数拆开命名空间。主线是 00 → 01/02 → 03 → 05 → 06 → 07。第 04 批的纯数据与网络工作可在第 02 批后启动，React hooks 等第 03 批；第 08、09、10 批按能力分支并行，最后完成第 11、12 批的剩余关卡。

以下工作可提前并行，完整行为在负责批次收口。02 先完成存储和文件域边界，08 可提前交付文件选择和资源句柄给 04–06 使用。03 负责 React 会话和事件协议，04、05、06、07 复用同一协议。09 的浏览器桥、10 的模型映射和 11 的脚本隔离在 00 完成后即可做可行性验证，避免最后才发现系统或服务缺口。涉及前置批次的条目以最后一个验收条件通过为准，仍由逐项表指定的唯一批次计数。

| 批次 | 条目 | 接入范围 | 通过条件 |
| --- | ---: | --- | --- |
| 00 基线和验收入口 | 0 | 对照最新 dev 与前序 PR，冻结清单。把 JS 适配层、宿主能力、安装收据、命令模式、依赖兼容及验收证据关联到同一命令 ID。将临时固定样本表保留为回归集，逐步切到按命令能力判定。记录导入失败、构建失败、安装不满足与运行失败的具体原因。 | 签名宿主复验 UUID Generator、Silent Mention、Lorem Ipsum 各 3、2、5 条已审阅命令的安装、启动、重启和卸载。分开记录首方模拟、真实公开源码与安装版实机。旧签名收据按原权限继续校验。 |
| 01 纯值和兼容辅助 | 579 | `Icon`、`Color`、`Image.Mask`、快捷键、启动/返回枚举、Toast/Alert 样式、`specialKeys`、纯环境字段、随机 ID、表单校验及头像/进度图、深链字符串生成。环境/图标等引用后续原生能力的行为随相应批次复验。 | 自动比对固定 SDK 导出和别名。JSC 验证值、边界输入、随机长度、中文 URL 编码。图标走原生组件的实机证据随 05–07 验收，深链的实际启动随 07 验收。 |
| 02 偏好、存储和诊断 | 31 | 普通/敏感偏好、旧 `preferences`、命令与扩展设置入口，`Cache`、`LocalStorage` 及别名，assets/support 路径、缓存目录接口和开发诊断。整理两类存储的事务语义，补足已有快照限制、目录语义和双写原子性。 | 验证默认值、必填字段、设置定位、升级与重启、卸载、跨扩展拒绝、并发和故障恢复。权限拒绝或旧票据到达时，数据和界面都保持原状态。开发诊断无用户正文、凭据和隐私字段。 |
| 03 交互运行时与反馈 | 37 | 定义受监督的页面会话及类型化双向事件。接通 React 渲染与更新、`render`、`useId`、`useNavigation`、`useActionPanel`、公共 `Action/ActionPanel`、动态子菜单和 Push，统一 Esc、查询和返回。将阶段性 Toast 更新、确认框、两个反馈动作及 HUD 接入会话。 | 首方 Detail 样板从运行器打开到原生宿主并持续更新，覆盖按钮、快捷键、回调与 Promise 完成顺序。返回、停用、重启、超时能取消旧事件，隐藏和退出能回收。Toast/Alert 回调只能由对应的有效用户交互触发。 |
| 04 数据访问与通用 hooks | 11 | 宿主受控 HTTP(S) 与取消、响应额度、重定向及目的地校验。接入 favicon、`useFetch`、`useStreamJSON`、`executeSQL/useSQL`、`usePromise`、缓存/排序 hooks 和 `withCache`；依赖兼容单测覆盖实际使用的 URL、编码、定时与数据二进制能力。 | 公共 HTTP 和临时文件/SQLite 样板验证查询、分页、取消、缓存、二进制、无网络授权及受控数据库访问。仍处于旧查询代次的响应不能覆盖当前内容。记录包实际用到的 Node 语义。 |
| 05 List 和 Detail | 23 | 原生列表、详情、元数据/标签、筛选、空状态、分页、回调、远程资源和旧别名。扩展文字/Markdown/图片走启动器已验收的列表和详情组件。 | 首方分页搜索样板与固定版本 CHMOD Lookup，覆盖中文 IME、滚动、键盘、跨层返回、异步详情和链接。真实远程资源依赖 04，文件链接依赖 08。 |
| 06 Grid 和 Form | 65 | 网格分组、图标、内距及列导航，原生表单、下拉/标签、日期、文件、密码、Markdown、提交和 `useForm`。旧别名通过同一组件，不分叉 UI。 | 网格和表单真实样板覆盖 Esc、校验、焦点、回车、初始受控值、异步选项、日期/时区及敏感字段擦除。文件选择权限依赖 08，未接通前保留对应差异。对照现有启动器间距和滚动性能。 |
| 07 菜单栏、命令生命周期与深链 | 9 | `MenuBarExtra`、异步菜单、元数据更新、`launchCommand`、`launchType/launchContext`、深链接收与调度。复用 MenuBarRegistry，补齐后台调度、回退命令、唤醒与停用清理。 | 固定版本 Work Time Countdown 样本及跨命令首方样板。测定时、休眠、重开、取消、旧回调、目标已卸载和重复调度，验证空闲能耗。 |
| 08 剪贴板、文件与应用动作 | 40 | 剪贴板读/写/粘贴/清空和完整支持的内容类型，当前选中文本、Finder 选择项，应用目录和前台信息，打开、显示、回收、打开方式、Quick Look 及 Action/旧版别名。补齐受控文件范围和受控 Node 文件适配。 | 用命名剪贴板、临时文件和测试 App 验证内容往返、保密标记、目标切换、失效句柄、选择授权、失败后保留状态及回调。各操作按当前用户动作与收据权限核对。 |
| 09 浏览器和窗口管理 | 11 | Keylane 自有浏览器连接，按标签页和站点授予 `getTabs/getContent`，覆盖文字、HTML、Markdown 与选择器。复用 Keylane 窗口服务，分别实现前台/活动桌面列表、桌面类别、全屏和窗口位置修改。 | 用测试网页和两种浏览器、测试窗口及多显示器/空间验收。重点检查页面导航导致的旧标签页权限、系统权限撤回、前台窗口身份、全屏和空间枚举的准确性。系统缺能力时记录精确差异。 |
| 10 AI 与 Tool | 192 | 对照 SDK 验证 AI 模型常量并独立映射真实可用模型。接 Keylane AI 服务流式输出、取消、模型刷新、工具选择与确认，覆盖 `AI.ask`、`experimental_decide`、`useAI`、旧接口和 tool 入口类型。 | 确定性测试提供方验证 Promise/流事件、取消和工具确认时序，再用已配置模型验证代表命令。公开模型符号与真实可调用模型分开计数。无法等价提供的专用模型保留明确不可用错误；无授权时不得静默选用费率或能力不同的模型。 |
| 11 本机脚本与创建动作 | 9 | 接入创建 Quicklink/Snippet 和 MCP 安装声明，原生编辑/确认后才生效。分别验证 `useExec`、`runAppleScript`、`runPowerShellScript` 能否在固定隔离执行模式下接入。PowerShell 单独验证 macOS 支持和工具链来源。 | 安装 MCP 只登记经验证配置，启动流程另按宿主能力验收。脚本要先证明执行环境能限制访问和后代进程，并能在撤权时彻底回收。只交付经过证明的语义。固定动作、任意脚本文本和任意可执行文件分别验收，后一类不能用前一类的通过替代。 |
| 12 商店准入和完结审计 | 0 | 用锁定版本的真实扩展扩大样本集合，覆盖 no-view、view、menu-bar 和 tool。切换为基于能力的正式兼容判定，检查缺失接口、旧权限和安装升级。按既定 M5 工作清理发行路径与 VM 残留。 | 逐项审计、精确构建签名、CI、安装版重启/升级/撤权/卸载和真实交互。保留用户既有数据和签名要求，性能对照至少覆盖冷启动、首屏、滚动和隐藏静置。 |

[命令生命周期](https://developers.raycast.com/information/lifecycle) · [AI 接口](https://developers.raycast.com/api-reference/ai) · [浏览器接口](https://developers.raycast.com/api-reference/browser-extension) · [窗口管理接口](https://developers.raycast.com/api-reference/window-management) · [useExec 接口](https://developers.raycast.com/utilities/react-hooks/useexec)

## 每批交付与完结口径

1. 每个条目记录 macOS 行为、适用的命令模式、依赖/授权、验证路径及剩余语义差异。区分 `未迁`、`已实现待签名验证`、`部分兼容`、`已验证`、`受阻`。已有导出、所有枚举值、组件渲染和原生动作分别记录对应证据。旧 CSV 的状态不因迁移计划而修改。
2. 每个能力先用首方样板验证正常路径、权限不足和生命周期，再用固定公开扩展源码验证实际入口。商店统计按命令分别记录可构建、可安装、可启动、主要操作通过。仅能列在商店、通过导入检查或支持常量，都不能算扩展可用。
3. 每批 PR 记录前序 PR、最新基线、已验证接口与未完成差异。涉及授权的批次验证拒绝、撤权和旧票据。涉及 UI 的批次对照原生交互和性能。实机包使用本机 Apple Development 签名，记录签名配置、测试环境与结果。
4. 计划收口要求 1,007 项都有对应证据或明确阻塞。**只有 1,007 项全部验证通过，才称为非 OAuth 接口全部接通。** 任意子进程和任意脚本执行、Raycast 专属模型、系统不提供的窗口行为是独立风险。相关小组在早期并行做可行性验证。若现有隔离或系统接口无法实现准确语义，列出具体接口和受影响扩展，保留为阻塞，待产品决定后再实现相应行为。OAuth 的 44 项始终独立列示。

## 第 00 批验收记录

2026-11-25 · 独立工作树验收通过，待合并。核对的远端基线为 `dev 41dcc4cd`，前序 [#222](https://github.com/Acckion/Keylane/pull/222)（`c7b41977`）与 [#241](https://github.com/Acckion/Keylane/pull/241)（`7b1c4639`）当时均开放。保留当前 macOS 预览工作，未直接同步或改写 dev。

- 核对 1,051 条旧清单、1,007 条非 OAuth 分派与 44 条 OAuth 例外。旧清单 SHA-256 为 `707f1346966bdcfd62398a685f52bee38557f657a39f3edbc76a484b7340ab59`。
- 以同一命令审核记录绑定固定源码版本、`@raycast/api` 适配、命令模式与收据授权。构建和收据校验共用这套记录。目前整件收据共享授权，同件命令如果需要不同能力，构建先拒绝，待接入逐命令授权再开放。现有旧收据按其已签名的命令范围和授权核对，测试覆盖旧单命令制品的命令清单恢复。
- 商店区分兼容性检查拒绝、隔离构建失败、安装回执问题、待配置及运行准入失败。当前隔离编译拒绝统一归到构建阶段，尚不按每个缺失符号生成诊断。正式能力准入将在后续批次逐步替换固定样本审核范围。
- Apple Development 签名临时宿主从固定修订构建真实源代码，验证 UUID Generator 的 `formatUuid`、`packTypeID`、`parseTypeID`，Silent Mention 的 `copy-zero-width-space`、`index`，以及 Lorem Ipsum 的 `markdown`、`html`、`paragraphs`、`sentences`、`words`。三款均验证新进程重新打开同一安装、运行和卸载。只捕获输出效果，不写真实剪贴板。使用独立传统钥匙串预览配置。19 项商店观察全通过。 [签名商店报告](evidence/macos-runtime-m2/batch-00-signed-store.json)
- 21 项签名运行器观察、108 项定向 Swift 测试及 81 项发布脚本测试通过。运行器夹具显式声明反馈测试所需能力，避免新存储能力随全量集合被误授予。签名报告中的 `incomplete` 指整个 M2 的产品状态，两个报告内的测试观察均为通过。未替换本机安装版，未声称正式签名配置、正式发行或商店全量兼容。 [签名运行器报告](evidence/macos-runtime-m2/batch-00-signed-runtime.json)

## 第 01 批验收记录

2026-11-25 · 独立工作树的纯值与辅助接口验收通过，待合并。

- Apple Development 签名临时宿主从实际构建所用的两个适配包生成测试命令，并由受限 JavaScriptCore 分别在有权和无权的调用中验证本批全部 579 个导出及成员可访问。固定 `@raycast/api 2.11.1` 公共声明中的 478 个 `Icon` 成员逐个比对名称和值。其他常量、旧别名、只读值、深链编码、头像和进度图结果与旧运行器样本对照。随机 ID 验证默认长度、空值、上限、字符范围和无效长度。
- 增加 `environment.raycastVersion`，从已签名宿主的 `CFBundleShortVersionString` 传递 Keylane 版本，无版本的开发宿主使用 `0.0.0`。该值不能用来推断 Raycast 产品版本或 SDK 能力。`environment.canAccess` 核对当前调用的能力，支持已接入的 Cache、Toast、LocalStorage 和文本复制等相关入口，未授予的能力返回 false。
- 23 项签名运行器检查及 19 项签名商店检查全部通过。后者重验三款真实扩展的十条命令从构建、安装到新进程运行与卸载。108 项相关 Swift 测试、81 项发布脚本测试通过。未安装替换 Mac 上的 Keylane，未增加商店已审核命令。 [签名运行器](evidence/macos-runtime-m2/batch-01-signed-runtime.json) · [签名商店](evidence/macos-runtime-m2/batch-01-signed-store.json)
- 原生图标、头像和进度图渲染留在 05–07 批随界面验收，深链点击后的启动留在第 07 批。这些行为不计入本批的 JavaScript 证据。 [Raycast 环境接口](https://developers.raycast.com/api-reference/environment)

复验命令使用当前 Debug 构建产物和固定官方归档。

```sh
python3 scripts/verify-macos-run-m2.py --products "$PRODUCTS" \
  --batch-01 "$ESBUILD_ARCHIVE" "$RAYCAST_API_2_11_1_ARCHIVE" --report "$NEW_REPORT"
```

## 第 02 批验收记录

2026-11-25 · 存储事务及普通偏好已验证，整批仍有未完成条目，待合并。

- Cache 和 LocalStorage 可在同一次调用原子提交。两个存储独立授权、按安装隔离，各保留 32 KiB 快照上限。新格式可读取旧分离文件；后续写入仅替换相应快照，卸载清理两代文件。签名夹具复验新进程读取、失败调用不提交任何一个存储或设置操作、撤权路径拒绝，以及已授予和未授予的偏好行为。
- `getPreferenceValues` 返回本次普通偏好的独立副本；旧 `preferences` 提供只读元数据、默认配置及当前值。设置入口使用独立的 `preferences.open` 权限，按当前安装、代次和命令路由到原有扩展配置。签名夹具核对路由目标、操作顺序和未授权拒绝；原生界面定位尚未做安装版验收。商店固定审核命令未增加权限。
- `captureException` 和 `captureMemorySnapshot` 获独立诊断权限后，可记录受限的本机诊断。只保留值类别或辅助进程峰值常驻内存，不读取异常正文、动态属性或标签，不向外部发送。JavaScript 堆指标、错误页面内的诊断及开发者中心行为仍未接入，两接口保留部分兼容。
- `environment.assetsPath`、`environment.supportPath`、`Cache#storageDirectory`、`Cache.STORAGE_DIRECTORY_NAME` 仍未接通。绝对路径需要随受控文件能力（第 08 批）一起验证，缓存自定义目录同样保留差异。密码仍缺独立授权和安全存储；文件、目录和应用偏好仍缺选择和授权后的往返验证。
- 27 项 Apple Development 签名运行器检查通过，其中 4 项是本批新增场景。19 项签名商店检查、109 项 Swift 定向测试和 81 项发布脚本测试通过。三款扩展仍通过源码构建、新进程重跑及卸载。未替换本机安装版。 [签名运行器](evidence/macos-runtime-m2/batch-02-signed-runtime.json) · [签名商店](evidence/macos-runtime-m2/batch-02-signed-store.json)

第 02 批签名样本用 `verify-macos-run-m2.py --batch-02 "$ESBUILD_ARCHIVE"` 复跑；可与第 01 批参数同时使用。

## 第 03 批阶段验收记录

2026-11-25 · 受监督的双向页面会话与 HUD 选项切片已验证，整批尚未达到验收条件。

- 首方签名宿主复用现有辅助程序的签名、父进程约束、所有权描述符、退出和超时监督。一次会话只求值一次脚本，后续通过有界帧向同一 JavaScriptCore 上下文发送事件。帧绑定会话和修订号，宿主每次核对 Markdown、动作描述和动作 ID，拒绝失效修订、失效动作和已撤销调用。等待用户事件时，进程监督继续处理超时、取消和子进程退出。
- 首方样本在原进程中显示初始 Detail 数据、异步执行动作、提交新 Detail 数据并返回，验证计数状态仍在。延迟送来的上个页面动作被拦截。样本核对的是进程往返和供原生宿主使用的 Detail 数据，尚未在启动器渲染页面。
- `showHUD` 复用关闭窗口选项校验，对显式的立即或暂缓返回选项使用已有关闭窗口授权。签名样本证实有权时按顺序提交效果，无关闭窗口权限时拒绝整次调用。默认提示路径仍保留。
- 尚待接入：React 渲染和更新、签名商店 view 命令的准入、本机页面宿主和 Escape、动作菜单与快捷键、`render`、`useId`、`useNavigation`、`useActionPanel`、交互确认和 Toast 按钮。阶段性 Toast 与 Promise 等待用户交互也需随完整会话验收。本批不改商店可运行命令或兼容统计。
- 32 项签名运行器、19 项签名商店、109 项相关 Swift 和 81 项发布脚本检查通过；其中 5 项为本批的会话与 HUD 场景。三款既有扩展、10 条命令的构建、安装、新进程运行和卸载回归通过。未替换本机安装版。 [签名运行器](evidence/macos-runtime-m2/batch-03-signed-runtime.json) · [签名商店](evidence/macos-runtime-m2/batch-03-signed-store.json)

第 03 批样本使用 `verify-macos-run-m2.py --batch-03 "$ESBUILD_ARCHIVE"` 复跑。

### 第 02 批补验：资源与支持目录

2026-11-25 · 接通 `environment.assetsPath` 和 `environment.supportPath` 的受控文件子集。两个目录分别要求显式的 `files.assets.read` 与 `files.support.write` 权限，现有商店命令未增加权限。

- `/assets` 只投影签名制品的资源文件，最多 128 个、合计 512 KiB。`/support` 按安装持久保存，最多 32 个、合计 32 KiB，和 Cache、LocalStorage 共用原子提交。来宾目录由受控文件接口解析，与宿主文件路径无直接映射。
- 受审核的构建可解析 `fs`、`node:fs`、`fs/promises` 和 `node:fs/promises` 的读写文件子集。支持 UTF-8 文本与字节数据，二进制读取返回 `Uint8Array`。目录枚举、文件删除、Node Buffer 和文件描述符未纳入此次适配。 [Raycast 环境接口](https://developers.raycast.com/api-reference/environment) · [Node 文件接口](https://nodejs.org/api/fs.html)
- 35 项签名运行器检查通过，覆盖资源读取、支持文件写入、新进程重读、无授权和越界拒绝。新增 Swift 回归核对安装隔离、卸载清理和非法支持文件不会让 LocalStorage 部分提交。110 项 Swift 定向测试和 81 项发布脚本检查通过。 [签名运行器报告](evidence/macos-runtime-m2/batch-02-scoped-files-runtime.json)
- 签名构建器成功编译引用受控文件模块的首方样本。20 项签名商店检查通过，包含既有三款扩展的 10 条命令构建、安装、重开运行和卸载。 [签名商店报告](evidence/macos-runtime-m2/batch-02-scoped-files-store.json)
- 第 02 批仍未完结。Cache 目录接口、敏感偏好及文件／目录／应用选择型偏好、完整诊断和设置定位实机验收仍待完成。未替换 Mac 安装版。

### 第 02 批补验：Cache 目录、偏好与诊断

2026-11-25 · 工作树实现已接入，安装版设置交互待验收。

- Cache 提供 `STORAGE_DIRECTORY_NAME`、`storageDirectory` 和安装内的自定义父目录。默认目录为 `/support/cache`，自定义父目录限定在 `/support`。每个目录和命名空间独立，旧默认命名空间快照可读，`entries.json` 由受控文件接口只读投影，不映射宿主路径。每安装的 32 KiB 总预算继续适用。
- 文件、目录、应用选择复用原生选择面板。授权命令分别收到选中的路径和应用描述对象。选择型授权负责传值，文件操作仍按各自能力验证。
- 密码只在受保护配置和带有独立 `preferences.secrets.read` 授权的安装中启用。密钥由受保护配置派生，绑定安装身份的 AES-GCM 密文与偏好一起提交。设置界面只能查询是否已填写。仅获授权的命令能从当前运行读取密码，新修订安装需要重新填写。传统钥匙串预览保留普通功能。
- 诊断已接到扩展详情的「本机运行诊断」，每个安装保留最近 16 条，当前运行和代次有效时才发布。仅展示异常类别、辅助进程常驻内存和峰值。JavaScriptCore 公共接口不提供等价 JS 堆统计，Raycast Developer Hub 上传未接入，诊断仍按部分兼容追踪。 [Apple JavaScriptCore](https://developer.apple.com/documentation/javascriptcore) · [Raycast 诊断接口](https://developers.raycast.com/api-reference/utilities)
- 115 项 Swift 定向测试、81 项发布脚本测试和 36 项签名运行器检查通过。签名样本验证了缓存目录隔离和只读索引、密码及选择值的授权与拒绝、常驻内存及异常数据交付。未替换本机安装版。 [签名运行器](evidence/macos-runtime-m2/batch-02-preferences-cache-diagnostics-runtime.json)
- 15 项受保护配置签名检查通过，包括用已签名测试宿主重开凭据密钥、拒绝跨安装解密以及受控文件模块的签名构建。20 项预览商店检查通过，覆盖既有三款扩展 10 条命令。当前商店样本权限保持原样，新增权限的验证来自首方夹具。 [受保护配置](evidence/macos-runtime-m2/batch-02-preferences-cache-diagnostics-vault.json) · [预览商店](evidence/macos-runtime-m2/batch-02-preferences-cache-diagnostics-store.json)

### 第 03 批补验：React 挂载与交互反馈

2026-11-25 · 首方签名夹具验证真实 React 19.0.0、react-reconciler 0.31.0、scheduler 0.25.0。组件在同一 JavaScriptCore 进程内挂载，执行两次子菜单动作后产生三次不同的页面快照，React 的状态和 useId 保持稳定。测试依赖按摘要锁定，只进入测试制品。

页面协议支持最多四层的静态子菜单、确认与取消结果、Toast 主副动作。宿主按当前帧校验动作 ID 和类型。存在模态确认时只能确认或取消，菜单分组不能当作叶动作，普通菜单 ID 不能当作 Toast 按钮，失效帧和撤权沿用已有拒绝路径。

115 项相关 Swift 测试及 32 项 Apple Development 签名运行器检查通过，其中新增 6 项 React 与反馈场景。当前验证覆盖渲染夹具和宿主协议。正式运行器中的 Raycast React 适配器、商店视图命令准入，以及 Launcher 的原生呈现、快捷键、动态菜单、确认框、Toast 按钮和交互 Promise 尚未接入，整批仍未完成。 [签名报告](evidence/macos-runtime-m2/batch-03-react-feedback.json) · [React 渲染器接口](https://github.com/react/react/tree/main/packages/react-reconciler)

### 第 03 批续验：生产 React 路径与启动器

2026-11-25 · 代码已接到签名构建、运行准入和 Launcher，待合并。运行器已经过首方签名样板验证，安装版交互与公开 view 扩展尚未验收。

- 签名构建仅为明确审核的 view 命令引入按完整性锁定的 React 19、react-reconciler 和 scheduler。实际构建使用统一的入口包装与 API 适配器，原始入口路径、收据、授权与撤权机制继续复用。签名样板也验证了构建产物保留 MIT 通知。
- Launcher 使用公共页面、Markdown、动作菜单、返回与快捷键路径。支持同一会话内的 Detail 更新、`render`、`useId`、`useNavigation`、`useActionPanel.update`、Action.Push、动作分组和动态子菜单。无效修订、未授权的宿主动作、没有 UI 宿主的视图调用均拒绝。离开或隐藏页面取消会话，旧会话不能发布；签名样板核对撤权停止进程。本批未增加任何默认商店授予。
- 支持确认和取消 Promise、危险按钮样式、Toast 样式、阶段更新和两个原生按钮。HUD、关闭窗口、清搜索和回根页继续各自核对原有授权。Modal 等待不会占用事件队列。首方签名样板验证了确认、取消、父页面状态、菜单查询、撤权和授权不足。
- 本阶段只支持受监督的 Detail。确认框记住选择、自定义图标、会话外 Toast 按钮和部分外观语义未做到 Raycast 等价。列表、网格、表单及其他页面组件由后续批次负责。签名样板不等于已有公开商店 view 命令通过实机测试。未覆盖 Mac 安装版。
- 112 项 Swift 定向测试、81 项发布脚本检查、40 项签名运行器检查及 21 项签名构建和商店检查通过。三款原有公开扩展十条无界面命令保持可构建、安装、运行和卸载。
- [37 项独立证据](evidence/macos-runtime-m2/batch-03-interface-evidence.csv) · [签名运行器复验](evidence/macos-runtime-m2/batch-03-launcher-signed-runtime.json) · [签名构建与真实扩展回归](evidence/macos-runtime-m2/batch-03-launcher-signed-builder.json) · [Raycast 动作菜单](https://developers.raycast.com/api-reference/user-interface/action-panel) · [Raycast 导航](https://developers.raycast.com/api-reference/user-interface/navigation) · [Raycast 确认](https://developers.raycast.com/api-reference/feedback/alert) · [Raycast Toast](https://developers.raycast.com/api-reference/feedback/toast)

## 第 04 批首轮：Promise 与安装内数据

2026-11-25 · EXT-01-a · 独立工作树，前序 [#252](https://github.com/Acckion/Keylane/pull/252) `1b41d0be`，构建底座 [#241](https://github.com/Acckion/Keylane/pull/241)。本轮接入 11 项中的 6 项，不改前序 PR 或旧兼容统计。

| 接口 | 本轮接入 | 已知差异 |
| --- | --- | --- |
| `usePromise` | React 当前请求代次、防止旧结果覆盖、取消信号、按游标／页累加、重新验证和失败回滚 | 不增加独立壁钟事件源。等待真实宿主 I/O 的请求将在数据桥补验 |
| `useCachedPromise` | 先读安装内缓存，可保留前一结果，首屏刷新和乐观回滚复用 `usePromise` | 有界 JSON 值，不支持 Node Buffer 序列化或自定义计时防抖 |
| `useCachedState` | 支持同名状态共享、命名空间、函数形式更新，跨辅助进程重开恢复 | 只写受保护的 Cache 快照，受现有容量限制。同帧写合并，不新增后台定时器 |
| `useLocalStorage` | 复用第 02 批安装内存储，支持 JSON 值及读、写、删除 | 不仿真旧 Node 二进制编码 |
| `useFrecencySorting` | 频率／时间衰减、本地记录、稳定的未访问顺序、支持命名空间和重置 | 每个命名空间只保留优先级最高的 32 条记录，不声称与 Raycast 算式一致 |
| `withCache` | 无界面和视图命令共用；缓存键区分参数类型，支持重开恢复、过期、结果校验和显式清除 | 未授权时仅计算，无持久化。非 JSON 或超限结果不入缓存 |

视图复用第 02 批的按安装 Cache／LocalStorage。仅持有相应能力时传入快照。每帧变化经有界解码和宿主校验，在会话仍活跃且租约有效时原子提交。读取 hooks 不更新 LRU。离开页面或撤权时不得提交晚到写入。未扩大现有商店命令的授权，未开启网络、未安装覆盖。

112 项 Swift 定向、81 项打包脚本、46 项 Apple Development 签名运行检查通过。6 项新增场景覆盖旧查询迟到、游标分页、失败回滚、两种存储重开、纯缓存过期／自定义校验／清除、无授权和隐藏后晚到写入。签名验证使用首方命令，经同一注册表、签名运行助手与租约接入，不代表公开扩展或已安装 Launcher 实机验收。[签名报告](evidence/macos-runtime-m2/batch-04-data-hooks-signed-runtime.json)

复跑时在第 03 批签名运行器参数上增加 `--batch-04`，同样使用固定 esbuild 与 React 归档。

下一轮以类型化宿主请求接入 HTTP(S) 和受控 SQLite，随后完成 `useFetch`、`useStreamJSON`、`getFavicon`、`executeSQL`、`useSQL`。网络需验证每次连接和跳转的目的地、额度与取消。SQLite 只读能力应绑定明确的数据库来源，不通过原始宿主路径或全盘访问绕过授权。

[Promise 契约](https://developers.raycast.com/utilities/react-hooks/usepromise) · [带缓存的 Promise](https://developers.raycast.com/utilities/react-hooks/usecachedpromise) · [缓存状态](https://developers.raycast.com/utilities/react-hooks/usecachedstate) · [本地存储](https://developers.raycast.com/utilities/react-hooks/uselocalstorage) · [频率排序](https://developers.raycast.com/utilities/react-hooks/usefrecencysorting) · [withCache](https://developers.raycast.com/utilities/functions/withcache)

### 第 04 批收口：受控 HTTP 与只读 SQLite

2026-11-25 · 11 项均已接到当前受限运行器的相应入口。没有新增商店默认授权，也未改动前序 [#252](https://github.com/Acckion/Keylane/pull/252) 或 [#241](https://github.com/Acckion/Keylane/pull/241)。下表按当前隔离支持范围验收，不改旧 CSV 的兼容状态。

| 接口 | 已接通并验证 | 保留差异 |
| --- | --- | --- |
| `useFetch` | 受控 GET／HEAD，状态、Content-Type、自定义解析与映射、JSON／文字／二进制响应，查询变更和退出取消 | 只在视图会话中使用。不支持认证、任意头、请求体、完整 Web Fetch 或 Node 网络栈。二进制可用但不进入 JSON 缓存 |
| `useStreamJSON` | 受控 HTTP(S) 和签名 `file:///assets/` 来源。支持数组路径、按页处理、筛选和转换，不为翻页重复下载 | 每个资源上限 64 KiB，解析后按页消费。尚无大文件的增量下载、落盘和流式读取，不映射宿主文件或 `/support` |
| `getFavicon` | 生成同源 `/favicon.ico` 描述符及 fallback／mask／size。通过受控 HTTP 复验图标字节 | 不调用第三方 favicon 服务。第 05 批验收原生列表图片渲染 |
| `executeSQL` | 两种命令模式均使用已签名资源中的 SQLite 字节，支持只读单条 SELECT／CTE、结果额度、JSON／二进制列 | 不开放系统数据库、本机路径、写入、多语句、附加数据库、扩展加载、虚拟表或全盘访问 |
| `useSQL` | 共用 `executeSQL`，使用已有请求代次和错误状态 | 不弹全盘权限提示。未授权返回错误 |

- HTTP 只由宿主按命令审核记录中的站点授权发出。每跳筛选解析地址后再连接该地址，TLS 仍校验原域名。拒绝保留和私网地址、凭据、自定义端口、跨站重定向和 HTTPS 降级。只支持 IPv4，最多两次同源重定向和 64 KiB 正文。不使用 Cookie、系统 HTTP 代理或鉴权。
- 请求和结果使用独立的会话编号。宿主仅在上一帧通过活跃界面和租约校验后接收 I/O，响应与原生动作有固定分派顺序。页面退出、请求替换和撤权取消未完成请求。SQLite 在签名辅助进程中查询容量受限的内存副本，宿主不解析来宾 SQLite 文件。
- 使用生产会话、原生协议、Apple Development 签名辅助进程复验。HTTP 的离线样板覆盖二进制、重定向重新校验、查询替换取消、关闭取消与无授权不发请求。SQLite 以合成数据库复验读取及对写入、附加库、多语句和非资源路径的拒绝。118 项 Swift 核心测试、51 项签名检查和 81 项打包脚本检查通过。默认跳过 1 项需联网的测例，单独试测结果见下。
- 真实公网 TLS 成功路径仍待验收。对公开 `example.com` 的试测中，本机 DNS 返回 `198.18.0.0/15` 的保留地址，宿主在连接前正确拒绝。没有放宽规则或更改本机网络。尚未用公开商店扩展或实际安装版验收。
- [签名报告](evidence/macos-runtime-m2/batch-04-data-access-signed-runtime.json) · [useFetch](https://developers.raycast.com/utilities/react-hooks/usefetch) · [useStreamJSON](https://developers.raycast.com/utilities/react-hooks/usestreamjson) · [getFavicon](https://developers.raycast.com/utilities/icons/getfavicon) · [executeSQL](https://developers.raycast.com/utilities/functions/executesql) · [useSQL](https://developers.raycast.com/utilities/react-hooks/usesql)

## 第 05 批：List 与 Detail

2026-11-25 · EXT-01-a／EXT-03 · 从第 04 批 `95ef522d` 续接，前序 [#252](https://github.com/Acckion/Keylane/pull/252)，构建底座 [#241](https://github.com/Acckion/Keylane/pull/241)。23 个条目都接到现有签名 view 会话，逐项证据单独登记，不改旧 CSV 的兼容状态。

- 主列表、搜索框、行、分组、筛选、空状态和详情分栏复用 Launcher 控件。行 ID、查询、下拉选择、翻页和标签都使用带版本的宿主事件。列表支持受控搜索、默认模糊匹配、分组、关键词、附件与异步详情。原生选中项先高亮，动作和详情等当前帧确认选中项后才可使用。加载更多由列表尾部进入视口或键盘继续向下触发，每个列表尾只请求一次。
- `List.Dropdown` 复用搜索式筛选菜单和 ⌘P，支持分组、默认或受控选择以及扩展自己的查询回调。显式启用 `storeValue` 时只在获现有 Cache 权限的安装持久化，禁止持久化时本次选择仍然有效。
- 主详情与选中行详情共用 Markdown 和元数据，包括标签、标签动作、链接与分隔线。HTTP(S) 链接仅在当前页面上由用户点击后打开，文件和自定义协议均拒绝。图标、独立 Markdown 图片与 favicon 仅使用当前运行票据授权的签名资源或第 04 批受控 HTTP，加载有并发和大小上限，退回符号图标时不会加载本机文件。当前原生位图支持 PNG、JPEG、GIF 首帧和 ICO。
- 固定公开样本 CHMOD Lookup `d1e3f6e498147698d981c6a1d5be848b80a6c744` 的两个源文件逐一核对 SHA-256，由同一适配器重新构建，经签名安装记录和运行助手验证 8 条样例、搜索框受控更新、`755` 的分栏结果、无效输入和文本复制意图。剪贴板由样板拦截，公开样本未加入商店授权清单。
- 能力边界：32 KiB 页面帧、最多 180 行和 100 个筛选选项（同时受帧预算限制）。不承诺 Raycast 模糊排序、富媒体 Markdown 和颜色规则完全等价。文件链接留给第 08 批。未替换 Keylane 安装版，中文 IME 实际输入、原生指针/滚动和窗口内渲染，以及公网图片成功路径需要另行实机验证。首方验证覆盖的是签名运行与原生宿主协议，不能据此宣称商店已开放。

完整核心回归 581 项，580 项通过、1 项联网专用测试按默认配置跳过；81 项发布脚本测试与本批 57 项 Apple Development 签名检查通过，其中 6 项为本批新增。Keylane 本机 Debug 构建通过。

[签名报告](evidence/macos-runtime-m2/batch-05-list-detail-signed-runtime.json) · [23 项逐项证据](evidence/macos-runtime-m2/batch-05-interface-evidence.csv) · [Raycast List](https://developers.raycast.com/api-reference/user-interface/list) · [Raycast Detail](https://developers.raycast.com/api-reference/user-interface/detail) · [CHMOD Lookup 固定源码](https://github.com/raycast/extensions/tree/d1e3f6e498147698d981c6a1d5be848b80a6c744/extensions/chmod-lookup)

签名复跑在第 04 批命令上加 `--batch-05 --batch-05-chmod-source "$PINNED_CHMOD_FILES"`。

## 第 06 批：Grid 与 Form

2026-11-25 · EXT-01-a／EXT-03 · 从第 05 批 `f2575c02` 续接，前序 [#252](https://github.com/Acckion/Keylane/pull/252)，构建底座 [#241](https://github.com/Acckion/Keylane/pull/241)。本批 65 条旧清单中，64 条已接入当前隔离子集，`Form.FilePicker` 仅有占位和拒绝路径，等待第 08 批的文件授权与句柄。原有兼容状态未改写。

- Grid 复用原生 `ResultGrid` 与列表的搜索、筛选、选中项、下拉、分页和动作快照。支持分组覆盖列数、内距、比例、适应方式，以及文字、颜色、签名或受控 HTTP 图像。跨组上下移动保留列位置，落到较短行时取最后一项。
- Form 支持普通及多行文本、开关、下拉、标签、日期、密码、Markdown 说明、分隔线及原生网页链接。字段事件和提交都校验当前帧、字段类型和选择范围。普通文本合并快速输入；密码只在显式提交时传给命令，不回显到宿主帧，提交、离页后清除宿主草稿。不复用本机钥匙串或全盘访问。
- `Action.SubmitForm`、`Action.PickDate` 与旧别名共用同一入口。纯日期用 UTC 日历日表示，日期时间使用 ISO 8601 时间点；宿主验证有效日期和上下界。`useForm` 支持初值、受控字段、校验、重置、设置值/错误、聚焦指示和提交。
- 仍不声称与 Raycast 完全等价。文件选择未开放，密码不支持来宾预填或逐键回调，日期时间控件为分钟级，网格高级装饰和外观、焦点与 IME 的实机行为仍需验收。没有新增公开商店权限或替换安装版。

本轮通过 583 项核心测试，另有 1 项可选的公网测试按默认设置跳过。59 项 Apple Development 签名运行检查与 81 项发布脚本测试通过。第 06 批签名样板验证网格分组覆盖、筛选及返回、校验失败后重试、日期与表单提交、文件输入拒绝。

[签名报告](evidence/macos-runtime-m2/batch-06-grid-form-signed-runtime.json) · [逐项记录](evidence/macos-runtime-m2/batch-06-interface-evidence.csv) · [Grid 契约](https://developers.raycast.com/api-reference/user-interface/grid) · [Form 契约](https://developers.raycast.com/api-reference/user-interface/form) · [useForm 契约](https://developers.raycast.com/utilities/react-hooks/useform)

签名复跑在第 05 批参数后追加 `--batch-06`。

### Grid 分组与离屏验证

2026-12-26 · EXT-03 · 基于 `dev` 的 `cc8867f4`，本地待合并。网格与列表共用筛选菜单和空状态操作选择。未改变扩展准入或资源权限。

| 提交 | 实现 | 验证 |
| --- | --- | --- |
| `d64f8e12` | `Grid.AspectRatio` 的七种字符串在生成界面数据时转为数字。分组可以覆盖列数、比例、内距与适应方式。网格支持分组副标题、卡片副标题、提示和关键词搜索。 | 未命名的新卡片不显示或搜索内部 ID。旧数据仍可使用原有标题。空分组不干扰移动，筛选后保留当前组的布局。 |
| `7105e76f` | 下拉选项保留图标与关键词，短菜单为分组标题预留高度，长菜单可滚动。加载期间隐藏空状态专属操作。 | 匹配中文与英文关键词、分组标题。合成事件检查默认选择、选项变化、分页和加载、空结果、选中卡片间的操作切换。 |
| `7461d300` | 依据浅色和深色外观选取图标颜色，支持带透明度的颜色。 | 离屏读取系统圆形符号的中心像素，核对两种外观的颜色。 |

**当前分支。** [网格投影](../Tests/KeylaneCoreTests/MacOSGridProjectionTests.swift) 10 项与 [列表回归](../Tests/KeylaneCoreTests/MacOSReviewedRaycastListTests.swift) 4 项通过。合成节点使用项目的 JavaScriptCore 适配代码与 Swift 解码器，覆盖未知字符串、错误类型和越界拒绝。完整宿主 Swift 类型检查通过。

运行 `bash scripts/verify-extension-grid.sh` 可从临时目录编译并执行[离屏检查](../Tests/Integration/extension-grid-main.swift)。七种比例和旧数字 `0.25`、`1.25`、`4` 都测量了默认网格、分组覆盖和分组继承。下表是扣除内距后的内容区尺寸，两种外观均通过。

| 容器宽度 | 默认三列 16∶9 | 两列分组 3∶2，四周各 4 点 | 下一组继承 |
| --- | --- | --- | --- |
| 468 点 | 144 × 81 | 212 × 139 | 144 × 81 |
| 760 点 | 241 × 136 | 358 × 236 | 241 × 136 |

**旧包兼容。** 旧包可能直接发送原始字符串。宿主解码仍由 [#306](https://github.com/Acckion/Keylane/pull/306) 的 `7215d0f4` 负责。仅在临时副本应用其解码与测试，并加入 [#307](https://github.com/Acckion/Keylane/pull/307) 的 `d509f1a6` 中的 `GridSectionFixtureTests`。为 `GRID_SECTION_FRAMES` 提供合成的默认、数字和旧字符串三组数据，16 项通过、0 跳过，其中包含上面的 14 项。未引入 #307 的运行环境。

**待实机验收。** 已安装的旧包、真实命令的首屏、长列表滚动、键鼠操作、图片加载和回调仍需在安装版验证。此次使用合成数据与离屏原生组件，未启动应用或第三方扩展。保留原有接口表的统计口径。

## 第 07 批：菜单栏、命令生命周期与深链

2026-11-25 · EXT-01-a／EXT-02 · 续接第 06 批 `acf628eb`，保持前序 [#252](https://github.com/Acckion/Keylane/pull/252) 的提交独立。本批九条清单已接到受限运行器，其中基本菜单、启动类型和 JSON 上下文有签名运行证据。旧兼容状态不改写。

- 菜单栏使用 AppKit 的 `MenuBarRegistry`。打开或到期刷新时由助手生成有界快照，显示静态快照时没有常驻扩展进程。异步菜单加载结束才更新快照。点击重新执行短会话，只有当前菜单树与点击时一致才回放有效叶动作。支持子菜单、分组、分隔线和字符快捷键。
- 显式激活一次后才定时刷新，遵循清单间隔且最短为一分钟。禁用和退出撤销任务；睡眠暂停，唤醒不补跑错过的周期。无界面定时命令只支持不要求启动参数的条目。设置与目录仍以同一已安装代次为准。
- `launchCommand` 需要单独授权，支持同一安装的有效兄弟命令、一次转发、有限 JSON 上下文和 fallbackText。后台运行不能再次转发或提出前台动作。宿主重新核对注册状态和安装代次。暂不支持跨扩展或同一安装混合运行模式的构建；返回的 Promise 确认请求已排入当前帧，不能用来判断目标已经启动。
- `updateCommandMetadata` 可替换或清除命令副标题，按安装代次隔离，只保留于本次应用进程。外部 `keylane://extensions/<owner>/<extension>/<command>` 链接仅走现有命令目录，用户确认后重新核对。保留既有 Raycast URL 生成语义，不注册 `raycast://`。Launcher 用户主动选为回退命令时可传入查询文字。
- 固定公开源码 Work Time Countdown `72ab63313b0e2f0afbeb8eae9a6b48435583037e` 和其锁定的 date-fns 2.29.3 进入临时签名样板。样板使用合成偏好，未加入默认商店审核清单。本批未替换 Mac 安装版，实际菜单打开、睡眠／唤醒、冷启动、空闲能耗与外部链接确认仍需实机复验。
- 第 06 批剩余的 `Form.FilePicker` 继续留到第 08 批，与文件授权和临时句柄一起交付。

Mac 构建、586 项核心测试、66 项签名运行检查和 81 项发布脚本测试通过。核心测试另外有 1 项可选公网用例按默认设置跳过。签名覆盖异步菜单、菜单拒绝、固定 Countdown、前后台上下文、转发许可及不存在目标时不提交任何效果。

[签名报告](evidence/macos-runtime-m2/batch-07-lifecycle-signed-runtime.json) · [逐项证据](evidence/macos-runtime-m2/batch-07-interface-evidence.csv) · [菜单栏契约](https://developers.raycast.com/api-reference/menu-bar-commands) · [命令契约](https://developers.raycast.com/api-reference/command) · [Work Time Countdown 固定源码](https://github.com/raycast/extensions/tree/72ab63313b0e2f0afbeb8eae9a6b48435583037e/extensions/work-time-countdown)

签名复跑基于第 06 批参数，追加 `--batch-07 --batch-07-countdown "$PINNED_COUNTDOWN_SOURCE" "$PINNED_DATE_FNS_ARCHIVE"`。

## 第 08 批 文件选择、剪贴板与桌面动作

2026-12-02 · EXT-01-a／EXT-03 · 基于第 07 批 `ecb83ae4`，待合并。

- `Form.FilePicker` 连接原生选择面板，按字段限制文件、目录和多选。回调和提交只返回本次页面访问的临时引用。清空、重选、移除字段和离开页面会使旧引用失效。宿主操作前复核文件身份，拒绝伪造引用、其他会话的引用和被替换的文件。
- 受监督的前台页面可以按收据授权读写当前剪贴板、清空或跨应用粘贴。支持文字、数字、HTML 与单个文件引用，保留保密标记，不向扩展返回带保密、瞬态或自动生成标记的当前项。历史偏移 1–5 另需收据授权，逐次由宿主确认，返回最近的文本型记录及有界 HTML。不会向扩展开放历史文件路径或图片。粘贴使用现有系统授权与焦点检查，保留启动器。
- Finder 选择、焦点应用的选中文本、前台应用、默认或候选应用分别经宿主能力代理。无目标的 `getApplications()` 合并运行中的普通应用和 Keylane 已索引的已安装应用，最多 32 项，应用描述不泄露安装路径。打开文件、选择打开方式、Finder 显示、Quick Look 和废纸篓使用现有原生组件或系统 API。受控浏览器打开仅接受 HTTP(S)。打开方式和废纸篓在用户继续操作时重新核对授权和目标。废纸篓一次最多八项，当且仅当 AppKit 确认整批完成时执行 `onTrash`，部分完成会返回已移动数量。
- 受控 `node:fs/promises.readFile` 支持临时引用对应的单个普通文件，限 8 KiB，可用 UTF-8 或字节数组，宿主在后台通过已核对身份的描述符读取。不开放真实路径、遍历、同步读取所选文件、写入或链接跟随。原有只读资源和扩展支持目录行为继续独立授权。

这些接口接入现有审核、收据和手势检查，不增加公开商店命令权限。剩余差异见下方，无界面命令和前台页面现已共用宿主桌面操作与回执。签名测试用合成剪贴板和临时文件，没有操作用户的通用剪贴板或替换安装版。

第 08 批续验中，Apple Development 签名运行器 84 项观察均通过，其中本批 20 项。53 项定向 Swift 测试中 52 项通过、1 项为默认关闭的公网冒烟测试，81 项发布脚本检查通过。

[签名报告](evidence/macos-runtime-m2/batch-08-signed-runtime.json) · [逐项证据](evidence/macos-runtime-m2/batch-08-interface-evidence.csv) · [Raycast 表单](https://developers.raycast.com/api-reference/user-interface/form) · [Raycast 动作](https://developers.raycast.com/api-reference/user-interface/actions) · [Raycast 剪贴板](https://developers.raycast.com/api-reference/clipboard)

同日续验：新增剪贴板历史的读取、取消和缺少独立授权，以及批量废纸篓的成功回调、取消和部分失败样例。使用临时数据库与合成宿主回执，不动真实历史或文件。


### 无界面命令和完成回执

- 用户显式启动且有收据授权的无界面命令，现在可读取当前剪贴板、读选中文本和 Finder 选择、查找前台或可用应用，复制、粘贴、清空剪贴板以及打开文件、HTTP(S) 网址或在 Finder 显示。剪贴板历史与废纸篓复用独立授权和原生确认，仅在启动器窗口可用时请求。后台命令不能调用这些新路径。文件操作只接受同次运行从 Finder 或剪贴板得到的临时引用。
- 前台页面的 `onOpen` 等待系统打开完成，`OpenWith` 等待用户选择且系统确认成功，`onCopy` 等待剪贴板写入，`onShow` 等待 Finder 接受定位请求。粘贴只在目标应用同一文本字段的内容和光标变化都核对成功时触发 `onPaste`，仅发送按键不算成功。焦点、剪贴板代次、命令授权或页面发生变化时停止或丢弃回执。
- 兼容边界。不可读的目标控件、纯文件或无文本回退的富文本粘贴不能给出成功回执。无界面命令不提供 Quick Look、打开方式选择窗口和 `Form.FilePicker`。历史文件与图片仍不开放，应用目录不等于系统中所有注册应用。旧的只有普通复制授权的无界面命令继续使用原有的执行后提交。新的双向路径每次最多 8 个操作，保留 5 秒 CPU 限制并单独设置 45 秒等待上限。未新增商店授权或替换安装版。

## 第 00 批续作：逐命令授权与构建入口

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261) · 基于 00–08 集成头 `dfe1a99b`。

- 新签名制品逐命令记录权限，安装层保留总集合仅用于核对安装记录。就绪判断、资源注入、密码注入和运行票据使用当前命令的权限，不能继承兄弟命令的权限。旧收据保留原签名和验证行为；新签名使用独立域，改写封装版本不能让它被当成旧的共享权限收据。
- 安装时按命令判断运行模式、偏好和配置。确定不满足准入条件的命令不进入签名安装清单，不阻挡同行的合格命令。构建、签发和恢复共用同一个安装入口集合。
- 无界面命令使用其原适配器，视图／菜单栏命令使用独立渲染适配器。两者可由同一构建计划表达，且签发时重建同一计划核对产物。尚未以真实混合扩展做商店全流程验收。
- 尚未替换固定审核名单。根据源码和依赖自动判定未知扩展、将单条编译失败隔离并给出具体 API 或依赖诊断，是下一段工作。没有扩大剪贴板、文件或其他宿主能力的默认授权。

验证：25 项定向 Swift、81 项发布脚本检查和 15 项临时签名宿主观察通过。签名样本用同一个构建计划编译无界面、视图和菜单栏，保留 React MIT 通知，核对无界面产物没有打入 React。安装、重开、禁用和卸载由首方样本验证，不等于混合扩展已经走完商店安装。见 [签名报告](evidence/macos-runtime-m2/batch-00-command-admission-signed.json)。

### 第 04 批续作：受控请求方法与正文

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- GET、HEAD、OPTIONS 使用原读取权限。POST、PUT、PATCH、DELETE 只走 HTTPS，且要求命令有独立的 `data.http.write` 授权。除文本外，支持最多 4 KiB 的 ArrayBuffer 和类型化数组正文。宿主自行生成 Content-Length，不接受来宾声明分帧。请求头限下列业务用途：Content-Type、Accept/Accept-Language、条件请求和幂等键；仍不使用 Cookie、自动凭据或代理。
- 使用同一站点授权、每跳地址校验和取消路径。禁止跨主机和 HTTPS 降级。301/302 的 POST 与 303 的写请求按 Fetch 规则转 GET 并丢弃正文，保留 307/308 的同源方法与正文，可选择遇到重定向即报错。写请求不写入 hooks 的持久缓存。
- 公网复验：系统解析 example.com 得到保留网段，宿主正确拒绝。真实公网 TLS 成功路径仍未取得证据。本轮不修改系统 DNS 或扩展商店默认权限。流式大响应、显式认证和用户授权的 SQLite 数据库均待续接。

[Raycast useFetch](https://developers.raycast.com/utilities/react-hooks/usefetch) · [Fetch 重定向语义](https://fetch.spec.whatwg.org/#http-redirect-fetch)

验证：签名运行器 86 项检查全部通过，新增允许写请求的二进制正文回传和只读授权拒绝。定向 Swift 14 项通过、1 项公网用例默认跳过，单独运行公网用例如上未通过。见 [签名观察](evidence/macos-runtime-m2/batch-04-http-methods-signed.json)。

### 第 04 批续作：显式 HTTP 认证

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- 扩展可在请求选项中显式提供 `Authorization: Basic …` 或 `Authorization: Bearer …`。只有原读／写权限与独立 `data.http.authenticate` 同时有效时，才可向已授权 HTTPS 站点发送。
- 扩展不能让宿主自动读取钥匙串、浏览器 Cookie 或代理凭据。认证头只允许同源 HTTPS 跳转，仍逐跳核对地址和当次授权。不接受跨站跳转、明文 HTTP、不支持的认证格式或包含控制字符的头。
- 携带认证头的 `useFetch` 与 `useStreamJSON` 不读取或写入持久 hooks 缓存，包括请求参数和返回数据。不将认证头作为诊断或验收证据保存。没有改变公开商店的默认权限。
- 流式大响应、用户授权的只读 SQLite 和公网 TLS 成功路径仍待续接；本轮签名认证使用离线夹具。

[HTTP Basic 契约](https://www.rfc-editor.org/rfc/rfc7617.html) · [Bearer 请求头契约](https://www.rfc-editor.org/rfc/rfc6750.html)

验证：88 项签名检查均通过。新增用例验证获权发送、拒绝未获权读取，以及即使有 Cache 权限也不写入缓存。16 项定向 Swift 测试通过，公网用例按默认配置跳过。81 项发布脚本检查通过。见 [签名记录](evidence/macos-runtime-m2/batch-04-http-auth-signed.json)。

### 第 04 批续作：顶层 JSON 数组增量读取

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- 对 HTTP(S) GET 的顶层数组，宿主按需读取和解码 HTTP 正文，扩展逐项解析及分页。第一页可以在响应结束前交付；读下一页不重发请求。支持 Content-Length、chunked 和连接结束定界。
- 每会话最多两个打开的流，每次拉取最多 16 KiB，单个 JSON 项最多 16 KiB，响应总预算 384 KiB。页面重查、退出和撤权沿用会话取消，并释放对应连接。流式结果不写持久缓存。
- 字符串或正则 `dataPath`、非 GET 及签名资源仍走原有的小响应路径。没有开启普通 `useFetch` 的无界流读取，也未映射真实本机路径。公网 TLS 成功和用户授权的只读 SQLite 仍未验收。

适配目标参考 [Raycast useStreamJSON](https://developers.raycast.com/utilities/react-hooks/usestreamjson)。本实现不会把远端资源完整写入扩展支持目录。

验证：90 项签名检查均通过，新增用例验证约 140 KiB 的多页 Unicode 数组和无授权拒绝。15 项定向 Swift 用例通过，1 项公网用例默认跳过；81 项发布脚本检查通过。见 [签名记录](evidence/macos-runtime-m2/batch-04-http-stream-signed.json)。

### 第 04 批续作：用户选中的只读 SQLite

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- `useSQL` 与 `executeSQL` 可查询用户在当前扩展表单中选择的数据库。扩展需要文件选择与独立的 `data.sqlite.selection.read` 能力，只能传入选择器返回的临时引用。页面离开、选择更新或授权撤销后，旧引用不能用于新的查询。
- 只接受不超过 512 KiB 的独立 SQLite 文件。拒绝 WAL 格式、存在 journal／WAL／SHM 附属文件、读取期间变化的文件以及原始本机路径。宿主只复制快照，签名辅助进程在内存内执行受限的单条只读查询，扩展只收到查询结果。不会开启全盘访问，也不改变商店默认授权和无界面命令的签名资源能力。
- 这与 [Raycast useSQL](https://developers.raycast.com/utilities/react-hooks/usesql) 允许使用本机路径的入口有意不同。打开中的数据库、无界面命令查询用户文件和安装版原生选择器实机验收仍不在本次范围。

验证：93 项签名检查均通过，其中新增 3 项覆盖合成数据库获权查询、缺少权限和选择撤销。定向 Swift 测试 20 项通过、1 项联网用例跳过，81 项发布脚本测试通过。见 [签名记录](evidence/macos-runtime-m2/batch-04-selected-sqlite-signed.json)。

## 第 06 批续作：原生表单焦点

2026-12-02 · EXT-03 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- 表单使用原生焦点状态触发已订阅的 `onFocus`／`onBlur`，保留当前值的类型。编辑不会移除排队的焦点事件，提交仍等待之前的字段事件。回调只投递到当前页面；发出密码字段的焦点、失焦、编辑事件均被拒绝，密码仍只经显式提交发送。
- `autoFocus`、字段 `ref.current.focus()`、`useForm().focus()` 及校验失败自动聚焦共用原生焦点路径。显式请求按序编号，离开后再次请求同一字段也能执行；宿主会滚动到请求的字段。不增加扩展权限。
- 本轮不包含字段 ref 的 `reset()`，未替换安装版。鼠标、Tab、中文输入法以及系统弹层中的实际焦点仍待实机验证。

契约参考 [Raycast Form](https://developers.raycast.com/api-reference/user-interface/form) 和 [useForm](https://developers.raycast.com/utilities/react-hooks/useform)。

验证：Mac 应用编译通过。37 项定向 Swift 用例中 36 项通过、1 项公网用例跳过；93 项 Apple Development 签名运行检查通过。第 06 批样板覆盖原生事件协议的聚焦、失焦、输入值、校验聚焦、同字段重复请求以及提交返回。此样板通过宿主模拟焦点事件，未注入实际鼠标或键盘。见 [签名记录](evidence/macos-runtime-m2/batch-06-native-form-focus-signed.json)。

### 第 06 批续作：字段重置、记忆与 Markdown 快捷键

2026-12-02 · EXT-03 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- 字段 `ref.current.reset()` 恢复挂载时的初值或 `defaultValue`。受控字段通过 `onChange` 请求调用方更新。密码清空但不发回调，文件选择清空并撤掉旧临时引用。重复重置使用递增编号，可覆盖未发送的旧编辑。
- 普通字段的 `storeValue` 复用已授权的扩展缓存。接受提交后按命令、字段 ID 与类型保存。受控值覆盖已记忆值，取消或校验返回 `false` 不写入，失效选项回退。上限沿用有界缓存，密码和文件选择不保存，同一命令内不同表单要用不同字段 ID。
- 开启 `Form.TextArea.enableMarkdown` 时，原生编辑器处理 ⌘B／⌘I，将 Markdown 标记插到选区两侧，保留 Unicode 选区，输入法组合期间不拦截。未加入实时语法高亮，安装版实际按键和输入法仍待验收。

参考 [Raycast 表单接口](https://developers.raycast.com/api-reference/user-interface/form)。

验证：Mac 构建通过，95 项 Apple Development 签名检查通过，其中新增两项覆盖重复重置、接受／拒绝提交与重新打开、缺少缓存授权。37 项定向 Swift 测试通过（另有 1 项可选公网用例跳过），覆盖 Unicode 选区和容量边界。81 项发布脚本测试通过。见 [签名记录](evidence/macos-runtime-m2/batch-06-native-form-state-signed.json)。

## 第 03／07／08 批续作：确认框、菜单栏与桌面交互

2026-12-02 · EXT-03 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- 确认框的图标复用扩展图像组件。「不再显示此确认」只在用户通过按钮明确作答后，由宿主按安装代次、命令和确认文本记录。Esc 不记录；卸载清理。重放只回答扩展自己的确认，不产生一次新的桌面动作手势，也不会绕过剪贴板历史与废纸篓的宿主确认。参考 [Raycast Alert](https://developers.raycast.com/api-reference/feedback/alert)。
- 菜单栏接入原生 Option 备用项、继承快捷键、副标题及提示。连接原生菜单的跟踪更新，异步快照内容变化时请求更新当前展开菜单。点击重建快照仍需匹配旧项，普通点击与快捷键传 `left-click`。原生右键当前未接，Option 和展开更新在安装版上的实际表现待复验。参考 [Raycast 菜单栏接口](https://developers.raycast.com/api-reference/menu-bar-commands)。
- 剪贴板历史按实际复制顺序提供文本、限额 HTML 或单个本机文件引用。宿主先取得当次历史授权，文件还需要用户确认具体路径，并在同意后重验文件身份。扩展只得到临时引用，不读真实路径，不恢复系统传输素材。程序调用 `showInFinder` 现在等待 Finder 接受定位才能完成。文件或无法验证的富文本粘贴、无界面命令的 Quick Look 与打开方式不在本次接入内；图片不是冻结的 Raycast 剪贴板返回类型。参考 [Raycast 剪贴板接口](https://developers.raycast.com/api-reference/clipboard)。

验证：98 项 Apple Development 签名运行检查通过。新增场景覆盖记忆确认不产生桌面手势、备用菜单回调及单文件历史引用；Finder 定位复验成功回执、原始路径和外部引用拒绝。原生 AppKit 菜单夹具确认备用项、Option 快捷键、副标题、提示和动作派发。61 项定向 Swift 用例通过，1 项可选公网用例跳过，81 项发布脚本测试通过。未安装或操作真实剪贴板。见 [签名记录](evidence/macos-runtime-m2/batch-03-07-08-native-interactions-signed.json)。

### 第 07／08 批续作：右键和无界面文件面板

2026-12-02 · EXT-03 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261) · 已同步 `dev bbee4c88`。

- 菜单项右键通过 AppKit 菜单项视图捕获，仅对有双按键回调的扩展菜单项启用，内置菜单仍用标准行。左右键均校验当前菜单快照，右键送 `right-click`，键盘和无障碍激活仍走普通动作。右键不赋予新的桌面动作能力。参考 [AppKit 菜单项视图](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MenuList/Articles/ViewsInMenuItems.html)。
- 无界面命令可在前台仍聚焦的 Keylane 中通过 `__keylanePreviewSelectedFile`／`__keylaneOpenSelectedFileWith` 使用已有文件授权和当次临时引用。它们是 Keylane 桥接入口，不把 Raycast 的 JSX 动作变成无界面公共 API。Quick Look 等已显示的预览关闭后完成。「打开方式」仅在系统实际打开成功时完成；取消、撤权、过期或替换的引用均不产生成功回执。
- 安装版状态栏物理右键、Option 样式、菜单跟踪刷新，以及 Quick Look／打开方式窗口与应用焦点仍待实机验收。文件或无法验证的富文本粘贴、Markdown 实时高亮仍是实现差异，并非已交付接口。

验证：102 项 Apple Development 签名运行检查通过，新增 4 项覆盖右键回调及文件面板成功、取消和撤权。另有 AppKit 合成事件检查确认右键、移出后松手取消、无障碍按下与 Option 元数据；未实际打开用户菜单。61 项 Swift 定向测试（外加 1 项公网用例跳过）和 81 项发布脚本测试通过。见 [签名报告](evidence/macos-runtime-m2/batch-07-08-secondary-click-file-ui-signed.json)。

### 第 09 批起步核对

- 宿主的 `SystemNavigation` 已有当前焦点窗口、屏幕可见窗口和窗口定位流程，可以复用。屏幕可见窗口不等同于完整的跨屏桌面清单，不能拿它的数据冒充 `getDesktops`。先接独立授权下的只读窗口投影，窗口调整再绑定当次原生窗口身份。参考 [窗口管理接口](https://developers.raycast.com/api-reference/window-management)。
- 仓库当前没有供扩展读取标签页 DOM 的浏览器连接。该能力需要 Keylane 自己的连接、标签页授权和导航失效处理，不能用普通 HTTP 获取代替。参考 [浏览器接口](https://developers.raycast.com/api-reference/browser-extension)。本节是实现前核对，尚未接通第 09 批接口。

### 第 08 批审查修复：打开方式的鼠标作用域

2026-12-02 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261) · 审查线程 `PRRT_kwDOVplZmc6-mauv`。

- 启动器的本地点击监听只把仍有授权的扩展「打开方式」窗口和它确实挂载的选应用面板视为本次交互。选择应用和点「打开」不会因为落在独立窗口而撤销自己的作用域。内置文件操作窗口不获此豁免。
- 点击其他窗口、隐藏启动器、撤权、切换会话或关闭面板均结束这次操作。取消关闭附属选择器，打开完成仍重新核对本次授权。
- `bash scripts/verify-file-actions.sh --routing-only` 使用窗口身份替身覆盖有效窗口、确切子面板、外部点击、撤权、关闭和替换，无需打开任何窗口。安装版的物理鼠标操作仍待验证。

### 第 09 批前置：CI 完整运行

2026-12-03 · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- [原 CI](https://github.com/Acckion/Keylane/actions/runs/46882447926) 的 AI 集成已通过。串行 `Checks` 达到 50 分钟上限，在命名剪贴板与预览这一步取消，后续步骤未执行。
- 文件搜索的独立夹具继续各自编译、运行，并各用单独临时数据目录。同一 CI 作业只编译一次夹具共用的 `KeylaneCore`，只从同提交、同架构、同优化级别且核心源码未改动的检出中复用，不跨作业存储。无窗口文件面板路由回归也加入常规 CI。
- 本机用共享产物完整运行十个文件夹具，含实际 FSEvents 的合成目录测试。优化级别不匹配的产物按预期拒绝。无窗口路由和 81 项发布脚本回归通过。这不是新提交的 GitHub 全量验收。

## 第 09 批首段：只读窗口

2026-12-03 · EXT-01-a · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。前置 CI 在 `e1e8f3b3` [通过](https://github.com/Acckion/Keylane/actions/runs/46995401780)。

- `WindowManagement.getActiveWindow()` 读取启动器之前应用的焦点窗口，找不到时拒绝。`getWindowsOnActiveDesktop()` 仅报告当前屏幕上可唯一确认的普通应用窗口，排除本应用、已最小化和歧义窗口，最多 16 个。复用宿主已有 AX 队列、系统授权与窗口管理开关；不弹系统授权框。
- 两项使用独立命令授权。仅前台无界面调用或明确视图动作可查。返回不含窗口标题、原生窗口／进程 ID 或应用路径；只提供本次会话的临时 ID、边界和应用名称／bundle ID。读回前重查授权、会话及目标。没有伪造桌面 ID，也不提供窗口写操作。
- `getDesktops`、`setWindowBounds` 以及浏览器标签和内容连接尚未接入。可见窗口子集不等于完整的虚拟桌面枚举，安装版实际权限、多显示器和台前调度仍待验证。参考 [窗口接口](https://developers.raycast.com/api-reference/window-management)。
- 验证：Mac 应用构建、65 项定向 Swift 测试（另 1 项可选公网用例跳过）、81 项发布脚本测试和 109 项 Apple Development 签名运行检查通过。第 09 批新增七项签名夹具，以合成窗口覆盖两类授权、后台拒绝、无焦点窗口和视图非手势拒绝。没有读取用户实际窗口。见 [签名报告](evidence/macos-runtime-m2/batch-09-readonly-windows-signed.json) 和 [逐项记录](evidence/macos-runtime-m2/batch-09-interface-evidence.csv)。

### 第 09 批续作：窗口位置、尺寸和进入全屏

2026-12-03 · EXT-01-a · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- `WindowManagement.setWindowBounds` 接入独立的 `desktop.windows.write` 授权。只允许修改当前前台命令先前取得的临时 ID，并且它仍对应启动器打开前应用的同一个聚焦窗口。视图命令的读取和修改分别由明确动作触发；后台、过期 ID、焦点变化及已撤销授权不允许写。读权限不会获得写入口，原生可写标记也按写授权屏蔽。
- 支持部分位置或尺寸参数（保留其余轴），以及进入全屏。不将窗口移到屏幕外。写入按阶段重验系统授权、命令租约和焦点身份，只有系统回读确认目标后才报告成功。系统拒绝或中途撤权可能留下已完成的部分修改，不在撤权后强行回滚。
- 不接受 `desktopId`，未接跨虚拟桌面修改与桌面枚举。不激活其他应用，不返回隐私字段，未更改商店默认授权。浏览器连接仍是独立工作。参考 [Raycast 窗口接口](https://developers.raycast.com/api-reference/window-management)。
- 验证：Mac 构建、66 项定向 Swift 测试（1 项可选公网用例跳过）、81 项发布脚本测试以及 113 项 Apple Development 签名检查通过。新增夹具覆盖视图写入、无界面位置及全屏请求、缺写权限与过期 ID。只使用合成窗口，不实际改变用户的窗口或安装版。见 [签名记录](evidence/macos-runtime-m2/batch-09-scoped-window-write-signed.json)。

### 第 09 批续作：桌面枚举核对与浏览器只读桥

2026-12-03 · EXT-01-a · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261)。

- **虚拟桌面枚举保持未支持。** Apple 的公开接口能通知 Space 切换，或提供显示器与窗口，未找到公开接口能列出所有当前和非当前虚拟桌面并分配稳定 ID。不把显示器编号、窗口布局或通知计数伪装成桌面 ID，也不调用私有窗口服务。[Space 切换通知](https://developer.apple.com/documentation/appkit/nsworkspace/activespacedidchangenotification) · [ScreenCaptureKit 公开数据](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)
- **浏览器先接主机协议与最小读取。** 两项独立授权分别读取获准标签元数据和纯文本。只接受浏览器侧明确批准的单文档、短期临时 ID 与 HTTPS 来源；不返回路径、标题、查询参数或片段。正文至多 3 KiB，回复至多 8 KiB。在读前、读后核对连接和文档代次，同源导航也淘汰旧文档。无连接、无权限、已撤销、CSS、HTML 和 Markdown 均拒绝。视图须用户动作，后台不开放。
- **只有合成连接。** 产品尚未安装或接通真实浏览器连接器，因此不会读任何实际标签页，也不宣称浏览器 API 已可日常使用。正式连接要由浏览器侧明确取得当前标签页的授权，浏览器安装和连接握手单独交付。这与 AI Chat／Quick AI 的公开网页读取 [#267](https://github.com/Acckion/Keylane/pull/267) 无共用数据入口。[Raycast 浏览器接口](https://developers.raycast.com/api-reference/browser-extension)
- **窗口复审修复。** 窗口模块停用或开关关闭会同步撤销跨线程的宿主租约，AX 队列每次修改前检查完整授权；关掉再打开不会复活已发出的请求。运行助手提高桌面授权传输容量，仍逐项检查命令授权，回归覆盖同时授予当前全部桌面能力。
- 验证：Mac 构建、71 项定向 Swift 测试（另 1 项可选联网用例跳过）、81 项发布脚本测试。签名首轮两条旧夹具未过，复跑 120 项全过，包括新增七条浏览器与全能力授权用例。只用合成标签页，不读取真实浏览器或替换安装版。见 [签名报告](evidence/macos-runtime-m2/batch-09-browser-permission-signed.json)。

## 第 10 批首段：扩展 Tool 注册与监督契约

2026-12-03 · EXT-01-a · [草稿 PR #261](https://github.com/Acckion/Keylane/pull/261) · 前序 `83865b4b`，合入 `dev 78eaa5f3`。File AI 夹具保留 #267 的网页工具依赖及第 09 批之前补入的 Finder 选择辅助文件。

| 路径 | 本段证据 | 仍未接通 |
| --- | --- | --- |
| `tools` 声明 | 独立解析有界声明，工具不进入启动器命令目录。测试拒绝重复声明、同代次不同制品、退役安装复活。 | 安装清单、构建入口、签名收据和实际 SDK 导出未登记 Tool。 |
| 权限与调用 | 测试注册默认为拒绝。显式授权才返回工具定义，实际调用还需确认绑定同一工具和参数。不同安装的调用不可混用。撤权、重新授权、替换及卸载淘汰旧授权。 | 未连接 `AIToolRun` 的原生确认、模型接收方和发送前复查。 |
| 执行与结果 | 合成 Swift 执行器验证允许、拒绝、取消、超时和在途撤权。同安装至多一个执行任务，输出仅接受有界文本，不返回资源句柄。超时从执行开始，不计入用户批准等待。 | 未接签名子进程；合成执行器会响应取消，不能证明任意扩展进程可被终止并回收。没有实际提供方、模型、AI.ask、experimental_decide 或 useAI 的验收。 |

本机 macOS 编译成功，58 项定向 Swift 测试通过（含 5 项本批新增测试），另 1 项可选公网测试未运行。81 项发布脚本测试及版本检查通过。未运行安装版、真实浏览器、第三方脚本或模型，也未重跑第 09 批签名验收。

下一步从现有签名安装目录取出经过审核的 Tool 入口。复用 `AIToolRun` 为同一调用和接收方提供确认，将安装代次与授权持续校验至结果交付；把扩展输出当作不可信文本，不直接触发后续本机动作。扩展执行继续使用受监督隔离助手，必须在取消或撤权时终止并回收进程。此切片不接 #268 的 AI Chat／Quick AI MCP 路径，不增加商店准入或兼容计数。第 09 批仍未接真实浏览器与虚拟桌面枚举。[Raycast Tool 接口](https://developers.raycast.com/api-reference/tool)

### 第 10 批续作：签名 Tool 进程与逐次确认

2026-12-03 · EXT-01-a · 草稿 #261 · 前序 `56aef15b`。

- 使用已有 App Sandbox 助手、签名规则、摘要检查和进程监督器。独立 Tool 入口只接收已匹配制品摘要的同步 JavaScript 函数与本次 JSON 参数，最多返回 8 KiB 文本。不给网络、文件、进程、扩展状态或桌面桥。每次创建新进程；取消或撤权时关闭监督管道，等待退出并回收后才结束调用。
- 复用 `AIToolRun` 和 `AIToolApprovalBroker`，同一调用的参数、直接接收方和模型在确认中显示，缺接收方或旧批准不能运行。成功结果保留授权检查到调用完成及传输前验证；进度不显示原始文本，模型接收外部工具内容后不再调用其他工具。
- 9 条 Apple Development 签名首方用例覆盖允许、拒绝、缺接收方、旧批准、错误摘要、运行中撤权、取消、超时和结果交付前撤权。已启动的用例核对该次确切子进程已被回收。复验使用 `scripts/verify-macos-run-m2.py --products <SwiftPM 调试产物目录> --batch-10-tools --report <新报告路径>`。[签名记录](evidence/macos-runtime-m2/batch-10-signed-tools.json)
- 夹具在测试宿主显式登记工具、模拟点击原生批准 broker 的按钮，未显示 App UI，未联网或调用真实模型。尚未接商店 Tool 构建及安装收据、用户授权设置及产品对话的工具发现，也未支持 Raycast Tool 的异步 JavaScript 与 `confirmation` 导出。未更改第 09 批限制、#268 或兼容计数。
- 整合 `dev 49c97bd4` 时保留 #268 的独立 MCP 功能，仅将其准备步骤接到共用的完整调用参数，并保留 MCP 与 Finder 选择两项集成编译依赖。

### 第 10 批续作：商店登记、用户授权与对话发现

2026-12-03 · EXT-01-a · 草稿 #261 · 前序 `28ab2eeb`。

- 商店登记和 Launcher 命令分开。只有宿主明确审核了来源修订、完整项目摘要、入口和参数架构的同步 Tool 才会进入现有受控构建。P-256 收据同时核对 Tool 制品、签名和构建清单，不把 Tool 投影为 Launcher 命令。未审核的 `tools` 声明不改变原有普通命令安装或浏览行为。生产审核清单当前为空，只有独立签名测试宿主注入合成来源。
- 已安装 Tool 的单独开关默认关闭，授权写入现有受保护注册表。授权绑定安装、代次和一次性更新的授权标识，更新、停用和卸载不继承。AI Chat 和 Quick AI 共用目录，只发现已授权工具。应用在向模型声明工具、逐次确认、执行及交付结果前重查相应权限。Tool 和普通扩展命令共用同一配置的单运行槽。
- Apple Development 签名商店夹具用自建包跑了现有构建、签名、安装、受保护预览注册表、目录和隔离执行。12 项检查通过，包括未授权不可见、签名收据错配、拒绝、正常结果和旧授权失效。原有 9 项签名进程／审批回归通过，174 项定向 Swift 测试和 81 项发布脚本测试通过，另 1 项可选公网检查未运行。未执行安装版 UI、公开扩展或真实模型。[商店签名记录](evidence/macos-runtime-m2/batch-10-signed-store-tool.json)
- 仍未支持仅有 Tool 的扩展、异步 Tool、扩展导出的 `confirmation` 或 AI 提及／资源入口。宿主逐次审批不会执行来宾的确认代码。扩展侧 `AI.ask`、`useAI`、模型符号和实际可调用模型仍属后续范围。不改 #268 的 MCP 接入或兼容统计。[Raycast Tool 契约](https://developers.raycast.com/api-reference/tool)

### 第 10 批续作：异步 Tool 与撤权后输出

2026-12-03 · EXT-01-a · 草稿 #261 · 前序 `3c01e156`。

- 受审核 Tool 可以返回在 JavaScriptCore 微任务中完成的原生 Promise，结果仍只接受最多 8 KiB 的纯文本。拒绝、自定义 thenable、尚未完成的 Promise、非文本和超限结果均拒绝。不添加计时器、事件循环或文件和网络桥。进入异步计算后超时仍由签名助手的现有监督机制负责回收。
- 签名商店夹具的第二个修订实际构建并调用了异步 Tool。第 10 批定向签名检查 16 项、商店签名检查 13 项通过。生产审核清单仍为空，来宾 `confirmation`、仅含 Tool 的包、依赖外部事件的异步工作以及 `AI.ask`／`useAI` 未接通。[隔离进程记录](evidence/macos-runtime-m2/batch-10-async-signed-tools.json) · [商店记录](evidence/macos-runtime-m2/batch-10-async-signed-store-tool.json)
- 修复 #261 的 Codex 审查意见。Tool 结果交付后，输出增量和完成前仍复查当前会话及授权。用合成订阅 CLI 验证撤权后重新启用不能恢复旧授权，迟到增量不会显示，旧回合也不会被标为成功。未调用真实模型或替换安装版。

### 第 10 批续作：扩展确认说明

2026-12-03 · EXT-01-a · 草稿 #261 · 前序 `3fd17877`。

- 宿主审核记录显式标注带 `confirmation` 的入口。Keylane 用本次调用的同一组参数在单独签名隔离进程中求取说明，确认后再启动新的执行进程，不共享来宾状态。没有声明此审核能力的 Tool 不启动说明进程，导出不符时拒绝执行。
- 支持同步返回或已完成 Promise 的 `message` 与 `info`，只显示有界纯文本。可识别 `regular`／`destructive`，不允许扩展改变按钮或宿主审批规则。图片、未知字段、不可见控制字符等拒绝。扩展返回 `undefined` 只省略附加说明，不能跳过原生逐次确认。接收方、模型、原始参数与权限均由宿主控制。
- 首方合成签名商店 17 项、签名运行器 16 项通过。验证同一输入、不同进程、空说明仍需批准、非法说明拒绝，以及说明已出现后撤权再开启仍不能执行旧请求。67 项 Swift 测试、81 项发布脚本测试通过，另 1 项可选公网用例未运行。生产审核清单未开放，也未做安装版 UI、真实扩展与真实模型验收。[签名商店记录](evidence/macos-runtime-m2/batch-10-confirmation-signed-store-tool.json) · [Raycast Tool 确认契约](https://developers.raycast.com/api-reference/tool)

### 第 10 批续作：仅含 Tool 的扩展

2026-12-03 · EXT-01-a · 草稿 #261 · 前序 `5c74a607`。

- 对宿主审核的固定来源和完整项目摘要，允许 `commands` 省略或为空，但必须存在有效的单独 Tool 构建单元。签名收据仍绑定安装、修订、制品摘要、构建清单和审核策略。零入口收据即使签名有效也拒绝，混合包不能以 Tool 掩盖全部普通命令未通过。
- 不合成 Launcher 命令，也不授予任何普通命令权限。安装默认不向 AI 会话声明工具，用户授权后只进入 AI 工具目录。每次调用仍需确认；撤权、更新或卸载会淘汰已发出的许可。当前仅验收不依赖运行时 `@raycast/api` 的纯 JavaScript Tool；未审核 Tool-only 包不进入正式下载或执行。
- 20 项仅 Tool 的首方签名商店检查和 17 项混合包回归通过。两个修订分别验证省略 `commands` 和空数组，另验证签名空收据拒绝及授权后无法从 Launcher 调用。174 项定向 Swift 与 81 项发布脚本测试通过。普通公开商店浏览和签名策略不变，生产 Tool 审核清单仍为空。[签名记录](evidence/macos-runtime-m2/batch-10-tool-only-signed-store.json)
- 另修复 #261 的 Codex 复审意见，在思考摘要等进度事件显示前重查权限。合成 CLI 回归覆盖撤权并重新开启后的正文、思考摘要与完成边界。不接真实模型、第三方扩展、外部事件异步或 Mac 安装版。

### 第 10 批原型：视图动作触发 AI.ask

2026-12-03 · EXT-01-a · 基线 `8ace2cdc` · 从独立工作树 `38af431b` 摘取到草稿 #261。

- 首方签名 React 视图从显式 Action 调用 `AI.ask`，使用有界提示词和最终文本。已审核视图的宿主在当前调用注入合成提供方，正常产品不创建此桥，签名权限表及商店配置没有新增授权。挂载、数据回调及没有桥的会话不会触发同意流程。
- 复用原生审批 broker，被批准对象绑定完整提示词、命令、安装代次、HTTPS 端点和模型。端点、模型或许可变化后，旧同意不发出请求。发出后取消、撤权、超时及迟到结果会终止或丢弃，在送回视图前再次核对会话与授权。
- 定向回归用纯内存提供方，不联网或读取凭据。复验入口是 `scripts/verify-macos-run-m2.py --products <SwiftPM 调试产物> --batch-10-ask <固定编译器归档> <固定 React 归档目录> --report <新路径>`。签名宿主不显示用户窗口。未接生产模型映射、账户、网络、无界面命令、流式 `.on` 或 `useAI`。[签名夹具记录](evidence/macos-runtime-m2/batch-10-ai-ask-local-signed.json)
- 集成工作树复验通过 8 项 AI.ask 和 16 项原有签名 Tool 检查，结果与原记录一致。177 项定向 Swift 及 81 项发布脚本测试通过，1 项可选公网用例跳过。前序 `8ace2cdc` 的 [GitHub CI 第 2 次运行](https://github.com/Acckion/Keylane/actions/runs/47125522059/attempts/2) 已通过，不作为本提交远端 CI 的结果。

### 第 10 批原型：手动非流式 useAI

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `88e83ccf`。

- `useAI` 复用同一条 `AI.ask` 请求与原生批准链，仅支持最终文本与 `data/error/isLoading`。调用方必须显式使用 `execute: true`，再由当前页面的明确用户 Action 同步调用 `revalidate`。挂载、重渲染、启用开关以及 React effects 不发送请求。在途重复点击合并，完成后再次调用打开一条新的逐次批准。
- 参数变更、关闭启用、组件卸载和导航离开会取消相应请求，并清除旧输入的加载/结果状态。撤权、停止和超时沿用宿主检查。没有桥时明确报告不可用，不打开批准窗口或调用提供方。
- 10 项首方签名 `useAI` 场景及 8 项既有 `AI.ask` 回归通过。验证双调用不重发、重渲染保留结果、同一 Action 改提示词时移除旧请求、批准前及执行中切换输入、切页返回、卸载重挂、停用、撤权及关闭。仅内存假提供方，未开放应用生产桥；未联网、读凭据或操作安装版。[合成签名记录](evidence/macos-runtime-m2/batch-10-use-ai-signed.json)
- 与上游不同，本原型不在渲染或输入变化后自动执行，不默认流式输出，只接受 `execute` 和 `stream: false`，不实现回调、失败 Toast 配置、模型选项或自动重试。[Raycast useAI](https://developers.raycast.com/utilities/react-hooks/useai)

### 第 10 批原型：模型符号与显式映射

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `d94bafcd`。

- 视图适配器公开迁移清单冻结的 182 个 `AI.Model` 名称。值是 Keylane 内部别名，不是上游枚举原值或提供方 ID，且不证明模型可用。不改兼容计数。直接传入提供方 ID、未知别名、未映射别名或显式的 `undefined` 都不会回退到默认目标。省略模型选项仍使用测试宿主显式配置的默认目标。
- 只有测试宿主配置了一条映射。来宾可选符号，但不能提供端点、费率或实际模型 ID。原生逐次确认展示解析后的端点与模型，且与同一安装、命令、参数绑定。更换映射或撤权会废弃待批准和待交付的旧请求，重新授权不恢复它们。
- 25 项签名检查通过，包含固定映射、未知与未映射、阻止来宾指定端点、映射变更和撤权，及原有 `AI.ask`／`useAI` 回归。179 项定向 Swift 及 81 项发布脚本检查通过，1 项可选公网用例未运行。仍只使用假提供方，未接真实模型与账户。上游当前可回退到相似模型，本原型明确不回退。[签名记录](evidence/macos-runtime-m2/batch-10-ai-model-mapping-signed.json) · [Raycast AI 模型契约](https://developers.raycast.com/api-reference/ai#ai.model)

### 第 10 批原型：宿主 HTTP 接收方绑定

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `17e8bbbf`。

- 新增宿主专用的 OpenAI 兼容文本传输入口。仅向已批准的完整 HTTPS 补全地址及模型发送一个非流式用户提示词。不携带历史、附件、工具或自定义参数。专用会话不继承 Cookie、系统凭据存储及额外请求头，拒绝全部重定向，包括同源改路径。
- 传输前复核有效性，交付前再次复核。拒绝包含工具调用的应答、超过 64 KiB 的响应和超过 8 KiB 的最终文本。这里的请求描述并非批准令牌，实际接线仍须由当前会话的逐次原生批准路径调用，并绑定提供方连接、配置变更和撤权状态。
- 新传输用内存 URLProtocol 验收，不打开窗口或联系外部端点。原 AI.ask／useAI／映射复验独立使用 25 项首方签名检查，未走新传输；180 项定向 Swift 无失败，其中 1 项可选公网用例跳过，81 项发布脚本检查通过。
- 没有把新入口注册进应用，没有读取真实密钥、使用真实网络或模型、改变商店授权、提高兼容计数或更换安装版。

### 第 10 批原型：Launcher 模型选择与逐次确认

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `2b0d8b5e`。

- Launcher 的扩展视图可按访问注入请求处理器，普通商店路径仍不注入。宿主显式指定连接 ID 或 SDK 别名映射，通过现有 AI 设置快照解析。全局默认和未映射别名不会回退。当前仅允许有配置的 HTTPS OpenAI 兼容文本连接，不读取来宾提供的连接和凭据。
- 使用现有原生 AI 确认组件，显示来源扩展、命令、完整发送正文、地址与模型。拒绝和 Esc 不发请求，普通命令的回车或动作菜单不批准。原生确认后才签发一次性传输授权，发送前、读取密钥后和结果交付前复核。
- 连接变更、全局停用或切页会让当前授权失效。配置先禁用再恢复也不能复活旧请求。离线集成使用内存假配置与 URLProtocol，不访问系统钥匙串或真实模型。当前没有录入白名单、没有新增用户设置，也没有启用普通商店路径。原生控件实机交互与真实提供方另行验收。
- 25 项首方签名回归复跑通过，覆盖既有视图事件、AI.ask 和 useAI。181 项定向 Swift 无失败，其中 1 项可选公网用例跳过；81 项发布脚本测试通过。签名回归不代表新 Launcher 控件的安装版验收。

### 第 10 批续作：安装收据与模型授权入口

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `6b575278`。

- 扩展商店详情只对签名安装收据中逐命令审核过的视图显示「扩展 AI 请求」。授权默认空，用户显式选一个 HTTPS OpenAI 兼容文本连接或撤销。别名未配置仍拒绝，不回退到全局模型。记录仅保存连接 ID 和授权修订，不保存提示词、地址或密钥。
- 授权写入现有受保护注册表，使用安装 ID、代次、来源及旧授权修订复核。撤销后重新授权会签发新修订，旧页面不恢复。停用、更新和卸载不继承授权。Launcher 逐次确认仍须展示具体发送内容与接收方。
- 隔离视图不再因注入了宿主处理器就自动获得 AI 能力。每次请求需要签名运行票据中的 `ai.ask`，且宿主须核对受保护授权。未授权、撤权或同扩展的普通命令不能调用。旧登记没有新增默认权限。
- 本轮使用自建签名包、首方签名宿主和离线替身分别回归，没有添加公开扩展到审核清单，不调用真实模型、不访问应用凭据或替换安装版。
- 26 项签名运行场景通过，新增「有宿主处理器但没有签名票据授权」拒绝。离线宿主集成亦验证收据失效不能打开确认或发出请求，已排队结果不会在撤权后交付。182 项定向 Swift 无失败，1 项可选公网用例跳过。81 项发布脚本测试通过。[签名回归记录](evidence/macos-runtime-m2/batch-10-ai-authorization-signed.json)

### 第 10 批续作：公开扩展样板审查

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `829df46e`。

- 将 Duck Facts 的 `Generate Fact About Ducks` 作为首个候选。固定上游修订 `e38232e713cc42a58cac81b8d3af9261fd1624e5`，MIT 许可，锁文件解析到 `@raycast/api 1.104.25` 与 React 19.0.0。该视图把固定鸭子主题提示词传入 AI，请求数据范围容易核对。[视图源码](https://github.com/raycast/extensions/blob/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/duck-facts/src/index.tsx) · [锁文件](https://github.com/raycast/extensions/blob/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/duck-facts/package-lock.json)
- 接入 `environment.canAccess(AI)` 以反映当前视图实际拥有的 AI 能力。签名回归检查有授权、有签名但没有宿主处理器、有宿主处理器但没有签名授权这三种状态。实际请求继续受页面动作与逐次批准约束。
- 样板准入仍待完成。上游会在页面挂载时调用 AI，并传入 `creativity: "high"` 和特定模型别名。首轮试验需保留显式「New Fact」动作入口，并为该命令配置明确的模型映射。兼容 `creativity` 需要单独决定支持范围；公开扩展与安装版验证待完成。

## 第 11 批首段：快捷链接与文字片段草稿

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `b9be05a9`。

- 原生 Launcher 视图接入 `Action.CreateQuicklink` 和 `Action.CreateSnippet`，旧版 `ActionPanel.Item.*` 复用同一实现。签名票据分别授予两项草稿权限，当前视图的用户动作可将有界字段交给内置编辑器。保存由编辑器处理；返回原扩展时启动新的页面会话。
- 快捷链接预填名称、地址和可选应用 bundle ID，使用现有占位符与打开方式。Raycast 的快捷链接图标和按名称指定应用暂不映射。片段预填名称、纯文本和可选关键词。动作仍可自定义标题和快捷键。 [Raycast 创建动作](https://developers.raycast.com/api-reference/user-interface/actions#action.createquicklink)
- 开发状态为「已实现待验证」。Duck Facts 安装验收留待后续；本段的构建、签名样板、保存及返回交互同样待验证。MCP 安装动作和三项脚本接口待推进。

### 第 11 批续作：MCP 服务登记

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `04f9b054`。

- 接入 `Action.InstallMCPServer` 和 `ActionPanel.Item.InstallMCPServer` 的配置登记。已签名视图持有独立权限且用户触发动作时，由 Launcher 显示原生确认，列出来源扩展、命令、服务名和准确地址。点击保存前再次核对当前窗口、页面、命令票据和安装代次。
- 首段接受 Raycast 标为 `sse` 的无凭据 HTTPS 声明，保存名称、可选描述、地址和来源。扩展详情可查看或移除，同一来源的同一地址不会重复登记。带认证字段、stdio 命令、参数或环境变量的配置未接通。[Raycast 配置示例](https://github.com/raycast/extensions/blob/bf168693b5ace22ae1f964381701d833acd3a141/extensions/model-context-protocol-registry/src/registries/builtin/configuration.ts)
- 登记服务保持未连接，真实传输属于 AI-17 后续工作。第 11 批三个脚本接口仍待处理。此段本地构建、签名样板与安装版交互暂缓，保留为已实现待验证。

### 第 11 批续作：useExec 离线原型

2026-12-04 · EXT-01-a · 草稿 #261 · 前序 `1a6d8fd`。

- 使用真实 React 和首方签名视图宿主组装 `useExec` 原型，复用 `useAI` 的显式动作、取消和过期结果管理。替身只接收一个固定操作的短文本，在内存构造输出。正式 `useExec` 入口明确报告不可用，替身代码只存在于测试目录。
- 覆盖挂载时无请求、重复点击只启动一次、成功输出与 `parseOutput`、失败、超时、修改参数、卸载、模拟撤权与重新授权后丢弃旧结果。替身拒绝 shell 选项。本轮的超时和撤权都是模拟输入，可证明页面效果。已有 AI 签名回归另覆盖切页。
- 27 项签名场景通过，含 1 项用例按顺序检查上述 `useExec` 行为和 26 项已有 AI 场景。176 项定向 Swift 测试无失败，其中 1 项可选公网用例跳过。真实进程、缓存与完整 hook 语义仍待评估。AppleScript 和 PowerShell 继续保留为不支持，未更改兼容计数。 [签名测试记录](evidence/macos-runtime-m2/batch-11-use-exec-prototype-signed.json)

## 第 12 批首段：商店状态与固定公开样本

2026-12-04 · EXT-01-a · 草稿 #261 · 静态基线 `73323bfb`，其 GitHub Checks 已通过。

目录、安装、启动和核心操作是四个不同的状态，按来源修订、命令 ID 或 Tool 名称记录：

- **可浏览。** 商店列表读取公开目录元数据，即使没有兼容审查或运行配置也可以列出。点击「安装扩展」仅发起尝试，目前按钮主要检查运行后端和 macOS 平台；逐命令准入仍由固定来源、SDK 版本、清单、签名和能力校验确定。
- **可安装。** 只有构建和签名收据实际提交后才记已安装。收据只列入通过准入的入口，详情能标记目录中未纳入安装的命令。能读取清单、存在接口导出和点击安装按钮均不计入。
- **可启动。** 已安装命令按安装 ID、命令 ID、安装代次、偏好和能力核对就绪状态。就绪仍须实际启动才能获得启动证据。Tool 另走审核、授权、发现和逐次确认入口。
- **核心操作通过。** 现有启动反馈、就绪和本机诊断没有形成逐命令的核心操作记录。后续样本须记录操作预期和实际结果，并注明是签名夹具还是安装版，不能把成功打开页面或退出当作操作成功。

| 入口 | 固定清单与依赖 | 现有证据与待办 |
| --- | --- | --- |
| UUID Generator `formatUuid`，no-view | SDK 1.93.2。源码使用偏好、剪贴板、HUD 和 Toast。 [源码](https://github.com/raycast/extensions/blob/886cbd73fe377ad1d8f0c17083e6cd4c96748a33/extensions/uuid-generator/src/formatUuid.ts) | 当前审核表包含命令，既有签名测试已验证复制路径。安装版优先验证实际剪贴板、重新启动及卸载。粘贴分支使用已有接口，但该命令的审核能力未授予粘贴。 |
| CHMOD Lookup `chmod`，view | SDK 1.104.24。源码使用 List、命令参数或回退查询、React 状态及本地权限换算。 [源码与清单](https://github.com/raycast/extensions/tree/d1e3f6e498147698d981c6a1d5be848b80a6c744/extensions/chmod-lookup) | 第 05 批已用临时签名宿主验证视图换算和复制意图。商店尚未审核该修订，且原清单的可选 `input` 被当前视图入口的无参数限制挡住。需要先接通视图参数；原版安装、输入法与复制待验。 |
| Work Time Countdown `index`，menu-bar | SDK 1.43.2、date-fns 2.29.3，清单声明每分钟刷新，源码使用菜单栏、偏好和命令元数据。 [源码与清单](https://github.com/raycast/extensions/tree/72ab63313b0e2f0afbeb8eae9a6b48435583037e/extensions/work-time-countdown) | 第 07 批已有签名样板。静态核对未发现阻断主路径的缺失导入；该修订仍待商店审核，以及安装版点击、刷新、睡眠唤醒和空闲开销验证。 |
| Duck Facts `generate-fact`，tool | SDK 1.104.25。清单声明 Tool，入口在 `src/tools/generate-fact.ts`，执行时等待 `AI.ask` 后返回对象。 [源码与清单](https://github.com/raycast/extensions/tree/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/duck-facts) | 当前生产 Tool 审核表为空。目前审核入口要求 `src/<name>.ts` 或 `.js`，且 AI 请求仅接到视图。两个都是实现缺口，不能归为待实测；同扩展的 `index` 视图另行验收。 |

优先顺序为 UUID 的复制流程、Work Time Countdown 的审核与菜单栏验收、CHMOD 的视图参数接入。Duck Facts Tool 等入口路径及 Tool 内 AI 权限收口后再进入运行验收。本轮仅做固定源码和宿主路径静态比对，兼容计数和商店准入保持原值。

### 第 12 批续作：Work Time Countdown 准入预审

2026-12-04 · EXT-01-a · 草稿 #261 · 静态基线 `64dcc5ba`。

- 固定 `72ab63313b0e2f0afbeb8eae9a6b48435583037e` 的 `index` 是每分钟刷新的单一菜单栏命令。生产依赖锁定 Raycast SDK 1.43.2 与 date-fns 2.29.3。清单提供两个下拉时间和一个周末开关。源码读取普通偏好、生成菜单快照、写命令副标题及打开本命令设置，未发现它需要文件、网络、剪贴板权限或外部命令执行。 [固定清单与源码](https://github.com/raycast/extensions/tree/72ab63313b0e2f0afbeb8eae9a6b48435583037e/extensions/work-time-countdown)
- **先修商店启动路径。** 搜索入口注册了原生菜单栏会话，商店详情的「运行」按钮目前只将 `view` 交给该命令的 Launcher 注册入口，`menu-bar` 会直接调用后端。后端要求非无界面命令持有界面会话，因此该按钮即使显示就绪，也无法激活原生菜单。应让商店的视图和菜单栏命令共用 Launcher 入口。
- **再评估固定版本准入。** 延续已有签名夹具的最小能力 `view.render`、`preferences.read`、`preferences.open` 和 `command.metadata`。现有审核表尚未包含此修订或 SDK 1.43.2。SDK 审核集合参与签名收据的保护绑定，修改前须单独核对既有安装记录的打开和读取，避免新资格影响旧收据。
- **验收原清单。** 旧签名夹具用宽时间段和合成文本偏好证明菜单内容与「Configure Command」回调，它未进入商店按钮。公开样本需按原下拉选项和默认值验证商店首次激活、工作时间内显示、非工作时间和周末隐藏、设置跳转、定时刷新、睡眠唤醒及卸载。图标的分档颜色是已知差异，当前菜单投影仅传图标来源，不传 `tintColor`。

### 第 12 批续作：商店菜单栏入口与 SDK 绑定核对

2026-12-05 · EXT-01-a · 草稿 #261 · 前序 `ea48e255`。

- 商店「运行」将菜单栏和视图命令交给现有 Launcher 命令注册表。提交前核对命令所属安装 ID 和代次。菜单栏继续由既有模块负责激活和刷新，无界面命令仍沿用原来的参数及后端路径。
- 已确认仅增加 SDK `1.43.2` 就会影响旧配置。签名制品的版本校验可以接受扩大的集合内的旧版本，但受保护注册表把排序后的完整版本集合纳入绑定摘要。以同一注册表、签名公钥、运行器和原磁盘内容打开扩大的集合时，旧注册表返回 `migrationRequired`。定向回归验证拒绝后原权威记录和磁盘均保持原值，原集合仍可读。
- 这轮不加入新版本或公开样本。后续授权变更须核对旧绑定和原校验头并保留回滚防护，再验收旧安装继续可读、新版本可安装及中断恢复。应用构建和 12 项定向测试通过，实机验收暂缓。

### 第 12 批续作：旧收据迁移与 SDK 1.43.2

2026-12-05 · EXT-01-a · 草稿 #261 · 前序 `1d452f72`。

- 先接通 SDK 集合增量迁移，再将 1.43.2 加入版本资格集合。迁移只接受指定的旧集合 `1.85.2 / 1.93.2 / 2.12.1`，同一注册表、签名公钥、构建配方、运行器摘要和目录所有权必须匹配。旧包来源和逐命令审核仍独立于 SDK 资格。
- 打开旧配置时，在现有注册表锁内先按旧绑定核对磁盘摘要和签名收据。如存在已提交但未发布的文件，沿用原恢复流程。随后原子更新绑定，保留保护头、序号和回滚历史。正常迁移不改写已安装收据、偏好、权限或制品，也不重新安装扩展。
- 48 项定向测试通过。离线样板验证旧签名命令保留原安装 ID 和启用代次并仍可调度，旧磁盘快照被拒绝，写入冲突可重试，改变运行器摘要不能借此迁移。构建助手、运行器或签名身份变化属于不同的升级路径，现有拒绝保护保持生效。本轮未验收安装版，也未将 Work Time Countdown 加入逐命令审核表。

### 第 12 批续作：Work Time Countdown 逐命令准入

- 草稿 #261 只接入 [固定修订](https://github.com/raycast/extensions/tree/72ab63313b0e2f0afbeb8eae9a6b48435583037e/extensions/work-time-countdown) 的 `index` 菜单栏命令，保留每分钟刷新及命令级偏好。只授予 `view.render`、`preferences.read`、`preferences.open` 和 `command.metadata`，未增加网络、文件、剪贴板或脚本权限。
- 原始 npm v2 锁仅在 macOS 下对该固定源码及匹配的 Git blob 使用其 `packages` 图。date-fns 2.29.3 经 SHA-512 锁定，验证完整归档后只暂存 ESM 构建输入和许可证。普通包的 4,096 条归档上限、最终构建的 4,096 文件上限与原签名收据绑定均未改变。
- 47 项定向 Swift 测试通过。用原始清单、源码和固定归档走商店构建计划，以锁定编译器和生产参数离线生成 JS，再用临时测试密钥签收据、重新读取并核对命令是否可调度。不同修订、SDK、作者或模式不能获取新资格，篡改归档拒绝。既有 10 条命令的审核队列、旧收据升级与调度、回滚拒绝和冲突恢复继续通过。
- 本轮未替换 Mac 安装版，也未验证商店里的实际点击、菜单开关、自动刷新、睡眠唤醒或空闲开销。

### 第 12 批续作：CHMOD Lookup 视图参数

- 仅审核固定修订 `d1e3f6e498147698d981c6a1d5be848b80a6c744` 的 `chmod` 视图。搜索、商店运行和已确认链接均经原命令路径传入可选文本 `input`；不填仍可打开，fallback 保留，未审核视图和菜单栏不获得参数资格。仅授予视图与文本复制能力。
- SDK 1.104.24 迁移仅识别两套已发布到开发分支审核流程的固定旧集合。签名、公钥、构建配方、运行器和目录绑定仍必须匹配。
- 32 项 Swift 定向检查通过。用原始源码、锁文件和固定编译器按商店构建计划离线打包，JSC 运行助手验证显式 755 优先于 fallback、仅 fallback 时正确选择，以及无参数时显示 8 个示例。未安装或操作前台。

### 第 12 批续作：Duck Facts Tool 与商店兼容收口

- 审核 [Duck Facts 固定修订](https://github.com/raycast/extensions/tree/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/duck-facts) 的 `src/tools/generate-fact.ts` 和 SDK 1.104.25。签名安装只包含这个 Tool，同包视图保留可浏览但不注册，既有无 AI Tool 沿用旧协议。旧收据迁移只识别三个历史 SDK 集合，运行助手、签名、构建配方和目录绑定不放宽。
- Tool 默认不授权。运行先在隔离助手中预读唯一的 `AI.ask` 请求，再让用户确认该文本与当前会话的 HTTPS 模型地址。拒绝不发送；模型变更、撤权、卸载或取消使请求失效。助手不接触模型凭据或网络，只接收宿主的单次回复，且执行阶段必须重现同一提示词，结果仅允许返回对应的 `fact` 字段。
- 商店安装入口使用固定版本的命令／工具审核和当前能力支持判定，未审核的项目继续浏览。已安装入口仍由签名收据和各命令就绪状态决定，不把审核通过写成已安装或已实测。发行路径核对无 VM fallback，保留不进入打包、CI 或产品目标的历史 Linux 夹具。安装包精确签名和实机验收不计入本轮。
- 离线用原始源码和固定编译器生成 Tool 制品，验证默认不授权、授权后只开放 Tool、旧令牌撤销及只读回签名制品。JSC 助手以固定合成模型回复验证正常执行，并拒绝提示词变更、参数变更和无批准数据的调用。未连接真实模型或使用真实凭据。

#### 第 12 批复审：HTTP 后续回复与撤权

标准 HTTP 的完整响应、SSE 思考、正文及尾部缓冲区均在发布前复核当前工具授权。应用在主线程实际交付文本、进度和成功完成前再核对同一会话。使用工具的标准 HTTP 回合在最终校验前，只持久化问题及附件，不保存临时正文或进度；撤权后移除本轮临时输出，不写完成标志。回复完成后不追溯清除此前已获授权的历史。订阅传输、模型选择和 Tool 准入范围不变。

离线回归使用内存 HTTP 双格式响应和临时 SQLite，覆盖完全撤权、卸载、更新或重新授权导致旧代次失效、思考与正文发布之间撤权、最终完成前撤权，以及已显示临时片段不会被中途存档。未调用真实模型或安装应用。

## 第 13 批首段：UUID 生成基础

- 统一审核命令的顺序参数检查，支持必填首项加可选末项，保持现有 UUID 转换、CHMOD 及 Lorem Ipsum 参数行为。五个生成入口的参数合同已冻结，但未加入商店审核表。
- 首段对生成数量采用严格十进制，默认 1，候选单次上限 50，并按实际输出与 4 KiB 剪贴板限额进一步收紧。历史容量核对完整安装存储快照的 UTF-16 十六进制编码，保留 32 KiB 全局限额，不在此阶段写入或清理历史。
- 对照固定依赖归档的锁文件摘要，在临时 JSC 夹具验证 UUID v4/v5/v7、ULID 和 TypeID。ULID 需要显式传入受限随机源，不能依赖全局查找。随机桥仅准备在逐命令审核的构建包装层使用，未开放全局 Crypto 或 Node 接口。
- 下一段接入原版命令及历史写入的失败处理，再做同一修订显式更新和旧收据回归。本段未扩大准入、未替换安装版。

### 第 13 批续段：UUID 生成与同修订更新

- 固定 UUID Generator 修订新增 v4、v5、v7、ULID 和 TypeID 五条审核命令。Keylane 的构建入口使用该修订所锁定的依赖执行生成，保留数量、大小写、v5 命名空间和 v7 Base32 偏好。来宾侧只提供构建内的有限随机字节适配，不提供 Node 或全局 Crypto。历史仍用原 `uuidHistory` 键，每次只更新一次。
- 首版只复制文字，单次至多 50 项，并检查实际输出和历史容量。存储或复制未获准时，运行助手不会返回部分成功。宿主在派发已缓冲的复制前持久化历史，不提高全局限额，不开放粘贴、历史页面或删除。
- 旧收据可在商店点「更新此版本的命令」并确认。以原安装 ID 替换签名制品，保留原有设置，且旧命令的授权必须相同。原有 1 条／3 条命令的签名收据都在离线样本升级到 8 条，重开后读取相同 ID，拒绝旧代次及未增加命令的候选。验证范围是同签名身份和构建／运行配置。
- 真实固定源码与锁定归档经过离线构建，用临时运行助手逐项对比复制意图与历史记录，并测满额、未授权复制、非法 v5 命名空间和 Base32。未写真实剪贴板、未替换安装版。

## 第 14 批：UUID 历史页

- 同一固定修订和 SDK 1.93.2 新增 `viewHistory` 逐命令审核，复用原生列表、动作菜单、确认框和复制回执。页面只访问当前安装的 `uuidHistory`。最新记录在前，可复制单条或在既有 4 KiB 限额内复制全部。未开放读取剪贴板、粘贴、网络或偏好访问。
- 单条删除按列表项身份处理，重复的 v5 值也只删除选中的一条。确认清空移除历史键，取消和读取失败不写入，其他存储键保留。生成命令和页面走同一个带租约的安装存储和单命令执行槽。
- 离线用固定依赖构建视图，运行 JavaScriptCore 夹具验证生成与视图共享历史、复制和拒绝、重复项删除、取消和确认清空，以及新进程从同一磁盘快照读回。签名收据测试覆盖 1／3／8 条命令的旧安装更新到 9 条，保留安装 ID 和设置，并验证 8 条版本写入的历史在新代次仍可读取。未启动或替换安装版，未触及真实剪贴板。

## 第 15 批：扩大商店样本

- 审核 [Unix Timestamp 固定源码](https://github.com/raycast/extensions/tree/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/unix-timestamp) 的三条入口。锁定 SDK 1.104.25 已在此前批次启用，此批不改变 SDK 集合或旧收据。当前时间戳无界面命令只用普通偏好、剪贴板写入和 HUD。时间戳转日期仅用表单与两个普通偏好；日期转时间戳额外授予文本复制。三个入口不读取剪贴板或所选文本，不授予粘贴。
- 复用原生表单提交和受控复制回执，SDK 暴露范围不变。固定构建投影让两条复制路径等待操作返回，失败不报成功。当前时间戳无界面命令限定为前台用户触发并走双向复制，不回退到旧式异步派发；其他既有复制命令不变。离线实际构建三个入口，以临时 P-256 钥匙核对签名收据与逐命令授权，再通过 JavaScriptCore 助手和合成回执验证秒／毫秒、UTC／本地、无效输入和复制拒绝。保留上游时间戳输入的位数判定与日期解析行为。没有安装版或真实剪贴板验收。

### 其他候选逐命令预审

预审读取同一固定修订的清单、锁文件与入口源码。以下候选不加入准入名单，不把已有接口名称等同于通过运行验证。

| 候选 | 逐命令结论 |
| --- | --- |
| [Base64](https://github.com/raycast/extensions/tree/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/base64) | 锁定 SDK 1.104.25、utils 2.2.2 与 js-base64 3.7.8。优先复验 `encode`／`decode`，两者主动读剪贴板并覆盖写回，需测只读文本、受控覆盖、空值、错误和撤权。视图 `index` 在打开时自动读取，不符合当前视图只在有效交互事件内访问桌面的约定；`usePromise`、粘贴和浏览器动作另审。未核准该包 Tool。 |
| [JSON Format](https://github.com/raycast/extensions/tree/e38232e713cc42a58cac81b8d3af9261fd1624e5/extensions/json-format) | 锁定 SDK 1.81.2、utils 1.19.1 与 js-beautify 1.15.4。优先核对 `formatToJsonValue`（本地存储 hook 与复制）及 `index`／`formatJsonLines`（表单、详情、复制与可选粘贴）。`formatClipboard` 读剪贴板，`formatSelection`／`formatSelectionAndShow` 读所选文本，后者还在视图启动时读取。需分别核对权限与回执，并审查旧 SDK、锁定的 React 18 与渲染器 React 19 的差异，以及 js-beautify 的依赖图。 |

## 第 16 批首段：Safari 单标签与扩展 AI 模型授权

- **Safari 优先。** 新增 Safari Web Extension 样板和宿主连接适配。只在扩展弹出界面点击批准后处理当前 HTTPS 标签页，不授予全站、后台自动读取或网页发消息权限。授权最多 60 秒，正文最多 3 KiB，来源只保留 origin。切换、导航、撤销、超时、连接失效、错误的文档或过期回执都不交付正文。宿主一次消费一个授权，重放不能开启新会话。
- **未接日用浏览器。** 样板的握手和受限读取以离线替身验证，Keylane 安装包仍未嵌入原生 Safari 扩展处理器，生产会话仍不接真实标签。下一步将 Apple 的原生消息与独立 Safari 配置文件身份绑定，完成正式签名、应用内启动连接和撤权生命周期，再复验实际浏览器。不使用普通网页请求代替，也不把网页内容写入共享文件或剪贴板。 [Apple 原生消息文档](https://developer.apple.com/documentation/safariservices/messaging-between-the-app-and-javascript-in-a-safari-web-extension)
- **扩展 AI 独立交付。** 仅能给签名收据已审核的命令配置。旧授权保持「只允许不指定模型」；用户也可显式将一个 SDK 模型符号绑定到所选连接。选择显式符号后，省略模型、传其他符号或由来宾指定提供方 ID 都不会回退。每次发送仍须确认具体正文、地址和模型。改符号、改连接、撤权及重新授权使旧修订失效，普通命令和已审核 Tool 的独立路径不受影响。没有新增批准的公开 AI 视图、访问真实凭据或连接真实模型。
- 34 项定向 Swift 测试与 3 项浏览器替身测试通过。Apple 打包器生成了独立 Safari 验证工程，修齐验证工程的主程序与嵌入扩展标识后，未签名构建通过。该结果仅验证样板资源可以打包，不验证 Safari 原生消息运行或生产签名。
- 虚拟桌面枚举、任意脚本和 OAuth 保持独立未支持范围；未验收安装版。

### 第 16 批续作：Safari 原生消息与按配置文件隔离

- Safari 样板改用 Apple 的单次原生消息，由真正的 `NSExtensionRequestHandling` 入口读取 Safari 注入的配置文件 UUID，不信任网页消息里的身份。浏览器只在有效授权内拉取工作；轮询等待逐步退避，失效后停止。
- 宿主内存中转只接收已启动的访问。一次批准绑定一个 Safari 配置文件、一个页面访问和一个文档；一次只处理一条读请求，匹配序号才交付。撤销、超时、取消、错误配置文件和陈旧回复不交付正文。XPC 两端要求精确的 Apple 签名团队与应用标识；不以同一操作系统用户身份替代签名核验，也不经磁盘传正文。 [Apple 原生消息](https://developer.apple.com/documentation/safariservices/messaging-between-the-app-and-javascript-in-a-safari-web-extension) · [XPC 签名要求](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:))
- 未改变生产安装包、应用签名配置、扩展准入或 AI 功能。剩余环节是以实际签名配置注册 App Group 与 Mach 服务，接入启动器的受审核命令访问，并用真实 Safari 验收配置文件隔离。未注册服务、未启动 Safari 或读取真实浏览器数据。
- 22 项 Swift 定向测试和 3 项浏览器替身测试通过。包含此次原生处理器的独立 Safari `.appex` 验证包完成未签名构建；签名要求字符串已通过系统解析，未把它当作实际 XPC 对端签名验证。

### 第 16 批续作：签名 Safari 预览包与启动器入口

- 使用显式开启的开发预览打包 Safari `.appex` 和按需 LaunchAgent。主应用、Safari 组件与中转进程共享同一 macOS 团队前缀 App Group；浏览器与主应用分别走不同 Mach 服务和签名要求。默认包与发行包不启用。 [Apple 团队前缀 App Group](https://developer.apple.com/documentation/xcode/accessing-app-group-containers) · [Apple 服务注册](https://developer.apple.com/documentation/servicemanagement/smappservice)
- 启动器只接受固定修订、固定命令 ID、已审核视图的明确浏览器授权。用户点击后先在 Keylane 确认，再在 Safari 扩展批准。随后由实际调用的签名运行票据和同一启动器访问共同限制读取和结果交付。切页、取消、撤销或回执失败时清理该次访问。没有新增公开扩展的 Safari 准入。
- 离线验收校验临时 Apple Development 签名预览包的文件、架构、签名和 App Group，并用合成浏览器与内存中转验证启动器申请、撤销和迟到回执。没有调用真实服务注册，没有打开 Safari、读取标签页或替换安装。系统批准窗口、已签名进程间的实际握手与已审核公开样本的安装版验收留到后续。
- 25 项定向 Swift、3 项浏览器替身、84 项发布脚本测试通过。Apple Development 签名的 ARM64 临时 DMG 已只读挂载校验并卸载。

### 第 16 批续作：首方 Safari 预览命令

- 仅在签名身份和团队 App Group 均有效的开发预览包，注册启动器命令「预览 Safari 当前标签页」。打开页面不读 Safari。用户主动请求后复用逐命令连接的原生确认和浏览器批准；通过后只读一次并立即撤销读取租约。
- 结果走启动器现有阅读详情样式，将页面正文按纯文本处理，不解释 Markdown、HTML 或链接，不复制、不落盘、不进入 AI 输入。离开页面清除已显示正文，取消或切页不交付旧结果。未扩大商店扩展的命令授权。
- 26 项 Swift 定向测试和 3 项浏览器替身测试通过。合成浏览器验证一次读取、并发二次请求拒绝、原样返回纯文本以及读取后撤销。相同二进制的 Apple Development 签名开发预览包与默认包都完成只读 DMG 校验；默认包未嵌入 Safari 扩展或服务。未安装或开启实际 Safari。

### 续验：列表、表单、复制和菜单栏的安装生命周期

2026-12-06 · EXT-01-a／EXT-03 · 草稿 #261 本地集成验证 · 基于草稿头 `3ef0970a` 和 `dev 4eb2b9f`。

- 复用第 05–07 批实际签名助手和临时注册表。现有用例已验收据登记、激活和核心动作，本次补齐同一用例结束后的停用、重启用和卸载。旧入口在停用和重启用后都不得发布页面，新版本入口在卸载后也必须拒绝。运行脚本最后核对没有遗留助手。
- 列表和复制以固定 CHMOD Lookup 的列表、权限转换和复制回执验收。原生表单使用首方 Grid／Form 回归覆盖提交及停用，固定 Unix Timestamp 另外验证三条入口、秒／毫秒、UTC／本地时间、无效输入和复制成功／拒绝，不将两项测试拼成该公开扩展的安装版端到端验收。
- 菜单栏使用首方菜单和固定 Work Time Countdown 的菜单快照及设置动作，再验证注册表撤销。UUID 历史另外验证生成共享、复制、删除、取消／确认清空及本机临时数据重开。复制只回放合成回执，不读写系统剪贴板。
- 应用构建通过，60 项 Apple Development 签名夹具通过，45 项定向 Swift 通过，独立 Duck Facts 夹具未纳入。目录复验可继续浏览未审阅条目，准入名单无改动。待实际验收项仅记录原生列表和表单的键鼠、真实文本复制、菜单展开及休眠唤醒；未安装日用版，未连接 Safari、AI 或 MCP。
- [签名运行报告](evidence/macos-runtime-m2/batch-16-followup-launcher-lifecycle-signed.json)

### 续验：退出后的扩展菜单与表单恢复

2026-12-06 · EXT-01-a／EXT-03 · 草稿 #261 · 续接 `fd912692` 和 `dev 4eb2b9f`。

- 新增专用 `--launcher-restart`，不重跑之前 60 项。第一支签名宿主初始化临时收据注册表和独立偏好域，提交表单后退出。第二支宿主用同一公钥重新打开生产格式注册表和表单缓存，并按启动器共用的菜单激活判定恢复。测试锚为临时文件，不等同实际钥匙串配置恢复。
- 仅启用未激活时，后台验证入口可调度，但恢复清单为空。已激活且启用时，恢复清单仅一项，当前入口通过签名助手运行。测试先停用再启用以产生旧代次，旧入口重启后仍被拒；正常退出不会人为改变收据代次。已激活但停用的样本仍记得曾激活，然而没有菜单登记候选，也不能启动。
- 首方表单仅保存允许记忆的普通字段。重启后，同一个安装读取上次成功提交的值，失败提交未覆盖，另一个安装仍读初值。敏感字段和文件仍不恢复。
- 只验证离屏的收据、恢复判定、表单缓存和运行助手。未启动 Keylane 前台、创建 macOS 状态栏项目、模拟睡眠或访问真实用户资料。正式安装版复验仍须确认「真正退出 → 再打开」时的实际菜单栏显示和键鼠入口。 [跨进程签名报告](evidence/macos-runtime-m2/batch-16-launcher-process-restart-signed.json)

离线复跑使用同一套已锁定的编译器及 React 归档：

```sh
python3 scripts/verify-macos-run-m2.py --products "$PRODUCTS" \
  --batch-03 "$ESBUILD_ARCHIVE" --batch-03-react-archives "$REACT_ARCHIVES" \
  --launcher-restart --report "$NEW_REPORT"
```

### 续验：与书签搜索集成

2026-12-07 · LINK-02／EXT-01-a · 草稿 #261 · 合并 `dev f1f4fa37`（#284）。

- 源码核对两个命令及页面 ID 各声明一次，组合点各注册一次。书签命令走 `BrowserBookmarks` 页面，仅按需读取本地书签；Safari 预览仍由签名预览条件守卫，跳转到独立详情页，进入页面不读取当前标签。两者不共用数据读取、权限或可用性状态。
- 合成书签回归验证同名不同 URL 不合并，重排后选中及陈旧菜单 ID 都不会转到另一 URL，重开后稳定 ID 可重新选回正确目标。临时 Safari 文件实际撤掉读取权限后，Chrome 仍可读；修正 Foundation 包装的底层权限错误分类，不增加任何访问权限。
- 集成源码编译、38 项定向 Swift（书签、Safari 中转、扩展安装与目录）及 3 项 Safari 模拟测试通过。扩展生命周期另独立验证，不宣称已把真实书签、扩展与 Safari 放在同一个前台会话里验收。上轮跨进程签名测试不重复计数，本机原编译器归档已不存在，未在此提交重新执行该签名套件。未启动或替换安装版。

## 第 17 批：候选诊断和准入整理

基线为 #261 合入后的 dev。#296 合入前序分支晚于 #261，将其两个提交独立转入，保留商店分类、动作和错误重试。

- 以已审核的 Swift 命令声明为唯一运行来源，集中按扩展、固定修订和命令 ID 查询。商店仍检查受支持的能力，构建仍核对锁定 SDK。未调整组内顺序、签名收据、源码摘要、权限或可安装目录。
- 使用离线脚本读取本地固定版本的 manifest、npm 锁和各命令可静态解析的源码入口。发现项按扩展和命令输出，包括 SDK 差异、根锁声明不匹配、依赖归档元数据、未解析入口或本地导入及宿主能力线索。
- 用法为 `python3 scripts/audit-raycast-candidates.py --revision <固定提交> --qualified-sdk <版本> <本地扩展目录> ...`。重复提供目标 Keylane 审核过的 SDK 版本。修订由调用方记录，脚本不证明源码来源。脚本只读，不运行 JS、安装依赖或申请权限。
- 导入和能力识别采用静态文本规则。别名、动态导入、间接依赖和行为都需后续审核，报告为空也不表示兼容。归档字段存在不表示摘要已校验，SDK 匹配不表示通过安装。正式接入仍由签名构建与逐命令测试决定。
- 优先验证 Dice and Coin 的两条基础命令及受控异步反馈，然后复用现有详情组件验证 Random Date Generator。自定义骰子还要核对偏好、元数据更新和 Toast 动作。剪贴板读写迁移从 Base64、Slugify 起步，Change Case 的 21 条无界面入口共用一条读写路径。JSON Format 另需 SDK 1.81.2 的资格和旧收据回归。

离线报告以 Raycast 官方提交 a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6 为输入，覆盖 Base64、Slugify、Dice and Coin、Random Date Generator、Change Case 和 JSON Format 的 37 条命令。该记录仅描述静态分析，没有构建或执行第三方命令。

## 第 18 批首段：无界面命令的短计时器

- 在现有受监督的 JavaScriptCore 助手内加入单次计时器队列。只在宿主为前台调用显式授予 runtime.short-timers 时注入 setTimeout 与 clearTimeout。每次调用最多登记 32 个计时器，单个最多 2 秒，总窗口 2.5 秒。队列在命令完成、失败或助手终止时一起结束。
- 保持无界面结果的现有提交规则。结果仍需经过宿主当前代次和授权检查，计时器不新增桌面操作接口。验证使用首方合成硬币流程和已编译的实际助手，覆盖延迟顺序、清除、完成后不回调、缺少授权、超限与丢失进程所有权后的静默退出。
- 生产审核清单未授予该权限。无界面 Toast 目前仍在命令成功后合并为最终提示。实时 Toast、Dice and Coin 真实源码构建与准入，以及 Random Date Generator 的原生详情操作仍待后续。普通旧命令不会得到计时器。尚未做签名安装版或旧运行助手收据升级验收。

### 第 18 批续作：无界面 Toast 即时回执

- 为前台且授予 feedback.toast 与 feedback.toast.live 的调用增加专用回执通道。最多八条事件，保留宿主执行超时和签名验证。该通道不暴露桌面桥，旧调用继续在成功完成时提交缓冲提示。
- 宿主按顺序验证显示、更新、隐藏事件。在主线程拿到当前运行授权后才发布。启动器使用运行 ID 限定提示归属，失败、取消、撤销时清除该运行的提示。成功时仅让最终成功或失败状态自然消失，仍处于进行中的提示随调用关闭。
- 首方助手离线验证先显示后更新、拒绝回执、无授权、运行进程失去所有权和最终结果不重复发布。签名宿主夹具增加成功、失败和撤销三条测试入口，另行运行。现有进行中状态沿用 Keylane 原有中性提示样式。
- 本轮没有增加商店准入。Dice and Coin 的固定源码收据、旧版本运行配置复验和 Random Date Generator 视图接入仍待验证。

### 第 18 批收尾：两个固定版本进入商店

- 固定 Raycast 官方修订 a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6，校验两棵 Git 子树与 27 个文件摘要。两个锁文件都选用现有 SDK 1.104.25，不改变已合格的 SDK 集合。
- Dice and Coin 审核抛硬币和六面骰两条无界面命令，授予短计时器及实时提示。上游默认关闭的自定义骰子仍未进入审核名单。
- Random Date Generator 审核一条视图命令，接通刷新、复制当前日期与扩展偏好。偏好限制为起止日期和日期格式。
- 用真实固定源码及生产构建助手生成三份命令产物，以临时 P-256 钥匙走同一收据验证和登记路径。逐项核对准入、拒绝非固定修订、损坏收据和停用后的旧代次。实际 JSC 助手验证 Toast 先显示后更新、拒绝时停止、日期刷新、复制模拟回执、偏好动作及无效日期。
- 可用范围变为 8 个普通扩展、24 条命令，加上原有 Duck Facts 的一个 AI 工具。未替换安装，未运行正式签名套件，实机验收按要求跳过。

## 第 19 批首段：前台剪贴板文本转换

- 前台无界面命令可单独获授 clipboard.text.read，仅取一次当前、非私密的文本快照。保留原有剪贴板查询的语义。新权限不含 HTML、文件引用、历史和选中文本。
- 受控复制仅接受同一运行中的单次纯文本写回，写入前复核剪贴板 changeCount，并禁用缓冲复制旁路。外部进程改变剪贴板时拒绝写回。macOS 粘贴板没有事务式比较并交换，仍不能消除其他进程在最后一次检查和写入之间的极短竞态。
- 3 项 Core 单测及真实 JavaScriptCore 助手的 5 个合成场景通过，包括文本、写入拒绝、空值、私密来源和未授权。ARM64 Release 构建通过。未访问真实剪贴板或更换安装。
- 复核 Base64 固定修订 a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6。编码和解码不导入工具库，视图使用 @raycast/utils 2.2.2。现有构建会同时暂存该包与内置适配器，路径冲突。后续先验证固定无界面入口的依赖裁剪、源码和收据。Slugify 的可选严格模式仍需保留 0／1 参数语义和验证。未增加准入名单。

### 第 19 批续作：Base64 和 Slugify 无界面命令

- Base64 固定到 a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6。只有完整源码快照逐文件匹配时，才在核对原清单和锁图后移除仅供视图使用的 @raycast/utils 2.2.2 根依赖。编码、解码仍用受校验的 js-base64 3.7.8。两条入口的固定源码投影在转换前检查空文本，空值不会写回。
- Slugify 在同一官方修订上只审核 Slugify Clipboard。启动器和商店复用下拉组件，默认严格。运行入口接受省略、1（严格）或 0（非严格），拒绝其他值。通用搜索查询不作为严格模式值。
- 真实构建助手、临时 P-256 收据及生产注册表通过固定版本、逐命令授权、损坏拒绝和停用失效验证。实际 JSC 助手配合模拟剪贴板验证 Base64 中文往返、非法与空输入、拒绝写回，以及 Slugify 两种模式与省略参数。严格模式值 2 在提交给助手前被拒绝。
- 准入为 10 个普通扩展、27 条普通命令及 1 个既有 AI 工具。两个扩展的视图和 Base64 工具声明未放行。未做安装版签名、真实剪贴板和键鼠验收。

## 第 20 批首段：选区与粘贴回执

- 增加只供前台无界面命令显式授予的 desktop.selection.transform。只返回有界选区文本，绑定读取时的上一个应用、无障碍控件、完整文本和 UTF-16 范围。不能读取安全输入框、无权限应用、无可验证范围或文件引用。
- 粘贴先确认目标可观察、范围有效且替换能观察到，再写临时粘贴板。触发前重新核对同一控件、文本、选区和既有启动授权。完成只以观测到预期 UTF-16 文本与光标为准。已派发的系统粘贴动作不能撤回，无法验证的操作不返回成功。
- 针对 Change Case，下一步把上游并行读取改为按偏好顺序读取，在首个有文本的源停下；需要同时覆盖选区和剪贴板转换、复制及粘贴。Markdown to Plain Text 另需校验 Markdown 依赖和纯文本粘贴语义。首段不新增任何命令准入。

### 第 20 批第二段：单来源读写与 Change Case 离线样板

- 宿主只接受一份有界文本快照。如果优先来源未返回文本，另一来源可以读取一次。成功后不再读取，也不允许用空快照或无快照写回。复制与粘贴共用单次写入约束，写入前复核剪贴板代次；使用选区时还复核应用、控件、文本及范围。禁止把这个能力当成普通复制、富文本或文件引用通道。
- 用固定 Raycast 源码修订 `a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6` 验证 SDK 1.104.25 和三份锁定归档。仅在临时构建投影中把 `src/utils.ts` 改为按偏好顺序读。21 条无界面命令都在隔离运行助手内触发复制，另核对剪贴板优先、双向回退、拒绝写入不报成功和无来源。桌面回复均为合成，无真实读写。
- Swift 测试 851 项（8 项原有可选夹具跳过），以及上批 Base64、Slugify 和选区回执离线回归通过。尚未把 Change Case 的构建投影、精确授权和安装收据接入商店。上游 21 条无界面命令均默认关闭，接入时须使该标记成为启用初值，不能永久禁用或自动开启。视图与 Markdown to Plain Text 不在本段。未进行安装版或实机验收。

### 第 20 批第三段：Change Case 商店安装

- 精确审核 Raycast 官方修订 `a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6`、SDK 1.104.25 的 21 条无界面命令。按源码树、清单和运行时锁图校验，收据继续绑定逐条能力。视图未加入准入。
- 命令均保留默认关闭。用户可在扩展设置逐条启用。收据更新走同一隔离事务，旧启动代次失效。新的启用状态不会开放后台或扩展转发调用。
- Swift 测试 851 项，0 失败，8 项原有可选夹具跳过。真实编译器和临时 P-256 夹具验证安装、逐条启用、重开、关闭、撤销旧入口、卸载；运行助手通过 21 条转换及 5 个读写回执场景，Base64 与 Slugify 重新构建、登记及运行通过。没有测试真实选区、系统剪贴板或安装版，Markdown to Plain Text 单独跟进。

### 第 20 批收尾：Markdown to Plain Text

- 仅审核官方修订 `a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6`、SDK 1.104.25 下的一条无界面命令。校验八份锁定归档，仅对四份匹配来源、修订、路径、版本和摘要的归档去除未使用的通配导出。其他扩展或修订仍拒绝这些通配导出。
- 只读取当前剪贴板文本，粘贴非空转换结果，等待可验证的粘贴回执。错误、空剪贴板或空转换结果不能产生成功回执。
- 最终 Swift 测试 851 项，0 失败，8 项可选夹具跳过。隔离构建、临时收据、登记及停用通过，实际运行助手通过 4 个合成场景。Change Case、Base64 和 Slugify 同批回归通过。商店累计审核 12 个普通扩展的 49 条命令，另有 1 个独立 AI 工具。实机未验收，未更换安装。

## 第 21 批首段：JSON Format 的 JSON 字符串表单

- 只审核官方修订 `e38232e713cc42a58cac81b8d3af9261fd1624e5` 的 `formatToJsonValue`。仅授予视图、本安装的 LocalStorage 与复制权限，不读剪贴板、选区或文件，不允许自动粘贴。其余五条命令仍不安装。
- 原清单与锁图先按完整固定源码核对。只在通过逐文件验证后，由共用视图适配器接管 `@raycast/utils@1.19.1` 的 `useLocalStorage`，并跳过该入口未使用的 `js-beautify@1.15.4`。其他修订不做这两项投影，不引入 React 18，继续使用现有宿主渲染器。
- 把第 20 批的完整 SDK 集合作为明确的收据前序，加入 SDK 1.81.2 不更换签名、公钥、运行工具或原安装。用真实构建助手签发上一批的 Base64 SDK 1.104.25 临时收据，再升级、重开并运行，磁盘注册表字节、安装 ID 与运行代次不变。
- 固定 JSON 表单通过实际助手的 Unicode、换行和引号转义，存储快照重开，复制拒绝后可重试。共用复制动作只在收到成功回执后调用成功回调。Swift 853 项测试，0 失败，8 项可选夹具跳过。未启动或安装实际应用，未使用系统剪贴板。

### 第 21 批次段：JSON Format 剪贴板格式化

- 同一固定修订新增 `formatClipboard`。验证完整清单、锁图与 js-beautify 1.15.4 归档后，只暂存浏览器格式化模块和许可证。不安装该包的 Node CLI 及其依赖，其他修订不使用此投影。格式化入口使用 JSON.parse 检查输入，不执行剪贴板中的 JavaScript；只支持合法 JSON 及包在字符串中的 JSON 对象或数组。
- 缩进和自动粘贴只登记给剪贴板命令，默认复制。原字符串表单的设置与权限不变。复制和粘贴都等系统回执，拒绝时显示失败且不关闭启动器。
- 已装表单的用户可在商店选择更新此版本的命令。临时签名收据验证同一安装 ID、表单存储保留、旧代次失效，两条命令均可打开。隔离助手通过制表符与 2/4/8 空格、Unicode、大整数、复制和粘贴的拒绝、非法或空文本用例。853 项 Swift 测试无失败，8 项可选夹具跳过，旧 Base64 收据迁移与命令回归通过。
- 本批暂未开放其余四条命令，未操作系统剪贴板、真实目标应用或日用安装。

### 第 21 批第三段：JSON Format 选区格式化

- 同一固定修订增加 `formatSelection`。两条无界面命令共享严格 JSON 转换，但选区命令仅获有界前台选区快照，未授予剪贴板读取，也不回退读取剪贴板。默认复制，独立选项可开启粘贴。旧目标或剪贴板变更会使写回失败，不关闭启动器或报成功。
- 同版更新覆盖从一条或两条命令升级。确认后保留安装 ID、表单存储、剪贴板命令的缩进与粘贴设置，旧执行代次失效，选区命令的自动粘贴默认关闭。
- 隔离构建和临时签名收据通过。实际助手验证选区复制和粘贴、模拟拒绝、未授权、无选区和非法输入，剪贴板、JSON 表单及 Base64 回归通过。Swift 853 项无失败，8 项可选夹具跳过。未接真实选区、剪贴板或安装版。其余三条视图命令未准入。

### 第 21 批第四段：JSON Lines 表单

- 固定修订仅新增 `formatJsonLines`，复用原生表单、详情、动作与写回回执。输入必须是非空合法 JSON 数组，先校验全量再输出，任一成员无效不生成部分结果。不把逐行粘贴的 JSONL 当成数组输入。按元素紧凑输出，保留大整数、转义和字符串内的空白，不执行文本。
- 只授予视图、普通偏好及复制/粘贴。预览不写回，默认复制，独立设置可开启粘贴；不读取系统剪贴板、选区或文件，不关闭启动器。拒绝回执或缺少权限时显示失败，保留输入和预览。
- 真实隔离构建助手与临时签名收据验证从一、二、三条既有命令原地升级到四条。保留安装 ID、表单存储和原有两条命令的独立缩进、粘贴偏好，旧代次失效，JSON Lines 新偏好不继承旧命令。
- Swift 853 项无失败，8 项可选夹具跳过。实际运行助手通过整数组拒绝、格式保真、预览返回、默认复制、可选粘贴、禁止写回和原有 JSON 命令回归。累计 53 条普通命令与 1 个独立 AI 工具。其余两条 JSON Format 视图未开放，未替换安装或实机验收。

### 第 21 批收尾：JSON 表单与选区预览

- 固定修订新增普通 JSON 表单 `index`：复用已有严格格式化、表单及预览、写回回执。保留缩进选择，默认复制，可单独启用粘贴，结果过大时不写回。拒绝时停在当前页，返回表单保留输入。
- `formatSelectionAndShow` 必须由用户点击「读取选区」，不在打开时自动读取。沿用现有宿主手势、当前页面和权限检查，只有选区读取、格式化与复制，不读取剪贴板、不授予粘贴。结果使用宿主文本预览，不复刻上游树状交互。
- 六条命令都经过真实隔离构建与临时签名收据核对。旧安装从 1–5 条原地更新到 6 条，保留安装 ID、表单存储及已有命令偏好，旧代次失效。模拟桌面中，预览不触发写回，复制和粘贴只有成功回执才提示成功，失败可重试；Base64 旧 SDK 收据与运行回归通过。
- Swift 853 项无失败，8 项可选夹具跳过。商店累计 55 条普通命令与 1 个独立 AI 工具。第 21 批只完成上述兼容范围与离线验收，未替换安装、未操作真实选区或剪贴板。

### 第 22 批首段：Dice & Coin 自定义骰子

- 固定已审核修订新增 `throw-custom-dice`，沿用原生扩展设置中的命令开关，默认关闭。开启后支持设置整数上下限、实时反馈和命令副标题。无效范围会提示修正设置，不自动打开页面，不接入上游的 Toast 按钮回调。
- 真实隔离构建和临时签名收据验证旧安装可从两条命令同版原地更新到三条，保留安装 ID 和旧命令权限，旧代次失效。关闭新命令后旧命令仍可用。
- 实际隔离助手验证负数范围、非法范围、实时提示、副标题、拒绝回执和两条旧命令。853 项 Swift 测试无失败，8 项可选夹具跳过。累计 56 条普通命令和 1 个独立 AI 工具，本段新增命令、不新增扩展。未替换安装或做实机验收。

### 第 22 批收尾：无效范围提示直达命令设置

- 自定义骰子提交无效范围时，在启动器的现有失败提示提供「打开命令设置」。仅在前台手动调用顺利完成、且该次失败提示仍在显示时附加按钮。点击打开这一安装的自定义骰子偏好表单，不自动打开、不跳到其他扩展，也不执行上游 Toast 的 JavaScript 回调。
- 设置目标由宿主根据固定命令与审核权限生成，不接受来宾提交目标或动作。点击时核对签名安装、当前代次及命令启用状态。旧提示在命令关闭或重新开启后不能复活。
- 自定义骰子、掷六面骰、抛硬币三条固定命令均已离线验收。新单测验证来宾伪造动作、非前台和转发调用不产生设置入口；临时签名收据验证启用、关闭、重开和过期代次。Change Case 的 21 条既有命令回归通过。Swift 854 项无失败，8 项可选夹具跳过。
- 第 22 批接入范围完成。仍为 13 个普通扩展的 56 条普通命令和 1 个独立 AI 工具，本批新增 1 条命令、不新增扩展。原生提示的真实点击和安装版验收留到后续，未替换本机安装。

## 第 23 批首段：官方 API Examples 验收基线

- 记录固定修订的全部 15 条命令。13 条非 OAuth 已有离线行为断言（8 条原样、5 条使用合成替身），OAuth 两条仅记录不支持。使用现有 React 和无界面适配器与真实 JavaScriptCore 助手，未修改商店准入。
- 单列 `Alert.ActionStyle`、图标 tint 及 `URLSearchParams` 差异，不用替身证据提升接口状态。明细和重跑方式见 [官方示例验收表](MACOS-RAYCAST-API-EXAMPLES.md)。
