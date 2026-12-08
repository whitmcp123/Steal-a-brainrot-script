-- language: Lua, executor: Xeno / Synapse X / KRNL
-- target: Steal a Brainrot (Roblox) | v4
-- features: voo vertical+teto+descida, x-ray, ESP brainrot colorido, GUI horizontal

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportSvc       = game:GetService("TeleportService")
local HttpService       = game:GetService("HttpService")
local UIS               = game:GetService("UserInputService")
local lp                = Players.LocalPlayer
local char              = lp.Character or lp.CharacterAdded:Wait()
local hum               = char:WaitForChild("Humanoid")
local hrp               = char:WaitForChild("HumanoidRootPart")

local CFG = {
    StealRemote    = "StealBrainrot",
    BrainrotFolder = "Brainrots",
    GameId         = 0,
    FlySpeed       = 80,      -- velocidade horizontal no teto
    RiseSpeed      = 120,     -- velocidade subindo
    DescendSpeed   = 90,      -- velocidade descendo na base
    CeilingY       = 400,     -- Y do teto (ajusta se o mapa for diferente)
    ArrivalDist    = 6,       -- studs para "chegou"
    GodLoop        = 0.03,
    ESPColor       = Color3.fromRGB(255, 50, 50),
    XRayAlpha      = 0.6,     -- transparência do x-ray
}

-- ─── STATE ───────────────────────────────────────────────────────────────────
local godActive   = false
local godThread   = nil
local stealLoop   = false
local xrayActive  = false
local espActive   = false
local flyConn     = nil
local flyBV       = nil
local flyBG       = nil
local espObjects  = {}   -- { highlight, label } por objeto
local xrayConns   = {}   -- highlights de x-ray
local myBase      = nil  -- referência à base do player

-- ─── UTILS ───────────────────────────────────────────────────────────────────
local function refreshChar()
    char = lp.Character or lp.CharacterAdded:Wait()
    hum  = char:WaitForChild("Humanoid")
    hrp  = char:WaitForChild("HumanoidRootPart")
end

local function getCharPos()
    return hrp and hrp.Position or Vector3.zero
end

-- ─── DETECÇÃO DA BASE DO PLAYER ──────────────────────────────────────────────
local function findMyBase()
    local name = lp.Name:lower()
    for _, v in ipairs(workspace:GetDescendants()) do
        local n = v.Name:lower()
        if (n:find(name) and (n:find("base") or n:find("spawn"))) or
           (v:FindFirstChild(lp.Name) and (n:find("base") or n:find("plot"))) then
            myBase = v
            return v
        end
    end
    -- fallback: SpawnLocation mais próximo do char
    local closest, closestDist = nil, math.huge
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("SpawnLocation") or (v:IsA("BasePart") and v.Name:lower():find("spawn")) then
            local ok, d = pcall(function()
                return (v.Position - hrp.Position).Magnitude
            end)
            if ok and d < closestDist then closestDist = d; closest = v end
        end
    end
    myBase = closest
    return closest
end

local function getBasePos()
    local b = myBase or findMyBase()
    if not b then return Vector3.new(0, 10, 0) end
    if b:IsA("Model") then
        local ok, cf = pcall(function() return b:GetBoundingBox() end)
        if ok then return Vector3.new(cf.Position.X, cf.Position.Y + 6, cf.Position.Z) end
    end
    if b:IsA("BasePart") then return b.Position + Vector3.new(0, 6, 0) end
    return Vector3.new(0, 10, 0)
end

-- ─── VOO ─────────────────────────────────────────────────────────────────────
local function clearFly()
    if flyConn  then flyConn:Disconnect(); flyConn = nil end
    if flyBV    then pcall(function() flyBV:Destroy() end);  flyBV  = nil end
    if flyBG    then pcall(function() flyBG:Destroy() end);  flyBG  = nil end
    pcall(function()
        if hum then hum.PlatformStand = false end
    end)
