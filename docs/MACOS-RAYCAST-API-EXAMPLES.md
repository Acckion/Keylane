# 官方 Raycast API Examples 的离线验收

上游基线为 [API Examples 固定修订](https://github.com/raycast/extensions/tree/c6766cfbfd9bf1b0bf32b35f2b7df590b70f4b11/examples/api-examples)。先校验清单及命令源码，再使用现有 macOS React 适配器或无界面适配器编译，在真实 JavaScriptCore 助手上检查回传的页面、动作和结果。上游代码不提交到 Keylane，也不执行 npm 脚本。

这里的「原样」指未替换上游导入或源码，运行时仍是 Keylane 的适配器。「替身」只用于这个测试，不能当作已支持对应 Node 接口或真实系统操作。两种都不是商店安装或实机证据。

| 上游命令 | 本轮证据 | 尚未验证或已知差异 |
| --- | --- | --- |
| `markdown` | 原样，标题、正文和无动作快照 | 原生 Markdown 显示 |
| `javascript` | 原样，顶层代码发出通知，拒绝授权后不发效果 | 原生通知展示 |
| `static-list` | 合成目录，按修改时间对文件和目录排序 | 不授予真实 Downloads 枚举及任意路径访问 |
| `state` | 原样，连续加减保持同一 React 会话状态 | 原生键鼠 |
| `actions` | 合成路径，检查复制请求、模拟拒绝及自定义 Toast | 浏览器、粘贴、Finder、打开方式、原生快捷键未验。该示例使用的 `Alert.ActionStyle` 未导出 |
| `notifications` | 合成计时器，成功、失败消息及动画分支的最终状态 | 不提供 Node `timers/promises`，未验证计时或原生 HUD |
| `form` | 原样，表单字段、条件联动与提交提示 | 密码和日期控件的真实交互、草稿与持久化未验 |
| `typeahead-search` | 合成查询编码器和 HTTP 回包，快速改查取消旧请求，乱序旧结果不覆盖新列表 | 未接公网。运行环境没有该示例使用的 `URLSearchParams` |
| `navigation` | 原样，`Action.Push`、`useNavigation`、返回事件及同一根页面身份 | 返回事件不等同实机 Esc |
| `script` | 原样，复制日期和 HUD 的缓冲效果及顺序 | 不操作真实剪贴板，不验证 HUD 与窗口行为 |
| `preferences` | 原样，合成值和未配置项的投影 | 未验证真实设置、持久化或敏感值 |
| `icons` | 固定合成路径，投影图标来源、蒙版和深色资源 | 当前并未传递 `tintColor`。未加载示例图片或文件图标 |
| `app-picker` | 原样，合成必选应用显示、未指定可选应用时不显示第二动作 | 不枚举本机应用、不启动应用 |
| `oauth` | 仅静态核对，未进入运行夹具 | OAuth 单列，不计为通过 |
| `oauth-no-view` | 仅静态核对，未进入运行夹具 | 同上 |

## 重跑

先用 SwiftPM 调试构建准备 `KeylaneCore.o`、测试模块和 `keylane-extension-run`。将固定提交下的 `package.json` 与上表 13 条非 OAuth 命令的源码文件放到同一临时目录。测试入口显式需要固定编译器归档和现有 React 夹具归档，不联网取依赖。

```sh
PYTHONDONTWRITEBYTECODE=1 python3 Tests/ExtensionPrototype/MacOSRuntimeM1/api_examples_offline.py \
  --products .build-current/debug --sources /path/to/pinned-sources \
  --compiler /path/to/compiler.tgz --react /path/to/react-archives
```

离线入口不接商店、不改变 1,007 项状态分类或准入统计。优先单独验证 `URLSearchParams`、`Alert.ActionStyle` 与图标 tint，再把对应示例从替身/部分断言升级到原样运行。

## 在 Keylane 中手动测试

在「设置 → 开发者」打开工具栏开关。如尚未启用扩展运行环境，使用页面上的「配置扩展运行」。然后点击「导入」或在启动器执行「导入 API Examples」。导入才会从固定的 Raycast 修订下载五条源码及许可证，逐文件验证摘要，再沿用已有的受控构建、签名和安装收据。项目只包含这五条命令，不使用上游 npm 脚本或外部网络请求。

目前可在设置或启动器运行 Markdown、State、Navigation、Form、JavaScript。示例不出现在商店列表或通用兜底入口。通过「管理」可使用标准命令设置，关闭开发者开关会停用示例，移除只删除这一个样例安装。完整的本地项目创建、任意项目导入、保存自动重载及 Node 模式不在当前实现中。

生产构建助手与临时 P-256 收据通过五条命令的构建、登记与停用验证，助手运行断言从收据打开的产物执行。未替换本机安装，实际设置页与签名应用内导入留待手动验收。

开发者页与现有命令使用同一注册表。CI 在调试构建后运行 `bash scripts/verify-launcher-registration.sh`，使用临时资料目录验证实际应用注册表、通用设置、开发者页和三条独立命令均存在。若新增模块使全表校验失败，测试会阻止交付。
