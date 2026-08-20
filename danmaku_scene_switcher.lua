-- ============================================================
-- 弹幕关键词自动切景插件 v5.4 (Danmaku Scene Switcher)
-- v5.4: 切换全程纯 FFI C 指针（绕开 SWIG userdata），obs_queue_task 投递
--       到 UI 线程异步执行；引用永久持有；移除一切直调/裸线程/定时释放。
-- v5.2: 切换改经官方 obs_queue_task() 转交 OBS 主循环执行（与 obs-websocket
--       等价的安全上下文）；tick 内不再调用任何前端 API；移除 v4.1 裸线程切换。
-- v3: 脚本日志面板实时输出(print) + 实时状态面板(HTML停靠窗口/属性面板状态区/当前场景跟踪)
-- OBS Studio 脚本插件 (Lua)
--
-- 固定场景表（共 11 个，顺序固定）：
--    1. 默认        全局兜底默认画面（默认总视频）
--    2. 白水6m      6米白水视频
--    3. 白水8m      8米白水视频
--    4. 白水10m     10米白水视频
--    5. 白水12m     12米白水视频
--    6. 白水14m     14米白水视频
--    7. 白水16m     16米白水视频
--    8. 泡泡珠10m   10米泡泡珠视频
--    9. 泡泡珠12m   12米泡泡珠视频
--   10. 泡泡珠14m   14米泡泡珠视频
--   11. 泡泡珠16m   16米泡泡珠视频
--
-- 触发规则：
--   白水场景  : 触发词(看/卡/试/展示) + 尺寸(6/8/10/12/14/16)，无泡泡词
--   泡泡珠场景: 触发词 + 尺寸(10/12/14/16) + 泡泡词(泡泡/泡子/珠珠)
--   普通聊天弹幕（无触发词）完全不触发切换，画面停在当前场景。
--
-- 切换后规则（所有白水/泡泡珠场景一致）：
--   3 秒切换延迟 + 180 秒后自动回默认场景 + 锁定期内忽略新命令。
--
-- 监控方式（与桌面 obs 文件夹 Python 原版 fileMonitor.py 一致）：
--   目录默认 D:\program\FlyAiLive\logs，自动跟踪最新的
--   *用户发言记录*.txt（按创建时间挑最新，日志按日滚动自动切换），
--   0.5 秒轮询增量读取新行，只处理挂监控之后新增的弹幕（不回放历史）。
--   文件访问层使用 Windows 宽字符 API（LuaJIT FFI），中文路径可用。
--
-- 安装：OBS 菜单 工具 -> 脚本 -> "+" 添加本文件
-- ============================================================

local SCRIPT_NAME = "弹幕关键词自动切景"

-- ---------------- OBS API 引用 ----------------
-- 真实 OBS 脚本宿主把全部 API 放在 obslua 模块表里;
-- 本地别名保证在真机与测试模拟两种环境下都能运行。
local obs = obslua or {}
local blog_api          = obs.blog or blog
local timer_add_api     = obs.timer_add or timer_add
local timer_remove_api  = obs.timer_remove or timer_remove
local get_scenes_api    = obs.obs_frontend_get_scenes or obs_frontend_get_scenes
local get_scene_name    = obs.obs_source_get_name or obs_source_get_name
local release_scene     = obs.obs_source_release or obs_source_release
local set_scene_api     = obs.obs_frontend_set_current_scene or obs_frontend_set_current_scene
local data_set_d_bool   = obs.obs_data_set_default_bool or obs_data_set_default_bool
local data_set_d_string = obs.obs_data_set_default_string or obs_data_set_default_string
local data_set_d_int    = obs.obs_data_set_default_int or obs_data_set_default_int
local data_get_bool     = obs.obs_data_get_bool or obs_data_get_bool
local data_get_string   = obs.obs_data_get_string or obs_data_get_string
local data_get_int      = obs.obs_data_get_int or obs_data_get_int
local props_create      = obs.obs_properties_create or obs_properties_create
local props_add_bool    = obs.obs_properties_add_bool or obs_properties_add_bool
local props_add_path    = obs.obs_properties_add_path or obs_properties_add_path
local props_add_text    = obs.obs_properties_add_text or obs_properties_add_text
local props_add_int     = obs.obs_properties_add_int or obs_properties_add_int
local props_add_list    = obs.obs_properties_add_list or obs_properties_add_list
local props_add_button  = obs.obs_properties_add_button or obs_properties_add_button
local props_get         = obs.obs_properties_get or obs_properties_get
local prop_list_clear   = obs.obs_property_list_clear or obs_property_list_clear
local prop_list_add     = obs.obs_property_list_add_string or obs_property_list_add_string
local prop_set_modcb    = obs.obs_property_set_modified_callback or obs_property_set_modified_callback
local PATH_DIRECTORY    = obs.PATH_DIRECTORY or 0
local PATH_FILE_SAVE    = obs.PATH_FILE_SAVE or 1
local TEXT_DEFAULT      = obs.TEXT_DEFAULT or 0
local TEXT_MULTILINE    = obs.TEXT_MULTILINE or 1
local COMBO_TYPE_LIST   = obs.COMBO_TYPE_LIST or 0
local COMBO_FMT_STRING  = obs.COMBO_FMT_STRING or 0
-- v3: 实时状态面板所需（全部运行期特性探测，缺失自动降级）
local get_current_scene_api = obs.obs_frontend_get_current_scene or obs_frontend_get_current_scene
local get_preview_scene_api = obs.obs_frontend_get_current_preview_scene or obs_frontend_get_current_preview_scene
local add_event_cb_api      = obs.obs_frontend_add_event_callback or obs_frontend_add_event_callback
local remove_event_cb_api   = obs.obs_frontend_remove_event_callback or obs_frontend_remove_event_callback
local EV_SCENE_CHANGED      = obs.OBS_FRONTEND_EVENT_SCENE_CHANGED or OBS_FRONTEND_EVENT_SCENE_CHANGED
local data_set_string_api   = obs.obs_data_set_string or obs_data_set_string
local prop_set_enabled_api  = obs.obs_property_set_enabled or obs_property_set_enabled
local script_path_api       = obs.script_path or script_path
-- v4: 精确按名获取场景源（避免每次切换遍历全部场景引用再逐个 release）
local get_source_by_name    = obs.obs_get_source_by_name or obs_get_source_by_name

-- ---------------- 固定场景表（顺序固定） ----------------
-- cmd  : 内部命令（"6".."16" / "10泡".."16泡" / "默认"）
-- name : OBS 中实际的场景名（可在设置里改名，默认即下表）
-- kind : "plain"=白水  "bubble"=泡泡珠  "default"=默认
local SCENE_TABLE = {
    { cmd = "默认", name = "默认",      kind = "default" },
    { cmd = "6",    name = "白水6m",    kind = "plain"   },
    { cmd = "8",    name = "白水8m",    kind = "plain"   },
    { cmd = "10",   name = "白水10m",   kind = "plain"   },
    { cmd = "12",   name = "白水12m",   kind = "plain"   },
    { cmd = "14",   name = "白水14m",   kind = "plain"   },
    { cmd = "16",   name = "白水16m",   kind = "plain"   },
    { cmd = "10泡", name = "泡泡珠10m", kind = "bubble"  },
    { cmd = "12泡", name = "泡泡珠12m", kind = "bubble"  },
    { cmd = "14泡", name = "泡泡珠14m", kind = "bubble"  },
    { cmd = "16泡", name = "泡泡珠16m", kind = "bubble"  },
}
local DEFAULT_SCENE_NAME = "默认"

-- 尺寸档位（升序）：白水 6-16，泡泡珠 10-16
local PLAIN_LEVELS  = { 6, 8, 10, 12, 14, 16 }
local BUBBLE_LEVELS = { 10, 12, 14, 16 }

-- ---------------- 全局状态 ----------------
local settings_ref = nil
local timer_running = false