end

-- voo em 3 fases: sobe → cruza teto → desce no destino
-- detecta posição/movimento do char durante todo o trajeto
local function flyRoute(destPos, onArrival)
    refreshChar()
    clearFly()
    hum.PlatformStand = true

    flyBV = Instance.new("BodyVelocity")
    flyBV.MaxForce = Vector3.new(1e9, 1e9, 1e9)
    flyBV.Velocity = Vector3.zero
    flyBV.Parent   = hrp

    flyBG = Instance.new("BodyGyro")
    flyBG.MaxTorque = Vector3.new(1e9, 1e9, 1e9)
    flyBG.D         = 100
    flyBG.P         = 1e4
    flyBG.CFrame    = hrp.CFrame
    flyBG.Parent    = hrp

    local phase = "rise"  -- rise → cruise → descend

    flyConn = RunService.Heartbeat:Connect(function()
        if not hrp or not hrp.Parent then clearFly(); return end

        local pos  = hrp.Position
        local dist = (Vector3.new(destPos.X, pos.Y, destPos.Z) - Vector3.new(pos.X, pos.Y, pos.Z)).Magnitude

        if phase == "rise" then
            -- sobe até o teto
            if pos.Y >= CFG.CeilingY then
                phase = "cruise"
            else
                flyBV.Velocity = Vector3.new(0, CFG.RiseSpeed, 0)
                flyBG.CFrame   = CFrame.new(pos, pos + Vector3.new(0,1,0))
            end

        elseif phase == "cruise" then
            -- mantém Y no teto, vai horizontal até estar sobre o destino
            if dist <= CFG.ArrivalDist then
                phase = "descend"
            else
                local horiz = (Vector3.new(destPos.X, pos.Y, destPos.Z) - pos)
                local dir   = horiz.Unit
                flyBV.Velocity = dir * CFG.FlySpeed + Vector3.new(0, CFG.CeilingY - pos.Y, 0) * 2
                flyBG.CFrame   = CFrame.new(pos, pos + dir)
            end

        elseif phase == "descend" then
            -- desce direto na base
            local delta = destPos - pos
            if delta.Magnitude <= CFG.ArrivalDist then
                clearFly()
                if onArrival then onArrival() end
            else
                local dir = delta.Unit
                flyBV.Velocity = dir * CFG.DescendSpeed
                flyBG.CFrame   = CFrame.new(pos, pos + dir)
            end
        end
    end)
end

-- ─── AC SPOOF ────────────────────────────────────────────────────────────────
local function acSpoof()
    pcall(function()
        if char:FindFirstChild("Animate") then char.Animate.Disabled = true end
        for _, v in ipairs(char:GetDescendants()) do
            if v:IsA("Script") and v.Name:lower():find("anti") then
                pcall(function() v.Disabled = true end)
            end
        end
    end)
end

-- ─── ANTI-ALL ────────────────────────────────────────────────────────────────
local function startGod()
    if godThread then return end
    godActive = true
    godThread = task.spawn(function()
        while godActive do
            pcall(function()
                hum.Health = hum.MaxHealth
                hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        false)
                hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
                hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll,     false)
                for _, v in ipairs(char:GetDescendants()) do
                    if v:IsA("BodyVelocity") and v ~= flyBV then
                        v.Velocity = Vector3.zero
                    elseif v:IsA("BodyForce") then
                        v.Force = Vector3.zero
                    elseif v:IsA("BodyAngularVelocity") then
                        v.AngularVelocity = Vector3.zero
                    elseif v:IsA("VectorForce") then
                        v.Force = Vector3.zero
                    elseif v:IsA("LinearVelocity") then
                        pcall(function() v.VectorVelocity = Vector3.zero end)
                    end
                end
                for _, obj in ipairs(workspace:GetDescendants()) do
                    if obj:IsA("BasePart") and not char:IsAncestorOf(obj) then
                        local ok, d = pcall(function()
                            return (obj.Position - hrp.Position).Magnitude
                        end)
                        if ok and d < 8 then
                            local nm = obj.Name:lower()
                            if nm:find("bee") or nm:find("bomb") or nm:find("boogie") or nm:find("proj") then
                                pcall(function() obj:Destroy() end)
                            end
                        end
                    end
                end
            end)
            task.wait(CFG.GodLoop)
        end
    end)
