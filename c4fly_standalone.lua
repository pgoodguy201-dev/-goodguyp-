-- C4Fly 独立版 —— C4 自由飞行 + 贴附引爆（不依赖 bloody）
--感谢nerx团队的wegame
-- 用法：拿到 C4 → 扔一颗 → 摇杆飞行、跳跃键上升 → 靠近敌人自动贴附引爆

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunS = game:GetService("RunService")
local Plr = Players.LocalPlayer
local Remotes = RS:WaitForChild("Remotes")
local FireR = Remotes:WaitForChild("Fire")
local VIEW = true
local function c4log(msg) print("[C4]" .. tostring(msg)) end

if type(getgenv().C4FlyCore_Off) == "function" then pcall(getgenv().C4FlyCore_Off) end

--==== C4Fly Core (standalone) ====
-- 依赖：外部提供 Plr / FireR / RS / Players / RunS / workspace
-- 外部可选：c4log(msg) 打印；Toggles/Options 不依赖
--================================================================== C4 飞行控制（本地克隆 + Hit 贴附 + Detonate）
local C4FLY = {
    on = false, autoBoom = true,
    speed = 42, lift = 26, smooth = 8, turnSmooth = 2.5,
    radius = 3.5, camDist = 18, camHeight = 8, camAhead = 6,
    active = false, pending = false, frozen = false,
    part = nil, face = nil, smoothDir = nil, prevPos = nil,
    startedAt = 0, bypass = false,
    camType = nil, camSubject = nil, walkSpeed = nil, jumpH = nil, jumpT = 0,
    controls = nil, enemy = { list = {}, at = 0 },
}
local C4_INPUT = { up = 0, down = 0 }

local function c4Flat(v) return Vector3.new(v.X, 0, v.Z) end

local function c4Stop(keepPart)
    if not C4FLY.active then return end
    C4FLY.active = false
    local cam = workspace.CurrentCamera
    if cam then
        if C4FLY.camType then cam.CameraType = C4FLY.camType end
        if C4FLY.camSubject then cam.CameraSubject = C4FLY.camSubject end
    end
    local ch = Plr.Character
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    if hum then
        if C4FLY.walkSpeed then hum.WalkSpeed = C4FLY.walkSpeed end
        if C4FLY.jumpH then hum.JumpHeight = C4FLY.jumpH end
    end
    C4FLY.controls = nil
    C4FLY.jumpT = 0
    C4FLY.camType = nil
    C4FLY.camSubject = nil
    if not keepPart and C4FLY.part then C4FLY.part:Destroy() end
    C4FLY.part = nil
end

local function c4DistSeg(pt, a, b)
    local ab = b - a
    local den = ab:Dot(ab)
    if den < 1e-6 then return (pt - a).Magnitude end
    local t = math.clamp((pt - a):Dot(ab) / den, 0, 1)
    return (pt - (a + ab * t)).Magnitude
end

