--=============================================================================
--  installer.lua  ·  细菌培养缸 OC 控制台 一键安装 / 升级
--
--  用法（OC 电脑，需要因特网卡）：
--      wget -f https://raw.githubusercontent.com/walksQAQ/gtnh-bacterial-vat/main/installer.lua installer.lua
--      installer.lua
--
--  参数：
--      --mirror    优先走镜像（raw.githubusercontent 连不上时）
--      --run       装完直接启动
--      --dry       只下载和校验，不写入
--      --force     远端比本地旧也照样覆盖
--      /某个目录   安装到指定目录（默认 /home）
--
--  说明：
--      · 重复运行就是升级，旧版本会备份成 BacterialVat.lua.bak
--      · 没改过下面的 USER/REPO 也能用，运行时会让你输入「用户名/仓库名」
--=============================================================================

local component  = require("component")
local filesystem = require("filesystem")
local shell      = require("shell")

-- ★★★ 此仓库地址；fork 后请改成你自己的用户名/仓库名 ★★★
local USER   = "walksQAQ"
local REPO   = "gtnh-bacterial-vat"
local BRANCH = "main"

local FILE   = "BacterialVat.lua"
local MIRROR = "https://github.xutongxin.me/"   -- 国内镜像前缀，直连失败时自动用

local ARGS = { ... }
local PREFER_MIRROR, AUTO_RUN, DRY, FORCE = false, false, false, false
local ARG_DIR = nil
for _, arg in ipairs(ARGS) do
  if arg == "--mirror" or arg == "-m" then
    PREFER_MIRROR = true
  elseif arg == "--run" or arg == "-r" then
    AUTO_RUN = true
  elseif arg == "--dry" then
    DRY = true
  elseif arg == "--force" or arg == "-f" then
    FORCE = true
  elseif arg:sub(1, 1) ~= "-" then
    ARG_DIR = arg
  end
end

local function say(prefix, text)
  print(string.format("[%s] %s", prefix, text))
end

-------------------------------------------------------------------------- 网络
local function hasInternet()
  return component.isAvailable("internet")
end