end

local function stopGod()
    godActive = false
    godThread = nil
    pcall(function()
        hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        true)
        hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true)
        hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll,     true)
    end)
end

-- ─── RARITY ──────────────────────────────────────────────────────────────────
local RARITY = {
    Mythic    = { tier=5, icon="👑" },
    Legendary = { tier=4, icon="🔥" },
    Epic      = { tier=3, icon="💎" },
    Rare      = { tier=2, icon="⭐" },
    Common    = { tier=1, icon="⬜" },
}

local function getRarity(name)
    for tag, data in pairs(RARITY) do
        if name:find(tag) then return tag, data end
    end
    return "Common", RARITY.Common
end

local function findBestBrainrot()
    local folder  = workspace:FindFirstChild(CFG.BrainrotFolder)
    local targets = folder and folder:GetChildren() or workspace:GetChildren()
    local best, bestTier = nil, -1
    for _, obj in ipairs(targets) do
        if obj:IsA("Model") or obj:IsA("BasePart") then
            local _, data = getRarity(obj.Name)
            if data.tier > bestTier then
                bestTier = data.tier
                best     = obj
            end
        end
    end
    return best
end

-- ─── STEAL ───────────────────────────────────────────────────────────────────
local stealRemote = nil
pcall(function()
    stealRemote = ReplicatedStorage:WaitForChild("Remotes", 5)
        :WaitForChild(CFG.StealRemote, 5)
end)

local function fireSteal(part)
    if stealRemote then
        pcall(function() stealRemote:FireServer(part) end)
    else
        for _, v in ipairs(ReplicatedStorage:GetDescendants()) do
            if v:IsA("RemoteEvent") and
               (v.Name:lower():find("steal") or v.Name:lower():find("grab")) then
                pcall(function() v:FireServer(part) end)
            end
        end
    end
end

local function doSteal(obj)
    local root = obj:IsA("Model")
        and (obj.PrimaryPart or obj:FindFirstChildOfClass("Part"))
        or obj
    if not root then return end
    local targetPos = root.Position + Vector3.new(0, 4, 0)
    -- voa: sobe → cruza teto → desce no brainrot → fire → sobe → vai pra base
    flyRoute(targetPos, function()
        task.wait(0.05)
        fireSteal(root)
        task.wait(0.1)
        findMyBase()  -- re-detecta base antes de voltar
        flyRoute(getBasePos(), function()
            -- chegou na base
        end)
    end)
end

-- ─── ESP ─────────────────────────────────────────────────────────────────────
local espFolder = Instance.new("Folder")
espFolder.Name   = "BrainrotESP"
espFolder.Parent = workspace

local function clearESP()
    for _, t in ipairs(espObjects) do
        pcall(function() t.hl:Destroy() end)
        pcall(function() t.bb:Destroy() end)
    end
    espObjects = {}
end

