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
--- prevInk 是上次的颜色：长度没变但颜色变了（绿→橙→红）也得整条重画
function Painter:barDelta(box, ratio, fillRole, trackRole, prevFilled, prevInk)
  ratio = math.max(0, math.min(1, tonumber(ratio) or 0))
  local filled = math.floor(box.w * ratio)
  local track = trackRole or "barTrack"
  local ink = fillRole or "barOk"

  if prevFilled == nil or (prevInk ~= nil and prevInk ~= ink) then
    self:fillQuiet(box, track)
    if filled > 0 then
      self:fillQuiet({ x = box.x, y = box.y, w = filled, h = box.h }, ink)
    end
  elseif filled > prevFilled then
    self:fillQuiet({ x = box.x + prevFilled, y = box.y, w = filled - prevFilled, h = box.h }, ink)
  elseif filled < prevFilled then
    self:fillQuiet({ x = box.x + filled, y = box.y, w = prevFilled - filled, h = box.h }, track)
  end

  return filled, ink
end

--- 条形是「不记账」画的，画到文字格上时要把那格的重绘缓存清掉
function Painter:invalidateCell(x, y)
  self.drawn[y * 8192 + x] = nil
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
