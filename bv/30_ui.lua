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

--- 真正归本程序接管的机器数量：没有适配器时红石只能停转运，停不了机器
local function managedMachineCount()
  local count = 0
  for _, proxy in ipairs(S.machines) do
    if isManaged(proxy) then count = count + 1 end
  end
  return count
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

  -- 没有接管的机器时，红石信号只能停转运、停不了机器，面板上直说
  local suffix = (managedMachineCount() == 0) and (" · " .. t("rs_no_adapter")) or ""

  local tp = S.transposers[S.sel]
  local port, key = activePortFor(tp)
  if port then
    local text = (port.on and t("rs_on") or t("rs_off")) .. suffix
    if key then text = t("rs_group") .. " " .. text end
    return text, port.on and "success" or "danger"
  end

  -- 这台没分配端口，但有分组分配过：说明它走的是全局
  if key and S.groupPort[key] == nil then
    local global = globalPort()
    if global then
      return (global.on and t("rs_on") or t("rs_off")) .. suffix,
          global.on and "success" or "danger"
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
      { key = "redstone", label = t("tab_redstone") },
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

    local hint = (S.page == "redstone") and t("hint_tabs_redstone") or t("hint_tabs")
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
      tostring(managedMachineCount()),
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

--- 端口序号（按地址排序后的顺序，和页面上的 R1/R2 对应）
local function portIndexByAddr(addr)
  for index, port in ipairs(S.rsPorts or {}) do
    if port.addr == addr then return index end
  end
  return nil
end

--- 地址能完整放下就显示完整，放不下再退成后 8 位
local function portAddrText(addr, width)
  if not addr then return "-" end
  local text = tostring(addr)
  if width and width >= #text + 2 then return text end
  return shortAddr(text)
end

