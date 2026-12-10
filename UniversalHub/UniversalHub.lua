-- 1xyoz Universal Hub / standalone installer
-- Installs a local copy for server-hop resume, then opens the controls (all features off).
local payload = [========[
-- 1xyoz Universal Hub v1.1 | 게임 미지정 범용 + RPG 전용 레이어 | Delta
-- UI source: 1xyoz/1xyoz-ui main.lua, blob 72f68644cd1963418e011f66cd99323650e404b4.
-- Game-agnostic core: every target is found at runtime (Humanoid models, prompts, touch parts, tools).
-- The core fires no game remote. A game-specific layer (see "RPG layer" below) activates ONLY on
-- PlaceId 118582391303761 and fires remotes whose signatures were measured from that build's client
-- scripts; on any other game nothing in that layer is created, so core behavior is unchanged.
local ENV = getgenv and getgenv() or _G
if not game:IsLoaded() then game.Loaded:Wait() end
local Players = game:GetService('Players')
local RunService = game:GetService('RunService')
local HS = game:GetService('HttpService')
local TS = game:GetService('TeleportService')
local TweenService = game:GetService('TweenService')
local VirtualUser = game:GetService('VirtualUser')
local Player = Players.LocalPlayer
assert(Player, '[Universal] LocalPlayer unavailable')

local DIR = '1xyoz-universal'
local SOURCE = DIR .. '/UniversalHub.lua'
local SETTINGS = DIR .. '/settings.json'
local HOPSTATE = DIR .. '/hop.json'
local WAYPOINTS = DIR .. '/waypoints_' .. tostring(game.PlaceId) .. '.json'
local RESUME = ENV.OneXyozUniversalResume
ENV.OneXyozUniversalResume = nil
if ENV.OneXyozUniversal and ENV.OneXyozUniversal.Destroy then
    pcall(function() ENV.OneXyozUniversal:Destroy() end)
end

local DEFAULTS = {
    -- feature switches (restored only when resuming after a server hop)
    AutoFarm=false, StickBehind=false, KillAura=false, AutoBoss=false, AutoRaid=false,
    AutoLoot=false, AutoSell=false, OneShot=false, TouchGod=false, NoCooldown=false, Hitbox=false,
    -- settings
    MobFilter='', IgnoreFilter='', SkipTalkNpc=true, FarmRange=1500, TargetTimeout=60,
    BehindDist=4, BehindHeight=0, MoveMode='teleport', TweenSpeed=300,
    AttackMethod='툴 + 터치', AttackDelay=0.15, AutoEquip=true, Weapon='',
    AuraRange=20, AuraTargets=5, OneShotMode='낙하',
    HitboxSize=12, HitboxShow=true, RetreatHP=0, CooldownGC=false,
    BossKeywords='boss,보스', BossHealth=0, HopNoBoss=false, BossWait=30,
    RaidKeywords='raid,레이드,dungeon,던전',
    LootKeywords='drop,coin,gem,loot,orb,reward,pickup,드롭,코인,보상', LootRange=250,
    SellKeywords='sell,판매,merchant,상인', SellInterval=60,
    HopOrder='빈 서버', HopResume=true, AntiAFK=true, Motion=true,
    -- RPG layer (PlaceId 118582391303761 only). Measured from the build's client scripts 2026-12-10:
    --   Remote.RequestUseSkill:FireServer(slot)  and  Remote.SellItem:FireServer(name, count).
    RpgAutoSkill=false, RpgSkillE=true, RpgSkillR=true, RpgSkillT=true, RpgSkillF=false,
    RpgSkillDelay=0.5, RpgSkillNeedMob=true,
    RpgAutoSell=false, RpgSellList='', RpgSellInterval=20,
}
local ACTIVE = {'AutoFarm','StickBehind','KillAura','AutoBoss','AutoRaid','AutoLoot','AutoSell',
    'OneShot','TouchGod','NoCooldown','Hitbox','RpgAutoSkill','RpgAutoSell'}
local BOUNDS = {FarmRange={50,10000}, TargetTimeout={10,300}, BehindDist={0,20}, BehindHeight={-10,30},
    TweenSpeed={50,1500}, AttackDelay={0.05,2}, AuraRange={5,100}, AuraTargets={1,20},
    HitboxSize={2,60}, RetreatHP={0,90}, BossHealth={0,1e9}, BossWait={5,300},
    LootRange={20,2000}, SellInterval={10,600}, RpgSkillDelay={0.1,3}, RpgSellInterval={5,300}}
local CHOICES = {MoveMode={'teleport','tween'}, AttackMethod={'툴 + 터치','툴 사용','툴 터치','화면 클릭'},
    OneShotMode={'낙하','상태 변경'}, HopOrder={'빈 서버','사람 많은 서버','무작위'}}

local App = { Alive=true, Connections={}, Logs={}, Seen={}, Config={},
    Ignored=setmetatable({}, {__mode='k'}), LootIgnore=setmetatable({}, {__mode='k'}),
    Lock=nil, Target=nil, TargetKind=nil, Busy=false, Retreating=false, SafeSpot=nil,
    Stats={Kills=0, Picked=0, Sells=0, Hops=0, OneShots=0, Raids=0},
    Started=os.time(), LastSell=0, LastBossSeen=os.clock(), QueueReady=false, Hopping=false }
for k, v in pairs(DEFAULTS) do App.Config[k] = v end
local Config = App.Config
ENV.OneXyozUniversal = App
local Library, Window, Labels, LogLabels, Toggles = nil, nil, {}, {}, {}

---------------------------------------------------------------------------------------------------
-- files

local Disk = type(writefile)=='function' and type(readfile)=='function'
    and type(isfile)=='function' and type(makefolder)=='function'
if Disk then
    Disk = pcall(function() if not isfolder or not isfolder(DIR) then makefolder(DIR) end end)
end
local function readJSON(path)
    if not Disk then return nil end
    local ok, value = pcall(function()
        if not isfile(path) then return nil end
        return HS:JSONDecode(readfile(path))
    end)
    return ok and type(value)=='table' and value or nil
end
local function writeJSON(path, value)
    if not Disk then return false end
    return pcall(function() writefile(path, HS:JSONEncode(value)) end)
end

local saved = readJSON(SETTINGS)
if saved and saved.Schema==1 and type(saved.Config)=='table' then
    for k, v in pairs(DEFAULTS) do
        if type(saved.Config[k])==type(v) then Config[k] = saved.Config[k] end
    end
end
for key, b in pairs(BOUNDS) do
    local n = Config[key]
    Config[key] = (n==n) and math.clamp(n, b[1], b[2]) or DEFAULTS[key]
end
for key, list in pairs(CHOICES) do
    if not table.find(list, Config[key]) then Config[key] = list[1] end
end

local hop = readJSON(HOPSTATE)
local resuming = RESUME ~= nil and hop ~= nil and hop.Schema==1 and hop.Pending==true and hop.Nonce==RESUME
    and type(hop.At)=='number' and os.time()-hop.At>=0 and os.time()-hop.At<240
if hop and hop.Schema==1 and type(hop.Seen)=='table' then
    for id, stamp in pairs(hop.Seen) do
        if type(id)=='string' and type(stamp)=='number' and os.time()-stamp<3*3600 then App.Seen[id] = stamp end
    end
end
for _, key in ipairs(ACTIVE) do
    Config[key] = resuming and type(hop.Active)=='table' and hop.Active[key]==true or false
end
if resuming and type(hop.Stats)=='table' then
    for k in pairs(App.Stats) do
        local n = hop.Stats[k]
        if type(n)=='number' and n>=0 and n<1e9 then App.Stats[k] = math.floor(n) end
    end
end
App.Nonce = HS:GenerateGUID(false)

local function saveConfig()
    local copy = {}
    for k, v in pairs(Config) do copy[k] = v end
    for _, key in ipairs(ACTIVE) do copy[key] = false end
    return writeJSON(SETTINGS, {Schema=1, Config=copy})
end
local function saveHop(pending)
    local active, seen = {}, {}
    for _, key in ipairs(ACTIVE) do active[key] = Config[key] == true end
    for id, stamp in pairs(App.Seen) do seen[id] = stamp end
    return writeJSON(HOPSTATE, {Schema=1, Pending=pending==true, Nonce=App.Nonce, At=os.time(),
        Active=active, Seen=seen, Stats=App.Stats})
end

---------------------------------------------------------------------------------------------------
-- log / status

local function setLabel(key, text)
    local l = Labels[key]
    if l then l:SetText(text) end
end
local function log(text)
    text = tostring(text):sub(1, 280)
    table.insert(App.Logs, 1, os.date('%H:%M:%S') .. '  ' .. text)
    while #App.Logs > 80 do table.remove(App.Logs) end
    for i, l in ipairs(LogLabels) do l:SetText(App.Logs[i] or '') end
    print('[1xyoz Universal] ' .. text)
end
local function status(state, detail)
    setLabel('State', '상태: ' .. state)
    setLabel('Detail', detail or '')
end
local function track(signal, fn)
    local c = signal:Connect(fn)
    table.insert(App.Connections, c)
    return c
end

---------------------------------------------------------------------------------------------------
-- text matching

local function norm(s) return (tostring(s or ''):lower():gsub('[%s_%-]', '')) end
local function keywords(s)
    local list = {}
    for w in tostring(s or ''):gmatch('[^,]+') do
        w = norm(w)
        if w ~= '' then table.insert(list, w) end
    end
    return list
end
local function matchAny(text, list)
    if #list == 0 then return false end
    text = norm(text)
    for _, w in ipairs(list) do
        if text:find(w, 1, true) then return true end
    end
    return false
end
local KW = {}
local function refreshKeywords()
    KW.Filter = keywords(Config.MobFilter)
    KW.Ignore = keywords(Config.IgnoreFilter)
    KW.Boss = keywords(Config.BossKeywords)
    KW.Raid = keywords(Config.RaidKeywords)
    KW.Loot = keywords(Config.LootKeywords)
    KW.Sell = keywords(Config.SellKeywords)
end
refreshKeywords()
local PICKUP_WORDS = keywords('pick,pickup,collect,loot,grab,take,claim,줍,획득,수집,받기')
local SELL_ALL_WORDS = keywords('sell all,sellall,sell everything,모두 판매,전부 판매,일괄 판매,전체 판매')
local START_WORDS = keywords('start,enter,join,begin,ready,시작,입장,참가,준비')

---------------------------------------------------------------------------------------------------
-- world caches (built once, then kept current by DescendantAdded / Removing)

local Mobs = {}          -- [Model] = Humanoid
local Interactables = {} -- [ProximityPrompt | ClickDetector | TouchTransmitter | Tool] = true
local function consider(v)
    if v:IsA('Humanoid') then
        local m = v.Parent
        if m and m:IsA('Model') then Mobs[m] = v end
    elseif v:IsA('ProximityPrompt') or v:IsA('ClickDetector') or v:IsA('TouchTransmitter') or v:IsA('Tool') then
        Interactables[v] = true
    end
end
track(workspace.DescendantAdded, consider)
track(workspace.DescendantRemoving, function(v)
    if v:IsA('Humanoid') then
        local m = v.Parent
        if m and Mobs[m] == v then Mobs[m] = nil end
    elseif Interactables[v] then
        Interactables[v] = nil
    end
end)
task.spawn(function()
    local all = workspace:GetDescendants()
    for i, v in ipairs(all) do
        if not App.Alive then return end
        consider(v)
        if i % 4000 == 0 then task.wait() end
    end
end)

---------------------------------------------------------------------------------------------------
-- character / geometry

local function finite(n) return type(n)=='number' and n==n and n>-1e6 and n<1e6 end
local function validPos(p) return p ~= nil and finite(p.X) and finite(p.Y) and finite(p.Z) end
local function rootPart()
    local c = Player.Character
    local h = c and c:FindFirstChildOfClass('Humanoid')
    local r = c and c:FindFirstChild('HumanoidRootPart')
    if r and h and h.Health > 0 then return r, h end
    return nil, h
end
local function position(v)
    if not v then return nil end
    if v:IsA('BasePart') then return v.Position end
    if v:IsA('Attachment') then return v.WorldPosition end
    if v:IsA('Model') then
        local ok, cf = pcall(v.GetPivot, v)
        if ok then return cf.Position end
    end
    local p = v:FindFirstChildWhichIsA('BasePart', true)
    return p and p.Position or nil
end
-- includeMobs: also reject parts of Humanoid NPC models (their touch parts usually deal damage).
local function insideCharacterOrMob(v, includeMobs)
    local a, n = v, 0
    while a and a ~= workspace and n < 12 do
        if a:IsA('Model') and ((includeMobs ~= false and Mobs[a]) or Players:GetPlayerFromCharacter(a)) then return true end
        a = a.Parent; n = n + 1
    end
    return false
end
-- Humanoid models with a prompt / click / dialog are treated as talk, shop or quest NPCs, not mobs.
local NpcCache = setmetatable({}, {__mode='k'})
local function isTalkNpc(m)
    local c = NpcCache[m]
    if c and c.At > os.clock() then return c.Value end
    local v = m:FindFirstChildWhichIsA('ProximityPrompt', true) ~= nil
        or m:FindFirstChildWhichIsA('ClickDetector', true) ~= nil
        or m:FindFirstChildWhichIsA('Dialog', true) ~= nil
    NpcCache[m] = {Value=v, At=os.clock() + 10}
    return v
end
local function mobRoot(m)
    return m:FindFirstChild('HumanoidRootPart') or m.PrimaryPart or m:FindFirstChild('Torso')
        or m:FindFirstChild('UpperTorso') or m:FindFirstChildWhichIsA('BasePart')
end
local function mobAlive(m)
    local h = m and Mobs[m]
    if not h or h.Parent ~= m or not m:IsDescendantOf(workspace) then return false end
    if m == Player.Character or Players:GetPlayerFromCharacter(m) then return false end
    local hp, max = h.Health, h.MaxHealth
    if not finite(hp) or not finite(max) or hp <= 0 then return false end
    if h:GetState() == Enum.HumanoidStateType.Dead then return false end
    if Config.SkipTalkNpc and isTalkNpc(m) then return false end
    local r = mobRoot(m)
    if not r or not validPos(r.Position) then return false end
    return true, h, r
end
local function ignored(m) return (App.Ignored[m] or 0) > os.clock() end
local function wanted(m)
    if matchAny(m.Name, KW.Ignore) then return false end
    if #KW.Filter > 0 then return matchAny(m.Name, KW.Filter) end
    return true
end
local function isBoss(m, h)
    if m:GetAttribute('Boss') == true or m:GetAttribute('IsBoss') == true then return true end
    if matchAny(m.Name, KW.Boss) then return true end
    return Config.BossHealth > 0 and h.MaxHealth >= Config.BossHealth
end
local function inRaid(m)
    if matchAny(m.Name, KW.Raid) then return true end
    local a = m.Parent
    for _ = 1, 8 do
        if not a or a == workspace then break end
        if matchAny(a.Name, KW.Raid) then return true end
        a = a.Parent
    end
    return false
end
local function behindCF(mr)
    local pos = (mr.CFrame * CFrame.new(0, Config.BehindHeight, Config.BehindDist)).Position
    local look = Vector3.new(mr.Position.X, pos.Y, mr.Position.Z)
    if (look - pos).Magnitude < 0.05 then return CFrame.new(pos) end
    return CFrame.lookAt(pos, look)
end
local function rawTeleport(cf)
    local root, hum = rootPart()
    if not root or not validPos(cf.Position) then return false end
    if hum then hum.Sit = false end
    root.AssemblyLinearVelocity = Vector3.zero
    root.AssemblyAngularVelocity = Vector3.zero
    root.CFrame = cf
    return true
end
local function moveTo(cf)
    local root = rootPart()
    if not root or not validPos(cf.Position) then return false end
    local dist = (root.Position - cf.Position).Magnitude
    if Config.MoveMode ~= 'tween' or dist < 30 then return rawTeleport(cf) end
    local wasBusy = App.Busy
    App.Busy = true
    local seconds = dist / Config.TweenSpeed
    local tween = TweenService:Create(root, TweenInfo.new(math.max(0.1, seconds), Enum.EasingStyle.Linear), {CFrame=cf})
    tween:Play()
    local deadline = os.clock() + seconds + 3
    while App.Alive and tween.PlaybackState == Enum.PlaybackState.Playing and os.clock() < deadline
        and root == rootPart() do
        root.AssemblyLinearVelocity = Vector3.zero
        task.wait()
    end
    tween:Cancel()
    App.Busy = wasBusy
    return root == rootPart() and (root.Position - cf.Position).Magnitude < 15
end

---------------------------------------------------------------------------------------------------
-- interaction helpers

local function isVisibleGui(g)
    local a = g
    while a do
        if a:IsA('GuiObject') and not a.Visible then return false end
        if a:IsA('LayerCollector') then return a.Enabled end
        a = a.Parent
    end
    return false
end
local function guiText(b)
    local t = b:IsA('TextButton') and b.Text or ''
    if t == '' then
        local lbl = b:FindFirstChildWhichIsA('TextLabel', true)
        t = lbl and lbl.Text or ''
    end
    return t .. ' ' .. b.Name
end
local function clickGui(b)
    local fired = false
    for _, name in ipairs({'Activated', 'MouseButton1Click'}) do
        local ok, sig = pcall(function() return b[name] end)
        if ok and sig then
            if type(firesignal) == 'function' then
                fired = pcall(firesignal, sig) or fired
            elseif type(getconnections) == 'function' then
                local good, list = pcall(getconnections, sig)
                if good and type(list) == 'table' then
                    for _, c in ipairs(list) do fired = pcall(function() c:Fire() end) or fired end
                end
            end
        end
        if fired then break end
    end
    return fired
end
local function visibleButtons()
    local list = {}
    local pg = Player:FindFirstChildOfClass('PlayerGui')
    if not pg then return list end
    for _, b in ipairs(pg:GetDescendants()) do
        if (b:IsA('TextButton') or b:IsA('ImageButton')) and isVisibleGui(b) then list[b] = true end
    end
    return list
end
local function setRootTouch(root, on)
    local ok = pcall(function() root.CanTouch = on end)
    return ok
end
local function touchPart(root, part)
    if type(firetouchinterest) ~= 'function' then return false end
    local old = root.CanTouch
    setRootTouch(root, true)
    pcall(firetouchinterest, root, part, 0)
    task.wait(0.08)
    pcall(firetouchinterest, root, part, 1)
    setRootTouch(root, old)
    return true
end
local function triggerPrompt(p)
    if not p.Enabled then return false end
    if type(fireproximityprompt) == 'function' then
        return (pcall(fireproximityprompt, p))
    end
    p:InputHoldBegin()
    task.wait(math.min(p.HoldDuration, 10) + 0.12)
    pcall(p.InputHoldEnd, p)
    return true
end
-- Runs one interaction at the object, then returns to where the character stood (unless stay).
local function visitAndUse(inst, kind, stay)
    local root = rootPart()
    if not root then return false end
    local target = kind == 'touch' and inst.Parent or (inst:IsA('Tool') and inst:FindFirstChild('Handle')) or inst.Parent
    local at = position(target)
    if not validPos(at) then return false end
    local origin = root.CFrame
    local wasBusy = App.Busy
    App.Busy = true
    local lock = App.Lock
    App.Lock = nil
    local ok = moveTo(CFrame.new(at + Vector3.new(0, 3, 0)))
    if ok then
        task.wait(0.15)
        root = rootPart()
        if root then
            if kind == 'touch' and target:IsA('BasePart') then
                ok = touchPart(root, target)
            elseif kind == 'tool' and target and target:IsA('BasePart') then
                ok = touchPart(root, target)
                if not ok then rawTeleport(target.CFrame) end
            elseif kind == 'prompt' then
                ok = triggerPrompt(inst)
            elseif kind == 'click' and type(fireclickdetector) == 'function' then
                ok = (pcall(fireclickdetector, inst))
            end
            task.wait(0.2)
        end
    end
    if not stay then rawTeleport(origin) end
    App.Lock = lock
    App.Busy = wasBusy
    return ok
end
local function interactableText(v)
    local t = v.Name
    if v:IsA('ProximityPrompt') then t = t .. ' ' .. v.ActionText .. ' ' .. v.ObjectText end
    local a = v.Parent
    for _ = 1, 3 do
        if not a or a == workspace then break end
        t = t .. ' ' .. a.Name
        a = a.Parent
    end
    return t
end
local function kindOf(v)
    if v:IsA('ProximityPrompt') then return 'prompt' end
    if v:IsA('ClickDetector') then return 'click' end
    if v:IsA('TouchTransmitter') then return 'touch' end
    if v:IsA('Tool') then return 'tool' end
end
local function findInteractables(words, range, extraWords)
    local root = rootPart()
    if not root then return {} end
    local found = {}
    for v in pairs(Interactables) do
        local kind = v.Parent and kindOf(v)
        if kind and v:IsDescendantOf(workspace)
            and not insideCharacterOrMob(v, kind == 'touch' or kind == 'tool') then
            local text = interactableText(v)
            local hit = matchAny(text, words) or (extraWords and kind == 'prompt' and matchAny(text, extraWords))
            if kind == 'tool' then hit = v:FindFirstChild('Handle') ~= nil and (hit or v.Parent == workspace) end
            if hit and (kind ~= 'prompt' or v.Enabled) then
                local at = position(kind == 'tool' and v:FindFirstChild('Handle') or v.Parent)
                if validPos(at) then
                    local d = (at - root.Position).Magnitude
                    if not range or d <= range then table.insert(found, {inst=v, kind=kind, dist=d}) end
                end
            end
        end
    end
    table.sort(found, function(a, b) return a.dist < b.dist end)
    return found
end

---------------------------------------------------------------------------------------------------
-- combat

local function currentTool()
    local c = Player.Character
    return c and c:FindFirstChildOfClass('Tool')
end
local function equipWeapon(hum)
    local tool = currentTool()
    if tool and (Config.Weapon == '' or tool.Name == Config.Weapon) then return tool end
    if not Config.AutoEquip then return tool end
    local bp = Player:FindFirstChildOfClass('Backpack')
    if not bp then return tool end
    for _, t in ipairs(bp:GetChildren()) do
        if t:IsA('Tool') and (Config.Weapon == '' or t.Name == Config.Weapon) then
            pcall(hum.EquipTool, hum, t)
            return t
        end
    end
    return tool
end
local function toolTouchParts(tool)
    local list = {}
    if not tool then return list end
    for _, v in ipairs(tool:GetDescendants()) do
        if v:IsA('BasePart') and v:FindFirstChildOfClass('TouchTransmitter') then table.insert(list, v) end
    end
    if #list == 0 then
        local h = tool:FindFirstChild('Handle')
        if h and h:IsA('BasePart') then list[1] = h end
    end
    return list
end
local function touchMobs(parts, mobs)
    if type(firetouchinterest) ~= 'function' or #parts == 0 then return false end
    local pairsList = {}
    for _, m in ipairs(mobs) do
        local n = 0
        for _, p in ipairs(m:GetChildren()) do
            if p:IsA('BasePart') then
                for _, a in ipairs(parts) do
                    pcall(firetouchinterest, a, p, 0)
                    table.insert(pairsList, {a, p})
                end
                n = n + 1
                if n >= 3 then break end
            end
        end
    end
    task.delay(0.05, function()
        for _, pr in ipairs(pairsList) do pcall(firetouchinterest, pr[1], pr[2], 1) end
    end)
    return true
end
local function clickScreen()
    local cam = workspace.CurrentCamera
    if not cam then return end
    local vp = cam.ViewportSize
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton1(Vector2.new(vp.X * 0.5, vp.Y * 0.5), cam.CFrame)
    end)
end
local function attack(mobs, hum)
    local tool = equipWeapon(hum)
    local method = Config.AttackMethod
    if (method == '툴 사용' or method == '툴 + 터치') and tool then pcall(tool.Activate, tool) end
    if method == '화면 클릭' then clickScreen() end
    if method == '툴 터치' or method == '툴 + 터치' then touchMobs(toolTouchParts(tool), mobs) end
end
local function ownsPart(p)
    if type(isnetworkowner) == 'function' then
        local ok, v = pcall(isnetworkowner, p)
        if ok then return v == true end
    end
    local ok, age = pcall(function() return p.ReceiveAge end)
    return ok and age == 0 and not p.Anchored
end
-- Works only on mobs whose physics this client simulates (network owner); otherwise a no-op.
-- 낙하: the owner's position replicates, the server deletes parts below FallenPartsDestroyHeight.
-- 상태 변경: Dead state on an owned humanoid; Health is never written locally, so a mob the
-- server keeps alive still shows its real health and stays targetable.
local OneShotTried = setmetatable({}, {__mode='k'})
local function oneShot(m, h, r)
    if (OneShotTried[m] or 0) > os.clock() or not ownsPart(r) then return false end
    OneShotTried[m] = os.clock() + 2
    if Config.OneShotMode == '상태 변경' then
        pcall(function() h:ChangeState(Enum.HumanoidStateType.Dead) end)
    else
        pcall(function()
            r.CFrame = CFrame.new(r.Position.X, workspace.FallenPartsDestroyHeight - 50, r.Position.Z)
        end)
    end
    App.Stats.OneShots = App.Stats.OneShots + 1
    return true
end
local function nearbyMobs(root, range, limit, useFilter)
    local list = {}
    for m in pairs(Mobs) do
        local ok, h, r = mobAlive(m)
        local pass = false
        if ok and not ignored(m) then
            if useFilter then pass = wanted(m) else pass = not matchAny(m.Name, KW.Ignore) end
        end
        if pass then
            local d = (r.Position - root.Position).Magnitude
            if d <= range then table.insert(list, {m=m, h=h, r=r, d=d}) end
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    while limit and #list > limit do table.remove(list) end
    return list
end
local function pickTarget(root)
    local best = {}
    local function consider2(kind, m, d)
        if not best[kind] or d < best[kind].d then best[kind] = {m=m, d=d} end
    end
    for m in pairs(Mobs) do
        if not ignored(m) then
            local ok, h, r = mobAlive(m)
            if ok and not matchAny(m.Name, KW.Ignore) then
                local d = (r.Position - root.Position).Magnitude
                if Config.AutoBoss and isBoss(m, h) then consider2('boss', m, d)
                elseif Config.AutoRaid and inRaid(m) then consider2('raid', m, d)
                elseif Config.AutoFarm and d <= Config.FarmRange and wanted(m) then consider2('farm', m, d) end
            end
        end
    end
    for _, kind in ipairs({'boss', 'raid', 'farm'}) do
        if best[kind] then return best[kind].m, kind end
    end
    return nil
end
local function stillWanted(kind)
    if kind == 'boss' then return Config.AutoBoss end
    if kind == 'raid' then return Config.AutoRaid end
    return Config.AutoFarm
end
local function needRetreat(hum)
    return Config.RetreatHP > 0 and hum and hum.MaxHealth > 0 and hum.Health / hum.MaxHealth * 100 < Config.RetreatHP
end
local function retreat()
    local root, hum = rootPart()
    if not root then return end
    App.Retreating = true
    App.Lock = nil
    local spot = App.SafeSpot or (root.CFrame + Vector3.new(0, 250, 0))
    rawTeleport(spot)
    pcall(function() root.Anchored = true end)
    status('후퇴', '체력 회복 대기 (95%까지, 최대 90초)')
    log(string.format('체력 %.0f%% · 후퇴', hum.Health / hum.MaxHealth * 100))
    local deadline = os.clock() + 90
    while App.Alive and root.Parent and hum.Health > 0 and os.clock() < deadline
        and hum.Health / hum.MaxHealth * 100 < 95 and Config.RetreatHP > 0 do
        task.wait(0.5)
    end
    if root.Parent then pcall(function() root.Anchored = false end) end
    App.Retreating = false
end
local KIND_LABEL = {boss='보스', raid='레이드', farm='오토 팜'}
local function fight(m, kind)
    local ok, h, r = mobAlive(m)
    local root, hum = rootPart()
    if not ok or not root then return end
    App.Target, App.TargetKind = m, kind
    status(KIND_LABEL[kind] .. ' 전투', m.Name)
    setLabel('Target', '대상: ' .. m.Name)
    if (r.Position - root.Position).Magnitude > 12 and not moveTo(behindCF(r)) then
        App.Ignored[m] = os.clock() + 20
        log('이동 실패, 20초 제외: ' .. m.Name)
        App.Target = nil
        return
    end
    local lastHealth, lastProgress = h.Health, os.clock()
    local deadline = os.clock() + Config.TargetTimeout
    local stall = math.min(15, Config.TargetTimeout)
    local damaged = false
    while App.Alive and stillWanted(kind) and not App.Hopping do
        ok, h, r = mobAlive(m)
        if not ok then break end
        root, hum = rootPart()
        if not root or needRetreat(hum) then break end
        if Config.StickBehind then
            App.Lock = m
        else
            App.Lock = nil
            local want = behindCF(r)
            if (root.Position - want.Position).Magnitude > 8 then rawTeleport(want) end
        end
        attack({m}, hum)
        if Config.OneShot then oneShot(m, h, r) end
        if h.Health < lastHealth then lastHealth, lastProgress, damaged = h.Health, os.clock(), true end
        if os.clock() > deadline or os.clock() - lastProgress > stall then
            App.Ignored[m] = os.clock() + 30
            log(string.format('%s: %d초 동안 체력 변화 없음, 30초 제외', m.Name, math.floor(os.clock() - lastProgress)))
            break
        end
        task.wait(Config.AttackDelay)
    end
    App.Lock = nil
    if not mobAlive(m) and (damaged or not m:IsDescendantOf(workspace)) then
        App.Stats.Kills = App.Stats.Kills + 1
        if kind == 'boss' then log('보스 처치/소멸: ' .. m.Name) end
    end
    App.Target, App.TargetKind = nil, nil
    setLabel('Target', '대상: -')
end

---------------------------------------------------------------------------------------------------
-- loot / sell / raid entry

local function collectLoot()
    local list = findInteractables(KW.Loot, Config.LootRange, PICKUP_WORDS)
    local n = 0
    for _, e in ipairs(list) do
        if not App.Alive or not Config.AutoLoot or App.Hopping then break end
        if (App.LootIgnore[e.inst] or 0) < os.clock() then
            App.LootIgnore[e.inst] = os.clock() + 8
            status('드롭 회수', e.inst.Parent and e.inst.Parent.Name or e.inst.Name)
            if visitAndUse(e.inst, e.kind) then
                n = n + 1
                App.Stats.Picked = App.Stats.Picked + 1
            end
            if n >= 12 then break end
        end
    end
    return n
end
local function doSell()
    App.LastSell = os.clock()
    local list = findInteractables(KW.Sell, nil, nil)
    local entry
    for _, e in ipairs(list) do
        if e.kind == 'prompt' or e.kind == 'click' then entry = e; break end
    end
    if not entry then
        log('판매 대상(프롬프트/클릭) 없음. 판매 키워드를 확인하세요.')
        return false
    end
    status('자동 판매', interactableText(entry.inst))
    local before = visibleButtons()
    local root = rootPart()
    local origin = root and root.CFrame
    local ok = visitAndUse(entry.inst, entry.kind, true)
    local clicked = 0
    if ok then
        local deadline = os.clock() + 3
        repeat
            task.wait(0.3)
            local fresh = {}
            for b in pairs(visibleButtons()) do
                if not before[b] then table.insert(fresh, b) end
            end
            local allBtn, sellBtn
            for _, b in ipairs(fresh) do
                local t = guiText(b)
                if matchAny(t, SELL_ALL_WORDS) then allBtn = b; break end
                if not sellBtn and matchAny(t, KW.Sell) then sellBtn = b end
            end
            local b = allBtn or sellBtn
            if b and clickGui(b) then clicked = clicked + 1; break end
        until os.clock() > deadline
    end
    if origin then rawTeleport(origin) end
    App.Stats.Sells = App.Stats.Sells + 1
    log(clicked > 0 and '판매 버튼 실행 (결과는 게임에서 확인)' or (ok and '판매 상호작용 실행 (버튼 없음)' or '판매 상호작용 실패'))
    return ok
end

local queueResume -- defined with server hop
local function enterRaid()
    local list = findInteractables(KW.Raid, nil, nil)
    for _, e in ipairs(list) do
        if (App.LootIgnore[e.inst] or 0) < os.clock() and e.kind ~= 'tool' then
            App.LootIgnore[e.inst] = os.clock() + 25
            status('레이드 입장 시도', interactableText(e.inst))
            log('레이드 입장 시도: ' .. interactableText(e.inst):sub(1, 80))
            if Config.HopResume then queueResume() end
            local before = visibleButtons()
            local ok = visitAndUse(e.inst, e.kind, true)
            if ok then
                App.Stats.Raids = App.Stats.Raids + 1
                local deadline = os.clock() + 4
                repeat
                    task.wait(0.4)
                    for b in pairs(visibleButtons()) do
                        if not before[b] then
                            local t = guiText(b)
                            if matchAny(t, START_WORDS) or matchAny(t, KW.Raid) then
                                if clickGui(b) then log('레이드 버튼: ' .. t:sub(1, 40)) end
                                before[b] = true
                            end
                        end
                    end
                until os.clock() > deadline
            end
            return true
        end
    end
    return false
end

---------------------------------------------------------------------------------------------------
-- server hop

queueResume = function()
    if not Disk or type(queue_on_teleport) ~= 'function' or not isfile(SOURCE) then
        return false, '자동 재실행 불가: 설치 파일 또는 queue_on_teleport 없음'
    end
    if not saveHop(true) then return false, '세션 저장 실패' end
    if App.QueueReady then return true end
    local wrapper = string.format([[
        if not game:IsLoaded() then game.Loaded:Wait() end
        local ok,s=pcall(function() return game:GetService('HttpService'):JSONDecode(readfile(%q)) end)
        if not ok or type(s)~='table' or s.Pending~=true or s.Nonce~=%q then return end
        if type(s.At)~='number' or os.time()-s.At<0 or os.time()-s.At>240 then return end
        getgenv().OneXyozUniversalResume=s.Nonce
        local fn,err=loadstring(readfile(%q),'1xyoz Universal Hub')
        if fn then fn() else warn('[Universal resume] '..tostring(err)) end
    ]], HOPSTATE, App.Nonce, SOURCE)
    local ok, err = pcall(queue_on_teleport, wrapper)
    if not ok then return false, tostring(err) end
    App.QueueReady = true
    return true
end
local function serverList()
    local http = (type(request) == 'function' and request) or (type(http_request) == 'function' and http_request)
    if not http then return nil, '서버 목록 요청 기능(request) 없음' end
    local rows, cursor = {}, nil
    for _ = 1, 3 do
        local url = 'https://games.roblox.com/v1/games/' .. tostring(game.PlaceId)
            .. '/servers/Public?sortOrder=Asc&limit=100&excludeFullGames=true'
        if cursor then url = url .. '&cursor=' .. HS:UrlEncode(cursor) end
        local ok, response = pcall(http, {Url=url, Method='GET'})
        if not ok or type(response) ~= 'table' or tonumber(response.StatusCode) ~= 200 then
            return #rows > 0 and rows or nil, '공개 서버 목록 요청 실패'
        end
        local good, data = pcall(HS.JSONDecode, HS, response.Body)
        if not good or type(data) ~= 'table' or type(data.data) ~= 'table' then return nil, '서버 목록 형식 오류' end
        for _, r in ipairs(data.data) do
            if type(r) == 'table' and type(r.id) == 'string' and type(r.playing) == 'number' and type(r.maxPlayers) == 'number' then
                table.insert(rows, {JobId=r.id, Playing=r.playing, Max=r.maxPlayers})
            end
        end
        cursor = data.nextPageCursor
        if type(cursor) ~= 'string' or cursor == '' then break end
        task.wait(0.5)
    end
    return rows
end
local function chooseServer(rows)
    local choices = {}
    for _, r in ipairs(rows) do
        if r.JobId ~= game.JobId and r.Playing < r.Max and not App.Seen[r.JobId] then table.insert(choices, r) end
    end
    if #choices == 0 then return nil end
    if Config.HopOrder == '무작위' then return choices[math.random(1, #choices)] end
    table.sort(choices, function(a, b)
        if a.Playing ~= b.Playing then
            if Config.HopOrder == '사람 많은 서버' then return a.Playing > b.Playing end
            return a.Playing < b.Playing
        end
        return a.JobId < b.JobId
    end)
    return choices[1]
end
local function serverHop(reason)
    if App.Hopping then return false end
    App.Hopping = true
    App.Lock = nil
    status('서버 호핑', reason or '')
    log('서버 호핑: ' .. tostring(reason or '수동'))
    local rows, err = serverList()
    local choice = rows and chooseServer(rows)
    if not choice then
        App.Hopping = false
        log(err or '미방문 여유 서버 없음 (방문 기록 초기화 가능)')
        status('대기', '')
        return false
    end
    App.Seen[choice.JobId] = os.time()
    App.Stats.Hops = App.Stats.Hops + 1
    if Config.HopResume then
        local ok, why = queueResume()
        if not ok then log(why) end
    else
        saveHop(false)
    end
    App.TeleportError = nil
    local ok, msg = pcall(function() TS:TeleportToPlaceInstance(game.PlaceId, choice.JobId, Player) end)
    if not ok then
        App.Hopping = false
        log('텔레포트 호출 실패: ' .. tostring(msg))
        return false
    end
    local deadline = os.clock() + 30
    while App.Alive and os.clock() < deadline and not App.TeleportError do task.wait(0.2) end
    App.Hopping = false
    log(App.TeleportError or '서버 이동 시간 초과')
    saveHop(false)
    return false
end
local function rejoin()
    if Config.HopResume then queueResume() end
    local ok = pcall(function() TS:TeleportToPlaceInstance(game.PlaceId, game.JobId, Player) end)
    if not ok then pcall(function() TS:Teleport(game.PlaceId, Player) end) end
end

---------------------------------------------------------------------------------------------------
-- background systems

local HitboxOrig = {}
local function updateHitboxes()
    local on = Config.Hitbox and App.Alive
    if on then
        local root = rootPart()
        local s = Config.HitboxSize
        local size = Vector3.new(s, s, s)
        for m in pairs(Mobs) do
            local ok, _, r = mobAlive(m)
            if ok and r.Name == 'HumanoidRootPart' and not matchAny(m.Name, KW.Ignore)
                and (not root or (r.Position - root.Position).Magnitude < 800) then
                if not HitboxOrig[r] then
                    HitboxOrig[r] = {Size=r.Size, Transparency=r.Transparency, CanCollide=r.CanCollide, Massless=r.Massless}
                end
                if r.Size ~= size then r.Size = size end
                r.Transparency = Config.HitboxShow and 0.75 or 1
                r.CanCollide = false
                r.Massless = true
            end
        end
    end
    for p, o in pairs(HitboxOrig) do
        if not on or not p.Parent then
            if p.Parent then
                pcall(function()
                    p.Size, p.Transparency, p.CanCollide, p.Massless = o.Size, o.Transparency, o.CanCollide, o.Massless
                end)
            end
            HitboxOrig[p] = nil
        end
    end
end

local TouchOrig = setmetatable({}, {__mode='k'})
local function updateTouchGod()
    local c = Player.Character
    if Config.TouchGod and App.Alive and c then
        for _, p in ipairs(c:GetDescendants()) do
            if p:IsA('BasePart') and not p:FindFirstAncestorOfClass('Tool') then
                if TouchOrig[p] == nil then TouchOrig[p] = p.CanTouch end
                if p.CanTouch then p.CanTouch = false end
            end
        end
    else
        for p, old in pairs(TouchOrig) do
            if p.Parent then pcall(function() p.CanTouch = old end) end
            TouchOrig[p] = nil
        end
    end
end

local function cooldownName(name)
    local n = norm(name)
    return n:find('cooldown', 1, true) ~= nil or n:find('debounce', 1, true) ~= nil or n == 'cd'
        or n:find('oncd', 1, true) == 1
end
local function clearValueCooldowns()
    local roots = {Player.Character, Player:FindFirstChildOfClass('Backpack')}
    for _, root in ipairs(roots) do
        if root then
            local items = root:GetDescendants()
            table.insert(items, root)
            for _, v in ipairs(items) do
                if v:IsA('NumberValue') or v:IsA('IntValue') then
                    if cooldownName(v.Name) and v.Value > 0 then pcall(function() v.Value = 0 end) end
                elseif v:IsA('BoolValue') then
                    if cooldownName(v.Name) and v.Value then pcall(function() v.Value = false end) end
                end
                if v:IsA('Tool') or v:IsA('Model') or v:IsA('Folder') or v:IsA('Configuration') then
                    for name, value in pairs(v:GetAttributes()) do
                        if cooldownName(name) then
                            if type(value) == 'number' and value > 0 then pcall(v.SetAttribute, v, name, 0)
                            elseif value == true then pcall(v.SetAttribute, v, name, false) end
                        end
                    end
                end
            end
        end
    end
end
local GC_KEYS = {'Cooldown','CoolDown','cooldown','CD','Cd','AttackCooldown','SwingCooldown',
    'SkillCooldown','AbilityCooldown','AttackCD','SkillCD'}
local GcOrig = setmetatable({}, {__mode='k'})
local function patchGcCooldowns()
    if type(getgc) ~= 'function' then return 0 end
    local ok, all = pcall(getgc, true)
    if not ok or type(all) ~= 'table' then return 0 end
    local patched = 0
    for i, t in ipairs(all) do
        if not Config.CooldownGC or not App.Alive then break end
        if type(t) == 'table' then
            for _, key in ipairs(GC_KEYS) do
                local v = rawget(t, key)
                if type(v) == 'number' and v > 0 and v <= 600 then
                    local orig = GcOrig[t] or {}
                    if orig[key] == nil then orig[key] = v end
                    GcOrig[t] = orig
                    if pcall(rawset, t, key, 0) then patched = patched + 1 end
                end
            end
        end
        if i % 5000 == 0 then task.wait() end
    end
    return patched
end
local function restoreGcCooldowns()
    for t, orig in pairs(GcOrig) do
        for key, v in pairs(orig) do pcall(rawset, t, key, v) end
        GcOrig[t] = nil
    end
end

-- Per-frame lock behind the current mob.
track(RunService.Heartbeat, function()
    local m = App.Lock
    if not m or App.Busy or App.Retreating or App.Hopping then return end
    local ok, _, mr = mobAlive(m)
    if not ok then return end
    local root = rootPart()
    if not root then return end
    root.AssemblyLinearVelocity = Vector3.zero
    root.CFrame = behindCF(mr)
end)

-- Manual "몹 뒤 고정" when no farm target owns the lock.
task.spawn(function()
    while App.Alive do
        if Config.StickBehind and not App.Target and not App.Busy and not App.Retreating then
            local root = rootPart()
            local cur = App.Lock
            if root and not (cur and mobAlive(cur) and not ignored(cur)) then
                local list = nearbyMobs(root, Config.FarmRange, 1, true)
                App.Lock = list[1] and list[1].m or nil
            end
        elseif not Config.StickBehind and not App.Target then
            App.Lock = nil
        end
        task.wait(0.3)
    end
end)

-- Kill aura.
task.spawn(function()
    while App.Alive do
        if Config.KillAura and not App.Busy and not App.Hopping then
            local root, hum = rootPart()
            if root then
                local list = nearbyMobs(root, Config.AuraRange, Config.AuraTargets, false)
                if #list > 0 then
                    local mobs = {}
                    for _, e in ipairs(list) do
                        table.insert(mobs, e.m)
                        if Config.OneShot then oneShot(e.m, e.h, e.r) end
                    end
                    if not App.Lock and not App.Target then
                        local p = list[1].r.Position
                        local look = Vector3.new(p.X, root.Position.Y, p.Z)
                        if (look - root.Position).Magnitude > 0.1 then
                            root.CFrame = CFrame.lookAt(root.Position, look)
                        end
                    end
                    -- The farm loop already attacks its own target; avoid double tool activation then.
                    if App.Target then
                        touchMobs(toolTouchParts(currentTool()), mobs)
                    else
                        attack(mobs, hum)
                    end
                end
            end
        end
        task.wait(Config.AttackDelay)
    end
end)

-- One-shot on whatever mob is locked even without farm; simulation radius request.
task.spawn(function()
    while App.Alive do
        if Config.OneShot then
            if type(sethiddenproperty) == 'function' then
                pcall(sethiddenproperty, Player, 'SimulationRadius', 1000)
            end
            local m = App.Lock
            if m and not App.Target then
                local ok, h, r = mobAlive(m)
                if ok then oneShot(m, h, r) end
            end
        end
        task.wait(0.25)
    end
end)

-- Hitbox, touch god, cooldown values.
task.spawn(function()
    local lastGc = 0
    while App.Alive do
        pcall(updateHitboxes)
        pcall(updateTouchGod)
        if Config.NoCooldown then
            pcall(clearValueCooldowns)
            if Config.CooldownGC and os.clock() - lastGc > 5 then
                lastGc = os.clock()
                local ok, n = pcall(patchGcCooldowns)
                if ok and n > 0 then log('GC 쿨타임 필드 ' .. n .. '개 0으로 설정') end
            end
        end
        task.wait(0.25)
    end
end)

---------------------------------------------------------------------------------------------------
-- RPG layer (game-specific). Active ONLY on this build; every remote/path below is MEASURED from the
-- decompiled client scripts of PlaceId 118582391303761 ('제목없는 RPG 게임'), 2026-12-10:
--   Remote.RequestUseSkill:FireServer(slot)   slot = 'E'|'R'|'T'|'F'|'P1'|'P2'|'P3'
--     (UserInterface.Skill.SkillButton; the server validates mana / cooldown / lock).
--   Remote.SellItem:FireServer(itemName, count)
--     (UserInterface.Sell.SellPanel; the shop's 'Sell All' passes the owned count).
--   Owned items: require(Module.GameModule.InventoryManager):GetInventory('Item')[name].Number
--   Sellable set + unit price: require(Module.Config.ItemConfig)[name].SellGold  (skip .NotSell).
-- Basic melee stays server-authoritative here (Tool.Activated + a server-side range check); this
-- build has NO client-side damage remote, so none is invented or fired.
local Rpg = { PlaceId = 118582391303761, Active = false, UseSkill = nil, SellItem = nil,
    ItemConfig = nil, InvMgr = nil, LastSell = 0 }
Rpg.Active = game.PlaceId == Rpg.PlaceId
if Rpg.Active then
    local RS = game:GetService('ReplicatedStorage')
    local remotes = RS:FindFirstChild('Remote')
    local useSkill = remotes and remotes:FindFirstChild('RequestUseSkill')
    local sellItem = remotes and remotes:FindFirstChild('SellItem')
    -- Validate before use: each must be a RemoteEvent in this build, else its feature stays gated.
    Rpg.UseSkill = (useSkill and useSkill:IsA('RemoteEvent')) and useSkill or nil
    Rpg.SellItem = (sellItem and sellItem:IsA('RemoteEvent')) and sellItem or nil
    local okModule = RS:FindFirstChild('Module')
    if okModule then
        pcall(function() Rpg.ItemConfig = require(okModule.Config.ItemConfig) end)
        pcall(function() Rpg.InvMgr = require(okModule.GameModule.InventoryManager) end)
    end
end

local function rpgSkillSlots()
    local on = {}
    if Config.RpgSkillE then on[#on + 1] = 'E' end
    if Config.RpgSkillR then on[#on + 1] = 'R' end
    if Config.RpgSkillT then on[#on + 1] = 'T' end
    if Config.RpgSkillF then on[#on + 1] = 'F' end
    return on
end
-- Fire each enabled skill slot once. The server enforces mana/cooldown, so repeated calls are safe:
-- a skill on cooldown or without mana is simply ignored server-side.
function Rpg.useSkillsOnce()
    if not (Rpg.Active and Rpg.UseSkill) then return 0 end
    local slots = rpgSkillSlots()
    for _, slot in ipairs(slots) do
        pcall(function() Rpg.UseSkill:FireServer(slot) end)
    end
    return #slots
end
-- Owned items that match the user's sell-list AND are sellable in this build (name, count, unit gold).
function Rpg.sellableNow()
    local result = {}
    if not (Rpg.Active and Rpg.SellItem and Rpg.InvMgr) then return result end
    local ok, inv = pcall(function() return Rpg.InvMgr:GetInventory('Item') end)
    if not ok or type(inv) ~= 'table' then return result end
    local list = keywords(Config.RpgSellList)
    if #list == 0 then return result end
    for name, entry in pairs(inv) do
        local count = (type(entry) == 'table') and tonumber(entry.Number) or tonumber(entry)
        local cfg = Rpg.ItemConfig and Rpg.ItemConfig[name]
        local sellable = type(cfg) == 'table' and cfg.SellGold and not cfg.NotSell
        if count and count > 0 and sellable and matchAny(name, list) then
            result[#result + 1] = { name = name, count = math.floor(count), gold = cfg.SellGold }
        end
    end
    return result
end
-- Sells every owned item on the sell-list (one SellItem per item, like the shop's 'Sell All').
function Rpg.sellNow()
    local items = Rpg.sellableNow()
    local n = 0
    for _, it in ipairs(items) do
        pcall(function() Rpg.SellItem:FireServer(it.name, it.count) end)
        n = n + 1
        App.Stats.Sells = App.Stats.Sells + 1
        task.wait(0.05)
    end
    if n > 0 then log('RPG 판매 요청 ' .. n .. '종 (' .. items[1].name .. (n > 1 and ' 외' or '') .. ')') end
    return n
end
-- Owned sellable items ranked by total value, for the clipboard button.
function Rpg.dumpOwned()
    local lines = { '제목없는 RPG · 판매 가능한 보유 아이템 (이름 x수량, 개당 골드):' }
    if not (Rpg.Active and Rpg.InvMgr) then lines[#lines + 1] = '(인벤토리 모듈 없음)'; return table.concat(lines, '\n') end
    local ok, inv = pcall(function() return Rpg.InvMgr:GetInventory('Item') end)
    if not ok or type(inv) ~= 'table' then lines[#lines + 1] = '(인벤토리 읽기 실패)'; return table.concat(lines, '\n') end
    local rows = {}
    for name, entry in pairs(inv) do
        local count = (type(entry) == 'table') and tonumber(entry.Number) or tonumber(entry)
        local cfg = Rpg.ItemConfig and Rpg.ItemConfig[name]
        if count and count > 0 and type(cfg) == 'table' and cfg.SellGold and not cfg.NotSell then
            rows[#rows + 1] = { name = name, count = math.floor(count), gold = cfg.SellGold }
        end
    end
    table.sort(rows, function(a, b) return a.gold * a.count > b.gold * b.count end)
    for _, r in ipairs(rows) do
        lines[#lines + 1] = string.format('%s  x%d  (개당 %s)', r.name, r.count, tostring(r.gold))
    end
    if #rows == 0 then lines[#lines + 1] = '(판매 가능한 보유 아이템 없음)' end
    return table.concat(lines, '\n')
end

-- Auto-skill and remote auto-sell loops (only spawned on the RPG build).
if Rpg.Active then
    task.spawn(function()
        while App.Alive do
            if Config.RpgAutoSkill and Rpg.UseSkill and not App.Hopping then
                local root = rootPart()
                local fire = root ~= nil
                if fire and Config.RpgSkillNeedMob then
                    fire = (App.Target ~= nil) or (#nearbyMobs(root, 60, 1, false) > 0)
                end
                if fire then Rpg.useSkillsOnce() end
            end
            task.wait(math.max(0.1, Config.RpgSkillDelay))
        end
    end)
    task.spawn(function()
        while App.Alive do
            if Config.RpgAutoSell and Rpg.SellItem and not App.Hopping
                and os.clock() - Rpg.LastSell >= Config.RpgSellInterval then
                Rpg.LastSell = os.clock()
                pcall(Rpg.sellNow)
            end
            task.wait(1)
        end
    end)
end

-- Main worker: retreat → sell → loot → boss/raid/farm target → raid entry → boss hop.
task.spawn(function()
    while App.Alive do
        local ok, err = pcall(function()
            local root, hum = rootPart()
            if App.Hopping then task.wait(0.5); return end
            if not root then
                if Config.AutoFarm or Config.AutoBoss or Config.AutoRaid then status('캐릭터 대기', '') end
                task.wait(0.5)
                return
            end
            if needRetreat(hum) then retreat(); return end
            if Config.AutoSell and os.clock() - App.LastSell >= Config.SellInterval then doSell() end
            if Config.AutoLoot then collectLoot() end
            local target, kind = pickTarget(root)
            if kind == 'boss' then App.LastBossSeen = os.clock() end
            if target then
                fight(target, kind)
                return
            end
            if Config.AutoRaid and enterRaid() then task.wait(3); return end
            if Config.AutoBoss and Config.HopNoBoss and os.clock() - App.LastBossSeen > Config.BossWait then
                App.LastBossSeen = os.clock()
                serverHop(string.format('보스 %d초 동안 없음', Config.BossWait))
                return
            end
            if Config.AutoFarm or Config.AutoBoss or Config.AutoRaid then
                status('대상 탐색', Config.AutoBoss and string.format('보스 대기 %d초', math.floor(os.clock() - App.LastBossSeen)) or '')
            elseif not Config.AutoLoot and not Config.AutoSell then
                status('대기', '')
            end
            task.wait(0.4)
        end)
        if not ok then
            App.Busy, App.Lock, App.Target = false, nil, nil
            log('오류: ' .. tostring(err))
            task.wait(1)
        end
    end
end)

---------------------------------------------------------------------------------------------------
-- teleport helpers

local Waypoints = readJSON(WAYPOINTS) or {}
local function waypointNames()
    local names = {}
    for name, v in pairs(Waypoints) do
        if type(v) == 'table' and finite(v[1]) and finite(v[2]) and finite(v[3]) then table.insert(names, name) end
    end
    table.sort(names)
    return names
end
local function playerNames()
    local names = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= Player then table.insert(names, p.Name) end
    end
    table.sort(names)
    return names
end
local function searchWorld(text)
    local words = keywords(text)
    if #words == 0 then return nil end
    local root = rootPart()
    local best, bestD
    for _, v in ipairs(workspace:GetDescendants()) do
        if (v:IsA('BasePart') or v:IsA('Model')) and matchAny(v.Name, words) and not insideCharacterOrMob(v) then
            local p = position(v)
            if validPos(p) then
                local d = root and (p - root.Position).Magnitude or 0
                if not bestD or d < bestD then best, bestD = v, d end
            end
        end
    end
    return best
end

---------------------------------------------------------------------------------------------------
-- lifecycle

function App:Destroy()
    if not self.Alive then return end
    self.Alive = false
    for _, key in ipairs(ACTIVE) do Config[key] = false end
    self.Lock, self.Target = nil, nil
    pcall(updateHitboxes)
    pcall(updateTouchGod)
    pcall(restoreGcCooldowns)
    local root = rootPart()
    if root then pcall(function() root.Anchored = false end) end
    for _, c in ipairs(self.Connections) do pcall(c.Disconnect, c) end
    table.clear(self.Connections)
    if Library then pcall(function() Library:Unload() end) end
    if ENV.OneXyozUniversal == self then ENV.OneXyozUniversal = nil end
end

-- BUILD inserts the unmodified 1xyoz UI source in this function.
local function createLibrary()
    -- 1xyoz UI v2
    -- Linoria-style window (the layout Unnamed Enhancements uses) over an animated 4K wallpaper.
    -- Keeps the v1 API: CreateWindow / AddTab / AddLeftGroupbox / AddRightGroupbox / AddToggle /
    -- AddSlider / AddButton / AddDropdown / AddInput / AddColorPicker / AddLabel / AddDivider,
    -- Toggles / Options, OnChanged, SetValue, Window.Holder / ScreenGui / ToggleButton, Unload.
    
    local Players = game:GetService('Players')
    local UIS = game:GetService('UserInputService')
    local RunService = game:GetService('RunService')
    local TextService = game:GetService('TextService')
    local TweenService = game:GetService('TweenService')
    local GuiService = game:GetService('GuiService')
    local LocalPlayer = Players.LocalPlayer
    assert(LocalPlayer, '[1xyoz UI] Run this on the client')
    
    local ENV = (getgenv and getgenv()) or _G
    local PREVIOUS = ENV.OneXyozUILibrary
    if PREVIOUS and type(PREVIOUS.Unload) == 'function' then
        pcall(function() PREVIOUS:Unload() end)
    end
    
    local ASSET_BASE = 'https://raw.githubusercontent.com/1xyoz/1xyoz-ui/main/assets/'
    
    local CONFIG = {
        Title = '1xyoz HUB',
        Version = '',
        -- Unscaled window size. UE measures 540 x 600 at scale 1.0 on the user's tablet (screenshot
        -- 2026-12-02); the user chose the larger v2 sizing instead: Linoria 550 x 600 scaled to fit.
        Size = Vector2.new(550, 600),
        Font = Enum.Font.Code,
        Theme = {
            Font = Color3.fromRGB(255, 255, 255),
            -- Measured from the same screenshot (flat panel pixels).
            Main = Color3.fromRGB(24, 24, 24),
            Background = Color3.fromRGB(20, 20, 20),
            Outline = Color3.fromRGB(31, 31, 31),
            Accent = Color3.fromRGB(82, 118, 178),      -- checkbox / slider fill
            Risk = Color3.fromRGB(255, 50, 50),         -- Linoria default (not visible in the screenshot)
        },
        -- How see-through each panel is over the wallpaper (BackgroundTransparency).
        Glass = {
            Section = 0.70, Tab = 0.38, TabActive = 0.30, Container = 0.70,
            Group = 0.36, Control = 0.10, Popup = 0.04,
        },
        -- Per-device scale: fit 92% x 90% of the viewport (user's choice; 1.234 on a 1316x823 tablet).
        -- UE itself draws at 1.0 on that tablet.
        Scale = { FitX = 0.92, FitY = 0.90, Min = 0.70, DesktopMax = 1.0, TouchMax = 1.30 },
        -- Screen toggle button, never moves (no drag handling). Measured from the UE screenshot:
        -- 'Toggle UI' accent box at (10.3, 72.0) size 77.1 x 29.7 units, text size 14, left inset 8.
        ToggleButton = { Position = UDim2.fromOffset(10, 72), Size = Vector2.new(77, 30), Text = 'Toggle UI' },
        Background = {
            -- 4000x2250 baseline JPEG converted from wallhaven ogjg3l (https://wallhaven.cc/w/ogjg3l).
            Url = ASSET_BASE .. 'bg_ogjg3l.jpg',
            File = '1xyoz-ui/bg_ogjg3l.jpg',
            Bytes = 2950416,
            Pixels = Vector2.new(4000, 2250),
            Focus = Vector2.new(0.46, 0.50),   -- image fraction kept at the window centre
            Glow = {
                Enabled = false,                 -- lantern flicker; off: only the snow moves
                Url = ASSET_BASE .. 'glow.png',
                File = '1xyoz-ui/glow.png',
                Bytes = 9455,
                At = Vector2.new(0.290, 0.615), -- lantern flame, image fraction
                Size = 0.34,                     -- of the wallpaper width
                Color = Color3.fromRGB(255, 176, 92),
            },
            -- The picture stays still; only the snow falls. Set ZoomMin/ZoomMax, Pan or Parallax to
            -- move the picture itself (Ken Burns / pointer parallax).
            Motion = {
                Enabled = true,
                ZoomMin = 1.0, ZoomMax = 1.0, ZoomPeriod = 28,   -- s
                Pan = 0, PanPeriod = 37,                         -- image fraction, s
                Parallax = 0,                                    -- image fraction at screen edge
                Snow = 280,                                      -- flakes; 0 = off (max 500)
                SnowSize = Vector2.new(2.5, 6.5),                -- min / max flake diameter (units)
            },
        },
    }
    
    do -- optional overrides: getgenv().OneXyozUIOptions = { AssetBase = '...', ToggleButton = {...}, ... }
        local options = ENV.OneXyozUIOptions
        if type(options) == 'table' then
            if type(options.AssetBase) == 'string' then
                CONFIG.Background.Url = options.AssetBase .. 'bg_ogjg3l.jpg'
                CONFIG.Background.Glow.Url = options.AssetBase .. 'glow.png'
            end
            local function merge(into, from)
                for key, value in pairs(from) do
                    if type(value) == 'table' and type(into[key]) == 'table' then
                        merge(into[key], value)
                    elseif into[key] ~= nil and (typeof(into[key]) == typeof(value)) then
                        into[key] = value
                    end
                end
            end
            local copy = {}
            for key, value in pairs(options) do
                if key ~= 'AssetBase' then copy[key] = value end
            end
            merge(CONFIG, copy)
        end
    end
    
    local T = CONFIG.Theme
    local G = CONFIG.Glass
    local FONT = CONFIG.Font
    local BLACK = Color3.new(0, 0, 0)
    local function darker(color)
        local h, s, v = color:ToHSV()
        return Color3.fromHSV(h, s, v / 1.5)
    end
    T.AccentDark = darker(T.Accent)
    
    local Library = {
        Toggles = {}, Options = {}, ScreenGui = nil, Window = nil,
        _connections = {}, _dead = false, _popup = nil,
        MainColor = T.Main, BackgroundColor = T.Background,
        AccentColor = T.Accent, OutlineColor = T.Outline, FontColor = T.Font, RiskColor = T.Risk,
        Font = FONT, Version = '2.0.0',
        ToggleKeybind = nil, -- e.g. Enum.KeyCode.RightShift; off by default (hosts bind their own key)
        MotionEnabled = CONFIG.Background.Motion.Enabled,
        Config = CONFIG,
    }
    ENV.OneXyozUILibrary = Library
    
    ---------------------------------------------------------------------------------------------------
    -- helpers
    
    local function make(class, parent, properties)
        local obj = Instance.new(class)
        for key, value in pairs(properties or {}) do
            obj[key] = value
        end
        obj.Parent = parent
        return obj
    end
    
    local function stroke(obj, color, thickness)
        return make('UIStroke', obj, {
            Color = color, Thickness = thickness or 1,
            ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
            LineJoinMode = Enum.LineJoinMode.Miter,
        })
    end
    
    -- Text with Linoria's 1 px black outline (ApplyTextStroke); the outline keeps it readable on the wallpaper.
    local function label(parent, value, size, extra)
        local props = {
            BackgroundTransparency = 1, BorderSizePixel = 0,
            Text = tostring(value or ''), TextColor3 = T.Font, Font = FONT,
            TextSize = size or 14, TextStrokeTransparency = 1,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextYAlignment = Enum.TextYAlignment.Center,
            Size = UDim2.fromScale(1, 1),
        }
        for k, v in pairs(extra or {}) do props[k] = v end
        local obj = make('TextLabel', parent, props)
        make('UIStroke', obj, {
            Color = BLACK, Thickness = 1,
            ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
            LineJoinMode = Enum.LineJoinMode.Miter,
        })
        return obj
    end
    
    local function textWidth(value, size)
        return TextService:GetTextSize(tostring(value), size, FONT, Vector2.new(10000, 10000)).X
    end
    
    -- Linoria control box: 1 px black outer edge, 1 px outline edge, filled inner.
    local function box(parent, size, position, color, glassKey)
        local outer = make('Frame', parent, {
            Name = 'Outer', BackgroundTransparency = 1, BorderSizePixel = 0,
            Size = size, Position = position or UDim2.new(),
        })
        stroke(outer, BLACK)
        local inner = make('Frame', outer, {
            Name = 'Inner', BackgroundColor3 = color or T.Main,
            BackgroundTransparency = G[glassKey or 'Control'], BorderSizePixel = 0,
            Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2),
        })
        local edge = stroke(inner, T.Outline)
        return outer, inner, edge
    end
    
    local function gradient(parent)
        return make('UIGradient', parent, {
            Rotation = 90,
            Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(212, 212, 212)),
        })
    end
    
    local function track(signal, fn)
        local connection = signal:Connect(fn)
        table.insert(Library._connections, connection)
        return connection
    end
    
    local function safeCallback(fn, ...)
        if type(fn) ~= 'function' then return end
        local ok, err = pcall(fn, ...)
        if not ok then warn('[1xyoz UI callback] ' .. tostring(err)) end
    end
    
    local function eventValue(widget, newValue)
        widget.Value = newValue
        safeCallback(widget.Callback, newValue)
        if widget._listeners then
            for _, fn in ipairs(widget._listeners) do safeCallback(fn, newValue) end
        end
    end
    
    local function attachChanges(widget)
        widget._listeners = {}
        function widget:OnChanged(fn)
            if type(fn) == 'function' then table.insert(self._listeners, fn) end
            return self
        end
        return widget
    end
    
    local function hover(target, edge)
        track(target.MouseEnter, function() edge.Color = T.Accent end)
        track(target.MouseLeave, function() edge.Color = T.Outline end)
    end
    
    local function isPress(input)
        return input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch
    end
    
    -- InputObject.Position and AbsolutePosition share one space (both exclude the top-bar inset).
    -- Measured on Delta/Android: toggle at offset y=61 in this IgnoreGuiInset ScreenGui reports
    -- AbsolutePosition y=3 with GetGuiInset().Y = 58.
    local function screenPoint(input)
        return Vector2.new(input.Position.X, input.Position.Y)
    end
    
    -- One active drag at a time (slider, colour map, window). Works for mouse and touch.
    local Drag = { input = nil, move = nil, finish = nil }
    local function beginDrag(input, move, finish)
        Drag.input, Drag.move, Drag.finish = input, move, finish
        if move then move(input) end
    end
    local function endDrag()
        local finish = Drag.finish
        Drag.input, Drag.move, Drag.finish = nil, nil, nil
        if finish then finish() end
    end
    
    local function rootParent()
        local parent
        if type(gethui) == 'function' then
            pcall(function() parent = gethui() end)
        end
        if typeof(parent) ~= 'Instance' then
            pcall(function() parent = game:GetService('CoreGui') end)
        end
        if typeof(parent) ~= 'Instance' then
            parent = LocalPlayer:FindFirstChildOfClass('PlayerGui') or LocalPlayer:WaitForChild('PlayerGui', 10)
        end
        assert(parent, '[1xyoz UI] No usable ScreenGui parent')
        return parent
    end
    
    ---------------------------------------------------------------------------------------------------
    -- popups (dropdown lists, colour pickers) live in a full-screen overlay scaled like the window
    
    local function clearPopup()
        local popup = Library._popup
        Library._popup = nil
        if popup and popup.Parent then popup:Destroy() end
        local window = Library.Window
        if window and window.PopupCatcher then window.PopupCatcher.Visible = false end
    end
    
    local function openPopup(anchor, width, height)
        clearPopup()
        local window = Library.Window
        local s = window.Scale.Scale
        local overlay = window.Overlay
        local view = overlay.AbsoluteSize / s
        -- overlay-local units: the overlay's own AbsolutePosition is (0, -inset) in this ScreenGui
        local at = (anchor.AbsolutePosition - overlay.AbsolutePosition) / s
        local x = at.X
        local y = at.Y + anchor.AbsoluteSize.Y / s + 3
        if x + width > view.X - 4 then x = view.X - width - 4 end
        if y + height > view.Y - 4 then y = at.Y - height - 3 end
        local popup = make('Frame', overlay, {
            Name = 'OneXyozPopup', BackgroundColor3 = T.Main, BackgroundTransparency = G.Popup,
            BorderSizePixel = 0, ZIndex = 5,
            Position = UDim2.fromOffset(math.max(4, x), math.max(4, y)),
            Size = UDim2.fromOffset(width, height), Active = true,
        })
        stroke(popup, T.Outline)
        window.PopupCatcher.Visible = true
        Library._popup = popup
        return popup
    end
    
    ---------------------------------------------------------------------------------------------------
    -- groupbox widgets
    
    local GroupMethods = {}
    
    function GroupMethods:_row(height)
        self._order = self._order + 1
        return make('Frame', self.Body, {
            Name = 'Widget', BackgroundTransparency = 1, BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, height), LayoutOrder = self._order,
        })
    end
    
    function GroupMethods:AddBlank(height)
        return self:_row(height or 5)
    end
    
    function GroupMethods:AddLabel(contents, wrap)
        local value = type(contents) == 'table' and (contents.Text or '') or contents
        local row = self:_row(20)
        local display = label(row, value, 14, {
            Size = UDim2.new(1, -4, 0, 15), TextWrapped = wrap == true,
        })
        if wrap == true then
            row.AutomaticSize = Enum.AutomaticSize.Y
            display.AutomaticSize = Enum.AutomaticSize.Y
        end
        local item = { Instance = row, TextLabel = display }
        function item:SetText(value2) display.Text = tostring(value2) end
        return item
    end
    
    function GroupMethods:AddDivider()
        local row = self:_row(16)
        box(row, UDim2.new(1, -4, 0, 5), UDim2.fromOffset(0, 3))
        return row
    end
    
    function GroupMethods:AddToggle(id, options)
        options = options or {}
        id = tostring(id)
        local row = self:_row(20)
        local hit = make('TextButton', row, {
            BackgroundTransparency = 1, BorderSizePixel = 0, Text = '', AutoButtonColor = false,
            Position = UDim2.fromOffset(0, -3), Size = UDim2.new(1, 0, 0, 19), ZIndex = 2,
        })
        local _, inner, edge = box(row, UDim2.fromOffset(13, 13), UDim2.new())
        local lbl = label(row, options.Text or id, 14, {
            Position = UDim2.fromOffset(19, 0), Size = UDim2.new(1, -19, 0, 13),
            TextColor3 = options.Risk and T.Risk or T.Font,
        })
        local color = options.Color or T.Accent
        local widget = attachChanges({
            Type = 'Toggle', Value = false, Callback = options.Callback,
            TextLabel = lbl, Instance = row, Risk = options.Risk == true,
        })
        function widget:Display()
            inner.BackgroundColor3 = self.Value and color or T.Main
            inner.BackgroundTransparency = self.Value and 0 or G.Control
            edge.Color = self.Value and darker(color) or T.Outline
        end
        function widget:SetValue(v)
            v = not not v
            if self.Value == v then self:Display(); return end
            self.Value = v
            self:Display()
            eventValue(self, v)
        end
        track(hit.Activated, function() widget:SetValue(not widget.Value) end)
        track(hit.MouseEnter, function() if not widget.Value then edge.Color = T.Accent end end)
        track(hit.MouseLeave, function() widget:Display() end)
        widget.Value = options.Default == true
        widget:Display()
        Library.Toggles[id] = widget
        return widget
    end
    
    function GroupMethods:AddSlider(id, options)
        options = options or {}
        id = tostring(id)
        local lo = tonumber(options.Min) or 0
        local hi = tonumber(options.Max) or 100
        if hi <= lo then hi = lo + 1 end
        local rounding = math.clamp(math.floor(tonumber(options.Rounding) or 0), 0, 6)
        local factor = 10 ^ rounding
        -- UE style: the name and value sit inside the bar ('radius: 100px'). Compact = false puts the
        -- name above the bar and 'value/max' inside, as in v1.
        local compact = options.Compact ~= false
        local top = compact and 0 or 13
        local row = self:_row(top + 13 + 6)
        if not compact then
            label(row, options.Text or id, 14, { Size = UDim2.new(1, 0, 0, 10) })
        end
        local outer, inner, edge = box(row, UDim2.new(1, -4, 0, 13), UDim2.fromOffset(0, top))
        outer.Active = true
        local fill = make('Frame', inner, {
            BackgroundColor3 = options.Color or T.Accent, BorderSizePixel = 0,
            Size = UDim2.fromScale(0, 1),
        })
        stroke(fill, darker(options.Color or T.Accent))
        local readout = label(inner, '', 14, { TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 2 })
        local widget = attachChanges({
            Type = 'Slider', Value = lo, Min = lo, Max = hi, Callback = options.Callback, Instance = row,
        })
        local function formatted(n)
            return string.format('%.' .. tostring(rounding) .. 'f', n) .. tostring(options.Suffix or '')
        end
        function widget:SetValue(v)
            v = tonumber(v) or lo
            if v ~= v then v = lo end
            v = math.floor(math.clamp(v, lo, hi) * factor + 0.5) / factor
            fill.Size = UDim2.fromScale((v - lo) / (hi - lo), 1)
            fill.Visible = v > lo
            if compact then
                readout.Text = tostring(options.Text or id) .. ': ' .. formatted(v)
            else
                readout.Text = formatted(v) .. '/' .. formatted(hi)
            end
            if self.Value == v then return end
            eventValue(self, v)
        end
        widget.Value = math.huge
        widget:SetValue(options.Default or lo)
    
        local column = self.Column
        local function updateAt(input)
            local width = inner.AbsoluteSize.X
            if width < 1 then return end
            local fraction = math.clamp((input.Position.X - inner.AbsolutePosition.X) / width, 0, 1)
            widget:SetValue(lo + fraction * (hi - lo))
        end
        track(outer.InputBegan, function(input)
            if not isPress(input) then return end
            if column then column.ScrollingEnabled = false end
            beginDrag(input, updateAt, function()
                if column then column.ScrollingEnabled = true end
            end)
        end)
        hover(outer, edge)
        Library.Options[id] = widget
        return widget
    end
    
    function GroupMethods:AddButton(info, callback)
        local tooltipText
        if type(info) == 'table' then
            callback = info.Func or info.Callback
            tooltipText = info.Tooltip
            info = info.Text or 'Button'
        end
        local row = self:_row(25)
        local outer, inner, edge = box(row, UDim2.new(1, -4, 0, 20), UDim2.new())
        gradient(inner)
        local text = label(inner, tostring(info or 'Button'), 14, { TextXAlignment = Enum.TextXAlignment.Center })
        local hit = make('TextButton', outer, {
            BackgroundTransparency = 1, Text = '', AutoButtonColor = false,
            Size = UDim2.fromScale(1, 1), ZIndex = 3,
        })
        hover(hit, edge)
        local widget = { Instance = row, Tooltip = tooltipText }
        function widget:SetText(v) text.Text = tostring(v) end
        function widget:Press() safeCallback(callback) end
        track(hit.Activated, function()
            inner.BackgroundColor3 = T.Background
            task.delay(0.08, function() if inner.Parent then inner.BackgroundColor3 = T.Main end end)
            widget:Press()
        end)
        return widget
    end
    
    function GroupMethods:AddDropdown(id, options)
        options = options or {}
        id = tostring(id)
        local values = options.Values or {}
        local multi = options.Multi == true
        local hasText = options.Text ~= nil or not options.Compact
        local top = hasText and 13 or 0
        local row = self:_row(top + 20 + 5)
        if hasText then
            label(row, options.Text or id, 14, { Size = UDim2.new(1, 0, 0, 10) })
        end
        local outer, inner, edge = box(row, UDim2.new(1, -4, 0, 20), UDim2.fromOffset(0, top))
        gradient(inner)
        local current = label(inner, '', 14, {
            Position = UDim2.fromOffset(5, 0), Size = UDim2.new(1, -24, 1, 0),
            TextTruncate = Enum.TextTruncate.AtEnd,
        })
        local arrow = label(inner, '>', 14, {
            Position = UDim2.new(1, -16, 0, 0), Size = UDim2.fromOffset(12, 18),
            TextXAlignment = Enum.TextXAlignment.Center,
        })
        local hit = make('TextButton', outer, {
            BackgroundTransparency = 1, Text = '', AutoButtonColor = false,
            Size = UDim2.fromScale(1, 1), ZIndex = 3,
        })
        hover(hit, edge)
        local widget = attachChanges({
            Type = 'Dropdown', Value = multi and {} or nil, Values = values, Multi = multi,
            Callback = options.Callback, Instance = row,
        })
        local function valid(v)
            for _, option in ipairs(values) do
                if option == v then return true end
            end
            return false
        end
        function widget:SetValues(newValues)
            values = type(newValues) == 'table' and newValues or {}
            self.Values = values
            self:SetValue(multi and {} or values[1])
        end
        function widget:SetValue(v)
            if multi then
                local chosen = {}
                if type(v) == 'table' then
                    for key, chosenValue in pairs(v) do
                        if type(key) == 'number' then
                            if valid(chosenValue) then chosen[chosenValue] = true end
                        elseif chosenValue == true and valid(key) then
                            chosen[key] = true
                        end
                    end
                end
                local names = {}
                for _, choice in ipairs(values) do
                    if chosen[choice] then table.insert(names, tostring(choice)) end
                end
                current.Text = #names > 0 and table.concat(names, ', ') or '--'
                eventValue(self, chosen)
            else
                if not valid(v) then
                    v = values[tonumber(v) or 1] or values[1]
                end
                current.Text = v ~= nil and tostring(v) or '--'
                if self.Value ~= v then eventValue(self, v) end
            end
        end
        widget:SetValue(options.Default or (multi and {} or values[1]))
    
        local ITEM = 20
        track(hit.Activated, function()
            if Library._popup and Library._popup:GetAttribute('Owner') == id then clearPopup(); return end
            local n = #values
            local height = math.min(n, 8) * ITEM + 2
            local popup = openPopup(inner, math.max(80, inner.AbsoluteSize.X / Library.Window.Scale.Scale), math.max(height, ITEM + 2))
            popup:SetAttribute('Owner', id)
            arrow.Text = 'v'
            popup.Destroying:Connect(function() if arrow.Parent then arrow.Text = '>' end end)
            local list = make('ScrollingFrame', popup, {
                BackgroundTransparency = 1, BorderSizePixel = 0,
                Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2),
                CanvasSize = UDim2.fromOffset(0, n * ITEM), ScrollBarThickness = n > 8 and 3 or 0,
                ScrollBarImageColor3 = T.Accent, ScrollingDirection = Enum.ScrollingDirection.Y,
            })
            make('UIListLayout', list, { SortOrder = Enum.SortOrder.LayoutOrder })
            local rows = {}
            local function paint()
                for choice, entry in pairs(rows) do
                    local selected = multi and widget.Value[choice] == true or (not multi and widget.Value == choice)
                    entry.TextColor3 = selected and T.Accent or T.Font
                end
            end
            for i, choice in ipairs(values) do
                local item = make('TextButton', list, {
                    LayoutOrder = i, BackgroundColor3 = T.Background, BackgroundTransparency = 1,
                    BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, ITEM), Text = '', AutoButtonColor = false,
                })
                local entry = label(item, tostring(choice), 14, {
                    Position = UDim2.fromOffset(6, 0), Size = UDim2.new(1, -8, 1, 0),
                    TextTruncate = Enum.TextTruncate.AtEnd,
                })
                rows[choice] = entry
                item.MouseEnter:Connect(function() item.BackgroundTransparency = 0.4 end)
                item.MouseLeave:Connect(function() item.BackgroundTransparency = 1 end)
                item.Activated:Connect(function()
                    if multi then
                        local nextValues = {}
                        for key, selected in pairs(widget.Value) do
                            if selected then nextValues[key] = true end
                        end
                        nextValues[choice] = not nextValues[choice] or nil
                        widget:SetValue(nextValues)
                        paint()
                    else
                        widget:SetValue(choice)
                        clearPopup()
                    end
                end)
            end
            paint()
        end)
        Library.Options[id] = widget
        return widget
    end
    
    function GroupMethods:AddInput(id, options)
        options = options or {}
        id = tostring(id)
        local row = self:_row(15 + 20 + 5)
        label(row, options.Text or id, 14, { Size = UDim2.new(1, 0, 0, 15) })
        local outer, inner, edge = box(row, UDim2.new(1, -4, 0, 20), UDim2.fromOffset(0, 15))
        gradient(inner)
        local field = make('TextBox', inner, {
            BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = UDim2.fromOffset(5, 0), Size = UDim2.new(1, -10, 1, 0),
            Font = FONT, TextSize = 14, TextColor3 = T.Font,
            PlaceholderText = tostring(options.Placeholder or ''),
            PlaceholderColor3 = Color3.fromRGB(190, 190, 190),
            Text = tostring(options.Default or ''), ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, ClipsDescendants = true,
        })
        make('UIStroke', field, {
            Color = BLACK, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual,
        })
        hover(outer, edge)
        track(field.Focused, function() edge.Color = T.Accent end)
        local widget = attachChanges({
            Type = 'Input', Value = field.Text, Callback = options.Callback, Instance = row,
        })
        function widget:SetValue(v)
            v = tostring(v or '')
            if options.MaxLength and #v > options.MaxLength then v = string.sub(v, 1, options.MaxLength) end
            if options.Numeric and v ~= '' and not tonumber(v) then v = self.Value end
            field.Text = v
            if self.Value ~= v then eventValue(self, v) end
        end
        track(field.FocusLost, function(enterPressed)
            edge.Color = T.Outline
            if options.Finished and not enterPressed then return end
            widget:SetValue(field.Text)
        end)
        Library.Options[id] = widget
        return widget
    end
    
    local HUE_SEQUENCE = (function()
        local keys = {}
        for i = 0, 6 do
            table.insert(keys, ColorSequenceKeypoint.new(i / 6, Color3.fromHSV((i % 6) / 6, 1, 1)))
        end
        return ColorSequence.new(keys)
    end)()
    
    function GroupMethods:AddColorPicker(id, options)
        options = options or {}
        id = tostring(id)
        local row = self:_row(20)
        local color = typeof(options.Default) == 'Color3' and options.Default or T.Accent
        label(row, options.Text or id, 14, { Size = UDim2.new(1, -36, 0, 13) })
        local swatchOuter = make('Frame', row, {
            BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = UDim2.new(1, -32, 0, 0), Size = UDim2.fromOffset(28, 14),
        })
        stroke(swatchOuter, BLACK)
        local swatch = make('Frame', swatchOuter, {
            BackgroundColor3 = color, BorderSizePixel = 0,
            Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2),
        })
        local swatchEdge = stroke(swatch, darker(color))
        local hit = make('TextButton', row, {
            BackgroundTransparency = 1, Text = '', AutoButtonColor = false,
            Position = UDim2.new(1, -40, 0, -3), Size = UDim2.fromOffset(40, 20), ZIndex = 3,
        })
        local widget = attachChanges({
            Type = 'ColorPicker', Value = color, Callback = options.Callback, Instance = row,
            Title = type(options.Title) == 'string' and options.Title or (options.Text or 'Color picker'),
        })
        local refreshPopup
        function widget:SetValue(v)
            if typeof(v) ~= 'Color3' then return end
            swatch.BackgroundColor3 = v
            swatchEdge.Color = darker(v)
            if refreshPopup then refreshPopup(v) end
            if self.Value ~= v then eventValue(self, v) end
        end
        function widget:SetValueRGB(v) self:SetValue(v) end
    
        track(hit.Activated, function()
            if Library._popup and Library._popup:GetAttribute('Owner') == id then clearPopup(); return end
            local popup = openPopup(swatchOuter, 230, 254)
            popup:SetAttribute('Owner', id)
            make('Frame', popup, {
                BackgroundColor3 = T.Accent, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 2),
            })
            label(popup, widget.Title, 14, { Position = UDim2.fromOffset(6, 4), Size = UDim2.new(1, -12, 0, 16) })
            local h, s, v = widget.Value:ToHSV()
    
            local mapOuter, mapInner = box(popup, UDim2.fromOffset(200, 200), UDim2.fromOffset(6, 24), Color3.fromHSV(h, 1, 1))
            mapInner.BackgroundTransparency = 0
            local white = make('Frame', mapInner, { BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Size = UDim2.fromScale(1, 1) })
            make('UIGradient', white, { Transparency = NumberSequence.new(0, 1) })
            local black = make('Frame', mapInner, { BackgroundColor3 = BLACK, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1) })
            make('UIGradient', black, { Rotation = 90, Transparency = NumberSequence.new(1, 0) })
            local cursor = make('Frame', mapInner, {
                AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1,
                Size = UDim2.fromOffset(6, 6), ZIndex = 3,
            })
            stroke(cursor, Color3.new(1, 1, 1))
    
            local hueOuter, hueInner = box(popup, UDim2.fromOffset(14, 200), UDim2.fromOffset(212, 24), Color3.new(1, 1, 1))
            hueInner.BackgroundTransparency = 0
            make('UIGradient', hueInner, { Rotation = 90, Color = HUE_SEQUENCE })
            local hueCursor = make('Frame', hueInner, {
                AnchorPoint = Vector2.new(0, 0.5), BackgroundColor3 = Color3.new(1, 1, 1),
                BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 2), ZIndex = 3,
            })
            stroke(hueCursor, BLACK)
    
            local _, hexInner = box(popup, UDim2.fromOffset(105, 20), UDim2.fromOffset(6, 230))
            local hexBox = make('TextBox', hexInner, {
                BackgroundTransparency = 1, Size = UDim2.new(1, -8, 1, 0), Position = UDim2.fromOffset(4, 0),
                Font = FONT, TextSize = 14, TextColor3 = T.Font, ClearTextOnFocus = false,
                TextXAlignment = Enum.TextXAlignment.Left, Text = '',
            })
            local _, rgbInner = box(popup, UDim2.fromOffset(107, 20), UDim2.fromOffset(117, 230))
            local rgbBox = make('TextBox', rgbInner, {
                BackgroundTransparency = 1, Size = UDim2.new(1, -8, 1, 0), Position = UDim2.fromOffset(4, 0),
                Font = FONT, TextSize = 14, TextColor3 = T.Font, ClearTextOnFocus = false,
                TextXAlignment = Enum.TextXAlignment.Left, Text = '',
            })
    
            local function show()
                mapInner.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
                cursor.Position = UDim2.fromScale(s, 1 - v)
                hueCursor.Position = UDim2.fromScale(0, h)
                local c = Color3.fromHSV(h, s, v)
                hexBox.Text = '#' .. c:ToHex()
                rgbBox.Text = string.format('%d, %d, %d', math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5))
            end
            local function commit()
                local c = Color3.fromHSV(h, s, v)
                show()
                local saved = refreshPopup
                refreshPopup = nil
                widget:SetValue(c)
                refreshPopup = saved
            end
            refreshPopup = function(c)
                h, s, v = c:ToHSV()
                show()
            end
            popup.Destroying:Connect(function() refreshPopup = nil end)
            show()
    
            local function mapMove(input)
                local p, size, at = screenPoint(input), mapInner.AbsoluteSize, mapInner.AbsolutePosition
                if size.X < 1 or size.Y < 1 then return end
                s = math.clamp((p.X - at.X) / size.X, 0, 1)
                v = 1 - math.clamp((p.Y - at.Y) / size.Y, 0, 1)
                commit()
            end
            local function hueMove(input)
                local p, size, at = screenPoint(input), hueInner.AbsoluteSize, hueInner.AbsolutePosition
                if size.Y < 1 then return end
                h = math.clamp((p.Y - at.Y) / size.Y, 0, 0.9999)
                commit()
            end
            mapOuter.Active, hueOuter.Active = true, true
            mapOuter.InputBegan:Connect(function(input) if isPress(input) then beginDrag(input, mapMove) end end)
            hueOuter.InputBegan:Connect(function(input) if isPress(input) then beginDrag(input, hueMove) end end)
            hexBox.FocusLost:Connect(function()
                local ok, c = pcall(Color3.fromHex, (string.gsub(hexBox.Text, '#', '')))
                if ok and typeof(c) == 'Color3' then h, s, v = c:ToHSV(); commit() else show() end
            end)
            rgbBox.FocusLost:Connect(function()
                local r, g, b = string.match(rgbBox.Text, '^%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)%s*$')
                if r then
                    local c = Color3.fromRGB(math.clamp(tonumber(r), 0, 255), math.clamp(tonumber(g), 0, 255), math.clamp(tonumber(b), 0, 255))
                    h, s, v = c:ToHSV()
                    commit()
                else
                    show()
                end
            end)
        end)
        Library.Options[id] = widget
        return widget
    end
    
    ---------------------------------------------------------------------------------------------------
    -- tabs and groupboxes
    
    local function createGroup(tab, side, name)
        local column = side == 'Right' and tab.Right or tab.Left
        tab._groups = tab._groups + 1
        local outer = make('Frame', column, {
            Name = tostring(name), LayoutOrder = tab._groups,
            BackgroundColor3 = T.Background, BackgroundTransparency = G.Group, BorderSizePixel = 0,
            Size = UDim2.new(1, -2, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
        })
        stroke(outer, T.Outline)
        make('UIPadding', outer, { PaddingBottom = UDim.new(0, 4) })
        -- top edge as measured in UE: outline, black, 1 px accent
        make('Frame', outer, {
            Name = 'Edge', BackgroundColor3 = BLACK, BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 1), ZIndex = 2,
        })
        make('Frame', outer, {
            Name = 'Highlight', BackgroundColor3 = T.Accent, BorderSizePixel = 0,
            Position = UDim2.fromOffset(0, 1), Size = UDim2.new(1, 0, 0, 1), ZIndex = 2,
        })
        label(outer, name, 14, {
            Position = UDim2.fromOffset(4, 2), Size = UDim2.new(1, -8, 0, 18),
            TextXAlignment = Enum.TextXAlignment.Center,
        })
        local body = make('Frame', outer, {
            Name = 'Controls', BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = UDim2.fromOffset(4, 21), Size = UDim2.new(1, -8, 0, 0),
            AutomaticSize = Enum.AutomaticSize.Y,
        })
        make('UIListLayout', body, { SortOrder = Enum.SortOrder.LayoutOrder })
        return setmetatable({ Body = body, Instance = outer, Column = column, Name = tostring(name), _order = 0 },
            { __index = GroupMethods })
    end
    
    local function makeColumn(page, side)
        local column = make('ScrollingFrame', page, {
            Name = side, BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = side == 'Left' and UDim2.fromOffset(7, 7) or UDim2.new(0.5, 5, 0, 7),
            Size = UDim2.new(0.5, -10, 1, -14),
            CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
            ScrollingDirection = Enum.ScrollingDirection.Y, ScrollBarThickness = 0,
            TopImage = '', BottomImage = '', ElasticBehavior = Enum.ElasticBehavior.WhenScrollable,
        })
        make('UIListLayout', column, {
            SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 8),
            HorizontalAlignment = Enum.HorizontalAlignment.Center,
        })
        make('UIPadding', column, {
            PaddingTop = UDim.new(0, 1), PaddingBottom = UDim.new(0, 4),
        })
        return column
    end
    
    local WindowMethods = {}
    
    function WindowMethods:AddTab(info)
        local name = type(info) == 'table' and (info.Title or info.Name or 'tab') or info
        name = tostring(name or 'tab')
        for _, existing in ipairs(self.Tabs) do
            if existing.Name == name then return existing end
        end
        local width = textWidth(name, 16) + 12
        local button = make('TextButton', self.TabsBar, {
            Name = name .. '_Tab', LayoutOrder = #self.Tabs + 1,
            BackgroundColor3 = T.Background, BackgroundTransparency = G.Tab, BorderSizePixel = 0,
            Size = UDim2.fromOffset(width, 21), Text = '', AutoButtonColor = false,
        })
        stroke(button, T.Outline)
        local text = label(button, name, 16, {
            Size = UDim2.new(1, 0, 1, -1), TextXAlignment = Enum.TextXAlignment.Center,
        })
        -- top edge as measured in UE: outline, black, and a 1 px accent line on the active tab
        make('Frame', button, {
            Name = 'Edge', BackgroundColor3 = BLACK, BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 1), ZIndex = 2,
        })
        local blocker = make('Frame', button, {
            Name = 'ActiveLine', BackgroundColor3 = T.Accent, BorderSizePixel = 0,
            Position = UDim2.fromOffset(0, 1), Size = UDim2.new(1, 0, 0, 1),
            Visible = false, ZIndex = 2,
        })
        local page = make('Frame', self.Pages, {
            Name = name .. '_Page', BackgroundTransparency = 1, BorderSizePixel = 0,
            Size = UDim2.fromScale(1, 1), Visible = false,
        })
        local tab = {
            Name = name, Button = button, Underline = blocker, Label = text,
            Page = page, ParentWindow = self, _groups = 0,
            Left = makeColumn(page, 'Left'), Right = makeColumn(page, 'Right'),
        }
        function tab:AddLeftGroupbox(title) return createGroup(self, 'Left', title) end
        function tab:AddRightGroupbox(title) return createGroup(self, 'Right', title) end
        function tab:AddGroupbox(info)
            info = type(info) == 'table' and info or { Name = tostring(info) }
            return createGroup(self, info.Side == 2 and 'Right' or (info.Side == 'Right' and 'Right' or 'Left'), info.Name or 'Groupbox')
        end
        function tab:ShowTab() self.ParentWindow:ShowTab(self) end
        table.insert(self.Tabs, tab)
        track(button.Activated, function() self:ShowTab(tab) end)
        if #self.Tabs == 1 then self:ShowTab(tab) end
        return tab
    end
    
    function WindowMethods:ShowTab(selected)
        if type(selected) == 'string' then
            for _, tab in ipairs(self.Tabs) do
                if tab.Name == selected then selected = tab; break end
            end
        end
        if type(selected) ~= 'table' then return end
        clearPopup()
        for _, tab in ipairs(self.Tabs) do
            local active = tab == selected
            tab.Page.Visible = active
            tab.Underline.Visible = active
            tab.Button.BackgroundTransparency = active and G.TabActive or G.Tab
            tab.Label.TextColor3 = T.Font
        end
        self.ActiveTab = selected
    end
    
    function WindowMethods:SetVisible(visible)
        clearPopup()
        if Drag.input then endDrag() end
        self.Holder.Visible = not not visible
    end
    function WindowMethods:Toggle()
        self:SetVisible(not self.Holder.Visible)
    end
    function WindowMethods:SetTitle(_)
        -- v1 behaviour: the title is fixed; use SetWindowTitle to change it.
        self.Title.Text = CONFIG.Title
    end
    function WindowMethods:SetWindowTitle(value)
        self.Title.Text = tostring(value or '')
    end
    
    ---------------------------------------------------------------------------------------------------
    -- wallpaper: download once, cache on disk, load with getcustomasset, animate
    
    local JPEG_MAGIC, PNG_MAGIC = '\255\216\255', '\137PNG'
    
    local function httpGet(url)
        local requester = (type(request) == 'function' and request)
            or (type(http_request) == 'function' and http_request)
            or (type(syn) == 'table' and type(syn.request) == 'function' and syn.request)
        if requester then
            local ok, response = pcall(requester, { Url = url, Method = 'GET' })
            if not ok then return nil, tostring(response) end
            if type(response) ~= 'table' or response.StatusCode ~= 200 then
                return nil, 'HTTP ' .. tostring(type(response) == 'table' and response.StatusCode or response)
            end
            return response.Body
        end
        local ok, body = pcall(function() return game:HttpGet(url) end)
        if not ok then return nil, tostring(body) end
        return body
    end
    
    -- Returns an rbxasset:// content id or nil, reason.
    local function cachedAsset(spec)
        if type(getcustomasset) ~= 'function' or type(writefile) ~= 'function'
            or type(readfile) ~= 'function' or type(isfile) ~= 'function' then
            return nil, 'executor has no getcustomasset/file API'
        end
        local function valid(data)
            if type(data) ~= 'string' then return false end
            if spec.Bytes and #data ~= spec.Bytes then return false end
            local head = string.sub(data, 1, 4)
            return string.sub(head, 1, 3) == JPEG_MAGIC or head == PNG_MAGIC
        end
        local okCached, cached = pcall(function() return isfile(spec.File) and readfile(spec.File) end)
        if not (okCached and valid(cached)) then
            local body, err = httpGet(spec.Url)
            if not body then return nil, 'download failed: ' .. tostring(err) end
            if not valid(body) then
                return nil, string.format('unexpected file (%d bytes, want %s)', #body, tostring(spec.Bytes))
            end
            local folder = string.match(spec.File, '^(.*)/[^/]+$')
            if folder and type(isfolder) == 'function' and type(makefolder) == 'function' and not isfolder(folder) then
                pcall(makefolder, folder)
            end
            local okWrite, writeErr = pcall(writefile, spec.File, body)
            if not okWrite then return nil, 'writefile failed: ' .. tostring(writeErr) end
        end
        local okAsset, asset = pcall(getcustomasset, spec.File)
        if not okAsset or type(asset) ~= 'string' or asset == '' then
            return nil, 'getcustomasset failed: ' .. tostring(asset)
        end
        return asset
    end
    
    local function createBackdrop(window, inner)
        local spec = CONFIG.Background
        local motion = spec.Motion
        local backdrop = make('Frame', inner, {
            Name = 'Backdrop', BackgroundTransparency = 1, BorderSizePixel = 0,
            Size = UDim2.fromScale(1, 1), ClipsDescendants = true, ZIndex = 0,
        })
        local wall = make('ImageLabel', backdrop, {
            Name = 'OneXyozWallpaper', BackgroundTransparency = 1, BorderSizePixel = 0,
            -- 0.999, not 1: a fully transparent image is not fetched until it becomes visible.
            Image = '', ImageTransparency = 0.999, ScaleType = Enum.ScaleType.Stretch,
            Size = UDim2.fromScale(1, 1),
        })
        local glow = make('ImageLabel', wall, {
            Name = 'Glow', BackgroundTransparency = 1, BorderSizePixel = 0,
            AnchorPoint = Vector2.new(0.5, 0.5), Image = '', ImageTransparency = 0.999,
            ImageColor3 = spec.Glow.Color,
            Position = UDim2.fromScale(spec.Glow.At.X, spec.Glow.At.Y),
            Size = UDim2.fromScale(spec.Glow.Size, spec.Glow.Size * spec.Pixels.X / spec.Pixels.Y),
        })
        local snowLayer = make('Frame', backdrop, {
            Name = 'Snow', BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromScale(1, 1),
            Visible = false,
        })
        local scrim = make('Frame', backdrop, {
            Name = 'Scrim', BackgroundColor3 = BLACK, BackgroundTransparency = 0, BorderSizePixel = 0,
            Size = UDim2.fromScale(1, 1), Visible = false,
        })
        make('UIGradient', scrim, {
            Rotation = 90,
            Transparency = NumberSequence.new({
                NumberSequenceKeypoint.new(0, 0.45), NumberSequenceKeypoint.new(0.09, 0.80),
                NumberSequenceKeypoint.new(0.5, 0.88), NumberSequenceKeypoint.new(1, 0.62),
            }),
        })
    
        local flakes = {}
        local rng = Random.new()
        local sizeRange = typeof(motion.SnowSize) == 'Vector2' and motion.SnowSize or Vector2.new(2.5, 6.5)
        for i = 1, math.clamp(math.floor(tonumber(motion.Snow) or 0), 0, 500) do
            local depth = rng:NextNumber()
            local size = sizeRange.X + depth * (sizeRange.Y - sizeRange.X)
            local flake = make('Frame', snowLayer, {
                BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0,
                BackgroundTransparency = 0.45 - depth * 0.35, AnchorPoint = Vector2.new(0.5, 0.5),
                Size = UDim2.fromOffset(size, size),
            })
            make('UICorner', flake, { CornerRadius = UDim.new(1, 0) })
            flakes[i] = {
                frame = flake, x = rng:NextNumber(), y = rng:NextNumber(),
                speed = 0.035 + depth * 0.075, sway = 0.004 + depth * 0.010,
                freq = 0.4 + rng:NextNumber() * 0.8, phase = rng:NextNumber() * math.pi * 2,
            }
        end
    
        local cameraMoves = motion.ZoomMax ~= motion.ZoomMin or motion.Pan ~= 0 or motion.Parallax ~= 0
        local state = { ready = false, t0 = os.clock(), px = 0, py = 0, touch = nil, touchAt = 0, connection = nil }
        window.Backdrop = state
    
        local function layout(t, dt)
            local cw, ch = window.W - 2, window.H - 2
            local pixels = spec.Pixels
            local cover = math.max(cw / pixels.X, ch / pixels.Y)
            local zoom = 1
            local panX, panY = 0, 0
            if Library.MotionEnabled then
                local k = 0.5 - 0.5 * math.cos(2 * math.pi * t / motion.ZoomPeriod)
                zoom = motion.ZoomMin + (motion.ZoomMax - motion.ZoomMin) * k
                panX = math.sin(2 * math.pi * t / motion.PanPeriod) * motion.Pan
                panY = math.cos(2 * math.pi * t / (motion.PanPeriod * 1.37)) * motion.Pan * 0.6
                -- parallax toward the pointer (mouse, or the last touch for a few seconds)
                local target
                if state.touch and os.clock() - state.touchAt < 4 then
                    target = state.touch
                elseif UIS.MouseEnabled then
                    target = UIS:GetMouseLocation() - GuiService:GetGuiInset()
                end
                local view = window.ScreenGui.AbsoluteSize
                local tx, ty = 0, 0
                if target and view.X > 0 and view.Y > 0 then
                    tx = math.clamp(target.X / view.X * 2 - 1, -1, 1) * motion.Parallax
                    ty = math.clamp(target.Y / view.Y * 2 - 1, -1, 1) * motion.Parallax
                end
                local a = 1 - math.exp(-(dt or 0) * 3)
                state.px = state.px + (tx - state.px) * a
                state.py = state.py + (ty - state.py) * a
            end
            local iw, ih = pixels.X * cover * zoom, pixels.Y * cover * zoom
            local fx = spec.Focus.X + panX + state.px
            local fy = spec.Focus.Y + panY + state.py
            local x = math.clamp(cw / 2 - fx * iw, cw - iw, 0)
            local y = math.clamp(ch / 2 - fy * ih, ch - ih, 0)
            wall.Size = UDim2.fromOffset(iw, ih)
            wall.Position = UDim2.fromOffset(x, y)
        end
        state.layout = layout
    
        local function step(dt)
            if Library._dead or not state.ready then return end
            if not window.Holder.Visible or not Library.MotionEnabled then return end
            local t = os.clock() - state.t0
            if cameraMoves then layout(t, dt) end
            if spec.Glow.Enabled then
                local flicker = math.sin(t * 7.3) * math.sin(t * 2.17 + 1.3) * 0.10 + math.sin(t * 13.1) * 0.03
                glow.ImageTransparency = math.clamp(0.50 + flicker, 0, 1)
            end
            if snowLayer.Visible then
                for _, f in ipairs(flakes) do
                    f.y = f.y + f.speed * dt
                    if f.y > 1.03 then
                        f.y = -0.03
                        f.x = rng:NextNumber()
                    end
                    f.frame.Position = UDim2.fromScale(f.x + math.sin(t * f.freq + f.phase) * f.sway * 4, f.y)
                end
            end
        end
        state.connection = RunService.RenderStepped:Connect(step)
        table.insert(Library._connections, state.connection)
        track(UIS.InputBegan, function(input)
            if input.UserInputType == Enum.UserInputType.Touch then
                state.touch, state.touchAt = screenPoint(input), os.clock()
            end
        end)
        track(UIS.InputChanged, function(input)
            if input.UserInputType == Enum.UserInputType.Touch then
                state.touch, state.touchAt = screenPoint(input), os.clock()
            end
        end)
    
        function state.apply()
            snowLayer.Visible = Library.MotionEnabled and #flakes > 0
            glow.Visible = spec.Glow.Enabled == true
            if not Library.MotionEnabled then
                glow.ImageTransparency = 0.5
                state.px, state.py = 0, 0
            end
            layout(os.clock() - state.t0, 0)
        end
    
        task.spawn(function()
            local asset, err = cachedAsset(spec)
            if Library._dead or not wall.Parent then return end
            if not asset then
                warn('[1xyoz UI] wallpaper unavailable (' .. tostring(err) .. '); using the plain theme')
                window.WallpaperError = err
                return
            end
            wall.Image = asset
            if spec.Glow.Enabled then
                local glowAsset = cachedAsset(spec.Glow)
                if glowAsset and glow.Parent then glow.Image = glowAsset end
            end
            local started = os.clock()
            while not wall.IsLoaded and os.clock() - started < 20 and not Library._dead and wall.Parent do
                task.wait(0.1)
            end
            if Library._dead or not wall.Parent then return end
            window.WallpaperLoaded = wall.IsLoaded
            window.WallpaperLoadSeconds = os.clock() - started
            scrim.Visible = true
            state.ready = true
            state.apply()
            TweenService:Create(wall, TweenInfo.new(0.6, Enum.EasingStyle.Quad), { ImageTransparency = 0 }):Play()
        end)
        return wall
    end
    
    ---------------------------------------------------------------------------------------------------
    -- window
    
    local function fitScreen(window)
        local screen = window.ScreenGui
        local view = screen.AbsoluteSize
        if view.X < 50 or view.Y < 50 then
            local camera = workspace.CurrentCamera
            view = camera and camera.ViewportSize or Vector2.new(1280, 720)
        end
        local sc = CONFIG.Scale
        local touchOnly = UIS.TouchEnabled and not UIS.KeyboardEnabled
        local maxScale = touchOnly and sc.TouchMax or sc.DesktopMax
        local size = CONFIG.Size
        local s = math.min(view.X * sc.FitX / size.X, view.Y * sc.FitY / size.Y)
        s = math.clamp(s, sc.Min, maxScale)
        window.W = math.floor(math.min(size.X, view.X * sc.FitX / s))
        window.H = math.floor(math.min(size.Y, view.Y * sc.FitY / s))
        window.Holder.Size = UDim2.fromOffset(window.W, window.H)
        window.Scale.Scale = s
        window.OverlayScale.Scale = s
        window.Overlay.Size = UDim2.fromOffset(view.X / s, view.Y / s)
        -- keep the title bar reachable after a resize
        local maxX = math.max(0, view.X / 2 + window.W * s / 2 - 60)
        local maxY = math.max(0, view.Y / 2 - 10)
        window.Offset = Vector2.new(math.clamp(window.Offset.X, -maxX, maxX), math.clamp(window.Offset.Y, -maxY, maxY))
        if window.Holder.Parent == screen then
            window.Holder.Position = UDim2.new(0.5, window.Offset.X, 0.5, window.Offset.Y)
        end
        if window.Backdrop and window.Backdrop.ready then window.Backdrop.layout(os.clock() - window.Backdrop.t0, 0) end
    end
    
    function Library:CreateWindow(_)
        assert(not self._dead, '[1xyoz UI] Library was unloaded')
        if self.Window and self.Window.Holder and self.Window.Holder.Parent then
            self.Window:SetVisible(true)
            return self.Window
        end
        local screen = make('ScreenGui', nil, {
            Name = 'OneXyozStandaloneUI', ResetOnSpawn = false, IgnoreGuiInset = true,
            ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 1000, Enabled = true,
        })
        pcall(function() screen.ScreenInsets = Enum.ScreenInsets.None end)
        if type(protectgui) == 'function' then pcall(protectgui, screen) end
        local okParent, parentErr = pcall(function() screen.Parent = rootParent() end)
        if not okParent or not screen.Parent then
            local fallbackOK = pcall(function() screen.Parent = LocalPlayer:WaitForChild('PlayerGui', 10) end)
            assert(fallbackOK and screen.Parent, '[1xyoz UI] ScreenGui parenting failed: ' .. tostring(parentErr))
        end
        self.ScreenGui = screen
    
        local size = CONFIG.Size
        local holder = make('Frame', screen, {
            Name = 'OneXyozWindow', AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(size.X, size.Y),
            BackgroundTransparency = 1, BorderSizePixel = 0, Visible = true, ZIndex = 1, Active = true,
        })
        stroke(holder, BLACK)
        local fitScale = make('UIScale', holder, { Scale = 1 })
        local inner = make('Frame', holder, {
            Name = 'Inner', BackgroundColor3 = T.Main, BorderSizePixel = 0,
            Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2), ClipsDescendants = true,
        })
        stroke(inner, T.Outline)
    
        local title = label(inner, CONFIG.Title, 16, {
            Name = 'Title', Size = UDim2.new(1, 0, 0, 25), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 2,
        })
        local version = label(inner, CONFIG.Version, 14, {
            Name = 'Version', Position = UDim2.fromOffset(-8, 0), Size = UDim2.new(1, 0, 0, 25),
            TextXAlignment = Enum.TextXAlignment.Right, RichText = true, ZIndex = 2,
        })
        local dragBar = make('Frame', inner, {
            Name = 'DragBar', BackgroundTransparency = 1, BorderSizePixel = 0,
            Size = UDim2.new(1, 0, 0, 25), Active = true, ZIndex = 3,
        })
    
        local section = make('Frame', inner, {
            Name = 'MainSection', BackgroundColor3 = T.Background, BackgroundTransparency = G.Section,
            BorderSizePixel = 0, Position = UDim2.fromOffset(8, 25), Size = UDim2.new(1, -16, 1, -33), ZIndex = 2,
        })
        stroke(section, T.Outline)
        local tabBar = make('ScrollingFrame', section, {
            Name = 'TabBar', BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = UDim2.fromOffset(8, 7), Size = UDim2.new(1, -16, 0, 23), ZIndex = 3,
            CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.X,
            ScrollingDirection = Enum.ScrollingDirection.X, ScrollBarThickness = 0,
            ElasticBehavior = Enum.ElasticBehavior.WhenScrollable,
        })
        make('UIListLayout', tabBar, {
            FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder,
            Padding = UDim.new(0, 0),
        })
        make('UIPadding', tabBar, {
            PaddingLeft = UDim.new(0, 1), PaddingRight = UDim.new(0, 1), PaddingTop = UDim.new(0, 1),
        })
        local container = make('Frame', section, {
            Name = 'TabContainer', BackgroundColor3 = T.Main, BackgroundTransparency = G.Container,
            BorderSizePixel = 0, Position = UDim2.fromOffset(8, 30), Size = UDim2.new(1, -16, 1, -38), ZIndex = 2,
        })
        stroke(container, T.Outline)
    
        -- popup layer (same scale as the window) and the click-away catcher behind popups
        local overlay = make('Frame', screen, {
            Name = 'Overlay', BackgroundTransparency = 1, BorderSizePixel = 0,
            Position = UDim2.new(), Size = UDim2.fromScale(1, 1), ZIndex = 50,
        })
        local overlayScale = make('UIScale', overlay, { Scale = 1 })
        local catcher = make('TextButton', overlay, {
            Name = 'PopupCatcher', BackgroundTransparency = 1, Text = '', AutoButtonColor = false,
            Size = UDim2.fromScale(1, 1), Visible = false, ZIndex = 1,
        })
    
        local tb = CONFIG.ToggleButton
        local toggle = make('TextButton', screen, {
            Name = 'ToggleUI', Position = tb.Position, Size = UDim2.fromOffset(tb.Size.X, tb.Size.Y),
            BackgroundTransparency = 1, BorderSizePixel = 0, Text = '', AutoButtonColor = false,
            ZIndex = 60, Active = true,
        })
        stroke(toggle, BLACK)
        local toggleInner = make('Frame', toggle, {
            BackgroundColor3 = T.Background, BorderSizePixel = 0,
            Position = UDim2.fromOffset(1, 1), Size = UDim2.new(1, -2, 1, -2),
        })
        stroke(toggleInner, T.Accent)
        label(toggleInner, tb.Text, 14, { Position = UDim2.fromOffset(7, 0), Size = UDim2.new(1, -7, 1, 0) })
    
        local window = setmetatable({
            ScreenGui = screen, Holder = holder, Inner = inner, Scale = fitScale,
            Title = title, VersionLabel = version, TabsBar = tabBar, Pages = container, Section = section,
            Overlay = overlay, OverlayScale = overlayScale, PopupCatcher = catcher,
            ToggleButton = toggle, Tabs = {}, W = size.X, H = size.Y, Offset = Vector2.new(0, 0),
        }, { __index = WindowMethods })
        self.Window = window
        window.Wallpaper = createBackdrop(window, inner)
    
        track(catcher.Activated, clearPopup)
        track(toggle.Activated, function() window:Toggle() end)
    
        -- window drag by the title bar (mouse and touch). Skipped when a host script re-parented the
        -- holder to move it itself (BaseballHelper's drag anchor).
        track(dragBar.InputBegan, function(input)
            if not isPress(input) or holder.Parent ~= screen then return end
            local startPoint, startOffset = input.Position, window.Offset
            beginDrag(input, function(moved)
                local view = screen.AbsoluteSize
                local s = fitScale.Scale
                local maxX = math.max(0, view.X / 2 + window.W * s / 2 - 60)
                local maxY = math.max(0, view.Y / 2 - 10)
                local delta = moved.Position - startPoint
                window.Offset = Vector2.new(
                    math.clamp(startOffset.X + delta.X, -maxX, maxX),
                    math.clamp(startOffset.Y + delta.Y, -maxY, maxY))
                holder.Position = UDim2.new(0.5, window.Offset.X, 0.5, window.Offset.Y)
            end)
        end)
        track(UIS.InputChanged, function(input)
            local active = Drag.input
            if not active or not Drag.move then return end
            if input == active or (active.UserInputType == Enum.UserInputType.MouseButton1
                and input.UserInputType == Enum.UserInputType.MouseMovement) then
                Drag.move(input)
            end
        end)
        track(UIS.InputEnded, function(input)
            local active = Drag.input
            if active and (input == active or (active.UserInputType == Enum.UserInputType.MouseButton1
                and input.UserInputType == Enum.UserInputType.MouseButton1)) then
                endDrag()
            end
        end)
        track(UIS.InputBegan, function(input, processed)
            if processed or not Library.ToggleKeybind then return end
            if input.KeyCode == Library.ToggleKeybind then window:Toggle() end
        end)
    
        track(screen:GetPropertyChangedSignal('AbsoluteSize'), function()
            if not Library._dead then fitScreen(window) end
        end)
        local cameraConnection
        local function bindViewport()
            if cameraConnection then cameraConnection:Disconnect() end
            local camera = workspace.CurrentCamera
            if camera then
                cameraConnection = camera:GetPropertyChangedSignal('ViewportSize'):Connect(function()
                    if not Library._dead then fitScreen(window) end
                end)
            end
            if not Library._dead then fitScreen(window) end
        end
        track(workspace:GetPropertyChangedSignal('CurrentCamera'), bindViewport)
        table.insert(self._connections, { Disconnect = function()
            if cameraConnection then cameraConnection:Disconnect() end
        end })
        bindViewport()
        task.defer(function()
            if not Library._dead and holder.Parent then fitScreen(window) end
        end)
        return window
    end
    
    function Library:Toggle()
        if self.Window then self.Window:Toggle() end
    end
    
    function Library:SetMotion(enabled)
        self.MotionEnabled = enabled == true
        local window = self.Window
        if window and window.Backdrop and window.Backdrop.ready then window.Backdrop.apply() end
    end
    
    function Library:Unload()
        if self._dead then return end
        self._dead = true
        clearPopup()
        Drag.input, Drag.move, Drag.finish = nil, nil, nil
        for _, connection in ipairs(self._connections) do
            pcall(function() connection:Disconnect() end)
        end
        table.clear(self._connections)
        if self.ScreenGui then
            self.ScreenGui:Destroy()
            self.ScreenGui = nil
        end
        self.Window = nil
        table.clear(self.Options)
        table.clear(self.Toggles)
        if ENV.OneXyozUILibrary == self then ENV.OneXyozUILibrary = nil end
    end
    
    -- Auto-start (v1 behaviour): loading the library alone shows a window with an empty 'main' tab.
    Library:CreateWindow():AddTab('main')
    return Library
end
local previousOptions = ENV.OneXyozUIOptions
ENV.OneXyozUIOptions = {Title='1xyoz | Universal', Version='v1.1', Font=Enum.Font.Code,
    Background={Motion={Snow=90, Enabled=Config.Motion}}}
Library = createLibrary()
ENV.OneXyozUIOptions = previousOptions
Window = Library:CreateWindow()

local function bindToggle(group, key, text, extra)
    local t = group:AddToggle(key, {Text=text, Default=Config[key], Risk=extra and extra.Risk, Callback=function(v)
        Config[key] = v
        if extra and extra.OnChange then extra.OnChange(v) end
        log(text .. (v and ' 켜짐' or ' 꺼짐'))
    end})
    Toggles[key] = t
    return t
end
local function bindSlider(group, key, text, lo, hi, rounding, suffix)
    return group:AddSlider(key, {Text=text, Min=lo, Max=hi, Default=Config[key], Rounding=rounding or 0,
        Suffix=suffix, Callback=function(v) Config[key] = v; saveConfig() end})
end
local function bindInput(group, key, text, placeholder)
    return group:AddInput(key, {Text=text, Default=Config[key], Placeholder=placeholder, Callback=function(v)
        Config[key] = v; refreshKeywords(); saveConfig()
    end})
end
local function bindDropdown(group, key, text)
    return group:AddDropdown(key, {Text=text, Values=CHOICES[key], Default=Config[key], Callback=function(v)
        if v then Config[key] = v; saveConfig() end
    end})
end

-- main
local Main = Window:AddTab('main')
local Farm = Main:AddLeftGroupbox('파밍')
bindToggle(Farm, 'AutoFarm', '오토 팜')
bindToggle(Farm, 'StickBehind', '몹 뒤 고정', {OnChange=function(v) if not v and not App.Target then App.Lock = nil end end})
bindToggle(Farm, 'KillAura', '킬 오라')
bindToggle(Farm, 'AutoBoss', '오토 보스', {OnChange=function() App.LastBossSeen = os.clock() end})
bindToggle(Farm, 'AutoRaid', '오토 레이드')
Farm:AddDivider()
bindInput(Farm, 'MobFilter', '몹 이름 필터 (쉼표 구분, 비우면 전체)', 'goblin, slime')
bindInput(Farm, 'IgnoreFilter', '제외할 이름', 'npc, dummy')
Farm:AddToggle('SkipTalkNpc', {Text='대화/상점 NPC 제외', Default=Config.SkipTalkNpc,
    Callback=function(v) Config.SkipTalkNpc = v; saveConfig() end})
bindSlider(Farm, 'FarmRange', '탐색 범위', 50, 10000, 0, ' studs')
bindSlider(Farm, 'BehindDist', '뒤 거리', 0, 20, 1)
bindSlider(Farm, 'BehindHeight', '높이', -10, 30, 1)
Farm:AddButton('현재 목록 새로고침 / 제외 초기화', function()
    App.Ignored = setmetatable({}, {__mode='k'})
    local n = 0
    for m in pairs(Mobs) do if mobAlive(m) then n = n + 1 end end
    log('살아있는 Humanoid 모델 ' .. n .. '개, 제외 목록 초기화')
end)
local Live = Main:AddRightGroupbox('상태')
Labels.State = Live:AddLabel('상태: 대기', true)
Labels.Detail = Live:AddLabel('', true)
Labels.Target = Live:AddLabel('대상: -', true)
Live:AddDivider()
Labels.Kills = Live:AddLabel('처치: 0')
Labels.Picked = Live:AddLabel('회수: 0')
Labels.Sells = Live:AddLabel('판매 시도: 0')
Labels.OneShots = Live:AddLabel('한방컷 시도: 0')
Labels.Mobs = Live:AddLabel('주변 몹: 0')
Labels.Elapsed = Live:AddLabel('실행 시간: 00:00:00')
local BossBox = Main:AddRightGroupbox('보스 / 레이드')
bindInput(BossBox, 'BossKeywords', '보스 키워드', 'boss, 보스')
bindSlider(BossBox, 'BossHealth', '보스 판정 최대체력 (0=끔)', 0, 1000000, 0)
bindToggle(BossBox, 'HopNoBoss', '보스 없으면 서버 이동')
bindSlider(BossBox, 'BossWait', '보스 대기', 5, 300, 0, '초')
bindInput(BossBox, 'RaidKeywords', '레이드 키워드', 'raid, 던전')

-- combat
local Combat = Window:AddTab('전투')
local Power = Combat:AddLeftGroupbox('강화')
bindToggle(Power, 'OneShot', '한방컷', {Risk=true})
bindDropdown(Power, 'OneShotMode', '한방컷 방식')
bindToggle(Power, 'TouchGod', '무적 (터치 데미지 차단)')
bindSlider(Power, 'RetreatHP', '체력 이하 시 후퇴 (0=끔)', 0, 90, 0, '%')
bindToggle(Power, 'NoCooldown', '쿨타임 제거')
Power:AddToggle('CooldownGC', {Text='쿨타임 제거: 스크립트 테이블까지', Default=Config.CooldownGC, Risk=true,
    Callback=function(v) Config.CooldownGC = v; saveConfig(); if not v then restoreGcCooldowns() end end})
bindToggle(Power, 'Hitbox', '히트박스 확대')
bindSlider(Power, 'HitboxSize', '히트박스 크기', 2, 60, 0)
Power:AddToggle('HitboxShow', {Text='히트박스 표시', Default=Config.HitboxShow, Callback=function(v) Config.HitboxShow = v; saveConfig() end})
local AttackBox = Combat:AddRightGroupbox('공격')
bindDropdown(AttackBox, 'AttackMethod', '공격 방식')
bindSlider(AttackBox, 'AttackDelay', '공격 간격', 0.05, 2, 2, '초')
bindSlider(AttackBox, 'AuraRange', '킬 오라 범위', 5, 100, 0, ' studs')
bindSlider(AttackBox, 'AuraTargets', '킬 오라 최대 대상', 1, 20, 0)
bindSlider(AttackBox, 'TargetTimeout', '대상 제한 시간', 10, 300, 0, '초')
AttackBox:AddToggle('AutoEquip', {Text='무기 자동 장착', Default=Config.AutoEquip, Callback=function(v) Config.AutoEquip = v; saveConfig() end})
local weaponValues = {'(자동)'}
if Config.Weapon ~= '' then table.insert(weaponValues, Config.Weapon) end
local WeaponDrop = AttackBox:AddDropdown('WeaponPick', {Text='무기 (자동=첫 번째 툴)', Values=weaponValues,
    Default=Config.Weapon ~= '' and Config.Weapon or '(자동)',
    Callback=function(v) if v then Config.Weapon = v == '(자동)' and '' or v; saveConfig() end end})
AttackBox:AddButton('무기 목록 새로고침', function()
    local keep = Config.Weapon
    local names = {'(자동)'}
    local seen = {}
    for _, root in ipairs({Player:FindFirstChildOfClass('Backpack'), Player.Character}) do
        if root then
            for _, t in ipairs(root:GetChildren()) do
                if t:IsA('Tool') and not seen[t.Name] then seen[t.Name] = true; table.insert(names, t.Name) end
            end
        end
    end
    if keep ~= '' and not seen[keep] then table.insert(names, keep) end
    WeaponDrop:SetValues(names)
    WeaponDrop:SetValue(keep ~= '' and keep or '(자동)')
    log('무기 ' .. (#names - 1) .. '개')
end)

-- items
local Items = Window:AddTab('아이템')
local LootBox = Items:AddLeftGroupbox('드롭 자동 회수')
bindToggle(LootBox, 'AutoLoot', '드롭 자동 회수')
bindSlider(LootBox, 'LootRange', '회수 범위', 20, 2000, 0, ' studs')
bindInput(LootBox, 'LootKeywords', '드롭 키워드', 'coin, drop')
LootBox:AddButton('지금 한 번 회수', function()
    task.spawn(function()
        local was = Config.AutoLoot
        Config.AutoLoot = true
        local n = collectLoot()
        Config.AutoLoot = was
        log('수동 회수: ' .. n .. '개 상호작용')
    end)
end)
local SellBox = Items:AddRightGroupbox('자동 판매')
bindToggle(SellBox, 'AutoSell', '자동 판매')
bindSlider(SellBox, 'SellInterval', '판매 간격', 10, 600, 0, '초')
bindInput(SellBox, 'SellKeywords', '판매 키워드', 'sell, 판매')
SellBox:AddButton('지금 판매', function() task.spawn(doSell) end)
SellBox:AddLabel('판매 NPC의 프롬프트/클릭 → 새로 뜬 "모두 판매" 또는 "판매" 버튼 순서로 실행합니다.', true)

-- teleport
local Move = Window:AddTab('이동')
local WpBox = Move:AddLeftGroupbox('위치 텔레포트')
local wpName = WpBox:AddInput('WpName', {Text='위치 이름', Placeholder='상점, 보스방'})
local wpDrop = WpBox:AddDropdown('WpList', {Text='저장된 위치', Values=waypointNames()})
WpBox:AddButton('현재 위치 저장', function()
    local root = rootPart()
    local name = tostring(wpName.Value or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if not root or name == '' then log('캐릭터 또는 이름이 없습니다.'); return end
    local p = root.Position
    Waypoints[name] = {p.X, p.Y, p.Z}
    writeJSON(WAYPOINTS, Waypoints)
    wpDrop:SetValues(waypointNames())
    wpDrop:SetValue(name)
    log('위치 저장: ' .. name)
end)
WpBox:AddButton('선택 위치로 이동', function()
    local v = Waypoints[wpDrop.Value or '']
    if type(v) == 'table' then task.spawn(moveTo, CFrame.new(v[1], v[2] + 3, v[3])) end
end)
WpBox:AddButton('선택 위치 삭제', function()
    local name = wpDrop.Value
    if name and Waypoints[name] then
        Waypoints[name] = nil
        writeJSON(WAYPOINTS, Waypoints)
        wpDrop:SetValues(waypointNames())
        log('위치 삭제: ' .. name)
    end
end)
WpBox:AddDivider()
WpBox:AddButton('현재 위치를 후퇴 지점으로', function()
    local root = rootPart()
    if root then App.SafeSpot = root.CFrame; log('후퇴 지점 설정') end
end)
local search = WpBox:AddInput('SearchName', {Text='이름으로 찾기', Placeholder='Spawn, Shop, Boss'})
WpBox:AddButton('찾아서 이동', function()
    task.spawn(function()
        local v = searchWorld(search.Value)
        if not v then log('찾지 못함: ' .. tostring(search.Value)); return end
        local p = position(v)
        log('이동: ' .. v:GetFullName():sub(1, 120))
        moveTo(CFrame.new(p + Vector3.new(0, 4, 0)))
    end)
end)
local PlayerBox = Move:AddRightGroupbox('플레이어 / 이동 방식')
local playerDrop = PlayerBox:AddDropdown('PlayerList', {Text='플레이어', Values=playerNames()})
PlayerBox:AddButton('플레이어 목록 새로고침', function() playerDrop:SetValues(playerNames()) end)
PlayerBox:AddButton('플레이어에게 이동', function()
    local p = Players:FindFirstChild(playerDrop.Value or '')
    local r = p and p.Character and p.Character:FindFirstChild('HumanoidRootPart')
    if r then task.spawn(moveTo, r.CFrame * CFrame.new(0, 0, 3)) end
end)
bindDropdown(PlayerBox, 'MoveMode', '이동 방식')
bindSlider(PlayerBox, 'TweenSpeed', 'tween 속도', 50, 1500, 0)
local HopBox = Move:AddRightGroupbox('서버')
bindDropdown(HopBox, 'HopOrder', '서버 선택')
HopBox:AddToggle('HopResume', {Text='이동 후 자동 재실행 / 기능 유지', Default=Config.HopResume,
    Callback=function(v) Config.HopResume = v; saveConfig() end})
HopBox:AddButton('서버 호핑', function() task.spawn(serverHop, '수동') end)
HopBox:AddButton('같은 서버 재접속', function() task.spawn(rejoin) end)
HopBox:AddButton('방문 기록 초기화', function()
    App.Seen = {[game.JobId]=os.time()}
    saveHop(false)
    log('방문 기록 초기화')
end)

-- settings / log
local SetTab = Window:AddTab('설정')
local LogBox = SetTab:AddLeftGroupbox('로그')
for i = 1, 14 do LogLabels[i] = LogBox:AddLabel('', true) end
local Tools = SetTab:AddRightGroupbox('도구')
Tools:AddToggle('AntiAFK', {Text='잠수 방지', Default=Config.AntiAFK, Callback=function(v) Config.AntiAFK = v; saveConfig() end})
Tools:AddToggle('Motion', {Text='배경 눈 효과', Default=Config.Motion,
    Callback=function(v) Config.Motion = v; Library:SetMotion(v); saveConfig() end})
Tools:AddButton('리모트 목록 복사', function()
    local lines = {}
    for _, v in ipairs(game:GetDescendants()) do
        if v:IsA('RemoteEvent') or v:IsA('RemoteFunction') or v:IsA('UnreliableRemoteEvent') then
            table.insert(lines, v.ClassName .. '  ' .. v:GetFullName())
        end
    end
    table.sort(lines)
    if setclipboard then setclipboard(table.concat(lines, '\n')) end
    log('리모트 ' .. #lines .. '개 ' .. (setclipboard and '복사' or '(setclipboard 없음)'))
end)
Tools:AddButton('로그 복사', function()
    if setclipboard then setclipboard(table.concat(App.Logs, '\n')); log('로그 복사 완료') end
end)
Tools:AddButton('게임 정보 복사', function()
    local text = string.format('PlaceId %d  GameId %d  PlaceVersion %d  JobId %s',
        game.PlaceId, game.GameId, game.PlaceVersion, game.JobId)
    if setclipboard then setclipboard(text) end
    log(text)
end)
Tools:AddButton('unload', function() App:Destroy() end)

-- RPG tab (game-specific; only on PlaceId 118582391303761). Uses measured remotes only.
if Rpg.Active then
    local RpgTab = Window:AddTab('RPG')
    local SkillBox = RpgTab:AddLeftGroupbox('스킬 (RequestUseSkill)')
    if Rpg.UseSkill then
        bindToggle(SkillBox, 'RpgAutoSkill', '오토 스킬')
        SkillBox:AddToggle('RpgSkillE', {Text='E 슬롯', Default=Config.RpgSkillE, Callback=function(v) Config.RpgSkillE=v; saveConfig() end})
        SkillBox:AddToggle('RpgSkillR', {Text='R 슬롯', Default=Config.RpgSkillR, Callback=function(v) Config.RpgSkillR=v; saveConfig() end})
        SkillBox:AddToggle('RpgSkillT', {Text='T 슬롯', Default=Config.RpgSkillT, Callback=function(v) Config.RpgSkillT=v; saveConfig() end})
        SkillBox:AddToggle('RpgSkillF', {Text='F 슬롯 (무기 스킬)', Default=Config.RpgSkillF, Callback=function(v) Config.RpgSkillF=v; saveConfig() end})
        SkillBox:AddToggle('RpgSkillNeedMob', {Text='주변에 몹 있을 때만', Default=Config.RpgSkillNeedMob, Callback=function(v) Config.RpgSkillNeedMob=v; saveConfig() end})
        bindSlider(SkillBox, 'RpgSkillDelay', '스킬 시도 간격', 0.1, 3, 2, '초')
        SkillBox:AddButton('지금 스킬 1회', function() local n = Rpg.useSkillsOnce(); log('스킬 ' .. n .. '슬롯 요청') end)
        SkillBox:AddLabel('서버가 마나/쿨타임을 판정합니다. 쿨/마나 부족이면 서버가 무시합니다.', true)
    else
        SkillBox:AddLabel('RequestUseSkill 리모트를 찾지 못해 스킬 기능이 비활성화됨.', true)
    end
    local SellBoxRpg = RpgTab:AddRightGroupbox('판매 (SellItem · 텔포 불필요)')
    if Rpg.SellItem then
        bindToggle(SellBoxRpg, 'RpgAutoSell', '오토 판매 (리모트)')
        bindSlider(SellBoxRpg, 'RpgSellInterval', '판매 간격', 5, 300, 0, '초')
        bindInput(SellBoxRpg, 'RpgSellList', '판매할 아이템 (쉼표, 비우면 판매 안 함)', '고블린 피, 슬라임 점액')
        SellBoxRpg:AddButton('지금 판매', function()
            task.spawn(function()
                local n = Rpg.sellNow()
                if n == 0 then log('판매 목록에 해당하는 보유 아이템이 없습니다.') end
            end)
        end)
        SellBoxRpg:AddButton('판매 가능한 보유 아이템 복사', function()
            local text = Rpg.dumpOwned()
            print(text)
            if setclipboard then pcall(setclipboard, text); log('보유 판매 아이템 목록 복사') else log('setclipboard 없음 (콘솔 출력)') end
        end)
        SellBoxRpg:AddLabel('목록에 적은 이름만 부분 일치로 판매. 비우면 아무것도 팔지 않음.', true)
    else
        SellBoxRpg:AddLabel('SellItem 리모트를 찾지 못해 판매 기능이 비활성화됨.', true)
    end
end

Window:ShowTab(Main)
Library:SetMotion(Config.Motion)
App.Library, App.Window = Library, Window

track(TS.TeleportInitFailed, function(p, result, message)
    if p == Player then App.TeleportError = tostring(result) .. ': ' .. tostring(message) end
end)
track(Player.Idled, function()
    if not Config.AntiAFK then return end
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new())
    end)
end)
track(Library.ScreenGui.Destroying, function() if App.Alive then App:Destroy() end end)

task.spawn(function()
    local names = {Kills='처치', Picked='회수', Sells='판매 시도', OneShots='한방컷 시도'}
    while App.Alive do
        for key, name in pairs(names) do setLabel(key, name .. ': ' .. App.Stats[key]) end
        local root = rootPart()
        setLabel('Mobs', '주변 몹: ' .. (root and #nearbyMobs(root, Config.FarmRange, nil, true) or 0))
        local sec = math.max(0, os.time() - App.Started)
        setLabel('Elapsed', string.format('실행 시간: %02d:%02d:%02d', math.floor(sec / 3600), math.floor(sec / 60) % 60, sec % 60))
        task.wait(1)
    end
end)

App.Seen[game.JobId] = os.time()
saveHop(false)
saveConfig()
if resuming then
    local on = {}
    for _, key in ipairs(ACTIVE) do if Config[key] then table.insert(on, key) end end
    log('서버 이동 후 재개: ' .. (#on > 0 and table.concat(on, ', ') or '없음'))
else
    log('로드 완료 · PlaceId ' .. game.PlaceId)
end
return App

]========]
if type(writefile)=='function' and type(makefolder)=='function' then
    local ok,err=pcall(function()
        if not isfolder or not isfolder('1xyoz-universal') then makefolder('1xyoz-universal') end
        writefile('1xyoz-universal/UniversalHub.lua',payload)
    end)
    if not ok then warn('[Universal install] '..tostring(err)) end
end
local chunk,err=loadstring(payload,'1xyoz Universal Hub')
assert(chunk,err)
return chunk()
