--=============================================================================
--  BacterialVat.lua  ·  细菌培养缸 OC 控制台（入口）
--
--  真正的代码按功能拆在 bv/ 目录里（分段只是为了在游戏里编辑时不至于卡死）：
--      bv/00_base.lua      主题 / Painter
--      bv/05_state.lua     全局状态 / 文案 / 工具 / 配置存取
--      bv/10_device.lua    设备扫描（转运器 / 机器 / ME 网络 / 红石）
--      bv/20_control.lua   液位、阈值、转运、预留、分组、补液、停机判定
--      bv/30_ui.lua        布局 / 组件框架 / 页签 / 红石组页 / 控制面板 / 输出仓列表
--      bv/31_panels.lua    选中详情 / 主机数据 / 日志 / 机器页
--      bv/32_settings.lua  设置页
--      bv/33_help.lua      帮助页
--      bv/34_render.lua    渲染
--      bv/40_app.lua       输入路由 / 主循环
--      bv/45_start.lua     启动与收尾
--
--  这些分段会被按顺序拼成一个 Lua chunk 再执行，等于还是「一份程序」，
--  所以局部变量、函数顺序都跟单文件时完全一样，只是编辑起来轻松点。
--
--  安装：跑 installer.lua（会一起把 bv/ 下好），或者手动放好这些文件。
--=============================================================================
local shell = require("shell")

local PARTS = {
  "00_base.lua",
  "05_state.lua",
  "10_device.lua",
  "20_control.lua",
  "30_ui.lua",
  "31_panels.lua",
  "32_settings.lua",
  "33_help.lua",
  "34_render.lua",
  "40_app.lua",
  "45_start.lua",
}

--- 当前脚本所在目录（pastebin 之类的场景会退化成当前目录）
local function scriptDir()
  local ok, prog = pcall(shell.getRunningProgram)
  if ok and type(prog) == "string" then
    local dir = prog:match("^(.*)/[^/]*$")
    if dir and dir ~= "" then return dir end
    return "."
  end
  return (shell.getWorkingDirectory() or "."):gsub("/$", "")
end

local dir = scriptDir() .. "/bv"

local src = {}
for _, name in ipairs(PARTS) do
  local path = dir .. "/" .. name
  local file, err = io.open(path, "r")
  if not file then
    print("缺少分段文件：" .. path)
    print("  " .. tostring(err))
    print("重新跑一次 installer.lua 就能补齐（它会下载整个 bv/ 目录）。")
    return
  end
  src[#src + 1] = file:read("*a")
  file:close()
end

local chunk, err = load(table.concat(src, "\n"), "=BacterialVat")
if not chunk then
  print("分段拼接后编译失败：" .. tostring(err))
  return
end

chunk()
