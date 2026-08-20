# -*- coding: utf-8 -*-
"""
LuaJIT + FFI 真机路径测试：
- 使用 lupa.luajit21（与 OBS 真机一致的 LuaJIT 2.1）
- 不注入任何 Python 文件接口（lfs_dir 等全部由插件内部 FFI 实现提供）
- 验证中文路径的目录扫描 / 属性 / 增量读取 / 统计写入全链路
"""
import os, sys, json, shutil

sys.stdout.reconfigure(encoding="utf-8", errors="replace")
PLUGIN = r"C:/Users/Administrator/Desktop/obs-plugin/danmaku_scene_switcher.lua"
SRC = open(PLUGIN, encoding="utf-8").read()

from lupa.luajit21 import LuaRuntime as LuaJITRuntime

MOCK_OBS = r"""
calls = { blog = {}, switches = {}, timers = {} }
scenes_mock = {
  "默认", "6", "8", "10", "12", "14", "16",
  "10泡", "12泡", "14泡", "16泡",
}
current_scene = "默认"
function blog(level, msg) calls.blog[#calls.blog+1] = tostring(msg) end
function timer_add(fn, ms) calls.timers[#calls.timers+1] = {fn=fn, ms=ms} end
function timer_remove(fn) for i,t in ipairs(calls.timers) do if t.fn==fn then table.remove(calls.timers,i) break end end end
store = {}
function obs_data_set_default_bool(s,k,v)   if store[k]==nil then store[k]=v end end
function obs_data_set_default_int(s,k,v)    if store[k]==nil then store[k]=v end end
function obs_data_set_default_string(s,k,v) if store[k]==nil then store[k]=v end end
function obs_data_get_bool(s,k)   return store[k] end
function obs_data_get_int(s,k)    return store[k] end
function obs_data_get_string(s,k) return store[k] end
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

-- v5.4+ 离线测试模式：FFI 可用但 obs.dll 未加载时，放行兜底直调
DANMAKU_TEST_MODE = true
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
"""

lua = LuaJITRuntime(unpack_returned_tuples=True, register_eval=False)
lua.execute(MOCK_OBS)

# 关键：不注入 lfs_dir / lfs_attr / lfs_read_from / lfs_exists
# -> 插件内部 FFI 层生效（与真机 OBS 相同）
g = lua.globals()

monitor_dir = os.path.join(os.path.dirname(PLUGIN), "_test_monitor_jit")
# 目录名含中文，进一步验证 FFI 宽字符路径
monitor_dir = os.path.join(os.path.dirname(PLUGIN), "_测试监控目录")
shutil.rmtree(monitor_dir, ignore_errors=True)
os.makedirs(monitor_dir, exist_ok=True)

lua.globals()["_PLUGIN_SRC"] = SRC
lua.execute("_PLUGIN_CHUNK = assert(load(_PLUGIN_SRC, '@danmaku_scene_switcher.lua'))")
lua.execute("assert(pcall(_PLUGIN_CHUNK))")

lua.execute("""
function _t_reset_watch()
    state.watch_path = nil; state.watch_offset = 0; state.last_rescan = 0
end
function _t_get_watch() return state.watch_path, state.watch_offset end
function _t_clear_hold() state.hold_until = nil end
function _t_reset_calls()
    for i = #calls.blog, 1, -1 do calls.blog[i] = nil end
    for i = #calls.switches, 1, -1 do calls.switches[i] = nil end
end
""")

test_stats = os.path.join(monitor_dir, "统计记录.jsonl")
lua.globals()["_STORE"] = lua.table(
    monitor_dir=monitor_dir, stats_file=test_stats,
    default_scene="默认", switch_delay_s=0, hold_s=180,
    enabled=True, lock_on=True, poll_ms=500, rescan_s=600,
    file_pattern="*用户发言记录*.txt",
    trigger_words="看,卡,试,展示", bubble_words="泡泡,泡子,珠珠",
)
lua.execute("""
local settings = {}
script_defaults(settings)
for k, v in pairs(_STORE) do store[k] = v end
script_update(settings)
""")
print("== LuaJIT FFI 路径测试 ==")
print("启动日志:", [str(v) for v in g.calls.blog.values()])

