-- language: Lua, executor: Xeno / Synapse X / KRNL
-- target: Steal a Brainrot (Roblox)
-- v3: movimento por voo (BodyVelocity), ant-all agressivo, hitbox colapsada

local Players           = game:GetService("Players")
local TeleportSvc       = game:GetService("TeleportService")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService       = game:GetService("HttpService")
local lp                = Players.LocalPlayer
local char              = lp.Character or lp.CharacterAdded:Wait()
local hum               = char:WaitForChild("Humanoid")
local hrp               = char:WaitForChild("HumanoidRootPart")

local CFG = {
    StealRemote    = "StealBrainrot",
    BaseTag        = "PlayerBase",
    BrainrotFolder = "Brainrots",
    GameId         = 0,
    FlySpeed       = 120,   -- studs/s no voo — aumenta se quiser mais rápido
    FlyArrival     = 8,     -- distância em studs para considerar "chegou"
    GodLoop        = 0.03,
}

-- ─── UTILS ───────────────────────────────────────────────────────────────────
local function getChar()
    char = lp.Character or lp.CharacterAdded:Wait()
    hum  = char:WaitForChild("Humanoid")
    hrp  = char:WaitForChild("HumanoidRootPart")
end

-- ─── HITBOX ──────────────────────────────────────────────────────────────────
local function collapseHitbox()
    pcall(function()
        for _, p in ipairs(char:GetDescendants()) do
            if p:IsA("BasePart") then
                pcall(function() p.Size = Vector3.new(0.1, 0.1, 0.1) end)
            end
        end
    end)
end

-- ─── VOO ATÉ DESTINO ─────────────────────────────────────────────────────────
-- usa BodyVelocity + BodyGyro para voar até o ponto
-- compatível com jogos que bloqueiam CFrame direto no HRP

local flyBV  = nil
local flyBG  = nil
local flyConn = nil

local function clearFly()
    if flyConn then flyConn:Disconnect(); flyConn = nil end
    if flyBV   then flyBV:Destroy();   flyBV  = nil end
    if flyBG   then flyBG:Destroy();   flyBG  = nil end
    -- restaura gravidade
    if hum then
        hum.PlatformStand = false
    end
end

local function flyTo(targetPos, onArrival)
    getChar()
    clearFly()

    hum.PlatformStand = true  -- desliga animações e física padrão

    -- BodyVelocity para mover
    flyBV          = Instance.new("BodyVelocity")
    flyBV.MaxForce = Vector3.new(1e9, 1e9, 1e9)
    flyBV.Velocity = Vector3.zero
    flyBV.Parent   = hrp

    -- BodyGyro para manter upright e apontar pro destino
    flyBG             = Instance.new("BodyGyro")
    flyBG.MaxTorque   = Vector3.new(1e9, 1e9, 1e9)
    flyBG.D           = 100
    flyBG.P           = 1e4
    flyBG.CFrame      = hrp.CFrame
    flyBG.Parent       = hrp

    flyConn = RunService.Heartbeat:Connect(function()
        if not hrp or not hrp.Parent then clearFly(); return end

        local delta = targetPos - hrp.Position
        local dist  = delta.Magnitude

        if dist <= CFG.FlyArrival then
            clearFly()
            if onArrival then onArrival() end
            return
        end

        local dir      = delta.Unit
        flyBV.Velocity = dir * CFG.FlySpeed
        flyBG.CFrame   = CFrame.new(hrp.Position, hrp.Position + dir)
    end)
end

-- ─── BASE ────────────────────────────────────────────────────────────────────
local function getBasePos()
    -- tenta pelo nome do player primeiro
    local base = workspace:FindFirstChild(lp.Name .. "Base")
        or workspace:FindFirstChild(lp.Name .. "_Base")
        or workspace:FindFirstChild(lp.Name)
    if base then
        local p = base:IsA("Model") and base:GetModelCFrame().Position
            or (base:IsA("BasePart") and base.Position)
        if p then return p + Vector3.new(0, 5, 0) end
    end
    -- varredura por tag
    for _, v in ipairs(workspace:GetDescendants()) do
        local n = v.Name:lower()
        if (n:find("base") or n:find("spawn")) and
           (n:find(lp.Name:lower()) or v:FindFirstChild(lp.Name)) then
            if v:IsA("BasePart") or v:IsA("Model") then
                local cf = v:IsA("Model") and v:GetModelCFrame() or v.CFrame
                return cf.Position + Vector3.new(0, 5, 0)
            end
        end
    end
    -- SpawnLocation padrão
    local sp = workspace:FindFirstChildOfClass("SpawnLocation")
    return sp and sp.Position + Vector3.new(0, 5, 0) or Vector3.new(0, 10, 0)
