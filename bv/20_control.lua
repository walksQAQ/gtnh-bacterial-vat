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
    local limit = netLimitOf(tp)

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

local function setupRedstone(quiet)
  S.rsPorts = {}
  for address in component.list("redstone") do
    local ok, proxy = pcall(component.proxy, address)
    if ok and proxy then
      S.rsPorts[#S.rsPorts + 1] = { addr = address, proxy = proxy, on = true }
    end
  end
  table.sort(S.rsPorts, function(a, b) return tostring(a.addr) < tostring(b.addr) end)

  if not quiet then
    if #S.rsPorts == 0 then
      say(t("log_noredstone"))
    elseif #S.rsPorts == 1 then
      say(t("log_redstone"))
    else
      say(tf("log_redstones", #S.rsPorts))
    end
  end
  readRedstone()
end

--- 端口地址列表的签名：组件增删后用它判断红石端口有没有真的变化
local function redstoneSignature()
  local parts = {}
  for _, port in ipairs(S.rsPorts or {}) do parts[#parts + 1] = port.addr end
  return table.concat(parts, ",")
end

--=============================================================================
