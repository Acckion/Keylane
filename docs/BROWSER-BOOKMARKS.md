# 浏览器书签

在启动器输入「搜索浏览器书签」并回车。支持按标题、网址、文件夹与浏览器搜索；右侧筛选可限定 Safari、Chrome 或 Edge。回车在来源浏览器中打开，动作菜单可以复制网址或刷新。Chrome 和 Edge 的用户配置目录会标在结果中，打开时由浏览器决定使用哪个配置。

刷新只在浏览器持久标识与原网址都能唯一匹配时保留选择。选中项删除、网址变化、旧格式缺少标识或存在歧义时，清除选择，需重新选中才能打开或复制。

只在进入页面或主动刷新时读取系统用户目录中的书签文件。结果存在页面内存中，离开后清除。不读取历史、Cookie 或密码，不修改浏览器资料，也不联网获取图标。每次展示最多 200 项，可继续输入关键词缩小范围。

- Safari 使用共享书签文件；如果系统拒绝访问，页面说明如何检查完全磁盘访问权限。其他浏览器可继续使用。
- Chrome、Edge 支持默认数据目录下多个常规用户配置及本地、帐户书签文件。自定义数据根目录、仅加密的书签库和非 HTTP(S) 书签不在支持范围内。
- 合成 Safari 二进制 plist 和 Chrome/Edge JSON 测试覆盖嵌套目录、多用户配置、同配置双库去重、检索与筛选，以及缺失、损坏文件和仅加密文件的隔离。安装版权限和实际浏览器打开仍待验收。

格式参考：[Chromium 书签格式](https://chromium.googlesource.com/chromium/src/+/main/components/bookmarks/browser/bookmark_codec.cc)、[书签文件名](https://chromium.googlesource.com/chromium/src/+/main/components/bookmarks/common/bookmark_constants.cc)、[Safari 配置共享书签](https://support.apple.com/en-ie/105100)。
