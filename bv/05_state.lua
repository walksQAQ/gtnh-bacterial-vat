-- 全局状态
--=============================================================================
local CFG_PATH = "/home/BacterialVat.cfg"
local RESERVE_PER = 1001            -- 半满时配方产出倍率上限
local VERSION = "v2.14-gui"

local S = {
  -- 业务参数
  target_pct   = 50.0,
  recipe_out   = 4,
  interval     = 15,
  ui_period    = 1,        -- 界面刷新间隔（秒），调大能减轻屏幕刷新负担
  reserve_mode = "auto",       -- auto：按实测跳变；manual：配方产出 × 1001
  threshold_mode = "target",   -- target：只在超过目标线时转；reserve：目标线 − 预留
  interval_mode = "manual",    -- manual：手动/单台设置；host：跟主机上报的配方时间
  trigger_mode = "timer",      -- timer：按固定间隔；machine：机器运行时才转
  starget      = nil,          -- 设置页的「目标机器」：nil = 全部机器
  default_net_limit = nil,     -- 全体的网络存量上限（单台可覆盖）
  topup        = false,        -- 补液：AE → 输出仓，把偏低的缸补回阈值
  now          = 0,            -- 主循环的当前时刻（补液日志用）
  groupOff     = {},           -- 按流体分组关掉的组（true = 停了）
  running      = true,
  rsPorts      = {},           -- 所有红石 I/O 端口 { {addr, proxy, on}, ... }
  rsGroupSel   = 1,             -- 红石设置页当前选中的分组
  rsGroupTop   = 1,
  groupPort    = {},           -- 分组 -> 红石端口地址（该组专用开关）
  applied      = nil,

  -- 设备
  transposers = {},
  machines    = {},
  machineAddr = {},
  logs        = {},
  totals      = { last = 0, sum = 0, ticks = 0 },

  -- 机器页 / 主机数据用
  machineLines = {},
  machineStarts = {},
  machineRev   = 0,        -- 每次 refreshMachines 自增，用来触发重绘
  epoch        = 0,        -- 整屏重画时自增，行级缓存靠它作废

  -- ME 网络（通过 ME 接口的 OC 组件读；可能有好几块，分属不同 AE 网络）
  networks    = {},        -- { { addr, kind, x, y, z }, ... }
  net         = {},        -- addr -> { amounts, total, power, max, at }
  mtop         = 1,
  msel         = 1,
  unmanaged    = {},     -- [address] = true 表示这台不归本程序开关

  -- 界面
  lang   = "zh",
  page   = "overview",
  sel    = 1,
  top    = 1,
  sfield = 1,
  edit   = nil,
  tparams = {},            -- [转运器 addr] = { recipe_out = n, interval = n } 单台覆盖
  bind   = {},             -- [转运器 addr] = 主机 addr
  locked = {},             -- [主机 addr] = true：绑定锁定，禁止 ←/→ 与自动绑定
  machineCoords = {},      -- [主机 addr] = { x, y, z }
  machineCache = {},       -- [主机 addr] = { lines = {...}, at = 时间 }
  dirty  = true,
  loop   = true,
}

