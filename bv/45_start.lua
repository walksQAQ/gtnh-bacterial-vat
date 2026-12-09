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
