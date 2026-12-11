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

    if field.scope == "param" then
      local tp = targetTp()
      if field.key == "interval" then value = math.floor(value) end
      if tp then
        setTpParam(tp, field.key, value)
      elseif field.key == "net_limit" then
        S.default_net_limit = (value > 0) and value or nil
      else
        S[field.key] = value
      end
      recompute()
      updateNetLimits()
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

  if field.key == "target" then
    -- 全部机器 → #1 → #2 … → #N → 全部机器
    local count = #S.transposers
    if count == 0 then return end
    local current = S.starget or 0
    current = (current + delta) % (count + 1)
    if current < 0 then current = count end
    S.starget = (current == 0) and nil or current
    S.dirty = true
    return
  end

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
  elseif field.scope == "param" then
    local tp = targetTp()
    local current
    if tp then
      current = tp[field.key] or 0
    elseif field.key == "net_limit" then
      current = S.default_net_limit or 0
    else
      current = S[field.key] or 0
    end
    local value = clamp(current + delta * field.step, field.min, field.max)
    if field.key == "interval" then value = math.floor(value) end
    if tp then
      setTpParam(tp, field.key, value)
    elseif field.key == "net_limit" then
      S.default_net_limit = (value > 0) and value or nil
    else
      S[field.key] = value
    end
    recompute()
    updateNetLimits()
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

local PAGE_ORDER = { "overview", "machines", "settings", "redstone", "help" }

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

--- 数字键 1..5 直接跳页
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
    setupRedstone()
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
  elseif act.type == "redstone_group_select" then
    selectRedstoneGroup(act.index)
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

  -- 红石组页：数字键直接给选中分组绑端口（0 = 跟随全局）
  if S.page == "redstone" and ch and ch:match("^%d$") then
    bindGroupPortByNumber(tonumber(ch))
    return
  end

  -- 全局键：1..5 跳页 · [ ] 前后翻 · X 回总览 · Q 退出
  if ch == "1" or ch == "2" or ch == "3" or ch == "4" or ch == "5" then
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
    elseif ch == "g" or ch == "G" then
      local source = targetTp()
      if source then
        applyGroupParams(true, source)   -- 套用到所有转运器，不只是同流体那组
      else
        say(t("log_apply_no_target"))
      end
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

  if S.page == "redstone" then
    if code == KEY.up then
      moveRedstoneGroup(-1)
    elseif code == KEY.down then
      moveRedstoneGroup(1)
    elseif code == KEY.left then
      cycleGroupPort(-1)
    elseif code == KEY.right then
      cycleGroupPort(1)
    end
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
      -- 红石端口可能刚接上 / 被拆掉，重扫一下；端口没变就别动机器
      local before = redstoneSignature()
      setupRedstone(true)
      if redstoneSignature() ~= before then
        applyMachines(isActive())
      end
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