end

-- ─── CENTRO DO MAPA ──────────────────────────────────────────────────────────
local function getMapCenterPos()
    local map = workspace:FindFirstChild("Map") or workspace:FindFirstChild("World")
    if map then
        local ok, cf = pcall(function() return map:GetBoundingBox() end)
        if ok and cf then return Vector3.new(cf.Position.X, cf.Position.Y + 8, cf.Position.Z) end
    end
    local sum, count = Vector3.zero, 0
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("BasePart") and not char:IsAncestorOf(v) and not v:IsA("Terrain") then
            sum   = sum + v.Position
            count = count + 1
        end
    end
    if count > 0 then
        local avg = sum / count
        return Vector3.new(avg.X, avg.Y + 8, avg.Z)
    end
    return Vector3.new(0, 10, 0)
end

-- ─── AC SPOOF ────────────────────────────────────────────────────────────────
local function acSpoof()
    pcall(function()
        if char:FindFirstChild("Animate") then
            char.Animate.Disabled = true
        end
        for _, v in ipairs(char:GetDescendants()) do
            if v:IsA("Script") and v.Name:lower():find("anti") then
                pcall(function() v.Disabled = true end)
            end
        end
    end)
end

-- ─── ANTI-ALL ────────────────────────────────────────────────────────────────
-- lógica: o jogo aplica dano/knockback via:
--   a) scripts que inserem BodyVelocity/BodyForce no char
--   b) RemoteEvents que setam Health server-side
--   c) Tool scripts (bees, bombs)
-- solução local: loop agressivo nulifica tudo que chega no char
-- Health server-side não dá pra bloquear client-only — mas o loop de regen cobre

local godActive = false
local godThread = nil

local function startGod()
    if godThread then return end
    godActive = true
    collapseHitbox()

    godThread = task.spawn(function()
        while godActive do
            pcall(function()
                -- regen health
                hum.Health = hum.MaxHealth
                hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        false)
                hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
                hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll,     false)

                -- nula física injetada
                for _, v in ipairs(char:GetDescendants()) do
                    if v:IsA("BodyVelocity") and v ~= flyBV then
                        v.Velocity = Vector3.zero
                        v.MaxForce = Vector3.new(1e9,1e9,1e9)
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

                -- desativa scripts de bee/bomb/boogie que chegam perto
                for _, obj in ipairs(workspace:GetDescendants()) do
                    local n = obj.Name:lower()
                    if obj:IsA("Script") or obj:IsA("LocalScript") then
                        if n:find("bee") or n:find("bomb") or n:find("boogie") or n:find("damage") then
                            pcall(function() obj.Disabled = true end)
                        end
                    end
                    -- destroi Part de projétil perto do char
                    if obj:IsA("BasePart") and not char:IsAncestorOf(obj) then
                        local ok, dist = pcall(function()
                            return (obj.Position - hrp.Position).Magnitude
                        end)
                        if ok and dist < 6 then
                            local nm = obj.Name:lower()
                            if nm:find("bee") or nm:find("bomb") or nm:find("proj") or nm:find("boogie") then
                                pcall(function() obj:Destroy() end)
                            end
                        end
                    end
                end

                -- mantém hitbox colapsada
                for _, p in ipairs(char:GetDescendants()) do
                    if p:IsA("BasePart") then
                        pcall(function()
                            if p.Size.Magnitude > 0.2 then
                                p.Size = Vector3.new(0.1, 0.1, 0.1)
                            end
                        end)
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
    hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        true)
    hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true)
    hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll,     true)
end

acSpoof()
collapseHitbox()