local function httpGet(url)
  local ok, internet = pcall(require, "internet")
  if not ok or not internet then return nil, "取不到 internet 库" end

  local okReq, handle = pcall(internet.request, url)
  if not okReq or not handle then return nil, "请求失败" end

  local okCode, code, message = pcall(handle.response)
  if okCode and type(code) == "number" and code ~= 200 then
    pcall(handle.close)
    return nil, string.format("HTTP %d %s", code, tostring(message or ""))
  end

  local okBody, body = pcall(function()
    local parts = {}
    for chunk in handle do parts[#parts + 1] = chunk end
    return table.concat(parts)
  end)
  pcall(handle.close)
  if not okBody then return nil, "下载中断：" .. tostring(body) end
  return body
end

--- 备用通道：直接调 wget（某些环境下 internet 库行为不一致）
local function wgetGet(url, tempPath)
  local ok, _ = pcall(shell.execute, "wget -f " .. url .. " " .. tempPath)
  if not ok or not filesystem.exists(tempPath) then
    filesystem.remove(tempPath)
    return nil, "wget 失败"
  end
  local file = io.open(tempPath, "r")
  local body = file and file:read("*a") or nil
  if file then file:close() end
  filesystem.remove(tempPath)
  return body
end

------------------------------------------------------------------------- 校验
local function validate(body)
  if not body or body == "" then return nil, "下载到的内容为空" end
  if not body:find("BacterialVat", 1, true) then
    return nil, "内容不像本程序（可能拿到的是一张 404 页面）"
  end

  local loadFn = loadstring or load
  local chunk, err = loadFn(body)
  if not chunk then return nil, "Lua 语法检查失败：" .. tostring(err) end

  local version = body:match('VERSION%s*=%s*"([^"]+)"') or "未知版本"
  return { version = version, size = #body }
end

------------------------------------------------------------------------- 安装
local function pickTargetDir()
  if ARG_DIR then return ARG_DIR end
  if filesystem.exists("/home") then return "/home" end
  return shell.getWorkingDirectory():gsub("//+", "/")
end

local function writeFile(path, body)
  local file, err = io.open(path, "w")
  if not file then return false, "写不进去：" .. tostring(err) end
  file:write(body)
  file:close()
  return true
end

--- 从一段源码里抠出版本号，再换成可比较的数字（v2.10-gui → 2010）
local function versionScore(text)
  if not text then return nil end
  local major, minor = tostring(text):match("v(%d+)%.(%d+)")
  if not major then return nil end
  return tonumber(major) * 1000 + tonumber(minor)
end

--- 读已装文件的版本号
local function installedVersion(path)
  local file = io.open(path, "r")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  if not text then return nil end
  return text:match('VERSION%s*=%s*"([^"]+)"')
end

local function askRepo()
  io.write("请输入你的仓库（形如 用户名/仓库名）：")
  local line = tostring(io.read() or ""):gsub("%s+$", "")
  local user, repo = line:match("^([%w%-_%.]+)/([%w%-_%.]+)$")
  if not user then return false end
  USER, REPO = user, repo
  return true
end

local function main()
  if USER:find("YOUR_GITHUB", 1, true) then
    if not askRepo() then
      say("!!", "没填仓库地址，装不了。")
      print("   改 installer.lua 顶部的 USER / REPO，或者在这里输入 用户名/仓库名 再跑一次。")
      return false
    end
  end

  local cwd = shell.getWorkingDirectory()
  if cwd:find(" ", 1, true) then
    say("!!", "当前目录里有空格，wget 备用通道会失效（直连方式不受影响）：" .. cwd)
  end

  if not hasInternet() then
    say("!!", "没有检测到因特网卡（Internet Card），没法联网安装。")
    print("   手动安装：把仓库里的 " .. FILE .. " 拷到 /home/ 下，直接运行即可。")
    return false
  end

  local base = string.format("https://raw.githubusercontent.com/%s/%s/%s/",
      USER, REPO, BRANCH)
  local urls = {}
  if PREFER_MIRROR then
    urls[#urls + 1] = { label = "镜像", url = MIRROR .. base .. FILE }
    urls[#urls + 1] = { label = "直连", url = base .. FILE }
  else
    urls[#urls + 1] = { label = "直连", url = base .. FILE }
    urls[#urls + 1] = { label = "镜像", url = MIRROR .. base .. FILE }
  end

  local body, info, lastError
  for _, item in ipairs(urls) do
    say("..", "下载（" .. item.label .. "）：" .. item.url)
    local text, err = httpGet(item.url)
    if not text then
      local wgetText, wgetErr = wgetGet(item.url, cwd .. "/.bv_download.tmp")
      if wgetText then
        text = wgetText
      else
        err = tostring(err) .. " / " .. tostring(wgetErr)
      end
    end
    if text then
      local checked, why = validate(text)
      if checked then
        body, info = text, checked
        break
      end
      lastError = why
    else
      lastError = err
    end
    say("!!", "这个通道不行：" .. tostring(lastError))
  end

  if not body then
    say("!!", "下载失败：" .. tostring(lastError or "未知原因"))
    print("   检查：因特网卡是否插好、仓库是否 public、分支是不是 " .. BRANCH .. "、文件名是否为 " .. FILE .. "。")
    return false
  end

  say("ok", string.format("下载完成：%s（%.1f KB）", info.version, info.size / 1024))

  local dir = pickTargetDir()
  local target = dir:gsub("/$", "") .. "/" .. FILE
  local oldVersion = filesystem.exists(target) and installedVersion(target) or nil
  local oldScore, newScore = versionScore(oldVersion), versionScore(info.version)

  if oldVersion then
    say("--", string.format("已装版本 %s → 远端 %s", oldVersion, info.version))
  end

  -- 远端比本地旧：多半是本地改完还没 push，别默默把新版盖回旧版
  if oldVersion and oldScore and newScore and newScore < oldScore and not FORCE then
    say("!!", string.format("远端 %s 比已装的 %s 旧（改动还没推上去？）", info.version, oldVersion))
    if DRY then
      say("ok", "--dry：不写入。确认要降级就加 --force")
      return false
    end
    io.write("   仍要覆盖成旧版吗？[y/N] ")
    local answer = tostring(io.read() or ""):lower()
    if answer ~= "y" and answer ~= "yes" then
      say("ok", "已取消，文件没动")
      return false
    end
  end

  if DRY then
    say("ok", "--dry：只校验，没写文件")
    return true
  end

  pcall(filesystem.makeDirectory, dir)

  if filesystem.exists(target) then
    filesystem.copy(target, target .. ".bak")
    say("ok", "旧版本已备份为 " .. target .. ".bak")
  end

  local ok, err = writeFile(target, body)
  if not ok then
    say("!!", tostring(err))
    return false
  end

  -- 写完再读一遍，确认不是半截文件
  local check = io.open(target, "r")
  local size = 0
  if check then
    local text = check:read("*a")
    size = text and #text or 0
    check:close()
  end
  if size ~= info.size then
    say("!!", string.format("写入校验失败（%d / %d 字节），请重试", size, info.size))
    return false
  end

  say("ok", string.format("已安装 %s → %s", info.version, target))
  print("")
  print("   运行：BacterialVat")
  print("   升级：再跑一次本安装器即可")
  print("")

  local run = AUTO_RUN
  if not run then
    io.write("现在启动吗？[Y/n] ")
    local answer = tostring(io.read() or ""):lower()
    run = (answer == "" or answer == "y" or answer == "yes")
  end
  if run then
    shell.execute(target)
  end
  return true
end

local ok, result = xpcall(main, debug.traceback)
if not ok then
  print("[安装器出错] " .. tostring(result))
  return false
end
return result
