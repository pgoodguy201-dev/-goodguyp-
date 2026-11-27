--[[ Mr.p.goodguy
    作者: QQ3658201694
    说明: AI 生成脚本，部分功能（ESP / 弹道绘制等）为缝合实现
    禁止用于圈钱

    按键: RightShift 开菜单 / RightControl 或 End 完全退出
    默认: 所有开关关闭，穿墙命中默认开启
]]

-- 多源加载 UI 库（国内 GitHub 常被重置，依次回退）
local SOURCES = {
    'https://fastly.jsdelivr.net/gh/mstudio45/LinoriaLib@main/',
    'https://cdn.jsdelivr.net/gh/mstudio45/LinoriaLib@main/',
    'https://raw.githubusercontent.com/mstudio45/LinoriaLib/main/',
    'https://ghproxy.net/https://raw.githubusercontent.com/mstudio45/LinoriaLib/main/',
    'https://raw.gitmirror.com/mstudio45/LinoriaLib/main/',
}

local function cacheName(path)
    return 'bloody_lib_' .. path:gsub('[/%.]', '_') .. '.lua'
end

local function fetchLua(path)
    -- 先读本地缓存
    local cname = cacheName(path)
    local okc, cached = pcall(readfile, cname)
    if okc and type(cached) == 'string' and #cached > 1000 then
        return cached
    end

    -- 缓存没有：联网拉取并存档
    local lastErr
    for _, base in ipairs(SOURCES) do
        local ok, res = pcall(function() return game:HttpGet(base .. path) end)
        if ok and type(res) == 'string' and #res > 1000 then
            pcall(writefile, cname, res)
            return res
        end
        lastErr = res
    end
    error('无法加载 ' .. path .. ' : ' .. tostring(lastErr))
end

local Library      = loadstring(fetchLua('Library.lua'))()
pcall(function() if writefile then writefile("bloody_probe.txt", "library loaded") end end)
local ThemeManager = loadstring(fetchLua('addons/ThemeManager.lua'))()
local SaveManager  = loadstring(fetchLua('addons/SaveManager.lua'))()

local Options, Toggles = Library.Options, Library.Toggles
local RUNNING = true
local AIM = { current = nil, lastPos = {}, lastTime = {} }
local hlRecord
local hlProbeCount = 0

local FX = { enabled = false, hitmarker = false, effect = false, soundEnabled = false, soundKey = 'Skeet', volume = 0.8,
    tracer = false, tracerSource = '自绘线条', tracerColor = Color3.fromRGB(0, 200, 255), tracerLife = 0.18, tracerWidth = 1.5,
    fallbackTexture = 'rbxassetid://446111271', tracerTexture = nil,
    hitChams = false, chamsColor = Color3.fromRGB(255, 255, 255), chamsLife = 0.6 }