local cfg = {
    enabled         = true,
    monitor_dir     = "D:\\program\\FlyAiLive\\logs",
    file_pattern    = "*用户发言记录*.txt",
    poll_ms         = 500,
    rescan_s        = 5,
    default_scene   = DEFAULT_SCENE_NAME,
    switch_delay_s  = 3,        -- 3 秒切换延迟
    hold_s          = 180,      -- 180 秒后回默认
    lock_on         = true,     -- 切换后锁定（锁定期内忽略新命令）
    trigger_words   = { "看", "卡", "试", "展示" },
    bubble_words    = { "泡泡", "泡子", "珠珠" },
    scene_names     = {},       -- cmd -> 实际场景名（可配置改名）
    record_stats    = true,
    stats_file      = "",
    status_html_on  = true,     -- 生成实时状态面板 HTML（配合浏览器停靠窗口）
    status_html     = "",       -- 面板文件路径（默认在脚本所在目录）
}

-- 运行状态（全局暴露以便测试/调试; OBS 脚本环境隔离不会污染其他脚本）
state = {
    watch_path      = nil,   -- 当前监控文件
    watch_offset    = 0,     -- 已读偏移（字节）
    last_scene_err  = nil,   -- 上次报错时间(限频)
    last_rescan     = 0,     -- os.time()
    pending_switch  = nil,   -- {at=unixtime, cmd=.., content=..}
    hold_until      = nil,   -- 锁定期截止（到期回默认）
    switch_count    = 0,     -- 本次会话切换次数
    last_detect     = "",    -- 上次检测结果描述
    current_scene   = nil,   -- 当前场景名（轮询/事件回调/自身切换记录）
    recent          = {},    -- 最近弹幕环形缓冲 {time=, text=, tag=}
    last_status_push = 0,    -- 上次把状态写入设置项的时间(限频1秒)
    switching        = nil,  -- 防重入标志：set_current_scene 同步派发 SCENE_CHANGED 事件，
                             -- 事件回调此刻再调 frontend API 属于重入，有死锁风险 -> 期间屏蔽
    switched_at      = nil,  -- 上次切换完成时间(os.time) 切换后短暂冷却场景查询
    last_scene_refresh = 0,  -- 上次主动查询当前场景的时间(降频 2s)
}

-- ---------------- 日志 ----------------
local LOG_INFO, LOG_WARNING, LOG_ERROR = 300, 200, 300
-- blog() 只写 OBS 主日志文件；"工具->脚本"窗口底部的【脚本日志】面板只显示 print() 输出。
-- 所以重要日志双写（主日志 + 脚本日志面板）；逐条弹幕明细只写脚本日志面板，避免刷爆主日志。
local function emit(level, msg)
    local full = "[" .. SCRIPT_NAME .. "] " .. msg
    if blog_api then blog_api(level, full) end
    print(os.date("%H:%M:%S ") .. full)
end
local function log(msg)   emit(LOG_INFO, msg) end
local function warn(msg)  emit(LOG_WARNING, msg) end
local function err(msg)   emit(LOG_ERROR, msg) end
-- 逐条弹幕明细（只进脚本日志面板，不写主日志文件）
local function panel(msg) print(os.date("%H:%M:%S ") .. "[" .. SCRIPT_NAME .. "] " .. msg) end

-- ============================================================
-- 一、弹幕解析（行格式对等移植 fileMonitor.py _extract_user_speech）
-- ============================================================

-- 提取用户发言：去掉时间戳/[用户发言]/用户名前缀
-- 注意: Lua 模式按【字节】匹配, 中文冒号是多字节字符, [^：] 会错误排除
-- 汉字的部分字节导致解析失败, 必须用 .-：(UTF-8 自同步性保证字节序列安全)
function danmaku_extract_speech(line)
    if line == nil then return nil end
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line == "" then return nil end

    -- 模式1: 2025-08-29 22:53:09[用户发言]用户名： 内容
    local c = line:match("^%d%d%d%d%-%d%d%-%d%d%s+%d%d:%d%d:%d%d%[用户发言%].-：%s*(.-)$")
    if c then return c end
    -- 模式2: [用户发言]用户名： 内容
    c = line:match("^%[用户发言%].-：%s*(.-)$")
    if c then return c end
    -- 模式3: 22:53:09 用户名： 内容
    c = line:match("^%d%d:%d%d:%d%d%s+.-：%s*(.-)$")
    if c then return c end
    -- 无前缀，返回整行
    return line
end

