# 内嵌文本预览与首次搜索闪退

2026-12-05 的首次搜索实机报告显示，Quick Look 的 Text.qldisplay 插件在 AppKit 布局过程中更改 NSTextView 的大小。Autolayout 把约束失效立即传回 SwiftUI 宿主，最终在 NSWindow 的约束更新入口抛异常。该栈不在文件索引线程上。合成窗口确认旧实现会挂载内嵌 Quick Look 视图，但没有稳定重现该异常退出。

文件搜索和剪贴板共用预览入口。文本类型和未注册扩展不再交给内嵌 Quick Look；纯文本使用固定预览区域中的 SwiftUI Text，按需异步读取不超过 64 KiB 加一个探测字节，支持 UTF-8 和带 BOM 的 UTF-16，离开或切换后取消旧请求。未知二进制和不可读文件保留显式快速查看入口。已识别的非文本类型和显式快速查看的行为不改。

`scripts/verify-inline-file-preview.sh` 用合成文件跑原生 AppKit 窗口的首次选中、清空和尺寸切换。160 次过程中新版不挂载文本 Quick Look。另验证无注册扩展、中文、UTF-16、读量上限、取消、二进制回退及已知 PDF 路由。

文件搜索与剪贴板沿用后台文件元数据读取，先核对元数据所属 URL。普通目录走系统预览，无扩展名普通文件及未注册类型走受限文本读取。目录符号链接不会按真实目录路由。可用 `scripts/verify-inline-file-preview.sh --offscreen` 验证文本切换与目录预览。
