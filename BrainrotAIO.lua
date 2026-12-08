-- language: Lua, executor: Xeno / Synapse X / KRNL
-- target: Steal a Brainrot (Roblox) | v5

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportSvc       = game:GetService("TeleportService")
local HttpService       = game:GetService("HttpService")
local lp                = Players.LocalPlayer
local char              = lp.Character or lp.CharacterAdded:Wait()
local hum               = char:WaitForChild("Humanoid")
local hrp               = char:WaitForChild("HumanoidRootPart")

local CFG = {
    StealRemote    = "StealBrainrot",
    BrainrotFolder = "Brainrots",
    GameId         = 0,
    FlySpeed       = 28,
    RiseSpeed      = 32,
    DescendSpeed   = 28,
    ExitSpeed      = 20,
    -- altura de cruzeiro = 4 "jogadores" acima do chão
    -- char Roblox padrão ~5 studs, 4 chars = ~20 studs acima do chão base (~2)
    CruiseY        = 22,
    ArrivalDist    = 4,
    ExitDist       = 16,
    GodLoop        = 0.03,
    ESPColor       = Color3.fromRGB(255, 50, 50),
    XRayAlpha      = 0.55,
}

-- ─── STATE ───────────────────────────────────────────────────────────────────
local godActive  = false
local godThread  = nil
local stealLoop  = false
local xrayActive = false
local espActive  = false
local flyConn    = nil
local flyBV      = nil
local flyBG      = nil
local espObjects = {}
local myBase     = nil

-- ─── CHAR ────────────────────────────────────────────────────────────────────
local function refreshChar()
    char = lp.Character or lp.CharacterAdded:Wait()
    hum  = char:WaitForChild("Humanoid")
    hrp  = char:WaitForChild("HumanoidRootPart")
end

-- ─── BASE DETECTION ──────────────────────────────────────────────────────────
local function findMyBase()
    local name = lp.Name:lower()
    for _, v in ipairs(workspace:GetDescendants()) do
        local n = v.Name:lower()
        if (n:find(name) and (n:find("base") or n:find("spawn") or n:find("plot"))) or
           (v:FindFirstChild(lp.Name) and (n:find("base") or n:find("plot"))) then
            myBase = v
            return v
        end
    end
    local closest, closestDist = nil, math.huge
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("SpawnLocation") then
            local ok, d = pcall(function() return (v.Position - hrp.Position).Magnitude end)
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
    if flyConn then flyConn:Disconnect(); flyConn = nil end
    if flyBV   then pcall(function() flyBV:Destroy() end); flyBV = nil end
    if flyBG   then pcall(function() flyBG:Destroy() end); flyBG = nil end
    pcall(function() if hum then hum.PlatformStand = false end end)
end

-- raycast para detectar obstáculo numa direção
local function hasObstacle(origin, dir, dist)
    local rp = RaycastParams.new()
    rp.FilterType = Enum.RaycastFilterType.Exclude
    rp.FilterDescendantsInstances = {char}
    local result = workspace:Raycast(origin, dir * dist, rp)
    return result ~= nil, result
end

-- acha a direção de saída livre a partir da posição atual
-- varre 8 direções no plano XZ e devolve a que tem mais espaço livre
local function findExitDir()
    local pos     = hrp.Position
    local bestDir = Vector3.new(0,0,1)
    local bestDist = 0
    for i = 0, 7 do
        local angle = (i / 8) * math.pi * 2
        local dir   = Vector3.new(math.sin(angle), 0, math.cos(angle))
        local rp    = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char}
        -- manda raio até 40 studs, pega a distância livre
        local result = workspace:Raycast(pos, dir * 40, rp)
        local freeDist = result and result.Distance or 40
        if freeDist > bestDist then
            bestDist = freeDist
            bestDir  = dir
        end
    end
    return bestDir, bestDist
end

