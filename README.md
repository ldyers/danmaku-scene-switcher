# Danmaku Scene Switcher（弹幕关键词自动切景插件）

OBS Studio Lua 脚本插件：监听直播弹幕日志文件，按关键词自动切换 OBS 场景。

专为水晶/饰品直播场景设计 —— 观众在弹幕里说"看下白水8米"、"试戴一下12米的泡泡珠"，插件自动切到对应的展示场景，180 秒后自动回到默认画面。

## 功能特性

- **11 个固定场景映射**：白水 6/8/10/12/14/16 米、泡泡珠 10/12/14/16 米 + 默认兜底场景
- **意图识别**：触发词（看/卡/试/展示）+ 尺寸数字 + 泡泡词（泡泡/泡子/珠珠）组合判断；普通聊天弹幕不触发
- **自动回默认**：切换 180 秒后自动回到默认场景，锁定期内忽略新命令
- **日志文件监控**：自动跟踪弹幕日志目录（默认 `D:\program\FlyAiLive\logs`）里最新的 `*用户发言记录*.txt`，按日滚动自动切换，0.5 秒轮询增量读取
- **中文路径支持**：文件访问层使用 Windows 宽字符 API（LuaJIT FFI）
- **实时状态面板**：脚本日志面板实时输出 + 可选 HTML 状态页（当前场景/切换状态/最近弹幕）
- **统计**：切换次数等运行数据写入 `stats.jsonl`

## 安装

1. OBS Studio 菜单：**工具 → 脚本 → "+"** 添加 `danmaku_scene_switcher.lua`
2. 在脚本属性里设置弹幕日志目录（默认 `D:\program\FlyAiLive\logs`，可改）
3. （可选）设置状态面板 HTML 输出路径，用浏览器源或自定义浏览器停靠窗口展示

> 需要场景名与内置场景表一致（默认 / 白水6m / 白水8m / … / 泡泡珠16m），可在 OBS 中把场景重命名为对应名称。

## 测试

本仓库带两套离线测试（用 [lupa](https://github.com/scoder/lupa) 内嵌 Lua 模拟 OBS API，无需安装 OBS）：

```bash
pip install lupa
python test_plugin.py        # 全逻辑单元测试 + 全链路集成测试
python test_luajit_ffi.py    # LuaJIT 2.1 + FFI 文件层真机路径测试(需 lupa[luajit21])
```

## Recent Updates

**v5.4（稳定性大修）**：修复"弹幕触发切换时 OBS 整体冻死/崩溃"的顽固问题。
根因是旧版在脚本定时器线程里直调 `obs_frontend_set_current_scene` --
该 API 内部是 `QMetaObject::invokeMethod`（阻塞等待 UI 线程），会与
UI/图形线程互相锁死（ABBA 死锁）。v5.4 改为通过 LuaJIT FFI 直取
`obs_queue_task` / `obs_get_source_by_name` 等 C 函数地址，把切换任务
异步投递到 OBS UI 线程执行（与 obs-websocket 同款安全路径），源引用
永久持有防 UAF。10 场景连切压测 11/11 通过。

## 文件说明

| 文件 | 说明 |
|------|------|
| `danmaku_scene_switcher.lua` | 插件主文件，加载进 OBS 即可 |
| `test_plugin.py` | 模拟 OBS API 的完整测试 |
| `test_luajit_ffi.py` | LuaJIT FFI 中文路径/文件监控链路测试 |

## 环境

- Windows + OBS Studio 28+（自带 LuaJIT 2.1 脚本宿主）
- 弹幕日志由外部直播工具生成，格式：`2026-08-19 11:00:05[用户发言]昵称： 内容`
