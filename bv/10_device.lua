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
