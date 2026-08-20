# -*- coding: utf-8 -*-
"""
OBS Lua 插件 danmaku_scene_switcher.lua v2 完整测试环境
====================================================
用 lupa 内嵌 Lua，模拟 OBS 提供的全部 API（blog/timer/obs_data/obs_frontend...），
加载插件源码后做多层测试：
  1) danmaku_extract_speech 行解析测试
  2) danmaku_extract_cmd 意图识别（触发词+尺寸+泡泡词 -> 命令）
  3) resolve_scene 固定场景表映射测试
  4) 全链路集成：弹幕日志滚动 -> plugin_tick -> 延迟切换/锁定/回默认/统计/文件滚动/静默
  5) UI 属性注册
  6) v3 实时状态面板（当前场景跟踪/事件回调/最近弹幕/HTML生成）
"""
import os, sys, json, time, shutil

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PLUGIN = r"C:/Users/Administrator/Desktop/obs-plugin/danmaku_scene_switcher.lua"
SRC = open(PLUGIN, encoding="utf-8").read()

from lupa import LuaRuntime

# ---------------- 构造 OBS 模拟环境 ----------------
MOCK_OBS = r"""
-- 测试桩：记录一切调用
calls = { blog = {}, switches = {}, timers = {} }
scenes_mock = {
  "默认", "6", "8", "10", "12", "14", "16",
  "10泡", "12泡", "14泡", "16泡",
}
current_scene = "默认"

function blog(level, msg) calls.blog[#calls.blog+1] = tostring(msg) end

function timer_add(fn, ms) calls.timers[#calls.timers+1] = {fn=fn, ms=ms} end
function timer_remove(fn) for i,t in ipairs(calls.timers) do if t.fn==fn then table.remove(calls.timers,i) break end end end

-- obs_data 模拟: 全局 key-value 存储
store = {}
function obs_data_set_default_bool(s,k,v)   if store[k]==nil then store[k]=v end end
function obs_data_set_default_int(s,k,v)    if store[k]==nil then store[k]=v end end
function obs_data_set_default_string(s,k,v) if store[k]==nil then store[k]=v end end
function obs_data_get_bool(s,k)   return store[k] end
function obs_data_get_int(s,k)    return store[k] end
function obs_data_get_string(s,k) return store[k] end

-- 场景源对象模拟（按 11 个固定场景建模）
local scene_objs = {}
for i, name in ipairs(scenes_mock) do scene_objs[name] = {name=name, released=false} end
function obs_frontend_get_scenes()
  local out = {}
  for _, name in ipairs(scenes_mock) do out[#out+1] = scene_objs[name] end
  return out
end
function obs_source_get_name(src) return src and src.name or nil end
function obs_source_release(src) if src then src.released = true end end
function obs_frontend_set_current_scene(src)
  if src then current_scene = src.name; calls.switches[#calls.switches+1] = src.name end
end

-- v5.4+ 离线测试模式：放行兜底直调（模拟环境单线程，无死锁风险）
DANMAKU_TEST_MODE = true

-- 属性 UI 模拟（仅记录属性是否注册）
props_registered = {}
obs_properties_create = function() return {} end
obs_properties_add_bool = function(p,k,d) props_registered[k]=d; return {} end
obs_properties_add_path = function(p,k,d) props_registered[k]=d; return {} end
obs_properties_add_text = function(p,k,d,t) props_registered[k]=d; return {} end
obs_properties_add_int  = function(p,k,d,a,b,s) props_registered[k]=d; return {} end
obs_properties_add_list = function(p,k,d,t,f) props_registered[k]=d; return {} end
obs_properties_add_button = function(p,k,d,cb) props_registered[k]=d; return {} end
obs_property_list_clear = function() end
obs_property_list_add_string = function(p,n,v) end
obs_property_set_modified_callback = function(p,cb) end
OBS_PATH_DIRECTORY = 0; OBS_PATH_FILE_SAVE = 1
OBS_TEXT_DEFAULT = 0; OBS_TEXT_MULTILINE = 1
OBS_COMBO_TYPE_LIST = 0; OBS_COMBO_FORMAT_STRING = 0

-- v3 状态面板 API 模拟
function obs_data_set_string(s,k,v) store[k] = v end
obs_property_set_enabled = function(p, en) end
event_cbs = {}
function obs_frontend_add_event_callback(cb) event_cbs[#event_cbs+1] = cb end
function obs_frontend_remove_event_callback(cb)
  for i,c in ipairs(event_cbs) do if c == cb then table.remove(event_cbs, i) break end end
end
OBS_FRONTEND_EVENT_SCENE_CHANGED = 16
function obs_frontend_get_current_scene() return scene_objs[current_scene] end
"""