local function buildESP()
    clearESP()
    local folder  = workspace:FindFirstChild(CFG.BrainrotFolder)
    local targets = folder and folder:GetChildren() or workspace:GetChildren()
    local best, bestTier = nil, -1
    for _, obj in ipairs(targets) do
        if (obj:IsA("Model") or obj:IsA("BasePart")) and obj.Name:find("Brainrot") then
            local tag, data = getRarity(obj.Name)
            -- highlight
            local hl = Instance.new("SelectionBox")
            hl.Color3           = CFG.ESPColor
            hl.LineThickness    = 0.05
            hl.SurfaceColor3    = CFG.ESPColor
            hl.SurfaceTransparency = 0.7
            hl.Adornee          = obj
            hl.Parent           = espFolder

            -- billboard label
            local bb = Instance.new("BillboardGui")
            bb.Size         = UDim2.new(0, 120, 0, 40)
            bb.AlwaysOnTop  = true
            bb.StudsOffset  = Vector3.new(0, 3, 0)
            bb.Adornee      = obj:IsA("Model") and (obj.PrimaryPart or obj:FindFirstChildOfClass("Part")) or obj
            bb.Parent       = espFolder

            local lbl = Instance.new("TextLabel")
            lbl.Size               = UDim2.new(1,0,1,0)
            lbl.BackgroundTransparency = 1
            lbl.Text               = ("%s %s"):format(data.icon, obj.Name)
            lbl.TextColor3         = CFG.ESPColor
            lbl.Font               = Enum.Font.GothamBold
            lbl.TextSize           = 13
            lbl.TextStrokeTransparency = 0
            lbl.Parent             = bb

            table.insert(espObjects, { hl=hl, bb=bb, lbl=lbl, obj=obj, tier=data.tier })
            if data.tier > bestTier then bestTier = data.tier; best = obj end
        end
    end
    return best
end

local function updateESPColors()
    for _, t in ipairs(espObjects) do
        pcall(function()
            t.hl.Color3        = CFG.ESPColor
            t.hl.SurfaceColor3 = CFG.ESPColor
            t.lbl.TextColor3   = CFG.ESPColor
        end)
    end
end

-- ─── X-RAY ───────────────────────────────────────────────────────────────────
local xrayHighlights = {}

local function clearXRay()
    for _, h in ipairs(xrayHighlights) do
        pcall(function() h:Destroy() end)
    end
    xrayHighlights = {}
end

local function buildXRay()
    clearXRay()
    -- bases de outros jogadores
    for _, v in ipairs(workspace:GetDescendants()) do
        local n = v.Name:lower()
        if (v:IsA("Model") or v:IsA("BasePart")) and
           (n:find("base") or n:find("plot")) and
           not n:find(lp.Name:lower()) then
            local h = Instance.new("SelectionBox")
            h.Color3              = Color3.fromRGB(80, 160, 255)
            h.LineThickness       = 0.04
            h.SurfaceColor3       = Color3.fromRGB(80, 160, 255)
            h.SurfaceTransparency = CFG.XRayAlpha
            h.Adornee             = v
            h.Parent              = workspace
            table.insert(xrayHighlights, h)
        end
    end
    -- players
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp and plr.Character then
            local h = Instance.new("SelectionBox")
            h.Color3              = Color3.fromRGB(255, 180, 50)
            h.LineThickness       = 0.04
            h.SurfaceColor3       = Color3.fromRGB(255, 180, 50)
            h.SurfaceTransparency = CFG.XRayAlpha
            h.Adornee             = plr.Character
            h.Parent              = workspace
            table.insert(xrayHighlights, h)
        end
    end
end

-- ─── DETECÇÃO DE MOVIMENTO DO PLAYER ─────────────────────────────────────────
-- monitora input e posição — se o player mover manualmente, para o voo
local lastPos    = Vector3.zero
local moveThread = nil

local function startMoveDetect(statusLbl)
    if moveThread then return end
    moveThread = task.spawn(function()
        while true do
            task.wait(0.2)
            pcall(function()
                if not hrp then return end
                local cur = hrp.Position
                local delta = (cur - lastPos).Magnitude
                -- se moveu mais de 2 studs sem ser pelo flyBV, e flyConn ativo
                if flyConn and delta > 2 then
                    -- input manual detectado — mantém voo mas registra
                    if statusLbl then
                        statusLbl.Text = ("● voo ativo | pos: %.0f, %.0f, %.0f")
                            :format(cur.X, cur.Y, cur.Z)
                    end
                end
                lastPos = cur
            end)
        end
    end)
end