-- 调试日志：同时写控制台和文件，事后我能直接读
local DBG = {}
local VERSION = "v5-" .. os.date("%m%d-%H%M")
local lastSkipLog = nil
local DBG_DIRTY = false
local function dlog(msg)
    msg = tostring(msg)
    print("[bloody] " .. msg)
    DBG[#DBG+1] = os.date("%H:%M:%S") .. "  " .. msg
    if #DBG > 3000 then table.remove(DBG, 1) end
    DBG_DIRTY = true
end

-- 后台每秒落盘一次（避免高频写文件拖慢射速）
task.spawn(function()
    while true do
        task.wait(1)
        if DBG_DIRTY and writefile then
            DBG_DIRTY = false
            pcall(writefile, "bloody_debug.txt", table.concat(DBG, "\n"))
        end
    end
end)

pcall(dlog, "PROBE: dlog ready")
local cloneref = cloneref or function(x) return x end

local RS      = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local RunS    = game:GetService("RunService")
local UIS     = game:GetService("UserInputService")
local Plr     = Players.LocalPlayer
local Cam     = workspace.CurrentCamera
local Remotes = RS:WaitForChild("Remotes")
local FireR   = Remotes:WaitForChild("Fire")
local ReloadR = Remotes:WaitForChild("Reload")
local SwingR  = Remotes:WaitForChild("Swing")

Library.ShowToggleFrameInKeybinds = true
Library.ShowCustomCursor = true
Library.NotifySide = "Left"

local Window = Library:CreateWindow({
    Title = 'Mr.p.goodguy', Center = true, AutoShow = true, Resizable = true,
    ShowCustomCursor = true, NotifySide = "Left", TabPadding = 8, MenuFadeTime = 0.2,
})

local Tabs = {
    Main = Window:AddTab('Main'),
    Rage = Window:AddTab('Rage'),
    ESP  = Window:AddTab('ESP'),
    About = Window:AddTab('声明'),
    ['UI Settings'] = Window:AddTab('UI Settings'),
}

--================================================================== 枪械
-- 弹药属性自适应：不同枪可能用不同属性名
local function ammoAttrs(tool)
    local cur, max, client
    for k, v in pairs(tool:GetAttributes()) do
        if type(v) == "number" then
            local lk = string.lower(k)
            if lk:find("clientammo") then client = k
            elseif lk:find("maxammo") then max = k
            elseif lk:find("currentammo") or lk == "ammo" or lk == "clip" then cur = k end
        end
    end
    return cur or "CurrentAmmo", max or "MaxAmmo", client or "ClientAmmo"
end

local function isGun(tool)
    if not tool then return false end
    for k in pairs(tool:GetAttributes()) do
        if string.lower(k):find("ammo") then return true end
    end
    return false
end

local dumpedToolInfo = false
local gunScanLast = 0

-- 拿不到枪时把角色/背包结构打出来，方便定位武器挂在哪
local function dumpGunContext(char)
    if tick() - gunScanLast < 5 then return end
    gunScanLast = tick()
    local names = {}
    for _, d in ipairs(char:GetChildren()) do
        names[#names + 1] = d.ClassName .. ":" .. d.Name
    end
    local bag = {}
    local bp = Plr:FindFirstChildOfClass("Backpack")
    if bp then
        for _, d in ipairs(bp:GetChildren()) do
            local tag = ""
            pcall(function()
                if d:IsA("Tool") and isGun(d) then tag = "(gun)" end
            end)
            bag[#bag + 1] = d.ClassName .. ":" .. d.Name .. tag
        end
    end
    dlog("gun scan | char: " .. table.concat(names, ", "))
    dlog("gun scan | bag: " .. table.concat(bag, ", "))
end

local function getGun()
    local char = Plr.Character
    if not char then return nil end
    local tool = char:FindFirstChildOfClass("Tool")
    if tool and not dumpedToolInfo then
        dumpedToolInfo = true
        local attrs = {}
        for k, v in pairs(tool:GetAttributes()) do attrs[#attrs+1] = k .. "=" .. tostring(v) end
        local kids = {}
        for _, d in ipairs(tool:GetChildren()) do kids[#kids+1] = d.ClassName .. ":" .. d.Name end
        dlog("tool=" .. tool.Name .. " | attrs: " .. table.concat(attrs, ", "))
        dlog("tool children: " .. table.concat(kids, ", "))
    end
    if tool then return tool end

    -- 空手：只把角色/背包结构打进日志，不动武器栏
    dumpGunContext(char)
    return nil
end

-- 自动学习游戏真实发包结构：hook 一次 FireServer 就能拿到准确字段
local learnedData = nil
pcall(function()
    if not hookmetamethod then return end
    local old
    old = hookmetamethod(game, "__namecall", function(self, ...)
        if getnamecallmethod() == "FireServer" and self == FireR then
            local a = {...}
            if a[2] == "Fire" and type(a[3]) == "table" then
                learnedData = a[3]
            end
        end
        return old(self, ...)
    end)
end)

-- Firepoint 多路径回退：优先真枪口，其次枪身，最后才退到身体
local dumpedToolTree = false
local function firepointOf(tool)
    if not tool then return nil, "none" end
    local tries = {
        {"Firepoint", function() return tool:FindFirstChild("Firepoint", true) end},
        {"Muzzle",    function() return tool:FindFirstChild("Muzzle", true) end},
        {"BarrelEnd", function() return tool:FindFirstChild("BarrelEnd", true) end},
        {"Base",      function() return tool:FindFirstChild("Base", true) end},
        {"BodyAttach",function() return tool:FindFirstChild("BodyAttach", true) end},
        {"Handle",    function() return tool:FindFirstChild("Handle") end},
    }
    for _, t in ipairs(tries) do
        local ok, p = pcall(t[2])
        if ok and typeof(p) == "Instance" and p:IsA("BasePart") then
            return p, t[1]
        end
    end
    -- 全都没找到：把 Tool 的子结构写一次日志，方便定位真实部件名
    if not dumpedToolTree then
        dumpedToolTree = true
        local names = {}
        for _, d in ipairs(tool:GetDescendants()) do
            if d:IsA("BasePart") then names[#names+1] = d.Name end
            if #names >= 20 then break end
        end
        dlog("tool parts: " .. table.concat(names, ", "))
    end
    return nil, "none"
end

local BULLET_SKIN = { key = '默认', inst = nil, scale = 1, orig = {} }

-- 缩放子弹模型（只改动本地那份，别人看到的还是原大小）
local function applyBulletScale(inst, scale)
    if not inst then return end
    local parts = {}
    if inst:IsA("BasePart") then parts[1] = inst end
    pcall(function()
        for _, d in ipairs(inst:GetDescendants()) do
            if d:IsA("BasePart") then parts[#parts + 1] = d end
        end
    end)
    for _, part in ipairs(parts) do
        local base = BULLET_SKIN.orig[part]
        if not base then
            base = part.Size
            BULLET_SKIN.orig[part] = base
        end
        pcall(function() part.Size = base * (scale or 1) end)
    end
end

local function getBullet()
    if BULLET_SKIN.inst and BULLET_SKIN.inst.Parent then return BULLET_SKIN.inst end
    local m = RS:FindFirstChild("Models")
    local b = m and m:FindFirstChild("Bullets")
    if not b then return nil end
    if BULLET_SKIN.key and BULLET_SKIN.key ~= '默认' then
        local want = b:FindFirstChild(BULLET_SKIN.key)
        if want then return want end          -- C4 之类可能是 Model，不限制类型
    end
    local d = b:FindFirstChild("Default")
    if d and d:IsA("BasePart") then return d end
    return nil
end

local function rayParams()
    local p = RaycastParams.new()
    p.FilterType = Enum.RaycastFilterType.Exclude
    p.FilterDescendantsInstances = {Plr.Character}
    return p
end

local function resolveHit(origin, dir)
    local ok, r = pcall(function() return workspace:Raycast(origin, dir * 2000, rayParams()) end)
    if ok then return r end
    return nil
end

-- 目标：真人玩家 + Humans/Monsters 里的 NPC（按名字去重）
-- 尸体判定：目标被打死后会进 Workspace.Corpses，绝不能再锁它们
local function isCorpse(m)
    if not m then return true end
    local cf = workspace:FindFirstChild("Corpses")
    if cf and m:IsDescendantOf(cf) then return true end
    return false
end

-- 全图角色缓存：兜底找那些不在 Humans/Monsters 里的角色（隐身/改名/移出文件夹）
local EXTRA = { list = {}, last = 0 }
local function refreshExtra()
    local deep = Toggles.DeepScan and Toggles.DeepScan.Value
    local interval = deep and 1.5 or 1
    if tick() - EXTRA.last < interval then return end
    EXTRA.last = tick()
    local allowZero = Toggles.IncludeZeroHp and Toggles.IncludeZeroHp.Value
    local list = {}
    local ok = pcall(function()
        if deep then
            -- 深度扫描：遍历 workspace 全部后代
            for _, m in ipairs(workspace:GetDescendants()) do
                if m:IsA("Model") then
                    local hum = m:FindFirstChildOfClass("Humanoid")
                    if hum then
                        local hp = hum.Health
                        if hp > 0 or (allowZero and hp >= 0) then
                            list[#list+1] = m
                        end
                    end
                end
            end
        else
            for _, m in ipairs(workspace:GetChildren()) do
                if m:IsA("Model") then
                    local hum = m:FindFirstChildOfClass("Humanoid")
                    if hum and (hum.Health > 0 or (allowZero and hum.Health >= 0)) then list[#list+1] = m end
                    for _, c in ipairs(m:GetChildren()) do
                        if c:IsA("Model") then
                            local h2 = c:FindFirstChildOfClass("Humanoid")
                            if h2 and (h2.Health > 0 or (allowZero and h2.Health >= 0)) then list[#list+1] = c end
                        end
                    end
                end
            end
        end
    end)
    if ok then EXTRA.list = list end
end

local function gatherTargets()
    local list, playerNames = {}, {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= Plr then
            playerNames[p.Name] = true
            local ch = p.Character
            local hum = ch and ch:FindFirstChildOfClass("Humanoid")
            local allowZero = Toggles.IncludeZeroHp and Toggles.IncludeZeroHp.Value
            if hum and (hum.Health > 0 or (allowZero and hum.Health >= 0)) and not isCorpse(ch) then
                list[#list+1] = {char = ch, hum = hum, name = p.Name, isPlayer = true}
            end
        end
    end
    local myName = Plr.Name
    local myDisplay = Plr.DisplayName
    local myChar = Plr.Character

    -- 兜底：全图扫描到的其它角色
    refreshExtra()
    local seenChar = {}
    for _, t in ipairs(list) do seenChar[t.char] = true end
    for _, m in ipairs(EXTRA.list) do
        if not seenChar[m] and m ~= myChar and m.Name ~= myName and m.Name ~= myDisplay then
            local hum = m:FindFirstChildOfClass("Humanoid")
            local allowZero3 = Toggles.IncludeZeroHp and Toggles.IncludeZeroHp.Value
            if hum and (hum.Health > 0 or (allowZero3 and hum.Health >= 0)) and not isCorpse(m) then
                seenChar[m] = true
                list[#list+1] = {char = m, hum = hum, name = m.Name, isPlayer = false}
            end
        end
    end

    for _, folderName in ipairs({"Humans", "Monsters"}) do
        local folder = workspace:FindFirstChild(folderName)
        if folder then
            for _, m in ipairs(folder:GetChildren()) do
                local hum = m:FindFirstChildOfClass("Humanoid")
                local allowZero2 = Toggles.IncludeZeroHp and Toggles.IncludeZeroHp.Value
                if hum and (hum.Health > 0 or (allowZero2 and hum.Health >= 0))
                    and not isCorpse(m)
                    and m ~= myChar            -- 排除自己的克隆实例
                    and m.Name ~= myName       -- 排除同名克隆
                    and m.Name ~= myDisplay
                    and not playerNames[m.Name] then
                    list[#list+1] = {char = m, hum = hum, name = m.Name, isPlayer = false}
                end
            end
        end
    end
    return list
end

-- 一帧隐身的状态与"发包锚点"
-- anchor = 隐身移动前的真实头部/根部位置：隐身时角色每帧被搬到极远点，
-- 若发包/锁定/距离还用实时位置，origin 会离身体几十万 studs，包被丢、目标一个都锁不到
local INVIS = {
    on = false,
    offset = Vector3.new(500, -200000, -50000),
    busy = false,
    anchor = nil,

}

-- 一帧隐身启用时，实时位置不可信，几何计算一律用锚点
local function anchorActive()
    if not INVIS.anchor then return false end
    if Toggles.RealInvis and Toggles.RealInvis.Value then return true end
    return false
end

local function invisAnchor()
    if not anchorActive() then return nil end
    return INVIS.anchor
end

-- 隐身时的一切几何计算都以锚点为准（角色/相机都被搬走了）
local function aimOriginPos()
    local char = Plr.Character
    local a = invisAnchor()
    if a then return a.root end
    return char and char.PrimaryPart and char.PrimaryPart.Position
end

local function aimCamPos()
    local cp = Cam.CFrame.Position
    local a = invisAnchor()
    if not a then return cp end
    local hrp = Plr.Character and Plr.Character:FindFirstChild("HumanoidRootPart")
    if hrp then return cp + (a.root - hrp.Position) end
    return a.root
end

local function nearestTarget()
    local char = Plr.Character
    local myPos = aimOriginPos()
    if not myPos then return nil end

    local mode = (Options.TargetType and Options.TargetType.Value) or '全部'
    local best, bestD, bestPlayer = nil, math.huge, nil

    for _, t in ipairs(gatherTargets()) do
        local allowed = true
        if mode == '只打玩家' then allowed = t.isPlayer
        elseif mode == '只打NPC' then allowed = not t.isPlayer end
        if allowed then
            local hrp = t.char:FindFirstChild("HumanoidRootPart") or t.char:FindFirstChild("Head")
            if hrp then
                local d = (hrp.Position - myPos).Magnitude
                if d < 800 then
                    if mode == '玩家优先' and t.isPlayer and not bestPlayer then bestPlayer = hrp end
                    if d < bestD then bestD = d; best = hrp end
                end
            end
        end
    end
    if mode == '玩家优先' and bestPlayer then return bestPlayer end
    return best
end

-- DPS 计量：只读目标血量变化，客观反映服务端到底结算了多少伤害
local DPSM = { on = false, hp = {}, acc = 0, t0 = 0, win = 2 }

task.spawn(function()
    while RUNNING do
        task.wait(0.5)
        if not (Toggles.DpsMeter and Toggles.DpsMeter.Value) then
            DPSM.hp, DPSM.acc, DPSM.t0 = {}, 0, 0
            -- 清空后跳过（Lua 没有 continue）
        else
            local ok, list = pcall(gatherTargets)
            if ok then
                local now = tick()
                local drop = 0
                for _, t in ipairs(list) do
                    local hp = (t.hum and t.hum.Health) or 0
                    local prev = DPSM.hp[t.char]
                    if prev and hp < prev then drop = drop + (prev - hp) end
                    DPSM.hp[t.char] = hp
                end
                DPSM.acc = DPSM.acc + drop
                if DPSM.t0 == 0 then DPSM.t0 = now end
                local span = now - DPSM.t0
                if span >= (DPSM.win or 2) then
                    dlog(string.format("DPS %.1f | %.1fs 内掉血 %.0f | rps=%d",
                        DPSM.acc / span, span, DPSM.acc, math.floor((AIM and AIM.rps) or 0)))
                    DPSM.acc, DPSM.t0 = 0, now
                end
            end
        end
    end
end)

local function directionTo(origin)
    local mode = (Options.AimMode and Options.AimMode.Value) or '鼠标'
    if mode == '最近目标' then
        local t = nearestTarget()
        if t then return (t.Position - origin).Unit end
    elseif mode == '相机' then
        return Cam.CFrame.LookVector
    end
    local mouse = Plr:GetMouse()
    if mouse.Hit then return (mouse.Hit.Position - origin).Unit end
    return Cam.CFrame.LookVector
end


-- 开枪起点：先找枪口，找不到退回角色头部（永远不贴相机，避免第三人称偏出去）
-- 从游戏真实发包里学习"枪口相对头部的偏移"
local muzzleOffset = Vector3.zero
pcall(function()
    if not hookmetamethod then return end
    local old
    old = hookmetamethod(game, "__namecall", function(self, ...)
        if getnamecallmethod() == "FireServer" and self == FireR then
            local a = {...}
            if a[2] == "Fire" and type(a[3]) == "table" then
                local org = a[3].origin
                local head = Plr.Character and Plr.Character:FindFirstChild("Head")
                if org and head and typeof(org) == "Vector3" then
                    local off = org - head.Position
                    if off.Magnitude <= 15 then
                        muzzleOffset = off
                        dlog(string.format("muzzle offset learned: (%.2f, %.2f, %.2f) len=%.2f",
                            off.X, off.Y, off.Z, off.Magnitude))
                    end
                end
            end
        end
        return old(self, ...)
    end)
end)

local function muzzleOrigin()
    local char = Plr.Character
    local head = char and char:FindFirstChild("Head")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local fallback = (head and head.Position) or (hrp and hrp.Position) or Cam.CFrame.Position

    -- 一帧隐身：实时位置每帧被搬到极远点，必须用锚点当枪口
    local invA = INVIS.anchor
    if invA and anchorActive() then
        if muzzleOffset.Magnitude > 0 then
            return invA.head + muzzleOffset
        end
        return invA.head
    end

    -- 学到过真实枪口偏移 → 直接复现
    if muzzleOffset.Magnitude > 0 and head then
        return head.Position + muzzleOffset
    end

    local tool = char and char:FindFirstChildOfClass("Tool")
    if tool then
        for _, name in ipairs({"Firepoint", "Muzzle", "MuzzleAttachment", "Barrel", "Handle"}) do
            local m = tool:FindFirstChild(name, true)
            if m then
                local pos
                if m:IsA("Attachment") then
                    pos = m.WorldPosition
                elseif m:IsA("BasePart") then
                    local att = m:FindFirstChildWhichIsA("Attachment")
                    pos = att and att.WorldPosition or m.Position
                end
                -- 距离校验：离身体超过 25 studs 的部件不可信
                if pos and (pos - fallback).Magnitude <= 25 then return pos end
            end
        end
    end
    return fallback
end

local refill          -- 前向声明，shootOnce 里要用
-- 各武器真实初速（源码里写死的值），用于让包更真实
local WEAPON_VELOCITY = {
    ["AK47"] = 2000, ["AR"] = 2000, ["AR15"] = 2000,
    ["Deagle"] = 5000, ["P250"] = 5000,
    ["Remington"] = 2000, ["Spas 12"] = 2000, ["Spas12"] = 2000,
    ["Suppressed Pistol"] = 2000, ["Suppressed Sniper"] = 4000,
    ["Fortnite"] = 600, ["RPG"] = 875,
}

local HIT_PARTS = { "Head", "UpperTorso", "LowerTorso", "HumanoidRootPart",
                    "LeftUpperArm", "RightUpperArm", "LeftUpperLeg", "RightUpperLeg" }

local CLEAR = { on = false, max = 8 }

local HITRETRY = { name = nil, hp = nil, t = 0, retry = 0 }

local BURST = { on = false, count = 6, lastKey = nil, cd = 0 }

local MP = {
    radius = 0.6,
    samples = 3,
    visibleOnly = false,
    params = (function()
        local p = RaycastParams.new()
        p.FilterType = Enum.RaycastFilterType.Exclude
        p.FilterDescendantsInstances = { Plr.Character }
        return p
    end)(),
}


local HOLD = { active = false }

do
    local UIS = game:GetService("UserInputService")
    UIS.InputBegan:Connect(function(input, gp)
        if gp then return end
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch
            or input.KeyCode == Enum.KeyCode.ButtonR2 then
            HOLD.active = true
        end
    end)
    UIS.InputEnded:Connect(function(input)
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch
            or input.KeyCode == Enum.KeyCode.ButtonR2 then
            HOLD.active = false
        end
    end)
end

-- 提前量：按部件真实速度 + 子弹飞行时间算预测点
-- 目标在跑动时，直接把 Hit 报在"他将会在的位置"，不再打旧身位
local LEAD = {
    on = true,
    maxVel = 150,     -- 超过这个速度视为瞬移/子弹，不预判
    maxLead = 15,     -- 提前量上限（studs）
    speed = 2000,
}

local function leadOn()
    local t = Toggles.LeadAim
    if t then return t.Value end
    return LEAD.on
end

local function partVelocity(part)
    if not part then return Vector3.zero end
    local v
    pcall(function() v = part.AssemblyLinearVelocity end)
    if type(v) ~= "Vector3" then
        pcall(function() v = part.Velocity end)
    end
    if type(v) ~= "Vector3" then return Vector3.zero end
    return v
end

local function leadPos(part, origin, speed)
    local pos = part and part.Position
    if not pos then return nil end
    if not (leadOn() and origin) then return pos end
    local v = partVelocity(part)
    if v.Magnitude < 2 or v.Magnitude > LEAD.maxVel then return pos end
    speed = math.max(speed or LEAD.speed, 100)
    local flight = (pos - origin).Magnitude / speed
    local off = v * flight
    if off.Magnitude > LEAD.maxLead then off = off.Unit * LEAD.maxLead end
    return pos + off
end

-- 自动拾取：扫带 ProximityPrompt 的掉落物，靠近就触发
local PICK = { last = 0, range = 14, scan = 0 }

local PROMPT_CACHE = { list = {}, t = 0, depth = 6 }

local function collectPrompts(node, depth, out)
    if depth > (PROMPT_CACHE.depth or 6) then return end
    local ok, kids = pcall(function() return node:GetChildren() end)
    if not ok then return end
    for _, c in ipairs(kids) do
        if c:IsA("ProximityPrompt") then
            local n = tostring(c.Name)
            if not n:find("Revive") and not n:find("revive") then
                out[#out + 1] = c
            end
        else
            collectPrompts(c, depth + 1, out)
        end
    end
end

local function refreshPrompts()
    if tick() - (PROMPT_CACHE.t or 0) < 5 then return PROMPT_CACHE.list end
    PROMPT_CACHE.t = tick()
    local list = {}
    pcall(function() collectPrompts(workspace, 0, list) end)
    PROMPT_CACHE.list = list
    return list
end

local function pickCandidates()
    local out = {}
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not hrp then return out end
    for _, pr in ipairs(refreshPrompts()) do
        local part = pr.Parent
        local pos = part and part:IsA("BasePart") and part.Position
        if pos then
            local dist = (pos - hrp.Position).Magnitude
            if dist <= (PICK.range or 14) then
                out[#out + 1] = { prompt = pr, dist = dist, name = tostring(pr.Name), obj = part }
            end
        end
    end
    table.sort(out, function(a, b) return a.dist < b.dist end)
    return out
end

task.spawn(function()
    while RUNNING do
        task.wait(0.4)
        if Toggles.AutoPickup and Toggles.AutoPickup.Value then
            local list = pickCandidates()
            for i = 1, math.min(#list, 3) do
                local c = list[i]
                local done = false
                if fireproximityprompt then
                    done = pcall(fireproximityprompt, c.prompt)
                end
                if not done then
                    pcall(function() c.prompt:InputHoldBegin() end)
                    local hold = (c.prompt.HoldDuration or 0) + 0.1
                    task.delay(hold, function()
                        pcall(function() c.prompt:InputHoldEnd() end)
                    end)
                end
                if tick() - (PICK.last or 0) > 1 then
                    PICK.last = tick()
                    dlog(string.format("pickup: %s (%.1f studs)", c.name, c.dist))
                end
            end
        end
    end
end)

-- 性能看护：连续低帧率就自动关掉最吃 CPU 的两个扫描，避免把客户端拖死
local PERF = { slow = 0, lastWarn = 0 }

RunS.Heartbeat:Connect(function(dt)
    if not RUNNING then return end
    if dt > 0.09 then
        PERF.slow = PERF.slow + 1
    else
        PERF.slow = 0
    end
    if PERF.slow >= 60 and tick() - (PERF.lastWarn or 0) > 15 then
        PERF.lastWarn = tick()
        PERF.slow = 0
        local did = false
        if Toggles.AutoPickup and Toggles.AutoPickup.Value then
            pcall(function() Toggles.AutoPickup:SetValue(false) end)
            did = true
        end
        if Toggles.DeepScan and Toggles.DeepScan.Value then
            pcall(function() Toggles.DeepScan:SetValue(false) end)
            did = true
        end
        if Toggles.ESPEnabled and Toggles.ESPEnabled.Value then
            pcall(function() Toggles.ESPEnabled:SetValue(false) end)
            did = true
        end
        dlog("perf: 帧率持续过低，已自动关闭" .. (did and "拾取/深扫/ESP" or "（无可关闭项）"))
    end
end)

local fireCount = 0
local lastEmptyLog = 0
local function shootOnce(verbose, useTarget)
    if useTarget == nil then useTarget = true end
    local tool = getGun()
    if not tool then
        if not lastSkipLog or tick() - lastSkipLog > 5 then
            lastSkipLog = tick()
            dlog("skip: no tool")
        end
        return false, "no gun"
    end

    -- 弹药检查：没子弹就不发包（服务端会拒绝，只会白刷本地视觉和被限速）
    local ac, am = ammoAttrs(tool)
    local curAmmo = tool:GetAttribute(ac) or 0
    if curAmmo <= 0 then
        if tick() - (lastEmptyLog or 0) > 2 then
            lastEmptyLog = tick()
            dlog("no ammo (" .. ac .. "=0), 等待换弹")
        end
        -- 自动补弹
        if Toggles.AutoRefill and Toggles.AutoRefill.Value then
            refill(tool, false)
        end
        return false, "no ammo"
    end

    -- 隐身时枪口/角色的世界坐标都被搬走，直接跳过 firepointOf，用锚点
    -- 兜底：目标已进 Corpses 就别发了（浪费射速还刷日志）
    if AIM.current and isCorpse(AIM.current.Parent) then
        AIM.current = nil
        return false, "corpse"
    end

    local invisNow = anchorActive()
    local fp, srcName
    if invisNow then
        fp, srcName = nil, "invis"
    else
        fp, srcName = firepointOf(tool)
    end
    local origin = fp and fp.WorldCFrame.Position or muzzleOrigin()

    local bullet = getBullet()
    local speed = WEAPON_VELOCITY[tool.Name] or Options.BulletSpeed.Value or 2000

    -- 先选方向：有目标就朝目标，否则朝准星
    local dir = directionTo(origin)
    local target = nil
    if useTarget then
        target = (AIM and AIM.current) or nearestTarget()
        if target then
            local lp = leadPos(target, origin, speed)
            dir = ((lp or target.Position) - origin).Unit
        end
    end

    -- 用同一条射线决定"打到了什么"，保证 Fire 与 Hit 自洽
    -- 命中点：穿墙模式下直接报锁定目标（不做射线，避免高频性能问题）
    local result
    if Toggles.RageThrough and Toggles.RageThrough.Value and AIM.current then
        -- Multipoint：在部位范围内随机采样一个命中点（基准点用提前量后的位置）
        local basePos = leadPos(AIM.current, origin, speed) or AIM.current.Position
        local hitPos = basePos
        if Toggles.MultiPoint and Toggles.MultiPoint.Value then
            local r = MP.radius or 0.6
            local tries = math.max(MP.samples or 3, 1)
            local best = nil
            for _ = 1, tries do
                local th = math.random() * math.pi * 2
                local ph = math.acos(2 * math.random() - 1)
                local off = Vector3.new(
                    math.sin(ph) * math.cos(th),
                    math.sin(ph) * math.sin(th),
                    math.cos(ph)
                ) * r
                local cand = basePos + off
                best = cand
                if MP.visibleOnly then
                    local ok, res = pcall(function()
                        return workspace:Raycast(origin, cand - origin, MP.params)
                    end)
                    if ok and (res == nil or res.Instance:IsDescendantOf(AIM.current.Parent)) then
                        best = cand
                        break
                    end
                else
                    break
                end
            end
            if best then hitPos = best end
        end
        result = {
            Instance = AIM.current,
            Position = hitPos,
            Normal = -dir,
            _through = true,
        }
    else
        result = resolveHit(origin, dir)
    end
    if (not result or not result.Instance) and target then
        result = { Instance = target, Position = leadPos(target, origin, speed) or target.Position, Normal = -dir }
    end

    local data = { direction = dir, velocity = speed, origin = origin }
    if bullet then data.bullet = bullet end
    if tool:GetAttribute("Cooldown") ~= false then
        pcall(function() tool:SetAttribute("Cooldown", false) end)
    end
    local function sendFire()
        local okf = pcall(FireR.FireServer, FireR, tool, "Fire", data)
        if okf then fireCount = fireCount + 1 end
        return okf
    end
    local ok1 = sendFire()

    -- ② 命中上报（实测：没有这一步服务端不算伤害）
    local ok2 = false
    if result and result.Instance then
        local p = result.Position
        local travel = p - origin
        local vel = travel.Unit * speed

        local function sendHit(part, pos)
            return pcall(FireR.FireServer, FireR, tool.Name, "Hit", {
                normal = result.Normal,
                bullet_cframe = CFrame.lookAt(origin, pos),
                hit = part,
                velocity = vel,
                position = pos,
            })
        end

        ok2 = sendHit(result.Instance, p)
        hlProbeCount = hlProbeCount + 1
        if hlProbeCount <= 3 then
            dlog(string.format("hitlog probe#%d: toggle=%s val=%s ok2=%s inst=%s hl=%s",
                hlProbeCount,
                tostring(Toggles.HitLog ~= nil),
                tostring(Toggles.HitLog and Toggles.HitLog.Value),
                tostring(ok2), tostring(result.Instance ~= nil), tostring(hlRecord ~= nil)))
        end
        if ok2 and result.Instance then
            local partRef = result.Instance
            local charRef = partRef.Parent
            local humRef = charRef and charRef:FindFirstChildOfClass("Humanoid")
            local hpBefore = humRef and humRef.Health or 0
            local myHrp0 = Plr.Character and Plr.Character:FindFirstChild("HumanoidRootPart")
            local distTo = myHrp0 and (partRef.Position - myHrp0.Position).Magnitude or 0
            local toolName = tool.Name
            -- 每目标独立采样：0.08 秒内只算一次，避免并发重复累加
            if not HLTRACK then HLTRACK = {} end
            local rec = HLTRACK[charRef]
            local nowT = tick()
            if not rec then
                rec = { hp = hpBefore, t = 0, pending = false }
                HLTRACK[charRef] = rec
            end
            local canCount = (nowT - rec.t) > 0.08 and not rec.pending
            if canCount then
                rec.t = nowT
                rec.hp = hpBefore
                rec.pending = true
            end
            task.delay(0.15, function()
                local h2 = charRef and charRef:FindFirstChildOfClass("Humanoid")
                local dmg = 0
                if canCount and h2 and rec then
                    dmg = math.max(0, rec.hp - h2.Health)
                    rec.hp = h2.Health
                    rec.pending = false
                end
                pcall(hlRecord, partRef, dmg, toolName, distTo)
            end)
        end


    end

    local helper = Plr.PlayerScripts:FindFirstChild("Helper")
    if helper then
        pcall(helper.Fire, helper, "Gun Base", "Shot", tool)
        -- 原生 tracer：交给游戏的 Fx 模块画（与 ACS 自己的弹道一致）
        local wantModel = (BULLET_SKIN.key and BULLET_SKIN.key ~= '默认')
        if (wantModel or FX.tracerSource ~= '自绘线条') and bullet then
            pcall(helper.Fire, helper, "Fx", "Fire Bullet", tool, {
                velocity = speed, bullet = bullet, origin = origin, direction = dir,
            })
            if not FX.tracerTexture then
            end
        end
    end

    if ok1 and FX.play then
        local tchar = (AIM and AIM.current and AIM.current.Parent) or (target and target.Parent) or nil
        FX.play(origin, result and result.Position or nil, tchar)
    end
    local isThrough = false
    if type(result) == "table" then isThrough = result._through == true end
    -- 高频时降频写日志（每 0.5 秒最多一条），避免磁盘 I/O 拖慢射速
    if tick() - (lastFireLog or 0) > 0.5 then
    lastFireLog = tick()
    dlog(string.format("fire src=%s hitOn=%s | Fire=%s Hit=%s",
        isThrough and "through" or srcName,
        result and result.Instance and result.Instance:GetFullName() or "none",
        tostring(ok1), tostring(ok2)))
    end
    return ok1
end

local refillState = {}

function refill(tool, verbose)
    tool = tool or getGun()
    if not tool then return false end

    local ac, am = ammoAttrs(tool)
    local cur = tool:GetAttribute(ac) or 0
    local max = tool:GetAttribute(am) or 0
    if max <= 0 then return false end
    if cur >= max then
        refillState[tool] = nil
        return true
    end

    local now = tick()
    local st = refillState[tool]
    if not st then
        st = { lastTry = 0, tries = 0, base = cur, stuck = nil }
        refillState[tool] = st
    end
    -- 弹药数变了说明有进展，重置重试计数
    if cur ~= st.base then
        st.base = cur
        st.tries = 0
    end

    local char = Plr.Character
    local reloading = char and char:GetAttribute("Reloading")

    -- 解卡：Reloading 卡死超过 6 秒 → 强制 Stop Reload 复位
    if reloading then
        st.stuck = st.stuck or now
        if now - st.stuck > 6 then
            pcall(function() ReloadR:InvokeServer(tool, "Stop Reload") end)
            dlog(string.format("refill unstick (Reloading 卡住 %.0fs)", now - st.stuck))
            st.stuck = nil
            st.lastTry = 0
        end
        return false
    end
    st.stuck = nil

    if tool:GetAttribute("CanReload") == false then return false end

    -- 重试间隔：ReloadTime + 0.6s，丢包就下一轮再来
    local gap = math.max((tool:GetAttribute("ReloadTime") or 3) + 0.6, 2.0)
    if now - st.lastTry < gap then return false end
    st.lastTry = now
    st.tries = st.tries + 1

    -- 换弹入口分两套（来自 Character 脚本）：
    --   霰弹枪 → InvokeServer(tool, "Start Reload")
    --   普通枪 → InvokeServer(tool)          返回值 true 才会播动画
    local isShotgun = tool:GetAttribute("Shotgun") == true
    local ok, ret
    if isShotgun then
        -- 霰弹枪：第一次只发入口；失败后补发逐颗 New Shell
        ok = pcall(function() ReloadR:InvokeServer(tool, "Start Reload") end)
        ret = "shotgun"
        if st.tries >= 2 then
            local need = math.max(max - cur, 1)
            task.spawn(function()
                for i = 1, math.min(need, 12) do
                    task.wait(0.12)
                    if not RUNNING then break end
                    pcall(function() ReloadR:InvokeServer(tool, "New Shell") end)
                end
                task.wait(0.1)
                pcall(function() ReloadR:InvokeServer(tool, "Stop Reload") end)
            end)
            ret = "shotgun+shells(" .. need .. ")"
        end
    else
        ok, ret = pcall(function() return ReloadR:InvokeServer(tool) end)
    end

    dlog(string.format("refill try#%d ammo=%d/%d entry=%s ok=%s ret=%s",
        st.tries, cur, max, isShotgun and "Start Reload" or "bare", tostring(ok), tostring(ret)))

    if st.tries >= 4 and verbose then
        Library:Notify("换弹连续失败，可能被服务端拒绝", 3)
    end
    return ok
end

local lastSwitch = 0
local function switchToNextGun()
    if tick() - lastSwitch < 0.8 then return false end
    local char = Plr.Character
    if not char then return false end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local backpack = Plr:FindFirstChild("Backpack")
    if not (hum and backpack) then return false end
    local current = char:FindFirstChildOfClass("Tool")

    for _, t in ipairs(backpack:GetChildren()) do
        if t:IsA("Tool") and t ~= current and isGun(t) then
            local ac = ammoAttrs(t)
            local cur = t:GetAttribute(ac) or 0
            if cur > 0 then
                local ok = pcall(function() hum:EquipTool(t) end)
                if ok then
                    lastSwitch = tick()
                    dlog(string.format("switch -> %s (%d)", t.Name, cur))
                    return true
                end
            end
        end
    end
    return false
end

local function mk(class, props)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    return o
end

--================================================================== ESP（渲染结构取自验证过能出框的版本）
local ESP = {
    Objects = {},
    FontSize = 11,
    MaxDistance = 300,
}

local gui = Instance.new("ScreenGui")
gui.Name = "ESP_" .. tostring(math.random(100000, 999999))
gui.IgnoreGuiInset = true            -- 与 WorldToViewportPoint 坐标系对齐，修偏框
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
pcall(function() gui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)

local function mk(class, props)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    return o
end

local CORNER_POS = {
    {0.5, -14, 0.5, -14}, {0.5, 14, 0.5, -14},
    {0.5, -14, 0.5, 14},  {0.5, 14, 0.5, 14},
}
local CORNER_ROT = {45, -45, -45, 45}

local function buildEntry()
    local e = {}

    e.Box = mk("Frame", {
        Parent = gui, BackgroundColor3 = Color3.fromRGB(0, 0, 0),
        BackgroundTransparency = 0.82, BorderSizePixel = 0, Visible = false, ZIndex = 5,
    })
    e.GradFill = mk("UIGradient", { Parent = e.Box, Enabled = false,
        Color = ColorSequence.new(Color3.fromRGB(119, 120, 255), Color3.fromRGB(0, 0, 0)) })
    e.Stroke = mk("UIStroke", { Parent = e.Box, Color = Color3.fromRGB(255, 255, 255),
        Thickness = 1, Transparency = 0, LineJoinMode = Enum.LineJoinMode.Miter })
    e.GradStroke = mk("UIGradient", { Parent = e.Stroke, Enabled = false,
        Color = ColorSequence.new(Color3.fromRGB(119, 120, 255), Color3.fromRGB(0, 0, 0)) })

    e.Corners = {}
    for i = 1, 8 do
        e.Corners[i] = mk("Frame", {
            Parent = gui, BackgroundColor3 = Color3.fromRGB(255, 255, 255),
            BorderSizePixel = 0, Visible = false, ZIndex = 6,
        })
    end

    e.HpBg = mk("Frame", { Parent = gui, BackgroundColor3 = Color3.fromRGB(0, 0, 0),
        BorderSizePixel = 0, Visible = false, ZIndex = 6 })
    e.Hp = mk("Frame", { Parent = gui, BackgroundColor3 = Color3.fromRGB(255, 255, 255),
        BorderSizePixel = 0, Visible = false, ZIndex = 7 })
    e.HpGrad = mk("UIGradient", { Parent = e.Hp, Rotation = -90, Color = ColorSequence.new{
        ColorSequenceKeypoint.new(0, Color3.fromRGB(200, 0, 0)),
        ColorSequenceKeypoint.new(0.5, Color3.fromRGB(60, 60, 125)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(119, 120, 255))} })

    e.Name = mk("TextLabel", { Parent = gui, BackgroundTransparency = 1, Font = Enum.Font.Code,
        TextSize = ESP.FontSize, TextColor3 = Color3.fromRGB(255, 255, 255),
        TextStrokeTransparency = 0, TextStrokeColor3 = Color3.fromRGB(0, 0, 0),
        RichText = true, AnchorPoint = Vector2.new(0.5, 0.5), Visible = false, ZIndex = 8 })

    e.Dist = mk("TextLabel", { Parent = gui, BackgroundTransparency = 1, Font = Enum.Font.Code,
        TextSize = ESP.FontSize, TextColor3 = Color3.fromRGB(255, 255, 255),
        TextStrokeTransparency = 0, TextStrokeColor3 = Color3.fromRGB(0, 0, 0),
        AnchorPoint = Vector2.new(0.5, 0.5), Visible = false, ZIndex = 8 })

    e.Chams = mk("Highlight", { Parent = gui, FillTransparency = 1, OutlineTransparency = 0,
        OutlineColor = Color3.fromRGB(119, 120, 255), DepthMode = Enum.HighlightDepthMode.AlwaysOnTop,
        Enabled = false })
    return e
end

local function hideEntry(e)
    if not e then return end
    e.Box.Visible = false
    for i = 1, 8 do e.Corners[i].Visible = false end
    e.HpBg.Visible = false
    e.Hp.Visible = false
    e.Name.Visible = false
    e.Dist.Visible = false
    e.Chams.Enabled = false
end

local function destroyEntry(e)
    if not e then return end
    pcall(function() e.Box:Destroy() end)
    for _, c in ipairs(e.Corners or {}) do pcall(function() c:Destroy() end) end
    for _, k in ipairs({"HpBg", "Hp", "Name", "Dist", "Chams"}) do
        if e[k] then pcall(function() e[k]:Destroy() end) end
    end
end

local function collectTargets()
    local list = {}
    local playerNames = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= Plr then
            playerNames[p.Name] = true
            local ch = p.Character
            local hum = ch and ch:FindFirstChildOfClass("Humanoid")
            if hum and hum.Health > 0 then
                list[#list + 1] = { char = ch, hum = hum, name = p.Name, key = "P_" .. p.Name }
            end
        end
    end
    if Toggles.ESPNPC and Toggles.ESPNPC.Value then
        for _, folderName in ipairs({"Humans", "Monsters"}) do
            local folder = workspace:FindFirstChild(folderName)
            if folder then
                for _, m in ipairs(folder:GetChildren()) do
                    local hum = m:FindFirstChildOfClass("Humanoid")
                    if hum and hum.Health > 0 and m ~= Plr.Character
                        and m.Name ~= Plr.Name and m.Name ~= Plr.DisplayName
                        and not playerNames[m.Name] then
                        list[#list + 1] = { char = m, hum = hum, name = m.Name,
                            key = "N_" .. folderName .. "_" .. m.Name }
                    end
                end
            end
        end
    end
    return list
end

local espDiagLast = 0
local rotAngle = -45
local lastTick = tick()

local function updater()
    if not (Toggles.ESPEnabled and Toggles.ESPEnabled.Value) then
        for _, e in pairs(ESP.Objects) do hideEntry(e) end
        return
    end

    local list = collectTargets()
    local seen = {}
    local shown = 0

    for _, t in ipairs(list) do
        seen[t.key] = true
        local e = ESP.Objects[t.key]
        if not e then
            e = buildEntry()
            ESP.Objects[t.key] = e
        end

        local char = t.char
        local hrp = char:FindFirstChild("HumanoidRootPart")
        local hum = char:FindFirstChild("Humanoid")

        if hrp and hum and hum.Health > 0 then
            -- 投影：优先真实包围盒，退回两点估算
            local center, size
            local okBB = pcall(function()
                local cf, sz = char:GetBoundingBox()
                center, size = cf.Position, sz
            end)
            if not okBB or not center then
                center = hrp.Position
                size = Vector3.new(2, 5, 1)
            end

            local sp, onScreen = Cam:WorldToViewportPoint(center)
            local distU = (Cam.CFrame.Position - hrp.Position).Magnitude / 3.5714285714

            if onScreen and sp.Z > 0 and distU <= ESP.MaxDistance then
                -- 透视缩放：w/h 用世界尺寸换算到屏幕像素
                local tanHalf = math.tan(math.rad(Cam.FieldOfView / 2))
                local sc = (Cam.ViewportSize.Y / 2) / (sp.Z * tanHalf)
                local w = math.clamp(size.X * sc, 6, 1400)
                local h = math.clamp(size.Y * sc, 8, 1600)
                local x = sp.X - w / 2
                local y = sp.Y - h / 2

                local alpha = 1
                if ESP.FadeOnDistance then
                    alpha = math.clamp(1 - (distU / ESP.MaxDistance) * 0.85, 0.15, 1)
                end

                e.Box.Visible = Toggles.ESPBoxes and Toggles.ESPBoxes.Value or false
                e.Box.Position = UDim2.fromOffset(x, y)
                e.Box.Size = UDim2.fromOffset(w, h)
                e.Stroke.Transparency = 1 - alpha
                e.GradFill.Enabled = Toggles.ESPGradient and Toggles.ESPGradient.Value or false
                e.GradStroke.Enabled = e.GradFill.Enabled

                if e.GradFill.Enabled then
                    rotAngle = rotAngle + (tick() - lastTick) * 300 * math.cos(math.pi / 4 * tick() - math.pi / 2)
                    e.GradFill.Rotation = rotAngle
                    e.GradStroke.Rotation = rotAngle
                end
                lastTick = tick()

                -- 角标（全部 AnchorPoint 0,0，绝对像素摆放）
                local showC = Toggles.ESPCorners and Toggles.ESPCorners.Value
                local cw, chh = w / 5, h / 5
                local cp = {
                    {x, y, cw, 1}, {x, y, 1, chh},
                    {x + w - cw, y, cw, 1}, {x + w - 1, y, 1, chh},
                    {x, y + h - 1, cw, 1}, {x, y + h - chh, 1, chh},
                    {x + w - cw, y + h - 1, cw, 1}, {x + w - 1, y + h - chh, 1, chh},
                }
                for i = 1, 8 do
                    local f = e.Corners[i]
                    local d = cp[i]
                    f.Visible = showC
                    f.Position = UDim2.fromOffset(d[1], d[2])
                    f.Size = UDim2.fromOffset(d[3], d[4])
                    f.BackgroundTransparency = 1 - alpha
                end

                local hp = math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
                local showHp = Toggles.ESPHealth and Toggles.ESPHealth.Value
                e.HpBg.Visible = showHp
                e.Hp.Visible = showHp
                e.HpBg.Position = UDim2.fromOffset(x - 6, y)
                e.HpBg.Size = UDim2.fromOffset(2.5, h)
                e.Hp.Position = UDim2.fromOffset(x - 6, y + h * (1 - hp))
                e.Hp.Size = UDim2.fromOffset(2.5, h * hp)

                e.Name.Visible = Toggles.ESPNames and Toggles.ESPNames.Value or false
                e.Name.Text = string.format('(<font color="rgb(255,0,0)">E</font>) %s', t.name)
                e.Name.TextSize = ESP.FontSize
                e.Name.Position = UDim2.fromOffset(x + w / 2, y - 10)

                e.Dist.Visible = Toggles.ESPDist and Toggles.ESPDist.Value or false
                e.Dist.Text = string.format("%d m", math.floor(distU))
                e.Dist.TextSize = ESP.FontSize
                e.Dist.Position = UDim2.fromOffset(x + w / 2, y + h + 10)

                e.Chams.Enabled = Toggles.ESPChams and Toggles.ESPChams.Value or false
                e.Chams.Adornee = char

                if e.Box.Visible then shown = shown + 1 end
            else
                hideEntry(e)
            end
        else
            hideEntry(e)
        end
    end

    for key, e in pairs(ESP.Objects) do
        if not seen[key] then hideEntry(e) end
    end

    if tick() - espDiagLast > 3 then
        espDiagLast = tick()
        dlog(string.format("esp targets=%d shown=%d objs=%d gui=%s",
            #list, shown, (function() local n = 0 for _ in pairs(ESP.Objects) do n = n + 1 end return n end)(),
            tostring(gui.Parent ~= nil)))
    end
end



--================================================================== 视觉 AA（yaw / 姿势 / 隐藏头）
local VA = {
    yawOn = false, yawAngle = 180, yawSpin = 0,
    yawMode = '固定', tweenAmp = 90, tweenSpeed = 2,
    rollOn = false, rollAngle = 180, rollMode = '固定', rollSpeed = 2, _rt = 0,
    pitchOn = false, pitchAngle = 45, pitchMode = '固定', pitchAmp = 30, pitchSpeed = 3, _pitch = 0, _pt = 0,
    poseKey = "无", pose = nil,
    poseT = 0.4, freeze = true,
    hideHead = false, localHands = false,
    jitterHz = 6,
    _track = nil, _angle = 0,
}

local POSE_IDS = {
    -- R6 动画（catgg 同款）
    ["隐形"]       = "rbxassetid://282574440",
    ["乱飞1"]      = "rbxassetid://215384594",
    ["乱飞2"]      = "rbxassetid://68339848",
    -- R6 官方
    ["挥手"]       = "rbxassetid://128777973",
    ["指"]         = "rbxassetid://128853357",
    ["大笑"]       = "rbxassetid://129423131",
    ["欢呼"]       = "rbxassetid://129423030",
    ["跳舞1"]      = "rbxassetid://1824359985",
    ["跳舞2"]      = "rbxassetid://1824368424",
    ["跳舞3"]      = "rbxassetid://1824918765",
    ["摔倒"]       = "rbxassetid://180436148",
    ["待机"]       = "rbxassetid://180435571",
    ["跑步"]       = "rbxassetid://180435792",
    ["走路"]       = "rbxassetid://180426354",
    ["跳跃"]       = "rbxassetid://125750702",
    -- R6 官方核心动画（客户端自带，必定可用），冻结后姿势很怪，适合"乱飞"观感
    ["爬墙"]       = "rbxassetid://507765644",
    ["游泳"]       = "rbxassetid://507784897",
    ["游泳漂"]     = "rbxassetid://507785072",
    ["坐下"]       = "rbxassetid://507768375",
    ["下落"]       = "rbxassetid://507767968",
    ["官方跑"]     = "rbxassetid://507767714",
}

local function vaClearPose()
    if VA._track then
        pcall(function() VA._track:Stop() end)
        pcall(function() VA._track:Destroy() end)
        VA._track = nil
    end
end

local function vaApplyPose(key)
    vaClearPose()
    if key == "无" then return end
    local id = POSE_IDS[key]
    if not id then return end
    local char = Plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local animator = hum and (hum:FindFirstChildOfClass("Animator") or hum)
    if not animator then return end
    local anim = Instance.new("Animation")
    anim.AnimationId = id
    local ok, track = pcall(function() return animator:LoadAnimation(anim) end)
    if ok and track then
        local freezePose = (VA.freeze ~= false) and key ~= "无"
        local loopPose = not freezePose
        pcall(function()
            track.Priority = Enum.AnimationPriority.Action4
            track.Looped = true
            track:Play()
            if loopPose then
                -- 循环播放：别人能看到持续动作
                track:AdjustSpeed(1)
            else
                -- 冻结姿势：保持一个奇怪体型
                track:AdjustSpeed(0)
                local len = track.Length or 0
                track.TimePosition = (len > 0 and len * (VA.poseT or 0.4)) or 0.3
            end
        end)
        VA._track = track
        task.delay(1.2, function()
            local len = track.Length
            dlog(string.format("pose %s playing=%s len=%.2f loop=%s", key, tostring(track.IsPlaying), len, tostring(loopPose)))
            if len <= 0 then
                dlog("pose " .. key .. " 无效（ID 拉不到内容）")
            end
        end)
    else
        dlog("pose " .. key .. " 加载失败")
    end
end

-- 本地举手：改 Shoulder 的 C0（只有自己看得到）
local vaSavedShoulders = {}
local function vaLocalHands(on)
    local char = Plr.Character
    if not char then return end
    for _, n in ipairs({ "RightShoulder", "LeftShoulder", "Right Shoulder", "Left Shoulder" }) do
        local j = char:FindFirstChild(n, true)
        if j and j:IsA("Motor6D") then
            if on then
                if not vaSavedShoulders[j] then vaSavedShoulders[j] = j.C0 end
                local sgn = (n:find("Right") and -1) or 1
                pcall(function()
                    j.C0 = CFrame.new(0, 0.4, 0) * CFrame.Angles(math.rad(sgn * 155), 0, 0)
                end)
            else
                if vaSavedShoulders[j] then
                    pcall(function() j.C0 = vaSavedShoulders[j] end)
                    vaSavedShoulders[j] = nil
                end
            end
        end
    end
end

local function vaState()
    return {
        yaw = (Toggles.VAOn and Toggles.VAOn.Value) == true,
        angle = (Options.VAAngle and Options.VAAngle.Value) or 180,
        spin = (Options.VASpin and Options.VASpin.Value) or 0,
        pose = (Options.VAPose and Options.VAPose.Value) or '无',
        hands = (Toggles.VAHands and Toggles.VAHands.Value) == true,
        hide = (Toggles.VAHideHead and Toggles.VAHideHead.Value) == true,
    }
end

local function vaUpdate()
    local char = Plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not (hum and hrp) then return end

    local st = vaState()

    -- yaw：改朝向（会复制给别人）
    if st.yaw then
        hum.AutoRotate = false
        local mode = VA.yawMode or '固定'
        if mode == '旋转' then
            VA._angle = (VA._angle or 0) + (st.spin > 0 and st.spin or 5)
        elseif mode == '背对敌人' then
            -- 只在静止时背对；移动中恢复朝向，避免倒着走
            local moving = hum.MoveDirection.Magnitude > 0.1
                or (hrp.AssemblyLinearVelocity and hrp.AssemblyLinearVelocity.Magnitude > 2)
            if moving then
                pcall(function() hum.AutoRotate = true end)
                VA._angle = nil
                return
            end
            local okL, list = pcall(gatherTargets)
            local best, bestD = nil, math.huge
            if okL then
                for _, t in ipairs(list) do
                    if t.char then
                        local p2 = t.char:FindFirstChild("HumanoidRootPart")
                        if p2 then
                            local d = (p2.Position - hrp.Position).Magnitude
                            if d < bestD then bestD, best = d, p2.Position end
                        end
                    end
                end
            end
            if best then
                local away = hrp.Position - best
                if away.Magnitude > 0.1 then
                    local look = CFrame.lookAt(hrp.Position, hrp.Position + away.Unit)
                    pcall(function() hrp.CFrame = look end)
                    VA._angle = nil
                    return
                end
            end
            VA._angle = st.angle
        elseif mode == '抖动' then
            local nowJ = os.clock()
            local hz = VA.jitterHz or 6
            if hz >= 30 then
                VA._angle = math.random() * 360      -- 每帧乱转
            elseif not VA._jt or nowJ - VA._jt >= (1 / math.max(hz, 0.5)) then
                VA._jt = nowJ
                VA._angle = math.random() * 360
            end
            VA._angle = VA._angle or 0
        elseif mode == '摆动' then
            local now = os.clock()
            local dt = now - (VA._last or now)
            VA._last = now
            VA._t = (VA._t or 0) + (VA.tweenSpeed or 2) * dt

            -- 基准角度：默认用滑块值；开启「以背对为基准」时取背离最近敌人的方向
            local mid = st.angle or 180
            if Toggles.TweenFaceAway and Toggles.TweenFaceAway.Value then
                local okL, list = pcall(gatherTargets)
                if okL then
                    local best, bestD = nil, math.huge
                    for _, t in ipairs(list) do
                        if t.char then
                            local p2 = t.char:FindFirstChild("HumanoidRootPart")
                            if p2 then
                                local d = (p2.Position - hrp.Position).Magnitude
                                if d < bestD then bestD, best = d, p2.Position end
                            end
                        end
                    end
                    if best then
                        local away = hrp.Position - best
                        if away.Magnitude > 0.1 then
                            mid = math.deg(math.atan2(-away.X, -away.Z))
                        end
                    end
                end
            end
            VA._angle = mid + math.sin(VA._t) * (VA.tweenAmp or 90)
        else
            VA._angle = st.angle
        end
        local pos = hrp.Position
        local pitch = 0
        if VA.pitchOn then
            local pm = VA.pitchMode or '固定'
            if pm == '摆动' then
                VA._pt = (VA._pt or 0) + (VA.pitchSpeed or 3) * 0.016
                pitch = math.sin(VA._pt) * (VA.pitchAmp or 30)
            elseif pm == '抖动' then
                pitch = (math.random() * 2 - 1) * (VA.pitchAmp or 30)
            else
                pitch = VA.pitchAngle or 45
            end
        end
        local roll = 0
        if VA.rollOn then
            local rm = VA.rollMode or '固定'
            if rm == '旋转' then
                VA._rt = (VA._rt or 0) + (VA.rollSpeed or 2) * 1
                roll = VA._rt % 360
            elseif rm == '摆动' then
                VA._rt = (VA._rt or 0) + (VA.rollSpeed or 2) * 0.016
                roll = math.sin(VA._rt) * (VA.rollAngle or 180)
            elseif rm == '抖动' then
                roll = math.random() * 360
            else
                roll = VA.rollAngle or 180
            end
        end
        pcall(function()
            hrp.CFrame = CFrame.new(pos) * CFrame.Angles(math.rad(pitch), math.rad(VA._angle), math.rad(roll))
        end)
    else
        hum.AutoRotate = true
    end

    -- 本地举手：每帧压一遍，防止被动画覆盖
    if st.hands then
        pcall(vaLocalHands, true)
    end

    -- 隐藏头：只影响本地
    local head = char:FindFirstChild("Head")
    if head then
        if st.hide then
            if head.LocalTransparencyModifier ~= 1 then head.LocalTransparencyModifier = 1 end
        else
            if head.LocalTransparencyModifier ~= 0 then head.LocalTransparencyModifier = 0 end
        end
    end
end


--================================================================== 自动躲避（被打瞬移）
local DODGE = {
    enabled = false,
    distance = 60,
    cooldown = 1.2,
    lastDodge = 0,
    lastHealth = nil,
}

local function dodgeNow()
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not (hrp and hum) then return false end

    local startY = hrp.Position.Y
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { char }

    -- 最多试 8 个方向，找到有地面的落点才传
    for _ = 1, 8 do
        local angle = math.random() * math.pi * 2
        local dir = Vector3.new(math.cos(angle), 0, math.sin(angle))
        local probe = hrp.Position + dir * DODGE.distance + Vector3.new(0, 6, 0)

        local ok, res = pcall(function()
            return workspace:Raycast(probe, Vector3.new(0, -60, 0), params)
        end)
        if ok and res then
            local landY = res.Position.Y
            -- 高度差太大说明是悬崖/虚空，跳过
            if math.abs(landY - startY) <= 40 then
                local dest = res.Position + Vector3.new(0, 4, 0)
                pcall(function() hrp.CFrame = CFrame.new(dest) end)
                dlog(string.format("dodge -> (%.0f, %.0f, %.0f) dy=%.0f", dest.X, dest.Y, dest.Z, landY - startY))
                return true
            end
        end
    end
    dlog("dodge: 没有安全落点，取消这次瞬移")
    return false
end

RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    if not (Toggles.DodgeOn and Toggles.DodgeOn.Value) then
        DODGE.lastHealth = nil
        return
    end
    local char = Plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then DODGE.lastHealth = nil; return end

    local hp = hum.Health
    if DODGE.lastHealth and hp < DODGE.lastHealth - 0.5 and hp > 0 then
        if tick() - DODGE.lastDodge >= DODGE.cooldown then
            DODGE.lastDodge = tick()
            pcall(dodgeNow)
        end
    end
    DODGE.lastHealth = hp
end)


--================================================================== 自动治疗（受伤传到治疗点）
local HEAL = {
    enabled = false,
    busy = false,
    maxWait = 5,
    point = nil,          -- Vector3，治疗点坐标
    wait = 0.8,           -- 在治疗点停留时间
    cooldown = 0,         -- 无限速
    lastHeal = 0,
    lastHp = nil,
    lastHpTime = 0,
}

local function healTeleport()
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not (hrp and hum and HEAL.point) then return end
    if HEAL.busy and tick() - (HEAL.busyAt or 0) < 6 then return end

    HEAL.busy = true
    HEAL.busyAt = tick()
    HEAL.warned = false
    HEAL.reTp = 0
    local back = hrp.Position
    local beforeHp = hum.Health
    local maxHp = hum.MaxHealth
    local t0 = tick()
    local lastHp = beforeHp
    local noGain = 0

    -- 传送到治疗点（贴地）
    -- 记录的点本身就是 RootPart 位置（已离地），不能盲目 +3
    local dest = HEAL.point
    local found = false
    pcall(function()
        local pr = RaycastParams.new()
        pr.FilterType = Enum.RaycastFilterType.Exclude
        pr.FilterDescendantsInstances = { char }
        local hit = workspace:Raycast(HEAL.point + Vector3.new(0, 3, 0), Vector3.new(0, -30, 0), pr)
        if hit and hit.Position then
            dest = hit.Position + Vector3.new(0, 3, 0)
            found = true
        end
    end)
    if not found then dest = HEAL.point end
    pcall(forceTeleport, hrp, hum, dest)

    -- 用 HealthChanged 事件即时感知满血（比轮询快一整帧）
    local full = false
    local done = false
    local conn
    local c1 = Plr.Character
    local h1 = c1 and c1:FindFirstChildOfClass("Humanoid")
    if h1 then
        conn = h1.HealthChanged:Connect(function(hp)
            if hp >= h1.MaxHealth - 0.5 then
                full = true
                done = true
            end
        end)
    end

    while tick() - t0 < 120 do   -- 最长 2 分钟，防止永久卡住
        if done then break end
        task.wait(0.016)
        -- 每帧钉在治疗点，防止被打飞/滑走
        local cfix = Plr.Character
        local hfix = cfix and cfix:FindFirstChild("HumanoidRootPart")
        if hfix and HEAL.point then
            pcall(function()
                hfix.CFrame = CFrame.new(dest)
            end)
        end
        local c2 = Plr.Character
        local h2 = c2 and c2:FindFirstChildOfClass("Humanoid")
        if not h2 or h2.Health <= 0 then break end
        if h2.Health >= h2.MaxHealth - 0.5 then full = true; break end

        -- 治疗中血量暴跌（被蹲点）→ 放弃治疗，瞬移逃开
        if h2.Health <= 0 then break end
        if h2.Health < beforeHp - 20 then
            dlog("heal: 被蹲点，放弃治疗并逃开")
            local ang = math.random() * math.pi * 2
            local off = Vector3.new(math.cos(ang), 0, math.sin(ang)) * 80
            local cE = Plr.Character
            local hE = cE and cE:FindFirstChild("HumanoidRootPart")
            local humE = cE and cE:FindFirstChildOfClass("Humanoid")
            if hE then pcall(forceTeleport, hE, humE, hE.Position + off + Vector3.new(0, 4, 0)) end
            HEAL.escapeUntil = tick() + 1.5   -- 1.5 秒内不再去治疗点
            break
        end

        -- 治疗中血量又掉了 → 立刻重新传送（刷新位置，甩掉锁定）
        if h2.Health < lastHp - 0.5 and tick() - t0 > 0.15 then
            pcall(function()
                local h22 = Plr.Character and Plr.Character:FindFirstChild("HumanoidRootPart")
                if h22 then
                    local jitter = Vector3.new(math.random(-4,4), 0, math.random(-4,4))
                    h22.CFrame = CFrame.new(HEAL.point + Vector3.new(0, 3, 0) + jitter)
                end
            end)
            HEAL.reTp = (HEAL.reTp or 0) + 1
            if HEAL.reTp % 5 == 1 then dlog("heal: 被追击，重新定位") end
            lastHp = h2.Health
            noGain = 0
        elseif h2.Health > lastHp + 0.1 then
            lastHp = h2.Health
            noGain = 0
        else
            noGain = noGain + 0.033
            -- 满血才返回模式：不因无效而中止，只记录
            if noGain >= 0.6 and tick() - t0 > 1 then
                if not HEAL.warned then
                    HEAL.warned = true
                    dlog("heal: 血量未涨，继续等待")
                end
            end
        end
    end
    if conn then pcall(function() conn:Disconnect() end) end

    -- 传回原位
    local c3 = Plr.Character
    local h3 = c3 and c3:FindFirstChild("HumanoidRootPart")
    if h3 then pcall(function() h3.CFrame = CFrame.new(back) end) end

    local hu = Plr.Character and Plr.Character:FindFirstChildOfClass("Humanoid")
    local nowHp = hu and hu.Health or beforeHp
    dlog(string.format("heal %.0f -> %.0f / %.0f (%.1fs %s)",
        beforeHp, nowHp, maxHp, tick() - t0,
        full and "满血" or (nowHp <= beforeHp + 0.5 and "无效" or "部分")))
    HEAL.busy = false
end

-- 即时触发：HealthChanged 比 Heartbeat 快一拍
local function bindHeal(char)
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return end
    hum.HealthChanged:Connect(function(hp)
        if not RUNNING then return end
        if not (Toggles.HealOn and Toggles.HealOn.Value) then return end
        if hp <= 0 or hp >= hum.MaxHealth - 0.5 then return end
        if HEAL.busy then return end
        if tick() - HEAL.lastHeal < HEAL.cooldown then return end
        HEAL.lastHeal = tick()
        pcall(healTeleport)
    end)
end

if Plr.Character then bindHeal(Plr.Character) end
Plr.CharacterAdded:Connect(function(c)
    HEAL.busy = false
    HEAL.lastHeal = 0
    task.wait(0.2)
    bindHeal(c)
end)

-- 轮询兜底：血量不变时 HealthChanged 不会触发，这里补上
RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    do
        if HEAL.busy and tick() - (HEAL.busyAt or 0) > 6 then
            HEAL.busy = false
            dlog("heal: busy 超时释放")
        end
        if HEAL.escapeUntil and tick() < HEAL.escapeUntil then
            -- 刚逃开，暂不去治疗点
        elseif Toggles.HealOn and Toggles.HealOn.Value and not HEAL.busy then
            if tick() - HEAL.lastHeal >= HEAL.cooldown then
                local char = Plr.Character
                local hum = char and char:FindFirstChildOfClass("Humanoid")
                if hum and hum.Health > 0 and hum.Health < hum.MaxHealth - 0.5 then
                    HEAL.lastHeal = tick()
                    pcall(healTeleport)
                end
            end
        end
    end
end)

--================================================================== 大头（放大目标 Head）
local HEADBOX = { enabled = false, scale = 4, saved = {} }

local function headboxApply(list)
    for _, t in ipairs(list or {}) do
        local head = t.char and t.char:FindFirstChild("Head")
        if head and head:IsA("BasePart") then
            if not HEADBOX.saved[head] then
                HEADBOX.saved[head] = {
                    size = head.Size,
                    collide = head.CanCollide,
                    massless = head.Massless,
                    transparency = head.Transparency,
                }
            end
            local base = HEADBOX.saved[head]
            pcall(function()
                head.CanCollide = false
                head.Massless = true
                local ns = base.size * HEADBOX.scale
                if head.Size ~= ns then head.Size = ns end
                if head.Transparency < 1 then head.Transparency = 1 end
            end)
        end
    end
end

local function headboxRestore()
    for head, base in pairs(HEADBOX.saved) do
        pcall(function()
            if head and head.Parent then
                head.Size = base.size
                head.CanCollide = base.collide
                head.Massless = base.massless
                head.Transparency = base.transparency
            end
        end)
    end
    HEADBOX.saved = {}
end

task.spawn(function()
    while RUNNING do
        task.wait(0.5)
        local on = (Toggles.HeadBox and Toggles.HeadBox.Value) or (Toggles.HeadBoxRage and Toggles.HeadBoxRage.Value)
        if on then
            local ok, list = pcall(gatherTargets)
            if ok then pcall(headboxApply, list) end
        elseif next(HEADBOX.saved) then
            pcall(headboxRestore)
        end
    end
end)

--================================================================== 传送
local TP = {
    lastLog = 0,
    follow = false,
    target = nil,
    origin = nil,
    height = 9,
    offset = 3,
    Drop = nil,
}

local function tpNames()
    local t = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= Plr and p.Character and p.Character:FindFirstChild("HumanoidRootPart") then
            t[#t + 1] = p.Name
        end
    end
    return t
end

local function tpToPlayer(name)
    if not name or name == "" then return false, "没选人" end
    local p = Players:FindFirstChild(name)
    local char = p and p.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local myChar = Plr.Character
    local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
    if not (hrp and myHrp) then return false, "目标不存在" end

    local dest = hrp.Position - hrp.CFrame.LookVector * 5 + Vector3.new(0, 3, 0)
    pcall(function() myHrp.CFrame = CFrame.new(dest) end)
    dlog(string.format("tp -> %s", name))
    return true
end

-- 跟随悬浮
RunS.RenderStepped:Connect(function()
    if not RUNNING or not TP.follow then return end
    -- 治疗中让位（否则每帧被拉回目标头顶，治疗永远不生效）
    if HEAL.busy then return end
    local myChar = Plr.Character
    local myHrp = myChar and myChar:FindFirstChild("HumanoidRootPart")
    if not myHrp then return end

    local name = TP.target or (Options.TPPlayer and Options.TPPlayer.Value)
    local p = name and Players:FindFirstChild(name)
    local ch = p and p.Character
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    local hrp = ch and ch:FindFirstChild("HumanoidRootPart")

    if hrp and hum and hum.Health > 0 then
        local dest = hrp.Position + Vector3.new(0, TP.height, 0) - hrp.CFrame.LookVector * TP.offset
        pcall(forceTeleport, myHrp, hum, dest)
    else
        if TP.origin then
            pcall(function() myHrp.CFrame = CFrame.new(TP.origin) end)
            dlog("tp follow: 目标失效，已返回原点")
        end
        TP.follow = false
        TP.origin = nil
        if Toggles.TPFollow and Toggles.TPFollow.Value then
            pcall(function() Toggles.TPFollow:SetValue(false) end)
        end
    end
end)

-- 玩家列表定时刷新
task.spawn(function()
    while RUNNING do
        task.wait(10)
        local names = tpNames()
        if TP.Drop then pcall(function() TP.Drop:Refresh(names, true) end) end
    end
end)

--================================================================== 角色属性（移速/跳跃/重力）
local MOVE = {
    speed = 16, speedOn = false,
    jump = 50,  jumpOn = false,
    grav = 196.2, gravOn = false,
    infJump = false,
}

RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    local char = Plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return end

    if MOVE.speedOn then
        if hum.WalkSpeed ~= MOVE.speed then pcall(function() hum.WalkSpeed = MOVE.speed end) end
    end
    if MOVE.jumpOn then
        pcall(function()
            if hum.UseJumpPower then
                if hum.JumpPower ~= MOVE.jump then hum.JumpPower = MOVE.jump end
            else
                if hum.JumpHeight ~= MOVE.jump / 6 then hum.JumpHeight = MOVE.jump / 6 end
            end
        end)
    end
    if MOVE.gravOn then
        pcall(function()
            if workspace.Gravity ~= MOVE.grav then workspace.Gravity = MOVE.grav end
        end)
    end
end)

-- 无限跳
do
    local UIS = game:GetService("UserInputService")
    UIS.JumpRequest:Connect(function()
        if not RUNNING or not MOVE.infJump then return end
        local char = Plr.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then
            pcall(function()
                hum:ChangeState(Enum.HumanoidStateType.Jumping)
            end)
        end
    end)
end

--================================================================== 无敌罩移除 + 目标诊断
local FF = { strip = false, lastLog = 0 }

task.spawn(function()
    while RUNNING do
        task.wait(0.3)
        if Toggles.StripFF and Toggles.StripFF.Value then
        local ok, list = pcall(gatherTargets)
        if ok then
        for _, t in ipairs(list) do
            local ch = t.char
            if ch then
                for _, f in ipairs(ch:GetDescendants()) do
                    if f:IsA("ForceField") then
                        pcall(function() f:Destroy() end)
                    end
                end
                local hum = ch:FindFirstChildOfClass("Humanoid")
                if hum then
                    for _, f in ipairs(hum:GetChildren()) do
                        if f:IsA("ForceField") then
                            pcall(function() f:Destroy() end)
                        end
                    end
                end
            end
        end
        end
        end
    end
end)

-- 目标状态诊断：每秒记录锁定目标的血量/无敌罩
task.spawn(function()
    while RUNNING do
        task.wait(1)
        if Toggles.FFDebug and Toggles.FFDebug.Value then
        local t = AIM and AIM.current
        if t and t.Parent then
            local ch = t.Parent
            local hum = ch:FindFirstChildOfClass("Humanoid")
            local ff = ch:FindFirstChildOfClass("ForceField")
                or (hum and hum:FindFirstChildOfClass("ForceField"))
            dlog(string.format("target %s hp=%.0f/%.0f ff=%s",
                ch.Name,
                hum and hum.Health or -1,
                hum and hum.MaxHealth or -1,
                tostring(ff ~= nil)))
        end
        end
    end
end)

--================================================================== 头部（低头 + 转头，仅本地可见）
local NECK = {
    on = false, angle = 40,
    yawOn = false, yawMode = '固定', yawAngle = 90, yawSpeed = 3, yawAmp = 60,
    _yaw = 0, _t = 0, _last = 0,
    saved = {},
}

RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    local char = Plr.Character
    if not char then return end
    local neck = char:FindFirstChild("Neck", true)
    if not neck or not neck:IsA("Motor6D") then return end

    local downOn = false
    local yawOn = false

    if downOn or yawOn then
        if not NECK.saved[neck] then NECK.saved[neck] = neck.C0 end

        local pitch = downOn and NECK.angle or 0
        local yaw = 0
        if yawOn then
            local mode = NECK.yawMode or '固定'
            local now = os.clock()
            local dt = now - (NECK._last or now)
            NECK._last = now
            if mode == '旋转' then
                NECK._yaw = (NECK._yaw or 0) + (NECK.yawSpeed or 3) * dt * 90
            elseif mode == '摆动' then
                NECK._t = (NECK._t or 0) + (NECK.yawSpeed or 3) * dt
                NECK._yaw = (NECK.yawAngle or 90) + math.sin(NECK._t) * (NECK.yawAmp or 60)
            elseif mode == '抖动' then
                NECK._yaw = math.random() * 360
            else
                NECK._yaw = NECK.yawAngle or 90
            end
            yaw = NECK._yaw
        end

        pcall(function()
            neck.C0 = NECK.saved[neck] * CFrame.Angles(math.rad(pitch), math.rad(yaw), 0)
        end)
    elseif NECK.saved[neck] then
        pcall(function() neck.C0 = NECK.saved[neck] end)
        NECK.saved[neck] = nil
    end
end)

--================================================================== 多目标开火
local MULTI = { on = false, count = 3 }

-- 多目标：一帧内对多个目标各发一组 Fire+Hit
local function multiFire()
    local ok, list = pcall(gatherTargets)
    if not ok or #list == 0 then return 0 end
    local cam = workspace.CurrentCamera
    local camPos = aimCamPos()
    local camLook = cam.CFrame.LookVector

    -- 按角度排序（最靠近准星的优先）
    local want = (Options.TargetType and Options.TargetType.Value) or '全部'
    local maxDist = AIM.maxDist or 2000
    local hasBlack = next(AIM.black) ~= nil
    local scored = {}
    for _, t in ipairs(list) do
        -- ① 类型过滤（值和下拉一致）
        local typeOK
        if want == '只打玩家' then typeOK = t.isPlayer == true
        elseif want == '只打NPC' then typeOK = t.isPlayer ~= true
        else typeOK = true end

        -- ② 名单过滤
        local nameOK = true
        if AIM.white and AIM.white[t.name] then nameOK = false end
        if hasBlack and not (AIM.black and AIM.black[t.name]) then nameOK = false end

        -- ③ 距离过滤
        local distOK = false
        local char = t.char
        local hrp = char and char:FindFirstChild("HumanoidRootPart")
        local part = char and char:FindFirstChild("Head")
        if part and hrp then
            distOK = (hrp.Position - camPos).Magnitude <= maxDist
        end

        if typeOK and nameOK and distOK then
            local to = (part.Position - camPos)
            local ang = math.deg(math.acos(math.clamp(to.Unit:Dot(camLook), -1, 1)))
            if ang <= (AIM.fov or 180) / 2 then
                local score = ang
                if want == '玩家优先' and t.isPlayer then score = score - 500 end
                scored[#scored + 1] = { part = part, ang = score, name = t.name, isPlayer = t.isPlayer }
            end
        end
    end
    table.sort(scored, function(a, b) return a.ang < b.ang end)

    local sent = 0
    for i = 1, math.min(#scored, MULTI.count or 3) do
        local old = AIM.current
        AIM.current = scored[i].part
        local okS = pcall(shootOnce, false, true)
        AIM.current = old
        if okS then sent = sent + 1 end
    end
    return sent
end

--================================================================== 命中日志（cat 风格）
local HITLOG = {
    gui = nil,
    container = nil,
    rows = {},
    max = 12,
    life = 4,
    rowH = 14,
    gap = 0,
    size = 11,
    padX = 4,
    bgT = 0.45,
    posY = 92,
}

local function hlInit()
    if HITLOG.gui and HITLOG.gui.Parent and HITLOG.container and HITLOG.container.Parent then return true end
    local g = Instance.new("ScreenGui")
    g.Name = "BloodyHitLog"
    g.ResetOnSpawn = false
    g.IgnoreGuiInset = true
    g.DisplayOrder = 20
    local ok = pcall(function() g.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
    if not ok or not g.Parent then
        pcall(function() g.Parent = Plr:WaitForChild("PlayerGui") end)
    end
    if not g.Parent then return false end

    local c = Instance.new("Frame")
    c.Name = "LogContainer"
    c.Position = UDim2.fromOffset(10, 92)
    c.Size = UDim2.fromOffset(400, 500)
    c.BackgroundTransparency = 1
    c.Parent = g

    HITLOG.gui, HITLOG.container = g, c
    return true
end

local function hlReposition()
    for i, r in ipairs(HITLOG.rows) do
        if r.bg and r.bg.Parent then
            r.bg.Position = UDim2.fromOffset(0, (i - 1) * (HITLOG.rowH + HITLOG.gap))
        end
    end
end

local function hlRemove(row)
    if not row or not row.bg or not row.bg.Parent then return end
    pcall(function()
        TweenService:Create(row.bg, TweenInfo.new(0.2), { BackgroundTransparency = 1 }):Play()
    end)
    if row.lbl then
        pcall(function() TweenService:Create(row.lbl, TweenInfo.new(0.2), { TextTransparency = 1 }):Play() end)
    end
    task.delay(0.25, function() pcall(function() row.bg:Destroy() end) end)
end

local function hlAdd(text)
    if not hlInit() then return end
    if #HITLOG.rows >= HITLOG.max then
        hlRemove(table.remove(HITLOG.rows, 1))
        hlReposition()
    end

    -- 宽度贴合文字
    local TextService = game:GetService("TextService")
    local okS, sz = pcall(function()
        return TextService:GetTextSize(text, HITLOG.size, Enum.Font.Code, Vector2.new(2000, 40))
    end)
    local W = math.clamp((okS and sz and sz.X or 100) + HITLOG.padX * 2 + 2, 40, 500)

    local bg = Instance.new("Frame")
    bg.Size = UDim2.fromOffset(W, HITLOG.rowH)
    bg.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
    bg.BackgroundTransparency = 0.45
    bg.BorderSizePixel = 0
    bg.Parent = HITLOG.container

    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(1, -HITLOG.padX * 2, 1, 0)
    lbl.Position = UDim2.fromOffset(HITLOG.padX, 0)
    lbl.BackgroundTransparency = 1
    lbl.Text = text
    lbl.TextColor3 = Color3.fromRGB(240, 240, 240)
    lbl.TextSize = HITLOG.size
    lbl.Font = Enum.Font.Code
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.TextYAlignment = Enum.TextYAlignment.Center
    lbl.Parent = bg

    local row = { bg = bg, lbl = lbl }
    HITLOG.rows[#HITLOG.rows + 1] = row
    bg.Position = UDim2.fromOffset(0, (#HITLOG.rows - 1) * (HITLOG.rowH + HITLOG.gap))

    task.delay(HITLOG.life, function()
        if not bg or not bg.Parent then return end
        local idx = table.find(HITLOG.rows, row)
        if idx then
            table.remove(HITLOG.rows, idx)
            hlRemove(row)
            hlReposition()
        end
    end)
end

local function hlClear()
    for _, r in ipairs(HITLOG.rows) do
        if r.bg then pcall(function() r.bg:Destroy() end) end
    end
    HITLOG.rows = {}
end


hlRecord = function(part, damage, toolName, dist)
    if not (Toggles.HitLog and Toggles.HitLog.Value) then return end
    local pn = part and part.Name or "?"
    local short = pn:gsub("UpperTorso","Torso"):gsub("LowerTorso","Torso")
        :gsub("LeftUpperArm","L.Arm"):gsub("RightUpperArm","R.Arm")
        :gsub("LeftLowerArm","L.Arm"):gsub("RightLowerArm","R.Arm")
        :gsub("LeftUpperLeg","L.Leg"):gsub("RightUpperLeg","R.Leg")
        :gsub("LeftLowerLeg","L.Leg"):gsub("RightLowerLeg","R.Leg")
    local tname = tostring(part and part.Parent and part.Parent.Name or "?")
    pcall(hlAdd, string.format("%s %s %d", short, tname, math.floor(tonumber(damage) or 0)))
end


--================================================================== 传送辅助（解除布娃娃）
local function forceTeleport(hrp, hum, dest)
    if not (hrp and dest) then return false end
    if hum then
        pcall(function()
            local st = hum:GetState()
            if st == Enum.HumanoidStateType.Physics
                or st == Enum.HumanoidStateType.Ragdoll
                or hum.PlatformStand then
                hum.PlatformStand = false
                hum:ChangeState(Enum.HumanoidStateType.GettingUp)
            end
        end)
    end
    pcall(function()
        hrp.CFrame = CFrame.new(dest)
        hrp.AssemblyLinearVelocity = Vector3.zero
        hrp.AssemblyAngularVelocity = Vector3.zero
    end)
    -- 布娃娃状态下物理会覆盖，再补一次
    task.delay(0.08, function()
        pcall(function()
            if hrp and hrp.Parent then
                hrp.CFrame = CFrame.new(dest)
                hrp.AssemblyLinearVelocity = Vector3.zero
            end
        end)
    end)
    return true
end

--================================================================== 免疫坠落伤
-- 游戏按落地瞬间的垂直速度算伤害，客户端拦不住服务端扣血，那就别让他落得太快：
-- 下落速度钳制 + 贴地前垂直速度清零（等于自己给自己加个缓冲垫）
local NOFALL = { maxDown = 30, probe = 6 }

RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    if not (Toggles.NoFallDamage and Toggles.NoFallDamage.Value) then return end
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not (hrp and hum) then return end
    if hum.Health <= 0 then return end

    local v = hrp.AssemblyLinearVelocity
    local limit = NOFALL.maxDown or 30
    if v.Y < -limit then
        hrp.AssemblyLinearVelocity = Vector3.new(v.X, -limit, v.Z)
        v = hrp.AssemblyLinearVelocity
    end

    -- 快贴地了就清零垂直速度
    if v.Y < -15 then
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { char }
        local ok, hit = pcall(function()
            return workspace:Raycast(hrp.Position, Vector3.new(0, -(NOFALL.probe or 6), 0), params)
        end)
        if ok and hit then
            hrp.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z)
        end
    end
end)

--================================================================== 一帧隐身（真隐身）
RunS.Heartbeat:Connect(function()
    if not RUNNING then return end
    if not (Toggles.RealInvis and Toggles.RealInvis.Value) then
        if INVIS.anchor then
            INVIS.anchor = nil
            dlog("invis: 关闭，锚点清除")
        end
        return
    end
    if INVIS.busy then return end
    local char = Plr.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not (hum and hrp) then return end

    -- 搬走之前记下真实位置：发包（muzzleOrigin）用这个锚点
    local head0 = char:FindFirstChild("Head")
    INVIS.anchor = {
        head = (head0 and head0.Position) or hrp.Position,
        root = hrp.Position,
        t = tick(),
    }

    INVIS.busy = true
    local origCF = hrp.CFrame
    local origOff = hum.CameraOffset
    local far = origCF * CFrame.new(INVIS.offset)

    pcall(function()
        hrp.CFrame = far
        -- 相机补偿，自己看画面不乱
        hum.CameraOffset = far:ToObjectSpace(CFrame.new(origCF.Position)).Position
    end)

    -- 关键：真的等一帧，让位置复制出去
    RunS.RenderStepped:Wait()

    pcall(function()
        if hrp and hrp.Parent then hrp.CFrame = origCF end
        if hum and hum.Parent then hum.CameraOffset = origOff end
    end)
    INVIS.busy = false
end)

--================================================================== 传送刺杀（EmiliaHook 式）
local TPSTRIKE = {
    on = false,
    stay = 0.5,
    cd = 0.5,
    behind = 3,
    checkFF = true,
    downCheck = true,
    downHp = 15,
    lastTrigger = 0,
    active = false,
    origin = nil,
    target = nil,
}

task.spawn(function()
    while RUNNING do
        task.wait(0.1)
        local enabled = Toggles.TPStrike and Toggles.TPStrike.Value
        if not enabled then
            TPSTRIKE.active = false
            TPSTRIKE.origin = nil
        end
        local myChar = Plr.Character
        local myRoot = myChar and myChar:FindFirstChild("HumanoidRootPart")
        local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")

        if enabled and not TPSTRIKE.active and (tick() - TPSTRIKE.lastTrigger >= TPSTRIKE.cd)
            and myRoot and myHum then

        local ok, list = pcall(gatherTargets)
        local done = false
        if ok then
            for _, t in ipairs(list) do
                if t.isPlayer and t.char then
                    local tRoot = t.char:FindFirstChild("HumanoidRootPart")
                    local tHum = t.hum
                    if tRoot and tHum and tHum.Health > 0 then
                        local can = true
                        if TPSTRIKE.checkFF and t.char:FindFirstChildOfClass("ForceField") then can = false end
                        if can and TPSTRIKE.downCheck and tHum.Health <= TPSTRIKE.downHp then can = false end
                        if can and AIM.white and AIM.white[t.name] then can = false end
                        if can then
                            local behind = tRoot.CFrame * CFrame.new(0, 0, TPSTRIKE.behind)
                            TPSTRIKE.origin = myRoot.CFrame
                            pcall(forceTeleport, myRoot, myHum, behind.Position)
                            TPSTRIKE.active = true
                            TPSTRIKE.lastTrigger = tick()
                            TPSTRIKE.target = t.name
                            dlog(string.format("tp strike -> %s", t.name))
                            task.delay(TPSTRIKE.stay, function()
                                if TPSTRIKE.origin and myRoot and myRoot.Parent then
                                    pcall(forceTeleport, myRoot, myHum, TPSTRIKE.origin.Position)
                                end
                                TPSTRIKE.active = false
                                TPSTRIKE.origin = nil
                            end)
                            done = true
                            break
                        end
                    end
                end
                if done then break end
            end
        end
        end
    end
end)

--================================================================== 一键最强配置
local PRESET = {
    toggles = {
        { "FastFire", false }, { "AutoSwitch", true }, { "AutoRefill", true },
        { "RageOn", true }, { "RageAutoFire", true }, { "RageHoldEmpty", false },
        { "RageThrough", true }, { "MultiPoint", false }, { "RageLOS", false },
        { "RageClear", true }, { "DodgeOn", true }, { "HealOn", true },
        { "HealBtn", true }, { "TPStrike", false },
        { "HeadBoxRage", false }, { "ESPEnabled", true }, { "ESPBoxes", true },
        { "ESPCorners", true }, { "ESPGradient", true }, { "ESPHealth", true },
        { "ESPNames", true }, { "ESPDist", true }, { "ESPChams", true },
        { "ESPNPC", false }, { "HitLog", true }, { "DeepScan", true },
        { "IncludeZeroHp", false },
        { "StripFF", false }, { "MoveSpeedOn", true }, { "MoveInfJump", true },
    },
    options = {
        { "RageFov", 180 }, { "RageDist", 2000 }, { "RageRps", 200 },
        { "ClearMax", 6 }, { "BurstCount", 8 },
        { "RagePriority", "血量最低" }, { "RageMode", "静默" }, { "RagePart", "Head" },
        { "RageSmooth", 0.35 }, { "RageFovDraw", false }, { "RagePredict", false },
        { "HeadBoxScale", 25 }, { "MoveSpeed", 30 },
        { "DodgeDist", 60 }, { "DodgeCD", 1.2 },
        { "TPStay", 0.5 }, { "TPCd", 0.5 }, { "TPBehind", 3 },
        { "ESPMaxDist", 2000 }, { "TargetType", "玩家优先" },
    },
}

local function applyPreset()
    local n = 0
    for _, pair in ipairs(PRESET.toggles) do
        local key, val = pair[1], pair[2]
        local t = Toggles[key]
        if t and t.SetValue then
            pcall(function() t:SetValue(val) end)
            n = n + 1
        end
    end
    for _, pair in ipairs(PRESET.options) do
        local key, val = pair[1], pair[2]
        local o = Options[key]
        if o and o.SetValue then
            pcall(function() o:SetValue(val) end)
            n = n + 1
        end
    end
    dlog(string.format("preset applied: %d/%d", n, #PRESET.toggles + #PRESET.options))
    return n
end

-- 启动时自动应用默认配置
task.delay(2, function()
    if RUNNING then
        pcall(applyPreset)
        dlog("默认配置已应用")
    end
end)

--================================================================== 屏幕快捷键条（隐身 / 治疗）
local HEALBTN_ORIGIN = nil

local HB = {
    gui = nil, root = nil, handle = nil,
    invisBtn = nil, invisStroke = nil,
    healBtn = nil, healStroke = nil,
    accent = Color3.fromRGB(0, 190, 255),
    bg = Color3.fromRGB(22, 24, 31),
    bgOn = Color3.fromRGB(0, 95, 130),
    healOn = Color3.fromRGB(36, 150, 88),
    healBack = Color3.fromRGB(150, 85, 30),
    path = "bloody_hotbar.txt",
}

local function hbSavePos()
    if not (writefile and HB.root) then return end
    local p = HB.root.Position
    pcall(function()
        writefile(HB.path, string.format("%d,%d", math.floor(p.X.Offset), math.floor(p.Y.Offset)))
    end)
end

local function hbLoadPos()
    if not (readfile and isfile and isfile(HB.path)) then return nil, nil end
    local ok, txt = pcall(readfile, HB.path)
    if ok and type(txt) == "string" then
        local x, y = txt:match("(%-?%d+),(%-?%d+)")
        if x and y then return tonumber(x), tonumber(y) end
    end
    return nil, nil
end

local function hbMakeBtn(parent, text)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(1, 0, 0, 40)
    b.BackgroundColor3 = HB.bg
    b.BackgroundTransparency = 0.08
    b.AutoButtonColor = false
    b.Text = text
    b.TextColor3 = Color3.fromRGB(232, 236, 244)
    b.TextSize = 15
    b.Font = Enum.Font.GothamBold
    b.BorderSizePixel = 0
    b.Parent = parent
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 7)
    c.Parent = b
    local st = Instance.new("UIStroke")
    st.Thickness = 1
    st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    st.Transparency = 0.35
    st.Color = HB.accent
    st.Parent = b
    return b, st
end

local function healBtnTeleport()
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not (hrp and HEAL.point) then
        Library:Notify("没有记录治疗点", 2)
        return
    end
    local dest = HEAL.point
    pcall(function()
        local pr = RaycastParams.new()
        pr.FilterType = Enum.RaycastFilterType.Exclude
        pr.FilterDescendantsInstances = { char }
        local hit = workspace:Raycast(HEAL.point + Vector3.new(0, 8, 0), Vector3.new(0, -40, 0), pr)
        if hit then dest = hit.Position end
    end)
    pcall(function() hrp.CFrame = CFrame.new(dest + Vector3.new(0, 3, 0)) end)
    dlog("healbtn: 传送到治疗点")
end

local function hbToggleInvis()
    if HB.lastDrag and tick() - HB.lastDrag < 0.25 then return end
    local key = 'RealInvis'
    local cur = Toggles[key] and Toggles[key].Value or false
    local nv = not cur
    if Toggles[key] then
        pcall(function() Toggles[key]:SetValue(nv) end)
        Toggles[key].Value = nv
    end
    if HB.invisBtn then
        HB.invisBtn.Text = nv and "隐身 ON" or "隐身 OFF"
        HB.invisBtn.BackgroundColor3 = nv and HB.bgOn or HB.bg
        if HB.invisStroke then HB.invisStroke.Color = nv and Color3.fromRGB(120, 240, 255) or HB.accent end
    end
    dlog("hotbar: 隐身 -> " .. tostring(nv))
end

local function hbHealClick()
    if HB.lastDrag and tick() - HB.lastDrag < 0.25 then return end
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if not hrp then return end
    if HEALBTN_ORIGIN then
        pcall(forceTeleport, hrp, char:FindFirstChildOfClass("Humanoid"), HEALBTN_ORIGIN)
        HEALBTN_ORIGIN = nil
        if HB.healBtn then
            HB.healBtn.Text = "治疗"
            HB.healBtn.BackgroundColor3 = HB.healOn
        end
        dlog("healbtn: 返回原位")
    else
        if not HEAL.point then
            Library:Notify("没有记录治疗点", 2)
            return
        end
        HEALBTN_ORIGIN = hrp.Position
        healBtnTeleport()
        if HB.healBtn then
            HB.healBtn.Text = "返回"
            HB.healBtn.BackgroundColor3 = HB.healBack
        end
    end
end

function hbSync()
    if not (HB.gui and HB.gui.Parent) then return end
    local on = Toggles.RealInvis and Toggles.RealInvis.Value
    if HB.invisBtn then
        HB.invisBtn.Text = on and "隐身 ON" or "隐身 OFF"
        HB.invisBtn.BackgroundColor3 = on and HB.bgOn or HB.bg
        if HB.invisStroke then
            HB.invisStroke.Color = on and Color3.fromRGB(120, 240, 255) or HB.accent
            HB.invisStroke.Transparency = on and 0.1 or 0.35
        end
    end
    if HB.healBtn then
        HB.healBtn.Visible = (Toggles.HealBtn and Toggles.HealBtn.Value) == true
        HB.healBtn.Text = HEALBTN_ORIGIN and "返回" or "治疗"
        HB.healBtn.BackgroundColor3 = HEALBTN_ORIGIN and HB.healBack or HB.healOn
    end
end

local function hotbarBuild()
    if HB.gui and HB.gui.Parent then return end
    local g = Instance.new("ScreenGui")
    g.Name = "BloodyHotBar"
    g.ResetOnSpawn = false
    g.IgnoreGuiInset = true
    g.DisplayOrder = 24
    pcall(function() g.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)

    local root = Instance.new("Frame")
    root.Size = UDim2.fromOffset(112, 0)
    root.AutomaticSize = Enum.AutomaticSize.Y
    local sx, sy = hbLoadPos()
    root.Position = UDim2.new(0, sx or 0, 0, sy or 0)
    if not sx then
        local vp = workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize or Vector2.new(800, 450)
        root.Position = UDim2.new(0, vp.X - 128, 0, math.floor(vp.Y * 0.55))
    end
    root.BackgroundColor3 = HB.bg
    root.BackgroundTransparency = 0.45
    root.BorderSizePixel = 0
    root.Parent = g
    local rc = Instance.new("UICorner")
    rc.CornerRadius = UDim.new(0, 9)
    rc.Parent = root
    local rst = Instance.new("UIStroke")
    rst.Thickness = 1
    rst.Transparency = 0.4
    rst.Color = HB.accent
    rst.Parent = root

    local lay = Instance.new("UIListLayout")
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    lay.Padding = UDim.new(0, 4)
    lay.Parent = root

    local pad = Instance.new("UIPadding")
    pad.PaddingTop = UDim.new(0, 4)
    pad.PaddingLeft = UDim.new(0, 4)
    pad.PaddingRight = UDim.new(0, 4)
    pad.PaddingBottom = UDim.new(0, 4)
    pad.Parent = root

    -- 拖动柄
    local handle = Instance.new("TextButton")
    handle.Size = UDim2.new(1, 0, 0, 22)
    handle.BackgroundTransparency = 1
    handle.Text = "☰ 拖动"
    handle.TextColor3 = Color3.fromRGB(150, 158, 172)
    handle.TextSize = 12
    handle.Font = Enum.Font.GothamMedium
    handle.BorderSizePixel = 0
    handle.LayoutOrder = 1
    handle.Parent = root

    local invBtn, invSt = hbMakeBtn(root, "隐身 OFF")
    invBtn.LayoutOrder = 2
    local healBtn, healSt = hbMakeBtn(root, "治疗")
    healBtn.LayoutOrder = 3
    healBtn.BackgroundColor3 = HB.healOn

    -- 整条都能拖：按住任何地方移动超过阈值即视为拖动，松手不算点击
    local UIS2 = game:GetService("UserInputService")
    local dragging, dragStart, startPos, moved = false, nil, nil, false
    root.InputBegan:Connect(function(input, gp)
        if gp then return end
        local t = input.UserInputType
        if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
            dragging = true
            moved = false
            dragStart = input.Position
            startPos = root.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    if dragging and moved then
                        HB.lastDrag = tick()
                        hbSavePos()
                    end
                    dragging = false
                end
            end)
        end
    end)
    UIS2.InputChanged:Connect(function(input)
        if not dragging then return end
        local t = input.UserInputType
        if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
        local d = input.Position - dragStart
        if not moved and d.Magnitude > 3 then moved = true end
        if moved then
            -- 钳制在屏幕内，避免拖丢
            local vp = (workspace.CurrentCamera and workspace.CurrentCamera.ViewportSize) or Vector2.new(800, 450)
            local x = math.clamp(startPos.X.Offset + d.X, -16, vp.X - 40)
            local y = math.clamp(startPos.Y.Offset + d.Y, -8, vp.Y - 32)
            root.Position = UDim2.new(0, x, 0, y)
        end
    end)

    invBtn.MouseButton1Click:Connect(hbToggleInvis)
    healBtn.MouseButton1Click:Connect(hbHealClick)

    HB.gui, HB.root, HB.handle = g, root, handle
    HB.invisBtn, HB.invisStroke = invBtn, invSt
    HB.healBtn, HB.healStroke = healBtn, healSt
    hbSync()
end

task.spawn(function()
    while RUNNING do
        task.wait(0.4)
        if Toggles.HotBar and Toggles.HotBar.Value then
            pcall(hotbarBuild)
            pcall(hbSync)
        elseif HB.gui then
            pcall(function() HB.gui:Destroy() end)
            HB.gui, HB.root, HB.invisBtn, HB.healBtn = nil, nil, nil, nil
        end
    end
end)

--================================================================== 停止 / 退出
local renderConn
local killGui, killBtn

local function fullStop()
    if not RUNNING then return end
    RUNNING = false
    pcall(function() if renderConn then renderConn:Disconnect() end end)
    for k, e in pairs(ESP.Objects) do pcall(destroyEntry, e) end
    ESP.Objects = {}
    pcall(function() gui:Destroy() end)
    pcall(function() if HB and HB.gui then HB.gui:Destroy() end end)
    pcall(function() if AIM.teardown then AIM.teardown() end end)
    pcall(function() if killGui then killGui:Destroy() end end)
    pcall(function() Library:Unload() end)
end

-- 右上角悬浮关闭按钮（手机可直接点）
killGui = Instance.new("ScreenGui")
killGui.Name = "FastFireKill"
killGui.IgnoreGuiInset = true
killGui.ResetOnSpawn = false
killGui.DisplayOrder = 1000
pcall(function() killGui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
killBtn = Instance.new("TextButton")
killBtn.Size = UDim2.fromOffset(44, 44)
killBtn.Position = UDim2.new(1, -54, 0, 10)
killBtn.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
killBtn.BackgroundTransparency = 0.25
killBtn.Text = "×"
killBtn.TextColor3 = Color3.fromRGB(255, 80, 80)
killBtn.TextSize = 26
killBtn.Font = Enum.Font.GothamBold
killBtn.AutoButtonColor = false
killBtn.BorderSizePixel = 0
killBtn.Parent = killGui
local corner = Instance.new("UICorner"); corner.CornerRadius = UDim.new(1, 0); corner.Parent = killBtn
killBtn.MouseButton1Click:Connect(fullStop)

-- 键盘热键：RightControl 或 End 直接全停
UIS.InputBegan:Connect(function(input, gp)
    if gp then return end
    if input.KeyCode == Enum.KeyCode.RightControl or input.KeyCode == Enum.KeyCode.End then
        fullStop()
    end
end)


--================================================================== 命中反馈（Hitmarker / FOV / 边缘闪光 / 音效）
do
    local TweenService = game:GetService("TweenService")
    local SoundService = game:GetService("SoundService")
    local Tween = TweenInfo.new

    local HITSOUNDS = {
        ['Skeet']     = 'rbxassetid://5633695679',
        ['Neverlose'] = 'rbxassetid://6534948092',
        ['Bameware']  = 'rbxassetid://3124331820',
        ['Pick']      = 'rbxassetid://1347140027',
        ['Minecraft'] = 'rbxassetid://4018616850',
        ['TF2']       = 'rbxassetid://137392628136734',
    }

    local fxGui = Instance.new("ScreenGui")
    fxGui.Name = "BloodyFX"
    fxGui.IgnoreGuiInset = true
    fxGui.ResetOnSpawn = false
    fxGui.DisplayOrder = 500
    pcall(function() fxGui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)

    -- ---------- Hitmarker 对象池 ----------
    local POOL = 4
    local HM_RESET = {
        UDim2.new(0.5, -20, 0.5, -20), UDim2.new(0.5, 20, 0.5, -20),
        UDim2.new(0.5, -20, 0.5, 20),  UDim2.new(0.5, 20, 0.5, 20),
    }
    local HM_ENTER = {
        UDim2.new(0.5, -12, 0.5, -12), UDim2.new(0.5, 12, 0.5, -12),
        UDim2.new(0.5, -12, 0.5, 12),  UDim2.new(0.5, 12, 0.5, 12),
    }
    local HM_EXIT = {
        UDim2.new(0.5, -18, 0.5, -18), UDim2.new(0.5, 18, 0.5, -18),
        UDim2.new(0.5, -18, 0.5, 18),  UDim2.new(0.5, 18, 0.5, 18),
    }
    local CORNER_ROT = {45, -45, -45, 45}
    local CORNER_POS = {
        {0.5, -14, 0.5, -14}, {0.5, 14, 0.5, -14},
        {0.5, -14, 0.5, 14},  {0.5, 14, 0.5, 14},
    }

    local pool = {}
    for _ = 1, POOL do
        local f = Instance.new("Frame")
        f.Size = UDim2.fromOffset(60, 60)
        f.AnchorPoint = Vector2.new(0.5, 0.5)
        f.Position = UDim2.new(0.5, 0, 0.5, 0)
        f.BackgroundTransparency = 1
        f.Visible = false
        f.ZIndex = 300
        f.Parent = fxGui
        local parts = {}
        for i = 1, 4 do
            local line = Instance.new("Frame")
            line.Size = UDim2.fromOffset(14, 2)
            line.AnchorPoint = Vector2.new(0.5, 0.5)
            line.Position = UDim2.new(CORNER_POS[i][1], CORNER_POS[i][2], CORNER_POS[i][3], CORNER_POS[i][4])
            line.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
            line.BorderSizePixel = 0
            line.Rotation = CORNER_ROT[i]
            line.BackgroundTransparency = 1
            line.ZIndex = 301
            line.Parent = f
            local st = Instance.new("UIStroke")
            st.Color = Color3.new(0, 0, 0)
            st.Thickness = 1
            st.Transparency = 1
            st.Parent = line
            parts[i] = {line = line, stroke = st}
        end
        pool[#pool + 1] = {frame = f, parts = parts, token = 0}
    end
    local poolIdx = 0

    local function hitmarker()
        poolIdx = poolIdx % POOL + 1
        local hm = pool[poolIdx]
        hm.token = hm.token + 1
        local tok = hm.token

        hm.frame.Visible = true
        for i = 1, 4 do
            local p = hm.parts[i]
            p.line.Position = HM_ENTER[i]
            p.line.BackgroundTransparency = 0
            p.stroke.Transparency = 0.25
            TweenService:Create(p.line, Tween(0.06, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                Position = HM_RESET[i],
            }):Play()
        end

        task.delay(0.1, function()
            if hm.token ~= tok then return end
            for i = 1, 4 do
                local p = hm.parts[i]
                TweenService:Create(p.line, Tween(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                    Position = HM_EXIT[i],
                    BackgroundTransparency = 1,
                }):Play()
                TweenService:Create(p.stroke, Tween(0.12), {Transparency = 1}):Play()
            end
            task.delay(0.14, function()
                if hm.token == tok then hm.frame.Visible = false end
            end)
        end)
    end

    -- ---------- 屏幕边缘闪光 ----------
    local EDGE_COLOR = Color3.fromRGB(255, 255, 255)
    local EDGE_ALPHA = 0.28
    local edges = {}
    local function makeEdge(size, pos, rot, reverse)
        local e = Instance.new("Frame")
        e.Size = size
        e.Position = pos
        e.BackgroundColor3 = EDGE_COLOR
        e.BackgroundTransparency = 1
        e.BorderSizePixel = 0
        e.ZIndex = 280
        e.Visible = false
        e.Parent = fxGui
        local g = Instance.new("UIGradient")
        g.Rotation = rot
        g.Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, reverse and 1 or 0),
            NumberSequenceKeypoint.new(0.72, 0.45),
            NumberSequenceKeypoint.new(1, reverse and 0 or 1),
        })
        g.Parent = e
        return e
    end
    edges[1] = makeEdge(UDim2.new(1, 0, 0, 96), UDim2.new(0, 0, 0, 0), 90, false)
    edges[2] = makeEdge(UDim2.new(1, 0, 0, 96), UDim2.new(0, 0, 1, -96), 90, true)
    edges[3] = makeEdge(UDim2.new(0, 96, 1, -192), UDim2.new(0, 0, 0, 96), 0, false)
    edges[4] = makeEdge(UDim2.new(0, 96, 1, -192), UDim2.new(1, -96, 0, 96), 0, true)

    local edgeToken = 0
    local function flash()
        edgeToken = edgeToken + 1
        local tok = edgeToken
        for _, e in ipairs(edges) do
            e.Visible = true
            e.BackgroundTransparency = math.min(1, EDGE_ALPHA + 0.08)
            TweenService:Create(e, Tween(0.025, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                BackgroundTransparency = EDGE_ALPHA,
            }):Play()
        end
        task.delay(0.08, function()
            if edgeToken ~= tok then return end
            for _, e in ipairs(edges) do
                local t = TweenService:Create(e, Tween(1.0, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                    BackgroundTransparency = 1,
                })
                t.Completed:Connect(function()
                    if edgeToken == tok then e.Visible = false end
                end)
                t:Play()
            end
        end)
    end

    -- ---------- FOV 冲击 ----------
    local fovBase, fovTween, fovToken = nil, nil, 0
    local function fovPunch()
        local cam = workspace.CurrentCamera
        if not cam then return end
        fovToken = fovToken + 1
        local tok = fovToken
        if not fovBase then fovBase = cam.FieldOfView end
        if fovTween then fovTween:Cancel() end
        fovTween = TweenService:Create(cam, Tween(0.028, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
            FieldOfView = math.min(120, fovBase + 3.5),
        })
        fovTween:Play()
        task.delay(0.045, function()
            if fovToken ~= tok or not cam.Parent or not fovBase then return end
            if fovTween then fovTween:Cancel() end
            fovTween = TweenService:Create(cam, Tween(1.0, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
                FieldOfView = fovBase,
            })
            fovTween:Play()
            fovTween.Completed:Connect(function()
                if fovToken == tok then fovTween = nil; fovBase = nil end
            end)
        end)
    end

    -- ---------- 音效 ----------
    local function playSound()
        if not FX.soundEnabled then return end
        local id = HITSOUNDS[FX.soundKey] or HITSOUNDS['Skeet']
        local s = Instance.new("Sound")
        s.SoundId = id
        s.Volume = FX.volume or 0.8
        s.PlaybackSpeed = 0.96 + math.random() * 0.08
        s.Parent = SoundService
        local ok = pcall(function() s:Play() end)
        if not ok then s:Destroy(); return end
        s.Ended:Connect(function() s:Destroy() end)
        if tick() - (FX.lastSoundLog or 0) > 2 then
            FX.lastSoundLog = tick()
            task.delay(0.35, function()
                dlog(string.format("sound %s id=%s loaded=%s len=%.2f",
                    tostring(FX.soundKey), tostring(id),
                    tostring(s and s.IsLoaded), tonumber(s and s.TimeLength) or -1))
            end)
        end
        task.delay(3, function() if s and s.Parent then s:Destroy() end end)
    end

    -- ---------- 弹道 ----------
    local TRACER_POOL = 32
    local tracers = {}
    local hasDrawing = (typeof(Drawing) == "table" and Drawing.new ~= nil)
    local beamFolder = Instance.new("Folder")
    beamFolder.Name = "BloodyBeam"
    pcall(function() beamFolder.Parent = workspace end)

    -- 3D 光束（带纹理），与 Drawing 是否存在无关
    local function drawBeam3D(a, b)
        if (b - a).Magnitude < 0.5 then return end
        local a0 = Instance.new("Attachment")
        a0.CFrame = CFrame.new(a)
        a0.Parent = beamFolder
        local a1 = Instance.new("Attachment")
        a1.CFrame = CFrame.new(b)
        a1.Parent = beamFolder
        local beam = Instance.new("Beam")
        beam.Attachment0 = a0
        beam.Attachment1 = a1
        beam.FaceCamera = true
        beam.LightEmission = 1
        beam.LightInfluence = 1
        beam.Color = ColorSequence.new(FX.tracerColor)
        beam.Transparency = NumberSequence.new(0)
        beam.Texture = FX.tracerTexture or FX.fallbackTexture
        beam.TextureMode = Enum.TextureMode.Wrap
        beam.TextureLength = 10
        beam.TextureSpeed = 1.5
        beam.Width0 = math.max((FX.tracerWidth or 1) * 0.06, 0.03)
        beam.Width1 = math.max((FX.tracerWidth or 1) * 0.06, 0.03)
        beam.ZOffset = -1
        beam.Parent = beamFolder
        local life = math.max(FX.tracerLife or 0.18, 0.05)
        task.delay(life, function()
            if not beam.Parent then return end
            local t0 = tick()
            local conn
            conn = RunS.Heartbeat:Connect(function()
                local alpha = math.clamp((tick() - t0) / 0.2, 0, 1)
                beam.Transparency = NumberSequence.new(alpha)
                if alpha >= 1 then
                    conn:Disconnect()
                    beam:Destroy()
                    a0:Destroy()
                    a1:Destroy()
                end
            end)
        end)
    end

    -- 2D 线条（双层描边）
    local drawLine2D
    if hasDrawing then
        for i = 1, TRACER_POOL do
            local line = Drawing.new("Line")
            line.Visible = false
            line.Thickness = 1
            line.ZIndex = 2
            local outline = Drawing.new("Line")
            outline.Visible = false
            outline.Thickness = 3
            outline.ZIndex = 1
            tracers[i] = {line = line, outline = outline, from = nil, to = nil, born = 0, life = 0}
        end
        local idx = 0
        RunS.RenderStepped:Connect(function()
            local now = tick()
            for _, t in ipairs(tracers) do
                if t.born > 0 then
                    local age = now - t.born
                    if age > t.life + 0.2 then
                        t.line.Visible = false
                        t.outline.Visible = false
                        t.born = 0
                    else
                        local p1, on1 = Cam:WorldToViewportPoint(t.from)
                        local p2, on2 = Cam:WorldToViewportPoint(t.to)
                        if on1 and on2 and p1.Z > 0 and p2.Z > 0 then
                            local fade = age > t.life and (1 - math.clamp((age - t.life) / 0.2, 0, 1)) or 1
                            local av = Vector2.new(p1.X, p1.Y)
                            local bv = Vector2.new(p2.X, p2.Y)
                            t.line.From, t.line.To = av, bv
                            t.outline.From, t.outline.To = av, bv
                            t.line.Color = FX.tracerColor
                            t.outline.Color = Color3.new(0, 0, 0)
                            t.line.Thickness = FX.tracerWidth
                            t.outline.Thickness = FX.tracerWidth + 2
                            t.line.Transparency = fade
                            t.outline.Transparency = fade * 0.7
                            t.line.Visible = true
                            t.outline.Visible = true
                        else
                            t.line.Visible = false
                            t.outline.Visible = false
                        end
                    end
                end
            end
        end)
        drawLine2D = function(a, b)
            idx = idx % TRACER_POOL + 1
            local t = tracers[idx]
            t.from, t.to = a, b
            t.born = tick()
            t.life = math.max(FX.tracerLife or 0.18, 0.03)
        end
    else
        drawLine2D = function() end
    end

    FX.tracerDraw = function(a, b)
        local src = FX.tracerSource or '自绘线条'
        if src == '3D 光束' then
            drawBeam3D(a, b)
        elseif src == '游戏原生' then
            -- 由游戏自己画，这里不做
        else
            if hasDrawing then drawLine2D(a, b) else drawBeam3D(a, b) end
        end
    end

    -- ---------- 命中高亮 ----------
    local chamFolder = Instance.new("Folder")
    chamFolder.Name = "BloodyHitChams"
    pcall(function() chamFolder.Parent = fxGui end)

    local function hitChams(char)
        if not (FX.hitChams and char) then return end
        local ok, hl = pcall(function()
            local h = Instance.new("Highlight")
            h.Adornee = char
            h.FillColor = FX.chamsColor or Color3.fromRGB(255, 255, 255)
            h.OutlineColor = FX.chamsColor or Color3.fromRGB(255, 255, 255)
            h.FillTransparency = 0.55
            h.OutlineTransparency = 0
            h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
            h.Parent = chamFolder
            return h
        end)
        if not ok or not hl then return end
        local life = FX.chamsLife or 0.6
        task.delay(life, function()
            if not hl.Parent then return end
            local t0 = tick()
            local conn
            conn = RunS.Heartbeat:Connect(function()
                local a = math.clamp((tick() - t0) / 0.35, 0, 1)
                hl.FillTransparency = 0.55 + 0.45 * a
                hl.OutlineTransparency = 0 + a
                if a >= 1 then
                    conn:Disconnect()
                    hl:Destroy()
                end
            end)
        end)
    end

    -- 预加载
    task.spawn(function()
        local cps = game:GetService("ContentProvider")
        for _, id in pairs(HITSOUNDS) do
            local s = Instance.new("Sound")
            s.SoundId = id
            pcall(function() cps:PreloadAsync({s}) end)
            s:Destroy()
        end
    end)

    local lastFxLog = 0
    function FX.learnTexture() end

    function FX.play(fromPos, toPos, targetChar)
        if not FX.enabled then return end
        if tick() - lastFxLog > 1 then
            lastFxLog = tick()
            dlog(string.format("fx marker=%s effect=%s sound=%s tracer=%s pos=%s/%s drawing=%s",
                tostring(FX.hitmarker), tostring(FX.effect), tostring(FX.soundEnabled),
                tostring(FX.tracer), tostring(fromPos ~= nil), tostring(toPos ~= nil),
                tostring(hasDrawing)))
        end
        if FX.hitmarker then hitmarker() end
        if FX.effect then flash(); fovPunch() end
        playSound()
        if targetChar then hitChams(targetChar) end
        if FX.tracer and FX.tracerSource ~= '游戏原生' and fromPos and toPos and FX.tracerDraw then FX.tracerDraw(fromPos, toPos) end
    end
end


--================================================================== Ragebot
do
    local UIS = game:GetService("UserInputService")

    AIM.enabled   = false
    AIM.fov       = 120         -- 角度
    AIM.maxDist   = 600
    AIM.priority  = '最近'
    AIM.mode      = '静默'
    AIM.autoFire  = false
    AIM.predict   = false
    AIM.wallbang  = false
    AIM.smooth    = 0.35
    AIM.rps = 16
    AIM.current   = nil
    AIM.drawFov   = false
    AIM.black = {}     -- 只打这些人
    AIM.white = {}     -- 保护这些人
    AIM.hitPart   = 'Head'

    -- FOV 圈
    local fovCircle
    if typeof(Drawing) == "table" and Drawing.new then
        fovCircle = Drawing.new("Circle")
        fovCircle.Thickness = 1
        fovCircle.NumSides = 48
        fovCircle.Color = Color3.fromRGB(0, 200, 255)
        fovCircle.Filled = false
        fovCircle.Transparency = 0.6
        fovCircle.Visible = false
    end

    local function screenCenter()
        local vp = Cam.ViewportSize
        return Vector2.new(vp.X / 2, vp.Y / 2)
    end

    -- 视线检查（缓存 0.2s，避免每帧几十次 raycast）
    local losCache = {}
    local function hasLOS(origin, part, key)
        local now = tick()
        local c = losCache[key]
        if c and now - c.t < 0.2 then return c.v end
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { Plr.Character }
        local ok, res = pcall(function() return workspace:Raycast(origin, part.Position - origin, params) end)
        local vis = ok and (res == nil or res.Instance:IsDescendantOf(part.Parent))
        losCache[key] = { t = now, v = vis }
        return vis
    end

    -- 目标粘滞：锁定后至少保持 0.6 秒，避免来回跳
    local lockedKey, lockedUntil = nil, 0

    -- 每帧评估：选出 FOV 内、射程内、优先级最高的目标
    local function evaluate()
        local char = Plr.Character
        if not (char and char.PrimaryPart) then return nil end
        local camPos = aimCamPos()
        local camLook = Cam.CFrame.LookVector
        local now = tick()
        local targetMode = (Options.TargetType and Options.TargetType.Value) or '全部'

        local best, bestScore = nil, -math.huge

        for _, t in ipairs(gatherTargets()) do
            -- 名单过滤：白名单保护，黑名单优先
            local listOK = true
            if AIM.white[t.name] then
                listOK = false                                  -- 白名单：绝不打
            elseif next(AIM.black) and not AIM.black[t.name] then
                listOK = false                                  -- 黑名单非空：只打名单内
            end

            -- 目标类型过滤（只打玩家 / 只打NPC）
            local typeOK = true
            if targetMode == '只打玩家' then typeOK = t.isPlayer
            elseif targetMode == '只打NPC' then typeOK = not t.isPlayer end
            typeOK = typeOK and listOK

            local hrp = typeOK and (t.char:FindFirstChild("HumanoidRootPart") or t.char:FindFirstChild("Head"))
            if hrp then
                -- 预测点
                local pos = hrp.Position
                local prev = AIM.lastPos[t.name]
                local prevT = AIM.lastTime[t.name]
                local vel = Vector3.zero
                if prev and prevT and now - prevT > 0.001 and now - prevT < 0.5 then
                    vel = (pos - prev) / (now - prevT)
                end
                AIM.lastPos[t.name] = pos
                AIM.lastTime[t.name] = now

                local aimPos = pos
                if AIM.predict and vel.Magnitude > 0.1 then
                    local bulletSpeed = 2000
                    local flight = (pos - camPos).Magnitude / bulletSpeed
                    aimPos = pos + vel * math.min(flight, 0.4)
                end

                -- 部位死锁：只用 Head（有倍率），没有就退 UpperTorso/Torso
                local aimPart = t.char:FindFirstChild("Head")
                    or t.char:FindFirstChild("UpperTorso")
                    or t.char:FindFirstChild("Torso")
                    or hrp
                local dist = (pos - camPos).Magnitude
                if dist <= AIM.maxDist then
                    local dirTo = (aimPos - camPos).Unit
                    local dot = dirTo:Dot(camLook)
                    local ang = math.deg(math.acos(math.clamp(dot, -1, 1)))
                    local needLOS = (Toggles.RageLOS == nil) or Toggles.RageLOS.Value
                    local visible = true
                    if needLOS and (AIM.losCheck ~= false) then
                        visible = hasLOS(camPos, aimPart, t.name)
                    end
                    if ang <= AIM.fov / 2 and visible then
                        local score
                        if AIM.priority == '血量最低' then
                            score = 10000 - t.hum.Health
                        elseif AIM.priority == '角度最小' then
                            score = 10000 - ang
                        else -- 最近
                            score = 10000 - dist
                        end
                        if targetMode == '全部' and t.isPlayer then score = score + 500 end
                        if t.name == lockedKey then score = score + 3000 end   -- 粘滞加分
                        if score > bestScore then
                            bestScore = score
                            best = {part = aimPos, root = aimPart, char = t.char, hum = t.hum,
                                    name = t.name, dist = dist, isPlayer = t.isPlayer}
                        end
                    end
                end
            end
        end
        return best
    end

    local lastFire = nil
    local rageAccum = 0
    local lastRageLog, lastErrLog = 0, 0
    local function step()
        if not AIM.enabled then
            AIM.current = nil
            if fovCircle then fovCircle.Visible = false end
            return
        end

        -- FOV 圈
        if fovCircle and AIM.drawFov then
            local vp = Cam.ViewportSize
            local radius = (vp.Y / 2) * math.tan(math.rad(AIM.fov / 2)) / math.tan(math.rad(Cam.FieldOfView / 2))
            fovCircle.Position = screenCenter()
            fovCircle.Radius = math.clamp(radius, 10, 3000)
            fovCircle.Visible = true
        elseif fovCircle then
            fovCircle.Visible = false
        end

        -- 手动换弹模式：弹匣空了就停手，等玩家自己换
        if Toggles.RageHoldEmpty and Toggles.RageHoldEmpty.Value then
            local g = getGun()
            if g then
                local ac = ammoAttrs(g)
                if (g:GetAttribute(ac) or 0) <= 0 then
                    AIM.current = nil
                    if tick() - (lastRageLog or 0) > 3 then
                        lastRageLog = tick()
                        dlog("rage hold: 空弹，等待手动换弹")
                    end
                    return
                end
            end
        end

        local targetInfo = evaluate()
        if targetInfo and tick() < lockedUntil and targetInfo.name ~= lockedKey then
            -- 粘滞期内尽量不换人（除非原目标没了）
            targetInfo = targetInfo
        end
        if targetInfo then
            -- 命中确认：锁定后 0.4 秒血没掉就给补一发
            local rHum = targetInfo.hum
            local zeroOK = Toggles.IncludeZeroHp and Toggles.IncludeZeroHp.Value
            if rHum and (rHum.Health > 0 or zeroOK) and not isCorpse(targetInfo.char) then
                if HITRETRY.name ~= targetInfo.name then
                    HITRETRY.name = targetInfo.name
                    HITRETRY.hp = rHum.Health
                    HITRETRY.t = tick()
                elseif tick() - HITRETRY.t > 0.4 then
                    if rHum.Health >= HITRETRY.hp - 0.1 then
                        -- 没掉血：换部位再补（同一部位可能被护甲/格挡吃掉）
                        -- 只打头，头打不到才退胸
                        local ROT = { "Head", "UpperTorso" }
                        local oldC = AIM.current
                        local idx = ((HITRETRY.retry or 0) % #ROT) + 1
                        local rotPart = targetInfo.char and targetInfo.char:FindFirstChild(ROT[idx])
                        AIM.current = rotPart or targetInfo.root
                        pcall(shootOnce, false, true)
                        AIM.current = oldC
                        HITRETRY.retry = (HITRETRY.retry or 0) + 1
                        if HITRETRY.retry % 10 == 1 then
                            dlog("hitretry: 目标未掉血，补发")
                        end
                    end
                    HITRETRY.hp = rHum.Health
                    HITRETRY.t = tick()
                end
            end

            if targetInfo.name ~= lockedKey then
                lockedKey, lockedUntil = targetInfo.name, tick() + 0.6

                -- 瞬杀爆发：新目标立刻连发，不等射速累积
                if true then
                    if tick() - (BURST.cd or 0) > 0.15 then
                        BURST.cd = tick()
                        local n = BURST.count or 6
                        local okN = 0
                        if n <= 0 then n = 0 end
                        for _ = 1, n do
                            if pcall(shootOnce, false, true) then okN = okN + 1 end
                        end
                        dlog(string.format("burst x%d -> %s", okN, targetInfo.name))
                    end
                end
            end
        end
        if tick() - lastRageLog > 2 then
            lastRageLog = tick()
            dlog(string.format("rage en=%s fov=%.0f dist=%.0f cnt=%d pick=%s",
                tostring(AIM.enabled), AIM.fov, AIM.maxDist, #gatherTargets(),
                targetInfo and targetInfo.name or "nil"))
        end
        if not targetInfo then
            AIM.current = nil
            return
        end

        -- 静默：只影响发包方向；视觉：真的转过去
        AIM.current = targetInfo.root        -- 必须是 Part，Hit 上报要用

        if AIM.mode == '视觉' and not invisAnchor() then
            local camPos = Cam.CFrame.Position
            local goal = CFrame.lookAt(camPos, targetInfo.part)
            local alpha = math.clamp(AIM.smooth, 0, 1)
            Cam.CFrame = Cam.CFrame:Lerp(goal, alpha)
        end

        if AIM.autoFire and not (Toggles.FastFire and Toggles.FastFire.Value) then
            -- 帧累加：一次循环可发多包，突破 task.wait 精度
            local now = os.clock()
            local dt = now - (lastFire or now)
            if lastFire == nil then dt = 0 end
            lastFire = now
            rageAccum = rageAccum + dt * (AIM.rps or 16)
            local n = math.floor(rageAccum)
            if n > 0 then
                rageAccum = rageAccum - n
                if Toggles.RageClear and Toggles.RageClear.Value then
                    -- 狂暴清场：对 FOV 内所有目标各打一组
                    local okL, list2 = pcall(gatherTargets)
                    if okL then
                        local cam2 = workspace.CurrentCamera
                        local cp = aimCamPos()
                        local cl = cam2.CFrame.LookVector
                        local wantT = (Options.TargetType and Options.TargetType.Value) or '全部'
                        -- 近的先打（顺序优化，数量仍按 ClearMax）
                        pcall(function()
                            table.sort(list2, function(a, b)
                                local pa = a.char and a.char:FindFirstChild("HumanoidRootPart")
                                local pb = b.char and b.char:FindFirstChild("HumanoidRootPart")
                                if not pa then return false end
                                if not pb then return true end
                                return (pa.Position - cp).Magnitude < (pb.Position - cp).Magnitude
                            end)
                        end)
                        local budget = CLEAR.max or 8
                        local cnt = 0
                        for _, t in ipairs(list2) do
                            if cnt >= budget then break end
                            local typeOK2
                            if wantT == '只打玩家' then typeOK2 = t.isPlayer == true
                            elseif wantT == '只打NPC' then typeOK2 = t.isPlayer ~= true
                            else typeOK2 = true end
                            if typeOK2 and not (AIM.white and AIM.white[t.name]) then
                                local ch2 = t.char
                                local hp2 = ch2 and ch2:FindFirstChild("Head")
                                local hh2 = ch2 and ch2:FindFirstChildOfClass("Humanoid")
                                -- 开火前实时确认还活着，避免鞭尸
                                if hp2 and hh2 and hh2.Health > 0 then
                                    local to2 = hp2.Position - cp
                                    local ang2 = math.deg(math.acos(math.clamp(to2.Unit:Dot(cl), -1, 1)))
                                    if ang2 <= (AIM.fov or 180) / 2 and to2.Magnitude <= (AIM.maxDist or 2000) then
                                        local old2 = AIM.current
                                        AIM.current = hp2
                                        pcall(shootOnce, false, true)
                                        AIM.current = old2
                                        cnt = cnt + 1
                                    end
                                end
                            end
                        end
                        if cnt > 1 and tick() - (lastClearLog or 0) > 3 then
                            lastClearLog = tick()
                            dlog(string.format("rage clear x%d", cnt))
                        end
                    end
                elseif false then
                    local sent = multiFire()
                    if sent > 1 and tick() - (lastMultiLog or 0) > 3 then
                        lastMultiLog = tick()
                        dlog(string.format("multi-fire x%d", sent))
                    end
                else
                    for _ = 1, math.min(n, 20) do
                        local ok, err = pcall(shootOnce, false, true)
                        if not ok then
                            dlog("RAGE ERROR: " .. tostring(err):sub(1, 160))
                            break
                        end
                    end
                end
            end
        elseif Toggles.FastFire and Toggles.FastFire.Value then
            AIM.current = AIM.current
        end
    end

    RunS.RenderStepped:Connect(function()
        local ok, err = xpcall(step, function(e) return tostring(e) end)
        if not ok and tick() - lastErrLog > 3 then
            lastErrLog = tick()
            dlog("RAGE ERROR: " .. tostring(err):sub(1, 300))
        end
    end)

    function AIM.teardown()
        if fovCircle then
            pcall(function() fovCircle:Remove() end)
            fovCircle = nil
        end
        AIM.current = nil
    end
end

--================================================================== Main UI



local VABox = Tabs.Rage:AddLeftGroupbox('视觉 AA')
VABox:AddToggle('VAOn', { Text = 'Yaw 转向', Default = false,
    Tooltip = '固定/旋转角色朝向（别人可见）；走路方向仍按相机',
    Callback = function(v) VA.yawOn = v end })
VABox:AddDropdown('VAYawMode', { Values = { '固定', '旋转', '摆动', '抖动', '背对敌人' }, Default = 1, Text = '转向模式',
    Tooltip = '固定=朝一个方向；旋转=持续转圈；摆动=在角度±幅度间平滑来回',
    Callback = function(v) VA.yawMode = v; VA._t = 0 end })
VABox:AddSlider('VAAngle', { Text = '基准角度', Default = 180, Min = 0, Max = 360, Rounding = 0, Suffix = '°',
    Callback = function(v) VA.yawAngle = v end })
VABox:AddToggle('TweenFaceAway', { Text = '摆动以背对为基准', Default = false,
    Tooltip = '开启后，摆动中心变成"背离最近敌人"的方向，而不是滑块角度',
    Callback = function(v) end })
VABox:AddSlider('VATweenAmp', { Text = '摆动幅度', Default = 90, Min = 10, Max = 180, Rounding = 0, Suffix = '°',
    Tooltip = '摆动模式专用：在基准角度上下摆多少度',
    Callback = function(v) VA.tweenAmp = v end })
VABox:AddSlider('VATweenSpeed', { Text = '摆动速度', Default = 2, Min = 0.5, Max = 50, Rounding = 1,
    Tooltip = '摆动模式专用：多大频率来回摆',
    Callback = function(v) VA.tweenSpeed = v end })
VABox:AddSlider('VAYawHz', { Text = '抖动频率', Default = 6, Min = 0.5, Max = 60, Rounding = 1, Suffix = 'Hz',
    Tooltip = '抖动模式每秒换几次朝向；>=30 就是每帧都换，最乱',
    Callback = function(v) VA.jitterHz = v end })
VABox:AddSlider('VASpin', { Text = '旋转速度', Default = 0, Min = 0, Max = 30, Rounding = 0, Suffix = '°/帧',
    Tooltip = '大于 0 时改为持续旋转',
    Callback = function(v) VA.yawSpin = v end })
VABox:AddDropdown('VAPose', { Values = { '无', '隐形', '乱飞1', '乱飞2', '挥手', '指', '大笑', '欢呼', '跳舞1', '跳舞2', '跳舞3', '摔倒', '待机', '跑步', '走路', '跳跃', '爬墙', '游泳', '游泳漂', '坐下', '下落', '官方跑' }, Default = 1, Text = '姿势动画',
    Tooltip = '播动画并冻结帧，别人能看到这个姿势',
    Callback = function(v) VA.poseKey = v; vaApplyPose(v) end })
local RealInvisToggle = VABox:AddToggle('RealInvis', { Text = '一帧隐身（真隐身）', Default = false,
    Tooltip = '每帧把角色移到极远位置并等一帧，让别人看不到你；快捷键默认 V',
    Callback = function(v) end })
RealInvisToggle:AddKeyPicker('RealInvisKey', {
    Default = 'V',
    Mode = 'Toggle',
    Text = '一帧隐身',
    NoUI = false,
    SyncToggleEventSource = RealInvisToggle,
})
VABox:AddSlider('InvisX', { Text = '隐身 X 偏移', Default = 500, Min = 100, Max = 5000, Rounding = 0,
    Callback = function(v) INVIS.offset = Vector3.new(v, INVIS.offset.Y, INVIS.offset.Z) end })
VABox:AddSlider('InvisY', { Text = '隐身 Y 偏移', Default = -200000, Min = -500000, Max = -1000, Rounding = 0,
    Callback = function(v) INVIS.offset = Vector3.new(INVIS.offset.X, v, INVIS.offset.Z) end })
VABox:AddToggle('VARoll', { Text = 'Roll 侧翻（身体翻滚）', Default = false,
    Tooltip = 'Z 轴翻转，头朝下脚朝上（会复制给别人）；效果比 Pitch 更夸张',
    Callback = function(v) VA.rollOn = v end })
VABox:AddDropdown('VARollMode', { Values = { '固定', '旋转', '摆动', '抖动' }, Default = 1, Text = 'Roll 模式',
    Callback = function(v) VA.rollMode = v end })
VABox:AddSlider('VARollAngle', { Text = 'Roll 角度', Default = 180, Min = 0, Max = 360, Rounding = 0, Suffix = '°',
    Callback = function(v) VA.rollAngle = v end })
VABox:AddSlider('VARollSpeed', { Text = 'Roll 速度', Default = 2, Min = 0.5, Max = 30, Rounding = 1,
    Callback = function(v) VA.rollSpeed = v end })
VABox:AddToggle('VAPitch', { Text = 'Pitch 俯仰', Default = false,
    Tooltip = '身体前倾/后仰（会复制给别人），配合 Yaw 更难锁定',
    Callback = function(v) VA.pitchOn = v end })
VABox:AddDropdown('VAPitchMode', { Values = { '固定', '摆动', '抖动' }, Default = 1, Text = 'Pitch 模式',
    Callback = function(v) VA.pitchMode = v end })
VABox:AddSlider('VAPitchAngle', { Text = 'Pitch 角度', Default = 45, Min = -89, Max = 89, Rounding = 0, Suffix = '°',
    Callback = function(v) VA.pitchAngle = v end })
VABox:AddSlider('VAPitchAmp', { Text = 'Pitch 幅度', Default = 30, Min = 5, Max = 89, Rounding = 0, Suffix = '°',
    Callback = function(v) VA.pitchAmp = v end })
VABox:AddSlider('VAPitchSpeed', { Text = 'Pitch 速度', Default = 3, Min = 0.5, Max = 20, Rounding = 1,
    Callback = function(v) VA.pitchSpeed = v end })
VABox:AddToggle('VAPoseFreeze', { Text = '冻结姿势（不循环）', Default = true,
    Tooltip = '开：卡在一个姿势不动；关：循环播放整段动画',
    Callback = function(v)
        VA.freeze = v
        if VA.poseKey and VA.poseKey ~= "无" then pcall(vaApplyPose, VA.poseKey) end
    end })
VABox:AddSlider('VAPoseT', { Text = '冻结帧位置', Default = 40, Min = 0, Max = 100, Rounding = 0, Suffix = '%',
    Tooltip = '拖动即时换帧，停在身体最怪/最歪的那一帧；配合 Roll 侧翻更好看',
    Callback = function(v)
        VA.poseT = v / 100
        if VA._track and VA._track.Length and VA._track.Length > 0 then
            pcall(function() VA._track.TimePosition = VA._track.Length * VA.poseT end)
        end
    end })
VABox:AddToggle('VAHands', { Text = '举手（仅本地）', Default = false,
    Tooltip = '改手臂关节，只有自己看得到；别人可见请用上面的姿势动画',
    Callback = function(v) VA.localHands = v end })
VABox:AddToggle('VAHideHead', { Text = '隐藏头（仅本地）', Default = false,
    Tooltip = '别人看不到效果，只减小自己的遮挡',
    Callback = function(v) VA.hideHead = v end })

local HealBox = Tabs.Main:AddLeftGroupbox('自动治疗')
HealBox:AddToggle('HealOn', { Text = '自动治疗（受伤传治疗点）', Default = false,
    Tooltip = '血量下降时传送到治疗点回血，再传回原位；需先记录治疗点',
    Callback = function(v) end })
HealBox:AddButton('记录当前坐标为治疗点', function()
    local char = Plr.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if hrp then
        HEAL.point = hrp.Position
        dlog(string.format("治疗点已记录 (%.1f, %.1f, %.1f)", HEAL.point.X, HEAL.point.Y, HEAL.point.Z))
        Library:Notify(string.format("治疗点已记录 %.0f, %.0f, %.0f", HEAL.point.X, HEAL.point.Y, HEAL.point.Z), 3)
    end
end)
HealBox:AddToggle('HealBtn', { Text = '快捷键条里显示治疗按钮', Default = false,
    Tooltip = '在屏幕快捷键条里显示「治疗」按钮，点一下传送到治疗点，再点返回' })
HealBox:AddSlider('HealWait', { Text = '最大等待', Default = 5, Min = 1, Max = 15, Rounding = 0, Suffix = 's',
    Tooltip = '在治疗点最多等多久；满血会立刻返回，不用等满',
    Callback = function(v) HEAL.maxWait = v end })
HealBox:AddSlider('HealCD', { Text = '治疗冷却', Default = 0, Min = 0, Max = 5, Rounding = 2, Suffix = 's',
    Callback = function(v) HEAL.cooldown = v end })

local MoveBox = Tabs.Main:AddRightGroupbox('角色')
MoveBox:AddToggle('MoveSpeedOn', { Text = '修改移速', Default = false,
    Callback = function(v) MOVE.speedOn = v end })
MoveBox:AddSlider('MoveSpeed', { Text = '移速', Default = 16, Min = 8, Max = 200, Rounding = 0,
    Callback = function(v) MOVE.speed = v end })
MoveBox:AddToggle('MoveJumpOn', { Text = '修改跳跃', Default = false,
    Callback = function(v) MOVE.jumpOn = v end })
MoveBox:AddSlider('MoveJump', { Text = '跳跃力', Default = 50, Min = 20, Max = 300, Rounding = 0,
    Callback = function(v) MOVE.jump = v end })
MoveBox:AddToggle('MoveGravOn', { Text = '修改重力', Default = false,
    Callback = function(v) MOVE.gravOn = v end })
MoveBox:AddSlider('MoveGrav', { Text = '重力', Default = 196, Min = 0, Max = 500, Rounding = 0,
    Callback = function(v) MOVE.grav = v end })
MoveBox:AddToggle('MoveInfJump', { Text = '无限跳跃', Default = false,
    Callback = function(v) MOVE.infJump = v end })
MoveBox:AddToggle('NoFallDamage', { Text = '免疫坠落伤（限速+落地缓冲）', Default = false,
    Tooltip = '把下落速度钳到安全值，贴地前垂直速度清零；游戏按落地速度算伤害，慢下来就不掉血',
    Callback = function(v) end })
MoveBox:AddSlider('NoFallMax', { Text = '最大下落速度', Default = 30, Min = 10, Max = 120, Rounding = 0, Suffix = ' studs/s',
    Tooltip = '越小越安全，但下落会明显变慢、像飘下来',
    Callback = function(v) NOFALL.maxDown = v end })
MoveBox:AddToggle('AutoPickup', { Text = '自动拾取（靠近触发）', Default = false,
    Tooltip = '扫描附近的 ProximityPrompt 掉落物（排除救人提示），靠近自动触发',
    Callback = function(v) end })
MoveBox:AddButton('探测附近可拾取物', function()
    local list = pickCandidates()
    dlog(string.format("pick scan: %.0f studs 内 %d 个", PICK.range or 14, #list))
    for i = 1, math.min(#list, 12) do
        local c = list[i]
        dlog(string.format("  #%d %s @%.1f", i, c.name, c.dist))
    end
    pcall(function() Library:Notify(string.format("附近 %d 个可拾取", #list), 3) end)
end)
MoveBox:AddToggle('HotBar', { Text = '屏幕快捷键条（隐身/治疗）', Default = true,
    Tooltip = '屏幕右下角浮出两个按钮，可拖动：隐身、治疗；样式跟随脚本配色',
    Callback = function(v) end })

local RageBox = Tabs.Rage:AddLeftGroupbox('Ragebot')
RageBox:AddToggle('RageOn', { Text = 'Ragebot 总开关', Default = false, Tooltip = '自动锁定 + 自动开火',
    Callback = function(v) AIM.enabled = v end })
RageBox:AddToggle('DpsMeter', { Text = 'DPS 计量（测伤害用）', Default = false,
    Tooltip = '每 2 秒把全图目标总掉血/秒写进日志，用来对比开齐射前后的实际伤害',
    Callback = function(v) DPSM.on = v end })
RageBox:AddToggle('LeadAim', { Text = '移动预判（打提前量）', Default = true,
    Tooltip = '按目标真实速度 + 子弹飞行时间算预测点，跑动目标也打得到',
    Callback = function(v) LEAD.on = v end })
RageBox:AddSlider('LeadMax', { Text = '最大提前量', Default = 15, Min = 0, Max = 40, Rounding = 0, Suffix = ' studs',
    Callback = function(v) LEAD.maxLead = v end })
local TPBox = Tabs.Rage:AddRightGroupbox('传送')
TP.Drop = TPBox:AddDropdown('TPPlayer', { Values = tpNames(), Default = nil, Text = '选择玩家',
    Callback = function(v) TP.target = v end })
TPBox:AddButton('传送到该玩家', function()
    local name = (Options.TPPlayer and Options.TPPlayer.Value) or TP.target
    local ok, err = tpToPlayer(name)
    if not ok then Library:Notify(tostring(err), 2) end
end)
TPBox:AddToggle('TPStrike', { Text = '传送刺杀（自动到身后）', Default = false,
    Tooltip = '自动传送到目标背后，停留后回原位；EmiliaHook 同款',
    Callback = function(v)
        TPSTRIKE.on = v
        if not v then TPSTRIKE.active = false; TPSTRIKE.origin = nil end
    end })
TPBox:AddSlider('TPStay', { Text = '停留时间', Default = 0.5, Min = 0.1, Max = 10, Rounding = 1, Suffix = 's',
    Callback = function(v) TPSTRIKE.stay = v end })
TPBox:AddSlider('TPCd', { Text = '刺杀冷却', Default = 0.5, Min = 0.1, Max = 10, Rounding = 1, Suffix = 's',
    Callback = function(v) TPSTRIKE.cd = v end })
TPBox:AddSlider('TPBehind', { Text = '身后距离', Default = 3, Min = 1, Max = 10, Rounding = 0, Suffix = ' studs',
    Callback = function(v) TPSTRIKE.behind = v end })
TPBox:AddToggle('TPCheckFF', { Text = '跳过有盾目标', Default = true,
    Callback = function(v) TPSTRIKE.checkFF = v end })
TPBox:AddToggle('TPDownCheck', { Text = '跳过残血目标', Default = true,
    Callback = function(v) TPSTRIKE.downCheck = v end })
TPBox:AddToggle('TPFollow', { Text = '跟随悬浮（在目标头顶）', Default = false,
    Tooltip = '持续悬浮在选定目标的上方，目标死亡后自动返回原点',
    Callback = function(v)
        TP.follow = v
        if v then
            local myHrp = Plr.Character and Plr.Character:FindFirstChild("HumanoidRootPart")
            TP.origin = myHrp and myHrp.Position or nil
            TP.target = (Options.TPPlayer and Options.TPPlayer.Value) or TP.target
        else
            TP.origin = nil
        end
    end })
TPBox:AddSlider('TPHeight', { Text = '悬浮高度', Default = 9, Min = 3, Max = 40, Rounding = 0, Suffix = ' studs',
    Callback = function(v) TP.height = v end })
TPBox:AddSlider('TPOffset', { Text = '水平偏移', Default = 3, Min = 0, Max = 15, Rounding = 0, Suffix = ' studs',
    Callback = function(v) TP.offset = v end })
TPBox:AddButton('刷新玩家列表', function()
    local names = tpNames()
    if TP.Drop then pcall(function() TP.Drop:Refresh(names, true) end) end
    Library:Notify(string.format("已刷新 %d 人", #names), 2)
end)

RageBox:AddToggle('DodgeOn', { Text = '自动躲避（被打瞬移）', Default = false,
    Tooltip = '血量下降时随机瞬移；服务端若校验位置会被拉回',
    Callback = function(v) end })
RageBox:AddSlider('DodgeDist', { Text = '瞬移距离', Default = 60, Min = 20, Max = 200, Rounding = 0, Suffix = ' studs',
    Callback = function(v) DODGE.distance = v end })
RageBox:AddSlider('DodgeCD', { Text = '躲避冷却', Default = 1.2, Min = 0.3, Max = 5, Rounding = 1, Suffix = 's',
    Callback = function(v) DODGE.cooldown = v end })
RageBox:AddToggle('RageHoldEmpty', { Text = '空弹停火（手动换弹）', Default = true,
    Tooltip = '弹匣打空后停止开火，等你手动换弹；换完自动继续。开启时不会自动补弹',
    Callback = function(v) AIM.holdEmpty = v end })
RageBox:AddToggle('RageAutoFire', { Text = '自动开火', Default = false,
    Callback = function(v) AIM.autoFire = v end })
RageBox:AddDivider()
RageBox:AddSlider('RageFov', { Text = 'FOV 角度', Default = 120, Min = 5, Max = 180, Rounding = 0, Suffix = '°',
    Callback = function(v) AIM.fov = v end })
RageBox:AddSlider('RageDist', { Text = '最大距离', Default = 600, Min = 50, Max = 2000, Rounding = 0,
    Callback = function(v) AIM.maxDist = v end })
RageBox:AddSlider('RageRps', { Text = 'Rage 射速', Default = 16, Min = 1, Max = 500, Rounding = 0, Suffix = '/s',
    Tooltip = '自动开火时每秒发多少包，最高 200',
    Callback = function(v) AIM.rps = v end })

local RageAim = Tabs.Rage:AddRightGroupbox('瞄准')

RageAim:AddToggle('StripFF', { Text = '移除目标无敌罩', Default = false,
    Tooltip = '删除目标身上的 ForceField；只在本客户端生效，用于测试保护机制',
    Callback = function(v) end })
RageAim:AddToggle('FFDebug', { Text = '目标状态诊断（写日志）', Default = false,
    Tooltip = '每秒记录锁定目标的血量和无敌罩状态',
    Callback = function(v) end })
RageAim:AddToggle('HeadBoxRage', { Text = '大头（放大头部·透明）', Default = false,
    Tooltip = '把目标 Head 放大并透明，提高命中；和 ESP 页那个是同一个功能',
    Callback = function(v) if not v then pcall(headboxRestore) end end })
RageAim:AddSlider('BurstCount', { Text = '换目标爆发数', Default = 6, Min = 0, Max = 20, Rounding = 0,
    Tooltip = '锁定目标切换瞬间连发多少个包；0 = 关闭爆发',
    Callback = function(v) BURST.count = v end })
RageAim:AddToggle('RageClear', { Text = '多目标开火（同时打多人）', Default = false,
    Tooltip = '每一轮对 FOV 内所有目标各打一组包，面积杀伤；弹药消耗极大',
    Callback = function(v) end })
RageAim:AddSlider('ClearMax', { Text = '清场目标数', Default = 8, Min = 1, Max = 20, Rounding = 0,
    Callback = function(v) CLEAR.max = v end })
RageAim:AddToggle('MultiPoint', { Text = '多点命中（Multipoint）', Default = false,
    Tooltip = '在命中部位范围内随机采样一个点上报，提高被遮挡时的命中率',
    Callback = function(v) end })
RageAim:AddSlider('MpRadius', { Text = '采样半径', Default = 0.25, Min = 0.1, Max = 3, Rounding = 1, Suffix = ' studs',
    Tooltip = '头部大约 1 stud，0.5~0.8 比较安全',
    Callback = function(v) MP.radius = v end })
RageAim:AddSlider('MpSamples', { Text = '采样次数', Default = 3, Min = 1, Max = 12, Rounding = 0,
    Callback = function(v) MP.samples = v end })
RageAim:AddToggle('MpVisible', { Text = '只选可见点', Default = false,
    Tooltip = '采样时检测射线，优先选没被遮挡的点；会增加开销',
    Callback = function(v) MP.visibleOnly = v end })
RageAim:AddToggle('RageThrough', { Text = '穿墙命中（伪造）', Default = true,
    Tooltip = '跳过射线，直接把锁定目标报为命中点。服务端若复算射线则无效，风险较高',
    Callback = function(v) end })
RageAim:AddToggle('RageLOS', { Text = '只锁可见目标', Default = false,
    Tooltip = '被墙挡住的跳过，避免对着墙空打', Callback = function(v) AIM.losCheck = v end })
local function playerNames()
    local t = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= Plr then table.insert(t, p.Name) end
    end
    return t
end

local function toSet(v)
    local set = {}
    if type(v) == "table" then
        for k, val in pairs(v) do
            if type(k) == "string" then set[k] = true
            elseif type(val) == "string" then set[val] = true end
        end
    end
    return set
end

local BlackDrop = RageAim:AddDropdown('RageBlack', {
    Values = playerNames(), Multi = true, Default = {}, Text = '黑名单（只打这些人）',
    Tooltip = '非空时只攻击名单内的玩家，其余全部跳过',
    Callback = function(v) AIM.black = toSet(v) end,
})
local WhiteDrop = RageAim:AddDropdown('RageWhite', {
    Values = playerNames(), Multi = true, Default = {}, Text = '白名单（保护不打）',
    Tooltip = '名单内的人永远不会被锁定',
    Callback = function(v) AIM.white = toSet(v) end,
})
RageAim:AddButton('输入名字加入黑名单', function()
    promptName('加入黑名单（只打这些人）', function(name)
        AIM.black[name] = true
        Library:Notify('黑名单 + ' .. name, 2)
    end)
end)
RageAim:AddButton('输入名字加入白名单', function()
    promptName('加入白名单（保护不打）', function(name)
        AIM.white[name] = true
        AIM.black[name] = nil
        Library:Notify('白名单 + ' .. name, 2)
    end)
end)
RageAim:AddButton('清空白名单/黑名单', function()
    AIM.black, AIM.white = {}, {}
    Library:Notify('名单已清空', 2)
end)
RageAim:AddButton('刷新玩家列表', function()
    local names = playerNames()
    pcall(function() BlackDrop:Refresh(names, true) end)
    pcall(function() WhiteDrop:Refresh(names, true) end)
    Library:Notify(string.format("列表已刷新（%d 人）", #names), 2)
end)

RageAim:AddDropdown('RagePriority', { Values = { '最近', '血量最低', '角度最小' }, Default = 1, Text = '目标优先级',
    Callback = function(v) AIM.priority = v end })
RageAim:AddDropdown('RageMode', { Values = { '静默', '视觉' }, Default = 1, Text = '瞄准模式',
    Callback = function(v) AIM.mode = v end })
RageAim:AddDropdown('RagePart', { Values = { 'Head', 'UpperTorso', 'HumanoidRootPart' }, Default = 1, Text = '瞄准部位',
    Tooltip = 'Head = 爆头倍率', Callback = function(v) AIM.hitPart = v end })
RageAim:AddSlider('RageSmooth', { Text = '平滑（视觉模式）', Default = 0.35, Min = 0.05, Max = 1, Rounding = 2,
    Callback = function(v) AIM.smooth = v end })
RageAim:AddToggle('RageFovDraw', { Text = '显示 FOV 圈', Default = false,
    Callback = function(v) AIM.drawFov = v end })
RageAim:AddToggle('RagePredict', { Text = '移动预测', Default = false,
    Tooltip = '按子弹速度提前量瞄准', Callback = function(v) AIM.predict = v end })

local PresetBox = Tabs.Main:AddLeftGroupbox('配置')
PresetBox:AddButton('应用推荐配置（打人优先）', function()
    local function setT(name, v)
        local o = Toggles[name]
        if o then pcall(function() o:SetValue(v) end); o.Value = v end
    end
    local function setO(name, v)
        local o = Options[name]
        if o then pcall(function() o:SetValue(v) end); o.Value = v end
    end
    setT('FastFire', true)
    setT('AutoRefill', true)
    setT('RageThrough', true)
    setT('RageLOS', false)
    setT('MultiPoint', false)
    setO('RPS', 120)
    setO('RageFov', 90)
    setO('RageDist', 2000)
    setO('RageRps', 60)
    setO('ClearMax', 3)
    AIM.fov = 90
    AIM.maxDist = 2000
    AIM.rps = 60
    CLEAR.max = 3
    dlog("preset: 推荐配置已应用 rps=120 fov=90 clear=3 through=on los=off")
    pcall(function() Library:Notify("推荐配置已应用", 3) end)
end)
PresetBox:AddButton('应用默认配置', function()
    local n = applyPreset()
    Library:Notify(string.format("已应用 %d 项", n), 3)
end)
PresetBox:AddButton('关闭全部开关', function()
    for k, t in pairs(Toggles) do
        if t and t.SetValue then pcall(function() t:SetValue(false) end) end
    end
    Library:Notify("全部关闭", 2)
end)

local FireBox = Tabs.Main:AddLeftGroupbox('快速射击')
FireBox:AddToggle('FastFire', { Text = '快速射击（按住加速）', Default = false,
    Tooltip = '按住开火键时按设定射速发弹，方向跟你的准星，松开即停' })
FireBox:AddToggle('AutoSwitch', { Text = '自动切枪', Default = false, Tooltip = '打空自动切到背包里还有子弹的枪' })
FireBox:AddToggle('AutoRefill', { Text = '自动补弹', Default = false, Tooltip = '打空自动触发换弹，只发一次 Start Reload，不打断动画' })
FireBox:AddDivider()
FireBox:AddSlider('RPS', { Text = '射速', Default = 10, Min = 1, Max = 500, Rounding = 0, Suffix = '/s' })
FireBox:AddSlider('BulletSpeed', { Text = '弹速', Default = 2000, Min = 500, Max = 6000, Rounding = 0 })
FireBox:AddSlider('RefillAt', { Text = '提前换弹', Default = 30, Min = 0, Max = 90, Rounding = 0, Suffix = '%',
    Tooltip = '弹药低于该比例就自动换弹，避免打空后的空窗' })
FireBox:AddSlider('RefillDelay', { Text = '补弹检测', Default = 0.2, Min = 0.05, Max = 1, Rounding = 2, Suffix = 's' })

local AimBox = Tabs.Main:AddRightGroupbox('瞄准 / 状态')
AimBox:AddDropdown('TargetType', { Values = { '全部', '玩家优先', '只打玩家', '只打NPC' }, Default = 1, Text = '目标类型' })
AimBox:AddDropdown('AimMode', { Values = { '鼠标', '相机', '最近目标' }, Default = isMobile and 3 or 1, Text = '瞄准来源' })
AimBox:AddDivider()
AimBox:AddButton('立即补弹', function() task.spawn(function() refill(nil, true) end) end)


local FXBox = Tabs.Main:AddRightGroupbox('命中反馈')
FXBox:AddToggle('FxOn', { Text = '命中反馈总开关', Default = false,
    Callback = function(v) FX.enabled = v end })
FXBox:AddToggle('FxMarker', { Text = '命中标记 Hitmarker', Default = false,
    Callback = function(v) FX.hitmarker = v end })
FXBox:AddToggle('FxEdge', { Text = '屏幕闪光 + FOV', Default = false,
    Callback = function(v) FX.effect = v end })
FXBox:AddToggle('FxChams', { Text = '命中高亮', Default = false, Tooltip = '命中瞬间目标亮起并淡出',
    Callback = function(v) FX.hitChams = v end })
FXBox:AddToggle('FxSnd', { Text = '命中音效', Default = false,
    Callback = function(v) FX.soundEnabled = v end })
FXBox:AddDropdown('FxSndKey', { Values = { 'Skeet', 'Neverlose', 'Bameware', 'Pick', 'Minecraft', 'TF2' },
    Default = 1, Text = '音效',
    Callback = function(v) FX.soundKey = v end })
FXBox:AddSlider('FxVol', { Text = '音量', Default = 0.8, Min = 0, Max = 3, Rounding = 1,
    Callback = function(v) FX.volume = v end })
FXBox:AddButton('试听音效', function()
    local old = FX.enabled
    FX.enabled = true
    if FX.play then FX.play() end
    FX.enabled = old
end)


local TraceBox = Tabs.Main:AddRightGroupbox('弹道')
local function bulletSkinNames()
    local out = { '默认' }
    local seen = { ['默认'] = true }
    local b = RS:FindFirstChild("Models")
    b = b and b:FindFirstChild("Bullets")
    if b then
        for _, c in ipairs(b:GetChildren()) do
            if not seen[c.Name] then seen[c.Name] = true; out[#out + 1] = c.Name end
        end
    end
    return out
end

local BulletPathInput = TraceBox:AddInput('BulletPath', { Text = '自定义模型路径', Default = '', Placeholder = 'ReplicatedStorage.Models.Bullets.C4',
    Tooltip = '填任意实例路径，比如 ReplicatedStorage.Models.Weapons.Knife；填了就用它当子弹外观',
    Callback = function(v) end })
TraceBox:AddSlider('BulletScale', { Text = '子弹外观大小', Default = 100, Min = 10, Max = 500, Rounding = 0, Suffix = '%',
    Tooltip = '只改你本地看到的子弹模型大小，别人那边还是原尺寸；服务端不认大小',
    Callback = function(v)
        BULLET_SKIN.scale = v / 100
        local b = getBullet()
        if b then applyBulletScale(b, BULLET_SKIN.scale) end
    end })
TraceBox:AddButton('应用自定义模型', function()
    local txt = (BulletPathInput and BulletPathInput.Value) or ''
    txt = tostring(txt):gsub('^%s+', ''):gsub('%s+$', '')
    if txt == '' then
        pcall(function() Library:Notify("先填路径", 2) end)
        return
    end
    local parts = {}
    for seg in string.gmatch(txt, '[^%.]+') do parts[#parts + 1] = seg end
    local node = game
    for _, seg in ipairs(parts) do
        if not node then break end
        local ok, nxt = pcall(function() return node:FindFirstChild(seg) end)
        node = (ok and nxt) or nil
    end
    if node then
        BULLET_SKIN.inst = node
        BULLET_SKIN.key = '默认'
        applyBulletScale(node, BULLET_SKIN.scale or 1)
        dlog("bullet skin -> " .. node:GetFullName())
        pcall(function() Library:Notify("子弹外观: " .. node.Name, 3) end)
    else
        dlog("bullet skin 找不到: " .. txt)
        pcall(function() Library:Notify("路径找不到", 3) end)
    end
end)
TraceBox:AddDropdown('BulletSkin', { Values = bulletSkinNames(), Default = '默认', Text = '子弹外观',
    Tooltip = '把飞行中的子弹模型换成别的（C4 = 游戏里的 C4 模型）；只改视觉，伤害仍按你的枪结算',
    Callback = function(v)
        BULLET_SKIN.key = v
        BULLET_SKIN.inst = nil
        local b = getBullet()
        if b then applyBulletScale(b, BULLET_SKIN.scale or 1) end
    end })

TraceBox:AddToggle('TracerOn', { Text = '弹道绘制', Default = false,
    Callback = function(v) FX.tracer = v end })
TraceBox:AddDropdown('TracerSource', { Values = { '3D 光束（可换纹理）', '自绘线条', '游戏原生', '两者都要' }, Default = 1,
    Text = '弹道来源',
    Callback = function(v) FX.tracerSource = v end })
TraceBox:AddLabel('弹道颜色'):AddColorPicker('TracerColor', {
    Default = Color3.fromRGB(0, 200, 255), Title = '弹道颜色',
    Callback = function(c) FX.tracerColor = c end })
TraceBox:AddDropdown('TracerTex', { Values = { 'Laser（条纹）', 'Beam（流动）', 'ACS 原生（自动学习）' }, Default = 1,
    Text = 'Beam 纹理',
    Callback = function(v)
        if v == 'Laser（条纹）' then FX.tracerTexture = 'rbxassetid://446111271'
        elseif v == 'Beam（流动）' then FX.tracerTexture = 'rbxassetid://18854333763'
        else FX.tracerTexture = nil end
    end })
TraceBox:AddSlider('TracerLife', { Text = '停留时间', Default = 0.18, Min = 0.05, Max = 1, Rounding = 2, Suffix = 's',
    Callback = function(v) FX.tracerLife = v end })
TraceBox:AddSlider('TracerWidth', { Text = '粗细', Default = 1.5, Min = 0.5, Max = 6, Rounding = 1,
    Callback = function(v) FX.tracerWidth = v end })


--================================================================== ESP UI
local VisualBox = Tabs.ESP:AddLeftGroupbox('视觉')
VisualBox:AddToggle('ESPEnabled', { Text = 'ESP 总开关', Default = false })
VisualBox:AddToggle('ESPBoxes',   { Text = '方框', Default = false })
VisualBox:AddToggle('ESPCorners', { Text = '四角框', Default = false })
VisualBox:AddToggle('ESPGradient',{ Text = '渐变流光', Default = false })
VisualBox:AddToggle('ESPHealth',  { Text = '血条', Default = false })
VisualBox:AddToggle('ESPNames',   { Text = '名字', Default = false })
VisualBox:AddToggle('ESPDist',    { Text = '距离', Default = false })
VisualBox:AddToggle('ESPChams',   { Text = '透视高亮', Default = false })
VisualBox:AddToggle('DeepScan', { Text = '深度扫描（抓幽灵角色）', Default = false,
    Tooltip = '遍历 Workspace 全部后代找带 Humanoid 的模型；能抓到不在玩家列表的幽灵，但更耗性能' })
VisualBox:AddToggle('IncludeZeroHp', { Text = '包含假血目标（隐身挂）', Default = false,
    Tooltip = '把 Health=0 但仍活着的角色也画出来/锁定，用来抓假血隐身的挂' })
VisualBox:AddToggle('HitLog', { Text = '命中日志（HUD）', Default = false,
    Tooltip = '屏幕左侧显示：命中目标数 / 部位统计 / 累计伤害',
    Callback = function(v) if v then pcall(hlInit) else pcall(hlClear) end end })
VisualBox:AddSlider('HlSize', { Text = '日志字号', Default = 11, Min = 8, Max = 20, Rounding = 0,
    Callback = function(v) HITLOG.size = v end })
VisualBox:AddSlider('HlRowH', { Text = '日志行高', Default = 14, Min = 10, Max = 30, Rounding = 0,
    Callback = function(v) HITLOG.rowH = v end })
VisualBox:AddSlider('HlBg', { Text = '日志背景透明度', Default = 45, Min = 0, Max = 100, Rounding = 0, Suffix = '%',
    Callback = function(v) HITLOG.bgT = 1 - (v / 100) end })
VisualBox:AddSlider('HlPosY', { Text = '日志纵向位置', Default = 92, Min = 0, Max = 600, Rounding = 0,
    Callback = function(v)
        HITLOG.posY = v
        if HITLOG.container then HITLOG.container.Position = UDim2.fromOffset(10, v) end
    end })
VisualBox:AddButton('清空命中日志', function() pcall(hlClear) end)
VisualBox:AddToggle('HeadBox', { Text = '大头（放大目标头部）', Default = false,
    Tooltip = '把目标 Head 放大并完全透明，提高命中率；只有自己能看到',
    Callback = function(v) if not v then pcall(headboxRestore) end end })
VisualBox:AddSlider('HeadBoxScale', { Text = '放大倍数', Default = 4, Min = 2, Max = 50, Rounding = 0,
    Callback = function(v) HEADBOX.scale = v; if Toggles.HeadBox and Toggles.HeadBox.Value then HEADBOX.saved = {} end end })
VisualBox:AddToggle('ESPNPC',     { Text = '包含 NPC', Default = false, Tooltip = '把 Workspace.Humans / Monsters 也画出来' })

local TuneBox = Tabs.ESP:AddRightGroupbox('范围')
TuneBox:AddSlider('ESPMaxDist', { Text = '最远距离', Default = 300, Min = 50, Max = 2000, Rounding = 0, Suffix = ' m',
    Callback = function(v) ESP.MaxDistance = v end })
TuneBox:AddSlider('ESPFont', { Text = '字号', Default = isMobile and 9 or 11, Min = 8, Max = 20, Rounding = 0,
    Callback = function(v) ESP.FontSize = v; for _, e in pairs(ESP.Objects) do
        e.Name.TextSize = v; e.Dist.TextSize = v end end })
TuneBox:AddDivider()
TuneBox:AddButton('清除所有 ESP', function()
    for k, e in pairs(ESP.Objects) do destroyEntry(e); ESP.Objects[k] = nil end
    Library:Notify('ESP 已清空', 1)
end)


--================================================================== 声明页
local AboutBox = Tabs.About:AddLeftGroupbox('关于本脚本')
AboutBox:AddLabel('本人QQ3658201694')
AboutBox:AddDivider()
AboutBox:AddLabel('此脚本为AI垃圾脚本')
AboutBox:AddLabel('有一些东西如esp和子弹绘制之类是缝合过来的')
AboutBox:AddDivider()
AboutBox:AddLabel('如有侵权请添加QQ')
AboutBox:AddDivider()
AboutBox:AddLabel('此垃圾脚本禁止被用来圈钱')

local AboutBox2 = Tabs.About:AddRightGroupbox('使用提示')
AboutBox2:AddLabel('所有功能默认关闭，需要自己打开')
AboutBox2:AddLabel('Rage 页开启 Ragebot 后才会自动锁人开火')
AboutBox2:AddLabel('穿墙命中依赖服务端不校验，随时可能失效')
AboutBox2:AddLabel('右上角 × 或 RightControl 可完全退出')

--================================================================== UI Settings
local MenuGroup = Tabs['UI Settings']:AddLeftGroupbox('菜单')
MenuGroup:AddToggle("KeybindMenuOpen", { Default = Library.KeybindFrame.Visible, Text = "Open Keybind Menu",
    Callback = function(v) Library.KeybindFrame.Visible = v end })
MenuGroup:AddToggle("ShowCustomCursor", { Text = "Custom Cursor", Default = false,
    Callback = function(v) Library.ShowCustomCursor = v end })
MenuGroup:AddDivider()
MenuGroup:AddLabel("Menu Keybind"):AddKeyPicker("MenuKeybind", { Default = "RightShift", NoUI = true, Text = "Menu Keybind" })
MenuGroup:AddButton("完全卸载", function() fullStop() end)

Library.ToggleKeybind = Options.MenuKeybind
ThemeManager:SetLibrary(Library); SaveManager:SetLibrary(Library)
SaveManager:IgnoreThemeSettings(); SaveManager:SetIgnoreIndexes({ 'MenuKeybind' })
ThemeManager:SetFolder('My Script Center'); SaveManager:SetFolder('My Script Center/FastFire')
SaveManager:BuildConfigSection(Tabs['UI Settings'])
ThemeManager:ApplyToTab(Tabs['UI Settings'])
SaveManager:LoadAutoloadConfig()
Library:SetWatermarkVisibility(false)

dlog("BLOODY START " .. VERSION)
Library:Notify("Bloody " .. VERSION .. " 已加载", 3)

--================================================================== 循环
local ffAccum = 0
local ffCount = 0
local ffTimer = 0
RunS.RenderStepped:Connect(function(dt)
    if not RUNNING then return end
    if not Toggles.FastFire.Value then ffAccum = 0; return end
    if not HOLD.active then ffAccum = 0; return end

    local rps = Options.RPS.Value or 10
    ffAccum = ffAccum + dt * rps
    local n = math.floor(ffAccum)
    if n > 0 then
        ffAccum = ffAccum - n
        for _ = 1, math.min(n, 20) do       -- 单帧最多 20 发
            local ok, err = pcall(shootOnce, false, false)
            if not ok then
                if tick() - (fastErrAt or 0) > 2 then
                    fastErrAt = tick()
                    dlog("FASTFIRE ERROR: " .. tostring(err):sub(1, 160))
                end
                break
            end
            ffCount = ffCount + 1
        end
    end

    ffTimer = ffTimer + dt
    if ffTimer >= 1 then
        dlog(string.format("fastfire %.0f/s (设定 %d)", ffCount / ffTimer, rps))
        ffCount, ffTimer = 0, 0
    end
end)

task.spawn(function()
    while RUNNING do
        task.wait(math.max(Options.RefillDelay.Value or 0.2, 0.05))
        local manualMode = Toggles.RageHoldEmpty and Toggles.RageHoldEmpty.Value
        if Toggles.AutoRefill.Value and not manualMode then
            local t = getGun()
            if t then
                local ac, am = ammoAttrs(t)
                local cur = t:GetAttribute(ac) or 0
                local max = t:GetAttribute(am) or 0
                local ratio = max > 0 and (cur / max) or 0
                local threshold = (Options.RefillAt and Options.RefillAt.Value or 30) / 100
                if ratio <= threshold then
                    -- 弹夹见底：优先切枪（切走的那把留在后台），没枪可切再换弹
                    if cur <= 0 and Toggles.AutoSwitch and Toggles.AutoSwitch.Value and switchToNextGun() then
                        -- 已切换
                    else
                        refill(t, false)
                    end
                end
            end
        end
    end
end)

task.spawn(function()
    local lastN = -1
    while RUNNING do
        task.wait(6)
        local names = playerNames()
        if #names ~= lastN then
            lastN = #names
            pcall(function() BlackDrop:Refresh(names, true) end)
            pcall(function() WhiteDrop:Refresh(names, true) end)
        end
    end
end)

task.spawn(function()
    local lastCount, lastTime = 0, tick()
    while RUNNING do
        task.wait(1)
        local now = tick()
        local sent = fireCount - lastCount
        local span = now - lastTime
        if sent > 0 then
            dlog(string.format("rps %.1f  (实测 %d 发 / %.2fs)", sent / span, sent, span))
        end
        lastCount, lastTime = fireCount, now
    end
end)

task.spawn(function()
    local lastHP = ""
    while RUNNING do
        task.wait(0.4)
        local parts = {}
        for _, f in ipairs({"Humans", "Monsters"}) do
            local folder = workspace:FindFirstChild(f)
            if folder then
                for i, m in ipairs(folder:GetChildren()) do
                    if i > 4 then break end
                    local h = m:FindFirstChildOfClass("Humanoid")
                    if h then
                        parts[#parts+1] = m.Name .. "=" .. tostring(math.floor(h.Health))
                    end
                end
            end
        end
        local sig = table.concat(parts, " | ")
        if sig ~= "" and sig ~= lastHP then
            lastHP = sig
            dlog("hp " .. sig)
        end
    end
end)

task.spawn(function()
    local lastAttr = ""
    while RUNNING do
        task.wait(0.5)
        local t = getGun()
        if t then
            local sig = string.format("shot=%s hit=%s ammo=%s/%s cd=%s canrel=%s",
                tostring(t:GetAttribute("BulletsShot")), tostring(t:GetAttribute("BulletsHit")),
                tostring(t:GetAttribute("CurrentAmmo")), tostring(t:GetAttribute("MaxAmmo")),
                tostring(t:GetAttribute("Cooldown")), tostring(t:GetAttribute("CanReload")))
            if sig ~= lastAttr then
                lastAttr = sig
                dlog("attr " .. sig)
            end
        end
    end
end)

task.spawn(function()
    local last = ""
    while RUNNING do
        task.wait(1)
        local t = getGun()
        local fp, src = firepointOf(t)
        local b = getBullet()
        local sig = table.concat({
            "gun=" .. tostring(t and t.Name),
            "fp=" .. tostring(src),
            "bullet=" .. tostring(b ~= nil),
            "char=" .. tostring(Plr.Character ~= nil),
        }, " ")
        if sig ~= last then
            last = sig
            local char = Plr.Character
            local head = char and char:FindFirstChild("Head")
            local gap = head and (Cam.CFrame.Position - head.Position).Magnitude or -1
            dlog(string.format("state %s | cam-head=%.1f", sig, gap))
        end
    end
end)

local espErrLast = 0
local lastPose = nil
RunS.RenderStepped:Connect(function()
    if not RUNNING then return end
    local st = vaState()
    -- 姿势变化时重新加载（绕过 Callback）
    if st.pose ~= lastPose then
        lastPose = st.pose
        pcall(vaApplyPose, st.pose)
    end
    if st.yaw or st.hide or st.hands then pcall(vaUpdate) end
end)

renderConn = RunS.RenderStepped:Connect(function()
    if not RUNNING then return end
    local ok, err = xpcall(updater, function(e) return tostring(e) end)
    if not ok and tick() - espErrLast > 3 then
        espErrLast = tick()
        dlog("ESP ERROR: " .. tostring(err):sub(1, 300))
    end
end)