lp.CharacterAdded:Connect(function(c)
    char = c
    hum  = c:WaitForChild("Humanoid")
    hrp  = c:WaitForChild("HumanoidRootPart")
    task.wait(1)
    acSpoof()
    collapseHitbox()
    if godActive then startGod() end
end)

-- ─── REMOTE STEAL ────────────────────────────────────────────────────────────
local stealRemote = nil
pcall(function()
    stealRemote = ReplicatedStorage:WaitForChild("Remotes", 5)
        :WaitForChild(CFG.StealRemote, 5)
end)

local function fireSteall(brainrotPart)
    if stealRemote then
        pcall(function() stealRemote:FireServer(brainrotPart) end)
    else
        for _, v in ipairs(ReplicatedStorage:GetDescendants()) do
            if v:IsA("RemoteEvent") and
               (v.Name:lower():find("steal") or v.Name:lower():find("grab")) then
                pcall(function() v:FireServer(brainrotPart) end)
            end
        end
    end
end

-- ─── ROUBO PRINCIPAL ─────────────────────────────────────────────────────────
-- voa até o brainrot → fire remote → voa de volta para a base

local function stealBrainrot(brainrotPart)
    local root = brainrotPart:IsA("Model")
        and (brainrotPart.PrimaryPart or brainrotPart:FindFirstChildOfClass("Part"))
        or brainrotPart
    if not root then return end

    local targetPos = root.Position + Vector3.new(0, 4, 0)

    flyTo(targetPos, function()
        task.wait(0.05)
        fireSteall(root)
        task.wait(0.1)
        -- após roubar, voa para a base
        flyTo(getBasePos())
    end)
end

-- ─── SCAN SERVIDORES ─────────────────────────────────────────────────────────
local scanRunning = false
local function scanServers()
    if CFG.GameId == 0 then
        return {{ id = "ATUAL", players = {lp.Name} }}
    end
    local results = {}
    local ok, data = pcall(function()
        return HttpService:JSONDecode(
            game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=25")
                :format(CFG.GameId))
        )
    end)
    if not ok or not data then return results end
    for _, srv in ipairs(data.data or {}) do
        table.insert(results, { id = srv.id, players = srv.playerTokens or {}, ping = srv.ping or 0 })
    end
    return results
end

-- ─── GUI ─────────────────────────────────────────────────────────────────────
local sg = Instance.new("ScreenGui")
sg.Name           = "BrainrotAIO"
sg.ResetOnSpawn   = false
sg.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
sg.Parent         = (gethui and gethui()) or lp.PlayerGui

local main = Instance.new("Frame")
main.Size             = UDim2.new(0, 340, 0, 460)
main.Position         = UDim2.new(0.5, -170, 0.5, -230)
main.BackgroundColor3 = Color3.fromRGB(14, 14, 20)
main.BorderSizePixel  = 0
main.Active           = true
main.Draggable        = true
main.Parent           = sg
Instance.new("UICorner", main).CornerRadius = UDim.new(0, 10)

local titleBar = Instance.new("Frame")
titleBar.Size             = UDim2.new(1, 0, 0, 36)
titleBar.BackgroundColor3 = Color3.fromRGB(30, 20, 60)
titleBar.BorderSizePixel  = 0
titleBar.Parent           = main
Instance.new("UICorner", titleBar).CornerRadius = UDim.new(0, 10)

local titleLbl = Instance.new("TextLabel")
titleLbl.Size            = UDim2.new(1, -10, 1, 0)
titleLbl.Position        = UDim2.new(0, 10, 0, 0)
titleLbl.BackgroundTransparency = 1
titleLbl.Text            = "👑  Brainrot AIO  |  MAHI68"
titleLbl.TextColor3      = Color3.fromRGB(220, 180, 255)
titleLbl.Font            = Enum.Font.GothamBold
titleLbl.TextSize        = 14
titleLbl.TextXAlignment  = Enum.TextXAlignment.Left
titleLbl.Parent          = titleBar