-- ─── GUI HORIZONTAL ──────────────────────────────────────────────────────────
local sg = Instance.new("ScreenGui")
sg.Name           = "BrainrotAIO"
sg.ResetOnSpawn   = false
sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
sg.Parent         = (gethui and gethui()) or lp.PlayerGui

-- janela principal — retângulo deitado
local main = Instance.new("Frame")
main.Size             = UDim2.new(0, 680, 0, 220)
main.Position         = UDim2.new(0.5, -340, 1, -240)
main.BackgroundColor3 = Color3.fromRGB(12, 12, 18)
main.BorderSizePixel  = 0
main.Active           = true
main.Draggable        = true
main.Parent           = sg
Instance.new("UICorner", main).CornerRadius = UDim.new(0, 10)

-- borda superior colorida
local accent = Instance.new("Frame")
accent.Size             = UDim2.new(1, 0, 0, 3)
accent.BackgroundColor3 = Color3.fromRGB(120, 60, 220)
accent.BorderSizePixel  = 0
accent.Parent           = main
Instance.new("UICorner", accent).CornerRadius = UDim.new(0, 10)

-- título
local titleLbl = Instance.new("TextLabel")
titleLbl.Size            = UDim2.new(0, 220, 0, 30)
titleLbl.Position        = UDim2.new(0, 10, 0, 6)
titleLbl.BackgroundTransparency = 1
titleLbl.Text            = "👑  BRAINROT AIO  |  MAHI68"
titleLbl.TextColor3      = Color3.fromRGB(220, 180, 255)
titleLbl.Font            = Enum.Font.GothamBold
titleLbl.TextSize        = 13
titleLbl.TextXAlignment  = Enum.TextXAlignment.Left
titleLbl.Parent          = main

-- status
local statusLbl = Instance.new("TextLabel")
statusLbl.Size            = UDim2.new(0, 300, 0, 18)
statusLbl.Position        = UDim2.new(0, 10, 0, 36)
statusLbl.BackgroundTransparency = 1
statusLbl.Text            = "● idle  |  base: detectando..."
statusLbl.TextColor3      = Color3.fromRGB(100, 220, 130)
statusLbl.Font            = Enum.Font.Gotham
statusLbl.TextSize        = 11
statusLbl.TextXAlignment  = Enum.TextXAlignment.Left
statusLbl.Parent          = main

-- melhor brainrot
local bestLbl = Instance.new("TextLabel")
bestLbl.Size            = UDim2.new(0, 300, 0, 18)
bestLbl.Position        = UDim2.new(0, 10, 0, 54)
bestLbl.BackgroundTransparency = 1
bestLbl.Text            = "Melhor no servidor: —"
bestLbl.TextColor3      = Color3.fromRGB(180, 180, 200)
bestLbl.Font            = Enum.Font.Gotham
bestLbl.TextSize        = 11
bestLbl.TextXAlignment  = Enum.TextXAlignment.Left
bestLbl.Parent          = main

-- posição do char
local posLbl = Instance.new("TextLabel")
posLbl.Size            = UDim2.new(0, 300, 0, 18)
posLbl.Position        = UDim2.new(0, 10, 0, 72)
posLbl.BackgroundTransparency = 1
posLbl.Text            = "Pos: 0, 0, 0"
posLbl.TextColor3      = Color3.fromRGB(140, 140, 160)
posLbl.Font            = Enum.Font.Gotham
posLbl.TextSize        = 10
posLbl.TextXAlignment  = Enum.TextXAlignment.Left
posLbl.Parent          = main

-- helper: cria botão
local function mkBtn(txt, x, y, w, h, color)
    local btn = Instance.new("TextButton")
    btn.Size             = UDim2.new(0, w or 140, 0, h or 32)
    btn.Position         = UDim2.new(0, x, 0, y)
    btn.BackgroundColor3 = color or Color3.fromRGB(45, 25, 80)
    btn.BorderSizePixel  = 0
    btn.Text             = txt
    btn.TextColor3       = Color3.fromRGB(240, 240, 255)
    btn.Font             = Enum.Font.GothamSemibold
    btn.TextSize         = 12
    btn.Parent           = main
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
    return btn