# 1) 中文目录 + 中文文件名：扫描挂监控
log_file = os.path.join(monitor_dir, "用户发言记录2026-08-19.txt")
with open(log_file, "w", encoding="utf-8") as f:
    f.write("2026-08-19 11:00:01[用户发言]路人甲： 主播好漂亮\n")
g._t_reset_watch()
g.plugin_tick()
watch_path, offset = g._t_get_watch()
wp = None if watch_path is None else str(watch_path)
print(f"[1] 中文目录扫描: 监控={wp}")
assert wp is not None and "用户发言记录2026-08-19.txt" in wp, "FFI 应能扫到中文文件"
print(f"    挂监控偏移(跳过历史): {offset}")

# 2) 新增行 -> 解析 -> 切换
with open(log_file, "a", encoding="utf-8") as f:
    f.write("2026-08-19 11:00:05[用户发言]粉丝A： 看下白水8米\n")
g.plugin_tick()
g.plugin_tick()
switches = [str(v) for v in g.calls.switches.values()]
print(f"[2] '看下白水8米' -> 切换={switches} (期望=['8'])")
assert switches == ["8"], f"FFI 读取+切换失败: {switches}"

# 3) 中文统计文件写入
with open(log_file, "a", encoding="utf-8") as f:
    f.write("2026-08-19 11:01:00[用户发言]粉丝B： 看看16的泡泡珠\n")
g._t_clear_hold()
g.plugin_tick()
g.plugin_tick()
switches2 = [str(v) for v in g.calls.switches.values()]
print(f"[3] '看看16的泡泡珠' -> 切换追加={switches2[-1:]} (期望=['16泡'])")
assert switches2[-1] == "16泡", f"泡泡命令失败: {switches2}"
assert os.path.exists(test_stats), "中文统计文件应被创建"
rows = [json.loads(l) for l in open(test_stats, encoding="utf-8").read().strip().splitlines()]
print(f"[3] 统计文件({os.path.basename(test_stats)}): {len(rows)} 条")
for d in rows:
    print(f"    {d['time']}  cmd={d['cmd']:4s} scene={d['scene']}")
assert len(rows) >= 2, "统计条数不足"
assert rows[0]["scene"] == "8" and rows[1]["scene"] == "16泡"

# 4) 日志滚动（删除旧文件 -> 扫到新文件）
os.remove(log_file)
new_log = os.path.join(monitor_dir, "用户发言记录2026-08-20.txt")
with open(new_log, "w", encoding="utf-8") as f:
    f.write("")
g._t_reset_watch()
g._t_clear_hold()
g.plugin_tick()
watch_path, _ = g._t_get_watch()
wp = None if watch_path is None else str(watch_path)
print(f"[4] 日志滚动: 新监控={os.path.basename(wp) if wp else None} (期望=2026-08-20)")
assert wp and "2026-08-20" in wp
with open(new_log, "a", encoding="utf-8") as f:
    f.write("2026-08-20 12:00:00[用户发言]粉丝C： 看卡10米的泡泡珠\n")
g.plugin_tick()
g.plugin_tick()
switches3 = [str(v) for v in g.calls.switches.values()]
print(f"    '看卡10米的泡泡珠' -> 切换={switches3[-1:]} (期望=['10泡'])")
assert switches3[-1] == "10泡"

# 5) 脚本重载（FFI cdef 二次声明保护）
lua.execute("_PLUGIN_CHUNK2 = assert(load(_PLUGIN_SRC, '@danmaku_scene_switcher.lua'))")
lua.execute("assert(pcall(_PLUGIN_CHUNK2))")
print("[5] 脚本重载(FFI cdef 重复声明保护): OK")

print("\n" + "=" * 60)
print("LuaJIT FFI 全链路测试通过 ✅")