local function mkBtn(parent, txt, posY, color)
    local btn = Instance.new("TextButton")
    btn.Size             = UDim2.new(1, -20, 0, 36)
    btn.Position         = UDim2.new(0, 10, 0, posY)
    btn.BackgroundColor3 = color or Color3.fromRGB(50, 30, 90)
    btn.BorderSizePixel  = 0
    btn.Text             = txt
    btn.TextColor3       = Color3.fromRGB(255, 255, 255)
    btn.Font             = Enum.Font.GothamSemibold
    btn.TextSize         = 13
    btn.Parent           = parent
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 7)
    return btn
end

local function mkLabel(parent, txt, posY)
    local lbl = Instance.new("TextLabel")
    lbl.Size            = UDim2.new(1, -20, 0, 22)
    lbl.Position        = UDim2.new(0, 10, 0, posY)
    lbl.BackgroundTransparency = 1
    lbl.Text            = txt
    lbl.TextColor3      = Color3.fromRGB(180, 180, 200)
    lbl.Font            = Enum.Font.Gotham
    lbl.TextSize        = 12
    lbl.TextXAlignment  = Enum.TextXAlignment.Left
    lbl.Parent          = parent
    return lbl
end

local statusLbl = mkLabel(main, "● idle", 44)
statusLbl.TextColor3 = Color3.fromRGB(100, 200, 120)

local iconLbl   = mkLabel(main, "Melhor brainrot: —", 66)
iconLbl.TextSize = 13

local hitboxLbl = mkLabel(main, "Hitbox: colapsada ✓", 88)
hitboxLbl.TextColor3 = Color3.fromRGB(120, 220, 160)
hitboxLbl.TextSize   = 11

local btnSteal  = mkBtn(main, "🎯  Auto Roubar (voa até + volta pra base)", 110)
local btnBase   = mkBtn(main, "🏠  Voar para Base",   156)
local btnCenter = mkBtn(main, "📍  Voar para Centro", 202, Color3.fromRGB(40, 40, 70))
local btnGod    = mkBtn(main, "🛡️  Anti-All (OFF)",   248, Color3.fromRGB(80, 20, 20))
local btnScan   = mkBtn(main, "🌐  Escanear Servers", 294)

local scrollLbl = mkLabel(main, "Servidores:", 338)
local scroll    = Instance.new("ScrollingFrame")
scroll.Size               = UDim2.new(1, -20, 0, 100)
scroll.Position           = UDim2.new(0, 10, 0, 356)
scroll.BackgroundColor3   = Color3.fromRGB(10, 10, 16)
scroll.BorderSizePixel    = 0
scroll.ScrollBarThickness  = 4
scroll.CanvasSize          = UDim2.new(0, 0, 0, 0)
scroll.Parent              = main
Instance.new("UICorner", scroll).CornerRadius = UDim.new(0, 6)
local listLayout = Instance.new("UIListLayout")
listLayout.SortOrder = Enum.SortOrder.LayoutOrder
listLayout.Parent    = scroll

-- ─── EVENTOS DOS BOTÕES ───────────────────────────────────────────────────────
local stealLoop = false
btnSteal.MouseButton1Click:Connect(function()
    stealLoop = not stealLoop
    if stealLoop then
        btnSteal.Text             = "⏹  Parar Roubo"
        btnSteal.BackgroundColor3 = Color3.fromRGB(20, 80, 30)
        statusLbl.Text            = "● procurando brainrots..."
        statusLbl.TextColor3      = Color3.fromRGB(80, 220, 120)
        task.spawn(function()
            while stealLoop do
                local folder  = workspace:FindFirstChild(CFG.BrainrotFolder)
                local targets = folder and folder:GetChildren() or workspace:GetChildren()
                local best, bestTier = nil, -1
                local RARITY = {
                    Mythic={tier=5},Legendary={tier=4,icon="🔥"},
                    Epic={tier=3,icon="💎"},Rare={tier=2,icon="⭐"},Common={tier=1,icon="⬜"}
                }
                for _, obj in ipairs(targets) do
                    if obj:IsA("Model") or obj:IsA("BasePart") then
                        for tag, data in pairs(RARITY) do
                            if obj.Name:find(tag) and data.tier > bestTier then
                                bestTier = data.tier
                                best     = { part=obj, icon=data.icon or "👑", tag=tag }
                            end
                        end
                    end
                end
                if best then
                    iconLbl.Text   = ("Melhor: %s %s"):format(best.icon, best.part.Name)
                    statusLbl.Text = ("● voando → %s"):format(best.part.Name)
                    stealBrainrot(best.part)
                    -- espera o voo terminar antes do próximo ciclo
                    repeat task.wait(0.2) until not flyConn
                else
                    statusLbl.Text = "● sem brainrots visíveis"
                end
                task.wait(0.5)
            end
            statusLbl.Text            = "● idle"
            statusLbl.TextColor3      = Color3.fromRGB(100, 200, 120)
            btnSteal.Text             = "🎯  Auto Roubar (voa até + volta pra base)"
            btnSteal.BackgroundColor3 = Color3.fromRGB(50, 30, 90)
        end)
    else
        stealLoop = false
        clearFly()
    end
end)