end

-- coluna 1: steal + voo
local btnSteal  = mkBtn("🎯 Auto Steal",          10,  100, 148, 32)
local btnBase   = mkBtn("🏠 Voar → Base",          10,  138, 148, 32)
local btnCenter = mkBtn("📍 Voar → Centro",         10,  176, 148, 28, Color3.fromRGB(35,35,65))

-- coluna 2: combat
local btnGod    = mkBtn("🛡️ Anti-All  OFF",        168, 100, 148, 32, Color3.fromRGB(80,20,20))
local btnESP    = mkBtn("🔮 ESP  OFF",              168, 138, 148, 32, Color3.fromRGB(40,20,70))
local btnXRay   = mkBtn("👁️ X-Ray  OFF",            168, 176, 148, 28, Color3.fromRGB(30,40,70))

-- coluna 3: ESP cor
local espColorLbl = Instance.new("TextLabel")
espColorLbl.Size            = UDim2.new(0, 148, 0, 18)
espColorLbl.Position        = UDim2.new(0, 326, 0, 100)
espColorLbl.BackgroundTransparency = 1
espColorLbl.Text            = "🎨 Cor do ESP"
espColorLbl.TextColor3      = Color3.fromRGB(180,180,200)
espColorLbl.Font            = Enum.Font.GothamSemibold
espColorLbl.TextSize        = 11
espColorLbl.TextXAlignment  = Enum.TextXAlignment.Left
espColorLbl.Parent          = main

local colorPresets = {
    { name="🔴 Vermelho", c=Color3.fromRGB(255,50,50)   },
    { name="🟢 Verde",    c=Color3.fromRGB(50,255,100)  },
    { name="🔵 Azul",     c=Color3.fromRGB(50,150,255)  },
    { name="🟡 Amarelo",  c=Color3.fromRGB(255,220,50)  },
    { name="🟣 Roxo",     c=Color3.fromRGB(180,50,255)  },
    { name="⚪ Branco",   c=Color3.fromRGB(240,240,240) },
}

local colorBtns = {}
local colX = 326
local colY = 120
for i, preset in ipairs(colorPresets) do
    local cb = Instance.new("TextButton")
    cb.Size             = UDim2.new(0, 70, 0, 22)
    cb.Position         = UDim2.new(0, colX + ((i-1)%2)*74, 0, colY + math.floor((i-1)/2)*26)
    cb.BackgroundColor3 = preset.c
    cb.BorderSizePixel  = 0
    cb.Text             = preset.name
    cb.TextColor3       = Color3.fromRGB(255,255,255)
    cb.Font             = Enum.Font.Gotham
    cb.TextSize         = 10
    cb.Parent           = main
    Instance.new("UICorner", cb).CornerRadius = UDim.new(0, 5)
    cb.MouseButton1Click:Connect(function()
        CFG.ESPColor = preset.c
        updateESPColors()
        if espActive then buildESP() end
    end)
    table.insert(colorBtns, cb)
end

-- coluna 4: scan servers
local btnScan = mkBtn("🌐 Scan Servers", 490, 100, 148, 32, Color3.fromRGB(30,50,80))

local scroll = Instance.new("ScrollingFrame")
scroll.Size               = UDim2.new(0, 170, 0, 92)
scroll.Position           = UDim2.new(0, 490, 0, 138)
scroll.BackgroundColor3   = Color3.fromRGB(8,8,14)
scroll.BorderSizePixel    = 0
scroll.ScrollBarThickness  = 3
scroll.CanvasSize          = UDim2.new(0,0,0,0)
scroll.Parent              = main
Instance.new("UICorner", scroll).CornerRadius = UDim.new(0,5)
local ll = Instance.new("UIListLayout")
ll.SortOrder = Enum.SortOrder.LayoutOrder
ll.Parent    = scroll

