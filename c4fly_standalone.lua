--[[ 飞机 C4 —— 独立脚本（Linoria 菜单）
     核心逻辑与已验证可用的 c4fly_standalone.lua 完全一致
     按键：RightShift 开菜单
]]

--==================== UI 库 ====================
local SOURCES = {
    'https://fastly.jsdelivr.net/gh/mstudio45/LinoriaLib@main/',
    'https://cdn.jsdelivr.net/gh/mstudio45/LinoriaLib@main/',
    'https://raw.githubusercontent.com/mstudio45/LinoriaLib/main/',
    'https://ghproxy.net/https://raw.githubusercontent.com/mstudio45/LinoriaLib/main/',
}

local function cacheName(path)
    return 'jetc4_lib_' .. path:gsub('[/%.]', '_') .. '.lua'
end

local function fetchLua(path)
    local cname = cacheName(path)
    local okc, cached = pcall(readfile, cname)
    if okc and type(cached) == 'string' and #cached > 1000 then return cached end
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

local Library = loadstring(fetchLua('Library.lua'))()
local Options, Toggles = Library.Options, Library.Toggles

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local LP = Players.LocalPlayer
local FC = { on = true, yaw = 0, pitch = 0, dragging = false, id = nil, lastX = 0, lastY = 0 }
local REMOTE = ReplicatedStorage.Remotes.Fire
local TEMPLATE = ReplicatedStorage.Models.Bullets.C4

