-- 设置页
--=============================================================================
local FIELDS = {
  -- 目标机器：全部机器 = 改默认值，选某台 = 只改那台的独有设置
  { key = "target",       label = "set_target_machine" },
  -- 下面三项跟着「目标机器」走
  { key = "recipe_out",   label = "set_recipe",   step = 1, min = 0, max = 99999, scope = "param" },
  { key = "interval",     label = "set_interval", step = 1, min = 0, max = 600,   scope = "param" },
  { key = "net_limit",    label = "set_net_limit", step = 1000, min = 0, max = 999999999, scope = "param" },

  { key = "target_pct",   label = "set_target",   step = 0.01, min = 30, max = 70 },
  { key = "reserve_mode", label = "set_reserve" },
  { key = "threshold_mode", label = "set_threshold" },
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
      or field.key == "target"
end

--- 设置页当前作用对象：nil = 全部机器（改默认值），否则是某台的序号
local function targetTp()
  if not S.starget then return nil end
  return S.transposers[S.starget]
end

--- 这台的有效网络上限（没单独设过就用全局默认）
function netLimitOf(tp)
  if tp and tp.net_limit then return tp.net_limit end
  return S.default_net_limit or 0
end

--- 设置项标题：三项参数跟着「目标机器」切换措辞
local function labelOf(field)
  local perVat = (field.scope == "param") and (S.starget ~= nil)
  if field.key == "recipe_out" then
    return t(perVat and "set_recipe_tp" or "set_recipe_all")
  end
  if field.key == "interval" then
    return t(perVat and "set_interval_tp" or "set_interval_all")
  end
  if field.key == "net_limit" then
    return t(perVat and "set_net_limit_tp" or "set_net_limit_all")
  end
  return t(field.label)
end

local function fieldValue(field)
  if field.key == "target" then
    local tp = targetTp()
    if not tp then
      return string.format("%s (%d)", t("target_all"), #S.transposers)
    end
    local view = viewIndices()
    local pos = 1
    for index, raw in ipairs(view) do
      if raw == S.starget then pos = index break end
    end
    return string.format("#%d %s (%d/%d)", S.starget, shortAddr(tp.addr), pos, #view)
  end

  if field.scope == "param" then
    local tp = targetTp()

    -- 全部机器：显示/编辑的是默认值
    if not tp then
      if field.key == "recipe_out" then return fmt(S.recipe_out) .. " L" end
      if field.key == "interval" then return fmt(S.interval) .. " s" end
      if field.key == "net_limit" then
        local value = S.default_net_limit or 0
        if value > 0 then return compact(value) .. " L" end
        return t("tp_off")
      end
      return "-"
    end

    local value = tp[field.key]
    if field.key == "net_limit" then
      if value and value > 0 then return compact(value) .. " L" end
      return string.format("%s %s", t("tp_follow"),
          (netLimitOf(tp) > 0) and (compact(netLimitOf(tp)) .. " L") or t("tp_off"))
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
  if field.scope == "param" then
    local tp = targetTp()
    if not tp then
      if field.key == "net_limit" then return tostring(S.default_net_limit or 0) end
      return tostring(S[field.key] or 0)
    end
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
local function applyGroupParams(all)
  local source = S.transposers[S.sel]
  if not source then return end

  if not (source.recipe_out or source.interval or source.net_limit) then
    say(t("log_group_nothing"))
    return
  end

  local key = groupKeyOf(source)
  local count = 0
  for _, tp in ipairs(S.transposers) do
    local pick = (tp ~= source) and (all or groupKeyOf(tp) == key)
    if pick then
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
  if all then
    say(tf("log_apply_all", count))
  else
    say(tf("log_group_apply", key, count))
  end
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
    local tp = targetTp()
    local head = t("set_head")
    if tp then
      head = string.format("%s  · #%d %s", head, S.starget, shortAddr(tp.addr))
    else
      head = string.format("%s  · %s", head, t("target_all"))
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
      p:text(innerX, y, labelOf(field), selected and "accent" or "muted", bg, labelW - 1)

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