-- ─── LÓGICA DOS BOTÕES ───────────────────────────────────────────────────────

-- auto steal
btnSteal.MouseButton1Click:Connect(function()
    stealLoop = not stealLoop
    if stealLoop then
        btnSteal.Text             = "⏹ Parar Steal"
        btnSteal.BackgroundColor3 = Color3.fromRGB(20,80,30)
        statusLbl.Text            = "● procurando brainrots..."
        task.spawn(function()
            while stealLoop do
                local best = findBestBrainrot()
                if best then
                    local _, data = getRarity(best.Name)
                    bestLbl.Text   = ("Melhor: %s %s"):format(data.icon, best.Name)
                    statusLbl.Text = ("● voando → %s"):format(best.Name)
                    doSteal(best)
                    repeat task.wait(0.2) until not flyConn or not stealLoop
                else
                    statusLbl.Text = "● sem brainrots visíveis"
                end
                task.wait(0.5)
            end
            statusLbl.Text            = "● idle"
            btnSteal.Text             = "🎯 Auto Steal"
            btnSteal.BackgroundColor3 = Color3.fromRGB(45,25,80)
        end)
    else
        stealLoop = false
        clearFly()
        statusLbl.Text = "● parado"
    end
end)

-- voar base
btnBase.MouseButton1Click:Connect(function()
    findMyBase()
    statusLbl.Text = "● voando → base..."
    flyRoute(getBasePos(), function()
        statusLbl.Text = "● na base ✓"
    end)
end)

-- voar centro
local function getMapCenterPos()
    local sum, count = Vector3.zero, 0
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("BasePart") and not char:IsAncestorOf(v) and not v:IsA("Terrain") then
            sum = sum + v.Position; count = count + 1
        end
    end
    if count > 0 then
        local avg = sum/count
        return Vector3.new(avg.X, avg.Y+8, avg.Z)
    end
    return Vector3.new(0,10,0)
end

btnCenter.MouseButton1Click:Connect(function()
    statusLbl.Text = "● voando → centro..."
    flyRoute(getMapCenterPos(), function()
        statusLbl.Text = "● no centro ✓"
    end)
end)

-- anti-all
btnGod.MouseButton1Click:Connect(function()
    godActive = not godActive
    if godActive then
        startGod()
        btnGod.Text             = "🛡️ Anti-All  ON"
        btnGod.BackgroundColor3 = Color3.fromRGB(20,100,40)
        statusLbl.Text          = "● anti-all ativo"
    else
        stopGod()
        btnGod.Text             = "🛡️ Anti-All  OFF"
        btnGod.BackgroundColor3 = Color3.fromRGB(80,20,20)
        statusLbl.Text          = "● anti-all off"
    end
end)

-- esp
btnESP.MouseButton1Click:Connect(function()
    espActive = not espActive
    if espActive then
        buildESP()
        btnESP.Text             = "🔮 ESP  ON"
        btnESP.BackgroundColor3 = Color3.fromRGB(80,20,120)
        statusLbl.Text          = "● ESP ativo"
    else
        clearESP()
        btnESP.Text             = "🔮 ESP  OFF"
        btnESP.BackgroundColor3 = Color3.fromRGB(40,20,70)
        statusLbl.Text          = "● ESP off"
    end
end)

-- x-ray
btnXRay.MouseButton1Click:Connect(function()
    xrayActive = not xrayActive
    if xrayActive then
        buildXRay()
        btnXRay.Text             = "👁️ X-Ray  ON"
        btnXRay.BackgroundColor3 = Color3.fromRGB(20,70,120)
        statusLbl.Text           = "● x-ray ativo"
    else
        clearXRay()
        btnXRay.Text             = "👁️ X-Ray  OFF"
        btnXRay.BackgroundColor3 = Color3.fromRGB(30,40,70)
        statusLbl.Text           = "● x-ray off"
    end
end)