lua = LuaRuntime(unpack_returned_tuples=True, register_eval=False)
lua.execute(MOCK_OBS)

# Python 侧注入 lfs_* 文件接口 -- 用真实文件系统（模拟外部注入的 IO 层）
monitor_dir = os.path.join(os.path.dirname(PLUGIN), "_test_monitor")
shutil.rmtree(monitor_dir, ignore_errors=True)
os.makedirs(monitor_dir, exist_ok=True)

_make_iter = lua.eval("""
function(names)
    local i = 0
    return function()
        i = i + 1
        return names[i]
    end
end
""")

def py_lfs_dir(path):
    try:
        names = os.listdir(str(path))
    except OSError:
        names = []
    return _make_iter(lua.table(*names))

def py_lfs_attr(path):
    try:
        st = os.stat(str(path))
        t = lua.table()
        t["modification"] = st.st_mtime
        t["creation"] = st.st_ctime
        t["size"] = st.st_size
        return t
    except OSError:
        return None

def py_lfs_read_from(path, offset):
    try:
        with open(str(path), "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            if size < offset:
                offset = 0
            f.seek(offset)
            data = f.read(size - offset)
        return data, size
    except OSError:
        return None

def py_lfs_exists(path):
    return os.path.exists(str(path))

lua.globals().lfs_dir = py_lfs_dir
lua.globals().lfs_attr = py_lfs_attr
lua.globals().lfs_read_from = py_lfs_read_from
lua.globals().lfs_exists = py_lfs_exists
lua.globals()["script_path"] = lambda: monitor_dir + "/"   # v3: 状态HTML默认落在测试目录

# ---------------- 加载被测插件 ----------------
lua.globals()["_PLUGIN_SRC"] = SRC
lua.execute("_PLUGIN_CHUNK = assert(load(_PLUGIN_SRC, '@danmaku_scene_switcher.lua'))")
lua.execute("_OK, _ERR = pcall(_PLUGIN_CHUNK)")
lua.execute("if not _OK then error(_ERR) end")
g = lua.globals()

# 测试辅助（操作全局 state）
lua.execute("""
function _t_reset_watch()
    state.watch_path = nil
    state.watch_offset = 0
    state.last_rescan = 0
end
function _t_get_watch()   return state.watch_path, state.watch_offset end
function _t_get_last_detect() return state.last_detect end
function _t_set_hold(v)  state.hold_until = v end
function _t_clear_hold() state.hold_until = nil end
function _t_set_pending(at, cmd) state.pending_switch = {at=at, cmd=cmd, content="[test]"} end
function _t_clear_pending() state.pending_switch = nil end
function _t_get_pending() return state.pending_switch end
function _t_reset_calls()
    for i = #calls.blog, 1, -1 do calls.blog[i] = nil end
    for i = #calls.switches, 1, -1 do calls.switches[i] = nil end
end
""")

# ---------------- script_update 填充配置 ----------------
test_stats = os.path.join(monitor_dir, "stats.jsonl")
if os.path.exists(test_stats):
    os.remove(test_stats)

lua.globals()["_STORE"] = lua.table(
    monitor_dir=monitor_dir, stats_file=test_stats,
    default_scene="默认", switch_delay_s=0, hold_s=180,
    enabled=True, lock_on=True, poll_ms=500, rescan_s=600,
    file_pattern="*用户发言记录*.txt",
    trigger_words="看,卡,试,展示",
    bubble_words="泡泡,泡子,珠珠",
)
lua.execute("""
local settings = {}
script_defaults(settings)
for k, v in pairs(_STORE) do store[k] = v end
script_update(settings)
""")
print("== 插件已加载，配置已注入 ==")
print("timer 数量:", len(g.calls.timers), "| 轮询ms:", g.calls.timers[1].ms if len(g.calls.timers) else None)

# ---------------- 测试1: 弹幕行解析 ----------------
print("\n=== 测试1: danmaku_extract_speech ===")
cases_speech = [
    ("2025-08-29 22:53:09[用户发言]t： 有黄水吗", "有黄水吗"),
    ("2025-08-29 22:53:09[用户发言]小明的粉丝： 看8", "看8"),
    ("2025-08-29 22:53:09[用户发言]南京的啊： 看下白水6米", "看下白水6米"),
    ("[用户发言]用户A： 看看10米的", "看看10米的"),
    ("22:53:09 用户B： 展示一下14米泡泡珠", "展示一下14米泡泡珠"),
    ("看看16的泡泡珠", "看看16的泡泡珠"),
    ("   ", None),
    ("", None),
]
ok = fail = 0
for line, want in cases_speech:
    got = g.danmaku_extract_speech(line)
    got_str = None if got is None else str(got)
    want_str = None if want is None else str(want)
    mark = "✓" if got_str == want_str else "✗"
    if got_str == want_str: ok += 1
    else: fail += 1
    print(f"  {mark} {line[:44]!r} -> {got_str!r}")
print(f"  结果: {ok} 通过, {fail} 失败")
assert fail == 0, "测试1 失败"

# ---------------- 测试2: 意图识别（触发词+尺寸+泡泡词） ----------------
print("\n=== 测试2: danmaku_extract_cmd ===")
cases_cmd = [
    # 需求文档中的全部正例
    ("看下白水6米", "6"),
    ("看看卡6的", "6"),
    ("试戴一下6米白水", "6"),
    ("展示一下6咪咪的白水", "6"),
    ("看下8米白水", "8"),
    ("试戴一下8米", "8"),
    ("看看10米的", "10"),
    ("看看10米白水", "10"),
    ("试戴一下10米白水", "10"),
    ("看看12米的白水", "12"),
    ("看下14米的", "14"),
    ("看看16米的", "16"),
    ("看卡10米的泡泡珠", "10泡"),
    ("试戴一下12米的泡泡", "12泡"),
    ("展示一下14米泡泡珠", "14泡"),
    ("看看16的泡泡珠", "16泡"),
    # 中文数字
    ("看下六米白水", "6"),
    ("看看八米的", "8"),
    ("试试十六米", "16"),
    # 无触发词（普通聊天）-> 不触发
    ("主播好漂亮", None),
    ("6米多少钱", None),
    ("白水16米", None),
    ("666666", None),
    ("哈哈哈哈", None),
    # 有触发词无尺寸 -> 不触发
    ("看一下", None),
    ("主播好看", None),
    # 触发词+尺寸（无泡泡词）
    ("看8", "8"),
    ("看16", "16"),
    ("看看12", "12"),
    # 尺寸就近归档
    ("看下白水7米", "6"),      # 7 -> 6
    ("看下白水9米", "8"),      # 9 -> 8
    ("看看13米的", "12"),      # 13 -> 12
    ("看看15米的", "14"),      # 15 -> 14
    ("看下17米", "16"),        # 17 -> 16
    ("看下5米白水", "6"),      # <6 -> 6
    # 泡泡词变体
    ("看下10米的珠珠", "10泡"),
    ("看下12米泡子", "12泡"),
    # 泡泡珠无 6/8 档 -> 就近到 10
    ("看看6米的泡泡珠", "10泡"),
    # "看6" 直接命令
    ("看6", "6"),
]
ok = fail = 0
diffs = []
for c, want in cases_cmd:
    got = g.danmaku_extract_cmd(c)
    got_str = None if got is None else str(got)
    want_str = want
    same = (got_str == want_str)
    if same: ok += 1
    else:
        fail += 1
        diffs.append((c, want_str, got_str))
    print(f"  {'✓' if same else '✗'} {c!r:26s} -> {got_str!r}  期望={want_str!r}")
print(f"  结果: {ok} 通过, {fail} 失败")
if diffs:
    print("  !!! 差异:")
    for c, w, got in diffs:
        print(f"      {c!r}: 期望={w!r} 实际={got!r}")
assert fail == 0, "测试2 失败"

# ---------------- 测试3: 场景映射 ----------------
print("\n=== 测试3: resolve_scene 固定场景表 ===")
cases_map = [
    ("默认", "默认"),
    ("6", "6"), ("8", "8"), ("10", "10"),
    ("12", "12"), ("14", "14"), ("16", "16"),
    ("10泡", "10泡"), ("12泡", "12泡"),
    ("14泡", "14泡"), ("16泡", "16泡"),
    ("不存在的", None),
]
ok = fail = 0
for cmd, want_scene in cases_map:
    scene, mapped = g.resolve_scene(cmd)
    scene = None if scene is None else str(scene)
    good = scene == want_scene
    if good: ok += 1
    else: fail += 1
    print(f"  {'✓' if good else '✗'} 命令[{str(cmd):6s}] -> 场景[{scene}]  期望[{want_scene}]")
print(f"  结果: {ok} 通过, {fail} 失败")
assert fail == 0, "测试3 失败"

# ---------------- 测试4: 全链路集成 ----------------
print("\n=== 测试4: 全链路集成（模拟弹幕日志滚动） ===")
log_file = os.path.join(monitor_dir, "用户发言记录2026-08-19.txt")

def write_log(lines, mode="a"):
    with open(log_file, mode, encoding="utf-8") as f:
        for l in lines:
            f.write(l + "\n")

def reset_calls():
    g._t_reset_calls()

# 4.1 首次扫描挂监控（跳过历史），新行触发立即切换（延迟=0）
reset_calls()
write_log(["2026-08-19 11:00:01[用户发言]路人甲： 主播好漂亮"], "w")
g._t_reset_watch()
g.plugin_tick()   # 挂监控（跳过已有历史行）
watch_path, watch_offset = g._t_get_watch()
print(f"  [4.1a] 挂监控: 文件={os.path.basename(str(watch_path))}, 偏移=文件大小(跳过历史)")
assert watch_path is not None, "应已挂上监控文件"
write_log(["2026-08-19 11:00:05[用户发言]粉丝A： 看下白水8米"])
g.plugin_tick()   # 读到新行 -> 延迟=0 -> 立即记入 pending(at=now)
g.plugin_tick()   # pending 到期 -> 执行切换
switches1 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.1b] '看下白水8米' -> 切换={switches1} (期望=['8'])")
assert switches1 == ["8"], f"应切到8, 实际 {switches1}"

