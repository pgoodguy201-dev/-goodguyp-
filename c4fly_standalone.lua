-- C4Fly Mobile —— 手机端 C4 自由飞行控制
-- 原版：nerx团队的wegame 2026 12 04（键盘版）；本版为触屏适配
--感谢wegame
-- 用法：拿到 C4 → 扔一颗 → 自动进入飞行视角 → 方向键飞行 → 投放 / 投放并引爆

if type(getgenv().C4Fly_Off) == "function" then
    pcall(getgenv().C4Fly_Off)
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local LP = Players.LocalPlayer
local REMOTE = ReplicatedStorage.Remotes.Fire
local TEMPLATE = ReplicatedStorage.Models.Bullets.C4

local CONFIG = {
    speed = 42,
    liftSpeed = 26,
    smooth = 8,
    turnSmooth = 2.5,     -- 朝向跟随速度（越小越稳）
    collideRadius = 3.5,  -- 基准判定半径（会叠加目标体积半径）
    turnSpeed = 2.4,
    cameraDistance = 18,
    cameraHeight = 8,
    cameraAhead = 6,
    ghostRadius = 0.8,
}

local state = {
    active = false,
    pending = false,
    frozen = false,
    part = nil,
    yaw = 0,
    camType = nil,
    camSubject = nil,
    walkSpeed = nil,
    freezeCF = nil,
    jumpHeight = nil,
    jumpT = 0,
    controls = nil,
    smoothDir = Vector3.zero,
    face = nil,
    autoDetonate = true,
    lastCheck = 0,
    bypass = false,
}

-- 触屏输入（替代 WASD）
local input = { fwd = 0, back = 0, left = 0, right = 0, up = 0, down = 0 }