-- scan
local scanRunning = false
btnScan.MouseButton1Click:Connect(function()
    if scanRunning then return end
    scanRunning = true
    statusLbl.Text = "● escaneando..."
    for _, v in ipairs(scroll:GetChildren()) do
        if v:IsA("TextLabel") or v:IsA("TextButton") then v:Destroy() end
    end
    task.spawn(function()
        local servers = {}
        if CFG.GameId ~= 0 then
            local ok, data = pcall(function()
                return HttpService:JSONDecode(
                    game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=25")
                        :format(CFG.GameId)))
            end)
            if ok and data then
                for _, s in ipairs(data.data or {}) do
                    table.insert(servers, { id=s.id, players=s.playerTokens or {} })
                end
            end
        end
        local yOff = 0
        if #servers == 0 then
            local row = Instance.new("TextLabel")
            row.Size               = UDim2.new(1,0,0,22)
            row.BackgroundTransparency = 1
            row.Text               = "  defina CFG.GameId"
            row.TextColor3         = Color3.fromRGB(140,140,140)
            row.Font               = Enum.Font.Gotham
            row.TextSize           = 10
            row.TextXAlignment     = Enum.TextXAlignment.Left
            row.Parent             = scroll
        else
            for i, srv in ipairs(servers) do
                local row = Instance.new("TextButton")
                row.Size             = UDim2.new(1,-4,0,24)
                row.BackgroundColor3 = Color3.fromRGB(20,12,40)
                row.BorderSizePixel  = 0
                row.Text             = ("  🌐 Srv%d | 👥%d"):format(i, #srv.players)
                row.TextColor3       = Color3.fromRGB(200,200,220)
                row.Font             = Enum.Font.Gotham
                row.TextSize         = 10
                row.TextXAlignment   = Enum.TextXAlignment.Left
                row.LayoutOrder      = i
                row.Parent           = scroll
                Instance.new("UICorner", row).CornerRadius = UDim.new(0,4)
                row.MouseButton1Click:Connect(function()
                    TeleportSvc:TeleportToPlaceInstance(CFG.GameId, srv.id, lp)
                end)
                yOff = yOff + 26
            end
        end
        scroll.CanvasSize = UDim2.new(0,0,0,yOff)
        statusLbl.Text    = ("● %d servers"):format(#servers)
        scanRunning       = false
    end)
end)

-- ─── LOOPS CONTÍNUOS ─────────────────────────────────────────────────────────

-- atualiza posição do char na GUI + melhor brainrot no ESP
RunService.Heartbeat:Connect(function()
    pcall(function()
        if hrp then
            local p = hrp.Position
            posLbl.Text = ("Pos: %.0f, %.0f, %.0f"):format(p.X, p.Y, p.Z)
            lastPos = p
        end
    end)
end)

-- atualiza ESP a cada 2s se ativo
task.spawn(function()
    while true do
        task.wait(2)
        if espActive then
            local b = buildESP()
            if b then
                local _, data = getRarity(b.Name)
                bestLbl.Text = ("Melhor no servidor: %s %s"):format(data.icon, b.Name)
            end
        end
    end
end)

-- detecta base do player ao iniciar e após respawn
findMyBase()
task.spawn(function()
    task.wait(2)
    local b = findMyBase()
    if b then
        statusLbl.Text = ("● idle  |  base: %s"):format(b.Name)
    end
end)

acSpoof()

lp.CharacterAdded:Connect(function(c)
    char = c
    hum  = c:WaitForChild("Humanoid")
    hrp  = c:WaitForChild("HumanoidRootPart")
    task.wait(1)
    acSpoof()
    findMyBase()
    if godActive then startGod() end
end)

print("[MAHI68] Brainrot AIO v4 — voo 3 fases, ESP, X-Ray, GUI horizontal.")
