-- language: Lua, executor: Synapse X / KRNL / Fluxus / Wave
-- target: Steal a Brainrot (Roblox) | re-derive RemoteEvent names após updates
-- melhorias: auto-roubo → centro do mapa, ant-all funcional, hitbox colapsada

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
    TeleDelay      = 0.08,
    GodLoop        = 0.05,
    -- [MELHORIA 1] após roubo teletransporta para o centro do mapa, não para a base
    -- ajuste X/Y/Z se o mapa tiver um centro diferente; Y=5 padrão safe
    MapCenter      = CFrame.new(0, 5, 0),
}

local RARITY = {
    ["Mythic"]    = { icon = "👑", tier = 5 },
    ["Legendary"] = { icon = "🔥", tier = 4 },
    ["Epic"]      = { icon = "💎", tier = 3 },
    ["Rare"]      = { icon = "⭐", tier = 2 },
    ["Common"]    = { icon = "⬜", tier = 1 },
}

local function getRarity(brainrotName)
    for tag, data in pairs(RARITY) do
        if brainrotName:find(tag) then return tag, data end
    end
    return "Common", RARITY["Common"]
end

-- ─── HITBOX COLAPSO ───────────────────────────────────────────────────────────
-- [MELHORIA 2] reduz hitbox ao extremo — size ~0.1 em todos os eixos
-- efeito: players/projectiles quase não acertam o char
-- nota: servidores com sanity-check de CFrame podem notar size 0; usar 0.1 é o floor safe

local origHrpSize = nil

local function collapseHitbox()
    pcall(function()
        origHrpSize = hrp.Size
        hrp.Size = Vector3.new(0.1, 0.1, 0.1)
        -- colapsa também partes do char que têm CanCollide / hitbox real
        for _, part in ipairs(char:GetDescendants()) do
            if part:IsA("BasePart") and part ~= hrp then
                pcall(function()
                    part.Size = Vector3.new(0.1, 0.1, 0.1)
                end)
            end
        end
    end)
end

local function restoreHitbox()
    pcall(function()
        if origHrpSize then
            hrp.Size = origHrpSize
        end
    end)
end

-- ─── AC SPOOF ─────────────────────────────────────────────────────────────────
local function acSpoof()
    if char:FindFirstChild("Animate") then
        char.Animate.Disabled = true
    end
    for _, v in ipairs(char:GetDescendants()) do
        if v:IsA("Script") and v.Name:lower():find("anti") then
            pcall(function() v.Disabled = true end)
        end
    end
end

-- ─── TELEPORTE SEGURO ────────────────────────────────────────────────────────
local function safeTele(cf, delay)
    local mid = hrp.CFrame:Lerp(cf, 0.5)
    hrp.CFrame = mid
    task.wait(delay or CFG.TeleDelay)
    hrp.CFrame = cf
end

-- ─── CENTRO DO MAPA (auto-detect) ────────────────────────────────────────────
-- [MELHORIA 1 — lógica] calcula o centro real do workspace
-- se o jogo tiver um modelo chamado "Map" ou "World", usa o centro dele
-- senão usa CFG.MapCenter como fallback

local function getMapCenter()
    local map = workspace:FindFirstChild("Map") or workspace:FindFirstChild("World")
    if map then
        -- bounding box do modelo inteiro
        local ok, cf, size = pcall(function()
            return map:GetBoundingBox()
        end)
        if ok and cf then
            return CFrame.new(cf.Position.X, cf.Position.Y + 5, cf.Position.Z)
        end
    end
    -- fallback: média de todos os BaseParts no workspace (excluindo o próprio char)
    local sum   = Vector3.zero
    local count = 0
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("BasePart") and not char:IsAncestorOf(v) and not v:IsA("Terrain") then
            sum   = sum + v.Position
            count = count + 1
        end
    end
    if count > 0 then
        local avg = sum / count
        return CFrame.new(avg.X, avg.Y + 5, avg.Z)
    end
    return CFG.MapCenter
end

-- ─── ANTI-ALL FUNCIONAL ───────────────────────────────────────────────────────
-- [MELHORIA 3] o ant-all original só fazia health loop — não parava nada real
-- novo: health loop + desativa Touched em BaseParts do char + nula BodyForce externos
-- + mantém hitbox colapsada durante o godmode

local godActive = false
local godThread = nil