local C4_CHECK_PARTS = { "Head", "HumanoidRootPart", "UpperTorso", "Torso", "LeftFoot", "RightFoot" }
local function c4RefreshEnemies()
    if tick() - C4FLY.enemy.at < 0.25 then return end
    C4FLY.enemy.at = tick()
    local out = {}
    local myChar = Plr.Character
    local myHum = myChar and myChar:FindFirstChildOfClass("Humanoid")
    local myName, myDisp = Plr.Name, Plr.DisplayName
    pcall(function()
        for _, h in ipairs(workspace:GetDescendants()) do
            if h:IsA("Humanoid") and h.Health > 0 and h ~= myHum then
                local model = h.Parent
                if model and model ~= myChar and model.Name ~= myName and model.Name ~= myDisp
                    and Players:GetPlayerFromCharacter(model) ~= Plr then
                    local pts = {}
                    for _, n in ipairs(C4_CHECK_PARTS) do
                        local pt = model:FindFirstChild(n)
                        if pt and pt:IsA("BasePart") then pts[#pts + 1] = pt end
                    end
                    if #pts > 0 then
                        local rad = 2
                        pcall(function() rad = math.clamp(model:GetExtentsSize().Magnitude * 0.3, 1.5, 8) end)
                        out[#out + 1] = { pts = pts, rad = rad }
                    end
                end
            end
        end
    end)
    C4FLY.enemy.list = out
end

local function c4Nearest(fromPos, toPos, base)
    local best, bestD = nil, base
    for _, e in ipairs(C4FLY.enemy.list) do
        for _, pt in ipairs(e.pts) do
            if pt.Parent then
                local d = c4DistSeg(pt.Position, fromPos, toPos) - e.rad
                if d < bestD then bestD, best = d, pt end
            end
        end
    end
    return best, bestD
end

local function c4Start(data)
    if C4FLY.active then c4Stop() end
    if type(data) ~= "table" then return end
    local origin, dir = data.origin, data.direction
    if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" then return end
    dir = c4Flat(dir)
    if dir.Magnitude < 0.01 then dir = Vector3.new(0, 0, -1) end
    dir = dir.Unit
    local tpl = RS:FindFirstChild("Models")
    tpl = tpl and tpl:FindFirstChild("Bullets")
    tpl = tpl and tpl:FindFirstChild("C4")
    if not tpl then c4log("c4fly: 找不到 C4 模板"); return end
    local part = tpl:Clone()
    part.Name = "C4_Fly"
    part.Anchored = true
    part.CanCollide = false
    part.CanQuery = false
    part.CanTouch = false
    part.Transparency = 0
    local pos = origin + dir * 3
    part.CFrame = CFrame.lookAt(pos, pos + dir)
    part.Parent = workspace
    C4FLY.part = part
    C4FLY.face = dir
    C4FLY.smoothDir = Vector3.zero
    C4FLY.prevPos = pos
    C4FLY.active = true
    C4FLY.pending = false
    C4FLY.startedAt = tick()
    local cam = workspace.CurrentCamera
    if cam then
        C4FLY.camType = cam.CameraType
        C4FLY.camSubject = cam.CameraSubject
        cam.CameraType = Enum.CameraType.Scriptable
    end
    local ch = Plr.Character
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    if hum then
        C4FLY.walkSpeed = hum.WalkSpeed
        C4FLY.jumpH = hum.JumpHeight
        hum.WalkSpeed = 0
        hum.JumpHeight = 0
    end
    pcall(function()
        local pm = Plr.PlayerScripts:FindFirstChild("PlayerModule")
        if pm then C4FLY.controls = require(pm):GetControls() end
    end)
    c4log("c4fly: 进入飞行")
end

local function c4Finish(plant, attachPart)
    if not C4FLY.active then return end
    local part = C4FLY.part
    local pos = part and part.Position or Vector3.zero
    local hit, normal, hitPos
    if attachPart and attachPart.Parent then
        hit, normal, hitPos = attachPart, Vector3.new(0, 1, 0), attachPart.Position
    else
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        local ex = { part }
        for _, pl in ipairs(Players:GetPlayers()) do
            if pl.Character then ex[#ex + 1] = pl.Character end
        end
        params.FilterDescendantsInstances = ex
        local res = workspace:Raycast(pos, Vector3.new(0, -500, 0), params)
        hit = res and res.Instance or workspace.Terrain
        normal = res and res.Normal or Vector3.new(0, 1, 0)
        hitPos = res and res.Position or pos
    end
    c4Stop(true)
    if part then part:Destroy() end
    if plant then
        C4FLY.bypass = true
        pcall(function()
            FireR:FireServer("C4", "Hit", {
                hit = hit, normal = normal, position = hitPos,
                velocity = Vector3.zero, bullet_cframe = CFrame.new(hitPos),
            })
        end)
        C4FLY.bypass = false
        c4log("c4fly: 投放 " .. tostring(hit and hit.Name))
    end
end

local function c4FinishBoom(attachPart)
    if not C4FLY.active then return end
    c4Finish(true, attachPart)
    task.delay(0.25, function()
        C4FLY.bypass = true
        pcall(function() FireR:FireServer("C4", "Detonate") end)
        C4FLY.bypass = false
        c4log("c4fly: 引爆")
    end)
end

-- 拦截 C4 报文（链在已有 hook 外层）
pcall(function()
    local oldNC
    oldNC = hookmetamethod(game, "__namecall", function(self, ...)
        local m = getnamecallmethod()
        if C4FLY.on and self == FireR and m == "FireServer" and not C4FLY.bypass then
            local a = table.pack(...)
            local t1 = a[1]
            local isC4 = t1 == "C4" or (typeof(t1) == "Instance" and t1.Name == "C4")
            if isC4 then
                local act = a[2]
                if act == "Throw" then
                    C4FLY.pending = true
                    task.delay(1, function() C4FLY.pending = false end)
                    task.defer(function()
                        task.wait(0.05)
                        pcall(c4Start, a[3])
                    end)
                    return
                elseif act == "Hit" then
                    if C4FLY.active or C4FLY.pending then return end
                elseif act == "Detonate" then
                    if C4FLY.active then
                        c4FinishBoom()
                        return
                    end
                end
            end
        end
        return oldNC(self, ...)
    end)
end)

-- 跳跃键 = 上升
pcall(function()
    game:GetService("UserInputService").JumpRequest:Connect(function()
        if C4FLY.active then C4FLY.jumpT = tick() + 0.12 end
    end)
end)

-- 每帧驱动
RunS.RenderStepped:Connect(function(dt)
    if not VIEW then return end
    if not C4FLY.active or not C4FLY.part or not C4FLY.part.Parent then return end
    local step = math.min(dt, 0.1)
    local part = C4FLY.part
    local cam = workspace.CurrentCamera
    local mv = Vector3.zero
    if C4FLY.controls then
        local ok, v = pcall(function() return C4FLY.controls:GetMoveVector() end)
        if ok and typeof(v) == "Vector3" then mv = v end
    end
    local look = Vector3.new(cam.CFrame.LookVector.X, 0, cam.CFrame.LookVector.Z)
    if look.Magnitude > 0.01 then look = look.Unit else look = Vector3.new(0, 0, -1) end
    local rightV = Vector3.new(-look.Z, 0, look.X)
    local moveDir = look * (-mv.Z) + rightV * mv.X
    if moveDir.Magnitude > 1 then moveDir = moveDir.Unit end
    if moveDir.Magnitude < 0.15 then moveDir = Vector3.zero end
    C4FLY.smoothDir = C4FLY.smoothDir:Lerp(moveDir, math.clamp(C4FLY.smooth * step, 0, 1))
    moveDir = C4FLY.smoothDir
    local up = (C4_INPUT.up > 0 or tick() < C4FLY.jumpT) and 1 or 0
    local down = C4_INPUT.down or 0
    local delta = moveDir * (C4FLY.speed * step)
        + Vector3.new(0, (up - down) * C4FLY.lift * step, 0)
    if delta.Magnitude > 0.0001 then
        local params = RaycastParams.new()
        params.FilterType = Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances = { part, Plr.Character }
        local res = workspace:Spherecast(part.Position, 0.8, delta, params)
        if res then
            local travel = (res.Position - part.Position).Magnitude
            if travel > 0.05 then part.CFrame = part.CFrame + delta.Unit * (travel - 0.05) end
        else
            part.CFrame = part.CFrame + delta
        end
    end
    if moveDir.Magnitude > 0.2 then
        local desired = moveDir.Unit
        C4FLY.face = C4FLY.face:Lerp(desired, math.clamp(C4FLY.turnSmooth * step, 0, 1))
        if C4FLY.face.Magnitude > 0.01 then C4FLY.face = C4FLY.face.Unit end
    end
    local facing = C4FLY.face or look
    part.CFrame = CFrame.lookAt(part.Position, part.Position + facing)
    if cam then
        cam.CFrame = CFrame.lookAt(
            part.Position - facing * C4FLY.camDist + Vector3.new(0, C4FLY.camHeight, 0),
            part.Position + facing * C4FLY.camAhead)
    end
    if C4FLY.autoBoom and tick() - C4FLY.startedAt > 0.2 then
        c4RefreshEnemies()
        local tgt, d = c4Nearest(C4FLY.prevPos or part.Position, part.Position, C4FLY.radius)
        C4FLY.prevPos = part.Position
        if tgt then
            c4log(string.format("c4fly: 贴附 %.1f -> %s", d, tostring(tgt.Name)))
            c4FinishBoom(tgt)
        end
    end
end)



--==================== 手机 UI ====================
local pg = Plr:WaitForChild("PlayerGui")
local gui = Instance.new("ScreenGui")
gui.Name = "C4FlyCore"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.IgnoreGuiInset = true
gui.Parent = pg

local function corner(p, r)
    local c = Instance.new("UICorner"); c.CornerRadius = UDim.new(0, r or 10); c.Parent = p; return c
end

local function mkBtn(text, size, pos, color, onDown, onUp)
    local b = Instance.new("TextButton")
    b.Size, b.Position = size, pos
    b.BackgroundColor3 = color or Color3.fromRGB(40, 44, 56)
    b.BackgroundTransparency = 0.1
    b.Text, b.TextSize = text, 18
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.SourceSansBold
    b.BorderSizePixel = 0
    b.ZIndex = 60
    b.Parent = gui
    corner(b, 10)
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

local OW = 108
mkBtn("下降", UDim2.new(0, OW, 0, 46), UDim2.new(1, -124, 1, -180), Color3.fromRGB(40, 120, 190),
    function() C4_INPUT.down = 1 end, function() C4_INPUT.down = 0 end)

local boomBtn = mkBtn("碰人自爆：开", UDim2.new(0, OW, 0, 46), UDim2.new(1, -124, 1, -240), Color3.fromRGB(160, 90, 40),
    function()
        C4FLY.autoBoom = not C4FLY.autoBoom
        boomBtn.Text = C4FLY.autoBoom and "碰人自爆：开" or "碰人自爆：关"
    end)

local spdBtn = mkBtn("速度：42", UDim2.new(0, OW, 0, 46), UDim2.new(1, -124, 1, -300), Color3.fromRGB(60, 70, 100),
    function()
        local list = { 30, 42, 60, 80 }
        local cur = C4FLY.speed
        local idx = 1
        for i, v in ipairs(list) do if v == cur then idx = i break end end
        idx = idx % #list + 1
        C4FLY.speed = list[idx]
        spdBtn.Text = "速度：" .. list[idx]
    end)

mkBtn("投放+引爆", UDim2.new(0, OW, 0, 46), UDim2.new(1, -124, 1, -120), Color3.fromRGB(190, 50, 50),
    function() c4FinishBoom() end)

local tip = Instance.new("TextLabel")
tip.Size = UDim2.new(0, 330, 0, 24)
tip.Position = UDim2.new(0, 12, 0, 96)
tip.BackgroundTransparency = 0.35
tip.BackgroundColor3 = Color3.new(0, 0, 0)
tip.TextColor3 = Color3.fromRGB(120, 230, 160)
tip.TextSize = 15
tip.Font = Enum.Font.SourceSansBold
tip.TextXAlignment = Enum.TextXAlignment.Left
tip.Text = " C4Fly：扔一颗 C4 进入飞行"
tip.ZIndex = 60
tip.Parent = gui
corner(tip, 6)

RunS.Heartbeat:Connect(function()
    if C4FLY.active and C4FLY.part then
        local p = C4FLY.part.Position
        tip.Text = string.format(" 飞行中 %.0f, %.0f, %.0f", p.X, p.Y, p.Z)
    else
        tip.Text = " C4Fly：扔一颗 C4 进入飞行"
    end
end)

getgenv().C4FlyCore_Off = function()
    pcall(c4Stop)
    pcall(function() gui:Destroy() end)
    getgenv().C4FlyCore_Off = nil
end

c4log("已加载 · 扔一颗 C4 起飞")