local function collect_numbers(text)
    local out = {}
    for n in text:gmatch("%d+%.?%d*") do out[#out + 1] = n end
    return out
end

-- ---------------- 中文数字解析（口语 "六米"/"十六米" -> 6/16） ----------------
-- OBS 的 LuaJIT(5.1 语法) 无 utf8 库，按 UTF-8 字节边界切字
local CN_DIGITS = {
    ["一"] = 1, ["二"] = 2, ["三"] = 3, ["四"] = 4, ["五"] = 5,
    ["六"] = 6, ["七"] = 7, ["八"] = 8, ["九"] = 9,
}

local function utf8_chars(s)
    local chars, i, n = {}, 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b >= 0xF0 then len = 4
        elseif b >= 0xE0 then len = 3
        elseif b >= 0xC0 then len = 2
        end
        chars[#chars + 1] = s:sub(i, i + len - 1)
        i = i + len
    end
    return chars
end

-- 计算一个中文数字串的值: 六=6, 十=10, 十六=16, 二十四=24
local function eval_cn_run(run)
    local total, cur = 0, 0
    for _, c in ipairs(run) do
        local d = CN_DIGITS[c]
        if d then
            cur = cur + d
        elseif c == "十" then
            if cur == 0 then cur = 1 end
            total = total + cur * 10
            cur = 0
        else
            return nil
        end
    end
    return total + cur
end

-- 扫描文本中的中文数字串。
-- 优先返回值恰好是有效档位的串（避免"看一下十米"被"一下"的一干扰），
-- 否则返回第一个 >1 的串（"一"=1 不是尺寸，跳过）。
local function find_cn_number(text, levels)
    local chars = utf8_chars(text)
    local runs, first_val = {}, nil
    local i = 1
    while i <= #chars do
        local c = chars[i]
        if CN_DIGITS[c] or c == "十" then
            local run = {}
            while i <= #chars and (CN_DIGITS[chars[i]] or chars[i] == "十") do
                run[#run + 1] = chars[i]
                i = i + 1
            end
            local v = eval_cn_run(run)
            if v and v > 1 then
                if first_val == nil then first_val = v end
                runs[#runs + 1] = v
            end
        else
            i = i + 1
        end
    end
    for _, v in ipairs(runs) do
        for _, lv in ipairs(levels) do
            if v == lv then return v end
        end
    end
    return first_val
end

-- 就近归档：v 落到不大于它的最大档位；低于最小档位取最小档
local function snap_to_level(v, levels)
    for i = #levels, 1, -1 do
        if v >= levels[i] then return levels[i] end
    end
    return levels[1]
end

-- 在文本中查找尺寸（阿拉伯数字优先，兼容中文数字），就近归档到档位
local function find_size_in(text, levels)
    local nums = collect_numbers(text)
    if #nums > 0 then
        local v = tonumber(nums[1])
        if v then return snap_to_level(v, levels) end
    end
    local v = find_cn_number(text, levels)
    if v then return snap_to_level(v, levels) end
    return nil
end

-- 检查文本是否含任一触发词
local function has_trigger_word(content)
    for _, w in ipairs(cfg.trigger_words) do
        if content:find(w, 1, true) then return w end
    end
    return nil
end

-- 检查文本是否含泡泡词
local function has_bubble_word(content)
    for _, w in ipairs(cfg.bubble_words) do
        if content:find(w, 1, true) then return w end
    end
    return nil
end

-- ============================================================
-- 二、意图识别（触发词 + 尺寸 [+ 泡泡词]）-> 命令
-- ============================================================

-- 返回命令字符串（"6".."16" / "10泡".."16泡"）或 nil
-- 规则：
--   1) 必须含触发词，否则 nil（普通聊天弹幕不触发，静默）
--   2) 必须能找到尺寸，否则 nil
--   3) 含泡泡词 -> 泡泡珠场景 "N泡"；不含 -> 白水场景 "N"
function danmaku_extract_cmd(content)
    if content == nil or content == "" then return nil end

    if has_trigger_word(content) == nil then return nil end

    if has_bubble_word(content) then
        local size = find_size_in(content, BUBBLE_LEVELS)
        if size == nil then return nil end
        return tostring(size) .. "泡"
    end

    local size = find_size_in(content, PLAIN_LEVELS)
    if size == nil then return nil end
    return tostring(size)
end

-- ============================================================
-- 三、场景映射（固定表 + 可配置场景名）
-- ============================================================

function build_scene_maps()
    local by_cmd = {}    -- cmd -> 实际场景名
    for _, entry in ipairs(SCENE_TABLE) do
        local custom = cfg.scene_names[entry.cmd]
        by_cmd[entry.cmd] = (custom and custom ~= "") and custom or entry.name
    end
    return by_cmd
end

function resolve_scene(cmd)
    local by_cmd = build_scene_maps()
    return by_cmd[cmd], cmd
end

-- ============================================================
-- 四、切换执行（延迟 / 锁定 / 回默认）
-- ============================================================

-- 前向声明：异步切换函数在 FFI 节赋值（需 ffi/win 可用）
local async_switch = nil

-- v4 重写：不再遍历场景列表（旧版找不到场景时会把已 release 的指针再释放一遍，
-- use-after-free 破坏堆内存 -> OBS 随机卡死/崩溃）。改用按名精确获取场景源，
-- 每个引用只获取一次、只释放一次；目标==当前场景时跳过（避免无谓转场+媒体源重启）。
local function do_switch_scene(scene_name)
    if scene_name == nil or scene_name == "" then return false end

    -- 同场景不重复切换（重复 set 会触发转场并重启 VLC 源，媒体层压力无意义；
    -- current_scene 由 SCENE_CHANGED 事件回调实时跟踪，手动切换也会同步）
    if state.current_scene == scene_name then return true end

    -- 首选：主循环任务异步切换（v5.2 核心修复）
    -- obs_frontend_set_current_scene 内部是 QMetaObject::invokeMethod
    -- (WaitConnection) 阻塞式跨线程调用 -- 在脚本定时器上下文直调会与
    -- UI/图形线程互锁（v3 冻死根因）；v4.1 裸线程调用同样会永久挂起。
    -- v5.2 经 obs_queue_task(OBS_TASK_UI) 异步投递到 UI 线程执行，
    -- 调用方零阻塞 -- 与 obs-websocket 完全等价（实测 22/22 安全）。
    if async_switch then
        local ok, r = pcall(async_switch, scene_name)
        if ok and r then
            state.current_scene = scene_name   -- 乐观更新，事件回调/轮询会校正
            state.switched_at = os.time()
            return true
        end
        if ok and r == nil then
            local now = os.time()
            if not state.last_scene_err or now - state.last_scene_err >= 30 then
                state.last_scene_err = now
                err("OBS 中找不到场景 \"" .. tostring(scene_name)
                    .. "\"！请在插件设置里把【场景名】改成 OBS 里实际的名字。")
            end
            return false
        end
        warn("异步切换异常(回退旧路径): " .. tostring(r))
    end

    -- 兜底：FFI 不可用（非 Windows / 极老 OBS）。
    -- 【绝不直调 set_scene_api！】v3 的冻死根因就是定时器线程直调
    -- obs_frontend_set_current_scene（内部阻塞等待 UI 线程 -> ABBA 死锁）。
    -- 此处仅报告错误并放弃切换 -- 宁可不切，不可冻死直播。
    -- 例外：离线单测显式声明 DANMAKU_TEST_MODE 时放行直调（模拟环境
    -- 单线程 + mock 前端 API，无死锁风险），供 test_plugin.py 验证业务逻辑。
    -- 复刻 v3 兜底行为：遍历场景列表按名取源 -> 直调 set_scene_api(src)。
    if _G.DANMAKU_TEST_MODE and get_scenes_api and set_scene_api then
        local ok_scenes, scenes = pcall(get_scenes_api)
        if ok_scenes and scenes then
            for _, scene in ipairs(scenes) do
                local n = get_scene_name(scene)
                if n == scene_name then
                    local ok, r = pcall(set_scene_api, scene)
                    if ok and r ~= false then
                        state.current_scene = scene_name
                        state.switched_at = os.time()
                        release_scene(scene)
                        return true
                    end
                    warn("测试模式直调失败: " .. tostring(r))
                    return false
                end
            end
        end
        warn("测试模式: 场景列表中找不到 [" .. tostring(scene_name) .. "]")
        return false
    end
    err(string.format(
        "切换引擎不可用(FFI/obs_queue_task 未就绪)，已跳过切换到 [%s]。"
        .. "Windows + OBS 28+ 环境不应出现此错误，请反馈。", tostring(scene_name)))
    return false
end

function execute_switch(cmd, content)
    local scene_name = resolve_scene(cmd)
    if not scene_name then
        warn("未找到命令 [" .. tostring(cmd) .. "] 对应的场景")
        state.last_detect = string.format("✗ %s -> 无对应场景", tostring(cmd))
        return false
    end
    if do_switch_scene(scene_name) then
        state.switch_count = state.switch_count + 1
        state.hold_until = os.time() + cfg.hold_s
        state.last_detect = string.format("✓ %s -> 场景[%s]", tostring(cmd), scene_name)
        log(string.format("场景切换: 命令=%s 场景=%s 锁定=%ds (累计%d次)",
            tostring(cmd), scene_name, cfg.hold_s, state.switch_count))
        if cfg.record_stats then record_switch(content, tostring(cmd), scene_name) end
        return true
    end
    return false
end


-- ============================================================
-- 五、文件访问层（Windows 中文路径兼容）
--   优先级：外部注入(lfs_*, 测试环境) > LuaJIT FFI 宽字符 API(真机 OBS)
--          > io.open/io.popen 兜底(仅 ASCII 路径可靠)
--   说明：Windows ANSI 代码页(GBK)下 io.open 无法打开 UTF-8 中文路径，
--         真机 OBS 的 LuaJIT 通过 FFI 调 CreateFileW/FindFirstFileW 解决。
-- ============================================================

local ffi_ok, ffi_mod = pcall(require, "ffi")
local WIN = nil
if ffi_ok and type(ffi_mod) == "table" and ffi_mod.os == "Windows" then
    -- ffi.cdef 中的 typedef 重复声明会报错（OBS 里点"重新加载脚本"会重跑本文件），
    -- 所以先用 sizeof 探测是否已声明过：已声明则直接复用，未声明才执行 cdef。
    if pcall(ffi_mod.sizeof, "WFINDATA") then
        WIN = ffi_mod
    else
        local cdef_ok = pcall(ffi_mod.cdef, [[
            typedef unsigned long DWORD;
            typedef long LONG;
            typedef struct { DWORD dwLowDateTime; DWORD dwHighDateTime; } WFTIME;
            typedef struct {
                DWORD dwFileAttributes;
                WFTIME ftCreationTime; WFTIME ftLastAccessTime; WFTIME ftLastWriteTime;
                DWORD nFileSizeHigh; DWORD nFileSizeLow;
                DWORD dwReserved0; DWORD dwReserved1;
                wchar_t cFileName[260]; wchar_t cAlternateFileName[14];
            } WFINDATA;
            int MultiByteToWideChar(unsigned int cp, DWORD flags, const char* s, int cb, wchar_t* ws, int cws);
            int WideCharToMultiByte(unsigned int cp, DWORD flags, const wchar_t* ws, int cws, char* s, int cb, const char* def, int* used);
            void* CreateFileW(const wchar_t* name, DWORD access, DWORD share, void* sa, DWORD disp, DWORD flags, void* tmpl);
            int CloseHandle(void* h);
            DWORD SetFilePointer(void* h, LONG low, LONG* high, DWORD method);
            DWORD GetFileSize(void* h, DWORD* high);
            int ReadFile(void* h, void* buf, DWORD n, DWORD* got, void* ov);
            int WriteFile(void* h, const void* buf, DWORD n, DWORD* got, void* ov);
            int GetFileAttributesExW(const wchar_t* name, int info, void* data);
            void* FindFirstFileW(const wchar_t* name, WFINDATA* fd);
            int FindNextFileW(void* h, WFINDATA* fd);
            int FindClose(void* h);
        ]])
        if cdef_ok and pcall(ffi_mod.sizeof, "WFINDATA") then WIN = ffi_mod end
    end
end

local CP_UTF8 = 65001

-- UTF-8 -> UTF-16 (含结尾 NUL)
local function u2w(s)
    if s == nil or WIN == nil then return nil end
    local n = WIN.C.MultiByteToWideChar(CP_UTF8, 0, s, #s + 1, nil, 0)
    if n <= 0 then return nil end
    local ws = WIN.new("wchar_t[?]", n)
    WIN.C.MultiByteToWideChar(CP_UTF8, 0, s, #s + 1, ws, n)
    return ws
end

-- UTF-16 -> UTF-8
local function w2u(ws)
    if ws == nil or WIN == nil then return nil end
    local n = WIN.C.WideCharToMultiByte(CP_UTF8, 0, ws, -1, nil, 0, nil, nil)
    if n <= 0 then return nil end
    local buf = WIN.new("char[?]", n)
    WIN.C.WideCharToMultiByte(CP_UTF8, 0, ws, -1, buf, n, nil, nil)
    return WIN.string(buf)
end

-- FILETIME -> unix 时间
local function ft_unix(ft)
    return (tonumber(ft.dwHighDateTime) * 4294967296.0 + tonumber(ft.dwLowDateTime))
        / 10000000.0 - 11644473600.0
end

local function win_bad_handle(h)
    return h == nil or WIN.cast("long long", h) == -1
end

-- 列目录（返回文件名数组，UTF-8）
local function win_list_names(dir)
    local names = {}
    local ws = u2w(dir .. "/*")
    if ws == nil then return names end
    local fd = WIN.new("WFINDATA")
    local h = WIN.C.FindFirstFileW(ws, fd)
    if win_bad_handle(h) then return names end
    repeat
        local name = w2u(fd.cFileName)
        if name and name ~= "." and name ~= ".." then
            names[#names + 1] = name
        end
    until WIN.C.FindNextFileW(h, fd) == 0
    WIN.C.FindClose(h)
    return names
end

-- 文件属性（创建/修改时间、大小）
local function win_attr(path)
    local ws = u2w(path)
    if ws == nil then return nil end
    local fd = WIN.new("WFINDATA")
    if WIN.C.GetFileAttributesExW(ws, 0, fd) == 0 then return nil end
    return {
        creation     = ft_unix(fd.ftCreationTime),
        modification = ft_unix(fd.ftLastWriteTime),
        size         = tonumber(fd.nFileSizeHigh) * 4294967296.0 + tonumber(fd.nFileSizeLow),
    }
end

local function win_exists(path)
    local ws = u2w(path)
    if ws == nil then return false end
    local fd = WIN.new("WFINDATA")
    return WIN.C.GetFileAttributesExW(ws, 0, fd) ~= 0
end

-- ============================================================
-- v5.4 主循环任务切换器（纯 FFI，绕开 SWIG userdata）
--   【历史事故复盘】
--   v3   : 定时器线程直调 obs_frontend_set_current_scene -> 该 API 内部
--          QMetaObject::invokeMethod(WaitConnection=阻塞) 等待 UI 线程，
--          而定时器跑在图形线程 -> ABBA 死锁，OBS 整体冻死。
--   v4.1 : CreateThread 裸线程调用 -> 同样阻塞等 UI 线程，UI 忙于转场/
--          VLC 激活时线程永久挂起（"线程超5秒未结束"），进程随后崩溃。
--   v5.2/5.3: obs_queue_task(OBS_TASK_UI) 投递正确，但把 SWIG userdata
--          当 C 指针传给任务 -- ffi.cast("void*", userdata) 抛错/错值，
--          async_switch 返回 false 走兜底 -> 回到 v3 死法；多次崩在
--          obs_source_get_ref+0xE (0xc0000005)。
--   【v5.4 方案】全程不碰 SWIG：
--     1) FFI 直接调 C: obs.dll!obs_get_source_by_name(name) -> 真 C 指针
--     2) FFI 调 obs.dll!obs_queue_task(OBS_TASK_UI=0, set_current_scene,
--        source, wait=false) -> ui_task_handler -> QMetaObject Queued-
--        Connection 异步投递到 UI 线程，调用方零阻塞（obs-websocket 同款）
--     3) 引用永久持有（防提前释放 UAF，一次切换泄漏 ~几百字节，可忽略）
--   返回: true=已投递  nil=场景不存在  false=FFI 不可用(走兜底)
-- ============================================================
local thread_switcher = nil   -- {spawn=fn(name)->bool, poll=fn()}

if WIN then
    -- DWORD 已在 FFI 主 cdef 声明；此处声明任务原型与队列/取址 API。
    -- (LuaJIT 对相同签名的重复 cdef 幂等，pcall 兜底防签名漂移)
    local ok_cdef2 = pcall(WIN.cdef, [[
        typedef void* (*TaskProc)(void*);
        typedef void (*QueueProc)(int type, TaskProc task, void* param, bool wait);
        typedef void* (*GetSourceByNameProc)(const char* name);
        void* GetModuleHandleA(const char* name);
        void* GetProcAddress(void* mod, const char* name);
    ]])
    if ok_cdef2 and set_scene_api then
        thread_switcher = {}
        local cached = {} -- C 函数地址缓存(name->cdata)

        -- 从已加载 DLL 取 C 函数地址(绕过 obslua 的 Lua/SWIG 包装层)
        local function cproc(modname, procname)
            local key = modname .. "!" .. procname
            if cached[key] ~= nil then return cached[key] end
            local mod = WIN.C.GetModuleHandleA(modname)
            if mod == nil then return nil end
            local p = WIN.C.GetProcAddress(mod, procname)
            cached[key] = p
            return p
        end

        -- 解析并缓存三个 C 函数（任意一个拿不到则本切换器禁用）
        local function init_procs()
            if thread_switcher.procs then return thread_switcher.procs end
            local setfn  = cproc("obs-frontend-api.dll", "obs_frontend_set_current_scene")
            local queueaddr = cproc("obs.dll", "obs_queue_task")
            local getaddr = cproc("obs.dll", "obs_get_source_by_name")
            if setfn == nil or queueaddr == nil or getaddr == nil then
                return nil
            end
            local ok1, queuef = pcall(WIN.cast, "QueueProc", queueaddr)
            local ok2, getfn  = pcall(WIN.cast, "GetSourceByNameProc", getaddr)
            local ok3, entry  = pcall(WIN.cast, "TaskProc", setfn)
            if not ok1 or not ok2 or not ok3 then return nil end
            thread_switcher.procs = { queuef = queuef, getfn = getfn, entry = entry }
            return thread_switcher.procs
        end

        thread_switcher.spawn = function(scene_name)
            local P = init_procs()
            if P == nil then return false end   -- FFI 路径不可用 -> 走兜底
            -- FFI 直接调 C：按名取场景源 -> 真 C 指针(cdata)，非 SWIG userdata。
            -- 名字转 C 字符串：LuaJIT 会自动把 Lua string 转 const char*
            local source = P.getfn(scene_name)
            if source == nil then return nil end   -- 场景不存在
            -- 任务体 = obs_frontend_set_current_scene C 地址, 参数 = 源 C 指针。
            -- obs_queue_task(type=OBS_TASK_UI(0), ..., wait=false)：
            -- -> ui_task_handler -> QMetaObject::invokeMethod(AutoConnection)
            -- -> 从非UI线程发起 = QueuedConnection，异步投递到 Qt UI 线程
            --    事件循环执行，调用方零阻塞（obs-websocket 同款路径）。
            P.queuef(0, P.entry, source, false)
            -- 【引用安全】getfn 已给源 +1 引用；永久持有不释放，
            -- 杜绝任务执行前引用被提前释放的 UAF（历史崩溃点）。
            state.retained_sources = state.retained_sources or {}
            state.retained_sources[#state.retained_sources + 1] = source
            return true
        end

        -- v5.4: 无收尾工作 -- 引用永久持有，无定时释放，无看门狗。
        thread_switcher.poll = function() end

        async_switch = function(scene_name)
            return thread_switcher.spawn(scene_name)
        end
    end
end

-- 从 offset 起读取新增数据。返回 chunk, new_offset（失败返回 nil）
local function win_read_from(path, offset)
    local ws = u2w(path)
    if ws == nil then return nil end
    local h = WIN.C.CreateFileW(ws, 0x80000000, 7, nil, 3, 0x80, nil)
    if win_bad_handle(h) then return nil end
    local hs = WIN.new("DWORD[1]")
    local low = WIN.C.GetFileSize(h, hs)
    local size = tonumber(hs[0]) * 4294967296.0 + tonumber(low)
    if size < offset then offset = 0 end   -- 文件被截断/轮转
    -- 64 位偏移 seek
    local off = offset % 4294967296.0
    if off >= 2147483648.0 then off = off - 4294967296.0 end
    local ho = WIN.new("LONG[1]")
    ho[0] = math.floor(offset / 4294967296.0)
    WIN.C.SetFilePointer(h, off, ho, 0)
    -- 读取（单次最多 32MB，防止超大文件一次占满内存）
    local chunk, newoff = "", offset
    if size > offset then
        local want = size - offset
        if want > 33554432 then want = 33554432 end
        local buf = WIN.new("char[?]", want)
        local got = WIN.new("DWORD[1]")
        if WIN.C.ReadFile(h, buf, want, got, nil) == 0 then
            WIN.C.CloseHandle(h)
            return nil
        end
        chunk = WIN.string(buf, tonumber(got[0]))
        newoff = offset + tonumber(got[0])
    end
    WIN.C.CloseHandle(h)
    return chunk, newoff
end

-- 统计记录（JSONL 格式）。用宽字符 API 追加写入（中文路径兼容）。
local function stats_write(line)
    if cfg.stats_file == "" then return end
    if WIN then
        local ws = u2w(cfg.stats_file)
        if ws ~= nil then
            local h = WIN.C.CreateFileW(ws, 0x40000000, 7, nil, 4, 0x80, nil) -- GENERIC_WRITE, OPEN_ALWAYS
            if not win_bad_handle(h) then
                WIN.C.SetFilePointer(h, 0, nil, 2)  -- FILE_END 追加
                local data = line .. string.char(10)
                local got = WIN.new("DWORD[1]")
                WIN.C.WriteFile(h, data, #data, got, nil)
                WIN.C.CloseHandle(h)
                return
            end
        end
    end
    local f = io.open(cfg.stats_file, "a")
    if f == nil then
        warn("统计文件无法写入: " .. tostring(cfg.stats_file))
        return
    end
    f:write(line)
    f:write("\n")
    f:close()
end

-- 整文件覆写（状态面板 HTML 用）：优先宽字符 API，回退 io.open
local function write_file_whole(path, data)
    if WIN then
        local ws = u2w(path)
        if ws ~= nil then
            -- GENERIC_WRITE, 共享读写, CREATE_ALWAYS
            local h = WIN.C.CreateFileW(ws, 0x40000000, 7, nil, 2, 0x80, nil)
            if not win_bad_handle(h) then
                local got = WIN.new("DWORD[1]")
                WIN.C.WriteFile(h, data, #data, got, nil)
                WIN.C.CloseHandle(h)
                return true
            end
        end
    end
    local f = io.open(path, "w")
    if f == nil then return false end
    f:write(data)
    f:close()
    return true
end

function record_switch(content, cmd, scene_name)
    local esc = (content or ""):gsub('[%"\\\n\r]', " ")
    stats_write(string.format('{"time":"%s","content":"%s","cmd":"%s","scene":"%s"}',
        os.date("%Y-%m-%d %H:%M:%S"), esc, tostring(cmd), tostring(scene_name)))
end

-- ============================================================
-- 五点五、实时状态：当前场景跟踪 / 最近弹幕 / 状态面板
--   - 当前场景: obs_frontend_get_current_scene（不可用时用预览场景API，再不行用自身切换记录）
--   - 最近弹幕: 环形缓冲 12 条，带判定标签（静默 / → 命令 / 锁定·忽略）
--   - 面板: ① HTML 文件（浏览器停靠窗口每秒自动刷新） ② 脚本属性面板只读状态区
-- ============================================================

-- 读取 OBS 当前场景（运行期特性探测，缺失自动降级）
-- v4: 切换进行中(switching)与刚切换完的瞬间不查询 -- set_current_scene 会同步
-- 派发 SCENE_CHANGED 事件，此刻再调 frontend API 属于重入，有死锁风险。
local function refresh_current_scene()
    if state.switching then return state.current_scene end
    local api = get_current_scene_api or get_preview_scene_api
    if api == nil then return state.current_scene end
    local ok, src = pcall(api)
    if ok and src then
        local n = get_scene_name(src)
        release_scene(src)
        if n and n ~= "" then state.current_scene = n end
    end
    return state.current_scene
end

-- 前端事件回调：场景切换瞬间同步（API 可用才注册）
-- v5.4: SCENE_CHANGED 派发时 UI 线程已完成切换，refresh 只做"查询+记录"
-- （不调用任何会阻塞的前端 API），重入安全；去掉 v4 的 1 秒抑制窗 --
-- 那会漏掉紧随自身的切换事件，导致 current_scene 与真实状态不同步。
function on_frontend_event(event)
    if EV_SCENE_CHANGED and event == EV_SCENE_CHANGED then
        if state.switching then return end
        refresh_current_scene()
    end
end

-- 最近弹幕环形缓冲（新的在前，最多 12 条）
local function push_recent(text, tag)
    table.insert(state.recent, 1, { time = os.date("%H:%M:%S"), text = tostring(text), tag = tostring(tag) })
    if #state.recent > 12 then table.remove(state.recent) end
end

-- 状态快照（HTML 面板与属性面板共用）
local function status_snapshot()
    local now = os.time()
    local scene = tostring(state.current_scene or "未知")
    local mode
    if state.pending_switch then
        mode = string.format("⏳ 待切换 → %s（场景 %s）还有 %d 秒",
            tostring(state.pending_switch.cmd),
            tostring(resolve_scene(state.pending_switch.cmd) or "?"),
            math.max(0, state.pending_switch.at - now))
    elseif state.hold_until and now < state.hold_until then
        mode = string.format("🔒 锁定中，剩余 %d 秒后自动回默认 [%s]",
            state.hold_until - now, tostring(cfg.default_scene))
    else
        mode = "💤 空闲（等待弹幕触发）"
    end
    local watch = "（未找到监控文件，等待重扫...）"
    if state.watch_path then
        watch = state.watch_path:match("[^/\\]+$") or state.watch_path
    end
    return scene, mode, watch
end

local function html_escape(s)
    return tostring(s or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
end

-- 生成状态面板 HTML（浏览器停靠窗口加载，meta 每秒自动刷新）
local function build_status_html()
    local scene, mode, watch = status_snapshot()
    local rows = {}
    if #state.recent == 0 then
        rows[#rows + 1] = '<div class="row"><span class="txt dim">暂无弹幕 —— 挂监控之后的新弹幕会实时显示在这里</span></div>'
    else
        for _, r in ipairs(state.recent) do
            local cls = "dim"
            if r.tag:find("锁定", 1, true) then cls = "lock"
            elseif r.tag:find("→", 1, true) then cls = "hit" end
            rows[#rows + 1] = string.format(
                '<div class="row"><span class="tm">%s</span><span class="tag %s">%s</span><span class="txt">%s</span></div>',
                r.time, cls, html_escape(r.tag), html_escape(r.text))
        end
    end
    local badge = cfg.enabled and "运行中" or "已停用"
    local bcls = cfg.enabled and "on" or "off"
    return table.concat({
        '<!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">',
        '<meta http-equiv="refresh" content="1">',
        '<title>弹幕切景状态面板</title><style>',
        'body{background:#17171c;color:#e8e8ea;font:13px/1.7 "Microsoft YaHei",system-ui,sans-serif;margin:0;padding:10px 12px;}',
        'h1{font-size:15px;margin:0 0 10px;color:#7ec8ff;}',
        '.badge{font-size:11px;padding:1px 8px;border-radius:9px;margin-left:8px;vertical-align:2px;}',
        '.badge.on{background:#1d3a24;color:#7dff9a;} .badge.off{background:#3a1d1d;color:#ff9a9a;}',
        '.grid{display:grid;grid-template-columns:170px 1fr;gap:6px;margin-bottom:10px;}',
        '.card{background:#232329;border-radius:8px;padding:7px 10px;}',
        '.k{font-size:11px;color:#9a9aa5;}.v{font-size:15px;font-weight:600;margin-top:1px;}',
        '.scene{color:#ffd580;}',
        '#dm .row{display:flex;align-items:baseline;padding:3px 0;border-bottom:1px dashed #333;}',
        '.tm{color:#6f6f7a;font-size:11px;min-width:52px;}',
        '.tag{font-size:11px;min-width:92px;display:inline-block;text-align:center;border-radius:4px;padding:0 4px;margin:0 8px;}',
        '.tag.hit{background:#1d3a24;color:#7dff9a;}.tag.lock{background:#3a2a1d;color:#ffb27d;}.tag.dim{background:#26262c;color:#8a8a95;}',
        '.txt{flex:1;word-break:break-all;}.dim{color:#8a8a95;}',
        '.ft{margin-top:10px;font-size:11px;color:#6f6f7a;}',
        '</style></head><body>',
        '<h1>弹幕关键词自动切景 · 实时状态<span class="badge ' .. bcls .. '">' .. badge .. '</span></h1>',
        '<div class="grid">',
        '<div class="card"><div class="k">当前场景</div><div class="v scene">' .. html_escape(scene) .. '</div></div>',
        '<div class="card"><div class="k">切换状态</div><div class="v">' .. html_escape(mode) .. '</div></div>',
        '<div class="card"><div class="k">累计切换</div><div class="v">' .. tostring(state.switch_count) .. ' 次</div></div>',
        '<div class="card"><div class="k">监控文件</div><div class="v" style="font-size:12px;">' .. html_escape(watch) .. '</div></div>',
        '</div><div class="card" id="dm"><div class="k" style="margin-bottom:4px;">最近弹幕（新→旧）</div>',
        table.concat(rows),
        '</div>',
        '<div class="ft">最近识别: ' .. html_escape(state.last_detect) .. ' · 更新于 ' .. os.date("%H:%M:%S") .. ' · 本面板每秒自动刷新</div>',
        '</body></html>',
    })
end

-- 状态面板 HTML 落盘（内容有变化才写，避免无谓磁盘 IO）
local last_status_html = nil
local function write_status_html()
    if not cfg.status_html_on or cfg.status_html == "" then return end
    local html = build_status_html()
    if html == last_status_html then return end
    last_status_html = html
    write_file_whole(cfg.status_html, html)
end

-- 把状态写入设置项（属性面板只读展示；点"刷新上方状态"按钮后随面板刷新显示）
local function update_status_settings()
    if settings_ref == nil or data_set_string_api == nil then return end
    local scene, mode, watch = status_snapshot()
    local lines = {}
    for i = 1, math.min(5, #state.recent) do
        local r = state.recent[i]
        lines[#lines + 1] = string.format("%s %s %s", r.time, r.tag, r.text)
    end
    local url = "（未启用）"
    if cfg.status_html_on and cfg.status_html ~= "" then
        url = "file:///" .. cfg.status_html:gsub("\\", "/")
    end
    data_set_string_api(settings_ref, "status_scene", scene)
    data_set_string_api(settings_ref, "status_state", mode)
    data_set_string_api(settings_ref, "status_file", watch)
    data_set_string_api(settings_ref, "status_danmaku",
        #lines > 0 and table.concat(lines, "\n") or "暂无")
    data_set_string_api(settings_ref, "status_html_url", url)
end

-- 前端事件回调注册（API 可用才注册；卸载/重载时反注册，防止悬空引用）
local event_cb_registered = false
local function register_event_callback()
    if add_event_cb_api == nil or event_cb_registered then return end
    if pcall(add_event_cb_api, on_frontend_event) then
        event_cb_registered = true
    end
end
local function unregister_event_callback()
    if event_cb_registered and remove_event_cb_api then
        pcall(remove_event_cb_api, on_frontend_event)
    end
    event_cb_registered = false
end

-- ---------------- 可注入的文件访问接口 ----------------
-- 测试环境由宿主(Python)注入；真机 OBS 使用上方 FFI 实现；
-- 均不可用时退化为 io.open/io.popen（仅 ASCII 路径可靠）。

-- 目录迭代器（与 lfs.dir 协议一致）
if lfs_dir == nil then
    if WIN then
        lfs_dir = function(path)
            local names = win_list_names(path)
            local i = 0
            return function()
                i = i + 1
                return names[i]
            end
        end
    else
        lfs_dir = function(path)
            local i, t, popen = 0, {}, io.popen
            local p = popen and popen('dir /b /a-d "' .. path .. '" 2>nul', "r")
            if p == nil then
                return function()
                    i = i + 1
                    return t[i]
                end
            end
            for line in p:lines() do
                i = i + 1
                t[i] = line
            end
            p:close()
            local j = 0
            return function()
                j = j + 1
                return t[j]
            end
        end
    end
end

-- 文件属性：{creation=.., modification=.., size=..} 或 nil
if lfs_attr == nil then
    if WIN then
        lfs_attr = win_attr
    else
        lfs_attr = function(path)
            local popen = io.popen
            if popen == nil then return nil end
            local p = popen('dir "' .. path .. '" 2>nul | findstr /r ".*"', "r")
            if p == nil then return nil end
            local mtime_line
            for line in p:lines() do mtime_line = line end
            p:close()
            if mtime_line == nil then return nil end
            -- 解析 dir 输出的日期列无跨平台把握，退化为仅存在性
            return { modification = nil, creation = nil, exists = true, line = mtime_line }
        end
    end
end

-- 增量读取：chunk, new_offset 或 nil
if lfs_read_from == nil then
    if WIN then
        lfs_read_from = win_read_from
    else
        lfs_read_from = function(path, offset)
            local f = io.open(path, "rb")
            if f == nil then return nil end
            local size = f:seek("end")
            if size == nil then f:close() return nil end
            if size < offset then offset = 0 end
            f:seek("set", offset)
            local data = f:read(size - offset)
            f:close()
            return data, size
        end
    end
end

-- 文件是否存在
if lfs_exists == nil then
    if WIN then
        lfs_exists = win_exists
    else
        lfs_exists = function(path)
            local f = io.open(path, "rb")
            if f then f:close() return true end
            return false
        end
    end
end

-- ---------------- 日志文件发现（对等移植 find_latest_user_speech_log） ----------------
-- 与 Python 原版一致：按创建时间挑最新的 *用户发言记录*.txt
local function find_latest_log()
    if cfg.monitor_dir == "" then return nil end
    local best, best_ct = nil, -1
    local ok, err_msg = pcall(function()
        for fname in lfs_dir(cfg.monitor_dir) do
            -- 简单通配匹配: *用户发言记录*.txt
            local pat = "^" .. cfg.file_pattern:gsub("%.", "%%."):gsub("%*", ".*") .. "$"
            if fname:match(pat) then
                local path = cfg.monitor_dir .. "/" .. fname
                local attr = lfs_attr(path)
                if attr then
                    local ct = attr.creation or attr.modification or 0
                    if ct > best_ct then best, best_ct = path, ct end
                end
            end
        end
    end)
    if not ok then warn("扫描目录失败: " .. tostring(err_msg)) end
    return best
end

local function attach_file(path, from_start)
    state.watch_path = path
    state.watch_offset = 0
    if from_start then
        -- 日志滚动切换：新文件里都是挂监控之后产生的弹幕，从头读，不丢切换窗口期内容
        log("切换监控文件(从头读): " .. path)
        return
    end
    local attr = lfs_attr(path)
    if attr and attr.size then
        state.watch_offset = attr.size
    else
        local chunk, size = lfs_read_from(path, 0)
        if chunk then state.watch_offset = size end
    end
    log("开始监控文件(跳过历史): " .. path)
end

-- 读取文件新增行（增量，按字节偏移）
-- 只消费到最后一个完整换行符：写入一半的行（还没换行符）留在缓冲区下轮再读，
-- 避免把半行当整行解析导致内容截断。
local function read_new_lines(path, offset)
    local chunk, newoff = lfs_read_from(path, offset)
    if chunk == nil then return nil, offset end
    local lines = {}
    -- 找到最后一个换行符的位置，只处理其前的完整行；
    -- 没有换行符（半行写入中）则本轮不消费，偏移不动，下轮再读。
    -- 基数用 newoff-#chunk（lfs_read_from 截断/轮转时可能已回退到 0 起读）
    local last_nl = chunk:match(".*()\n") or 0
    if last_nl == 0 then return lines, offset end
    local base = newoff - #chunk
    local complete = chunk:sub(1, last_nl)
    for line in (complete .. "\n"):gmatch("(.-)\r?\n") do
        if line ~= "" then lines[#lines + 1] = line end
    end
    return lines, base + last_nl
end

-- ============================================================
-- 六、主循环（单定时器驱动：轮询/延迟/锁定到期）
-- ============================================================

function on_danmaku_line(line)
    local content = danmaku_extract_speech(line)
    if content == nil then return end
    local cmd = danmaku_extract_cmd(content)
    local tag
    if cmd == nil then
        tag = "静默"
        state.last_detect = "- " .. content:sub(1, 40)
    elseif cfg.lock_on and state.hold_until and os.time() < state.hold_until then
        tag = "锁定·忽略 → " .. cmd
        state.last_detect = string.format("⏳ 锁定中剩余%ds，忽略 %s",
            state.hold_until - os.time(), cmd)
    else
        tag = "→ " .. cmd
        state.last_detect = "▶ 检测 " .. content:sub(1, 30) .. " -> " .. cmd
    end

    -- 实时状态：最近弹幕缓冲 + 脚本日志面板逐条输出
    push_recent(content, tag)
    panel(tag .. "丨" .. content:sub(1, 60))

    if cmd == nil then return end
    if cfg.lock_on and state.hold_until and os.time() < state.hold_until then return end

    -- 延迟切换（延迟窗口内新请求覆盖旧定时）
    state.pending_switch = {
        at = os.time() + cfg.switch_delay_s,
        cmd = cmd,
        content = content,
    }
    if cfg.switch_delay_s > 0 then
        log(string.format("检测到 [%s] -> %s，%d秒后切换", content:sub(1, 40), cmd, cfg.switch_delay_s))
    end
end

-- 前向声明：plugin_tick 定义在 impl 之前，必须先声明 local 变量，
-- 否则函数体里引用到的是全局名(nil)
local plugin_tick_impl

function plugin_tick()
    if not cfg.enabled then return end
    -- v4: 整体异常保护 -- 单次 tick 出错只记日志，绝不打断定时器链
    local ok, e = pcall(plugin_tick_impl)
    if not ok then
        err("tick 异常(已忽略): " .. tostring(e))
    end
end

plugin_tick_impl = function()
    if not cfg.enabled then return end
    local now = os.time()

    -- 0) 收尾上一发异步切换(释放源引用/关线程句柄,5s看门狗)
    if thread_switcher then thread_switcher.poll() end

    -- 1) 到期的延迟切换
    if state.pending_switch and now >= state.pending_switch.at then
        local ps = state.pending_switch
        state.pending_switch = nil
        execute_switch(ps.cmd, ps.content)
    end

    -- 2) 锁定期到期 -> 回默认场景
    if state.hold_until and now >= state.hold_until then
        state.hold_until = nil
        local target = cfg.default_scene
        if target == nil or target == "" then target = DEFAULT_SCENE_NAME end
        if do_switch_scene(target) then
            log("已自动返回默认场景: " .. target)
            state.last_detect = "⌂ 已回默认[" .. target .. "]"
        end
    end

    -- 3) 定期重扫目录（日志按日滚动，按创建时间挑最新；间隔默认 5s，
    --    滚动窗口期内漏掉的弹幕在切到新文件后从头读补回）
    if state.watch_path == nil or (cfg.rescan_s > 0 and now - state.last_rescan >= cfg.rescan_s) then
        state.last_rescan = now
        local latest = find_latest_log()
        if latest and latest ~= state.watch_path then
            local is_rollover = (state.watch_path ~= nil)
            if is_rollover then
                log("日志已滚动: " .. tostring(state.watch_path) .. " -> " .. latest)
            end
            attach_file(latest, is_rollover)
        end
    end

    -- 4) 增量读取新弹幕
    if state.watch_path then
        local lines, newoff = read_new_lines(state.watch_path, state.watch_offset)
        if lines then
            state.watch_offset = newoff
            for _, line in ipairs(lines) do
                on_danmaku_line(line)
            end
        else
            -- 读取失败：文件消失（被删除/滚动）则重新扫描
            if not lfs_exists(state.watch_path) then
                state.watch_path = nil
                state.watch_offset = 0
                warn("监控文件已删除，重新扫描目录...")
            end
        end
    end

    -- 5) 实时状态：同步当前场景(降频2s，事件回调已实时跟踪) + 刷新状态面板 HTML
    if now - (state.last_scene_refresh or 0) >= 2 then
        state.last_scene_refresh = now
        refresh_current_scene()
    end
    write_status_html()
    if now - (state.last_status_push or 0) >= 1 then
        state.last_status_push = now
        update_status_settings()
    end
end

-- ============================================================
-- 七、OBS 脚本接口
-- ============================================================

function script_description()
    return [[<b>弹幕关键词自动切景 v3</b><br/>
监控直播伴侣"用户发言记录"日志（默认目录 D:\program\FlyAiLive\logs）。<br/><br/>
弹幕含<b>触发词</b>(看/卡/试/展示)+<b>尺寸</b>(6~16)时切对应<b>白水</b>场景；
再含<b>泡泡词</b>(泡泡/泡子/珠珠)时切对应<b>泡泡珠</b>场景(10~16)。<br/>
切换延迟3秒，切换后锁定180秒（期内忽略新命令），到期自动回默认场景。<br/>
普通聊天弹幕完全不触发切换（静默状态画面不动）。<br/><br/>
<b>实时状态</b>：① 工具->脚本 窗口底部的"脚本日志"逐条显示弹幕与判定；
② 本页顶部状态区（点"🔄 刷新上方状态"更新）；
③ HTML 常驻面板 —— 保持"生成实时状态面板HTML"勾选，在 OBS 菜单
视图->停靠窗口->自定义浏览器停靠窗口 中新建停靠窗，URL 填下方
"实时面板URL"显示的 file:/// 地址，即得每秒自动刷新的状态面板
（当前场景/待切换与锁定倒计时/最近弹幕）。<br/><br/>
固定场景：默认 / 白水6m~16m / 泡泡珠10m~16m（场景名可在下方按 OBS 实际名称修改）。]]
end

function script_defaults(settings)
    data_set_d_bool(settings, "enabled", true)
    data_set_d_string(settings, "monitor_dir", "D:\\program\\FlyAiLive\\logs")
    data_set_d_string(settings, "file_pattern", "*用户发言记录*.txt")
    data_set_d_int(settings, "poll_ms", 500)
    data_set_d_int(settings, "rescan_s", 5)
    data_set_d_int(settings, "switch_delay_s", 3)
    data_set_d_int(settings, "hold_s", 180)
    data_set_d_bool(settings, "lock_on", true)
    data_set_d_string(settings, "trigger_words", "看,卡,试,展示")
    data_set_d_string(settings, "bubble_words", "泡泡,泡子,珠珠")
    data_set_d_bool(settings, "record_stats", true)
    data_set_d_bool(settings, "status_html_on", true)
    data_set_d_string(settings, "status_html", "")
    -- 固定场景名（默认与 OBS 场景名一致，可改）
    data_set_d_string(settings, "scene_default", "默认")
    data_set_d_string(settings, "scene_w6",  "6")
    data_set_d_string(settings, "scene_w8",  "8")
    data_set_d_string(settings, "scene_w10", "10")
    data_set_d_string(settings, "scene_w12", "12")
    data_set_d_string(settings, "scene_w14", "14")
    data_set_d_string(settings, "scene_w16", "16")
    data_set_d_string(settings, "scene_b10", "10泡")
    data_set_d_string(settings, "scene_b12", "12泡")
    data_set_d_string(settings, "scene_b14", "14泡")
    data_set_d_string(settings, "scene_b16", "16泡")
end

local function refresh_default_scene_list(props, _)
    local p = props_get(props, "default_scene")
    prop_list_clear(p)
    prop_list_add(p, "(使用场景名: 默认)", "")
    local scenes = get_scenes_api()
    if scenes then
        for _, scene in ipairs(scenes) do
            prop_list_add(p, get_scene_name(scene), get_scene_name(scene))
            release_scene(scene)
        end
    end
    return true
end

function script_properties()
    local props = props_create()

    -- ===== 实时状态区（只读显示；点"刷新"按钮更新；HTML面板自动每秒刷新） =====
    local function readonly(p)
        if prop_set_enabled_api then prop_set_enabled_api(p, false) end
        return p
    end
    readonly(props_add_text(props, "status_scene", "📍 当前场景", TEXT_DEFAULT))
    readonly(props_add_text(props, "status_state", "⏱ 切换状态(待切换/锁定倒计时/空闲)", TEXT_DEFAULT))
    props_add_button(props, "btn_refresh_status", "🔄 刷新上方状态", function()
        update_status_settings()
        return true
    end)
    readonly(props_add_text(props, "status_file", "📄 监控文件", TEXT_DEFAULT))
    readonly(props_add_text(props, "status_danmaku", "💬 最近弹幕(新→旧, 含判定)", TEXT_MULTILINE))
    readonly(props_add_text(props, "status_html_url", "🖥 实时面板URL(自定义浏览器停靠窗口填此地址)", TEXT_DEFAULT))
    props_add_bool(props, "status_html_on", "生成实时状态面板HTML(每秒刷新)")
    props_add_path(props, "status_html", "状态面板HTML文件路径", PATH_FILE_SAVE, "HTML (*.html)|*.html", nil)

    props_add_bool(props, "enabled", "启用插件")
    props_add_path(props, "monitor_dir", "弹幕日志目录(默认 D:/program/FlyAiLive/logs)",
        PATH_DIRECTORY, nil, nil)
    props_add_text(props, "file_pattern", "文件名通配符", TEXT_DEFAULT)
    props_add_path(props, "stats_file", "统计记录文件(JSONL)",
        PATH_FILE_SAVE, "JSONL (*.jsonl)|*.jsonl", nil)

    local p = props_add_list(props, "default_scene", "默认场景(锁定期满后返回)",
        COMBO_TYPE_LIST, COMBO_FMT_STRING)
    prop_set_modcb(p, refresh_default_scene_list)

    props_add_int(props, "switch_delay_s", "切换延迟(秒)", 0, 600, 1)
    props_add_int(props, "hold_s", "锁定保持时间(秒, 到期回默认)", 5, 3600, 5)
    props_add_bool(props, "lock_on", "锁定期内忽略新弹幕命令")
    props_add_int(props, "poll_ms", "轮询间隔(毫秒)", 100, 5000, 100)
    props_add_int(props, "rescan_s", "目录重扫间隔(秒,防日志滚动漏跟)", 1, 86400, 1)
    props_add_text(props, "trigger_words", "触发词(逗号分隔)", TEXT_DEFAULT)
    props_add_text(props, "bubble_words", "泡泡词(逗号分隔)", TEXT_DEFAULT)

    props_add_text(props, "scene_default", "场景名: 默认", TEXT_DEFAULT)
    props_add_text(props, "scene_w6",  "场景名(白水6米)", TEXT_DEFAULT)
    props_add_text(props, "scene_w8",  "场景名(白水8米)", TEXT_DEFAULT)
    props_add_text(props, "scene_w10", "场景名(白水10米)", TEXT_DEFAULT)
    props_add_text(props, "scene_w12", "场景名(白水12米)", TEXT_DEFAULT)
    props_add_text(props, "scene_w14", "场景名(白水14米)", TEXT_DEFAULT)
    props_add_text(props, "scene_w16", "场景名(白水16米)", TEXT_DEFAULT)
    props_add_text(props, "scene_b10", "场景名(泡泡珠10米)", TEXT_DEFAULT)
    props_add_text(props, "scene_b12", "场景名(泡泡珠12米)", TEXT_DEFAULT)
    props_add_text(props, "scene_b14", "场景名(泡泡珠14米)", TEXT_DEFAULT)
    props_add_text(props, "scene_b16", "场景名(泡泡珠16米)", TEXT_DEFAULT)

    props_add_button(props, "btn_test", "▶ 测试切换(用下面输入的命令)",
        function()
            local cmd = data_get_string(settings_ref, "test_cmd")
            if cmd and cmd ~= "" then
                state.pending_switch = { at = 0, cmd = cmd, content = "[手动测试]" }
                plugin_tick()
            end
            return false
        end)
    props_add_text(props, "test_cmd", "测试命令(6/8/10/12/14/16/10泡/12泡/14泡/16泡)", TEXT_DEFAULT)

    props_add_button(props, "btn_reload", "↻ 重新扫描日志目录",
        function()
            state.watch_path = nil
            state.watch_offset = 0
            state.last_rescan = 0
            plugin_tick()
            return false
        end)

    props_add_button(props, "btn_home", "⌂ 立即回到默认场景(并解除锁定)",
        function()
            state.pending_switch = nil
            state.hold_until = nil
            local target = cfg.default_scene
            if target == nil or target == "" then target = DEFAULT_SCENE_NAME end
            if do_switch_scene(target) then
                log("手动返回默认场景: " .. target)
            end
            return false
        end)

    return props
end

local function parse_word_list(s)
    local out = {}
    for w in (s or ""):gmatch("[^,，%s]+") do out[#out + 1] = w end
    return out
end

function script_update(settings)
    settings_ref = settings
    cfg.enabled        = data_get_bool(settings, "enabled")
    cfg.monitor_dir    = (data_get_string(settings, "monitor_dir") or ""):gsub("\\+$", ""):gsub("/+$", "")
    cfg.file_pattern   = data_get_string(settings, "file_pattern")
    cfg.poll_ms        = data_get_int(settings, "poll_ms")
    cfg.rescan_s       = data_get_int(settings, "rescan_s")
    cfg.default_scene  = data_get_string(settings, "default_scene")
    if cfg.default_scene == nil or cfg.default_scene == "" then
        cfg.default_scene = DEFAULT_SCENE_NAME
    end
    cfg.switch_delay_s = data_get_int(settings, "switch_delay_s")
    cfg.hold_s         = data_get_int(settings, "hold_s")
    cfg.lock_on        = data_get_bool(settings, "lock_on")
    cfg.trigger_words  = parse_word_list(data_get_string(settings, "trigger_words"))
    cfg.bubble_words   = parse_word_list(data_get_string(settings, "bubble_words"))
    cfg.scene_names    = {
        ["默认"] = data_get_string(settings, "scene_default"),
        ["6"]    = data_get_string(settings, "scene_w6"),
        ["8"]    = data_get_string(settings, "scene_w8"),
        ["10"]   = data_get_string(settings, "scene_w10"),
        ["12"]   = data_get_string(settings, "scene_w12"),
        ["14"]   = data_get_string(settings, "scene_w14"),
        ["16"]   = data_get_string(settings, "scene_w16"),
        ["10泡"] = data_get_string(settings, "scene_b10"),
        ["12泡"] = data_get_string(settings, "scene_b12"),
        ["14泡"] = data_get_string(settings, "scene_b14"),
        ["16泡"] = data_get_string(settings, "scene_b16"),
    }
    cfg.record_stats   = data_get_bool(settings, "record_stats")
    cfg.stats_file     = data_get_string(settings, "stats_file")
    cfg.status_html_on = data_get_bool(settings, "status_html_on")
    if cfg.status_html_on == nil then cfg.status_html_on = true end
    local sh = data_get_string(settings, "status_html")
    if (sh == nil or sh == "") and script_path_api then
        local ok, dir = pcall(script_path_api)
        if ok and dir and dir ~= "" then
            if dir:sub(-1) ~= "/" and dir:sub(-1) ~= "\\" then dir = dir .. "/" end
            sh = dir .. "danmaku_status.html"
        end
    end
    cfg.status_html = sh or ""

    state.watch_path = nil
    state.watch_offset = 0
    state.last_rescan = 0
    if timer_running then timer_remove_api(plugin_tick) end
    if cfg.enabled then
        timer_add_api(plugin_tick, cfg.poll_ms)
        timer_running = true
        register_event_callback()
        refresh_current_scene()
        log(string.format("插件已启用: 目录=%s 模式=%s 延迟=%ds 锁定=%ds 默认=%s%s",
            cfg.monitor_dir, cfg.file_pattern, cfg.switch_delay_s, cfg.hold_s, cfg.default_scene,
            WIN and " [FFI宽字符IO]" or ""))
    else
        timer_running = false
        log("插件已停用")
        update_status_settings()
        write_status_html()
    end
end

function script_load(settings)
    settings_ref = settings
    -- 前端 API 需要前端加载完成；脚本在工具加载时已可用
    register_event_callback()
    refresh_current_scene()
end

function script_unload()
    if timer_running then timer_remove_api(plugin_tick) end
    unregister_event_callback()
end

function script_save(settings)
    -- no-op
end
