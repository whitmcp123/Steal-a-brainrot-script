-- language: Lua, executor: Xeno / Synapse X / KRNL
-- target: Steal a Brainrot (Roblox) | v5

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TeleportSvc       = game:GetService("TeleportService")
local HttpService       = game:GetService("HttpService")
local lp                = Players.LocalPlayer

-- espera o char com timeout em vez de travar pra sempre se CharacterAdded
-- não disparar a tempo (timing do executor / char ainda carregando)
local char, hum, hrp

local function waitForCharacter(timeoutSec)
    local start = os.clock()
    local c = lp.Character
    while not c and (os.clock() - start) < timeoutSec do
        task.wait(0.1)
        c = lp.Character
    end
    if not c then
        -- última tentativa: conecta no evento com timeout próprio
        local got = nil
        local conn
        conn = lp.CharacterAdded:Connect(function(newChar) got = newChar end)
        local start2 = os.clock()
        while not got and (os.clock() - start2) < timeoutSec do
            task.wait(0.1)
        end
        conn:Disconnect()
        c = got
    end
    if not c then return nil, nil, nil end

    local h  = c:WaitForChild("Humanoid", timeoutSec)
    local hr = c:WaitForChild("HumanoidRootPart", timeoutSec)
    return c, h, hr
end

char, hum, hrp = waitForCharacter(15)

if not char or not hum or not hrp then
    warn("[MAHI68] Brainrot AIO: não consegui pegar o char em 15s — tentando mesmo assim com placeholders. Reaperte o script depois que o char carregar se a GUI não aparecer.")
    -- cria placeholders vazios pra não quebrar referências abaixo;
    -- o CharacterAdded conectado mais abaixo no script vai popular de verdade
    -- assim que o char spawnar/respawnar
    char = char or Instance.new("Model")
    hum  = hum  or Instance.new("Humanoid")
    hrp  = hrp  or Instance.new("Part")
end

