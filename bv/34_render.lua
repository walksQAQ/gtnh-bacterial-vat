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
  elseif S.page == "redstone" then
    local item = redstonePageComponent(painter)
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