# 4.2 锁定期内新命令被忽略
reset_calls()
write_log(["2026-08-19 11:00:20[用户发言]粉丝B： 看看14米的"])
g.plugin_tick()
switches2 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.2] 锁定期'看看14米的': 切换={switches2} (期望=[] 被锁定拦截), last_detect={g._t_get_last_detect()}")
assert switches2 == [], "锁定期应拦截"

# 4.3 锁定过期 -> 先回默认，再切新命令（泡泡珠）
reset_calls()
g._t_set_hold(0)
write_log(["2026-08-19 11:02:00[用户发言]粉丝C： 试戴一下12米的泡泡"])
g.plugin_tick()   # 锁定到期: 回默认 + 读新行挂 pending
g.plugin_tick()   # pending 到期(延迟=0): 执行切换
switches3 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.3] '试戴一下12米的泡泡': 切换={switches3} (期望=['默认','12泡']: 先回默认再切换)")
assert switches3 == ["默认", "12泡"], f"应先回默认再切12泡, 实际 {switches3}"

# 4.4 锁定期到期 -> 回默认
reset_calls()
g._t_set_hold(1)
g.plugin_tick()
switches4 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.4] 锁定期到期: 切换={switches4} (期望=['默认'])")
assert switches4 == ["默认"], "到期回默认场景"