local CONFIG = {
    mode = 'Jet',
    yawFix = 0,
    mount = 'Dildo',
    jetScale = 6,
    rollAmt = 0.45,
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
    on = false,
    jetModel = nil,
    roll = 0,
    active = false,
    jetModel = nil,
    roll = 0,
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
    if state.jetModel then pcall(function() state.jetModel:Destroy() end) state.jetModel = nil end
    state.droneRotors = nil
    if not keepPart and state.part then state.part:Destroy() end
    state.part = nil
    state.roll = 0
    if FC then FC.yaw, FC.pitch = 0, 0 end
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

--==================== 在线无人机模型（Roblox 资产）====================
local DRONE_ASSET = "124994246147928"

local function loadDroneModel()
    local m = nil
    local tried = {}

    -- 1) game:GetObjects（访问它本身就会抛错，必须整体 pcall）
    if not m then
        local ok, objs = pcall(function() return game:GetObjects("rbxassetid://" .. DRONE_ASSET) end)
        if ok and type(objs) == "table" and objs[1] then
            m = objs[1]
            dlog2("GetObjects 成功")
        else
            tried[#tried + 1] = "GetObjects:" .. tostring(objs)
        end
    end

    -- 2) InsertService:LoadLocalAsset
    if not m then
        local IS = game:GetService("InsertService")
        local ok, res = pcall(function() return IS:LoadLocalAsset("rbxassetid://" .. DRONE_ASSET) end)
        if ok and res then
            m = res
            dlog2("LoadLocalAsset 成功")
        else
            tried[#tried + 1] = "LoadLocalAsset:" .. tostring(res)
        end
    end

    -- 3) InsertService:LoadAsset
    if not m then
        local IS = game:GetService("InsertService")
        local ok, res = pcall(function() return IS:LoadAsset(tonumber(DRONE_ASSET)) end)
        if ok and res then
            m = res
            dlog2("LoadAsset 成功")
        else
            tried[#tried + 1] = "LoadAsset:" .. tostring(res)
        end
    end

    if not m then
        dlog2("三种方式都失败: " .. table.concat(tried, " | "))
        return nil
    end

    if not m:IsA("Model") then
        local wrap = Instance.new("Model")
        m.Parent = wrap
        m = wrap
    end

    -- 全部锚定 + 关碰撞，避免掉落散开
    for _, d in ipairs(m:GetDescendants()) do
        if d:IsA("BasePart") then
            d.Anchored = true
            d.CanCollide = false
            d.CanQuery = false
            d.CanTouch = false
            d.Massless = true
        end
    end
    dlog2("在线无人机已加载，部件数 " .. #m:GetDescendants())
    return m
end

--==================== 自建无人机模型 ====================
--==================== 独立恶搞飞行器 ====================
local function buildDildo(scale)
    local k = math.clamp((scale or 6) / 6, 0.4, 6)
    local model = Instance.new("Model")
    model.Name = "DildoFly"

    local C_HEAD  = Color3.fromRGB(255, 118, 168)   -- 头部：粉
    local C_SKIN  = Color3.fromRGB(62, 42, 34)      -- 身体：棕黑
    local C_SKIN2 = Color3.fromRGB(48, 32, 26)      -- 蛋/鳍：更深棕黑
    local C_GLOW  = Color3.fromRGB(255, 120, 160)

    -- 注意：前进方向是 -Z，所以长轴必须沿 Z
    local function mk(size, color, pos, shape, rotY, material, transparency)
        local pr = Instance.new("Part")
        pr.Size = size * k
        pr.Color = color
        pr.Material = material or Enum.Material.SmoothPlastic
        pr.Transparency = transparency or 0
        pr.Anchored = true
        pr.CanCollide = false
        pr.CanQuery = false
        pr.CanTouch = false
        pr.TopSurface = Enum.SurfaceType.Smooth
        pr.BottomSurface = Enum.SurfaceType.Smooth
        if shape then pr.Shape = shape end
        local cf = CFrame.new(pos * k)
        if rotY then cf = cf * CFrame.Angles(0, math.rad(rotY), 0) end
        pr.CFrame = cf
        pr.Parent = model
        return pr
    end

    -- 主体（圆柱，长轴转到 Z）
    mk(Vector3.new(0.54, 0.54, 2.6), C_SKIN, Vector3.new(0, 0, 0), Enum.PartType.Block)

    -- 头部（球，前端 -Z）粉色
    mk(Vector3.new(0.74, 0.74, 0.74), C_HEAD, Vector3.new(0, 0, -1.30), Enum.PartType.Ball)

    -- 两颗蛋（后端 +Z，左右分开并略向下）
    mk(Vector3.new(0.86, 0.86, 0.86), C_SKIN2, Vector3.new(0.34, -0.10, 1.38), Enum.PartType.Ball)
    mk(Vector3.new(0.86, 0.86, 0.86), C_SKIN2, Vector3.new(-0.34, -0.10, 1.38), Enum.PartType.Ball)

    -- 尾鳍（小）
    mk(Vector3.new(0.42, 0.05, 0.45), C_SKIN2, Vector3.new(0.38, 0, 0.55))
    mk(Vector3.new(0.42, 0.05, 0.45), C_SKIN2, Vector3.new(-0.38, 0, 0.55))

    -- 尾部推进口（发光）
    mk(Vector3.new(0.24, 0.24, 0.08), C_GLOW, Vector3.new(0, 0, 1.28), Enum.PartType.Block, nil, Enum.Material.Neon)

    return model
end

local function buildDrone(scale)
    local k = math.clamp((scale or 6) / 6, 0.4, 6)
    local model = Instance.new("Model")
    model.Name = "FPVDrone"

    local function part(size, color, pos, rotY, shape, transparency, material)
        local pr = Instance.new("Part")
        pr.Size = size * k
        pr.Color = color
        pr.Material = material or Enum.Material.SmoothPlastic
        pr.Anchored = true
        pr.CanCollide = false
        pr.CanQuery = false
        pr.CanTouch = false
        pr.Transparency = transparency or 0
        pr.TopSurface = Enum.SurfaceType.Smooth
        pr.BottomSurface = Enum.SurfaceType.Smooth
        if shape then pr.Shape = shape end
        pr.CFrame = CFrame.new(pos * k) * CFrame.Angles(0, math.rad(rotY or 0), 0)
        pr.Parent = model
        return pr
    end

    local C_CARBON = Color3.fromRGB(28, 30, 34)
    local C_MIL    = Color3.fromRGB(92, 96, 76)
    local C_MIL2   = Color3.fromRGB(70, 76, 58)
    local C_PROP   = Color3.fromRGB(0, 210, 255)
    local C_RED    = Color3.fromRGB(190, 40, 40)
    local C_BOMB   = Color3.fromRGB(78, 82, 70)
    local C_CAM    = Color3.fromRGB(18, 18, 22)

    -- 机身
    part(Vector3.new(1.5, 0.26, 0.72), C_CARBON, Vector3.new(0, 0, 0))
    -- 顶盖军绿
    part(Vector3.new(1.0, 0.16, 0.55), C_MIL, Vector3.new(-0.1, 0.2, 0))
    -- 侧面红色警示条
    part(Vector3.new(0.5, 0.1, 0.74), C_RED, Vector3.new(0.45, 0.02, 0))
    -- 机身编号板（军绿深）
    part(Vector3.new(0.35, 0.06, 0.3), C_MIL2, Vector3.new(-0.55, 0.3, 0))

    -- FPV 摄像头（前倾）
    do
        local camP = Instance.new("Part")
        camP.Size = Vector3.new(0.34, 0.3, 0.3) * k
        camP.Color = C_CAM
        camP.Material = Enum.Material.Metal
        camP.Anchored = true
        camP.CanCollide = false
        camP.CanQuery = false
        camP.CFrame = CFrame.new(Vector3.new(0.72, 0.22, 0) * k) * CFrame.Angles(0, 0, math.rad(-25))
        camP.Parent = model
        -- 遮光罩
        local hood = Instance.new("Part")
        hood.Size = Vector3.new(0.1, 0.34, 0.36) * k
        hood.Color = C_CARBON
        hood.Anchored = true
        hood.CanCollide = false
        hood.CanQuery = false
        hood.CFrame = camP.CFrame * CFrame.new(0.16, 0.02, 0)
        hood.Parent = model
    end
    -- 镜片
    part(Vector3.new(0.16, 0.16, 0.05), C_PROP, Vector3.new(0.88, 0.28, 0), 0, nil, 0, Enum.Material.Neon)

    -- 电池
    part(Vector3.new(0.8, 0.22, 0.5), Color3.fromRGB(40, 44, 52), Vector3.new(-0.35, 0.32, 0))

    -- 后天线
    do
        local ant = Instance.new("Part")
        ant.Size = Vector3.new(0.05, 0.62, 0.05) * k
        ant.Color = Color3.fromRGB(20, 20, 24)
        ant.Anchored = true
        ant.CanCollide = false
        ant.CanQuery = false
        ant.CFrame = CFrame.new(Vector3.new(-0.8, 0.5, 0) * k) * CFrame.Angles(0, 0, math.rad(30))
        ant.Parent = model
        part(Vector3.new(0.1, 0.1, 0.1), C_PROP, Vector3.new(-1.06, 0.78, 0), 0, Enum.PartType.Ball, 0, Enum.Material.Neon)
    end

    -- 航灯：前红后绿
    part(Vector3.new(0.1, 0.1, 0.1), Color3.fromRGB(255, 60, 60), Vector3.new(0.78, -0.02, 0.36), 0, Enum.PartType.Ball, 0, Enum.Material.Neon)
    part(Vector3.new(0.1, 0.1, 0.1), Color3.fromRGB(60, 255, 120), Vector3.new(-0.78, -0.02, 0.36), 0, Enum.PartType.Ball, 0, Enum.Material.Neon)

    -- 机臂 + 电机 + 桨盘
    local rotors = {}
    local arms = {
        { Vector3.new(1, 0, 1), 45, 1 },
        { Vector3.new(-1, 0, 1), -45, -1 },
        { Vector3.new(1, 0, -1), -45, -1 },
        { Vector3.new(-1, 0, -1), 45, 1 },
    }
    for _, a in ipairs(arms) do
        local dirV, rotY, spin = a[1], a[2], a[3]
        -- 机臂（碳纤维）
        local arm = Instance.new("Part")
        arm.Size = Vector3.new(1.35, 0.09, 0.13) * k
        arm.Color = C_CARBON
        arm.Anchored = true
        arm.CanCollide = false
        arm.CanQuery = false
        arm.CFrame = CFrame.new(dirV * 0.75 * k) * CFrame.Angles(0, math.rad(rotY), 0)
        arm.Parent = model
        -- 机臂红条纹
        local stripe = Instance.new("Part")
        stripe.Size = Vector3.new(0.18, 0.1, 0.14) * k
        stripe.Color = C_RED
        stripe.Anchored = true
        stripe.CanCollide = false
        stripe.CanQuery = false
        stripe.CFrame = CFrame.new(dirV * 0.95 * k) * CFrame.Angles(0, math.rad(rotY), 0)
        stripe.Parent = model
        -- 电机
        local motor = Instance.new("Part")
        motor.Size = Vector3.new(0.26, 0.28, 0.26) * k
        motor.Shape = Enum.PartType.Cylinder
        motor.Color = C_MIL
        motor.Material = Enum.Material.Metal
        motor.Anchored = true
        motor.CanCollide = false
        motor.CanQuery = false
        motor.CFrame = CFrame.new(dirV * 1.35 * k) * CFrame.Angles(0, 0, math.rad(90))
        motor.Parent = model
        -- 桨盘（深灰半透明，只做残影）
        local prop = Instance.new("Part")
        prop.Size = Vector3.new(0.05, 1.55, 1.55) * k
        prop.Shape = Enum.PartType.Cylinder
        prop.Color = Color3.fromRGB(58, 62, 68)
        prop.Material = Enum.Material.SmoothPlastic
        prop.Transparency = 0.82
        prop.Anchored = true
        prop.CanCollide = false
        prop.CanQuery = false
        prop.CanTouch = false
        prop.CFrame = CFrame.new(dirV * 1.35 * k + Vector3.new(0, 0.2, 0))
        prop.Parent = model

        -- 桨叶：细长深灰，两片对置（会一起转）
        local blades = {}
        for _, ang in ipairs({ 0, 180 }) do
            local blade = Instance.new("Part")
            blade.Size = Vector3.new(0.028, 0.075, 1.45) * k
            blade.Color = Color3.fromRGB(38, 40, 44)
            blade.Material = Enum.Material.SmoothPlastic
            blade.Transparency = 0.15
            blade.Anchored = true
            blade.CanCollide = false
            blade.CanQuery = false
            blade.CanTouch = false
            blade.CFrame = CFrame.new(dirV * 1.35 * k + Vector3.new(0, 0.2, 0)) * CFrame.Angles(0, math.rad(ang), 0)
            blade.Parent = model
            blades[#blades + 1] = blade
        end

        rotors[#rotors + 1] = {
            parts = { prop, blades[1], blades[2] },
            blades = true,
            offset = dirV * 1.35 + Vector3.new(0, 0.2, 0),
            spin = spin,
        }
    end

    -- 起落架
    part(Vector3.new(0.9, 0.06, 0.06), C_CARBON, Vector3.new(0, -0.34, 0.28))
    part(Vector3.new(0.9, 0.06, 0.06), C_CARBON, Vector3.new(0, -0.34, -0.28))

    --==================== 机腹挂载 ====================
    do
        -- 挂架
        part(Vector3.new(0.12, 0.16, 0.12), C_CARBON, Vector3.new(0.28, -0.18, 0))
        part(Vector3.new(0.12, 0.16, 0.12), C_CARBON, Vector3.new(-0.28, -0.18, 0))

        if CONFIG.mount == 'Bomb' then
            -- 弹体
            local body = Instance.new("Part")
            body.Size = Vector3.new(1.25, 0.42, 0.42) * k
            body.Shape = Enum.PartType.Cylinder
            body.Color = C_BOMB
            body.Material = Enum.Material.Metal
            body.Anchored = true
            body.CanCollide = false
            body.CanQuery = false
            body.CFrame = CFrame.new(Vector3.new(0.05, -0.36, 0) * k) * CFrame.Angles(0, 0, math.rad(90))
            body.Parent = model
            -- 弹头
            local nose = Instance.new("Part")
            nose.Size = Vector3.new(0.34, 0.34, 0.34) * k
            nose.Shape = Enum.PartType.Ball
            nose.Color = C_RED
            nose.Anchored = true
            nose.CanCollide = false
            nose.CanQuery = false
            nose.CFrame = CFrame.new(Vector3.new(0.72, -0.36, 0) * k)
            nose.Parent = model
            -- 尾翼
            for _, r in ipairs({ 0, 90, 180, 270 }) do
                local fin = Instance.new("Part")
                fin.Size = Vector3.new(0.3, 0.26, 0.03) * k
                fin.Color = C_BOMB
                fin.Material = Enum.Material.Metal
                fin.Anchored = true
                fin.CanCollide = false
                fin.CanQuery = false
                fin.CFrame = CFrame.new(Vector3.new(-0.5, -0.36, 0) * k) * CFrame.Angles(math.rad(r), 0, 0)
                fin.Parent = model
            end
            -- 引信
            local fuse = Instance.new("Part")
            fuse.Size = Vector3.new(0.12, 0.14, 0.12) * k
            fuse.Color = C_RED
            fuse.Material = Enum.Material.Neon
            fuse.Anchored = true
            fuse.CanCollide = false
            fuse.CanQuery = false
            fuse.CFrame = CFrame.new(Vector3.new(0.72, -0.18, 0) * k)
            fuse.Parent = model
        else
            -- 恶搞挂载
            local C_PINK = Color3.fromRGB(255, 118, 168)
            local C_DARK = Color3.fromRGB(62, 42, 34)
            local C_DARK2 = Color3.fromRGB(48, 32, 26)
            local baseY = -0.42

            -- 主体（圆柱，沿 X 轴）
            local shaft = Instance.new("Part")
            shaft.Size = Vector3.new(0.82, 0.28, 0.28) * k
            shaft.Shape = Enum.PartType.Cylinder
            shaft.Color = C_DARK
            shaft.Material = Enum.Material.SmoothPlastic
            shaft.Anchored = true
            shaft.CanCollide = false
            shaft.CanQuery = false
            shaft.CFrame = CFrame.new(Vector3.new(0.0, baseY, 0) * k)
            shaft.Parent = model

            -- 头部（球，稍大）
            local head = Instance.new("Part")
            head.Size = Vector3.new(0.36, 0.36, 0.36) * k
            head.Shape = Enum.PartType.Ball
            head.Color = C_PINK
            head.Material = Enum.Material.SmoothPlastic
            head.Anchored = true
            head.CanCollide = false
            head.CanQuery = false
            head.CFrame = CFrame.new(Vector3.new(0.48, baseY, 0) * k)
            head.Parent = model

            -- 两个蛋（球，在尾部）
            for _, off in ipairs({ 0.17, -0.17 }) do
                local ball = Instance.new("Part")
                ball.Size = Vector3.new(0.44, 0.44, 0.44) * k
                ball.Shape = Enum.PartType.Ball
                ball.Color = C_DARK2
                ball.Material = Enum.Material.SmoothPlastic
                ball.Anchored = true
                ball.CanCollide = false
                ball.CanQuery = false
                ball.CFrame = CFrame.new(Vector3.new(-0.44, baseY - 0.04, off * 1.5) * k)
                ball.Parent = model
            end
        end
    end

    return model, rotors
end

local function startControl(data)
    dlog2("startControl 进入 mode=" .. tostring(CONFIG.mode) .. " data=" .. tostring(data))
    if state.active then stopControl() end
    if type(data) ~= "table" then return end
    local origin, dir = data.origin, data.direction
    if typeof(origin) ~= "Vector3" or typeof(dir) ~= "Vector3" then return end
    dir = flat(dir)
    if dir.Magnitude < 0.01 then dir = Vector3.new(0, 0, -1) end
    dir = dir.Unit
    local part, pos
    pos = origin + dir * 3
    if CONFIG.mode == 'Dildo' then
        part = Instance.new("Part")
        part.Name = "Dildo_Fly"
        part.Size = Vector3.new(4, 2, 6)
        part.Transparency = 1
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CFrame = CFrame.lookAt(pos, pos + dir)
        part.Parent = Workspace
        local m = buildDildo(CONFIG.jetScale)
        state.yawFixCF = CFrame.Angles(0, math.rad(CONFIG.yawFix or 0), 0)
        m:PivotTo(part.CFrame * state.yawFixCF)
        m.Parent = Workspace
        state.jetModel = m
        state.droneRotors = nil
        dlog2("恶搞飞行器已生成")
    elseif CONFIG.mode == 'Drone' then
        part = Instance.new("Part")
        part.Name = "Drone_Fly"
        part.Size = Vector3.new(4, 2, 6)
        part.Transparency = 1
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CFrame = CFrame.lookAt(pos, pos + dir)
        part.Parent = Workspace
        local droneModel = loadDroneModel()
        if droneModel then
            -- 缩放到目标尺寸
            pcall(function()
                local _, bb = droneModel:GetBoundingBox()
                local cur = 1
                pcall(function() cur = droneModel:GetScale() end)
                local k = CONFIG.jetScale / math.max(bb.Magnitude, 0.5)
                droneModel:ScaleTo(math.clamp(cur * k, 0.02, 3))
            end)
            state.yawFixCF = CFrame.Angles(0, math.rad(90), 0)
            droneModel:PivotTo(part.CFrame * state.yawFixCF)
            droneModel.Parent = Workspace
            state.jetModel = droneModel
            state.droneRotors = nil
            dlog2("使用在线无人机模型（已转90度）")
        else
            local built, rotors = buildDrone(CONFIG.jetScale)
            state.yawFixCF = CFrame.Angles(0, math.rad(90), 0)
            built:PivotTo(part.CFrame * state.yawFixCF)
            built.Parent = Workspace
            state.jetModel = built
            state.droneRotors = rotors
            dlog2("拼装版 FPV（已转90度）")
        end
    elseif CONFIG.mode == 'Jet' then
        part = Instance.new("Part")
        part.Name = "Jet_Fly"
        part.Size = Vector3.new(4, 2, 6)
        part.Transparency = 1
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.CFrame = CFrame.lookAt(pos, pos + dir)
        part.Parent = Workspace

        local jetTpl
        pcall(function()
            local RSv = game:GetService("ReplicatedStorage")
            local m = RSv:FindFirstChild("Modules")
            m = m and m:FindFirstChild("Fx")
            m = m and m:FindFirstChild("Weapons")
            m = m and m:FindFirstChild("Tools")
            m = m and m:FindFirstChild("Airstrike")
            m = m and m:FindFirstChild("Assets")
            jetTpl = m and m:FindFirstChild("Jet")
        end)
        if jetTpl then
            local jet = jetTpl:Clone()
            pcall(function()
                local _, bb = jet:GetBoundingBox()
                local cur = 1
                pcall(function() cur = jet:GetScale() end)
                local k = CONFIG.jetScale / math.max(bb.Magnitude, 0.5)
                jet:ScaleTo(math.clamp(cur * k, 0.02, 3))
            end)
            jet.Name = "JetVisual"
            jet:PivotTo(part.CFrame)
            jet.Parent = Workspace
            state.jetModel = jet
        else
            part.Transparency = 0
            part.Color = Color3.fromRGB(90, 160, 220)
        end
    else
        part = TEMPLATE:Clone()
        part.Name = "C4_Fly"
        part.Anchored = true
        part.CanCollide = false
        part.CanQuery = false
        part.CanTouch = false
        part.Transparency = 0
        part.CFrame = CFrame.lookAt(pos, pos + dir)
        part.Parent = Workspace
    end
    state.part = part
    state.yaw = math.atan2(-dir.X, -dir.Z)
    state.face = dir
    state.smoothDir = Vector3.zero
    state.active = true
    state.pending = false
    state.startedAt = tick()
    FC.yaw, FC.pitch = 0, 0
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
    if state.on and self == REMOTE and method == "FireServer" and not state.bypass then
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
                    local ok, err = pcall(startControl, data)
                    if not ok then
                        dlog2("startControl 报错: " .. tostring(err))
                    end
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

--==================== 自由视角（拖屏幕右侧环绕模型）====================
local UISv = game:GetService("UserInputService")

UISv.InputBegan:Connect(function(input)
    if not FC.on or not state.active then return end
    if input.UserInputType ~= Enum.UserInputType.Touch then return end
    local cam0 = workspace.CurrentCamera
    local vp = cam0 and cam0.ViewportSize
    if not vp then return end
    if input.Position.X > vp.X * 0.60 then
        FC.dragging = true
        FC.id = input
        FC.lastX, FC.lastY = input.Position.X, input.Position.Y
    end
end)

UISv.InputChanged:Connect(function(input)
    if not FC.dragging or input ~= FC.id then return end
    local dx = input.Position.X - FC.lastX
    local dy = input.Position.Y - FC.lastY
    FC.lastX, FC.lastY = input.Position.X, input.Position.Y
    FC.yaw = FC.yaw - dx * 0.5
    FC.pitch = math.clamp(FC.pitch + dy * 0.35, -70, 75)
end)

UISv.InputEnded:Connect(function(input)
    if input == FC.id then
        FC.dragging = false
        FC.id = nil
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
    -- 转向侧倾
    local mvx = 0
    if state.controls then
        local okv, vv = pcall(function() return state.controls:GetMoveVector() end)
        if okv and typeof(vv) == "Vector3" then mvx = vv.X end
    end
    local targetRoll = -(mvx * CONFIG.rollAmt)
    state.roll = (state.roll or 0) + (targetRoll - (state.roll or 0)) * math.clamp(6 * step, 0, 1)
    local flyCF = CFrame.lookAt(part.Position, part.Position + facing) * CFrame.Angles(0, 0, state.roll)
    part.CFrame = flyCF
    if state.jetModel then
        pcall(function()
            state.jetModel:PivotTo(flyCF * (state.yawFixCF or CFrame.identity))
        end)
    end
    if state.droneRotors then
        local ang = tick() * 40
        local base = flyCF
        for _, r in ipairs(state.droneRotors) do
            if r.parts then
                for _, pt in ipairs(r.parts) do
                    if pt.Parent then
                        pcall(function()
                            if pt.Shape == Enum.PartType.Cylinder then
                                pt.CFrame = base * CFrame.new(r.offset)
                                    * CFrame.Angles(0, ang * r.spin, 0)
                                    * CFrame.Angles(0, 0, math.rad(90))
                            else
                                local bladeAng = ang * 4 * r.spin
                                pt.CFrame = base * CFrame.new(r.offset)
                                    * CFrame.Angles(0, bladeAng, 0)
                            end
                        end)
                    end
                end
            elseif r.part then
                pcall(function()
                    r.part.CFrame = base * CFrame.new(r.offset)
                        * CFrame.Angles(0, ang * r.spin, 0)
                        * CFrame.Angles(0, 0, math.rad(90))
                end)
            end
        end
    end
    if cam then
        local pos = part.Position
        if FC.on and (FC.yaw ~= 0 or FC.pitch ~= 0) then
            local yawR = math.rad(FC.yaw)
            local pitchR = math.rad(FC.pitch)
            local baseCF = CFrame.lookAt(Vector3.zero, facing)
            local orbit = baseCF * CFrame.Angles(0, yawR, 0) * CFrame.Angles(pitchR, 0, 0)
            local camPos = pos - orbit.LookVector * CONFIG.cameraDistance
                + Vector3.new(0, CONFIG.cameraHeight, 0)
            cam.CFrame = CFrame.lookAt(camPos, pos)
        else
            cam.CFrame = CFrame.lookAt(
                pos - facing * CONFIG.cameraDistance + Vector3.new(0, CONFIG.cameraHeight, 0),
                pos + facing * CONFIG.cameraAhead)
        end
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


--==================== 屏幕升降按钮（Linoria 菜单无法按住）====================
local pg = LP:WaitForChild("PlayerGui")
local bgui = Instance.new("ScreenGui")
bgui.Name = "JetC4Buttons"
bgui.ResetOnSpawn = false
bgui.DisplayOrder = 999
bgui.IgnoreGuiInset = true
bgui.Parent = pg

local function mkHoldBtn(text, order, color)
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, 84, 0, 40)
    b.Position = UDim2.new(1, -94, 0, 120 + order * 46)
    b.BackgroundColor3 = color
    b.BackgroundTransparency = 0.12
    b.Text = text
    b.TextSize = 16
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.SourceSansBold
    b.BorderSizePixel = 0
    b.ZIndex = 60
    b.Parent = bgui
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 9)
    c.Parent = b
    b.InputBegan:Connect(function(i)
        local t = i.UserInputType
        if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then
            if text == "上升" then input.up = 1 else input.down = 1 end
        end
    end)
    b.InputEnded:Connect(function(i)
        local t = i.UserInputType
        if t == Enum.UserInputType.Touch or t == Enum.UserInputType.MouseButton1 then
            if text == "上升" then input.up = 0 else input.down = 0 end
        end
    end)
    return b
end

do
    local b = Instance.new("TextButton")
    b.Size = UDim2.new(0, 84, 0, 40)
    b.Position = UDim2.new(1, -94, 0, 120)
    b.BackgroundColor3 = Color3.fromRGB(170, 60, 60)
    b.BackgroundTransparency = 0.12
    b.Text = "投放+引爆"
    b.TextSize = 16
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.SourceSansBold
    b.BorderSizePixel = 0
    b.ZIndex = 60
    b.Parent = bgui
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 9)
    c.Parent = b
    b.MouseButton1Click:Connect(function()
        pcall(finishAndDetonate)
    end)
end
mkHoldBtn("上升", 1, Color3.fromRGB(42, 110, 180))
mkHoldBtn("下降", 2, Color3.fromRGB(42, 110, 180))

local tip = Instance.new("TextLabel")
tip.Size = UDim2.new(0, 300, 0, 22)
tip.Position = UDim2.new(0, 10, 0, 70)
tip.BackgroundTransparency = 0.4
tip.BackgroundColor3 = Color3.new(0, 0, 0)
tip.TextColor3 = Color3.fromRGB(190, 190, 190)
tip.TextSize = 14
tip.Font = Enum.Font.SourceSansBold
tip.TextXAlignment = Enum.TextXAlignment.Left
tip.Text = " Mr.p.goodguy--c4fly · RightShift 开菜单"
tip.ZIndex = 60
tip.Parent = bgui
local tc = Instance.new("UICorner")
tc.CornerRadius = UDim.new(0, 6)
tc.Parent = tip

RunService.Heartbeat:Connect(function()
    if state.active and state.part then
        local p = state.part.Position
        tip.Text = string.format(" 飞行中 %.0f, %.0f, %.0f", p.X, p.Y, p.Z)
        tip.TextColor3 = Color3.fromRGB(120, 230, 160)
    else
        tip.Text = " 飞机C4 就绪 · RightShift 开菜单"
        tip.TextColor3 = Color3.fromRGB(190, 190, 190)
    end
end)

--==================== 菜单 ====================
local Window = Library:CreateWindow({
    Title = 'Mr.p.goodguy--c4fly', Center = true, AutoShow = true, Resizable = true, TabPadding = 8,
})

local Tab = Window:AddTab('飞行')
local Box = Tab:AddLeftGroupbox('C4 → 飞机')
local Box2 = Tab:AddRightGroupbox('飞行与引爆')

Box:AddToggle('JC_On', { Text = '启用（扔出 C4 变飞机）', Default = false,
    Tooltip = '扔出 C4 后用摇杆飞行，跳跃键上升，靠近敌人自动贴附引爆',
    Callback = function(v) state.on = v; if not v then pcall(stopControl) end end })

Box:AddDropdown('JC_Mode', { Text = '飞行模型', Default = '飞机（Jet）',
    Values = { '飞机（Jet）', '无人机（自建）', '丁丁（恶搞）', '原版 C4' },
    Callback = function(v)
        if v == '原版 C4' then CONFIG.mode = 'C4'
        elseif v == '无人机（自建）' then CONFIG.mode = 'Drone'
        elseif v == '丁丁（恶搞）' then CONFIG.mode = 'Dildo'
        else CONFIG.mode = 'Jet' end
    end })

Box:AddSlider('JC_Scale', { Text = '飞机大小', Default = 6, Min = 2, Max = 40, Rounding = 0, Suffix = ' studs',
    Callback = function(v) CONFIG.jetScale = v end })

Box:AddDropdown('JC_Mount', { Text = '机腹挂载', Default = '恶搞造型',
    Values = { '恶搞造型', '炸弹' },
    Callback = function(v) CONFIG.mount = (v == '炸弹') and 'Bomb' or 'Dildo' end })

Box:AddSlider('JC_Roll', { Text = '转向侧倾', Default = 45, Min = 0, Max = 100, Rounding = 0, Suffix = '%',
    Callback = function(v) CONFIG.rollAmt = (v / 100) * 0.9 end })

Box2:AddToggle('JC_FreeCam', { Text = '自由视角（拖右侧屏幕环绕）', Default = true,
    Callback = function(v) FC.on = v end })

Box2:AddToggle('JC_Boom', { Text = '碰人自爆', Default = true,
    Callback = function(v) state.autoBoom = v end })

Box2:AddSlider('JC_Speed', { Text = '飞行速度', Default = 42, Min = 10, Max = 120, Rounding = 0,
    Callback = function(v) CONFIG.speed = v end })

Box2:AddSlider('JC_Lift', { Text = '升降速度', Default = 26, Min = 5, Max = 80, Rounding = 0,
    Callback = function(v) CONFIG.liftSpeed = v end })

Box2:AddSlider('JC_Radius', { Text = '贴附半径', Default = 3.5, Min = 1, Max = 12, Rounding = 1,
    Callback = function(v) CONFIG.collideRadius = v end })

Box2:AddButton('立即投放+引爆', function() finishAndDetonate() end)

local Info = Tab:AddLeftGroupbox('说明')
Info:AddLabel('摇杆：前后左右 · 跳跃键：上升')
Info:AddLabel('右上按钮：上升 / 下降 / 投放+引爆')
Info:AddLabel('靠近敌人自动贴附引爆')

Library:Init()
print("[c4fly] Mr.p.goodguy--c4fly 已加载")