-- flyRoute: 4 fases
-- exit  → anda horizontalmente pela direção mais livre até sair da base (ExitDist studs)
-- rise  → sobe até CeilingY
-- cruise → cruza no teto em XZ até estar sobre o destino
-- descend → desce direto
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
    flyBG.D = 100; flyBG.P = 1e4
    flyBG.CFrame = hrp.CFrame
    flyBG.Parent = hrp

    -- captura posição de saída ANTES de começar
    local startPos  = hrp.Position
    local exitDir   = findExitDir()
    local exitTarget = startPos + exitDir * CFG.ExitDist  -- ponto alvo da saída
    local phase = "exit"

    flyConn = RunService.Heartbeat:Connect(function()
        if not hrp or not hrp.Parent then clearFly(); return end
        local pos = hrp.Position

        if phase == "exit" then
            -- move horizontalmente pela direção de saída
            local dx = exitTarget.X - pos.X
            local dz = exitTarget.Z - pos.Z
            local horizDist = math.sqrt(dx*dx + dz*dz)
            if horizDist <= 3 then
                -- saiu — agora sobe
                phase = "rise"
            else
                local dir2D = Vector3.new(dx, 0, dz).Unit
                -- mantém Y estável enquanto sai
                local yCorr = (startPos.Y - pos.Y) * 4
                flyBV.Velocity = dir2D * CFG.ExitSpeed + Vector3.new(0, yCorr, 0)
                flyBG.CFrame   = CFrame.new(pos, pos + dir2D)
            end

        elseif phase == "rise" then
            if pos.Y >= CFG.CruiseY then
                phase = "cruise"
            else
                flyBV.Velocity = Vector3.new(0, CFG.RiseSpeed, 0)
                flyBG.CFrame   = CFrame.new(pos, pos + Vector3.new(0,1,0))
            end

        elseif phase == "cruise" then
            local dx = destPos.X - pos.X
            local dz = destPos.Z - pos.Z
            local horizDist = math.sqrt(dx*dx + dz*dz)
            if horizDist <= CFG.ArrivalDist then
                phase = "descend"
            else
                local dir2D = Vector3.new(dx, 0, dz).Unit
                local yCorr = (CFG.CruiseY - pos.Y) * 3
                flyBV.Velocity = dir2D * CFG.FlySpeed + Vector3.new(0, yCorr, 0)
                flyBG.CFrame   = CFrame.new(pos, pos + dir2D)
            end

        elseif phase == "descend" then
            local delta = destPos - pos
            if delta.Magnitude <= CFG.ArrivalDist then
                clearFly()
                if onArrival then task.spawn(onArrival) end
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
                    elseif v:IsA("BodyForce")          then v.Force            = Vector3.zero
                    elseif v:IsA("BodyAngularVelocity") then v.AngularVelocity = Vector3.zero
                    elseif v:IsA("VectorForce")         then v.Force            = Vector3.zero
                    elseif v:IsA("LinearVelocity")      then
                        pcall(function() v.VectorVelocity = Vector3.zero end)
                    end
                end
                for _, obj in ipairs(workspace:GetDescendants()) do
                    if obj:IsA("BasePart") and not char:IsAncestorOf(obj) then
                        local ok, d = pcall(function() return (obj.Position - hrp.Position).Magnitude end)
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
    godActive = false; godThread = nil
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
    local best, bestTier = nil, -1
    local function recurse(parent)
        for _, obj in ipairs(parent:GetChildren()) do
            if obj:IsA("Model") or obj:IsA("BasePart") then
                local nm = obj.Name:lower()
                if nm:find("brainrot") or nm:find("fusivel") or
                   nm:find("mythic")   or nm:find("legendary") or
                   nm:find("epic")     or nm:find("rare") then
                    local _, data = getRarity(obj.Name)
                    if data.tier > bestTier then bestTier=data.tier; best=obj end
                end
                recurse(obj)
            end
        end
    end
    recurse(workspace)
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
        and (obj.PrimaryPart or obj:FindFirstChildOfClass("Part")) or obj
    if not root then return end
    flyRoute(root.Position + Vector3.new(0,4,0), function()
        task.wait(0.05)
        fireSteal(root)
        task.wait(0.1)
        findMyBase()
        flyRoute(getBasePos(), function() end)
    end)
end

-- ─── ESP — SelectionBox + BillboardGui + Beam (linha ao player) ──────────────
local espContainer = Instance.new("Folder")
espContainer.Name   = "BrainrotESP"
espContainer.Parent = workspace

-- attachment no HRP para o Beam partir do player
local playerAtt = Instance.new("Attachment")
playerAtt.Name   = "ESPOrigin"
playerAtt.Parent = hrp  -- atualiza após respawn

local function clearESP()
    for _, t in ipairs(espObjects) do
        pcall(function() t.box:Destroy() end)
        pcall(function() t.bb:Destroy() end)
        pcall(function() t.beam:Destroy() end)
        pcall(function() t.att:Destroy() end)
    end
    espObjects = {}
end

local function buildESP()
    clearESP()
    -- varre TUDO no workspace — o folder pode ter nome diferente por update
    local function allObjects()
        local t = {}
        local function recurse(parent)
            for _, v in ipairs(parent:GetChildren()) do
                table.insert(t, v)
                if v:IsA("Model") then recurse(v) end
            end
        end
        recurse(workspace)
        return t
    end

    for _, obj in ipairs(allObjects()) do
        if (obj:IsA("Model") or obj:IsA("BasePart")) and
           (obj.Name:lower():find("brainrot") or obj.Name:lower():find("fusivel") or
            obj.Name:lower():find("mythic")   or obj.Name:lower():find("legendary") or
            obj.Name:lower():find("epic")     or obj.Name:lower():find("rare")) then
            local _, data = getRarity(obj.Name)

            local anchorPart = obj:IsA("Model")
                and (obj.PrimaryPart or obj:FindFirstChildOfClass("Part")) or obj
            if not anchorPart then continue end

            -- SelectionBox ao redor do objeto
            local box = Instance.new("SelectionBox")
            box.Color3              = CFG.ESPColor
            box.LineThickness       = 0.05
            box.SurfaceColor3       = CFG.ESPColor
            box.SurfaceTransparency = 0.75
            box.Adornee             = obj
            box.Parent              = espContainer

            -- BillboardGui com nome e rarity
            local bb = Instance.new("BillboardGui")
            bb.Size        = UDim2.new(0,160,0,44)
            bb.AlwaysOnTop = true
            bb.StudsOffset = Vector3.new(0,4,0)
            bb.Adornee     = anchorPart
            bb.Parent      = espContainer

            local lbl = Instance.new("TextLabel")
            lbl.Size               = UDim2.new(1,0,0.6,0)
            lbl.BackgroundTransparency = 1
            lbl.Text               = ("%s %s"):format(data.icon, obj.Name)
            lbl.TextColor3         = CFG.ESPColor
            lbl.Font               = Enum.Font.GothamBold
            lbl.TextSize           = 13
            lbl.TextStrokeTransparency = 0
            lbl.Parent             = bb

            local distLbl = Instance.new("TextLabel")
            distLbl.Size               = UDim2.new(1,0,0.4,0)
            distLbl.Position           = UDim2.new(0,0,0.6,0)
            distLbl.BackgroundTransparency = 1
            distLbl.Text               = "— studs"
            distLbl.TextColor3         = Color3.fromRGB(200,200,220)
            distLbl.Font               = Enum.Font.Gotham
            distLbl.TextSize           = 10
            distLbl.TextStrokeTransparency = 0.4
            distLbl.Parent             = bb

            -- Attachment no brainrot para o Beam
            local att = Instance.new("Attachment")
            att.Name   = "ESPAtt"
            att.Parent = anchorPart

            -- Beam: linha do player → brainrot
            local beam = Instance.new("Beam")
            beam.Attachment0      = playerAtt   -- HRP do player
            beam.Attachment1      = att          -- brainrot
            beam.Color            = ColorSequence.new(CFG.ESPColor)
            beam.Width0           = 0.08
            beam.Width1           = 0.08
            beam.FaceCamera       = true
            beam.Transparency     = NumberSequence.new(0.3)
            beam.LightEmission    = 1
            beam.TextureLength    = 2
            beam.Parent           = espContainer

            table.insert(espObjects, {
                box   = box,
                bb    = bb,
                beam  = beam,
                att   = att,
                lbl   = lbl,
                distL = distLbl,
                part  = anchorPart,
                tier  = data.tier,
                obj   = obj,
            })
        end
    end
end

local function updateESPColors()
    for _, t in ipairs(espObjects) do
        pcall(function()
            t.box.Color3        = CFG.ESPColor
            t.box.SurfaceColor3 = CFG.ESPColor
            t.lbl.TextColor3    = CFG.ESPColor
            t.beam.Color        = ColorSequence.new(CFG.ESPColor)
        end)
    end
end

-- atualiza distância nos labels a cada frame
RunService.Heartbeat:Connect(function()
    if not espActive then return end
    pcall(function()
        for _, t in ipairs(espObjects) do
            pcall(function()
                local d = (t.part.Position - hrp.Position).Magnitude
                t.distL.Text = ("%.0f studs"):format(d)
            end)
        end
    end)
end)

-- ─── X-RAY — só opacifica, sem cor extra ─────────────────────────────────────
-- guarda transparência original e restaura ao desligar
-- X-Ray usa Highlight (100% client-side, não replica, não causa kick)
-- FillTransparency=1 deixa só o outline visível = efeito "ver através"
local xrayHighlights = {}

local function clearXRay()
    for _, h in ipairs(xrayHighlights) do
        pcall(function() h:Destroy() end)
    end
    xrayHighlights = {}
end

local function mkHighlight(adornee, outlineColor, fillAlpha)
    local h = Instance.new("Highlight")
    h.Adornee             = adornee
    h.OutlineColor        = outlineColor or Color3.fromRGB(255,255,255)
    h.FillColor           = Color3.fromRGB(255,255,255)
    h.FillTransparency    = fillAlpha    or 1      -- 1 = sem fill, só outline
    h.OutlineTransparency = 0
    h.DepthMode           = Enum.HighlightDepthMode.AlwaysOnTop
    h.Parent              = char  -- parented no CHAR local, nunca no workspace
    table.insert(xrayHighlights, h)
    return h
end

local function buildXRay()
    clearXRay()
    -- bases dos outros jogadores
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp then
            local plrName = plr.Name:lower()
            for _, v in ipairs(workspace:GetChildren()) do
                local n = v.Name:lower()
                if n:find(plrName) or
                   (v:FindFirstChild(plr.Name) and (n:find("base") or n:find("plot"))) then
                    mkHighlight(v,
                        Color3.fromRGB(80, 160, 255),  -- outline azul
                        CFG.XRayAlpha)                  -- fill semi-opaco branco
                end
            end
            -- char do player
            if plr.Character then
                mkHighlight(plr.Character,
                    Color3.fromRGB(255, 200, 50),   -- outline laranja
                    0.5)
            end
        end
    end
    -- atualiza quando players entram/saem
    Players.PlayerAdded:Connect(function(plr)
        if xrayActive then
            plr.CharacterAdded:Connect(function(c)
                if xrayActive then
                    mkHighlight(c, Color3.fromRGB(255,200,50), 0.5)
                end
            end)
        end
    end)
end

-- ─── MAP CENTER ──────────────────────────────────────────────────────────────
local function getMapCenterPos()
    local sum, count = Vector3.zero, 0
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("BasePart") and not char:IsAncestorOf(v) and not v:IsA("Terrain") then
            sum = sum + v.Position; count = count + 1
        end
    end
    if count > 0 then local a = sum/count; return Vector3.new(a.X,a.Y+8,a.Z) end
    return Vector3.new(0,10,0)
end

-- ─── GUI ─────────────────────────────────────────────────────────────────────
local sg = Instance.new("ScreenGui")
sg.Name = "BrainrotAIO"; sg.ResetOnSpawn = false
sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
sg.Parent = (gethui and gethui()) or lp.PlayerGui

-- janela: retângulo deitado dividido em seções
local W, H = 720, 230
local main = Instance.new("Frame")
main.Size             = UDim2.new(0, W, 0, H)
main.Position         = UDim2.new(0.5,-W/2, 1,-H-10)
main.BackgroundColor3 = Color3.fromRGB(11,11,17)
main.BorderSizePixel  = 0
main.Active = true; main.Draggable = true
main.Parent = sg
Instance.new("UICorner", main).CornerRadius = UDim.new(0,10)

-- linha de accent no topo
local acc = Instance.new("Frame")
acc.Size = UDim2.new(1,0,0,2); acc.BackgroundColor3 = Color3.fromRGB(110,50,220)
acc.BorderSizePixel = 0; acc.Parent = main

-- separadores verticais de seção
local function mkDivider(x)
    local d = Instance.new("Frame")
    d.Size = UDim2.new(0,1,0,H-20); d.Position = UDim2.new(0,x,0,10)
    d.BackgroundColor3 = Color3.fromRGB(40,40,60); d.BorderSizePixel = 0
    d.Parent = main
end
mkDivider(170); mkDivider(330); mkDivider(530)

-- cabeçalhos de seção
local function mkHeader(txt, x, color)
    local l = Instance.new("TextLabel")
    l.Size = UDim2.new(0,155,0,18); l.Position = UDim2.new(0,x+8,0,8)
    l.BackgroundTransparency = 1; l.Text = txt
    l.TextColor3 = color or Color3.fromRGB(160,120,255)
    l.Font = Enum.Font.GothamBold; l.TextSize = 11
    l.TextXAlignment = Enum.TextXAlignment.Left; l.Parent = main
    return l
end
mkHeader("⚡ STEAL",    0,  Color3.fromRGB(180,100,255))
mkHeader("🛡 COMBAT",  170, Color3.fromRGB(100,220,140))
mkHeader("🔮 ESP",     330, Color3.fromRGB(255,120,80))
mkHeader("🌐 SERVERS", 530, Color3.fromRGB(80,180,255))

-- status e info (topo, full width)
local statusLbl = Instance.new("TextLabel")
statusLbl.Size = UDim2.new(0,350,0,16); statusLbl.Position = UDim2.new(0,8,0,H-24)
statusLbl.BackgroundTransparency=1; statusLbl.Text="● idle"
statusLbl.TextColor3=Color3.fromRGB(100,220,130); statusLbl.Font=Enum.Font.Gotham
statusLbl.TextSize=11; statusLbl.TextXAlignment=Enum.TextXAlignment.Left
statusLbl.Parent=main

local posLbl = Instance.new("TextLabel")
posLbl.Size=UDim2.new(0,250,0,16); posLbl.Position=UDim2.new(0,370,0,H-24)
posLbl.BackgroundTransparency=1; posLbl.Text="Pos: 0,0,0"
posLbl.TextColor3=Color3.fromRGB(120,120,150); posLbl.Font=Enum.Font.Gotham
posLbl.TextSize=10; posLbl.TextXAlignment=Enum.TextXAlignment.Left
posLbl.Parent=main

local bestLbl = Instance.new("TextLabel")
bestLbl.Size=UDim2.new(0,350,0,16); bestLbl.Position=UDim2.new(0,8,0,H-42)
bestLbl.BackgroundTransparency=1; bestLbl.Text="Melhor brainrot: —"
bestLbl.TextColor3=Color3.fromRGB(180,180,200); bestLbl.Font=Enum.Font.Gotham
bestLbl.TextSize=11; bestLbl.TextXAlignment=Enum.TextXAlignment.Left
bestLbl.Parent=main

-- helper botão
local function mkBtn(txt, x, y, w, h, color)
    local btn = Instance.new("TextButton")
    btn.Size=UDim2.new(0,w or 148,0,h or 30)
    btn.Position=UDim2.new(0,x,0,y)
    btn.BackgroundColor3=color or Color3.fromRGB(40,22,75)
    btn.BorderSizePixel=0; btn.Text=txt
    btn.TextColor3=Color3.fromRGB(235,235,255)
    btn.Font=Enum.Font.GothamSemibold; btn.TextSize=12
    btn.Parent=main
    Instance.new("UICorner",btn).CornerRadius=UDim.new(0,6)
    return btn
end

-- SEÇÃO 1: STEAL (x=0..170)
local btnSteal  = mkBtn("🎯 Auto Steal",    8, 32, 150, 30)
local btnBase   = mkBtn("🏠 Ir → Base",     8, 68, 150, 30)
local btnCenter = mkBtn("📍 Ir → Centro",   8,104, 150, 26, Color3.fromRGB(32,32,60))

-- SEÇÃO 2: COMBAT (x=170..330)
local btnGod    = mkBtn("🛡️ Anti-All  OFF", 178, 32, 142, 30, Color3.fromRGB(80,18,18))
local btnXRay   = mkBtn("👁️ X-Ray  OFF",   178, 68, 142, 30, Color3.fromRGB(28,38,70))

-- SEÇÃO 3: ESP (x=330..530)
local btnESP    = mkBtn("🔮 ESP  OFF",      338, 32, 182, 30, Color3.fromRGB(38,18,68))

-- presets de cor numa grade 3×2
local colorPresets = {
    { n="🔴",  c=Color3.fromRGB(255,50,50)   },
    { n="🟢",  c=Color3.fromRGB(50,230,100)  },
    { n="🔵",  c=Color3.fromRGB(60,140,255)  },
    { n="🟡",  c=Color3.fromRGB(255,220,50)  },
    { n="🟣",  c=Color3.fromRGB(180,50,255)  },
    { n="⚪",  c=Color3.fromRGB(240,240,240) },
}
for i, p in ipairs(colorPresets) do
    local col = (i-1) % 3
    local row = math.floor((i-1)/3)
    local cb  = Instance.new("TextButton")
    cb.Size             = UDim2.new(0,56,0,26)
    cb.Position         = UDim2.new(0, 338 + col*62, 0, 68 + row*30)
    cb.BackgroundColor3 = p.c
    cb.BorderSizePixel  = 0
    cb.Text             = p.n
    cb.TextColor3       = Color3.fromRGB(255,255,255)
    cb.Font             = Enum.Font.GothamBold
    cb.TextSize         = 14
    cb.Parent           = main
    Instance.new("UICorner",cb).CornerRadius = UDim.new(0,6)
    cb.MouseButton1Click:Connect(function()
        CFG.ESPColor = p.c
        updateESPColors()
        if espActive then buildESP() end
    end)
end

-- label "cor atual" embaixo dos presets
local espColorCurr = Instance.new("TextLabel")
espColorCurr.Size=UDim2.new(0,182,0,16); espColorCurr.Position=UDim2.new(0,338,0,132)
espColorCurr.BackgroundTransparency=1; espColorCurr.Text="cor atual: Vermelho"
espColorCurr.TextColor3=Color3.fromRGB(160,160,180); espColorCurr.Font=Enum.Font.Gotham
espColorCurr.TextSize=10; espColorCurr.TextXAlignment=Enum.TextXAlignment.Left
espColorCurr.Parent=main

-- SEÇÃO 4: SERVERS (x=530..720)
local btnScan = mkBtn("🔍 Scan",  538, 32, 172, 30, Color3.fromRGB(22,44,78))
local scroll  = Instance.new("ScrollingFrame")
scroll.Size=UDim2.new(0,172,0,100); scroll.Position=UDim2.new(0,538,0,68)
scroll.BackgroundColor3=Color3.fromRGB(8,8,14); scroll.BorderSizePixel=0
scroll.ScrollBarThickness=3; scroll.CanvasSize=UDim2.new(0,0,0,0); scroll.Parent=main
Instance.new("UICorner",scroll).CornerRadius=UDim.new(0,5)
local ll=Instance.new("UIListLayout"); ll.SortOrder=Enum.SortOrder.LayoutOrder; ll.Parent=scroll

-- ─── EVENTOS ─────────────────────────────────────────────────────────────────

-- auto steal
btnSteal.MouseButton1Click:Connect(function()
    stealLoop = not stealLoop
    if stealLoop then
        btnSteal.Text             = "⏹ Parar"
        btnSteal.BackgroundColor3 = Color3.fromRGB(18,78,28)
        statusLbl.Text            = "● procurando..."
        task.spawn(function()
            while stealLoop do
                local best = findBestBrainrot()
                if best then
                    local _, data = getRarity(best.Name)
                    bestLbl.Text   = ("Melhor: %s %s"):format(data.icon, best.Name)
                    statusLbl.Text = ("● → %s"):format(best.Name)
                    doSteal(best)
                    repeat task.wait(0.2) until not flyConn or not stealLoop
                else
                    statusLbl.Text = "● sem brainrots"
                end
                task.wait(0.5)
            end
            statusLbl.Text            = "● idle"
            btnSteal.Text             = "🎯 Auto Steal"
            btnSteal.BackgroundColor3 = Color3.fromRGB(40,22,75)
        end)
    else
        stealLoop = false; clearFly()
        statusLbl.Text = "● parado"
        btnSteal.Text  = "🎯 Auto Steal"
        btnSteal.BackgroundColor3 = Color3.fromRGB(40,22,75)
    end
end)

btnBase.MouseButton1Click:Connect(function()
    findMyBase()
    statusLbl.Text = "● → base..."
    flyRoute(getBasePos(), function() statusLbl.Text = "● na base ✓" end)
end)

btnCenter.MouseButton1Click:Connect(function()
    statusLbl.Text = "● → centro..."
    flyRoute(getMapCenterPos(), function() statusLbl.Text = "● no centro ✓" end)
end)

btnGod.MouseButton1Click:Connect(function()
    godActive = not godActive
    if godActive then
        startGod()
        btnGod.Text="🛡️ Anti-All  ON"; btnGod.BackgroundColor3=Color3.fromRGB(18,95,38)
        statusLbl.Text="● anti-all ativo"
    else
        stopGod()
        btnGod.Text="🛡️ Anti-All  OFF"; btnGod.BackgroundColor3=Color3.fromRGB(80,18,18)
        statusLbl.Text="● anti-all off"
    end
end)

btnESP.MouseButton1Click:Connect(function()
    espActive = not espActive
    if espActive then
        buildESP()
        btnESP.Text="🔮 ESP  ON"; btnESP.BackgroundColor3=Color3.fromRGB(90,20,140)
        statusLbl.Text="● ESP ativo"
    else
        clearESP()
        btnESP.Text="🔮 ESP  OFF"; btnESP.BackgroundColor3=Color3.fromRGB(38,18,68)
        statusLbl.Text="● ESP off"
    end
end)

btnXRay.MouseButton1Click:Connect(function()
    xrayActive = not xrayActive
    if xrayActive then
        buildXRay()
        btnXRay.Text="👁️ X-Ray  ON"; btnXRay.BackgroundColor3=Color3.fromRGB(18,65,110)
        statusLbl.Text="● x-ray ativo"
    else
        clearXRay()
        btnXRay.Text="👁️ X-Ray  OFF"; btnXRay.BackgroundColor3=Color3.fromRGB(28,38,70)
        statusLbl.Text="● x-ray off"
    end
end)

local scanRunning = false
btnScan.MouseButton1Click:Connect(function()
    if scanRunning then return end
    scanRunning = true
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
            row.Size=UDim2.new(1,0,0,22); row.BackgroundTransparency=1
            row.Text="  defina CFG.GameId"; row.TextColor3=Color3.fromRGB(130,130,130)
            row.Font=Enum.Font.Gotham; row.TextSize=10
            row.TextXAlignment=Enum.TextXAlignment.Left; row.Parent=scroll
        else
            for i, srv in ipairs(servers) do
                local row = Instance.new("TextButton")
                row.Size=UDim2.new(1,-4,0,24)
                row.BackgroundColor3=Color3.fromRGB(18,10,38)
                row.BorderSizePixel=0
                row.Text=("  Srv%d | 👥%d"):format(i,#srv.players)
                row.TextColor3=Color3.fromRGB(200,200,220)
                row.Font=Enum.Font.Gotham; row.TextSize=10
                row.TextXAlignment=Enum.TextXAlignment.Left
                row.LayoutOrder=i; row.Parent=scroll
                Instance.new("UICorner",row).CornerRadius=UDim.new(0,4)
                row.MouseButton1Click:Connect(function()
                    if CFG.GameId ~= 0 then
                        TeleportSvc:TeleportToPlaceInstance(CFG.GameId, srv.id, lp)
                    end
                end)
                yOff = yOff + 26
            end
        end
        scroll.CanvasSize=UDim2.new(0,0,0,yOff)
        statusLbl.Text=("● %d servers"):format(#servers)
        scanRunning = false
    end)
end)

-- ─── LOOPS ───────────────────────────────────────────────────────────────────
RunService.Heartbeat:Connect(function()
    pcall(function()
        if hrp then
            local p = hrp.Position
            posLbl.Text = ("Pos: %.0f, %.0f, %.0f"):format(p.X,p.Y,p.Z)
        end
    end)
end)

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

-- ─── INIT ────────────────────────────────────────────────────────────────────
acSpoof()
task.spawn(function()
    task.wait(2)
    local b = findMyBase()
    statusLbl.Text = b
        and ("● idle | base: %s"):format(b.Name)
        or  "● idle | base: não encontrada"
end)

lp.CharacterAdded:Connect(function(c)
    char = c
    hum  = c:WaitForChild("Humanoid")
    hrp  = c:WaitForChild("HumanoidRootPart")
    -- reconecta playerAtt ao novo HRP
    pcall(function()
        playerAtt:Destroy()
        playerAtt = Instance.new("Attachment")
        playerAtt.Name = "ESPOrigin"
        playerAtt.Parent = hrp
        for _, t in ipairs(espObjects) do
            pcall(function() t.beam.Attachment0 = playerAtt end)
        end
    end)
    task.wait(1)
    acSpoof()
    findMyBase()
    if godActive then startGod() end
end)

print("[MAHI68] Brainrot AIO v5 carregado.")