# 4.5 延迟切换（3秒）
reset_calls()
g._t_set_hold(0)      # 清 hold，避免 tick 先触发"回默认"
g._t_clear_pending()
g.plugin_tick()       # 消化掉 hold=0 的回默认动作（若有）
reset_calls()
lua.execute("_t_set_pending(os.time() + 3, '16')")
p = g._t_get_pending()
print(f"  [4.5] 延迟请求已设置: cmd={p.cmd}, at={p.at}")
g.plugin_tick()  # 未到期 -> 不切换
switches5 = [str(s) for s in g.calls.switches.values()]
print(f"        到期前: 切换={switches5} (期望=[])")
assert switches5 == [], "未到期不应切换"
lua.execute("state.pending_switch.at = 0")  # 强制到期
g.plugin_tick()
switches5b = [str(s) for s in g.calls.switches.values()]
print(f"        到期后: 切换={switches5b} (期望=['16'])")
assert switches5b == ["16"], "到期后应切换"

# 4.6 统计文件
print(f"  [4.6] 统计文件:")
if os.path.exists(test_stats):
    content = open(test_stats, encoding="utf-8").read()
    rows = [json.loads(l) for l in content.strip().splitlines()]
    for d in rows:
        print(f"        {d['time']}  命令={d['cmd']:4s} 场景={d['scene']:12s} 内容={d['content'][:24]}")
    print(f"        共 {len(rows)} 条 (期望>=3)")
    assert len(rows) >= 3, "统计条数不足"
