# Launcher 行内参数

在结果中选中含 1 到 3 个参数的命令，查询词后显示命令图标和参数名。按 Tab、回车或点击参数预览进入编辑。精确匹配已设置的别名时也可以按空格。[搜索栏](https://manual.raycast.com/search-bar)支持左右方向键切换字段。参数行按实际剩余宽度分配空间，优先保留短字段宽度，长字段分享余量。参数框按内容增长，聚焦时宽度不变。光标在命令末尾按 → 进入参数，在首个参数开头按 ← 返回命令。Tab 在命令和各参数间循环，Shift-Tab 从第一项返回命令。切换焦点保留参数，Esc 取消，回车执行。查询与参数分开保存，参数不会写入查询历史。无参数的结果保留 Quick AI 的 Tab 行为。

## 接入

- 静态命令在 LauncherModule.Command.Arguments 中提供 inlineFields 和原执行器。例如 arguments: .init(count: 1...2, inlineFields: [InlineArgument("名称"), InlineArgument("数量", required: false)], execute: run)。可选参数放在末尾，提交时省略末尾空值。其他入口也能调用执行器，业务层仍须验证输入。
- 动态提供者实现 inlineFields 和 resolveInline。前者只读声明字段，后者在提交时按 ID 重新查找命令并返回执行闭包。注册表重新检查启用状态、可用性、权限、参数个数与选项。动态模板按顺序保留空位，用 InlineArgument.named 将字段转回命名参数。不要在预览时解析剪贴板、选中文字或执行脚本。
- 独立列表通过 LauncherPage.inlineTarget 和 inlineSubmit 接入。目标 ID 必须随选项改变。动态提供者与列表提交必须在执行完成后回调一次，失败传 .failure 保留输入，成功传 .success 或 .hideLauncher。指定应用打开链接时等待系统回调，提交期间阻止重复执行。脚本使用同一输入组件，继续由脚本控制器管理秘密、确认、编码与运行状态。
- 文本为默认类型。secure 用于密码，choices 使用标题和值对。表单、快捷键、片段自动展开以及超过三项的旧快捷链接保留原有入口。AI 命令进入原预览页确认发送。扩展仍限 Keylane 已接入的命令。

## 参考与验证

[动态占位符](https://manual.raycast.com/dynamic-placeholders)覆盖快捷链接、文字片段和 AI 命令。[脚本参数](https://github.com/raycast/script-commands/blob/master/documentation/ARGUMENTS.md)与[扩展参数](https://developers.raycast.com/information/lifecycle/arguments)声明输入类型和顺序。

手测可用合成链接 https://example.org/?q={argument name="App"} 及别名 app。选择该行后用中文输入法输入含空格的值，确认候选时不执行，再回车验证 URL。另测 Esc 后列表不变、空必填项、密码遮罩、下拉框以及普通搜索 Tab。
