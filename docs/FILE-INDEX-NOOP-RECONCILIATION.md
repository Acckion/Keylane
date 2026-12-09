# 文件索引 · 无变化的增量对账

第三批从第二批的独立候选分支开始，改动不依赖合并正文事务。没有修改默认搜索范围、扫描策略或用户资料。

- 普通增量、结构变更和有明确范围的递归补扫统一使用扫描期临时 seen 表。不为每个仍存在的文件改写持久 `file_seen`。已删除记录仍按原逻辑清理，真正有变化的元数据和检查点照常持久化。
- 临时标记的使用范围与游标保留规则分开。原来的浅层保留条件、完整补扫条件、取消顺序保持不变。不能证明事件历史时仍走现有安全恢复。
- 针对直接收到事件的文件，用已有证明核对文件和根目录身份与读取权限。证明仍有效时不入队、不读取正文。不能只用大小和修改时间判断正文未变。明确的目录补扫不因为枚举出后代就逐个重新验证所有正文。

## 相同夹具对照

基线 `961cfd7` 和候选使用同一合成目录及同一递归补扫事件。103 个未变化条目，元数据改写均为 0，持久 seen 写入由 **103 降为 0**。该指标不等于进程总写入或能耗，更没有消除目录枚举。

验证目录级通知不扫描健康子树，100 个相同文件通知无重复正文提取，原生文件事件能索引同大小、同修改时间的替换。回归也检查了新增删除、丢事件后的安全恢复、目录权限恢复和旧失败隔离。

```sh
KEYLANE_FILE_TEST_SOURCE=Tests/Integration/file-event-scope-main.swift scripts/verify-files.sh
KEYLANE_FILE_TEST_SOURCE=Tests/Integration/file-content-retry-main.swift scripts/verify-files.sh
KEYLANE_FILE_TEST_SOURCE=Tests/Integration/file-volume-startup-main.swift scripts/verify-files.sh
KEYLANE_FILE_TEST_SOURCE=Tests/Integration/file-live-burst-main.swift scripts/verify-files.sh
```

暂未替换日用安装，不以合成计数推算磁盘写入 MB 或焦耳数。未引入批量枚举 syscall，等大目录实测能区分文件系统枚举成本与索引写入成本再评估。