else:
    print("        ✗ 统计文件未生成！")
    sys.exit(1)

# 4.7 日志滚动到新文件（按创建时间挑最新）
new_log = os.path.join(monitor_dir, "用户发言记录2026-08-20.txt")
with open(new_log, "w", encoding="utf-8") as f:
    f.write("")   # 先创建空文件挂监控
os.utime(log_file, (time.time()-7200, time.time()-7200))
os.utime(new_log, (time.time()-3600, time.time()-3600))
reset_calls()
g._t_clear_hold()    # 日志滚动发生在数小时后，锁定期已自然结束
g._t_reset_watch()
g.plugin_tick()   # 扫到新文件并挂监控
watch_path, _ = g._t_get_watch()
watch = os.path.basename(str(watch_path))
with open(new_log, "a", encoding="utf-8") as f:
    f.write("2026-08-20 11:00:00[用户发言]粉丝F： 看看10米的白水\n")
g.plugin_tick(); g.plugin_tick()
switches7 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.7] 日志滚动: 监控={watch} (期望=2026-08-20), '看看10米的白水' -> 切换={switches7} (期望=['10'])")
assert "2026-08-20" in watch, "应滚到新文件"
assert switches7 == ["10"], "新文件命令生效"

# 4.8 普通聊天弹幕完全不触发（静默）
reset_calls()
g._t_clear_hold()
write_log([
    "2026-08-20 11:01:00[用户发言]路人乙： 这条项链多少钱",
    "2026-08-20 11:01:05[用户发言]路人丙： 哈哈哈哈太好笑了",
    "2026-08-20 11:01:10[用户发言]路人丁： 666",
], mode="a") if False else None
with open(new_log, "a", encoding="utf-8") as f:
    for l in [
        "2026-08-20 11:01:00[用户发言]路人乙： 这条项链多少钱",
        "2026-08-20 11:01:05[用户发言]路人丙： 哈哈哈哈太好笑了",
        "2026-08-20 11:01:10[用户发言]路人丁： 666",
    ]:
        f.write(l + "\n")
g.plugin_tick()
switches8 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.8] 普通聊天: 切换={switches8} (期望=[] 静默), last_detect={g._t_get_last_detect()}")
assert switches8 == [], "普通聊天不应触发"

# 4.9 历史弹幕不回放（重启场景）：挂监控前的行不触发
reset_calls()
g._t_clear_hold()
g._t_reset_watch()
g.plugin_tick()   # 重新挂监控（跳过全部历史）
switches9 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.9] 历史不回放: 挂监控时不处理旧行, 切换={switches9} (期望=[] 静默)")
assert switches9 == [], "历史弹幕不应回放"

# 4.10 半行写入不消费（写入一半无换行符的行，偏移不动；补全后正常消费）
reset_calls()
g._t_clear_hold()
wp10, off10 = g._t_get_watch()
with open(str(wp10), "ab") as f:
    f.write("2026-08-20 12:00:00[用户发言]粉丝Z： 我想看1".encode("utf-8"))   # 半行
g.plugin_tick()
_, off10b = g._t_get_watch()
g.plugin_tick()
_, off10b2 = g._t_get_watch()
assert off10b == off10 and off10b2 == off10, "半行不应推进偏移"
with open(str(wp10), "ab") as f:
    f.write("2米的泡泡珠\n".encode("utf-8"))   # 补全
g.plugin_tick(); g.plugin_tick()
_, off10c = g._t_get_watch()
switches10 = [str(s) for s in g.calls.switches.values()]
print(f"  [4.10] 半行缓冲: 半行偏移不动({off10}->{off10b2}), 补全后消费({off10c}), 切换={switches10} (期望=['12泡'])")
assert off10c > off10b2, "补全换行符后应消费"
assert switches10 == ["12泡"], "补全后应识别 12泡"

# 4.11 日志滚动从头读（滚动窗口期写入新文件的弹幕不丢失）
reset_calls()
g._t_clear_hold()
old_log = str(g._t_get_watch()[0])
new_log2 = os.path.join(monitor_dir, "用户发言记录2026-08-22.txt")
with open(new_log2, "w", encoding="utf-8") as f:
    f.write("2026-08-22 08:00:00[用户发言]粉丝W： 看看8米的白水\n")   # 滚动窗口期已写入