--=============================================================================
-- 文案
--=============================================================================
local DICT = {
  zh = {
    app_title    = "培养缸总控",
    tab_overview = "总览",
    tab_machines = "机器",
    tab_settings = "设置",
    tab_redstone = "红石组",
    tab_help     = "帮助",
    hint_tabs    = "1-5 切页 · X 返回 · Q 退出",
    hint_tabs_redstone = "1-9 绑端口 · 0 跟随全局 · [ ] 翻页 · X 返回 · Q 退出",
    rs_page_title = "分组红石端口",
    rs_page_global = "全局端口",
    rs_page_none = "未连接",
    rs_page_follow = "跟随全局",
    rs_page_missing = "已分配端口未连接",
    rs_page_no_groups = "没有可配置的分组",
    rs_page_no_ports = "未检测到红石 I/O 端口",
    rs_page_ports = "端口地址（共 %d 个，R1..Rn 按地址排序）",
    rs_page_ports_short = "端口 %d 个:",
    rs_page_ports_more = "… 还有 %d 个端口",
    rs_page_use_global = "全局",
    rs_page_use_free = "空闲",
    rs_page_note = "红石口只读输入；机器启停靠 gt_machine 适配器 setWorkAllowed，端口本身不输出红石",
    rs_page_hint = "↑↓ 选组 · ←→ 换端口 · 数字键 1-9 直接绑 RN · 0 跟随全局",
    log_group_port_set = "红石组 %s → R%d %s",
    log_group_port_follow = "红石组 %s → 跟随全局",
    log_group_port_missing = "没有 R%d 端口（一共 %d 个）",

    p_control    = "控制面板",
    p_vats       = "输出仓列表",
    p_machines   = "机器信息",
    p_detail     = "选中详情",
    p_machine    = "主机数据",
    mach_unbound = "未绑定",
    mach_linked  = "→",
    mach_bind_hint = "未绑定主机：到「机器」页选培养缸，←/→ 手动绑（机器页有坐标，方便对上号）",
    p_log        = "运行日志",

    lbl_state    = "状态",
    lbl_redstone = "红石",
    lbl_target   = "目标",
    lbl_interval = "间隔",
    lbl_reserve  = "预留",
    reserve_host = "主机",
    lbl_total    = "累计",

    st_run       = "运行中",
    st_pause     = "已暂停",
    st_rs        = "红石无信号",
    rs_on        = "有信号",
    rs_off       = "无信号",
    rs_none      = "未连接",
    rs_no_adapter = "仅转运",

    btn_pause    = "暂停转运",
    btn_resume   = "继续转运",
    btn_move     = "立即转运",
    btn_rescan   = "重扫设备",
    btn_clear    = "清空日志",
    btn_quit     = "退出程序",

    hdr_no       = "序",
    hdr_addr     = "转运器",
    hdr_fluid    = "流体",
    group_unknown = "未识别",
    group_empty  = "这个分组里没有转运器了，按 F 切回全部",
    log_group    = "分组筛选：%s（%d 台）",
    log_group_all = "分组筛选：全部",
    log_group_apply = "已把选中那台的参数套用到「%s」组的 %d 台",
    log_group_nothing = "选中那台没有单独参数（都在跟随默认），没有可套用的",
    log_apply_all  = "已把选中那台的参数套用到全部 %d 台",
    log_apply_no_target = "先在「目标机器」里选一台作为来源（←/→），再按 G",
    log_group_off  = "分组「%s」已关闭：不转运，绑定的机器也停",
    log_group_on   = "分组「%s」已开启",
    group_off_tag  = "[关]",
    set_interval_mode = "检测间隔来源",
    set_trigger_mode = "转运触发方式",
    interval_manual = "手动 / 单台设置",
    interval_host   = "跟随主机配方时间",
    trigger_timer   = "固定间隔",
    trigger_machine = "跟随机器运行",
    trigger_machine_short = "跟随",
    set_topup       = "AE 补液（补到阈值）",
    topup_on        = "开启",
    topup_off       = "关闭",
    log_topup       = "%s 从 AE 补了 %s L（现在 %s L）",
    log_net_ambiguous = "%s 对不上是哪块 ME 接口，先按第一个网络算",
    log_manual_fill = "%s 像是手动倒进去 %s L，先保持在这个液位（%s L）",
    det_hold     = "保持",
    hdr_bar      = "输出仓液位",
    hdr_bar_short = "液位",
    hdr_pct      = "占比",
    hdr_amt      = "存量/容量",
    hdr_thr      = "阈值",
    hdr_last     = "本次",

    det_fluid    = "流体",
    det_cap      = "容量",
    det_thr      = "阈值",
    det_amt      = "存量",
    det_side     = "方向",
    det_last     = "上次",
    det_jump     = "实测",
    det_network  = "网络",
    det_net_limit = "上限",
    stall_tag    = "仓满·已停机",
    net_full_tag = "网络到上限·已停机",
    lbl_production = "产量",
    lbl_expected   = "预期",
    lbl_scanner    = "扫描仪",
    det_none     = "列表为空：把转运器贴在输出仓与 ME 二合一接口之间，再按 R 重扫",

    empty_hint   = "没有检测到转运器，点「重扫设备」或按 R。",
    learn_none   = "学习中",
    mach_hint    = "[R] 刷新 · ↑↓ 选择 · ←→ 绑定 · K 锁定 · 回车 接管 · E 导出",
    mach_none    = "没有检测到 gt_machine：把适配器贴在培养缸主机上，再接进 OC 网络",
    mach_nosensor = "(这台机器没有 getSensorInformation)",

    set_head     = "参数设置",
    set_target   = "目标半满 (%)",
    set_recipe   = "默认配方产出 (L)",
    set_reserve  = "预留方式",
    set_threshold = "阈值口径",
    thr_target   = "超过目标线才转",
    thr_reserve  = "目标线 − 预留（提前一批）",
    reserve_auto = "自动（按实测跳变）",
    reserve_manual = "手动（配方产出×1001）",
    set_interval = "默认检测间隔 (s)",
    set_recipe_tp   = "本台配方产出",
    set_interval_tp = "本台检测间隔",
    set_net_limit_tp = "本台上限",
    set_recipe_all  = "配方产出（全体）",
    set_interval_all = "检测间隔（全体）",
    set_net_limit_all = "网络上限（全体）",
    set_net_limit   = "网络存量上限",
    set_target_machine = "目标机器",
    target_all      = "全部机器（默认值）",
    no_transposer   = "没有转运器",
    set_refresh     = "界面刷新间隔 (s)",
    tp_off       = "关闭",
    tp_follow    = "跟随默认",
    tp_host      = "主机配方",
    set_note_tp  = "「本台」三项作用于上面「目标机器」选中的那台；填 0 = 跟随默认",
    set_lang     = "界面语言",
    set_save     = "保存并返回",
    set_reset    = "恢复默认",
    set_note1    = "预留量 = 配方产出 × 1001（按各自机器）",
    set_note2    = "阈值 = 容量 × 目标%（或再减预留量）",
    set_edit     = "正在输入：数字键输入，回车确认，X 取消",
    set_nav      = "↑↓ 选择   ←→ 调整   回车 编辑   G 套用到全部   X 返回",

    help_title   = "帮助",
    help_back    = "X 或点「总览」返回",

    log_detect     = "扫描到 %d 台转运器 / %d 台 GT 机器",
    log_none       = "未发现转运器，请检查连接后重扫",
    log_move       = "转运 %s L（累计 %s L）",
    log_pause      = "已暂停：机器停止工作并停止转运",
    log_resume     = "恢复运行",
    log_saved      = "参数已保存",
    log_quit       = "已退出 · 已把 %d 台 GT 机器设为「禁止工作」",
    log_quit_none  = "已退出 · 没有连接 gt_machine（主机上没贴适配器？）",
    log_manage     = "%s %s",
    manage_on      = "已由本程序接管",
    manage_off     = "已移出本程序控制",
    mach_manage    = "接管",
    log_export     = "已导出传感器文本：%s",
    log_export_fail = "导出失败：没有可写的文件系统",
    log_bind       = "转运器 %s 已绑定到 %s",
    log_unbind     = "%s 已解除与转运器的绑定",
    log_no_transposer = "还没有转运器，没法绑定",
    log_lock_on    = "%s 的绑定已锁定（按 K 解锁）",
    log_lock_off   = "%s 的绑定已解锁",
    log_locked     = "%s 的绑定已锁定，先按 K 解锁",
    log_all_taken  = "没有空闲的转运器：其余的已绑给别台机器（先解绑那台）",
    log_stall      = "%s 的输出仓转不出去（%s），已停掉 %s",
    log_stall_nomachine = "%s 的输出仓转不出去，但这台没绑主机，停不了",
    log_unstall    = "%s 又能转了，恢复这台机器",
    log_net_limit  = "%s 网络里已有 %s L（上限 %s），已停掉 %s",
    log_net_limit_nomachine = "%s 网络里已有 %s L（到上限了），但这台没绑主机，停不了",
    log_net_resume = "%s 网络降到 %s L，恢复这台机器",
    stall_nopower  = "ME 网络没电",
    stall_full     = "AE 满了或接口堵了，网络里 %s",
    log_noside     = "转运器 %s 缺少输出仓或接口，已跳过",
    log_multi      = "%d 台转运器附近有多个 GT 仓，已取容量最大的一侧",
    log_redstone   = "红石端口已连接",
    log_redstones  = "接了 %d 个红石端口，可以按组分开关",
    rs_group       = "组端口",
    log_noredstone = "未连接红石端口，红石控制关闭",
  },
  en = {
    app_title    = "Bact. Vat",
    tab_overview = "Overview",
    tab_machines = "Machines",
    tab_settings = "Setup",
    tab_redstone = "RS groups",
    tab_help     = "Help",
    hint_tabs    = "1-5 pages - X back - Q quit",
    hint_tabs_redstone = "1-9 bind port - 0 follow global - [ ] page - X back - Q quit",
    rs_page_title = "Group redstone ports",
    rs_page_global = "Global port",
    rs_page_none = "none",
    rs_page_follow = "follow global",
    rs_page_missing = "assigned port not connected",
    rs_page_no_groups = "no groups to configure",
    rs_page_no_ports = "no redstone I/O ports detected",
    rs_page_ports = "port addresses (%d total, R1..Rn by address)",
    rs_page_ports_short = "%d ports:",
    rs_page_ports_more = "... %d more ports",
    rs_page_use_global = "global",
    rs_page_use_free = "free",
    rs_page_note = "RS port is input only; machines are gated by the gt_machine adapter (setWorkAllowed), not by redstone output",
    rs_page_hint = "up/down group - left/right port - keys 1-9 bind RN - 0 follow global",
    log_group_port_set = "RS group \"%s\" -> R%d %s (%s)",
    log_group_port_follow = "RS group \"%s\" -> follow global",
    log_group_port_missing = "no R%d port (%d total)",

    p_control    = "Control",
    p_vats       = "Output hatches",
    p_machines   = "Machines",
    p_detail     = "Selected",
    p_machine    = "Machine data",
    mach_unbound = "unbound",
    mach_linked  = "->",
    mach_bind_hint = "No machine bound: open Machines and use left/right (coords shown there)",
    p_log        = "Log",

    lbl_state    = "State",
    lbl_redstone = "Redstone",
    lbl_target   = "Target",
    lbl_interval = "Period",
    lbl_reserve  = "Reserve",
    reserve_host = "vat",
    lbl_total    = "Total",

    st_run       = "RUNNING",
    st_pause     = "PAUSED",
    st_rs        = "NO SIGNAL",
    rs_on        = "on",
    rs_off       = "off",
    rs_none      = "none",
    rs_no_adapter = "transfer only",

    btn_pause    = "Pause",
    btn_resume   = "Resume",
    btn_move     = "Move all",
    btn_rescan   = "Rescan",
    btn_clear    = "Clear log",
    btn_quit     = "Quit",

    hdr_no       = "#",
    hdr_addr     = "Transposer",
    hdr_fluid    = "Fluid",
    group_unknown = "unknown",
    group_empty  = "this group is empty, press F for all",
    log_group    = "group filter: %s (%d vats)",
    log_group_all = "group filter: all",
    log_group_apply = "applied the selected vat's params to %d vats in %s",
    log_group_nothing = "the selected vat has no per-vat params to apply",
    log_apply_all  = "applied the selected vat's params to all %d vats",
    log_apply_no_target = "pick a vat under 'Target vat' first (left/right), then press G",
    log_group_off  = "group \"%s\" disabled: no transfer, bound machines stopped",
    log_group_on   = "group \"%s\" enabled",
    group_off_tag  = "[off]",
    set_interval_mode = "Period source",
    set_trigger_mode = "Transfer trigger",
    interval_manual = "manual / per-vat",
    interval_host   = "follow vat recipe time",
    trigger_timer   = "fixed interval",
    trigger_machine = "follow vat activity",
    trigger_machine_short = "auto",
    set_topup       = "Top up from AE",
    topup_on        = "on",
    topup_off       = "off",
    log_topup       = "%s topped up %s L from AE (now %s L)",
    log_net_ambiguous = "%s does not match any ME interface, using the first network",
    log_manual_fill = "%s looks like a manual fill of %s L, holding this level (%s L)",
    det_hold     = "hold",
    hdr_bar      = "Hatch level",
    hdr_bar_short = "Level",
    hdr_pct      = "Fill",
    hdr_amt      = "Amount/Cap",
    hdr_thr      = "Thr",
    hdr_last     = "Last",

    det_fluid    = "Fluid",
    det_cap      = "Cap",
    det_thr      = "Thr",
    det_amt      = "Level",
    det_side     = "Sides",
    det_last     = "Last",
    det_jump     = "Observed",
    det_network  = "net",
    det_net_limit = "limit",
    stall_tag    = "hatch full - machine off",
    net_full_tag = "net limit reached - off",
    lbl_production = "prod",
    lbl_expected   = "expected",
    lbl_scanner    = "scanner",
    det_none     = "Empty: attach a transposer between hatch and ME interface, then press R",

    empty_hint   = "No transposer detected. Press R to rescan.",
    learn_none   = "learning",
    mach_hint    = "[R] refresh - up/down - left/right link - K lock - enter toggle - E export",
    mach_none    = "No gt_machine: attach an adapter to the vat controller and wire it into OC",
    mach_nosensor = "(no getSensorInformation on this machine)",

    set_head     = "Settings",
    set_target   = "Target fill (%)",
    set_recipe   = "Default recipe out (L)",
    set_reserve  = "Reserve mode",
    set_threshold = "Threshold basis",
    thr_target   = "only above target",
    thr_reserve  = "target - reserve (a batch early)",
    reserve_auto = "auto (measured jumps)",
    reserve_manual = "manual (recipe x 1001)",
    set_interval = "Default period (s)",
    set_recipe_tp   = "This vat: recipe out",
    set_interval_tp = "This vat: period",
    set_net_limit_tp = "This vat: limit",
    set_recipe_all  = "Recipe out (all)",
    set_interval_all = "Period (all)",
    set_net_limit_all = "Network limit (all)",
    set_net_limit   = "Network fluid limit",
    set_target_machine = "Target vat",
    target_all      = "all vats (defaults)",
    no_transposer   = "no transposer",
    set_refresh     = "UI refresh (s)",
    tp_off       = "off",
    tp_follow    = "follow default",
    tp_host      = "vat recipe",
    set_note_tp  = "the three 'this vat' rows apply to the target vat above; 0 = follow default",
    set_lang     = "Language",
    set_save     = "Save and back",
    set_reset    = "Defaults",
    set_note1    = "reserve = recipe out x 1001 (per machine)",
    set_note2    = "threshold = cap x target% (minus reserve in that mode)",
    set_edit     = "editing: digits, enter ok, X cancel",
    set_nav      = "up/down select  left/right adjust  enter edit  G apply to all  X back",

    help_title   = "Help",
    help_back    = "X or click Overview",

    log_detect     = "found %d transposers / %d GT machines",
    log_none       = "no transposer found, press R after fixing",
    log_move       = "moved %s L (total %s L)",
    log_pause      = "paused: machines and transfer stopped",
    log_resume     = "resumed",
    log_saved      = "settings saved",
    log_quit       = "bye - %d GT machine(s) stopped (work disallowed)",
    log_quit_none  = "bye - no gt_machine connected (adapter missing?)",
    log_manage     = "%s %s",
    manage_on      = "now managed",
    manage_off     = "no longer managed",
    mach_manage    = "Managed",
    log_export     = "sensor text exported: %s",
    log_export_fail = "export failed: no writable filesystem",
    log_bind       = "%s linked to %s",
    log_unbind     = "%s unlinked",
    log_no_transposer = "no transposer to link",
    log_lock_on    = "%s link locked (K to unlock)",
    log_lock_off   = "%s link unlocked",
    log_locked     = "%s link is locked, press K first",
    log_all_taken  = "no free transposer: the rest are linked to other machines",
    log_stall      = "%s cannot drain (%s), stopped %s",
    log_stall_nomachine = "%s cannot drain, but it has no bound machine to stop",
    log_unstall    = "%s drains again, machine resumed",
    log_net_limit  = "%s network holds %s L (limit %s), stopped %s",
    log_net_limit_nomachine = "%s network holds %s L (limit reached), no bound machine",
    log_net_resume = "%s network dropped to %s L, machine resumed",
    stall_nopower  = "ME network has no power",
    stall_full     = "AE full or interface blocked, %s in network",
    log_noside     = "transposer %s has no hatch/interface side",
    log_multi      = "%d transposer(s) see several GT hatches, took the largest",
    log_redstone   = "redstone port attached",
    log_redstones  = "%d redstone ports attached, each group can have its own",
    rs_group       = "group port",
    log_noredstone = "no redstone port, control off",
  },
}

