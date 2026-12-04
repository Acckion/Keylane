# AI MCP 只读资源基础

AI Chat 和 Quick AI 通过共享的 `AIConversationSession.configureTools` 接收宿主装配的 MCP 只读目录。目录默认空，生产组装不提供 MCP 客户端传输、服务地址、默认服务器或用户设置入口。已有 Claude Code 桥接仍是方向相反的内置 MCP 服务端。

一个宿主配置绑定一个可信连接、一项静态文本资源和一个用于握手核对的服务名。模型调用不接收参数，不能自行提供 URI、端点或命令。不会发现服务或资源，不支持工具执行、订阅、服务端发起的请求和采样。旧批准与配置代次绑定，替换或关闭再重新开启不会恢复旧权限。

每次发起前，现有确认界面展示预配置服务、准确资源 URI、模型与直接接收方。确认前不连接。连接只交换 MCP 握手和固定资源 URI，不发送用户问题、聊天记录、附件或凭据。整个操作限时五秒，撤权或取消会停止等待并取消传输，迟到回复不能发布或进入下一阶段。真实适配器仍须为每次读取提供独立协议会话，并配合取消和网络层限额，否则不能用于生产。

客户端只实现 MCP 2025-11-25 的 initialize、initialized 通知和 resources/read。响应核对版本、服务名、资源能力、请求 ID 和原 URI。每条响应最多 32 KiB，资源限单份 4 KiB 的 text/plain。服务返回的内容是模型数据，不执行其中的指令，成功后共享工具执行器拦截本轮后续调用。聊天过程只显示读取状态。协议参见 [生命周期](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle) 和 [资源](https://modelcontextprotocol.io/specification/2025-11-25/server/resources)。

HTTPS 适配器独立于生产装配。宿主固定完整 HTTPS 端点，确认界面展示该端点。沿用公开网页工具的 URL 形态校验，同时使用系统 TLS 验证原主机身份。拒绝 URL 凭据、查询参数、非默认端口、IP 字面量和本地主机名。它不复用模型连接或浏览器会话，不发送 Cookie、Authorization、客户端证书或服务器凭据，并拒绝所有跳转、认证挑战及重试式回退。未验证任何真实 DNS 路由或网络代理配置；启用前需为选定端点核定网络范围，不能把 URL 形态校验当成 IP 固定或私网隔离。

传输只支持 [MCP 2025-11-25 Streamable HTTP](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) 的无状态只读子集。使用 POST，初始化后的请求携带准确的协议版本标头，初始化通知必须收到空的 HTTP 202。请求接受 JSON 或单次 POST 的 SSE 响应，最多读取 32 KiB，匹配响应后关闭流。不会处理来自服务端的请求或通知，也不支持会话 ID、独立 GET 流、事件恢复、自动重连、旧 HTTP+SSE、stdio 或版本回退。

使用合成 HTTP 响应和注入传输验证，不接真实服务或模型。生产启用前需用户确定固定端点、允许读取的 URI 和可接收正文的模型，再核定网络范围并做真实环境验收。需认证的服务不在本批。