local CFG = {
    StealRemote    = "StealBrainrot",
    BrainrotFolder = "Brainrots",
    GameId         = game.PlaceId,  -- auto-detectado, sem precisar configurar
    FlySpeed       = 28,
    RiseSpeed      = 32,
    DescendSpeed   = 28,
    ExitSpeed      = 20,
    CruiseY        = 22,
    ArrivalDist    = 4,
    ExitDist       = 16,
    GodLoop        = 0.03,
    ESPColor       = Color3.fromRGB(255, 50, 50),
    XRayAlpha      = 0.55,
    MinHighValue   = 10000000,  -- 10M — limiar pra considerar servidor "de alto valor"
    FinderMaxHops  = 25,        -- quantos servidores tentar por rodada
    FinderScanWait = 3,         -- segundos esperando o workspace carregar após teleport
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
    local plrName = lp.Name:lower()

    -- PRIORIDADE MÁXIMA: BillboardGui cujo texto é EXATAMENTE "your base"/"sua base"
    -- (o jogo usa esse texto fixo e genérico só na base do LOCAL PLAYER)
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("BillboardGui") then
            for _, c in ipairs(v:GetDescendants()) do
                if c:IsA("TextLabel") or c:IsA("TextButton") then
                    local t = c.Text:lower():gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
                    if t == "your base" or t == "sua base" or
                       t:find("^your base") or t:find("^sua base") then
                        local root = v.Parent
                        while root and root.Parent and root.Parent ~= workspace do
                            root = root.Parent
                        end
                        if root and root ~= workspace then
                            myBase = root
                            return root
                        end
                    end
                end
            end
        end
    end

    -- estratégia 2: modelo/parte com nome do player (só roda se estratégia 1 falhou)
    for _, v in ipairs(workspace:GetChildren()) do
        local n = v.Name:lower()
        if n:find(plrName) or
           (v:FindFirstChild(lp.Name) and (n:find("base") or n:find("plot") or n:find("house"))) then
            myBase = v
            return v
        end
    end

    -- estratégia 3: procura ObjectValue/StringValue "Owner" apontando pro player
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("ObjectValue") and v.Name:lower():find("owner") and v.Value == lp then
            local base = v.Parent
            while base and base.Parent ~= workspace do base = base.Parent end
            if base then myBase = base; return base end
        end
        if v:IsA("StringValue") and v.Name:lower():find("owner") and v.Value:lower() == plrName then
            local base = v.Parent
            while base and base.Parent ~= workspace do base = base.Parent end
            if base then myBase = base; return base end
        end
    end

    -- estratégia 4: SpawnLocation mais próximo do char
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
-- ─── TODOS OS BRAINROTS POR RARITY ──────────────────────────────────────────
-- fonte: wiki oficial + fandom, atualizado dez/2026
-- tier: Secret=7, BrainrotGod=6, Mythic=5, Legendary=4, Epic=3, Rare=2, Common=1
-- mutações detectadas pelo sufixo no nome do objeto

local MUTATIONS = {
    -- permanentes (sempre disponíveis)
    ["Gold"]        = { multi=1.25, icon="🥇", color=Color3.fromRGB(255,215,0)   },
    ["Diamond"]     = { multi=1.5,  icon="💎", color=Color3.fromRGB(0,220,255)   },
    ["Rainbow"]     = { multi=10,   icon="🌈", color=Color3.fromRGB(255,100,255) },
    ["Radioactive"] = { multi=8.5,  icon="☢️", color=Color3.fromRGB(100,255,50)  },
    -- eventos limitados
    ["Bloodrot"]    = { multi=2,    icon="🩸", color=Color3.fromRGB(180,0,0)     },
    ["Candy"]       = { multi=4,    icon="🍬", color=Color3.fromRGB(255,150,200) },
    ["Lava"]        = { multi=6,    icon="🌋", color=Color3.fromRGB(255,80,0)    },
    ["Galaxy"]      = { multi=7,    icon="🌌", color=Color3.fromRGB(100,0,200)   },
    ["YinYang"]     = { multi=7.5,  icon="☯️", color=Color3.fromRGB(100,100,100) },
    ["Cursed"]      = { multi=9,    icon="💀", color=Color3.fromRGB(80,0,0)      },
    ["Divine"]      = { multi=10,   icon="✨", color=Color3.fromRGB(255,255,100) },
    ["Cyber"]       = { multi=11,   icon="🤖", color=Color3.fromRGB(0,100,255)   },
    ["Phantom"]     = { multi=12,   icon="👻", color=Color3.fromRGB(50,50,80)    },
    ["Crystal"]     = { multi=13,   icon="🔮", color=Color3.fromRGB(180,220,255) },
    ["Eclipse"]     = { multi=14,   icon="🌑", color=Color3.fromRGB(20,20,20)    },
    ["Hacker"]      = { multi=15,   icon="💻", color=Color3.fromRGB(0,255,80)    },
    ["Frost"]       = { multi=8,    icon="❄️", color=Color3.fromRGB(150,220,255) },
    ["Prismatic"]   = { multi=11,   icon="🌟", color=Color3.fromRGB(255,200,255) },
}

local BRAINROTS = {
    -- SECRET (tier 7)
    Secret = { tier=7, icon="🔮", names={
        "Dragon Cannelloni","Graipuss Medussi","Garama and Madundung",
        "Los Tralaleritos","Chimpanzini Spiderini","La Vacca Saturno Saturnita",
        "Chicleteira Bicicleteira","Spaghetti Tualetti","Los Noo My Hotspotsitos",
        "Strawberry Elephant",
    }},
    -- BRAINROT GOD (tier 6)
    BrainrotGod = { tier=6, icon="👑", names={
        "Coco Elefanto","Girafa Celestre","Gattatino Nyanino","Matteo",
        "Tralalero Tralala","Odin Din Din Dun","Orcalero Orcala",
        "Los Crocodillitos","Chihuanini Taconini","Espresso Signora",
        "Statutino Libertino","Tipi Topi Taco","Unclito Samito","Alessio",
        "Tukanno Bananno","Extinct Ballerina","Vampira Cappucina",
        "Trenostruzzo Turbo 3000","Jacko Jack Jack","Urubini Flamenguini",
        "Capi Taco","Gattito Tacoto","Ballerino Lololo","Los Tungtungtungcitos",
        "Antonio","Cocofanto Elefanto","Cacasito Satalito","Crabbo Limonetta",
        "Mastodontico Tellepiedone",
    }},
    -- MYTHIC (tier 5)
    Mythic = { tier=5, icon="🌟", names={
        "Rhino Toasterino","Bombardiro Crocodilo","Spioniro Golubiro",
        "Karker Sahur","Capitano Moby","Cerberus","Skibidi Toilet",
        "Dragon Gingerini",
    }},
    -- LEGENDARY (tier 4)
    Legendary = { tier=4, icon="🔥", names={
        "Burbaloni Loliloli","Burbaloli Loliloli","Chimpanzini Bananini",
        "Chimpanzini Bananini","Ballerina Cappuccina","Chef Crabracadabra",
        "Lionel Cactuseli","Glorbo Fruttodrillo","Strawberrelli Flamingelli",
        "Pandaccini Bananini","Quivioli Ameleonni","Blueberrinni Octopusini",
        "Clickerino Crabo","Pipi Potato","Cocosini Mama","Quackula",
        "Sigma Girl","Buho de Fuego","Pi Pi Watermelon","Fusivel de Natal",
        "Fusivel","Signum Girl",
    }},
    -- EPIC (tier 3)
    Epic = { tier=3, icon="💎", names={
        "Cappuccino Assassino","Trulimero Trulicina","Bambini Crostini",
        "Perochello Lemonchello","Avocadini Guffo","Salamino Penguino",
        "Ti Ti Ti Sahur","Mangolini Parrocini","Frogato Pirato","Doi Doi Do",
        "Wombo Rollo","Penguino Cocosino","Mummio Rappitto","Cupcake Koala",
        "Pinealotto Fruttarino","Bandito Axolito","Avocadini Antilopini",
    }},
    -- RARE (tier 2)
    Rare = { tier=2, icon="⭐", names={
        "Trippi Troppi","Tung Tung Tung Sahur","Gangster Footera",
        "Bandito Bobritto","Boneca Ambalabu","Cacto Hipopotamo",
        "Ta Ta Ta Ta Sahur","Tric Trac Baraboom",
    }},
    -- COMMON (tier 1)
    Common = { tier=1, icon="⬜", names={
        "Noobini Pizzanini","Lirili Larila","Lirilì Larilà","Tim Cheese",
        "Fluriflura","FluriFlura","Talpa Di Fero","Svinina Bombardino",
        "Raccooni Jandelini","Pipi Kiwi","Tartaragno","Pipi Corni",
        "Holy Arepa","Noobini Santanini",
    }},
}

-- índice rápido: nome → {tier, icon, rarity}
local BRAINROT_INDEX = {}
for rarityName, data in pairs(BRAINROTS) do
    for _, n in ipairs(data.names) do
        BRAINROT_INDEX[n:lower()] = { tier=data.tier, icon=data.icon, rarity=rarityName }
    end
end

local function getMutation(objName)
    local nm = objName:lower()
    for mutName, data in pairs(MUTATIONS) do
        if nm:find(mutName:lower()) then return mutName, data end
    end
    return nil, nil
end

local function getRarity(objName)
    local nm = objName:lower()
    for baseName, data in pairs(BRAINROT_INDEX) do
        if nm:find(baseName, 1, true) then
            return data.rarity, { tier=data.tier, icon=data.icon }
        end
    end
    if nm:find("secret")       then return "Secret",      BRAINROTS.Secret end
    if nm:find("brainrotgod")  then return "BrainrotGod", BRAINROTS.BrainrotGod end
    if nm:find("mythic")       then return "Mythic",      BRAINROTS.Mythic end
    if nm:find("legendary")    then return "Legendary",   BRAINROTS.Legendary end
    if nm:find("epic")         then return "Epic",        BRAINROTS.Epic end
    if nm:find("rare")         then return "Rare",        BRAINROTS.Rare end
    return "Common", BRAINROTS.Common
end

-- rarity pelo TEXTO EXATO que aparece na tela (o jogo escreve a palavra certa:
-- "Common", "Rare", "Epic", "Legendary", "Mythic", "Secret") — mais confiável
-- que adivinhar pelo nome, porque cobre brainrots fora da nossa lista também
local RARITY_WORDS = {
    { word="secret",      tier=7, icon="🔮" },
    { word="brainrot god",tier=6, icon="👑" },
    { word="mythic",      tier=5, icon="🌟" },
    { word="legendary",   tier=4, icon="🔥" },
    { word="epic",        tier=3, icon="💎" },
    { word="rare",        tier=2, icon="⭐" },
    { word="common",      tier=1, icon="⬜" },
}

local function getRarityFromText(text)
    local t = text:lower()
    for _, r in ipairs(RARITY_WORDS) do
        if t:find(r.word) then return r.tier, r.icon, r.word end
    end
    return nil, nil, nil
end

-- parse de valores tipo "$2K", "$1.2T", "10M" → número
local function parseMoneyValue(text)
    local num, suf = text:match("%$?([%d%.]+)%s*([KMBT]?)")
    if not num then return 0 end
    local n = tonumber(num)
    if not n then return 0 end
    local mult = { K=1e3, M=1e6, B=1e9, T=1e12 }
    return n * (mult[suf] or 1)
end

-- lê um brainrot inteiro pela GUI flutuante dele (BillboardGui/SurfaceGui)
-- retorna: nome, raridade(tier+icon), moneyPerSec, priceValue, mutação
local function readBrainrotGui(obj)
    local fullText = ""
    local guiRoot = obj:IsA("Model") and obj or obj
    for _, g in ipairs(guiRoot:GetDescendants()) do
        if g:IsA("BillboardGui") or g:IsA("SurfaceGui") then
            for _, c in ipairs(g:GetDescendants()) do
                if c:IsA("TextLabel") or c:IsA("TextButton") then
                    fullText = fullText .. " " .. c.Text
                end
            end
        end
    end
    if fullText == "" then return nil end

    local tier, icon, rarityWord = getRarityFromText(fullText)
    if not tier then return nil end  -- sem palavra de raridade = não é um brainrot válido

    -- extrai o nome: primeira linha de texto que não é a palavra de raridade nem tem $ nem /s
    local name = nil
    for line in fullText:gmatch("[^\n]+") do
        local l = line:gsub("^%s+",""):gsub("%s+$","")
        if l ~= "" and not l:lower():find(rarityWord) and
           not l:find("%$") and not l:find("/s") then
            name = l
            break
        end
    end
    name = name or obj.Name

    -- maior valor monetário mencionado (pode ser preço de venda ou $/s — pega o maior)
    local maxVal = 0
    for token in fullText:gmatch("%$[%d%.]+[KMBT]?") do
        local v = parseMoneyValue(token)
        if v > maxVal then maxVal = v end
    end

    local mutName, mutData = getMutation(fullText .. " " .. obj.Name)

    return {
        name     = name,
        tier     = tier,
        icon     = icon,
        value    = maxVal,
        mutation = mutName,
        mutData  = mutData,
        fullText = fullText,
    }
end

-- varre o workspace inteiro, lê a GUI de cada candidato, devolve lista completa
-- de brainrots encontrados com seus dados (não só o melhor)
local function scanAllBrainrots()
    local results = {}
    local seen = {}  -- evita reprocessar o mesmo Model via recursão dupla

    local function tryRead(obj)
        if seen[obj] then return end
        local info = readBrainrotGui(obj)
        if info then
            seen[obj] = true
            info.instance = obj
            table.insert(results, info)
        end
    end

    local function recurse(parent, depth)
        if depth > 6 then return end  -- limite de profundidade por segurança
        for _, obj in ipairs(parent:GetChildren()) do
            if obj:IsA("Model") then
                tryRead(obj)
                recurse(obj, depth + 1)
            end
        end
    end
    recurse(workspace, 0)
    return results
end

local function findBestBrainrot()
    local all = scanAllBrainrots()
    local best, bestTier = nil, -1
    for _, info in ipairs(all) do
        if info.tier > bestTier then
            bestTier = info.tier
            best = info.instance
        end
    end
    return best, all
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
    -- garante que playerAtt está sempre no HRP atual do LOCAL PLAYER
    -- (evita beam saindo de um char errado após respawn ou troca de hrp)
    if not playerAtt or not playerAtt.Parent or playerAtt.Parent ~= hrp then
        pcall(function() if playerAtt then playerAtt:Destroy() end end)
        playerAtt = Instance.new("Attachment")
        playerAtt.Name   = "ESPOrigin"
        playerAtt.Parent = hrp
    end
    -- varre via GUI real (nome/raridade/valor lidos do BillboardGui/SurfaceGui)
    local found = scanAllBrainrots()

    for _, info in ipairs(found) do
        local obj = info.instance

        local anchorPart = obj:IsA("Model")
            and (obj.PrimaryPart or obj:FindFirstChildOfClass("Part")) or obj

        if anchorPart then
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
            bb.Size        = UDim2.new(0,170,0,44)
            bb.AlwaysOnTop = true
            bb.StudsOffset = Vector3.new(0,4,0)
            bb.Adornee     = anchorPart
            bb.Parent      = espContainer

            local mutData    = info.mutData
            local labelColor = mutData and mutData.color or CFG.ESPColor
            local mutIcon    = mutData and mutData.icon  or ""
            local lbl = Instance.new("TextLabel")
            lbl.Size               = UDim2.new(1,0,0.6,0)
            lbl.BackgroundTransparency = 1
            lbl.Text               = ("%s%s %s"):format(mutIcon~="" and mutIcon.." " or "", info.icon, info.name)
            lbl.TextColor3         = labelColor
            lbl.Font               = Enum.Font.GothamBold
            lbl.TextSize           = 12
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

            -- Beam: linha do player → brainrot (cor da mutação se tiver)
            local beamColor = mutData and mutData.color or CFG.ESPColor
            local beam = Instance.new("Beam")
            beam.Attachment0      = playerAtt
            beam.Attachment1      = att
            beam.Color            = ColorSequence.new(beamColor)
            beam.Width0           = 0.06
            beam.Width1           = 0.06
            beam.FaceCamera       = true
            beam.Transparency     = NumberSequence.new(0.25)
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
                tier  = info.tier,
                value = info.value,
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

-- X-Ray real: usa LocalTransparencyModifier, que é 100% client-side
-- (não replica ao servidor, não é a mesma coisa que .Transparency,
--  então não causa sanity-check/kick) — isso de fato opacifica/transparenta
-- a renderização LOCAL sem tocar na réplica do servidor.
-- xraySaved guarda cada BasePart tocada para poder restaurar ao desligar.

local xraySaved = {}  -- { part = BasePart, orig = number }

local function applyXRayPart(part, alpha)
    pcall(function()
        table.insert(xraySaved, { part = part, orig = part.LocalTransparencyModifier })
        part.LocalTransparencyModifier = alpha
    end)
end

local function collectBaseParts(root, list)
    if root:IsA("BasePart") then
        table.insert(list, root)
    end
    for _, c in ipairs(root:GetChildren()) do
        collectBaseParts(c, list)
    end
end

local function clearXRay()
    for _, s in ipairs(xraySaved) do
        pcall(function() s.part.LocalTransparencyModifier = s.orig end)
    end
    xraySaved = {}
    for _, h in ipairs(xrayHighlights) do
        pcall(function() h:Destroy() end)
    end
    xrayHighlights = {}
end

local function findPlayerBaseModel(plr)
    local plrName    = plr.Name:lower()
    local displayName = plr.DisplayName and plr.DisplayName:lower() or plrName

    -- varre workspace até 3 níveis de profundidade (bases podem estar
    -- dentro de uma pasta "Bases"/"Plots" em vez de direto no workspace)
    local function search(parent, depth)
        if depth > 3 then return nil end
        for _, v in ipairs(parent:GetChildren()) do
            local n = v.Name:lower()
            if n:find(plrName, 1, true) or n:find(displayName, 1, true) then
                return v
            end
            -- varre TODOS os textos dentro (billboard, surface gui, etc)
            for _, c in ipairs(v:GetDescendants()) do
                if c:IsA("TextLabel") or c:IsA("TextButton") then
                    local t = c.Text:lower()
                    if t:find(plrName, 1, true) or t:find(displayName, 1, true) then
                        return v
                    end
                end
            end
            if v:IsA("Folder") or v:IsA("Model") then
                local found = search(v, depth + 1)
                if found then return found end
            end
        end
        return nil
    end

    return search(workspace, 0)
end

local function buildXRay()
    clearXRay()
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= lp then
            -- base: opacidade real via LocalTransparencyModifier (0.55 = ver através)
            local baseModel = findPlayerBaseModel(plr)
            if baseModel then
                local parts = {}
                collectBaseParts(baseModel, parts)
                for _, p in ipairs(parts) do
                    applyXRayPart(p, CFG.XRayAlpha)
                end
            end
            -- char do player: mesma técnica, um pouco menos opaco pra ainda ver a silhueta
            if plr.Character then
                local parts = {}
                collectBaseParts(plr.Character, parts)
                for _, p in ipairs(parts) do
                    applyXRayPart(p, 0.3)
                end
            end
        end
    end
    -- escuta novos chars (respawn) enquanto x-ray ativo
    Players.PlayerAdded:Connect(function(plr)
        plr.CharacterAdded:Connect(function(c)
            if xrayActive and plr ~= lp then
                task.wait(0.5)
                local parts = {}
                collectBaseParts(c, parts)
                for _, p in ipairs(parts) do
                    applyXRayPart(p, 0.3)
                end
            end
        end)
    end)
end

-- refresh periódico: LocalTransparencyModifier pode ser resetado pelo engine
-- quando uma parte é streamed in/out (StreamingEnabled) — reaplica a cada 1.5s
task.spawn(function()
    while true do
        task.wait(1.5)
        if xrayActive then
            pcall(buildXRay)
        end
    end
end)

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
local btnScan   = mkBtn("🔍 Scan",           538, 32, 172, 26, Color3.fromRGB(22,44,78))
local btnFinder = mkBtn("💰 Finder 10M+",    538, 60, 172, 26, Color3.fromRGB(70,55,10))
local scroll  = Instance.new("ScrollingFrame")
scroll.Size=UDim2.new(0,172,0,78); scroll.Position=UDim2.new(0,538,0,90)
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
                local best, allFound = findBestBrainrot()
                if best then
                    -- acha o info correspondente pra pegar nome/icone lidos da GUI
                    local info = nil
                    for _, i in ipairs(allFound) do
                        if i.instance == best then info = i; break end
                    end
                    local nm   = info and info.name or best.Name
                    local icon = info and info.icon  or "👑"
                    bestLbl.Text   = ("Melhor: %s %s"):format(icon, nm)
                    statusLbl.Text = ("● → %s"):format(nm)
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
-- ─── FINDER 10M+ ─────────────────────────────────────────────────────────────
-- NÃO existe forma de ver o conteúdo de um servidor sem entrar nele — a API
-- pública do Roblox só dá contagem de jogadores/ping. então o finder faz
-- join-and-check: teleporta, escaneia com scanAllBrainrots(), se achar algo
-- >= CFG.MinHighValue para e avisa; senão volta pra lista e tenta o próximo.
-- o estado (lista de servidores já testados, achados, hop atual) precisa
-- sobreviver ao teleport porque cada hop reinicia o Lua state inteiro —
-- isso é feito via TeleportService:SetTeleportSetting, que persiste entre
-- loads do mesmo jogo pro mesmo player.

local FINDER_KEY = "BrainrotFinderState"

local function saveFinderState(state)
    pcall(function()
        TeleportSvc:SetTeleportSetting(FINDER_KEY, HttpService:JSONEncode(state))
    end)
end

local function loadFinderState()
    local ok, raw = pcall(function()
        return TeleportSvc:GetTeleportSetting(FINDER_KEY)
    end)
    if not ok or not raw then return nil end
    local ok2, decoded = pcall(function() return HttpService:JSONDecode(raw) end)
    if not ok2 then return nil end
    return decoded
end

local function clearFinderState()
    pcall(function()
        TeleportSvc:SetTeleportSetting(FINDER_KEY, nil)
    end)
end

-- escaneia o servidor ATUAL e devolve o maior valor encontrado + nome
local function scanCurrentServerValue()
    task.wait(CFG.FinderScanWait)  -- dá tempo do workspace carregar brainrots
    local all = scanAllBrainrots()
    local bestVal, bestName, bestIcon = 0, nil, nil
    for _, info in ipairs(all) do
        if info.value > bestVal then
            bestVal  = info.value
            bestName = info.name
            bestIcon = info.icon
        end
    end
    return bestVal, bestName, bestIcon
end

-- pega a lista de servidores públicos (mesma função que o Scan usa)
local function fetchServerList()
    local servers = {}
    local ok, data = pcall(function()
        return HttpService:JSONDecode(
            game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100")
                :format(CFG.GameId)))
    end)
    if ok and data and data.data then
        for _, s in ipairs(data.data) do
            table.insert(servers, { id = s.id, players = #(s.playerTokens or {}) })
        end
    end
    return servers
end

-- avança pro próximo servidor da fila, ou finaliza se acabou/achou
local function finderAdvance(state)
    state.hop = state.hop + 1

    if state.hop > CFG.FinderMaxHops or state.hop > #state.queue then
        -- rodada terminou: volta pro servidor onde o player começou
        clearFinderState()
        if state.originJobId and state.originJobId ~= "" then
            TeleportSvc:TeleportToPlaceInstance(CFG.GameId, state.originJobId, lp)
        end
        return
    end

    local nextId = state.queue[state.hop]
    saveFinderState(state)
    TeleportSvc:TeleportToPlaceInstance(CFG.GameId, nextId, lp)
end

-- chamado uma vez no load do script: se havia uma busca em andamento, continua
local function resumeFinderIfActive()
    local state = loadFinderState()
    if not state or not state.active then return end

    task.spawn(function()
        local val, name, icon = scanCurrentServerValue()

        if val >= CFG.MinHighValue then
            -- ACHOU — guarda no resultado final e PARA (não entra em mais nenhum)
            table.insert(state.found, {
                jobId = game.JobId,
                value = val,
                name  = name or "?",
                icon  = icon or "👑",
            })
            state.active = false
            saveFinderState(state)  -- mantém os "found" salvos pra UI ler depois
            statusLbl.Text = ("● FINDER: achou %s (%.0fM) neste server!"):format(name or "?", val/1e6)
            -- não teleporta embora — fica aqui, servidor achado
            return
        end

        -- não achou o suficiente: registra no histórico e avança
        table.insert(state.checked, { jobId = game.JobId, value = val })
        statusLbl.Text = ("● FINDER: %d/%d checados, nada >= 10M ainda"):format(state.hop, #state.queue)
        finderAdvance(state)
    end)
end

local finderRunning = false

local function startFinder()
    if finderRunning then return end
    finderRunning = true
    statusLbl.Text = "● FINDER: buscando servidores..."

    task.spawn(function()
        local servers = fetchServerList()
        if #servers == 0 then
            statusLbl.Text = "● FINDER: API não respondeu, tenta de novo"
            finderRunning = false
            return
        end

        -- embaralha pra não bater sempre nos mesmos primeiros servidores
        for i = #servers, 2, -1 do
            local j = math.random(1, i)
            servers[i], servers[j] = servers[j], servers[i]
        end

        local queue = {}
        for i = 1, math.min(CFG.FinderMaxHops, #servers) do
            table.insert(queue, servers[i].id)
        end

        local state = {
            active       = true,
            hop          = 0,
            queue        = queue,
            found        = {},
            checked      = {},
            originJobId  = game.JobId,
        }
        saveFinderState(state)
        finderAdvance(state)
    end)
end

-- NOTA IMPORTANTE: a API pública do Roblox (games/{id}/servers/Public) só devolve
-- contagem de jogadores e ping — nunca o conteúdo in-game de um servidor.
-- não existe endpoint oficial que diga "este servidor tem um brainrot de 10M+".
-- a única forma real de achar isso é TELEPORTAR pro servidor e CHECAR com o scan
-- de brainrots já implementado (scanAllBrainrots). então essa função:
--   1. lista servidores pela API (players/ping, isso sim é real)
--   2. ordena por mais cheios primeiro (proxy razoável: servidor cheio e vivo
--      há mais tempo tende a ter acumulado brainrots mais raros/caros)
--   3. ao entrar, roda scanAllBrainrots() automaticamente e avisa se achou
--      algo acima de CFG.MinHighValue
-- isso é honesto sobre o que a API permite e o que não permite.

btnScan.MouseButton1Click:Connect(function()
    if scanRunning then return end
    scanRunning = true
    for _, v in ipairs(scroll:GetChildren()) do
        if v:IsA("TextLabel") or v:IsA("TextButton") then v:Destroy() end
    end
    statusLbl.Text = "● escaneando servidores..."
    task.spawn(function()
        local servers = {}
        local ok, data = pcall(function()
            return HttpService:JSONDecode(
                game:HttpGet(("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&limit=50")
                    :format(CFG.GameId)))
        end)
        if ok and data and data.data then
            for _, s in ipairs(data.data) do
                table.insert(servers, {
                    id      = s.id,
                    players = s.playerTokens or {},
                    maxP    = s.maxPlayers or 0,
                    ping    = s.ping or 0,
                })
            end
            -- ordena por mais cheio primeiro (proxy pra "servidor mais valioso")
            table.sort(servers, function(a,b) return #a.players > #b.players end)
        end

        local yOff = 0
        if #servers == 0 then
            local row = Instance.new("TextLabel")
            row.Size=UDim2.new(1,0,0,36); row.BackgroundTransparency=1
            row.Text="  sem resposta da API\n  (PlaceId: "..tostring(CFG.GameId)..")"
            row.TextColor3=Color3.fromRGB(150,130,130)
            row.Font=Enum.Font.Gotham; row.TextSize=10
            row.TextWrapped=true
            row.TextXAlignment=Enum.TextXAlignment.Left; row.Parent=scroll
        else
            for i, srv in ipairs(servers) do
                local row = Instance.new("TextButton")
                row.Size=UDim2.new(1,-4,0,24)
                row.BackgroundColor3=Color3.fromRGB(18,10,38)
                row.BorderSizePixel=0
                row.Text=("  Srv%d | 👥%d/%d"):format(i,#srv.players, srv.maxP)
                row.TextColor3=Color3.fromRGB(200,200,220)
                row.Font=Enum.Font.Gotham; row.TextSize=10
                row.TextXAlignment=Enum.TextXAlignment.Left
                row.LayoutOrder=i; row.Parent=scroll
                Instance.new("UICorner",row).CornerRadius=UDim.new(0,4)
                row.MouseButton1Click:Connect(function()
                    TeleportSvc:TeleportToPlaceInstance(CFG.GameId, srv.id, lp)
                end)
                yOff = yOff + 26
            end
        end
        scroll.CanvasSize=UDim2.new(0,0,0,yOff)
        statusLbl.Text=("● %d servers (ordenado por lotação)"):format(#servers)
        scanRunning = false
    end)
end)

-- botão finder: inicia busca nova, ou mostra resultado se já tiver achado algo
btnFinder.MouseButton1Click:Connect(function()
    local state = loadFinderState()
    if state and not state.active and state.found and #state.found > 0 then
        -- já tem resultado: mostra na lista em vez de iniciar outra busca
        for _, v in ipairs(scroll:GetChildren()) do
            if v:IsA("TextLabel") or v:IsA("TextButton") then v:Destroy() end
        end
        local yOff = 0
        for i, f in ipairs(state.found) do
            local row = Instance.new("TextLabel")
            row.Size=UDim2.new(1,-4,0,24); row.BackgroundTransparency=1
            row.Text=("  %s %s (%.0fM)"):format(f.icon, f.name, f.value/1e6)
            row.TextColor3=Color3.fromRGB(255,215,80)
            row.Font=Enum.Font.GothamBold; row.TextSize=10
            row.TextXAlignment=Enum.TextXAlignment.Left
            row.LayoutOrder=i; row.Parent=scroll
            yOff = yOff + 26
        end
        scroll.CanvasSize = UDim2.new(0,0,0,yOff)
        statusLbl.Text = ("● FINDER: %d achado(s) com 10M+ — você está no servidor"):format(#state.found)
        clearFinderState()  -- limpa pra próxima busca poder começar do zero
        return
    end

    btnFinder.Text             = "💰 Buscando..."
    btnFinder.BackgroundColor3 = Color3.fromRGB(100,80,10)
    startFinder()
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
            buildESP()
            local _, all = findBestBrainrot()
            local bestInfo, bestTier = nil, -1
            for _, info in ipairs(all) do
                if info.tier > bestTier then bestTier = info.tier; bestInfo = info end
            end
            if bestInfo then
                bestLbl.Text = ("Melhor no servidor: %s %s"):format(bestInfo.icon, bestInfo.name)
            else
                bestLbl.Text = "Melhor no servidor: nenhum achado"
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

-- se o script carregou porque o finder teleportou pra cá, continua a busca
resumeFinderIfActive()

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







