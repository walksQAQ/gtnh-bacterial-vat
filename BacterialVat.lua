--=============================================================================
--  BacterialVat.lua  ·  细菌培养缸 OC 控制台（GUI 版）
--
--  逻辑来自 GTNH 中文维基「细菌培养缸 / 自动化 / 使用OC控制」的原版脚本：
--      https://gtnh.huijiwiki.com/wiki/细菌培养缸
--  界面风格参考「净化水线 / 净化水自动化总控」的 OC 前端：
--      https://gtnh.huijiwiki.com/wiki/指南:净化水线/净化水自动化总控
--      https://github.com/Mason-Source/GTNH-OC-PurifyWater
--      （Painter 语义色 / 组件 / 保留式增量渲染 / 触摸命中 / 键盘路由）
--
--  原版是 print + thread + 启动时 io.read 输参数的控制台脚本。
--  本版改成可点击、可切页、可改参数并自动存盘的图形界面，业务逻辑不变：
--      转运器一侧贴输出仓（gt.blockmachines），另一侧贴 ME 二合一接口
--      （tile.fluid_interface）；每「检测间隔」读一次液位，超过阈值转走多余部分。
--
--  界面
--     顶部页签：总览 / 机器 / 设置 / 帮助
--     左侧：控制面板（状态摘要 + 按钮）与运行日志
--     右侧：输出仓列表（液位条 + 阈值刻度）、选中详情、主机数据
--     机器页：适配器接进来的 gt_machine 名称 + getSensorInformation 原文
--
--  预留量（阈值里的减项）
--     默认「自动」：液位每涨一次就是出一批货，涨幅即该批实际产量，
--     取最近 8 次的最大值当预留。设置页可切回「手动 = 配方产出 × 1001」。
--
--  操作
--     鼠标：点页签、点行选中、点按钮（屏幕支持触摸时才有 touch 事件）
--     键盘：Tab 切页  ↑↓ 选行  PgUp/PgDn 翻页  空格 暂停  A 全部转运
--           回车 单台转运 / 编辑  R 重扫  C 清日志  Q 退出
--
--  安装
--     保存为 /home/BacterialVat.lua，执行 BacterialVat
--     （或用 pastebin put BacterialVat.lua 后 pastebin run <id>）
--     建议 T3 屏幕（160x50）；80x25 也能用，趋势图会矮一些。
--     参数存在 /home/BacterialVat.cfg，删掉即恢复默认。
--=============================================================================

local component = require("component")
local event     = require("event")
local computer  = require("computer")
local unicode   = require("unicode")

local ok_term, term = pcall(require, "term")

local ok_ser, serialization = pcall(require, "serialization")

local gpu = component.gpu
if not gpu then
  error("没有找到显卡/屏幕组件：请先给电脑装上 T3 显卡和屏幕")
end

--=============================================================================
-- 主题
--=============================================================================
local THEME = {
  id = "dark",
  color = {
    canvas       = 0x0d1117,
    surface      = 0x111827,
    surfaceAlt   = 0x17203a,
    menu         = 0x0b1220,
    text         = 0xe5e7eb,
    muted        = 0x94a3b8,
    accent       = 0x38bdf8,
    success      = 0x22c55e,
    warning      = 0xf59e0b,
    danger       = 0xef4444,
    disabled     = 0x64748b,
    border       = 0x1e3a8a,
    chip         = 0x1e293b,
    chipActive   = 0x334155,
    cellSelected = 0x2b3f57,
    barTrack     = 0x1e293b,
    barOk        = 0x22c55e,
    barWarn      = 0xf59e0b,
    barDanger    = 0xef4444,
    barMark      = 0xcbd5e1,
  },
}

local W, H = gpu.getResolution()
local ORIG_W, ORIG_H = W, H

--=============================================================================
-- Painter：OC GPU 的安全绘制边界
--=============================================================================
local Painter = {}
Painter.__index = Painter

function Painter.new(gpu_, theme)
  return setmetatable({
    gpu = gpu_, theme = theme, fg = nil, bg = nil,
    drawn = {},    -- 每个位置上次画的内容，一样就不重发
    epoch = {},    -- 每行被 fill 过几次，用来让文字缓存失效
    panels = {},   -- 面板边框/标题签名，没变就不重填
    w = 0, h = 0,
  }, Painter)
end

--- 丢掉所有绘制缓存（屏幕被清过、尺寸变了、整屏重画时必须调用）
function Painter:reset()
  self.drawn, self.epoch, self.panels = {}, {}, {}
  self.seq = (self.seq or 0) + 1
end

--- 屏幕尺寸变了就丢掉所有缓存
function Painter:sync()
  if self.w ~= W or self.h ~= H then
    self.w, self.h = W, H
    self:reset()
  end
end

function Painter:color(role, fallback)
  local colors = self.theme.color
  local value = colors[role]
  if type(value) == "number" then return value end
  if type(value) == "string" then return colors[value] or colors[fallback or "text"] end
  return colors[fallback or "text"] or 0xffffff
end

function Painter:setForeground(role)
  local color = self:color(role, "text")
  if color ~= self.fg then
    self.gpu.setForeground(color)
    self.fg = color
  end
end

function Painter:setBackground(role)
  local color = self:color(role, "canvas")
  if color ~= self.bg then
    self.gpu.setBackground(color)
    self.bg = color
  end
end

--- 裁剪到屏幕内再填，避免 gpu.fill 越界报错
function Painter:fill(box, role)
  if not box then return end
  local x1 = math.max(1, box.x)
  local y1 = math.max(1, box.y)
  local x2 = math.min(W, box.x + box.w - 1)
  local y2 = math.min(H, box.y + box.h - 1)
  if x2 < x1 or y2 < y1 then return end
  self:setBackground(role or "canvas")
  self.gpu.fill(x1, y1, x2 - x1 + 1, y2 - y1 + 1, " ")
  -- 这一块被清过，行内的文字缓存作废
  for yy = y1, y2 do self.epoch[yy] = (self.epoch[yy] or 0) + 1 end
end

--- 只画不记账：条形的补画不该让同一行的文字缓存失效
function Painter:fillQuiet(box, role)
  if not box then return end
  local x1 = math.max(1, box.x)
  local y1 = math.max(1, box.y)
  local x2 = math.min(W, box.x + box.w - 1)
  local y2 = math.min(H, box.y + box.h - 1)
  if x2 < x1 or y2 < y1 then return end
  self:setBackground(role or "canvas")
  self.gpu.fill(x1, y1, x2 - x1 + 1, y2 - y1 + 1, " ")
end

function Painter:clear(box)
  self:fill(box, "canvas")
end

function Painter:measure(text)
  return unicode.wlen(tostring(text or ""))
end

--- 按显示宽度截断并加省略号（中文占两列，直接 string.sub 会错位）
function Painter:truncate(text, width)
  text = tostring(text or "")
  if width <= 0 then return "" end
  if unicode.wlen(text) <= width then return text end

  local out = ""
  for index = 1, unicode.len(text) do
    local char = unicode.sub(text, index, index)
    if unicode.wlen(out .. char) > width - 1 then break end
    out = out .. char
  end
  return out .. "…"
end

function Painter:text(x, y, text, foreground, background, width)
  if y < 1 or y > H or x < 1 or x > W then return end
  text = tostring(text or "")
  if width then text = self:truncate(text, width) end
  if text == "" then return end
  if x + self:measure(text) - 1 > W then text = self:truncate(text, W - x + 1) end
  if text == "" then return end

  local fg = self:color(foreground or "text")
  local bg = self:color(background or "canvas")
  local epoch = self.epoch[y] or 0
  local key = y * 8192 + x
  local prev = self.drawn[key]

  if prev then
    -- 同一个位置、同样的字和颜色，屏幕上还是它，就不必再发一次
    if prev[4] == epoch and prev[1] == text and prev[2] == fg and prev[3] == bg then
      return
    end
    -- 只有「这一行没被重铺过」才需要擦尾巴；重铺时整块已经清干净了
    if prev[4] == epoch then
      local oldLen = self:measure(prev[1])
      local newLen = self:measure(text)
      if oldLen > newLen then text = text .. string.rep(" ", oldLen - newLen) end
    end
  end
  self.drawn[key] = { text, fg, bg, epoch }

  self:setForeground(foreground or "text")
  self:setBackground(background or "canvas")
  self.gpu.set(x, y, text)
end

function Painter:textRight(x, y, width, text, foreground, background)
  local value = tostring(text or "")
  if self:measure(value) > width then value = self:truncate(value, width) end
  local offset = width - self:measure(value)
  if offset < 0 then offset = 0 end
  self:text(x + offset, y, value, foreground, background)
end

--- 面板：┌─ 标题 ─┐ 边框，参考净化水厂总控的面板画法
--- extra：内容规模变化时传个值，边框会被重填（避免旧内容残留）
function Painter:panel(box, title, extra)
  if box.w < 2 or box.h < 2 then return false end

  -- 只有整屏重画（reset）或内容规模变了才重铺边框，其余时候保留原样
  local sig = table.concat({
    box.x, box.y, box.w, box.h, tostring(title), tostring(extra or ""),
    tostring(self.seq or 0),
  }, "|")
  local key = box.y * 8192 + box.x
  if self.panels[key] == sig then return false end
  self.panels[key] = sig

  self:fill(box, "surface")
  self:setForeground("border")
  self:setBackground("surface")
  self.gpu.set(box.x, box.y, "┌" .. string.rep("─", box.w - 2) .. "┐")
  if box.h > 2 then
    self.gpu.fill(box.x, box.y + 1, 1, box.h - 2, "│")
    self.gpu.fill(box.x + box.w - 1, box.y + 1, 1, box.h - 2, "│")
  end
  self.gpu.set(box.x, box.y + box.h - 1, "└" .. string.rep("─", box.w - 2) .. "┘")
  if title and box.w > 8 and box.h > 2 then
    self:text(box.x + 2, box.y, " " .. title .. " ", "accent", "surface", box.w - 4)
  end
  return true
end

--- 单行进度条
function Painter:bar(box, ratio, fillRole, trackRole)
  ratio = math.max(0, math.min(1, tonumber(ratio) or 0))
  local filled = math.floor(box.w * ratio)
  self:fill(box, trackRole or "barTrack")
  if filled > 0 then
    self:fill({ x = box.x, y = box.y, w = filled, h = box.h }, fillRole or "barOk")
  end
  return filled
end

--- 增量进度条：只补画变化的那一段，条没变就什么都不发
--- prevFilled 为 nil 表示这段是新画的，整条重来
function Painter:barDelta(box, ratio, fillRole, trackRole, prevFilled)
  ratio = math.max(0, math.min(1, tonumber(ratio) or 0))
  local filled = math.floor(box.w * ratio)
  local track = trackRole or "barTrack"
  local ink = fillRole or "barOk"

  if prevFilled == nil then
    self:fillQuiet(box, track)
    if filled > 0 then
      self:fillQuiet({ x = box.x, y = box.y, w = filled, h = box.h }, ink)
    end
  elseif filled > prevFilled then
    self:fillQuiet({ x = box.x + prevFilled, y = box.y, w = filled - prevFilled, h = box.h }, ink)
  elseif filled < prevFilled then
    self:fillQuiet({ x = box.x + filled, y = box.y, w = prevFilled - filled, h = box.h }, track)
  end

  return filled
end

function Painter:button(box, text, active, disabled, fgRole, bgRole)
  local bg = disabled and "chip" or (active and "chipActive" or (bgRole or "chip"))
  self:fill(box, bg)
  local fg = disabled and "disabled" or (fgRole or (active and "accent" or "text"))
  local pad = math.max(0, math.floor((box.w - self:measure(text)) / 2))
  self:text(box.x + pad, box.y, text, fg, bg, box.w - pad)
end

local painter = Painter.new(gpu, THEME)