local LOGFILE = "c4fly_log.txt"
local logBuf = {}
local function dlog2(msg)
    local line = os.date("%H:%M:%S ") .. tostring(msg)
    print("[C4Fly] " .. tostring(msg))
    logBuf[#logBuf + 1] = line
    if #logBuf > 120 then table.remove(logBuf, 1) end
    pcall(writefile, LOGFILE, table.concat(logBuf, "\n"))
end

local function flat(v)
    return Vector3.new(v.X, 0, v.Z)
end

local function stopControl(keepPart)
    if not state.active then return end
    state.active = false
    local cam = Workspace.CurrentCamera
    if cam then
        if state.camType then cam.CameraType = state.camType end
        if state.camSubject then cam.CameraSubject = state.camSubject end
    end
    local char = LP.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        if state.walkSpeed then hum.WalkSpeed = state.walkSpeed end
        if state.jumpHeight then hum.JumpHeight = state.jumpHeight end
    end
    state.controls = nil
    state.jumpT = 0
    state.camType = nil
    state.camSubject = nil
    state.walkSpeed = nil
    state.freezeCF = nil
    for k in pairs(input) do input[k] = 0 end
    if not keepPart and state.part then state.part:Destroy() end
    state.part = nil
end

local function hideThrownVisual()
    local cache = Workspace:FindFirstChild("Cache")
    if not cache then return end
    local function scan()
        for _, d in ipairs(cache:GetChildren()) do
            if d.Name == "C4" and d:IsA("BasePart") then d.Transparency = 1 end
        end
    end
    scan()
    task.delay(0.1, scan)
    task.delay(0.3, scan)
end

local function startControl(data)
    if state.active then stopControl() end
    if type(data) ~= "table" then return end
    local origin, dir = data.origin, data.direction
    if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" then return end
    dir = flat(dir)
    if dir.Magnitude < 0.01 then dir = Vector3.new(0, 0, -1) end
    dir = dir.Unit
    local part = TEMPLATE:Clone()
    part.Name = "C4_Fly"
    part.Anchored = true
    part.CanCollide = false
    part.CanQuery = false
    part.CanTouch = false
    part.Transparency = 0
    local pos = origin + dir * 3
    part.CFrame = CFrame.lookAt(pos, pos + dir)
    part.Parent = Workspace
    state.part = part
    state.yaw = math.atan2(-dir.X, -dir.Z)
    state.face = dir
    state.smoothDir = Vector3.zero
    state.active = true
    state.pending = false
    state.startedAt = tick()
    state.prevPos = pos
    dlog2("进入飞行 at " .. tostring(pos))
    state.frozen = false
    local cam = Workspace.CurrentCamera
    if cam then
        state.camType = cam.CameraType
        state.camSubject = cam.CameraSubject
        cam.CameraType = Enum.CameraType.Scriptable
    end
    local char = LP.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        state.walkSpeed = hum.WalkSpeed
        state.jumpHeight = hum.JumpHeight
        hum.WalkSpeed = 0
        hum.JumpHeight = 0          -- 防止跳跃键真的把人弹起来
    end
    -- 读原生摇杆输入（不受 WalkSpeed 影响）
    pcall(function()
        local pm = LP.PlayerScripts:FindFirstChild("PlayerModule")
        if pm then
            local mod = require(pm)
            state.controls = mod:GetControls()
        end
    end)
    hideThrownVisual()
end

local function finish(plant, attachPart)
    if not state.active then return end
    local part = state.part
    local pos = part and part.Position or Vector3.zero
    local hit, normal, hitPos
    if attachPart and attachPart.Parent then
        -- 贴附：直接把 hit 设成目标部件，C4 就粘在他身上
        hit = attachPart
        normal = Vector3.new(0, 1, 0)
        hitPos = attachPart.Position
    else
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        local exclude = { part, Workspace.Cache }
        for _, pl in ipairs(Players:GetPlayers()) do
            if pl.Character then exclude[#exclude + 1] = pl.Character end
        end
        for _, folderName in ipairs({ "Humans", "Monsters", "Characters" }) do
            local f = Workspace:FindFirstChild(folderName)
            if f then exclude[#exclude + 1] = f end
        end
        params.FilterDescendantsInstances = exclude
        local result = Workspace:Raycast(pos, Vector3.new(0, -500, 0), params)
        hit = result and result.Instance or Workspace.Terrain
        normal = result and result.Normal or Vector3.new(0, 1, 0)
        hitPos = result and result.Position or pos
    end
    stopControl(true)
    if part then part:Destroy() end
    dlog2("finish plant=" .. tostring(plant and true or false) .. " hitPos=" .. tostring(hitPos))
    if plant then
        state.bypass = true
        pcall(function()
            REMOTE:FireServer("C4", "Hit", {
                hit = hit,
                normal = normal,
                position = hitPos,
                velocity = Vector3.zero,
                bullet_cframe = CFrame.new(hitPos),
            })
        end)
        state.bypass = false
    end
end

local function finishAndDetonate(attachPart)
    if not state.active then return end
    finish(true, attachPart)
    task.delay(0.25, function()
        state.bypass = true
        local ok = pcall(function() REMOTE:FireServer("C4", "Detonate") end)
        state.bypass = false
        dlog2("Detonate 发送 " .. tostring(ok))
    end)
end

-- 点到线段距离（判断这一帧的移动路径是否扫过敌人）
local function distToSegment(pt, a, b)
    local ab = b - a
    local denom = ab:Dot(ab)
    if denom < 1e-6 then return (pt - a).Magnitude end
    local t = math.clamp((pt - a):Dot(ab) / denom, 0, 1)
    return (pt - (a + ab * t)).Magnitude
end

-- 敌人缓存：每 0.25 秒全 Workspace 扫 Humanoid；记录多点 + 包围半径
local ENEMY = { list = {}, at = 0 }
local CHECK_PARTS = { "Head", "HumanoidRootPart", "UpperTorso", "Torso", "LeftFoot", "RightFoot" }

local function refreshEnemyCache()
    if tick() - ENEMY.at < 0.25 then return end
    ENEMY.at = tick()
    local out = {}
    local myChar = LP.Character
    local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
    local myName = LP.Name
    local myDisplay = LP.DisplayName
    local ok = pcall(function()
        for _, h in ipairs(Workspace:GetDescendants()) do
            if h:IsA("Humanoid") and h.Health > 0 and h ~= myHum then
                local model = h.Parent
                if model and model ~= myChar
                    and model.Name ~= myName and model.Name ~= myDisplay
                    and Players:GetPlayerFromCharacter(model) ~= LP then
                    local pts = {}
                    for _, n in ipairs(CHECK_PARTS) do
                        local pt = model:FindFirstChild(n)
                        if pt and pt:IsA("BasePart") then pts[#pts + 1] = pt end
                    end
                    if #pts > 0 then
                        local rad = 2
                        pcall(function()
                            local sz = model:GetExtentsSize()
                            rad = math.clamp(sz.Magnitude * 0.3, 1.5, 8)
                        end)
                        out[#out + 1] = { pts = pts, model = model, rad = rad }
                    end
                end
            end
        end
    end)
    if ok then ENEMY.list = out end
end

-- 沿这一帧路径找最近的目标部件（距离扣除目标体积半径）
local function nearestOnPath(fromPos, toPos, baseRadius)
    local best, bestD = nil, baseRadius
    for _, e in ipairs(ENEMY.list) do
        for _, pt in ipairs(e.pts) do
            if pt.Parent then
                local d = distToSegment(pt.Position, fromPos, toPos) - e.rad
                if d < bestD then bestD, best = d, pt end
            end
        end
    end
    return best, bestD
end

-- 拦截游戏的 C4 报文
local oldNamecall
oldNamecall = hookmetamethod(game, "__namecall", function(self, ...)
    local method = getnamecallmethod()
    if self == REMOTE and method == "FireServer" and not state.bypass then
        local args = { ... }
        local toolArg = args[1]
        local isC4 = toolArg == "C4" or (typeof(toolArg) == "Instance" and toolArg.Name == "C4")
        if isC4 then
            local action = args[2]
            if action == "Throw" then
                dlog2("拦到 Throw 报文")
                local data = args[3]
                state.pending = true
                task.delay(1, function() state.pending = false end)
                task.defer(function()
                    task.wait(0.05)
                    pcall(startControl, data)
                end)
            elseif action == "Hit" then
                if state.active or state.pending then return end
            elseif action == "Detonate" then
                if state.active then
                    finishAndDetonate()
                    return
                end
            end
        end
    end
    return oldNamecall(self, ...)
end)

-- 每帧驱动
-- 跳跃键 = 上升（截获跳跃请求，人不真跳）
RunService.Heartbeat:Connect(function()
    if state.active then
        -- 由 InputBegan 里的 JumpRequest 标记，这里只做衰减
    end
end)

local renderConn = RunService.RenderStepped:Connect(function(dt)
    if not state.active or not state.part or not state.part.Parent then return end
    local step = math.min(dt, 0.1)
    -- 每帧把角色钉回起飞位置：摇杆只驱动 C4，人不跟着动
    if state.freezeCF then
        local ch0 = Players.LocalPlayer.Character
        local r0 = ch0 and ch0:FindFirstChild("HumanoidRootPart")
        if r0 then pcall(function() r0.CFrame = state.freezeCF end) end
    end
    local part = state.part
    local cam = Workspace.CurrentCamera

    -- 摇杆输入（官方接口，前为 -Z，右为 +X）
    local mv = Vector3.zero
    if state.controls then
        local ok, v = pcall(function() return state.controls:GetMoveVector() end)
        if ok and typeof(v) == "Vector3" then mv = v end
    end

    -- 以相机水平朝向为基准
    local look = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
    if look.Magnitude > 0.01 then look = look.Unit else look = Vector3.new(0, 0, -1) end
    local rightVec = Vector3.new(-look.Z, 0, look.X)

    local moveDir = look * (-mv.Z) + rightVec * mv.X
    if moveDir.Magnitude > 1 then moveDir = moveDir.Unit end
    -- 死区：摇杆轻微偏移不响应
    if moveDir.Magnitude < 0.15 then moveDir = Vector3.zero end
    -- 平滑：避免猛冲与抖动
    state.smoothDir = state.smoothDir:Lerp(moveDir, math.clamp(CONFIG.smooth * step, 0, 1))
    moveDir = state.smoothDir

    local up = ((input.up or 0) > 0 or tick() < state.jumpT) and 1 or 0
    local down = input.down or 0

    local delta = moveDir * (CONFIG.speed * step)
        + Vector3.new(0, (up * CONFIG.liftSpeed - down * CONFIG.liftSpeed) * step, 0)

    if not state.frozen and delta.Magnitude > 0.0001 then
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { part, LP.Character, Workspace.Cache }
        local result = Workspace:Spherecast(part.Position, CONFIG.ghostRadius, delta, params)
        if result then
            local travel = (result.Position - part.Position).Magnitude
            if travel > 0.05 then
                part.CFrame = part.CFrame + delta.Unit * (travel - 0.05)
            end
        else
            part.CFrame = part.CFrame + delta
        end
    end

    -- 朝向平滑：侧推不再瞬间转头
    if moveDir.Magnitude > 0.2 then
        local desired = moveDir.Unit
        if state.face then
            state.face = state.face:Lerp(desired, math.clamp(CONFIG.turnSmooth * step, 0, 1))
            if state.face.Magnitude > 0.01 then state.face = state.face.Unit end
        else
            state.face = desired
        end
    end
    local facing = state.face or look
    part.CFrame = CFrame.lookAt(part.Position, part.Position + facing)
    if cam then
        local pos = part.Position
        cam.CFrame = CFrame.lookAt(
            pos - facing * CONFIG.cameraDistance + Vector3.new(0, CONFIG.cameraHeight, 0),
            pos + facing * CONFIG.cameraAhead)
    end

    -- 碰人自爆
    if state.autoDetonate and tick() - state.startedAt > 0.2 then
        refreshEnemyCache()
        local prevPos = state.prevPos or part.Position
        local tgt, d = nearestOnPath(prevPos, part.Position, CONFIG.collideRadius)
        state.prevPos = part.Position
        state.nearestD = d
        if tgt then
            dlog2(string.format("贴附自爆 -> %s 距离%.1f", tgt:GetFullName():sub(-28), d))
            finishAndDetonate(tgt)
        end
    end
end)

--==================== 触屏 UI（右上角竖排，避开摇杆/跳跃/开火）====================
local pg = LP:WaitForChild("PlayerGui")
local gui = Instance.new("ScreenGui")
gui.Name = "C4FlyMobile"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.IgnoreGuiInset = true
gui.Parent = pg

local function corner(parent, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r or 10)
    c.Parent = parent
    return c
end

local function mkBtn(text, w, order, color, onDown, onUp)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, w, 0, 42)
    b.Position = UDim2.new(1, -(w + 10), 0, 118 + order * 48)
    b.BackgroundColor3 = color or Color3.fromRGB(40, 44, 56)
    b.BackgroundTransparency = 0.12
    b.Text = text
    b.TextSize = 16
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.SourceSansBold
    b.BorderSizePixel = 0
    b.AutoButtonColor = true
    b.Active = true
    b.ZIndex = 60
    b.Parent = gui
    corner(b, 9)
    if onDown then
        b.InputBegan:Connect(function(i)
            local t = i.UserInputType
            if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then onDown() end
        end)
    end
    if onUp then
        b.InputEnded:Connect(function(i)
            local t = i.UserInputType
            if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then onUp() end
        end)
    end
    return b
end

local C_ACT  = Color3.fromRGB(42, 110, 180)
local C_BOOM = Color3.fromRGB(170, 60, 60)
local C_TOG  = Color3.fromRGB(150, 95, 40)
local C_SPD  = Color3.fromRGB(60, 70, 105)

-- 顺序从上到下
mkBtn("投放+引爆", 104, 0, C_BOOM, function() finishAndDetonate() end)
mkBtn("上升", 104, 1, C_ACT,
    function() input.up = 1 end, function() input.up = 0 end)
mkBtn("下降", 104, 2, C_ACT,
    function() input.down = 1 end, function() input.down = 0 end)

local boomBtn
boomBtn = mkBtn("碰人自爆：开", 104, 3, C_TOG, function()
    state.autoDetonate = not state.autoDetonate
    boomBtn.Text = state.autoDetonate and "碰人自爆：开" or "碰人自爆：关"
    boomBtn.BackgroundColor3 = state.autoDetonate and C_TOG or Color3.fromRGB(70, 70, 80)
end)

local spdBtn
spdBtn = mkBtn("速度：42", 104, 4, C_SPD, function()
    local list = { 30, 42, 55, 70 }
    local cur = CONFIG.speed
    local idx = 1
    for i, v in ipairs(list) do if v == cur then idx = i break end end
    idx = idx % #list + 1
    CONFIG.speed = list[idx]
    spdBtn.Text = "速度：" .. list[idx]
end)

-- 顶部提示（避开状态栏）
local tip = Instance.new("TextLabel")
tip.Size = UDim2.new(0, 330, 0, 22)
tip.Position = UDim2.new(0, 10, 0, 66)
tip.BackgroundTransparency = 0.4
tip.BackgroundColor3 = Color3.new(0, 0, 0)
tip.TextColor3 = Color3.fromRGB(190, 190, 190)
tip.TextSize = 14
tip.Font = Enum.Font.SourceSansBold
tip.TextXAlignment = Enum.TextXAlignment.Left
tip.Text = " C4Fly 就绪 · 扔一颗 C4"
tip.ZIndex = 60
tip.Parent = gui
corner(tip, 6)

RunService.Heartbeat:Connect(function()
    if state.active then
        local p = state.part
        tip.Text = string.format(" 飞行中 %.0f, %.0f, %.0f",
            p and p.Position.X or 0, p and p.Position.Y or 0, p and p.Position.Z or 0)
        tip.TextColor3 = Color3.fromRGB(120, 230, 160)
    else
        tip.Text = " C4Fly 就绪 · 扔一颗 C4"
        tip.TextColor3 = Color3.fromRGB(190, 190, 190)
    end
end)

getgenv().C4Fly_Off = function()
    finish(false)
    if oldNamecall then
        pcall(function() hookmetamethod(game, "__namecall", oldNamecall) end)
    end
    if renderConn then
        renderConn:Disconnect()
        renderConn = nil
    end
    pcall(function() gui:Destroy() end)
    getgenv().C4Fly_Off = nil
end

print("[C4Fly] 已加载 · 扔一颗 C4 起飞 · 靠近敌人自动贴附引爆")