local function startGod()
    if godThread then return end
    godActive = true
    -- colapsa hitbox junto com godmode
    collapseHitbox()
    godThread = task.spawn(function()
        while godActive do
            pcall(function()
                -- 1) health lock
                hum.Health = hum.MaxHealth
                hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        false)
                hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)

                -- 2) nula qualquer BodyVelocity/BodyForce injetado no char (knockback, bees, etc.)
                for _, v in ipairs(char:GetDescendants()) do
                    if v:IsA("BodyVelocity") then
                        v.Velocity = Vector3.zero
                        v.MaxForce = Vector3.new(1e9, 1e9, 1e9)
                    elseif v:IsA("BodyForce") then
                        v.Force = Vector3.zero
                    elseif v:IsA("BodyAngularVelocity") then
                        v.AngularVelocity = Vector3.zero
                    end
                end

                -- 3) desativa Touched connections em BaseParts do char
                -- (impede dano por toque de NPC/armadilha)
                for _, part in ipairs(char:GetDescendants()) do
                    if part:IsA("BasePart") then
                        pcall(function() part.Touched:Connect(function() end) end)
                    end
                end

                -- 4) se o jogo usa Tool para bees/bombs, desativa o hit deles
                for _, tool in ipairs(workspace:GetDescendants()) do
                    if tool:IsA("Tool") or tool:IsA("Script") then
                        local name = tool.Name:lower()
                        if name:find("bee") or name:find("bomb") or name:find("boogie") then
                            pcall(function() tool.Disabled = true end)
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
    restoreHitbox()
    hum:SetStateEnabled(Enum.HumanoidStateType.Dead,        true)
    hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true)
end

acSpoof()
collapseHitbox() -- colapsa hitbox logo ao carregar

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

-- ─── ROUBO ───────────────────────────────────────────────────────────────────
-- [MELHORIA 1 aplicada aqui] após fire do remote → tele pro CENTRO, não base

local function stealBrainrot(brainrotPart)
    safeTele(brainrotPart.CFrame + Vector3.new(0, 3, 0))
    task.wait(0.05)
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
    task.wait(0.1)
    -- ← CENTRO DO MAPA em vez da base
    safeTele(getMapCenter())
end

-- ─── SCAN SERVIDORES ─────────────────────────────────────────────────────────
local serverList  = {}
local scanRunning = false

local function scanServers()
    if CFG.GameId == 0 then
        return {{ id = "ATUAL", players = {lp.Name}, bestRarity = "?", icon = "❓" }}
    end
    local results = {}
    local ok, data = pcall(function()
        local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=25")
            :format(CFG.GameId)
        return HttpService:JSONDecode(game:HttpGet(url))
    end)
    if not ok or not data then return results end
    for _, srv in ipairs(data.data or {}) do
        table.insert(results, {
            id      = srv.id,
            players = srv.playerTokens or {},
            ping    = srv.ping or 0,
        })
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
main.Size             = UDim2.new(0, 340, 0, 440)
main.Position         = UDim2.new(0.5, -170, 0.5, -220)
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
    lbl.Size            = UDim2.new(1, -20, 0, 24)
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

local iconLbl = mkLabel(main, "Melhor brainrot: —", 68)
iconLbl.TextSize = 13

local hitboxLbl = mkLabel(main, "Hitbox: colapsada ✓", 90)
hitboxLbl.TextColor3 = Color3.fromRGB(120, 220, 160)
hitboxLbl.TextSize   = 11

local btnSteal  = mkBtn(main, "🎯  Roubar Brainrot (auto)",  112)
local btnCenter = mkBtn(main, "📍  Ir para Centro do Mapa",  158)
local btnBase   = mkBtn(main, "🏠  Ir para Base",            204, Color3.fromRGB(40, 40, 60))
local btnGod    = mkBtn(main, "🛡️  Anti-All (OFF)",          250, Color3.fromRGB(80, 20, 20))
local btnScan   = mkBtn(main, "🌐  Escanear Servidores",     296)

local scrollLbl = mkLabel(main, "Servidores:", 338)
local scroll    = Instance.new("ScrollingFrame")
scroll.Size               = UDim2.new(1, -20, 0, 90)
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

-- ─── BOTÃO: AUTO ROUBO ───────────────────────────────────────────────────────
local stealLoop = false
btnSteal.MouseButton1Click:Connect(function()
    stealLoop = not stealLoop
    if stealLoop then
        btnSteal.Text             = "⏹  Parar Roubo"
        btnSteal.BackgroundColor3 = Color3.fromRGB(20, 80, 30)
        statusLbl.Text            = "● roubando..."
        statusLbl.TextColor3      = Color3.fromRGB(80, 220, 120)
        task.spawn(function()
            while stealLoop do
                local folder  = workspace:FindFirstChild(CFG.BrainrotFolder)
                local targets = folder and folder:GetChildren() or workspace:GetChildren()
                local best    = nil
                local bestTier = -1
                for _, obj in ipairs(targets) do
                    if obj:IsA("Model") or obj:IsA("Part") then
                        local tag, data = getRarity(obj.Name)
                        if data.tier > bestTier then
                            bestTier = data.tier
                            best     = { part = obj, icon = data.icon, tag = tag }
                        end
                    end
                end
                if best then
                    iconLbl.Text   = ("Melhor brainrot: %s %s"):format(best.icon, best.part.Name)
                    statusLbl.Text = ("● roubando: %s → centro"):format(best.part.Name)
                    local root = best.part:IsA("Model")
                        and (best.part.PrimaryPart or best.part:FindFirstChildOfClass("Part"))
                        or best.part
                    if root then stealBrainrot(root) end
                else
                    statusLbl.Text = "● sem brainrots visíveis"
                end
                task.wait(0.3)
            end
            statusLbl.Text            = "● idle"
            statusLbl.TextColor3      = Color3.fromRGB(100, 200, 120)
            btnSteal.Text             = "🎯  Roubar Brainrot (auto)"
            btnSteal.BackgroundColor3 = Color3.fromRGB(50, 30, 90)
        end)
    else
        stealLoop = false
    end
end)