local function t(key)
  local dict = DICT[S.lang] or DICT.zh
  local value = dict[key]
  if value == nil then value = DICT.zh[key] end
  return value
end

local function tf(key, ...)
  local raw = t(key)
  if type(raw) ~= "string" then return tostring(raw) end
  local ok, out = pcall(string.format, raw, ...)
  return ok and out or raw
end

--=============================================================================
-- 小工具
--=============================================================================
local function fmt(n)
  n = tonumber(n) or 0
  local negative = n < 0
  n = math.floor(math.abs(n) + 0.5)
  local out = tostring(n):reverse():gsub("(%d%d%d)", "%1,"):reverse()
  if out:sub(1, 1) == "," then out = out:sub(2) end
  return (negative and "-" or "") .. out
end

local function compact(n)
  n = tonumber(n) or 0
  if n < 10000 then return fmt(n) end
  if n < 1000000 then return string.format("%.1fK", n / 1000) end
  if n < 1000000000 then return string.format("%.2fM", n / 1000000) end
  return string.format("%.2fG", n / 1000000000)
end

local function shortAddr(addr)
  addr = tostring(addr or "?")
  if #addr > 8 then return addr:sub(-8) end
  return addr
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function rect(x, y, w, h)
  return { x = x, y = y, w = math.max(0, w), h = math.max(0, h) }