--- 这个端口现在被谁用了：分组名 / 全局 / 空闲
local function portUsageText(addr)
  local keys = {}
  for key, bound in pairs(S.groupPort or {}) do
    if bound == addr then keys[#keys + 1] = key end
  end
  if #keys > 0 then
    table.sort(keys)
    return table.concat(keys, "/")
  end
  local global = globalPort()
  if global and global.addr == addr then return t("rs_page_use_global") end
  return t("rs_page_use_free")
end

--- 大屏一端口一行；小屏压成一行图例
local function visiblePortCount(box)
  local ports = S.rsPorts or {}
  if #ports == 0 or box.h < 14 then return 0 end
  return math.min(#ports, math.max(1, box.h - 12))
end

local function redstoneLegendRows()
  local box = LAYOUT.page
  if not box then return 0 end
  local ports = S.rsPorts or {}
  if #ports == 0 or box.h < 14 then return 1 end
  local shown = visiblePortCount(box)
  return 1 + shown + ((#ports > shown) and 1 or 0)
end

local function redstoneRowCapacity()
  local box = LAYOUT.page
  if not box then return 1 end
  -- 全局 1 + 端口图例 + 说明 1 + 空行 1，底部再留 1 行提示
  return math.max(1, box.h - 6 - redstoneLegendRows())
end

local function selectRedstoneGroup(index)
  local groups = groupSummary()
  S.rsGroupSel = clamp(index, 1, math.max(1, #groups))
  local capacity = redstoneRowCapacity()
  if S.rsGroupSel < S.rsGroupTop then S.rsGroupTop = S.rsGroupSel end
  if S.rsGroupSel > S.rsGroupTop + capacity - 1 then
    S.rsGroupTop = S.rsGroupSel - capacity + 1
  end
  S.dirty = true
end

local function moveRedstoneGroup(delta)
  selectRedstoneGroup(S.rsGroupSel + delta)
end

--- 分组条上显示的端口标记：分组分配了红石端口就标 R<n>
local function portTagFor(key)
  local addr = key and S.groupPort[key]
  if not addr then return "" end
  for index, port in ipairs(S.rsPorts or {}) do
    if port.addr == addr then return " R" .. index end
  end
  return ""
end

--- 给分组绑端口：index=0/nil 表示跟随全局，否则绑 R<index>
local function setGroupPort(entry, index)
  if not entry then return end
  local ports = S.rsPorts or {}
  if index and index ~= 0 and not ports[index] then
    say(tf("log_group_port_missing", index, #ports))
    return
  end

  local old = S.groupPort[entry.key]
  if not index or index == 0 then
    S.groupPort[entry.key] = nil
    say(tf("log_group_port_follow", entry.key))
  else
    local port = ports[index]
    S.groupPort[entry.key] = port.addr
    say(tf("log_group_port_set", entry.key, index, shortAddr(port.addr)))
  end

  if old ~= S.groupPort[entry.key] then
    saveConfig()
    applyMachines(isActive())
  end
  S.dirty = true
end

--- 红石设置页中切换当前分组的专属端口（跟随全局 → R1…Rn → 跟随全局）
local function cycleGroupPort(delta)
  local groups = groupSummary()
  local entry = groups[S.rsGroupSel]
  if not entry then return end
  local ports = S.rsPorts or {}
  if #ports == 0 then return end

  local current = 0
  for index, port in ipairs(ports) do
    if port.addr == S.groupPort[entry.key] then
      current = index
      break
    end
  end

  setGroupPort(entry, (current + delta) % (#ports + 1))
end

--- 数字键直接绑：1-9 = R1..R9，0 = 跟随全局
local function bindGroupPortByNumber(number)
  local groups = groupSummary()
  local entry = groups[S.rsGroupSel]
  if not entry then
    say(t("rs_page_no_groups"))
    return
  end
  setGroupPort(entry, number)
end

local function groupPortText(key)
  local addr = key and S.groupPort[key] or nil
  local ports = S.rsPorts or {}
  if addr then
    for index, port in ipairs(ports) do
      if port.addr == addr then
        return string.format("R%d %s · %s", index, shortAddr(port.addr),
            port.on and t("rs_on") or t("rs_off"))
      end
    end
    return t("rs_page_missing")
  end

  local global = globalPort()
  if not global then return t("rs_page_follow") .. " · " .. t("rs_page_none") end
  for index, port in ipairs(ports) do
    if port.addr == global.addr then
      return string.format("%s R%d %s · %s", t("rs_page_follow"), index,
          shortAddr(port.addr), port.on and t("rs_on") or t("rs_off"))
    end
  end
  return t("rs_page_follow") .. " · " .. t("rs_page_none")
end

local function redstonePageComponent(p)
  local box = LAYOUT.page
  if not box or box.w < 20 or box.h < 8 then return nil end

  local function fingerprint()
    local groups = groupSummary()
    local parts = { S.lang, box.w, box.h, tostring(S.rsGroupSel), tostring(S.rsGroupTop) }
    local global = globalPort()
    parts[#parts + 1] = global and (tostring(global.addr) .. tostring(global.on)) or "-"
    for index, port in ipairs(S.rsPorts or {}) do
      parts[#parts + 1] = table.concat({
        index, tostring(port.addr), tostring(port.on),
      }, "\x1e")
    end
    for _, entry in ipairs(groups) do
      parts[#parts + 1] = table.concat({
        entry.key, tostring(entry.count), tostring(groupEnabled(entry.key)),
        tostring(S.groupPort[entry.key]), groupPortText(entry.key),
      }, "\x1e")
    end
    return table.concat(parts, "\x1f")
  end

  local function draw(ctx)
    local ports = S.rsPorts or {}
    local groups = groupSummary()
    -- 端口/分组数量变了要重铺边框，否则被删掉的那行会留在屏幕上
    p:panel(box, t("rs_page_title"), tostring(#ports) .. ":" .. tostring(#groups))
    local innerX = box.x + 2
    local innerW = box.w - 4
    local global = globalPort()

    local y = box.y + 1
    local globalText = t("rs_page_none")
    if global then
      local index = portIndexByAddr(global.addr)
      globalText = string.format("R%s %s · %s",
          index and tostring(index) or "?",
          portAddrText(global.addr, innerW - 24),
          global.on and t("rs_on") or t("rs_off"))
    end
    p:text(innerX, y, t("rs_page_global") .. ": " .. globalText,
        "accent", "surface", innerW)
    y = y + 1

    if #ports == 0 then
      p:text(innerX, y, t("rs_page_no_ports"), "warning", "surface", innerW)
      y = y + 1
    else
      local shown = visiblePortCount(box)
      if shown == 0 then
        -- 小屏：把所有端口压成一行，至少还能看到地址后 8 位
        local legend = {}
        for index, port in ipairs(ports) do
          legend[#legend + 1] = string.format("R%d=%s", index, shortAddr(port.addr))
        end
        p:text(innerX, y, tf("rs_page_ports_short", #ports) .. " "
            .. table.concat(legend, " "), "muted", "surface", innerW)
        y = y + 1
      else
        p:text(innerX, y, tf("rs_page_ports", #ports), "muted", "surface", innerW)
        y = y + 1
        for index = 1, shown do
          local port = ports[index]
          local label = string.format("R%d  %s  %s  %s",
              index, portAddrText(port.addr, innerW - 20),
              port.on and t("rs_on") or t("rs_off"),
              portUsageText(port.addr))
          p:text(innerX, y, label, port.on and "text" or "disabled", "surface", innerW)
          y = y + 1
        end
        if #ports > shown then
          p:text(innerX, y, tf("rs_page_ports_more", #ports - shown),
              "muted", "surface", innerW)
          y = y + 1
        end
      end
    end

    p:text(innerX, y, t("rs_page_note"), "muted", "surface", innerW)
    y = y + 1
    y = y + 1

    local rowsY = y
    local capacity = redstoneRowCapacity()
    S.rsGroupSel = clamp(S.rsGroupSel, 1, math.max(1, #groups))
    S.rsGroupTop = clamp(S.rsGroupTop, 1, math.max(1, #groups - capacity + 1))
    if S.rsGroupSel < S.rsGroupTop then
      S.rsGroupTop = S.rsGroupSel
    elseif S.rsGroupSel >= S.rsGroupTop + capacity then
      S.rsGroupTop = S.rsGroupSel - capacity + 1
    end
    local last = math.min(#groups, S.rsGroupTop + capacity - 1)
    if #groups == 0 then
      p:text(innerX, rowsY, t("rs_page_no_groups"), "muted", "surface", innerW)
    else
      for index = S.rsGroupTop, last do
        local entry = groups[index]
        local y = rowsY + index - S.rsGroupTop
        local selected = index == S.rsGroupSel
        local bg = selected and "cellSelected" or "surface"
        p:fill(rect(innerX - 1, y, innerW + 2, 1), bg)
        local enabled = groupEnabled(entry.key) and "✓" or "✗"
        local label = string.format("%s %s  %d  ·  %s",
            enabled, entry.key, entry.count, groupPortText(entry.key))
        p:text(innerX, y, label, selected and "accent" or "text", bg, innerW)
        ctx.hitBoxes[#ctx.hitBoxes + 1] = {
          action = { type = "redstone_group_select", index = index },
          rect = rect(innerX - 1, y, innerW + 2, 1),
        }
      end
    end
    p:text(innerX, box.y + box.h - 2, t("rs_page_hint"), "muted", "surface", innerW)
  end

  return { key = "redstone", rect = box, fingerprint = fingerprint, draw = draw }
end

--- 一行要画成什么样（内容指纹）：只有显示文本变了才重画这一行
local function rowKey(tp, selected, cols, y, seq)
  local ratio = (tp.cap > 0) and (tp.amount / tp.cap) or 0
  local pct = ratio * 100
  return table.concat({
    tostring(seq), tostring(y), tostring(selected),
    tostring(cols.fluid), tostring(cols.thr),
    tp.addr, compact(tp.amount), compact(tp.cap),
    string.format("%.1f", pct),
    -- 液位条的宽度和颜色也要进指纹：占比文字没变、条形却该变的情况不少
    tostring(math.floor(cols.bar * ratio)), fillRole(tp),
    string.format("%.2f", S.target_pct),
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
    local parts = { S.lang, box.w, box.h, S.top, S.sel, tostring(S.groupFilter),
        string.format("%.2f", S.target_pct) }
    -- 分组条上的开关和端口标记也算显示内容（T 切换后要立刻重画）
    for _, entry in ipairs(groupSummary()) do
      parts[#parts + 1] = table.concat({
        entry.key, tostring(entry.count), tostring(groupEnabled(entry.key)),
        portTagFor(entry.key),
      }, "\x1e")
    end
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
    local groups = groupSummary()
    if p:panel(box, title, #view .. ":" .. S.top .. ":" .. #groups) then
      -- 边框重铺过，说明整块被清掉了，行缓存作废
      VROW_SEQ = VROW_SEQ + 1
      ROW_CACHE = {}
      BAR_CACHE = {}
    end

    local y = box.y + 1

    -- 分组条：每组的开关状态，点一下就是开/关
    if #groups >= 2 and box.h >= 9 then
      local x = innerX
      local limit = box.x + box.w - 3
      for _, entry in ipairs(groups) do
        local on = groupEnabled(entry.key)
        local portTag = portTagFor(entry.key)
        local text = string.format("%s %s %d%s", on and "✓" or "✗", entry.key, entry.count, portTag)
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
        local bar = BAR_CACHE[index]
        -- 选中/取消选中会整行重铺底色，液位条也被盖住，必须整条重画
        local selectionWiped = selected or (bar ~= nil and bar.selected ~= selected)
        if selectionWiped then
          p:fill(rect(innerX - 1, y, innerW + 2, 1), bg)
        end

        p:text(innerX, y, string.format("%2d", index), selected and "accent" or "muted", bg, cols.no)
        if cols.addr > 0 then
          p:text(xAddr, y, shortAddr(tp.addr), "text", bg, cols.addr)
        end
        if cols.fluid > 0 then
          p:text(xFluid, y, " " .. (tp.label ~= "" and tp.label or "-"), "text", bg, cols.fluid)
        end

        local ratio = (tp.cap > 0) and (tp.amount / tp.cap) or 0
        local role = fillRole(tp)
        if not bar or bar.epoch ~= VROW_SEQ or bar.y ~= y
            or bar.width ~= cols.bar or bar.selected ~= selected
            or selectionWiped then
          bar = { epoch = VROW_SEQ, y = y, width = cols.bar, selected = selected }
          BAR_CACHE[index] = bar
        end
        bar.filled, bar.ink = p:barDelta(rect(xBar, y, cols.bar, 1), ratio,
            role, "barTrack", bar.filled, bar.ink)

        -- 阈值刻度：目标% 在条上的位置
        local mark = math.floor(S.target_pct / 100 * cols.bar + 0.5)
        if mark > 0 and mark < cols.bar then
          -- 条形是“不记账”画的，可能已经盖掉了这格；清掉重绘缓存再画刻度
          p:invalidateCell(xBar + mark - 1, y)
          p:text(xBar + mark - 1, y, "│", "barMark",
              mark <= bar.filled and role or "barTrack")
        end

        local pctText = string.format("%5.1f%%", ratio * 100)
        local stopped = tp.stalled or tp.netFull
        if stopped then pctText = pctText .. "!" end
        p:text(xPct, y, pctText, stopped and "danger" or role, bg, cols.pct)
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