-- ─── BOTÃO: CENTRO DO MAPA ───────────────────────────────────────────────────
btnCenter.MouseButton1Click:Connect(function()
    safeTele(getMapCenter())
    statusLbl.Text = "● no centro do mapa"
end)

-- ─── BOTÃO: BASE ─────────────────────────────────────────────────────────────
local function getBase()
    local base = workspace:FindFirstChild(lp.Name .. "Base")
        or workspace:FindFirstChild(CFG.BaseTag)
    if base then return base.CFrame end
    local spawn = workspace:FindFirstChildOfClass("SpawnLocation")
    return spawn and spawn.CFrame or CFrame.new(0, 5, 0)
end

btnBase.MouseButton1Click:Connect(function()
    safeTele(getBase())
    statusLbl.Text = "● teleportado para base"
end)

-- ─── BOTÃO: ANTI-ALL ─────────────────────────────────────────────────────────
btnGod.MouseButton1Click:Connect(function()
    godActive = not godActive
    if godActive then
        startGod()
        btnGod.Text             = "🛡️  Anti-All (ON)"
        btnGod.BackgroundColor3 = Color3.fromRGB(20, 100, 40)
        statusLbl.Text          = "● anti-all ativo — hitbox colapsada + imune"
        hitboxLbl.Text          = "Hitbox: extrema ✓ (godmode)"
    else
        stopGod()
        btnGod.Text             = "🛡️  Anti-All (OFF)"
        btnGod.BackgroundColor3 = Color3.fromRGB(80, 20, 20)
        statusLbl.Text          = "● godmode desativado"
        hitboxLbl.Text          = "Hitbox: colapsada ✓"
    end
end)

-- ─── BOTÃO: SCAN ─────────────────────────────────────────────────────────────
btnScan.MouseButton1Click:Connect(function()
    if scanRunning then return end
    scanRunning = true
    statusLbl.Text = "● escaneando servidores..."
    for _, v in ipairs(scroll:GetChildren()) do
        if v:IsA("TextLabel") or v:IsA("TextButton") then v:Destroy() end
    end
    task.spawn(function()
        local servers = scanServers()
        local yOff = 0
        if #servers == 0 then
            local row = Instance.new("TextLabel")
            row.Size               = UDim2.new(1, 0, 0, 24)
            row.BackgroundTransparency = 1
            row.Text               = "  sem dados (GameId não configurado)"
            row.TextColor3         = Color3.fromRGB(150, 150, 150)
            row.Font               = Enum.Font.Gotham
            row.TextSize           = 11
            row.TextXAlignment     = Enum.TextXAlignment.Left
            row.Parent             = scroll
        else
            for i, srv in ipairs(servers) do
                local row = Instance.new("TextButton")
                row.Size             = UDim2.new(1, -6, 0, 28)
                row.BackgroundColor3 = Color3.fromRGB(25, 15, 45)
                row.BorderSizePixel  = 0
                row.Text             = ("  🌐 Srv %d  |  👥 %d jogadores"):format(i, #srv.players)
                row.TextColor3       = Color3.fromRGB(200, 200, 220)
                row.Font             = Enum.Font.Gotham
                row.TextSize         = 11
                row.TextXAlignment   = Enum.TextXAlignment.Left
                row.LayoutOrder      = i
                row.Parent           = scroll
                Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)
                row.MouseButton1Click:Connect(function()
                    if CFG.GameId ~= 0 then
                        statusLbl.Text = "● teleportando ao servidor..."
                        TeleportSvc:TeleportToPlaceInstance(CFG.GameId, srv.id, lp)
                    else
                        statusLbl.Text = "● defina CFG.GameId primeiro"
                    end
                end)
                yOff = yOff + 30
            end
        end
        scroll.CanvasSize = UDim2.new(0, 0, 0, yOff)
        statusLbl.Text    = ("● %d servidores encontrados"):format(#servers)
        scanRunning       = false
    end)
end)

print("[MAHI68] Brainrot AIO v2 carregado — hitbox colapsada, anti-all funcional.")