end

local function inside(box, x, y)
  return x >= box.x and x < box.x + box.w and y >= box.y and y < box.y + box.h
end

local say    -- 前置声明，detect / moveFluid 里要用
local relayout
local invalidate
local sensorLines
local prettySensorLine
local bioVatInfo
local groupKeyOf
local groupEnabled
local redstoneAllows
local netLimitOf

--=============================================================================
-- 配置存取
--=============================================================================
local function saveConfig()
  if not ok_ser then return false end
  return pcall(function()
    local file = io.open(CFG_PATH, "w")
    if not file then error("no filesystem") end
    file:write(serialization.serialize({
      lang = S.lang,
      target_pct = S.target_pct,
      recipe_out = S.recipe_out,
      interval = S.interval,
      ui_period = S.ui_period,
      interval_mode = S.interval_mode,
      trigger_mode = S.trigger_mode,
      topup = S.topup,
      default_net_limit = S.default_net_limit,
      groupPort = S.groupPort,
      groupOff = S.groupOff,
      reserve_mode = S.reserve_mode,
      threshold_mode = S.threshold_mode,
      tparams = S.tparams,
      bind = S.bind,
      locked = S.locked,
    }))
    file:close()
  end)
end

local function loadConfig()
  if not ok_ser then return end
  pcall(function()
    local file = io.open(CFG_PATH, "r")
    if not file then return end
    local data = file:read("*a")
    file:close()
    local ok, cfg = pcall(serialization.unserialize, data)
    if not ok or type(cfg) ~= "table" then return end
    if cfg.lang == "zh" or cfg.lang == "en" then S.lang = cfg.lang end
    if type(cfg.target_pct) == "number" then S.target_pct = clamp(cfg.target_pct, 30, 70) end
    if type(cfg.recipe_out) == "number" then S.recipe_out = clamp(cfg.recipe_out, 1, 99999) end
    if type(cfg.interval) == "number" then S.interval = math.floor(clamp(cfg.interval, 1, 600)) end
    if type(cfg.ui_period) == "number" then S.ui_period = math.floor(clamp(cfg.ui_period, 1, 5)) end
    if cfg.interval_mode == "host" then S.interval_mode = "host" end
    if cfg.trigger_mode == "machine" then S.trigger_mode = "machine" end
    if cfg.topup == true then S.topup = true end
    if type(cfg.default_net_limit) == "number" then
      S.default_net_limit = (cfg.default_net_limit > 0) and cfg.default_net_limit or nil
    end
    if type(cfg.groupPort) == "table" then S.groupPort = cfg.groupPort end
    if type(cfg.groupOff) == "table" then S.groupOff = cfg.groupOff end
    if cfg.reserve_mode == "auto" or cfg.reserve_mode == "manual" then
      S.reserve_mode = cfg.reserve_mode
    end
    if cfg.threshold_mode == "target" or cfg.threshold_mode == "reserve" then
      S.threshold_mode = cfg.threshold_mode
    end
    if type(cfg.bind) == "table" then
      S.bind = cfg.bind
    end
    if type(cfg.locked) == "table" then
      S.locked = cfg.locked
    end
    if type(cfg.tparams) == "table" then
      S.tparams = cfg.tparams
    end
  end)
end

--=============================================================================