os.utime(old_log, (time.time()-7200, time.time()-7200))
os.utime(new_log2, (time.time(), time.time()))
g.state.last_rescan = 0        # 强制下次 tick 重扫
g.plugin_tick()                # 重扫 -> 滚动 -> 从头读 -> 命令进 pending
g.plugin_tick()                # 执行延迟切换
wp11, off11 = g._t_get_watch()
switches11 = [str(s) for s in g.calls.switches.values()]
sz11 = os.path.getsize(new_log2)
print(f"  [4.11] 滚动从头读: 监控={os.path.basename(str(wp11))}, 偏移={off11}/{sz11}, 切换={switches11} (期望=['8'])")
assert "2026-08-22" in str(wp11) and off11 == sz11, "滚动后应从头读完新文件"
assert switches11 == ["8"], "滚动窗口期的命令应被补处理"

# ---------------- 测试5: UI 属性 ----------------
print("\n=== 测试5: script_properties UI ===")
props = g.script_properties()
n_props = len(dict(g.props_registered))
print(f"  UI 属性注册数: {n_props} (期望>=20)")
for k, v in dict(g.props_registered).items():
    print(f"    - {k}: {v}")
assert n_props >= 20, "UI 属性数量不足"

# ---------------- 测试6: v3 实时状态面板 ----------------
print("\n=== 测试6: 实时状态面板（当前场景/事件回调/最近弹幕/HTML） ===")

# 6.1 前端事件回调已注册（script_update 启用时注册，幂等不重复）
cbs = list(g.event_cbs.values())
print(f"  [6.1] 事件回调注册数: {len(cbs)} (期望=1)")
assert len(cbs) == 1, "事件回调应注册一次"

# 6.2 场景切换事件 -> 插件跟踪的当前场景同步更新
g.current_scene = "14"           # 模拟 OBS 中手动切到场景"14"
g.on_frontend_event(16)          # OBS_FRONTEND_EVENT_SCENE_CHANGED
cs = str(g.state.current_scene)
print(f"  [6.2] 场景事件跟踪: current_scene={cs} (期望=14)")
assert cs == "14", f"当前场景应同步为14, 实际 {cs}"

# 6.3 状态面板 HTML 生成（tick 时写出：当前场景/最近弹幕/判定标签）
g.state.last_status_push = 0     # 强制本次 tick 写入状态设置项
g._t_clear_hold()
g._t_clear_pending()
# 写入一条新鲜的 666 弹幕作为"最新"（不被前面测试的历史缓冲挤掉）
with open(str(g._t_get_watch()[0]), "a", encoding="utf-8") as f:
    f.write("2026-08-22 08:05:00[用户发言]路人丁： 666\n")
g.plugin_tick()
html_path = os.path.join(monitor_dir, "danmaku_status.html")
assert os.path.exists(html_path), "状态面板 HTML 未生成"
html = open(html_path, encoding="utf-8").read()
for needle in ["当前场景", "14", "666", "静默"]:
    assert needle in html, f"HTML 缺少内容: {needle}"
print(f"  [6.3] HTML 面板已生成: {html_path} ({len(html)} 字节, 含场景/弹幕/标签)")

# 6.4 属性面板状态设置项（供"🔄 刷新上方状态"按钮回显）
ss = str(g.store.status_scene)
st = str(g.store.status_state)
dm = str(g.store.status_danmaku)
print(f"  [6.4] 状态设置项: 场景={ss} 状态={st[:22]}... 弹幕区首行={dm.splitlines()[0][:34]}")
assert ss == "14", f"status_scene 应为14, 实际 {ss}"
assert "666" in dm, "status_danmaku 应含最近弹幕"

# 6.5 最近弹幕环形缓冲（新→旧, 带判定标签）
n_recent = len(g.state.recent)
first = g.state.recent[1]
print(f"  [6.5] 最近弹幕缓冲: {n_recent} 条 (期望>=3); 最新: [{str(first.tag)}] {str(first.text)[:24]}")
assert n_recent >= 3, "最近弹幕缓冲条数不足"
assert str(first.tag) == "静默", f"最新一条(666)应为静默, 实际 {str(first.tag)}"
assert str(first.text) == "666"

# ---------------- 总结 ----------------
print("\n" + "=" * 60)
print("全部测试通过 ✅")