btnBase.MouseButton1Click:Connect(function()
    statusLbl.Text = "● voando para base..."
    flyTo(getBasePos(), function()
        statusLbl.Text = "● na base"
    end)
end)

btnCenter.MouseButton1Click:Connect(function()
    statusLbl.Text = "● voando para centro..."
    flyTo(getMapCenterPos(), function()
        statusLbl.Text = "● no centro"
    end)
end)

btnGod.MouseButton1Click:Connect(function()
    godActive = not godActive
    if godActive then
        startGod()
        btnGod.Text             = "🛡️  Anti-All (ON)"
        btnGod.BackgroundColor3 = Color3.fromRGB(20, 100, 40)
        statusLbl.Text          = "● anti-all ativo"
        hitboxLbl.Text          = "Hitbox: extrema ✓ + anti-all ON"
    else
        stopGod()
        btnGod.Text             = "🛡️  Anti-All (OFF)"
        btnGod.BackgroundColor3 = Color3.fromRGB(80, 20, 20)
        statusLbl.Text          = "● anti-all off"
        hitboxLbl.Text          = "Hitbox: colapsada ✓"
    end
end)

btnScan.MouseButton1Click:Connect(function()
    if scanRunning then return end
    scanRunning = true
    statusLbl.Text = "● escaneando..."
    for _, v in ipairs(scroll:GetChildren()) do
        if v:IsA("TextLabel") or v:IsA("TextButton") then v:Destroy() end
    end
    task.spawn(function()
        local servers = scanServers()
        local yOff = 0
        if #servers == 0 then
            local row = Instance.new("TextLabel")
            row.Size               = UDim2.new(1,0,0,24)
            row.BackgroundTransparency = 1
            row.Text               = "  sem dados (defina CFG.GameId)"
            row.TextColor3         = Color3.fromRGB(150,150,150)
            row.Font               = Enum.Font.Gotham
            row.TextSize           = 11
            row.TextXAlignment     = Enum.TextXAlignment.Left
            row.Parent             = scroll
        else
            for i, srv in ipairs(servers) do
                local row = Instance.new("TextButton")
                row.Size             = UDim2.new(1,-6,0,28)
                row.BackgroundColor3 = Color3.fromRGB(25,15,45)
                row.BorderSizePixel  = 0
                row.Text             = ("  🌐 Srv %d  |  👥 %d jogadores"):format(i, #srv.players)
                row.TextColor3       = Color3.fromRGB(200,200,220)
                row.Font             = Enum.Font.Gotham
                row.TextSize         = 11
                row.TextXAlignment   = Enum.TextXAlignment.Left
                row.LayoutOrder      = i
                row.Parent           = scroll
                Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)
                row.MouseButton1Click:Connect(function()
                    if CFG.GameId ~= 0 then
                        statusLbl.Text = "● teleportando..."
                        TeleportSvc:TeleportToPlaceInstance(CFG.GameId, srv.id, lp)
                    else
                        statusLbl.Text = "● defina CFG.GameId primeiro"
                    end
                end)
                yOff = yOff + 30
            end
        end
        scroll.CanvasSize = UDim2.new(0, 0, 0, yOff)
        statusLbl.Text    = ("● %d servidores"):format(#servers)
        scanRunning       = false
    end)
end)

print("[MAHI68] Brainrot AIO v3 — voo ativo, anti-all agressivo.")
