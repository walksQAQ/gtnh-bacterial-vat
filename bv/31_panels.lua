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
      local limit = netLimitOf(tp)
      if limit > 0 then
        text = text .. "  ·  " .. t("det_net_limit") .. " " .. num(limit) .. " L"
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