--=============================================================================
-- 全局状态
--=============================================================================
local CFG_PATH = "/home/BacterialVat.cfg"
local RESERVE_PER = 1001            -- 半满时配方产出倍率上限
local VERSION = "v2.10-gui"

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
  topup        = false,        -- 补液：AE → 输出仓，把偏低的缸补回阈值
  now          = 0,            -- 主循环的当前时刻（补液日志用）
  groupOff     = {},           -- 按流体分组关掉的组（true = 停了）
  running      = true,
  rsPorts      = {},           -- 所有红石 I/O 端口 { {addr, proxy, on}, ... }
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
    tab_help     = "帮助",
    hint_tabs    = "1-4 切页 · F 分组 · T 开关组 · Y 端口 · G 组内套用 · X 返回 · Q 退出",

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
    set_net_limit   = "网络存量上限",
    set_refresh     = "界面刷新间隔 (s)",
    tp_off       = "关闭",
    tp_follow    = "跟随默认",
    tp_host      = "主机配方",
    set_note_tp  = "「本台」两项只作用于总览里选中的那台；填 0 = 跟随默认",
    set_lang     = "界面语言",
    set_save     = "保存并返回",
    set_reset    = "恢复默认",
    set_note1    = "预留量 = 配方产出 × 1001（按各自机器）",
    set_note2    = "阈值 = 容量 × 目标%（或再减预留量）",
    set_edit     = "正在输入：数字键输入，回车确认，X 取消",
    set_nav      = "↑↓ 选择   ←→ 调整   回车 编辑   X 返回",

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
    log_no_group   = "没选中分组，先按 F 选一组",
    log_no_port    = "没有红石端口，按 Y 也没用",
    log_group_port = "分组「%s」的红石端口 → %s",
    log_group_port_none = "分组「%s」改回跟随全局红石",
    rs_group       = "组端口",
    log_noredstone = "未连接红石端口，红石控制关闭",
  },
  en = {
    app_title    = "Bact. Vat",
    tab_overview = "Overview",
    tab_machines = "Machines",
    tab_settings = "Setup",
    tab_help     = "Help",
    hint_tabs    = "1-4 pages - F group - T on/off - Y port - G apply - X back - Q quit",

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
    set_net_limit   = "Network fluid limit",
    set_refresh     = "UI refresh (s)",
    tp_off       = "off",
    tp_follow    = "follow default",
    tp_host      = "vat recipe",
    set_note_tp  = "the two 'this vat' rows apply to the selected hatch; 0 = follow default",
    set_lang     = "Language",
    set_save     = "Save and back",
    set_reset    = "Defaults",
    set_note1    = "reserve = recipe out x 1001 (per machine)",
    set_note2    = "threshold = cap x target% (minus reserve in that mode)",
    set_edit     = "editing: digits, enter ok, X cancel",
    set_nav      = "up/down select  left/right adjust  enter edit  X back",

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
    log_no_group   = "no group selected, press F first",
    log_no_port    = "no redstone port attached",
    log_group_port = "group \"%s\" redstone port -> %s",
    log_group_port_none = "group \"%s\" follows the global redstone again",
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
-- 业务：设备扫描
--=============================================================================
--- 已知的 info key → 人话
--- GT 的 info 面板是「键\值」，某些条目（尤其 Bartworks 的）在中文语言下没有翻译，
--- 就会把键名原样显示出来，比如 BW.infoData.BioVat.production.fmt\200
local SENSOR_LABELS = {
  ["GT5U.multiblock.scanner.efficiency"]        = { zh = "扫描仪效率", en = "Scanner efficiency" },
  ["BW.infoData.BioVat.production.fmt"]         = { zh = "产量", en = "Production" },
  ["BW.infoData.BioVat.expectedProduction.fmt"] = { zh = "预期产量", en = "Expected production" },
}

--- 机器名也可能是个 key，而且大小写不定（实测是 bw.biovat）
local MACHINE_ALIASES = {
  ["bw.biovat"] = { zh = "细菌培养缸", en = "Bacterial Vat" },
}

local function aliasFor(name)
  local lower = tostring(name or ""):lower()
  local alias = MACHINE_ALIASES[lower]
  if alias then return alias end
  if lower:find("biovat", 1, true) then
    return { zh = "细菌培养缸", en = "Bacterial Vat" }
  end
  return nil
end

local function machineName(proxy)
  local ok, name = pcall(proxy.getName)
  if ok and type(name) == "string" and name ~= "" then
    local alias = aliasFor(name)
    if alias then return alias[S.lang] or alias.zh end
    return name
  end
  return nil
end

local function proxyAddress(proxy)
  -- detect() 里登记过就直接用，取不到再问代理
  if S.machineAddr and S.machineAddr[proxy] then return S.machineAddr[proxy] end
  local ok, value = pcall(function() return proxy.address end)
  if ok and type(value) == "string" then return value end
  return nil
end

--- 这台机器是否归本程序开关（机器页可以逐台放行）
local function isManaged(proxy)
  local address = proxyAddress(proxy)
  return not (address and S.unmanaged[address])
end

local function machineProxyByAddr(addr)
  if not addr then return nil end
  for _, proxy in ipairs(S.machines) do
    if proxyAddress(proxy) == addr then return proxy end
  end
  return nil
end

local function machineNameByAddr(addr)
  local proxy = machineProxyByAddr(addr)
  if proxy then return machineName(proxy) or shortAddr(addr) end
  return shortAddr(addr)
end

local function transposerByAddr(addr)
  for _, tp in ipairs(S.transposers) do
    if tp.addr == addr then return tp end
  end
  return nil
end

--- 这台机器现在绑给了哪个转运器
local function boundTransposer(machineAddr)
  for tpAddr, bound in pairs(S.bind) do
    if bound == machineAddr then return transposerByAddr(tpAddr) end
  end
  return nil
end

--- 机器页：给这台机器换绑转运器（循环：未绑定 → 可选转运器 …）
--- 已经绑给别人的转运器直接跳过，免得把别台（尤其是锁定的）的绑定抢走
local function cycleBind(machineAddr, delta)
  if not machineAddr then return end

  if S.locked[machineAddr] then
    say(tf("log_locked", machineNameByAddr(machineAddr)))
    return
  end

  local choices = { false }
  for _, tp in ipairs(S.transposers) do
    local owner = S.bind[tp.addr]
    if not owner or owner == machineAddr then
      choices[#choices + 1] = tp.addr
    end
  end

  if #S.transposers == 0 then
    say(t("log_no_transposer"))
    return
  end
  if #choices == 1 then
    say(t("log_all_taken"))
    return
  end

  local current = 1
  local bound = boundTransposer(machineAddr)
  if bound then
    for index, choice in ipairs(choices) do
      if choice == bound.addr then current = index end
    end
  end
  current = ((current - 1 + delta) % #choices) + 1

  local stale = {}
  for tpAddr, boundAddr in pairs(S.bind) do
    if boundAddr == machineAddr then stale[#stale + 1] = tpAddr end
  end
  for _, tpAddr in ipairs(stale) do S.bind[tpAddr] = nil end

  local target = choices[current]
  if target then
    S.bind[target] = machineAddr
    say(tf("log_bind", shortAddr(target), machineNameByAddr(machineAddr)))
  else
    say(tf("log_unbind", machineNameByAddr(machineAddr)))
  end
  saveConfig()
  S.dirty = true
end

--- 刷新某台机器的传感器缓存（主机数据面板用）
--- 同时存一份原文，用来抠产量之类的数值
local function refreshMachineCache(addr, at)
  if not addr then return end
  local proxy = machineProxyByAddr(addr)
  if not proxy then
    S.machineCache[addr] = { lines = {}, raw = {}, at = at or 0 }
    return
  end

  local raw = sensorLines(proxy, true)
  local pretty = {}
  for index, line in ipairs(raw) do pretty[index] = prettySensorLine(line) end

  S.machineCache[addr] = {
    lines = pretty,
    raw = raw,
    info = bioVatInfo(raw),
    at = at or 0,
  }
end

--- GT 组件额外提供 getCoordinates（普通 OC 组件不一定有，取不到就返回 nil）
local function proxyCoords(address)
  if not address then return nil end
  local ok, x, y, z = pcall(component.invoke, address, "getCoordinates")
  if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
    return { x = x, y = y, z = z }
  end
  return nil
end

local function coordsText(c)
  if not c then return "-" end
  return string.format("%d,%d,%d", c.x, c.y, c.z)
end

local function tpCoordsText(tp)
  if not tp or not tp.x then return "-" end
  return string.format("%d,%d,%d", tp.x, tp.y, tp.z)
end

--- 把已知的 key 行翻成人话（未知 key 原样保留）
--- GT 用 `键\值`，分隔符可能是 1 个或多个反斜杠
function prettySensorLine(line)
  local key, value = line:match("^([%w%._]+)\\+(.*)$")
  if not key then return line end
  local entry = SENSOR_LABELS[key]
  if not entry then return line end
  return string.format("%s: %s", entry[S.lang] or entry.zh, value)
end

--- 从原始行里抠出培养缸上报的几个数（有就返回，没有就 nil）
function bioVatInfo(lines)
  local info = {}
  for _, line in ipairs(lines or {}) do
    local production = line:match("^BW%.infoData%.BioVat%.production%.fmt\\+([%d,%.]+)")
    if production then info.production = tonumber((production:gsub(",", ""))) end

    local expected = line:match("^BW%.infoData%.BioVat%.expectedProduction%.fmt\\+([%d,%.]+)")
    if expected then info.expected = tonumber((expected:gsub(",", ""))) end

    local efficiency = line:match("^GT5U%.multiblock%.scanner%.efficiency\\+([%d,%.]+)")
    if efficiency then info.efficiency = tonumber((efficiency:gsub(",", ""))) end

    -- 进度: 7 秒 / 30 秒 —— 后面那个就是单次配方时间
    local progress, total = line:match("进度%s*[:：]%s*([%d,%.]+)%s*秒%s*/%s*([%d,%.]+)%s*秒")
    if not total then
      progress, total = line:match("[Pp]rogress%s*[:：]%s*([%d,%.]+)%s*s%s*/%s*([%d,%.]+)%s*s")
    end
    if total then
      info.progress = tonumber((progress:gsub(",", "")))
      info.recipeTime = tonumber((total:gsub(",", "")))
    end
  end
  if next(info) == nil then return nil end
  return info
end

--- 把 getSensorInformation 的返回值（字符串或字符串数组）统一成行，并去掉颜色码
--- raw = true 时返回原始键值（导出用），否则把已知 key 翻成人话
function sensorLines(proxy, raw)
  local out = {}
  local ok, info = pcall(proxy.getSensorInformation)
  if not ok or info == nil then return out end

  local function push(value)
    local line = tostring(value):gsub("§.", "")
    if not raw then line = prettySensorLine(line) end
    out[#out + 1] = line
  end

  if type(info) == "string" then
    for line in (info .. "\n"):gmatch("([^\n]*)\n") do push(line) end
  elseif type(info) == "table" then
    for _, value in ipairs(info) do push(value) end
  end
  return out
end

--- 每台的默认值（新接入、或没单独设过的转运器用这两个）
local DEFAULT_RECIPE_OUT = 4
local DEFAULT_INTERVAL = 15

--- 这台的有效配方产出（没单独设过就用默认）
local function recipeOutOf(tp)
  if tp and tp.recipe_out then return tp.recipe_out end
  return DEFAULT_RECIPE_OUT
end

--- 绑定主机上报的单次配方时间（秒）；没绑 / 没读到就 nil
local function hostRecipeTime(tp)
  local addr = tp and S.bind[tp.addr]
  if not addr then return nil end
  local entry = S.machineCache[addr]
  local value = entry and entry.info and entry.info.recipeTime
  if type(value) == "number" and value > 0 then return value end
  return nil
end

--- 这台的有效检测间隔
--- 手动模式：本台设置 > 默认；跟随主机：配方时间 ÷ 2（不低于 1 秒）
local function intervalOf(tp)
  if S.interval_mode == "host" then
    local recipeTime = hostRecipeTime(tp)
    if recipeTime then
      return math.max(1, math.min(600, math.floor(recipeTime / 2)))
    end
  end
  if tp and tp.interval then return tp.interval end
  return DEFAULT_INTERVAL
end

--- 手动预留：配方产出 × 1001（按各自机器的产出算）
local function manualReserve(tp)
  return recipeOutOf(tp) * RESERVE_PER
end

--- 主机上报的「当前产量」：绑定的机器在 getSensorInformation 里报的 production。
--- 它会随输出仓液位（也就是倍率）变化，理论上正是阈值里要减掉的那一批产量。
--- 但要加个护栏：上报值必须明显小于「目标液位」，否则算出来阈值 <= 0，
--- 每次都会把仓抽空（实测遇到过 production 比实际批次大两个数量级的情况）。
local function hostProduction(tp)
  local addr = tp and S.bind[tp.addr]
  if not addr then return nil end

  local entry = S.machineCache[addr]
  local value = entry and entry.info and entry.info.production
  if type(value) ~= "number" or value <= 0 then return nil end

  local cap = (tp and tp.cap) or 0
  local limit = cap * S.target_pct / 100 * 0.9
  if cap > 0 and value > limit then return nil end

  return value
end

--- 某一台的预留量
--- 自动模式优先级：主机上报的产量 > 实测跳变 > 配方产出 × 1001
local function reserveFor(tp)
  if S.reserve_mode == "manual" then return manualReserve(tp) end

  local host = hostProduction(tp)
  if host then return host end

  if tp and tp.reserve and tp.reserve > 0 then return tp.reserve end
  return manualReserve(tp)
end

local function recompute()
  for _, tp in ipairs(S.transposers) do
    local target = math.floor(tp.cap * S.target_pct / 100)
    if tp.holdAmount then
      -- 玩家手动倒过液：保持在他倒到的位置，只把之后新产出的那部分转走
      tp.threshold = math.max(0, math.min(tp.holdAmount, tp.cap))
    elseif S.threshold_mode == "target" then
      -- 只在超过目标线时才往外转：手动加到目标线以下都不会被抽走
      tp.threshold = math.max(0, target)
    else
      -- 提前一批腾空间：目标线 − 预留量
      tp.threshold = math.max(0, target - reserveFor(tp))
    end
  end
end

--- 已经学到过跳变的机器里，最大的预留量（没学到就是 0）
local function learnedReserve()
  local best = 0
  for _, tp in ipairs(S.transposers) do
    if tp.reserve and tp.reserve > best then best = tp.reserve end
  end
  return best
end

function say(message)
  S.logs[#S.logs + 1] = {
    text = string.format("[%s] %s", os.date("%H:%M:%S"), tostring(message)),
  }
  while #S.logs > 300 do table.remove(S.logs, 1) end
  S.dirty = true
end

--- 一台机器最多显示多少行传感器内容（GT 的 info 列表可能很长）
local MACHINE_LINE_LIMIT = 12

--- 把已连接的 gt_machine 的名称 + getSensorInformation 收成可滚动的行
function refreshMachines()
  local out = {}
  local starts = {}
  for index, proxy in ipairs(S.machines) do
    local name = machineName(proxy)
    local address = proxyAddress(proxy)
    local managed = isManaged(proxy)

    starts[index] = #out + 1
    local bound = boundTransposer(address)
    local locked = address and S.locked[address]
    local coords = address and S.machineCoords[address]

    out[#out + 1] = {
      text = string.format("%s #%d  %s  (%s)  %s %s%s",
          managed and "[x]" or "[ ]", index, name or "gt_machine",
          coordsText(coords),
          t("mach_linked"),
          bound and (shortAddr(bound.addr) .. "  (" .. tpCoordsText(bound) .. ")") or "-",
          locked and "  [锁]" or ""),
      role = (not managed) and "muted" or (locked and "warning" or "accent"),
      header = index,
    }

    local lines = sensorLines(proxy)
    if #lines == 0 then
      out[#out + 1] = { text = "    " .. t("mach_nosensor"), role = "disabled" }
    else
      for line = 1, math.min(#lines, MACHINE_LINE_LIMIT) do
        out[#out + 1] = { text = "    " .. lines[line], role = "text" }
      end
      if #lines > MACHINE_LINE_LIMIT then
        out[#out + 1] = {
          text = string.format("    … +%d", #lines - MACHINE_LINE_LIMIT),
          role = "disabled",
        }
      end
    end
    out[#out + 1] = { text = "", role = "text" }
  end

  S.machineLines = out
  S.machineStarts = starts
  S.machineRev = (S.machineRev or 0) + 1
  S.mtop = clamp(S.mtop, 1, math.max(1, #out))
  S.msel = clamp(S.msel, 1, math.max(1, #S.machines))
  S.dirty = true
end

local function detect()
  local list = {}
  for address in component.list("transposer") do
    list[#list + 1] = address
  end
  table.sort(list)

  S.transposers = {}
  local multi = 0

  for _, address in ipairs(list) do
    local ok, proxy = pcall(component.proxy, address)
    if ok and proxy then
      local tp = {
        addr = address, tran = proxy,
        in_side = nil, out_side = nil,
        cap = 0, amount = 0, last = 0,
        label = "", threshold = 0,
        -- 自动预留：从液位跳变反推「单次配方实际产出」
        prev = nil, jump = 0, deltas = {}, reserve = nil,
        -- 坐标（GT 组件才有 getCoordinates，拿不到就是 nil）
        x = nil, y = nil, z = nil,
      }

      local coords = proxyCoords(address)
      if coords then tp.x, tp.y, tp.z = coords.x, coords.y, coords.z end

      -- 单台参数（没设过就跟随全局默认）
      local params = S.tparams[address]
      if params then
        tp.recipe_out = params.recipe_out
        tp.interval = params.interval
        tp.net_limit = params.net_limit
      end

      local hatches, interfaces, others = {}, {}, {}
      for side = 0, 5 do
        local okName, name = pcall(proxy.getInventoryName, side)
        if okName and name then
          if name == "gt.blockmachines" then
            local okCap, cap = pcall(proxy.getTankCapacity, side, 1)
            if okCap and type(cap) == "number" and cap > 0 then
              hatches[#hatches + 1] = { side = side, cap = cap }
            end
          elseif name == "tile.fluid_interface" then
            interfaces[#interfaces + 1] = side
          else
            others[#others + 1] = side
          end
        end
      end

      -- 一个转运器边上若有两个 GT 仓（输入仓 + 输出仓），取容量最大的当输出仓
      table.sort(hatches, function(a, b) return a.cap > b.cap end)
      if hatches[1] then
        tp.in_side = hatches[1].side
        tp.cap = hatches[1].cap
      end
      if #hatches > 1 then multi = multi + 1 end

      tp.out_side = interfaces[1] or others[1]

      if tp.in_side and tp.out_side then
        S.transposers[#S.transposers + 1] = tp
      else
        say(tf("log_noside", shortAddr(address)))
      end
    end
  end

  S.machines = {}
  S.machineAddr = {}
  S.machineCoords = {}
  for address in component.list("gt_machine") do
    local ok, proxy = pcall(component.proxy, address)
    if ok and proxy then
      S.machines[#S.machines + 1] = proxy
      S.machineAddr[proxy] = address
      S.machineCoords[address] = proxyCoords(address)
    end
  end

  if multi > 0 then say(tf("log_multi", multi)) end
  recompute()
  say(tf("log_detect", #S.transposers, #S.machines))
  if #S.transposers == 0 then say(t("log_none")) end

  S.sel = clamp(S.sel, 1, math.max(1, #S.transposers))
  S.top = 1

  -- 清理失效绑定：转运器或主机已经不在了就丢掉
  local machineSet = {}
  for _, proxy in ipairs(S.machines) do
    local addr = proxyAddress(proxy)
    if addr then machineSet[addr] = true end
  end
  local drop = {}
  for tpAddr, machineAddr in pairs(S.bind) do
    if not transposerByAddr(tpAddr) or not machineSet[machineAddr] then
      drop[#drop + 1] = tpAddr
    end
  end
  for _, tpAddr in ipairs(drop) do S.bind[tpAddr] = nil end
  for machineAddr in pairs(S.locked) do
    if not machineSet[machineAddr] then S.locked[machineAddr] = nil end
  end
  S.machineCache = {}

  -- 找 ME 接口的 OC 组件（AE2 的 me_interface，或 GTNH 二合一接口的 fluid_interface）
  -- 一台电脑下可能挂着好几个不同的 AE 网络，全部收下，按坐标分给各自的转运器
  S.networks = {}
  for addr, kind in component.list() do
    if kind == "me_interface" or kind == "fluid_interface" then
      local c = proxyCoords(addr)
      S.networks[#S.networks + 1] = {
        addr = addr, kind = kind,
        x = c and c.x, y = c and c.y, z = c and c.z,
      }
    end
  end
  table.sort(S.networks, function(a, b) return tostring(a.addr) < tostring(b.addr) end)
  S.net = {}          -- 每个网络的缓存：addr -> { amounts, total, power, max, at }
  for _, tp in ipairs(S.transposers) do tp.netAddr = nil end

  refreshMachines()
  S.dirty = true
end

--=============================================================================
-- 业务：液位与转运
--=============================================================================
local function readLevel(tp)
  if not tp.in_side then
    tp.amount = 0
    return
  end
  local ok, tank = pcall(tp.tran.getFluidInTank, tp.in_side, 1)
  if not ok or not tank then return end

  local amount = tonumber(tank.amount) or 0
  if tank.label then tp.label = tank.label end
  if tank.name then tp.fluidName = tank.name end

  -- 液位自己上涨 = 产出了一批。跳变量就是这一批的实际产量，
  -- 正好是阈值公式里要减掉的那一项，比「配方产出 × 1001」更贴合实际倍率。
  local prev = tp.prev
  if prev and amount > prev and S.reserve_mode ~= "manual" then
    local delta = amount - prev
    -- 一上来涨得比正常一批多好几倍：这是玩家手动倒进去的，别当产出
    local expected = math.max(
        hostProduction(tp) or 0,
        (tp.jump and tp.jump) or 0,
        math.floor(tp.cap * 0.05))
    if expected > 0 and delta > expected * 3 then
      -- 手动补液：不记进跳变历史（否则预留量会跳成补液量、阈值直接崩）
      if S.threshold_mode == "reserve" then
        -- 「目标 − 预留」口径下阈值低于目标，得把保持位置挪到他倒的地方，
        -- 否则刚倒进去的会被立刻抽走；但不要低于原本的阈值（那样等于把水位钉死）
        local target = math.floor(tp.cap * S.target_pct / 100)
        local normal = math.max(0, target - reserveFor(tp))
        tp.holdAmount = math.max(normal, math.min(amount, target))
      end
      say(tf("log_manual_fill", shortAddr(tp.addr), compact(delta),
          compact(tp.holdAmount or amount)))
      recompute()
    else
      local deltas = tp.deltas
      deltas[#deltas + 1] = delta
      while #deltas > 8 do table.remove(deltas, 1) end
      tp.jump = delta

      local biggest = 0
      for _, value in ipairs(deltas) do
        if value > biggest then biggest = value end
      end
      local limit = math.floor(tp.cap * 0.45)
      if biggest > limit then biggest = limit end
      if biggest ~= tp.reserve then
        tp.reserve = biggest
        recompute()
      end
    end
  elseif prev and amount < prev then
    tp.jump = 0
    -- 被抽得明显低于「保持位置」，说明玩家又手动放掉了，回到正常控制
    if tp.holdAmount and amount < math.floor(tp.holdAmount * 0.6) then
      tp.holdAmount = nil
      recompute()
    end
  end

  tp.prev = amount
  tp.amount = amount
end

local function refreshLevels()
  for _, tp in ipairs(S.transposers) do readLevel(tp) end
end

--- 这台机器是不是被「输出仓满」停掉的（任意一个绑到它的转运器处于满仓停机状态）
local function stalledFor(machineAddr)
  if not machineAddr then return false end
  for tpAddr, bound in pairs(S.bind) do
    if bound == machineAddr then
      local tp = transposerByAddr(tpAddr)
      if tp and tp.stalled then return true end
    end
  end
  return false
end

--- 这台机器是不是被「网络存量上限」停掉的
local function netLimitedFor(machineAddr)
  if not machineAddr then return false end
  for tpAddr, bound in pairs(S.bind) do
    if bound == machineAddr then
      local tp = transposerByAddr(tpAddr)
      if tp and tp.netFull then return true end
    end
  end
  return false
end

--- 这台机器绑着的仓属于哪个流体分组
local function groupKeyForMachine(machineAddr)
  if not machineAddr then return nil end
  for tpAddr, bound in pairs(S.bind) do
    if bound == machineAddr then
      local tp = transposerByAddr(tpAddr)
      if tp then return groupKeyOf(tp) end
    end
  end
  return nil
end

--- 这台机器绑着的仓是不是属于「被关掉的分组」
local function groupOffFor(machineAddr)
  if not machineAddr then return false end
  for tpAddr, bound in pairs(S.bind) do
    if bound == machineAddr then
      local tp = transposerByAddr(tpAddr)
      if tp and not groupEnabled(groupKeyOf(tp)) then return true end
    end
  end
  return false
end

local function applyMachines(on)
  for _, proxy in ipairs(S.machines) do
    if isManaged(proxy) then
      local addr = proxyAddress(proxy)
      -- 全局要开，但这台的仓满了 / 网络到上限了 / 分组被关了 / 红石没信号，就单独把它停掉
      local allow = on
      if allow and stalledFor(addr) then allow = false end
      if allow and netLimitedFor(addr) then allow = false end
      if allow and groupOffFor(addr) then allow = false end
      if allow and not redstoneAllows(addr) then allow = false end
      pcall(proxy.setWorkAllowed, allow)
    end
  end
  S.applied = on
end

--- 转运只看「有没有手动暂停」：红石只管机器开不开，不再连带停转运
local function isActive()
  return S.running
end

--- 这台机器现在在干活吗？读不到就返回 nil（当作「不知道，照常转」）
local function machineActiveFor(machineAddr)
  local proxy = machineProxyByAddr(machineAddr)
  if not proxy then return nil end
  local ok, value = pcall(proxy.isMachineActive)
  if ok and type(value) == "boolean" then return value end
  return nil
end

--- 想转却一点都转不出去 = 目标收不下（AE 满 / 接口堵）
local STALL_LIMIT = 3

--- 跟随机器模式下，机器空闲时每隔多久瞅一眼它有没有开工
local IDLE_POLL = 3

--- 转一台：把高过阈值的部分转到接口，返回实际转走的量
local function transferOne(tp)
  readLevel(tp)
  if not (tp.in_side and tp.out_side and tp.amount > tp.threshold) then
    tp.last = 0
    tp.stallCount = 0
    return 0
  end

  local want = tp.amount - tp.threshold
  pcall(tp.tran.transferFluid, tp.in_side, tp.out_side, want)

  local ok, tank = pcall(tp.tran.getFluidInTank, tp.in_side, 1)
  local actual = want
  if ok and tank then
    actual = tp.amount - (tonumber(tank.amount) or tp.amount)
    if actual < 0 then actual = 0 end
    tp.amount = tonumber(tank.amount) or tp.amount
  end
  tp.last = actual

  if actual > 0 then
    tp.stallCount = 0
  else
    tp.stallCount = (tp.stallCount or 0) + 1
  end

  return actual
end

--- 补液：把 AE 里的同种流体倒回输出仓，让它重新落到「下一批刚好命中 50%」的位置。
--- 补到阈值而不是目标 50%：补到 50% 的话会被下一次正常转运立刻抽走，来回打架。
--- 返回实际补进去的量（没有缺口 / 补不动就是 0）
local function topUpOne(tp)
  if not S.topup then return 0 end
  if not (tp.in_side and tp.out_side) then return 0 end
  if tp.netFull then return 0 end        -- 网络已到上限，不该再往里灌

  readLevel(tp)
  -- 只在明显低于阈值时才补，避免在边界上反复补/抽
  local want = tp.threshold - tp.amount
  local margin = math.floor(tp.cap * 0.02)
  if want <= margin then return 0 end
  if want > tp.cap then want = tp.cap end

  local moved = 0
  local ok = pcall(tp.tran.transferFluid, tp.out_side, tp.in_side, want)
  if ok then
    local okTank, tank = pcall(tp.tran.getFluidInTank, tp.in_side, 1)
    if okTank and tank then
      local now = tonumber(tank.amount) or tp.amount
      moved = now - tp.amount
      if moved < 0 then moved = 0 end
      tp.amount = now
      if tank.label then tp.label = tank.label end
      if tank.name then tp.fluidName = tank.name end
      -- 关键：补进来的液体会被当成「刚产出一批」，把跳变学习带偏（预留量变成补液量，
      -- 阈值直接掉一半）。补完把 prev 同步掉，这次上涨不算产出。
      tp.prev = tp.amount
    end
  end

  if moved > 0 then
    tp.toppedAt = S.now or 0    say(tf("log_topup", shortAddr(tp.addr), compact(moved), compact(tp.amount)))
    S.dirty = true
  end
  return moved
end

--- ME 网络里的流体名统一成小写、去掉 gregtech: 前缀
local function normFluidName(name)
  if not name then return nil end
  return (tostring(name):lower():gsub("^gregtech:", ""))
end

--- 这台转运器归哪个 ME 网络管：
--- 只有一块接口就用它；有多块就按坐标找最近的（转运器旁边那块），差太远就退回第一块
local function networkFor(tp)
  local list = S.networks or {}
  if #list == 0 then return nil end

  if tp and tp.netAddr then
    for _, net in ipairs(list) do
      if net.addr == tp.netAddr then return net end
    end
  end

  if #list == 1 then
    if tp then tp.netAddr = list[1].addr end
    return list[1]
  end

  if tp and tp.x and tp.y and tp.z then
    local best, bestDist
    for _, net in ipairs(list) do
      if net.x and net.y and net.z then
        local dist = math.abs(net.x - tp.x) + math.abs(net.y - tp.y) + math.abs(net.z - tp.z)
        if not bestDist or dist < bestDist then best, bestDist = net, dist end
      end
    end
    if best and bestDist and bestDist <= 2 then
      tp.netAddr = best.addr
      return best
    end
  end

  if tp then tp.netAddr = list[1].addr end
  if tp and #list > 1 and not tp.netWarned then
    tp.netWarned = true
    say(tf("log_net_ambiguous", shortAddr(tp.addr)))
  end
  return list[1]
end

--- 某个网络的缓存（没读过就 nil）
local function netDataOf(net)
  if not net then return nil end
  return S.net[net.addr]
end

--- 读一个 ME 网络的流体存量 + 电量
--- AE2 的 OC 接口只给「存量」，没有容量/剩余空间，所以满没满还得看转不转得动
local function refreshNetwork(net, now)
  if not net then return end

  local entry = S.net[net.addr] or {}
  S.net[net.addr] = entry

  local ok, list = pcall(component.invoke, net.addr, "getFluidsInNetwork")
  if ok and type(list) == "table" then
    local map, total = {}, 0
    for _, item in ipairs(list) do
      if type(item) == "table" then
        local amount = tonumber(item.size or item.amount) or 0
        local name = normFluidName(item.name)
        if name then map[name] = (map[name] or 0) + amount end
        -- 也按显示名记一份：有些机器只给 label 不给注册名
        if item.label then
          map["@" .. tostring(item.label):lower()] = amount
        end
        total = total + amount
      end
    end
    entry.amounts = map
    entry.total = total
  end

  -- 网络没电时 AE 一样不收东西，停机时能区分「没电」和「满了」
  local okPower, stored = pcall(component.invoke, net.addr, "getStoredPower")
  if okPower and type(stored) == "number" then entry.power = stored end
  local okMax, maxStored = pcall(component.invoke, net.addr, "getMaxStoredPower")
  if okMax and type(maxStored) == "number" then entry.max = maxStored end

  entry.at = now or 0
end

--- 把当前所有网络都刷一遍（数量一般就一两块）
local function refreshAllNetworks(now)
  for _, net in ipairs(S.networks or {}) do
    pcall(refreshNetwork, net, now)
  end
end

--- 多块接口时，给网络标个序号，方便看出这台走的是哪个 AE
local function netTag(tp)
  local nets = S.networks or {}
  if #nets <= 1 then return "" end
  local net = networkFor(tp)
  for index, item in ipairs(nets) do
    if item == net then return "#" .. index end
  end
  return ""
end

--- 这台转运器里的流体在「它自己的」ME 网络里有多少（读不到就 nil）
local function netAmountFor(tp)
  if not tp then return nil end
  local entry = netDataOf(networkFor(tp))
  if not entry or not entry.at then return nil end
  local amounts = entry.amounts or {}

  local name = normFluidName(tp.fluidName)
  if name and amounts[name] then return amounts[name] end

  if tp.label and tp.label ~= "" then
    local byLabel = amounts["@" .. tostring(tp.label):lower()]
    if byLabel then return byLabel end
  end

  -- 名字对不上（标签 vs 注册名）时，网络里只有一种流体就用它
  local count, only = 0, nil
  for _, amount in pairs(amounts) do
    count = count + 1
    only = amount
  end
  if count == 1 then return only end

  return nil
end

--- 网络存量上限：到了就停这台机器，降回 95% 再放开（避免在阈值附近反复开关）
local function updateNetLimits()
  local changed = false

  for _, tp in ipairs(S.transposers) do
    local limit = tp.net_limit

    if limit and limit > 0 then
      local amount = netAmountFor(tp)
      if amount then
        local machineAddr = S.bind[tp.addr]

        if not tp.netFull and amount >= limit then
          tp.netFull = true
          changed = true
          if machineAddr then
            say(tf("log_net_limit", shortAddr(tp.addr), compact(amount),
                compact(limit), machineNameByAddr(machineAddr)))
          else
            say(tf("log_net_limit_nomachine", shortAddr(tp.addr), compact(amount)))
          end
        elseif tp.netFull and amount <= limit * 0.95 then
          tp.netFull = false
          changed = true
          say(tf("log_net_resume", shortAddr(tp.addr), compact(amount)))
        end
      end
    elseif tp.netFull then
      tp.netFull = nil
      changed = true
    end
  end

  if changed then
    applyMachines(isActive())
    S.dirty = true
  end
end

--- 满仓轮询：连续几次想转却转不出去就停这台机器，能转了再放开
local function updateStalls()
  local changed = false

  for _, tp in ipairs(S.transposers) do
    local count = tp.stallCount or 0

    if not tp.stalled and count >= STALL_LIMIT then
      tp.stalled = true
      changed = true
      local machineAddr = S.bind[tp.addr]
      local network = netAmountFor(tp)
      local data = netDataOf(networkFor(tp))
      -- 网络没电也会表现成「转不出去」，日志里分开说
      local reason
      if data and data.power and data.power <= 0 then
        reason = t("stall_nopower")
      else
        reason = tf("stall_full", network and (compact(network) .. " L") or "-")
      end
      if machineAddr then
        say(tf("log_stall", shortAddr(tp.addr), reason, machineNameByAddr(machineAddr)))
      else
        say(tf("log_stall_nomachine", shortAddr(tp.addr)))
      end
    elseif tp.stalled and count == 0 then
      tp.stalled = false
      changed = true
      say(tf("log_unstall", shortAddr(tp.addr)))
    end
  end

  if changed then
    applyMachines(isActive())
    S.dirty = true
  end
end

--- 记账 + 写日志（只在真转走东西时调用）
local function recordMove(moved)
  if moved <= 0 then return end
  S.totals.last = moved
  S.totals.sum = S.totals.sum + moved
  S.totals.ticks = S.totals.ticks + 1
  say(tf("log_move", compact(moved), compact(S.totals.sum)))
  S.dirty = true
end

--- 手动转运：only 指定的那一台，nil 表示全部（分组关掉的不转）
local function moveFluid(only)
  local moved = 0
  for _, tp in ipairs(S.transposers) do
    if (not only or tp == only) and groupEnabled(groupKeyOf(tp)) then
      moved = moved + transferOne(tp)
    end
  end
  recordMove(moved)
  updateStalls()
  S.dirty = true
end

--- 最早该轮询的那台的时间（没有转运器时返回 nil）
local function nextDueAt()
  local soonest
  for _, tp in ipairs(S.transposers) do
    local at = tp.nextAt or 0
    if not soonest or at < soonest then soonest = at end
  end
  return soonest
end

--- 读所有红石端口：这边只判断「有没有信号」，不去驱动红石
local function readRedstone()
  for _, port in ipairs(S.rsPorts or {}) do
    local ok, signals = pcall(port.proxy.getInput)
    if ok and type(signals) == "table" then
      local on = false
      for side = 0, 5 do
        if (signals[side] or 0) > 0 then
          on = true
          break
        end
      end
      port.on = on
    else
      port.on = true          -- 读不到就当有信号，别把机器锁死
    end
  end
end

--- 全局端口 = 没有被任何分组占用的第一块
function globalPort()
  for _, port in ipairs(S.rsPorts or {}) do
    local used = false
    for _, addr in pairs(S.groupPort or {}) do
      if addr == port.addr then used = true break end
    end
    if not used then return port end
  end
  return nil
end

--- 这台机器的红石放行条件
--- 分组分配了端口就只看那个端口；否则看全局端口；一个端口都没有就放行
function redstoneAllows(machineAddr)
  local key = groupKeyForMachine(machineAddr)
  if key and S.groupPort[key] then
    for _, port in ipairs(S.rsPorts or {}) do
      if port.addr == S.groupPort[key] then return port.on and true or false end
    end
    return true                -- 分配过但端口不见了，别卡死
  end
  local global = globalPort()
  if global then return global.on and true or false end
  return true
end

local function setupRedstone()
  S.rsPorts = {}
  for address in component.list("redstone") do
    local ok, proxy = pcall(component.proxy, address)
    if ok and proxy then
      S.rsPorts[#S.rsPorts + 1] = { addr = address, proxy = proxy, on = true }
    end
  end
  table.sort(S.rsPorts, function(a, b) return tostring(a.addr) < tostring(b.addr) end)

  if #S.rsPorts == 0 then
    say(t("log_noredstone"))
  elseif #S.rsPorts == 1 then
    say(t("log_redstone"))
  else
    say(tf("log_redstones", #S.rsPorts))
  end
  readRedstone()
end

--=============================================================================
-- 布局
--=============================================================================
local LAYOUT = {}

function relayout(width, height)
  W, H = width, height
  LAYOUT.tabbar = rect(1, 1, W, 1)

  local bodyY = 2
  local bodyH = math.max(3, H - 1)
  LAYOUT.body = rect(1, bodyY, W, bodyH)
  LAYOUT.page = rect(1, bodyY, W, bodyH)

  if S.page ~= "overview" then
    LAYOUT.control, LAYOUT.log, LAYOUT.vats = nil, nil, nil
    LAYOUT.detail, LAYOUT.machine = nil, nil
    return
  end

  local count = #S.transposers

  -- 小屏：只放列表 + 日志
  if H < 20 or W < 60 then
    local listH = clamp(bodyH - 7, 5, bodyH)
    LAYOUT.control, LAYOUT.detail, LAYOUT.machine = nil, nil, nil
    LAYOUT.vats = rect(1, bodyY, W, listH)
    LAYOUT.log = rect(1, bodyY + listH + 1, W, math.max(3, bodyH - listH - 1))
    return
  end

  local leftW = clamp(math.floor(W * 0.32), 28, 46)
  leftW = math.min(leftW, W - 40)

  local rightX = leftW + 2
  local rightW = math.max(20, W - rightX + 1)

  local controlH = 15
  if controlH > bodyH - 5 then controlH = math.max(6, bodyH - 5) end
  local logH = math.max(3, bodyH - controlH - 1)

  LAYOUT.control = rect(1, bodyY, leftW, controlH)
  LAYOUT.log = rect(1, bodyY + controlH + 1, leftW, logH)

  -- 右侧：列表 / 详情 / 主机数据
  local detailH = 5
  local vatsNeed = clamp(3 + math.max(1, count), 8, bodyH - detailH - 1)
  local machineH = 0
  local remain = bodyH - vatsNeed - detailH - 2
  if remain >= 6 then machineH = math.min(remain, 18) end

  local vatsH = machineH > 0 and (bodyH - detailH - 2 - machineH) or (bodyH - detailH - 1)
  if vatsH < 6 then vatsH = 6 end

  LAYOUT.vats = rect(rightX, bodyY, rightW, vatsH)
  LAYOUT.detail = rect(rightX, bodyY + vatsH + 1, rightW, detailH)
  if machineH > 0 then
    LAYOUT.machine = rect(rightX, bodyY + vatsH + detailH + 2, rightW, machineH)
  else
    LAYOUT.machine = nil
  end
end

--=============================================================================
-- 组件框架（key / rect / fingerprint / draw / hitbox）
--=============================================================================
local renderer = {
  fingerprints = {},
  boxesByKey = {},
  boxes = {},
  forceAll = true,
}

function invalidate(key)
  if key then
    renderer.fingerprints[key] = nil
  else
    renderer.forceAll = true
  end
  -- 整块重画时，行级缓存也要作废
  S.epoch = (S.epoch or 0) + 1
  if painter then painter:reset() end
end

local function hitTest(x, y)
  for _, box in ipairs(renderer.boxes) do
    if inside(box.rect, x, y) then return box.action end
  end
  return nil
end

--=============================================================================
-- 语义小工具
--=============================================================================
local function fillRole(tp)
  local ratio = (tp.cap > 0) and (tp.amount / tp.cap) or 0
  local delta = math.abs(ratio * 100 - S.target_pct)
  if delta <= 1.58 then return "barOk" end
  if delta <= 6 then return "barWarn" end
  return "barDanger"
end

local function stateText()
  if not S.running then return t("st_pause"), "warning" end
  return t("st_run"), "success"
end

--- 当前选中的这台，真正决定它机器能不能开的红石端口（没绑定就是全局端口）
local function activePortFor(tp)
  local key = tp and groupKeyOf(tp) or nil
  local assigned = key and S.groupPort[key] or nil
  if assigned then
    for _, port in ipairs(S.rsPorts or {}) do
      if port.addr == assigned then return port, key end
    end
    return nil, key
  end
  return globalPort(), nil
end

local function redstoneText()
  local ports = S.rsPorts or {}
  if #ports == 0 then return t("rs_none"), "disabled" end

  local tp = S.transposers[S.sel]
  local port, key = activePortFor(tp)
  if port then
    local text = port.on and t("rs_on") or t("rs_off")
    if key then text = t("rs_group") .. " " .. text end
    return text, port.on and "success" or "danger"
  end

  -- 这台没分配端口，但有分组分配过：说明它走的是全局
  if key and S.groupPort[key] == nil then
    local global = globalPort()
    if global then
      return (global.on and t("rs_on") or t("rs_off")), global.on and "success" or "danger"
    end
  end

  return t("rs_none"), "disabled"
end

--=============================================================================
-- 组件：页签
--=============================================================================
local function tabbarComponent(p)
  local box = LAYOUT.tabbar

  local function fingerprint()
    local parts = { S.lang, S.page, box.w }
    return table.concat(parts, "\x1f")
  end

  local function draw(ctx)
    p:fill(box, "menu")

    local tabs = {
      { key = "overview", label = t("tab_overview") },
      { key = "machines", label = t("tab_machines") },
      { key = "settings", label = t("tab_settings") },
      { key = "help",     label = t("tab_help") },
    }

    local x = 1
    local title = " " .. t("app_title") .. " "
    if p:measure(title) + 24 < box.w then
      p:text(1, 1, title, "muted", "menu")
      x = p:measure(title) + 1
    end

    for _, tab in ipairs(tabs) do
      local text = " " .. tab.label .. " "
      local width = p:measure(text)
      if x + width <= box.w then
        local chip = rect(x, 1, width, 1)
        local active = (S.page == tab.key)
        p:button(chip, text, false, false,
            active and "accent" or "text",
            active and "chipActive" or "chip")
        ctx.hitBoxes[#ctx.hitBoxes + 1] = { action = { type = "page", page = tab.key }, rect = chip }
        x = x + width + 1
      end
    end

    local hint = t("hint_tabs")
    if x + p:measure(hint) + 3 <= box.w then
      p:textRight(2, 1, box.w - 2, hint, "muted", "menu")
    end
  end

  return { key = "tabbar", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 组件：控制面板
--=============================================================================
local function controlComponent(p)
  local box = LAYOUT.control
  if not box or box.w < 16 or box.h < 8 then return nil end

  local function fingerprint()
    local st, rs = stateText(), redstoneText()
    local tp = S.transposers[S.sel]
    return table.concat({
      S.lang, box.w, box.h, S.running and "1" or "0",
      tostring(#(S.rsPorts or {})), st, rs, S.reserve_mode, tostring(S.sel),
      string.format("%.2f", S.target_pct), tostring(S.interval),
      tostring(intervalOf(tp)), tostring(tp and tp.recipe_out or false),
      tostring(hostProduction(tp) or false),
      tostring(learnedReserve()), tostring(S.totals.sum), tostring(S.totals.ticks),
    }, "\x1f")
  end

  local function reserveText()
    local tp = S.transposers[S.sel]
    if S.reserve_mode == "manual" then
      return "手动 " .. compact(manualReserve(tp)) .. " L"
    end
    local host = hostProduction(tp)
    if host then return t("reserve_host") .. " " .. compact(host) .. " L" end
    local learned = learnedReserve()
    if learned > 0 then return "自动 " .. compact(learned) .. " L" end
    return "自动 " .. t("learn_none")
  end

  local function draw(ctx)
    p:panel(box, t("p_control"))
    local innerX = box.x + 2
    local innerW = box.w - 4
    local y = box.y + 1

    local st, stRole = stateText()
    local rs, rsRole = redstoneText()
    local tp = S.transposers[S.sel]
    local rows = {
      { t("lbl_state"), st, stRole },
      { t("lbl_redstone"), rs, rsRole },
      { t("lbl_target"), string.format("%.2f%%", S.target_pct), "text" },
      { t("lbl_interval"), fmt(intervalOf(tp)) .. " s"
          .. ((tp and tp.interval) and " *" or "")
          .. ((S.trigger_mode == "machine" and tp and S.bind[tp.addr])
              and (" " .. t("trigger_machine_short")) or ""), "text" },
      { t("lbl_reserve"), reserveText(), "text" },
      { t("lbl_total"), string.format("%s L ×%s", compact(S.totals.sum), fmt(S.totals.ticks)), "accent" },
    }

    local labelW = math.min(10, math.max(6, math.floor(innerW * 0.38)))
    for _, row in ipairs(rows) do
      if y > box.y + box.h - 2 then break end
      p:text(innerX, y, row[1], "muted", "surface", labelW)
      p:text(innerX + labelW, y, row[2], row[3], "surface", innerW - labelW)
      y = y + 1
    end

    -- 按钮：2×2 + 一行全宽。行距 2，否则相邻两行的按钮底色会连成一整块
    local buttons = {
      { action = "toggle", label = S.running and t("btn_pause") or t("btn_resume"), role = "warning" },
      { action = "move",   label = t("btn_move"),   role = "accent", needActive = true },
      { action = "rescan", label = t("btn_rescan"), role = "text" },
      { action = "clear",  label = t("btn_clear"),  role = "text" },
      { action = "quit",   label = t("btn_quit"),   role = "danger" },
    }

    local gridW = math.max(8, box.w - 6)
    local halfW = math.max(6, math.floor((gridW - 1) / 2))
    local stride = 2
    local blockH = 1 + stride * 2
    local startY = box.y + box.h - 1 - blockH
    if startY < y + 1 then
      stride = 1
      blockH = 3
      startY = box.y + box.h - 1 - blockH
      if startY < y + 1 then startY = y + 1 end
    end

    local function drawButton(item, x, yy, width)
      if yy > box.y + box.h - 2 then return end
      local b = rect(x, yy, width, 1)
      local disabled = (item.needActive == true) and not isActive()
      p:button(b, item.label, false, disabled, item.role, "chip")
      if not disabled then
        ctx.hitBoxes[#ctx.hitBoxes + 1] = { action = { type = "action", name = item.action }, rect = b }
      end
    end

    drawButton(buttons[1], box.x + 3, startY, halfW)
    drawButton(buttons[2], box.x + 3 + halfW + 1, startY, gridW - halfW - 1)
    drawButton(buttons[3], box.x + 3, startY + stride, halfW)
    drawButton(buttons[4], box.x + 3 + halfW + 1, startY + stride, gridW - halfW - 1)
    drawButton(buttons[5], box.x + 3, startY + stride * 2, gridW)
  end

  return { key = "control", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 组件：输出仓列表
--=============================================================================
local function columnLayout(innerW)
  -- 窄屏先砍列：地址 → 流体 → 阈值/本次，宽度让给液位条
  local hasAddr = innerW >= 56
  local hasFluid = innerW >= 104
  local hasThr = innerW >= 74
  local hasLast = innerW >= 94
  local widths = {
    no = 3,
    addr = hasAddr and 8 or 0,
    fluid = hasFluid and 12 or 0,
    pct = 7,
    amt = 16,
    thr = hasThr and 12 or 0,
    last = hasLast and 10 or 0,
  }
  widths.hasAddr = hasAddr
  widths.hasFluid = hasFluid
  local fixed = widths.no + widths.addr + widths.fluid + widths.pct + widths.amt
                + widths.thr + widths.last + 3
  widths.bar = math.max(8, innerW - fixed)
  return widths
end

--=============================================================================
-- 分组：按流体类型归组，筛选显示 + 组内批量管理
--=============================================================================
--- 分组键：按输出仓里的流体显示名分组，读不到就归到「未识别」
function groupKeyOf(tp)
  local label = tp and tp.label
  if label and label ~= "" then return label end
  return t("group_unknown")
end

--- 这一组的转运开关
function groupEnabled(key)
  return not (key and S.groupOff[key])
end

--- 当前筛选下可见的「原始下标」列表（选中行 / 滚动都按这个列表算）
local function viewIndices()
  local out = {}
  for index, tp in ipairs(S.transposers) do
    if not S.groupFilter or groupKeyOf(tp) == S.groupFilter then
      out[#out + 1] = index
    end
  end
  return out
end

--- 分组汇总（按出现顺序）
local function groupSummary()
  local order, map = {}, {}
  for _, tp in ipairs(S.transposers) do
    local key = groupKeyOf(tp)
    local entry = map[key]
    if not entry then
      entry = { key = key, count = 0, amount = 0, cap = 0, last = 0 }
      map[key] = entry
      order[#order + 1] = entry
    end
    entry.count = entry.count + 1
    entry.amount = entry.amount + (tp.amount or 0)
    entry.cap = entry.cap + (tp.cap or 0)
    if tp.last and tp.last > 0 then entry.last = entry.last + tp.last end
  end
  return order, map
end

local function vatsRowCount()
  local box = LAYOUT.vats
  if not box then return 1 end
  return math.max(1, box.h - 3)
end

--- 在「可见视图」里上下移动选中行（会跟着滚动）
local function moveSelection(delta)
  local view = viewIndices()
  if #view == 0 then return end

  local pos = 1
  for index, raw in ipairs(view) do
    if raw == S.sel then pos = index break end
  end

  pos = clamp(pos + delta, 1, #view)
  S.sel = view[pos]

  local rows = vatsRowCount()
  if pos < S.top then S.top = pos end
  if pos > S.top + rows - 1 then S.top = pos - rows + 1 end
  S.dirty = true
end

--- 切换分组筛选：全部 → 组1 → 组2 … → 全部
local function cycleGroupFilter()
  local groups = groupSummary()
  local current = S.groupFilter
  local nextKey

  if not current then
    nextKey = groups[1] and groups[1].key or nil
  else
    local found = false
    for _, entry in ipairs(groups) do
      if found then nextKey = entry.key break end
      if entry.key == current then found = true end
    end
  end

  S.groupFilter = nextKey
  S.top = 1
  local view = viewIndices()
  if #view > 0 then S.sel = view[1] end

  S.dirty = true
  say(nextKey and tf("log_group", nextKey, #view) or t("log_group_all"))
end

--- 切换某组的转运开关：关掉的组不转运、绑定的机器也会停
local function toggleGroup(key)
  if not key then return end
  S.groupOff[key] = (not S.groupOff[key]) or nil
  saveConfig()
  applyMachines(isActive())
  S.dirty = true
  say(tf(S.groupOff[key] and "log_group_off" or "log_group_on", key))
end

--- 当前该操作哪一组：有筛选就用筛选的，否则用选中那台所在的组
local function currentGroupKey()
  if S.groupFilter then return S.groupFilter end
  local tp = S.transposers[S.sel]
  return tp and groupKeyOf(tp) or nil
end

--- 给当前分组换一个专属红石端口：无 → 端口1 → 端口2 … → 无
local function cycleGroupPort()
  local key = currentGroupKey()
  if not key then
    say(t("log_no_group"))
    return
  end
  local ports = S.rsPorts or {}
  if #ports == 0 then
    say(t("log_no_port"))
    return
  end

  local current = S.groupPort[key]
  local nextAddr
  if not current then
    nextAddr = ports[1].addr
  else
    for index, port in ipairs(ports) do
      if port.addr == current then
        nextAddr = ports[index + 1] and ports[index + 1].addr or nil
        break
      end
    end
  end

  S.groupPort[key] = nextAddr
  saveConfig()
  applyMachines(isActive())
  S.dirty = true

  if nextAddr then
    local label = "?"
    for index, port in ipairs(ports) do
      if port.addr == nextAddr then label = "#" .. index break end
    end
    say(tf("log_group_port", key, label))
  else
    say(tf("log_group_port_none", key))
  end
end

--- 一行要画成什么样（内容指纹）：只有显示文本变了才重画这一行
local function rowKey(tp, selected, cols, y, seq)
  local pct = (tp.cap > 0) and (tp.amount / tp.cap * 100) or 0
  return table.concat({
    tostring(seq), tostring(y), tostring(selected),
    tostring(cols.fluid), tostring(cols.thr),
    tp.addr, compact(tp.amount), compact(tp.cap),
    string.format("%.1f", pct),
    (tp.last > 0) and compact(tp.last) or "-",
    tostring(tp.stalled or false), tostring(tp.netFull or false),
    tp.label or "",
  }, "\x1f")
end

--- 行级缓存：内容没变的行整行跳过，省掉刷新时的绝大部分 gpu 调用
local ROW_CACHE = {}
--- 条形缓存：记住每行上次画到第几格，只补画变化的那段
local BAR_CACHE = {}
--- 面板每重铺一次边框就 +1，行缓存跟着作废
local VROW_SEQ = 0

local function vatsComponent(p)
  local box = LAYOUT.vats
  if not box or box.w < 20 or box.h < 4 then return nil end
  local innerX = box.x + 2
  local innerW = box.w - 4
  local cols = columnLayout(innerW)
  local rowCount = vatsRowCount()
  local view = viewIndices()
  S.top = clamp(S.top, 1, math.max(1, #view - rowCount + 1))

  local function fingerprint()
    local parts = { S.lang, box.w, box.h, S.top, S.sel, tostring(S.groupFilter) }
    for pos = 1, math.min(#view, rowCount) do
      local index = view[S.top + pos - 1]
      if not index then break end
      parts[#parts + 1] = rowKey(S.transposers[index], index == S.sel, cols, pos)
    end
    return table.concat(parts, "\x1f")
  end

  local function draw(ctx)
    local title
    if S.groupFilter then
      local offTag = groupEnabled(S.groupFilter) and "" or (" " .. t("group_off_tag"))
      title = string.format("%s · %s%s (%d/%d)", t("p_vats"), S.groupFilter, offTag,
          #view, #S.transposers)
    else
      title = string.format("%s  (%d)", t("p_vats"), #S.transposers)
    end
    if p:panel(box, title, #view .. ":" .. S.top) then
      -- 边框重铺过，说明整块被清掉了，行缓存作废
      VROW_SEQ = VROW_SEQ + 1
      ROW_CACHE = {}
      BAR_CACHE = {}
    end

    local y = box.y + 1

    -- 分组条：每组的开关状态，点一下就是开/关
    local groups = groupSummary()
    if #groups >= 2 and box.h >= 9 then
      local x = innerX
      local limit = box.x + box.w - 3
      for _, entry in ipairs(groups) do
        local on = groupEnabled(entry.key)
        local text = string.format("%s %s %d", on and "✓" or "✗", entry.key, entry.count)
        local width = p:measure(text) + 2
        if x + width > limit then break end
        local chip = rect(x, y, width, 1)
        p:button(chip, text, false, false, on and "text" or "danger",
            on and "chip" or "chipActive")
        ctx.hitBoxes[#ctx.hitBoxes + 1] = {
          action = { type = "group", key = entry.key },
          rect = chip,
        }
        x = x + width + 1
      end
      y = y + 1
    end

    p:text(innerX, y, t("hdr_no"), "muted", "surface", cols.no)
    local xAddr = innerX + cols.no
    if cols.addr > 0 then
      p:text(xAddr, y, t("hdr_addr"), "muted", "surface", cols.addr)
    end
    local xFluid = xAddr + cols.addr
    if cols.fluid > 0 then
      p:text(xFluid, y, " " .. t("hdr_fluid"), "muted", "surface", cols.fluid)
    end
    local xBar = xFluid + cols.fluid
    p:text(xBar, y, (cols.bar >= 12) and t("hdr_bar") or t("hdr_bar_short"),
        "muted", "surface", cols.bar)
    local xPct = xBar + cols.bar
    p:text(xPct, y, t("hdr_pct"), "muted", "surface", cols.pct)
    local xAmt = xPct + cols.pct
    p:text(xAmt, y, t("hdr_amt"), "muted", "surface", cols.amt)
    local xThr = xAmt + cols.amt
    if cols.thr > 0 then
      p:text(xThr, y, t("hdr_thr"), "muted", "surface", cols.thr)
    end
    if cols.last > 0 then
      p:text(xThr + cols.thr, y, t("hdr_last"), "muted", "surface", cols.last)
    end

    y = y + 1
    local count = #S.transposers
    if count == 0 then
      p:text(innerX, y + 1, t("empty_hint"), "warning", "surface", innerW)
      return
    end
    if #view == 0 then
      p:text(innerX, y + 1, t("group_empty"), "warning", "surface", innerW)
      return
    end

    for pos = S.top, #view do
      if y > box.y + box.h - 2 then break end
      local index = view[pos]
      local tp = S.transposers[index]
      local selected = (index == S.sel)
      -- 内容没变就整行跳过（命中框照旧登记，触摸不受影响）
      local key = rowKey(tp, selected, cols, y, VROW_SEQ)
      if ROW_CACHE[index] ~= key then
        ROW_CACHE[index] = key
        local bg = selected and "cellSelected" or "surface"
        if selected then p:fill(rect(innerX - 1, y, innerW + 2, 1), bg) end

        p:text(innerX, y, string.format("%2d", index), selected and "accent" or "muted", bg, cols.no)
        if cols.addr > 0 then
          p:text(xAddr, y, shortAddr(tp.addr), "text", bg, cols.addr)
        end
        if cols.fluid > 0 then
          p:text(xFluid, y, " " .. (tp.label ~= "" and tp.label or "-"), "text", bg, cols.fluid)
        end

        local ratio = (tp.cap > 0) and (tp.amount / tp.cap) or 0
        local bar = BAR_CACHE[index]
        if not bar or bar.epoch ~= VROW_SEQ or bar.y ~= y or bar.width ~= cols.bar then
          bar = { epoch = VROW_SEQ, y = y, width = cols.bar }
          BAR_CACHE[index] = bar
        end
        bar.filled = p:barDelta(rect(xBar, y, cols.bar, 1), ratio,
            fillRole(tp), "barTrack", bar.filled)

        -- 阈值刻度：目标% 在条上的位置
        local mark = math.floor(S.target_pct / 100 * cols.bar + 0.5)
        if mark > 0 and mark < cols.bar then
          local filled = math.floor(cols.bar * ratio)
          p:text(xBar + mark - 1, y, "│", "barMark",
              mark <= filled and fillRole(tp) or "barTrack")
        end

        local pctText = string.format("%5.1f%%", ratio * 100)
        local stopped = tp.stalled or tp.netFull
        if stopped then pctText = pctText .. "!" end
        p:text(xPct, y, pctText, stopped and "danger" or fillRole(tp), bg, cols.pct)
        p:text(xAmt, y, compact(tp.amount) .. "/" .. compact(tp.cap), "text", bg, cols.amt)
        if cols.thr > 0 then
          p:text(xThr, y, compact(tp.threshold), "muted", bg, cols.thr)
        end
        if cols.last > 0 then
          p:text(xThr + cols.thr, y,
              (tp.last > 0) and compact(tp.last) or "-",
              (tp.last > 0) and "success" or "disabled", bg, cols.last)
        end
      end

      ctx.hitBoxes[#ctx.hitBoxes + 1] = {
        action = { type = "select", index = index },
        rect = rect(innerX - 1, y, innerW + 2, 1),
      }
      y = y + 1
    end

    if #view > rowCount then
      local hint = string.format("%d-%d/%d ", S.top,
          math.min(#view, S.top + rowCount - 1), #view)
      p:textRight(2, box.y, box.w - 4, hint, "muted", "surface")
    end
  end

  return { key = "vats", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 组件：选中详情
--=============================================================================
local function detailComponent(p)
  local box = LAYOUT.detail
  if not box or box.w < 20 or box.h < 4 then return nil end
  local tp = S.transposers[S.sel]

  local function fingerprint()
    if not tp then
      return table.concat({ S.lang, box.w, "none" }, "\x1f")
    end
    return table.concat({
      S.lang, box.w, tp.addr, tostring(tp.amount), tostring(tp.cap),
      tostring(tp.threshold), tostring(tp.in_side), tostring(tp.out_side),
      tostring(tp.last), tp.label, tostring(tp.stalled),
      tostring(netAmountFor(tp) or ""),
    }, "\x1f")
  end

  local function draw()
    p:panel(box, t("p_detail"))
    local innerX = box.x + 2
    local innerW = box.w - 4
    local y = box.y + 1

    if not tp then
      p:text(innerX, y, t("det_none"), "muted", "surface", innerW)
      return
    end

    local ratio = (tp.cap > 0) and (tp.amount / tp.cap) or 0
    local header = string.format("#%d  %s   %s", S.sel, tostring(tp.addr),
        (tp.label ~= "" and tp.label or "-"))

    local tags = {}
    if tp.stalled then tags[#tags + 1] = t("stall_tag") end
    if tp.netFull then tags[#tags + 1] = t("net_full_tag") end
    if tp.holdAmount then
      tags[#tags + 1] = string.format("%s %.1f%%", t("det_hold"),
          (tp.cap > 0) and (tp.holdAmount / tp.cap * 100) or 0)
    end
    if #tags > 0 then header = header .. "   " .. table.concat(tags, " · ") end

    local alarm = tp.stalled or tp.netFull
    p:text(innerX, y, header, alarm and "danger" or "accent", "surface", innerW)
    y = y + 1

    local function num(v)
      return (innerW >= 60) and fmt(v) or compact(v)
    end

    local sideText = string.format("%s→%s",
        tostring(tp.in_side or "-"), tostring(tp.out_side or "-"))
    if tp.x then sideText = sideText .. "  @" .. tpCoordsText(tp) end

    p:text(innerX, y, string.format("%s %s  ·  %s %s  ·  %s",
        t("det_cap"), num(tp.cap),
        t("det_thr"), num(tp.threshold),
        sideText), "text", "surface", innerW)
    y = y + 1

    if y <= box.y + box.h - 2 then
      local jump = (tp.jump and tp.jump > 0) and num(tp.jump) or "-"
      local network = netAmountFor(tp)
      local text = string.format("%s %s (%.1f%%)  ·  %s %s",
          t("det_amt"), num(tp.amount), ratio * 100,
          t("det_jump"), jump)
      if network then
        text = text .. "  ·  " .. t("det_network") .. netTag(tp) .. " "
            .. num(network) .. " L"
      end
      if tp.net_limit and tp.net_limit > 0 then
        text = text .. "  ·  " .. t("det_net_limit") .. " " .. num(tp.net_limit) .. " L"
      end
      p:text(innerX, y, text, "muted", "surface", innerW)
    end
  end

  return { key = "detail", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 组件：主机数据（选中输出仓绑定的那台培养缸的传感器文本）
--=============================================================================
local function machineDataComponent(p)
  local box = LAYOUT.machine
  if not box or box.w < 24 or box.h < 5 then return nil end

  local tp = S.transposers[S.sel]
  local machineAddr = tp and S.bind[tp.addr] or nil

  local function fingerprint()
    local entry = machineAddr and S.machineCache[machineAddr] or nil
    local lines = entry and entry.lines or {}
    return table.concat({
      S.lang, box.w, box.h, S.sel, tostring(machineAddr),
      tostring(#lines), lines[1] or "", tostring(entry and entry.at or 0),
    }, "\x1f")
  end

  local function draw()
    local head = t("p_machine")
    if tp then
      head = string.format("%s  %s → %s", head, shortAddr(tp.addr),
          machineAddr and machineNameByAddr(machineAddr) or t("mach_unbound"))
    end
    p:panel(box, head)

    local innerX = box.x + 2
    local innerW = box.w - 4
    local y = box.y + 1
    local bottom = box.y + box.h - 2

    if not machineAddr then
      p:text(innerX, y, t("mach_bind_hint"), "warning", "surface", innerW)
      return
    end

    local entry = S.machineCache[machineAddr]
    local lines = entry and entry.lines or {}
    if #lines == 0 then
      p:text(innerX, y, t("mach_nosensor"), "muted", "surface", innerW)
      return
    end

    -- 先把主机自己报的产量/效率抽出来单独显示（比一长串 key 好读）
    local info = entry and entry.info
    if info then
      local parts = {}
      if info.production then
        parts[#parts + 1] = t("lbl_production") .. " " .. fmt(info.production) .. " L"
      end
      -- 预期和实际一样时就不重复显示了
      if info.expected and info.expected ~= info.production then
        parts[#parts + 1] = t("lbl_expected") .. " " .. fmt(info.expected) .. " L"
      end
      if info.efficiency then
        parts[#parts + 1] = t("lbl_scanner") .. " " .. fmt(info.efficiency) .. "%"
      end
      if #parts > 0 and y <= bottom then
        p:text(innerX, y, table.concat(parts, "  ·  "), "success", "surface", innerW)
        y = y + 1
      end
    end

    for _, line in ipairs(lines) do
      if y > bottom then break end
      p:text(innerX, y, line, "text", "surface", innerW)
      y = y + 1
    end
  end

  return { key = "machinedata", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 组件：日志
--=============================================================================
local function logComponent(p)
  local box = LAYOUT.log
  if not box or box.w < 12 or box.h < 3 then return nil end

  local function fingerprint()
    local last = S.logs[#S.logs]
    return table.concat({
      S.lang, box.w, box.h, tostring(#S.logs), last and last.text or "",
    }, "\x1f")
  end

  local function draw()
    p:panel(box, t("p_log"))
    local innerX = box.x + 2
    local innerW = box.w - 4
    local lines = box.h - 2
    if lines <= 0 then return end

    local total = #S.logs
    local from = math.max(1, total - lines + 1)
    local y = box.y + 1
    for index = from, total do
      local entry = S.logs[index]
      p:text(innerX, y, entry.text, (index == total) and "text" or "muted",
          "surface", innerW)
      y = y + 1
      if y > box.y + box.h - 2 then break end
    end
  end

  return { key = "log", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 机器页：看看适配器到底能读到什么
--=============================================================================
local function machinesComponent(p)
  local box = LAYOUT.page
  if not box or box.w < 30 or box.h < 6 then return nil end

  local innerX = box.x + 2
  local innerW = box.w - 4
  local rowCount = math.max(1, box.h - 4)   -- 留一行给底部提示

  local function fingerprint()
    local managed = 0
    for _, proxy in ipairs(S.machines) do
      if isManaged(proxy) then managed = managed + 1 end
    end
    return table.concat({
      S.lang, box.w, box.h, S.mtop, S.msel, tostring(#S.machineLines),
      tostring(#S.machines), tostring(managed), tostring(S.machineRev),
    }, "\x1f")
  end

  local function draw(ctx)
    S.mtop = clamp(S.mtop, 1, math.max(1, #S.machineLines - rowCount + 1))

    local managed = 0
    for _, proxy in ipairs(S.machines) do
      if isManaged(proxy) then managed = managed + 1 end
    end

    local title = string.format("%s  (%d)  %s %d", t("p_machines"),
        #S.machines, t("mach_manage"), managed)
    if #S.machineLines > rowCount then
      title = title .. string.format("  %d/%d", S.mtop, #S.machineLines)
    end
    p:panel(box, title)

    local y = box.y + 1
    if #S.machineLines == 0 then
      p:text(innerX, y, t("mach_none"), "warning", "surface", innerW)
    else
      for index = S.mtop, #S.machineLines do
        if y > box.y + box.h - 3 then break end
        local line = S.machineLines[index]
        local selected = line.header and line.header == S.msel
        local bg = selected and "cellSelected" or "surface"
        if selected then p:fill(rect(innerX - 1, y, innerW + 2, 1), bg) end
        p:text(innerX, y, line.text, line.role, bg, innerW)

        if line.header then
          -- 点前面的 [x] 切换接管，点别处选中这台
          ctx.hitBoxes[#ctx.hitBoxes + 1] = {
            action = { type = "machinetoggle", index = line.header },
            rect = rect(innerX, y, 3, 1),
          }
          ctx.hitBoxes[#ctx.hitBoxes + 1] = {
            action = { type = "machineselect", index = line.header },
            rect = rect(innerX, y, innerW, 1),
          }
        end
        y = y + 1
      end
    end

    p:textRight(2, box.y + box.h - 2, box.w - 4, t("mach_hint") .. "  ", "muted", "surface")
  end

  return { key = "machines", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 设置页
--=============================================================================
local FIELDS = {
  { key = "target_pct",   label = "set_target",   step = 0.01, min = 30, max = 70 },
  { key = "reserve_mode", label = "set_reserve" },
  { key = "threshold_mode", label = "set_threshold" },
  { key = "recipe_out",   label = "set_recipe",   step = 1,    min = 1,  max = 99999 },
  { key = "interval",     label = "set_interval", step = 1,    min = 1,  max = 600 },
  -- 下面三个只作用于「总览里选中的那台」，0 = 关闭 / 跟随默认
  { key = "recipe_out",   label = "set_recipe_tp",   step = 1, min = 0, max = 99999, scope = "tp" },
  { key = "interval",     label = "set_interval_tp", step = 1, min = 0, max = 600,   scope = "tp" },
  { key = "net_limit",    label = "set_net_limit",   step = 1000, min = 0, max = 999999999, scope = "tp" },
  { key = "interval_mode", label = "set_interval_mode" },
  { key = "trigger_mode", label = "set_trigger_mode" },
  { key = "topup", label = "set_topup" },
  { key = "ui_period",    label = "set_refresh",  step = 1, min = 1, max = 5 },
  { key = "lang",         label = "set_lang" },
}

--- 当前选中的转运器（单台参数用）
local function selectedTransposer()
  return S.transposers[S.sel]
end

--- 这两个字段是「左右切换」的，不弹输入框
local function isToggle(field)
  return field.key == "lang" or field.key == "reserve_mode" or field.key == "interval_mode"
      or field.key == "trigger_mode" or field.key == "topup" or field.key == "threshold_mode"
end

local function fieldValue(field)
  if field.scope == "tp" then
    local tp = selectedTransposer()
    if not tp then return "-" end
    local value = tp[field.key]

    if field.key == "net_limit" then
      if value and value > 0 then return compact(value) .. " L" end
      return t("tp_off")
    end
    if field.key == "recipe_out" then
      if value and value > 0 then return fmt(value) .. " L" end
      return string.format("%s %s L", t("tp_follow"), fmt(S.recipe_out))
    end
    if S.interval_mode == "host" then
      return string.format("%s %s s", t("tp_host"), fmt(intervalOf(tp)))
    end
    if value and value > 0 then return fmt(value) .. " s" end
    return string.format("%s %s s", t("tp_follow"), fmt(S.interval))
  end

  if field.key == "target_pct" then return string.format("%.2f %%", S.target_pct) end
  if field.key == "recipe_out" then return fmt(S.recipe_out) .. " L" end
  if field.key == "interval" then return fmt(S.interval) .. " s" end
  if field.key == "ui_period" then return fmt(S.ui_period or 1) .. " s" end
  if field.key == "lang" then return (S.lang == "zh") and "中文 Chinese" or "English" end
  if field.key == "reserve_mode" then
    return (S.reserve_mode == "auto") and t("reserve_auto") or t("reserve_manual")
  end
  if field.key == "threshold_mode" then
    return (S.threshold_mode == "reserve") and t("thr_reserve") or t("thr_target")
  end
  if field.key == "interval_mode" then
    return (S.interval_mode == "host") and t("interval_host") or t("interval_manual")
  end
  if field.key == "trigger_mode" then
    return (S.trigger_mode == "machine") and t("trigger_machine") or t("trigger_timer")
  end
  if field.key == "topup" then
    return S.topup and t("topup_on") or t("topup_off")
  end
  return "-"
end

local function fieldRaw(field)
  if field.scope == "tp" then
    local tp = selectedTransposer()
    if not tp then return "0" end
    return tostring(tp[field.key] or 0)
  end
  if field.key == "target_pct" then return string.format("%.2f", S.target_pct) end
  return tostring(S[field.key])
end

--- 写单台参数：0 表示清掉覆盖、跟随默认
local function setTpParam(tp, key, value)
  if not tp then return end
  if value and value > 0 then
    tp[key] = value
  else
    tp[key] = nil
  end

  local entry = S.tparams[tp.addr]
  if not entry then
    entry = {}
    S.tparams[tp.addr] = entry
  end
  entry[key] = value and value > 0 and value or nil
  if next(entry) == nil then S.tparams[tp.addr] = nil end
end

--- 组内批量管理：把选中那台的三项单台参数套用到「同流体」的所有台
local function applyGroupParams()
  local source = S.transposers[S.sel]
  if not source then return end

  if not (source.recipe_out or source.interval or source.net_limit) then
    say(t("log_group_nothing"))
    return
  end

  local key = groupKeyOf(source)
  local count = 0
  for _, tp in ipairs(S.transposers) do
    if tp ~= source and groupKeyOf(tp) == key then
      setTpParam(tp, "recipe_out", source.recipe_out or 0)
      setTpParam(tp, "interval", source.interval or 0)
      setTpParam(tp, "net_limit", source.net_limit or 0)
      count = count + 1
    end
  end

  saveConfig()
  recompute()
  updateNetLimits()
  S.dirty = true
  say(tf("log_group_apply", key, count))
end

--- 居中卡片：设置页和帮助页不要铺满整屏，大屏幕上更好看
local function cardRect(preferredW, preferredH)
  local cw = math.min(W - 2, preferredW)
  local chh = math.min(H - 2, preferredH)
  local x = math.max(1, math.floor((W - cw) / 2) + 1)
  local y = math.max(2, 2 + math.floor((H - 1 - chh) / 2))
  return rect(x, y, cw, chh)
end

local function settingsComponent(p)
  local box = cardRect(78, 23)
  if not box or box.w < 30 or box.h < 8 then return nil end

  local function fingerprint()
    local parts = { S.lang, box.w, box.h, tostring(S.sfield), tostring(S.sel) }
    for _, field in ipairs(FIELDS) do parts[#parts + 1] = fieldValue(field) end
    parts[#parts + 1] = S.edit and ("e:" .. S.edit.buf) or "n"
    return table.concat(parts, "\x1f")
  end

  local function draw(ctx)
    local tp = selectedTransposer()
    local head = t("set_head")
    if tp then
      head = string.format("%s  · #%d %s", head, S.sel, shortAddr(tp.addr))
    end
    p:panel(box, head)
    local innerX = box.x + 2
    local innerW = box.w - 4
    local labelW = math.min(22, math.floor(innerW * 0.42))
    local valueX = innerX + labelW
    local valueW = math.max(8, innerX + innerW - valueX)
    local y = box.y + 1

    for index, field in ipairs(FIELDS) do
      local selected = (S.sfield == index)
      local bg = selected and "cellSelected" or "surface"
      if selected then p:fill(rect(innerX - 1, y, innerW + 2, 1), bg) end
      p:text(innerX, y, t(field.label), selected and "accent" or "muted", bg, labelW - 1)

      local editing = S.edit and S.edit.field == index
      local text = editing and (S.edit.buf .. "_") or fieldValue(field)
      p:text(valueX, y, text, editing and "warning" or "text", bg, valueW)

      ctx.hitBoxes[#ctx.hitBoxes + 1] = {
        action = { type = "field", index = index },
        rect = rect(innerX - 1, y, innerW + 2, 1),
      }
      y = y + 1
    end

    local noteY = y + 1
    p:text(innerX, noteY, t("set_note1"), "muted", "surface", innerW)
    p:text(innerX, noteY + 1, t("set_note2"), "muted", "surface", innerW)
    if noteY + 2 < box.y + box.h - 4 then
      p:text(innerX, noteY + 2, t("set_note_tp"), "muted", "surface", innerW)
    end

    local buttonY = math.min(box.y + box.h - 3, noteY + 3)
    local halfW = math.max(9, math.floor((innerW - 1) / 2))
    local saveBox = rect(innerX, buttonY, halfW, 1)
    local resetBox = rect(innerX + halfW + 1, buttonY, innerW - halfW - 1, 1)
    p:button(saveBox, t("set_save"), false, false, "accent", "chipActive")
    p:button(resetBox, t("set_reset"), false, false, "warning", "chip")
    ctx.hitBoxes[#ctx.hitBoxes + 1] = { action = { type = "action", name = "save" }, rect = saveBox }
    ctx.hitBoxes[#ctx.hitBoxes + 1] = { action = { type = "action", name = "reset" }, rect = resetBox }

    local hintY = box.y + box.h - 2
    if hintY > buttonY then
      p:text(innerX, hintY, S.edit and t("set_edit") or t("set_nav"),
          S.edit and "warning" or "accent", "surface", innerW)
    end
  end

  return { key = "settings", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 帮助页
--=============================================================================
local HELP = {
  zh = {
    "细菌培养缸自动化 · OC 控制台",
    "",
    "【接线】",
    "  · 转运器一侧贴输出仓，另一侧贴 ME 二合一接口（或普通容器）。",
    "  · 输出仓识别为 gt.blockmachines，接口识别为 tile.fluid_interface。",
    "  · 转运器周围别放别的仓室，否则可能认错方向；可用 GT 工具关闭无关面。",
    "  · 多台培养缸共用一台 OC 电脑时，机器用适配器 + MFU 远程接入即可。",
    "",
    "【原理】",
    "  · 每隔「检测间隔」读一次输出仓液位，把高过阈值的部分转到接口。",
    "  · 阈值口径可选：「超过目标线才转」= 阈值就是目标线（默认，手动加到目标以下不会被抽走）；",
    "    「目标线 − 预留」= 提前一批腾空间，让每批货落地时正好压在目标线上。",
    "  · 手动往仓里倒液：一次涨得比正常一批多好几倍就当手动补液，不记进跳变历史，",
    "    也不会立刻被抽走（只把超出目标线的部分转出去）。",
    "  · 预留量默认「自动」：优先用绑定主机上报的「产量」（它随倍率变，就是这批产量），",
    "    没绑主机的用实测跳变，都没测到再用「配方产出 × 1001」兜底。",
    "  · 配方产出和检测间隔都能按台单独设（设置页下面两项，作用于总览选中的那台），",
    "    没填就跟随默认值；每台到点才转，互不干扰。",
    "  · 检测间隔来源可切「跟随主机配方时间」：直接读主机 info 里的「进度: 7 秒 / 30 秒」，",
    "    取 30 秒 ÷ 2 当检测间隔，换配方不用手改。",
    "  · 转运触发方式可切「跟随机器运行」：机器在跑配方时才按间隔转，机器空闲就不读液位、",
    "    不调用转运器，只每 3 秒看一眼它有没有开工；机器一开工立刻先转一次。",
    "  · 目标 50% 时产出倍率最高（1001 倍），可用区间约 48.42%~51.58%。",
    "  · 不间断运行时，常态液位应略低于半满，给下一批产物留位置。",
    "",
    "【机器页】",
    "  · 用适配器把培养缸主机接进 OC 网络后，这里会列出每台机器的坐标、名称和",
    "    getSensorInformation() 的原文（GT 的 info 文本），可以看主机到底报了哪些字段。",
    "  · 配方产出量一般不在传感器文本里（那套文本是 GT 的 info 面板内容），",
    "    所以预留量靠实测跳变，而不是读主机。",
    "  · 主机接上适配器就会自动变成「被接管」：暂停或红石没信号时，程序会把机器",
    "    面板上的「允许工作」关掉，退出时也关掉。不想被它管的机器在这页按回车放行。",
    "  · 红石只管「机器开不开」，不影响转运：没信号时机器停，但仓里的存货照样往外倒。",
    "  · 接了多个红石端口时，可以给每个分组分配一个专属端口：按 F 选组，再按 Y 轮换",
    "    （无 → 端口1 → 端口2 …）。分了组的就看自己那个端口，没分的看全局端口。",
    "  · 网络里如果还有别的 GT 机器，记得在机器页把它们放行，否则会被一起开关。",
    "  · 锁定：按 K 锁住这台的绑定，之后 ←/→ 不会动它（防止手滑改掉）。",
    "  · 循环绑定会跳过「已绑给别台」的转运器，所以锁住的那台不会被别的机器抢走。",
    "",
    "【满仓停机】",
    "  · 转运器向接口转东西，连续 3 次「想转却一点没转走」就判定目标收不下",
    "    （AE 存满 / 接口堵），把这台绑定的培养缸停掉。",
    "  · 之后能转走的第一次会自动恢复；总览里占比带 ! 就是处于这个状态。",
    "  · 网络存量上限：设置页给每台填一个值（0 = 关闭），网络里这种流体到了就停那台，",
    "    降到 95% 以下自动恢复（防止在阈值附近反复开关）。",
    "  · ME 接口有 OC 组件（me_interface / fluid_interface）时能读网络存量与电量：",
    "    详情里显示「网络 … L」，停机原因也会区分「网络没电」和「满了 / 堵了」。",
    "  · 一台电脑可以挂多块 ME 接口（不同的 AE 网络）：程序按坐标把每台转运器配给",
    "    离它最近的那块接口（±2 格内），详情会标 #1 / #2。对不上的会按第一个网络算并提示。",
    "  · AE 补液（可选）：偏低的仓会从它自己那个网络里倒同种流体回来，补到阈值为止",
    "    （不是补到 50%，否则会被下一次转运立刻抽走）。补进来的量不算「产出」，不会带偏预留学习。",
    "",
    "【主机数据】",
    "  · 右下角显示「选中那台输出仓」绑定的培养缸的传感器原文（getSensorInformation）。",
    "  · 绑定方法：机器页 ↑↓ 选中培养缸，←/→ 挑转运器（两边坐标都显示，方便对上号）。",
    "  · 绑定会存进 cfg，重启还在；按 K 锁定后 ←/→ 不会动它。",
    "  · 没绑定时这里显示提示；机器不报传感器内容时会写明。",
    "",
    "【操作】",
    "  · 1/2/3/4 直接跳页（总览/机器/设置/帮助），[ ] 前后翻，X 返回总览，Q 退出。",
    "  · Esc 和 Tab 在游戏里被终端占用，所以没有绑任何功能。",
    "  · 点行选中、点按钮执行；↑↓ 选行、空格 暂停。",
    "  · F 按流体分组筛选（全部 → 各组 → 全部），筛完后 ↑↓ 只在组内走。",
    "  · T 开关当前这一组（有筛选就是筛选的组，否则是选中那台所属的组）：",
    "    关掉的组不转运，绑定的机器也会停；分组条上 ✓/✗ 就是开关状态，点一下也能切。",
    "  · G 把选中那台的三项单台参数（产出 / 间隔 / 网络上限）套用到同一个流体的所有台。",
    "  · 按 R 重新扫描（新接入转运器后必须重扫）。",
    "  · 设置页改完自动存到 /home/BacterialVat.cfg。",
    "",
    "【注意】",
    "  · 堆叠多台时，检测间隔建议不超过配方时间的一半。",
    "  · 程序退出时会把接管的机器设为「禁止工作」：没人管输出仓了，继续产只会堆满。",
  },
  en = {
    "Bacterial Vat automation - OC console",
    "",
    "Wiring",
    "  transposer: one side on the output hatch, the other on the ME",
    "  fluid interface. hatch = gt.blockmachines, iface = tile.fluid_interface.",
    "  keep other hatches away from the transposer.",
    "",
    "Logic",
    "  every period, read the hatch and move everything above the",
    "  threshold out. threshold is either the target line itself (default:",
    "  a manual fill below it is never drained) or target - reserve (that early",
    "  batch of headroom so each craft lands right on the target line).",
    "  a manual fill (a jump several times bigger than one batch) is not",
    "  learned as production and only the part above the line is drained.",
    "  reserve is learned: each craft makes the level jump, and the jump",
    "  size is that batch's output. max of the last few jumps is used.",
    "  when a vat is bound it reports its production directly, which tracks the",
    "  multiplier, so that value is preferred; jumps and recipe x 1001 are fallbacks.",
    "  recipe output and period can be set per vat (settings page, bottom two",
    "  rows); 0 means follow the default. each vat runs on its own timer.",
    "  period source can follow the vat: the vat reports 'progress 7s / 30s',",
    "  and 30/2 is used as the transfer period.",
    "  transfer trigger can follow the vat too: while the vat is idle nothing is",
    "  read or transferred, the program only checks every 3s whether it started;",
    "  it transfers right away on start.",
    "  peak output near 50% fill (1001x), usable 48.42%..51.58%.",
    "",
    "Machines page",
    "  with an adapter on the vat controller, this page lists each machine's",
    "  coordinates, name and raw getSensorInformation() text.",
    "  Machines are taken over automatically: pause / no redstone turns their",
    "  work-allowed flag off, and quitting leaves them off (nobody is watching",
    "  the hatches then). Press enter on a machine here to leave it alone.",
    "  redstone only gates the machines, never the transfer: with no signal the",
    "  machine stops but the hatch is still drained.",
    "  with several redstone ports you can give each group its own: press F to",
    "  pick a group, then Y to cycle (none -> port1 -> port2). a group with a",
    "  port follows that port only; the rest follow the global one.",
    "  press K to lock a machine's link: left/right will skip it.",
    "  cycling also skips transposers already linked to other machines.",
    "",
    "Full target (AE full)",
    "  if 3 transfers in a row move nothing while the hatch is above threshold,",
    "  the destination is not accepting (AE full / interface blocked) and that",
    "  vat's machine is stopped. It resumes on the first successful transfer.",
    "  the fill percent gets a ! suffix meanwhile. Unbound hatches can only be",
    "  reported in the log, not stopped.",
    "  Network limit: set a per-vat value in settings (0 = off). When the",
    "  network holds that much of the fluid, the vat stops; it resumes below 95%.",
    "  With an ME interface component you also get network fluid/power readouts.",
    "  one computer may host several ME interfaces (different AE networks): each",
    "  transposer is matched to the nearest interface (within 2 blocks) and the",
    "  detail shows #1 / #2. unmatched ones fall back to the first, with a log line.",
    "  optional AE top-up: a low hatch is refilled from its own network up to the",
    "  threshold (not 50%, otherwise the next transfer would drain it right away);",
    "  that refill is not counted as production, so reserve learning stays clean.",
    "  Unbound hatches can only be reported in the log, not stopped.",
    "",
    "Machine data",
    "  the bottom-right panel shows the sensor text of the vat controller",
    "  bound to the selected output hatch.",
    "  bind: pick the vat with up/down, then left/right to cycle a hatch",
    "  (coordinates are shown on both sides to help you match them up).",
    "  the binding is saved in the config; K locks it against accidental changes.",
    "",
    "Keys",
    "  1/2/3/4 jump pages, [ ] cycle, X back to overview, Q quit.",
    "  Esc and Tab are swallowed by the in-game terminal, so they do nothing.",
    "  F filters by fluid group (all -> each group -> all); up/down then walk",
    "  inside that group only.",
    "  T switches that group on/off: disabled groups do not transfer and their",
    "  machines are stopped. The group bar shows check/cross, click it to toggle.",
    "  G copies the selected vat's per-vat params (recipe / period / net limit)",
    "  to every vat holding the same fluid.",
    "  settings are stored in /home/BacterialVat.cfg.",
  },
}

local function helpComponent(p)
  local lines = HELP[S.lang] or HELP.zh
  local box = cardRect(92, math.min(#lines + 3, H - 2))
  if not box or box.w < 30 or box.h < 8 then return nil end

  local function fingerprint()
    return table.concat({ S.lang, box.w, box.h }, "\x1f")
  end

  local function draw()
    p:panel(box, t("help_title") .. "  " .. VERSION)
    local innerX = box.x + 2
    local innerW = box.w - 4
    local y = box.y + 1
    for _, line in ipairs(lines) do
      if y > box.y + box.h - 3 then break end
      p:text(innerX, y, line, "text", "surface", innerW)
      y = y + 1
    end
    p:textRight(2, box.y + box.h - 2, box.w - 4, t("help_back") .. " ", "muted", "surface")
  end

  return { key = "help", rect = box, fingerprint = fingerprint, draw = draw }
end

--=============================================================================
-- 渲染
--=============================================================================
local function buildComponents()
  local list = {}

  if S.page == "settings" then
    local item = settingsComponent(painter)
    if item then list[#list + 1] = item end
  elseif S.page == "help" then
    local item = helpComponent(painter)
    if item then list[#list + 1] = item end
  elseif S.page == "machines" then
    local item = machinesComponent(painter)
    if item then list[#list + 1] = item end
  else
    list[#list + 1] = tabbarComponent(painter)
    if LAYOUT.control then list[#list + 1] = controlComponent(painter) end
    if LAYOUT.vats then list[#list + 1] = vatsComponent(painter) end
    if LAYOUT.detail then list[#list + 1] = detailComponent(painter) end
    if LAYOUT.machine then list[#list + 1] = machineDataComponent(painter) end
    if LAYOUT.log then list[#list + 1] = logComponent(painter) end
  end

  -- 页签在每一页都要在
  if S.page ~= "overview" then
    list[#list + 1] = tabbarComponent(painter)
  end

  local cleaned = {}
  for _, item in ipairs(list) do
    if item then cleaned[#cleaned + 1] = item end
  end
  return cleaned
end

local function render()
  painter:sync()
  local components = buildComponents()
  local ctx = { hitBoxes = {} }

  if renderer.forceAll then
    painter:clear(rect(1, 1, W, H))
    painter:reset()
    renderer.fingerprints = {}
    renderer.boxesByKey = {}
  end

  for _, item in ipairs(components) do
    local key = item.key
    local fingerprint = item.fingerprint()
    if renderer.forceAll or renderer.fingerprints[key] ~= fingerprint then
      ctx.hitBoxes = {}
      -- 组件自己会用 panel() 把背景铺一遍，这里不再整块清屏：
      -- 少一次大面积 fill，而且文字/边框缓存还有机会命中
      item.draw(ctx)
      renderer.boxesByKey[key] = ctx.hitBoxes
      renderer.fingerprints[key] = fingerprint
    end
  end

  renderer.boxes = {}
  for _, item in ipairs(components) do
    for _, box in ipairs(renderer.boxesByKey[item.key] or {}) do
      renderer.boxes[#renderer.boxes + 1] = box
    end
  end
  renderer.forceAll = false
end

--=============================================================================
-- 输入
--=============================================================================
local KEY = {
  esc = 1, tab = 15, back = 14, enter = 28,
  up = 200, down = 208, left = 203, right = 205,
  pgup = 201, pgdn = 209,
}

--- key_down 的 char 是 Unicode 码点（数字），要转成字符串
local function keyChar(code)
  if type(code) == "number" and code > 0 then
    local ok, str = pcall(unicode.char, code)
    if ok then return str end
  end
  return ""
end

local function setField(index)
  S.sfield = clamp(index, 1, #FIELDS)
  S.dirty = true
end

local function startEdit(index)
  local field = FIELDS[index]
  if not field or isToggle(field) then return end
  -- buf 先放旧值，敲第一个数字时整体替换，手感更像输入框
  S.edit = { field = index, buf = fieldRaw(field), fresh = true }
  S.dirty = true
end

local function commitEdit()
  if not S.edit then return end
  local field = FIELDS[S.edit.field]
  local value = tonumber(S.edit.buf)

  if field and value then
    value = clamp(value, field.min, field.max)

    if field.scope == "tp" then
      local tp = selectedTransposer()
      if tp then
        if field.key == "interval" then value = math.floor(value) end
        setTpParam(tp, field.key, value)
        recompute()
      end
    else
      S[field.key] = value
      if field.key == "interval" then S.interval = math.floor(value) end
      if field.key == "ui_period" then S.ui_period = math.floor(clamp(value, 1, 5)) end
      if field.key == "target_pct" then
        S.target_pct = math.floor(value * 100 + 0.5) / 100
        -- 目标改了，之前手动补液设的「保持位置」就不合时宜了
        for _, item in ipairs(S.transposers) do item.holdAmount = nil end
      end
      recompute()
    end

    saveConfig()
    say(t("log_saved"))
  end
  S.edit = nil
  S.dirty = true
end

local function resetDefaults()
  S.target_pct = 50.0
  S.recipe_out = 4
  S.interval = 15
  S.ui_period = 1
  S.lang = "zh"
  S.reserve_mode = "auto"
  S.interval_mode = "manual"
  S.trigger_mode = "timer"

  -- 选中的那台也退回默认（清掉单台覆盖）
  local tp = selectedTransposer()
  if tp then
    setTpParam(tp, "recipe_out", 0)
    setTpParam(tp, "interval", 0)
    setTpParam(tp, "net_limit", 0)
  end

  recompute()
  saveConfig()
  say(t("log_saved"))
  S.dirty = true
end

local function adjustField(delta)
  local field = FIELDS[S.sfield]
  if not field then return end

  if field.key == "lang" then
    S.lang = (S.lang == "zh") and "en" or "zh"
    saveConfig()
  elseif field.key == "reserve_mode" then
    S.reserve_mode = (S.reserve_mode == "auto") and "manual" or "auto"
    recompute()
    saveConfig()
  elseif field.key == "threshold_mode" then
    S.threshold_mode = (S.threshold_mode == "reserve") and "target" or "reserve"
    recompute()
    saveConfig()
  elseif field.key == "interval_mode" then
    S.interval_mode = (S.interval_mode == "host") and "manual" or "host"
    recompute()
    saveConfig()
  elseif field.key == "trigger_mode" then
    S.trigger_mode = (S.trigger_mode == "machine") and "timer" or "machine"
    -- 切回定时就把「空闲」标记清掉，别让机器一直等着
    for _, tp in ipairs(S.transposers) do tp.idle = nil; tp.nextAt = 0 end
    saveConfig()
  elseif field.key == "topup" then
    S.topup = not S.topup
    saveConfig()
  elseif field.scope == "tp" then
    local tp = selectedTransposer()
    if not tp then
      S.dirty = true
      return
    end
    local current = tp[field.key] or 0
    local value = clamp(current + delta * field.step, field.min, field.max)
    if field.key == "interval" then value = math.floor(value) end
    setTpParam(tp, field.key, value)
    recompute()
    saveConfig()
  else
    local value = clamp(S[field.key] + delta * field.step, field.min, field.max)
    S[field.key] = value
    if field.key == "interval" then S.interval = math.floor(value) end
    if field.key == "ui_period" then S.ui_period = math.floor(clamp(value, 1, 5)) end
    if field.key == "target_pct" then
      S.target_pct = math.floor(value * 100 + 0.5) / 100
      for _, item in ipairs(S.transposers) do item.holdAmount = nil end
    end
    recompute()
    saveConfig()
  end
  S.dirty = true
end

local function goPage(page)
  S.page = page
  S.edit = nil
  if page == "machines" then refreshMachines() end
  invalidate(nil)
  relayout(W, H)
  S.dirty = true
end

local PAGE_ORDER = { "overview", "machines", "settings", "help" }

local function cyclePage(delta)
  local index = 1
  for position, name in ipairs(PAGE_ORDER) do
    if name == S.page then
      index = position
      break
    end
  end
  index = ((index - 1 + delta) % #PAGE_ORDER) + 1
  goPage(PAGE_ORDER[index])
end

--- 数字键 1..4 直接跳页
local function jumpPage(index)
  local name = PAGE_ORDER[index]
  if name then goPage(name) end
end

local function action(name)
  if name == "toggle" then
    S.running = not S.running
    if S.running then readRedstone() end
  elseif name == "move" then
    if isActive() then moveFluid(nil) end
  elseif name == "rescan" then
    detect()
    if isActive() then applyMachines(true) end
    relayout(W, H)
  elseif name == "clear" then
    S.logs = {}
  elseif name == "quit" then
    S.loop = false
  elseif name == "save" then
    commitEdit()
    saveConfig()
    say(t("log_saved"))
    goPage("overview")
  elseif name == "reset" then
    resetDefaults()
  end
  invalidate(nil)
  S.dirty = true
end

local function machineLabel(index)
  local proxy = S.machines[index]
  if not proxy then return "#" .. tostring(index) end
  return machineName(proxy) or ("#" .. tostring(index))
end

--- 机器页：选中某台（顺带把它滚进视野）
local function selectMachine(index)
  S.msel = clamp(index, 1, math.max(1, #S.machines))
  local start = S.machineStarts[S.msel]
  if start then S.mtop = start end
  S.dirty = true
end

local function selectedMachineAddr()
  local proxy = S.machines[S.msel]
  if proxy then return proxyAddress(proxy) end
  return nil
end

--- 机器页：锁定 / 解锁某台机器的绑定（锁定后 ←/→ 与自动绑定都不动它）
local function toggleLock(machineAddr)
  if not machineAddr then return end
  S.locked[machineAddr] = (not S.locked[machineAddr]) or nil
  saveConfig()
  refreshMachines()
  say(tf(S.locked[machineAddr] and "log_lock_on" or "log_lock_off",
      machineNameByAddr(machineAddr)))
  S.dirty = true
end

--- 机器页：把某台加入 / 移出「由本程序开关」的名单
local function toggleManaged(index)
  local proxy = S.machines[index]
  if not proxy then return end
  local address = proxyAddress(proxy)
  if not address then return end

  S.unmanaged[address] = (not S.unmanaged[address]) or nil
  applyMachines(isActive())
  refreshMachines()
  say(tf("log_manage", machineLabel(index),
      S.unmanaged[address] and t("manage_off") or t("manage_on")))
  S.dirty = true
end

--- 机器页：把每台机器 + 转运器的信息导出成文本，方便贴给作者看
local function exportSensors()
  local lines = {}
  local function put(text) lines[#lines + 1] = text end

  put(string.format("# BacterialVat %s sensor dump", VERSION))
  put("# " .. os.date("%Y-%m-%d %H:%M:%S"))
  put(string.format("cfg: target=%.2f reserve=%s default_recipe=%d default_interval=%d",
      S.target_pct, S.reserve_mode, S.recipe_out, S.interval))
  put("")
  put(string.format("machines = %d", #S.machines))
  for index, proxy in ipairs(S.machines) do
    local address = proxyAddress(proxy)
    put(string.format("[%d] %s  %s  managed=%s locked=%s coords=%s", index,
        machineName(proxy) or "?",
        address or "?",
        tostring(isManaged(proxy)),
        tostring(address and S.locked[address] or false),
        coordsText(address and S.machineCoords[address])))
    local info = sensorLines(proxy, true)   -- 导出保留原始 key，方便排查
    if #info == 0 then
      put("    <no getSensorInformation>")
    else
      for _, line in ipairs(info) do put("    " .. line) end
    end
  end

  put("")
  put(string.format("transposers = %d", #S.transposers))
  for index, tp in ipairs(S.transposers) do
    put(string.format("[%d] %s in=%s out=%s cap=%d amount=%d thr=%d jump=%d coords=%s bound=%s recipe=%s period=%s fluid=%s net=%s/%s",
        index, tp.addr, tostring(tp.in_side), tostring(tp.out_side),
        tp.cap, tp.amount, tp.threshold, tp.jump or 0,
        tpCoordsText(tp), S.bind[tp.addr] or "-",
        tp.recipe_out and tostring(tp.recipe_out) or "-",
        tp.interval and tostring(tp.interval) or "-",
        tostring(tp.fluidName or tp.label or "-"),
        netTag(tp) ~= "" and netTag(tp) or "-",
        tostring(netAmountFor(tp) or "-")))
  end

  local path = "/home/BacterialVat-sensors.txt"
  local ok = pcall(function()
    local file = io.open(path, "w")
    if not file then error("no filesystem") end
    file:write(table.concat(lines, "\n") .. "\n")
    file:close()
  end)
  say(ok and tf("log_export", path) or t("log_export_fail"))
end

local function onTouch(x, y)
  local act = hitTest(x, y)
  if not act then return end

  if act.type == "page" then
    goPage(act.page)
  elseif act.type == "group" then
    toggleGroup(act.key)
  elseif act.type == "machineselect" then
    selectMachine(act.index)
  elseif act.type == "machinetoggle" then
    toggleManaged(act.index)
  elseif act.type == "select" then
    S.sel = act.index
    invalidate("vats")
    invalidate("detail")
    invalidate("machinedata")
  elseif act.type == "field" then
    local field = FIELDS[act.index]
    if S.edit and S.edit.field == act.index then
      commitEdit()
    else
      commitEdit()
      setField(act.index)
      if isToggle(field) then
        adjustField(1)
      else
        startEdit(act.index)
      end
    end
    invalidate(nil)
  elseif act.type == "action" then
    action(act.name)
  end
  S.dirty = true
end

local function editKey(code, ch)
  local edit = S.edit
  if code == KEY.enter or ch == "\r" or ch == "\n" then
    commitEdit()
  elseif ch == "x" or ch == "X" or code == KEY.esc or ch == "\27" then
    S.edit = nil
  elseif code == KEY.back or ch == "\8" then
    edit.fresh = false
    edit.buf = edit.buf:sub(1, math.max(0, #edit.buf - 1))
  elseif ch and ch:match("^%d$") then
    if edit.fresh then
      edit.buf = ch
      edit.fresh = false
    elseif #edit.buf < 10 then
      edit.buf = edit.buf .. ch
    end
  elseif ch == "." and FIELDS[edit.field].key == "target_pct" then
    if edit.fresh then
      edit.buf = "0."
      edit.fresh = false
    elseif not edit.buf:find("%.") then
      edit.buf = edit.buf .. ch
    end
  end
  S.dirty = true
end

local function onKey(code, ch)
  -- 编辑中先交给 editKey（数字键要进输入框）
  if S.edit then
    editKey(code, ch)
    return
  end

  -- 全局键：1..4 跳页 · [ ] 前后翻 · X 回总览 · Q 退出
  if ch == "1" or ch == "2" or ch == "3" or ch == "4" then
    jumpPage(tonumber(ch))
    return
  end
  if ch == "[" or ch == "]" then
    cyclePage(ch == "]" and 1 or -1)
    return
  end
  if ch == "x" or ch == "X" then
    if S.page ~= "overview" then goPage("overview") end
    return
  end
  if ch == "q" or ch == "Q" or code == KEY.esc then
    S.loop = false
    return
  end

  if S.page == "settings" then
    if code == KEY.up then
      setField(S.sfield - 1)
    elseif code == KEY.down then
      setField(S.sfield + 1)
    elseif code == KEY.enter then
      local field = FIELDS[S.sfield]
      if isToggle(field) then
        adjustField(1)
      else
        startEdit(S.sfield)
      end
      invalidate(nil)
    elseif code == KEY.left then
      adjustField(-1)
      invalidate(nil)
    elseif code == KEY.right then
      adjustField(1)
      invalidate(nil)
    elseif ch == "s" or ch == "S" then
      action("save")
    elseif ch == "r" or ch == "R" then
      action("reset")
    end
    return
  end

  if S.page == "machines" then
    if code == KEY.up then
      selectMachine(S.msel - 1)
    elseif code == KEY.down then
      selectMachine(S.msel + 1)
    elseif code == KEY.left then
      cycleBind(selectedMachineAddr(), -1)
      refreshMachines()
      invalidate(nil)
    elseif code == KEY.right then
      cycleBind(selectedMachineAddr(), 1)
      refreshMachines()
      invalidate(nil)
    elseif code == KEY.enter or ch == " " then
      toggleManaged(S.msel)
    elseif ch == "k" or ch == "K" then
      toggleLock(selectedMachineAddr())
    elseif code == KEY.pgup then
      S.mtop = math.max(1, S.mtop - 10)
      S.dirty = true
    elseif code == KEY.pgdn then
      S.mtop = S.mtop + 10
      S.dirty = true
    elseif ch == "r" or ch == "R" then
      refreshMachines()
    elseif ch == "e" or ch == "E" then
      exportSensors()
    end
    return
  end

  if S.page == "help" then
    return
  end

  -- 总览页
  if code == KEY.up then
    moveSelection(-1)
  elseif code == KEY.down then
    moveSelection(1)
  elseif code == KEY.pgup then
    S.top = math.max(1, S.top - 5)
    S.dirty = true
  elseif code == KEY.pgdn then
    S.top = S.top + 5
    S.dirty = true
  elseif code == KEY.enter then
    if isActive() and S.transposers[S.sel] then
      moveFluid(S.transposers[S.sel])
    end
  elseif ch == "f" or ch == "F" then
    cycleGroupFilter()
  elseif ch == "t" or ch == "T" then
    toggleGroup(currentGroupKey())
  elseif ch == "y" or ch == "Y" then
    cycleGroupPort()
  elseif ch == "g" or ch == "G" then
    applyGroupParams()
  elseif ch == " " then
    action("toggle")
  elseif ch == "a" or ch == "A" then
    action("move")
  elseif ch == "r" or ch == "R" then
    action("rescan")
  elseif ch == "c" or ch == "C" then
    action("clear")
  elseif ch == "l" or ch == "L" then
    S.lang = (S.lang == "zh") and "en" or "zh"
    saveConfig()
    invalidate(nil)
  elseif ch == "s" or ch == "S" then
    goPage("settings")
    S.sfield = 1
  elseif ch == "h" or ch == "H" then
    goPage("help")
  end
end

--=============================================================================
-- 主循环
--=============================================================================
local function setupScreen()
  W, H = gpu.getResolution()
  ORIG_W, ORIG_H = W, H
  if H < 16 then
    local ok, maxW, maxH = pcall(gpu.maxResolution)
    if ok and maxH and maxH > H then
      pcall(gpu.setResolution, maxW, maxH)
      W, H = gpu.getResolution()
    end
  end
end

local function main()
  loadConfig()
  setupScreen()
  relayout(W, H)
  setupRedstone()

  detect()
  refreshLevels()
  applyMachines(isActive())
  -- 预读一次已绑定主机的传感器，进总览就有内容
  for _, machineAddr in pairs(S.bind) do
    refreshMachineCache(machineAddr)
  end
  relayout(W, H)

  local nextUi = 0
  local nextMachine = 0
  local nextScan = 0
  local nextNet = 0
  local nextTopup = 0

  render()

  while S.loop do
    local now = computer.uptime()
    local due = isActive() and (nextDueAt() or nextUi) or nextUi
    local wait = math.min(due, nextUi) - now
    if wait < 0.05 then wait = 0.05 end

    local name, _, a2, a3 = event.pull(wait)

    if name == "key_down" then
      onKey(a3, keyChar(a2))
      S.dirty = true
    elseif name == "touch" then
      onTouch(a2, a3)
      S.dirty = true
    elseif name == "redstone_changed" then
      readRedstone()
      -- 红石只管机器开关，所以只重算机器，不动转运
      applyMachines(isActive())
      S.dirty = true
    elseif name == "screen_resized" then
      W, H = gpu.getResolution()
      relayout(W, H)
      invalidate(nil)
    elseif name == "interrupted" then
      break
    elseif name == "component_added" or name == "component_unavailable"
        or name == "component_available" then
      S.dirty = true
    end

    now = computer.uptime()
    S.now = now

    -- 每台按自己的间隔到点就转，互不影响（分组关掉的跳过）
    if isActive() then
      local moved = 0
      for _, tp in ipairs(S.transposers) do
        if now >= (tp.nextAt or 0) then
          local machineAddr = S.bind[tp.addr]
          -- 跟随机器模式：只在这台机器真的在运行时才按间隔转，
          -- 机器空闲时退回「慢速侦察」，不读液位、不调用转运器
          local follow = (S.trigger_mode == "machine") and machineAddr ~= nil
          local busy = true
          if follow then
            local active = machineActiveFor(machineAddr)
            busy = (active == nil) or active          -- 读不到就当在运行
          end

          if follow and not busy then
            tp.idle = true
            tp.stallCount = 0
            tp.last = 0
            tp.nextAt = now + IDLE_POLL
          else
            -- 刚从空闲变成运行：立刻先转一次，不等一个间隔
            if follow and tp.idle then tp.idle = false end
            if groupEnabled(groupKeyOf(tp)) then
              moved = moved + transferOne(tp)
            else
              tp.stallCount = 0
            end
            tp.nextAt = now + intervalOf(tp)
          end
        end
      end
      if moved > 0 then recordMove(moved) end
      updateStalls()
    end

    if now >= nextUi then
      refreshLevels()

      -- 红石每秒对一次：信号变了就重算机器开关（事件不一定来）
      if #(S.rsPorts or {}) > 0 then
        readRedstone()
        local sig = {}
        for _, port in ipairs(S.rsPorts) do
          sig[#sig + 1] = (port.on and "1" or "0")
        end
        for key, addr in pairs(S.groupPort or {}) do
          sig[#sig + 1] = tostring(key) .. "=" .. tostring(addr)
        end
        local joined = table.concat(sig, ",")
        if joined ~= S.rsSig then
          S.rsSig = joined
          applyMachines(isActive())
          S.dirty = true
        end
      end
      -- 机器页停在上面时每 5 秒重读一次传感器文本
      if S.page == "machines" and now >= nextMachine then
        refreshMachines()
        nextMachine = now + 5
      end
      -- 每秒轮询一台「已绑定主机」的传感器：产量随倍率变，预留要用它
      if now >= nextScan then
        local bound = {}
        for _, tp in ipairs(S.transposers) do
          local addr = S.bind[tp.addr]
          if addr then bound[#bound + 1] = addr end
        end
        if #bound > 0 then
          S.scanIndex = ((S.scanIndex or 0) % #bound) + 1
          refreshMachineCache(bound[S.scanIndex], now)
          recompute()
        end
        nextScan = now + 1
      end
      -- 补液：把偏低的仓从 AE 补回阈值（每 3 秒看一次）
      if S.topup and now >= nextTopup then
        for _, tp in ipairs(S.transposers) do
          if groupEnabled(groupKeyOf(tp)) then pcall(topUpOne, tp) end
        end
        nextTopup = now + 3
      end
      -- 每 2 秒读一次 ME 网络（存量 + 电量），并检查各台的网络存量上限
      if now >= nextNet then
        refreshAllNetworks(now)
        updateNetLimits()
        nextNet = now + 2
      end
      -- 总览页：把选中那台绑定主机的传感器刷新一下（2 秒）
      if S.page == "overview" and now >= nextMachine then
        local tp = S.transposers[S.sel]
        local addr = tp and S.bind[tp.addr]
        if addr then
          refreshMachineCache(addr, now)
          recompute()
        end
        nextMachine = now + 2
      end
      nextUi = now + (S.ui_period or 1)
      S.dirty = true
    end

    local active = isActive()
    if active ~= S.applied then
      applyMachines(active)
      say(active and t("log_resume") or t("log_pause"))
    end

    if S.dirty then
      S.dirty = false
      pcall(render)
    end
  end
end

--=============================================================================
-- 启动 / 收尾
--=============================================================================
--- 退出：先把被接管的机器停下来，再清屏还原颜色
--- （程序不在跑了就没人管输出仓，让机器继续产只会在仓里堆满、白白掉效率）
local function cleanup()
  pcall(applyMachines, false)

  pcall(gpu.setResolution, ORIG_W, ORIG_H)
  W, H = ORIG_W, ORIG_H

  pcall(gpu.setBackground, 0x000000)
  pcall(gpu.setForeground, 0xffffff)
  pcall(gpu.fill, 1, 1, W, H, " ")

  if ok_term and term then
    pcall(term.clear)
    pcall(term.setCursor, 1, 1)
  end
end

local ok, err = pcall(main)
local stopped = #S.machines
cleanup()

if ok then
  if stopped > 0 then
    print(tf("log_quit", stopped))
  else
    print(t("log_quit_none"))
  end
else
  print("运行出错: " .. tostring(err))
end