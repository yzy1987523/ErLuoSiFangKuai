-- ComboSpriteClient：客户端本地生成「消行行数对应图片」3D Sprite（2026-11-29）
-- 替代旧 2D HUD ComboImg（已丢弃）：资源 AssetRef["46_ActorPreset_238138533"]，
-- WidgetComponent 内唯一图片子控件 pic，按本次消除行数 1/2/3/4/5 灌对应图片（Config.UI.ComboImgByRows）。
-- 位置：盘面【左侧】，与右侧飘字分数对称（-right*(半宽+SideOffsetM) + forward*DistanceFrontM，高度取消行中心行）。
-- 动效：与飘字相同 easeOutBack（尺寸 0→≈1.1×→1.0×，0.45s，0.025s/步），显示后启动，1.7s 后销毁。
--
-- 客户端 3D 挂件链路（已实跑验证）：CreateActor(米) → GetComponentByClass("WidgetComponent")
-- → GetUserWidgetObject()(无参) → GetWidgetFromName("pic") → SetImageContent(AssetRef[图key])（ClientOnly）。
-- 单位：CreateActor=米；K2_SetActorLocation=厘米（cmVec 显式 ×100）。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")

local ComboSpriteClient = {}

local diag = {}

local function diagOnce(key, value)
    if diag[key] then return end
    diag[key] = true
    print("[ComboSprite][Client][DIAG] " .. key .. "=" .. tostring(value))
end

local function cfg()
    return Config.ScorePopup or {}
end

local function atan2compat(y, x)
    local ok, v = pcall(function() return math.atan2(y, x) end)
    if ok then return v end
    ok, v = pcall(function() return math.atan(y, x) end)
    if ok then return v end
    if x > 0 then return math.atan(y / x) end
    if x < 0 then return math.atan(y / x) + (y >= 0 and math.pi or -math.pi) end
    return (y >= 0) and (math.pi / 2) or (-math.pi / 2)
end

local function cmVec(loc)
    return Game:ConstructFVectorByLuaTable({
        X = (loc.X or 0) * 100, Y = (loc.Y or 0) * 100, Z = (loc.Z or 0) * 100,
    })
end

-- [Q弹动效] 与飘字同款 easeOutBack：峰值≈1.099@ t≈0.6，起止连续
local function easeOutBack(t)
    if t <= 0 then return 0 end
    if t >= 1 then return 1 end
    local c1 = 1.70158
    local c3 = c1 + 1
    local u = t - 1
    return 1 + c3 * u * u * u + c1 * u * u
end

local function playPopAnim(host, actor, finalScale, duration, interval)
    local elapsed = 0
    local function tick()
        local t = math.min(1, elapsed / math.max(duration or 0.45, 0.05))
        local s = finalScale * easeOutBack(t)
        pcall(function()
            actor:SetActorScale3D(Game:ConstructFVectorByLuaTable({ X = s, Y = s, Z = s }))
        end)
        if t >= 1 then return end
        elapsed = elapsed + (interval or 0.025)
        host:AddTimerOnce(interval or 0.025, tick)
    end
    tick()
end

-- 位置：盘面左侧（与飘字分数对称：right 取反），高度取消行中心行
local function spriteLoc(renderer, rows)
    local r = Config.Render or {}
    local c = cfg()
    local step = (r.CellSize or 1.0) + (r.CellGap or 0.02)
    local o = renderer.originM or r.BoardOrigin or { X = 0, Y = 0, Z = 0 }
    local right = renderer.rightM or { X = 1, Y = 0, Z = 0 }
    local fwd = { X = -(right.Y or 0), Y = (right.X or 0), Z = 0 }
    local cols = ((Config.Board or {}).Cols or 10)
    local w = (cols - 1) * step
    local center = { X = o.X + right.X * (w / 2), Y = o.Y + right.Y * (w / 2), Z = o.Z }
    local minRow, maxRow
    for _, row in ipairs(rows) do
        local n = tonumber(row)
        if n then
            if not minRow or n < minRow then minRow = n end
            if not maxRow or n > maxRow then maxRow = n end
        end
    end
    if not minRow then return nil end
    local midRow = (minRow + maxRow) / 2
    local side = w / 2 + (type(c.SideOffsetM) == "number" and c.SideOffsetM or 0)
    local D = (type(c.DistanceFrontM) == "number") and c.DistanceFrontM or 0
    local hgt = (type(c.HeightOffsetM) == "number") and c.HeightOffsetM or 0
    -- 与飘字唯一差异：right 方向取负 → 盘面左侧
    return {
        X = center.X - right.X * side + fwd.X * D,
        Y = center.Y - right.Y * side + fwd.Y * D,
        Z = o.Z - (midRow - 1) * step + hgt,
    }
end

local function spriteRot(renderer)
    local r = renderer.rightM or { X = 1, Y = 0, Z = 0 }
    local c = cfg()
    local bias = 0
    if type(c.RotationBiasByIndex) == "table" then
        bias = c.RotationBiasByIndex[renderer.boardIndex] or 0
    end
    local yaw = math.deg(atan2compat((r.X or 0), -(r.Y or 0))) + bias
    local ok, rot = pcall(function()
        if type(FRotator) == "table" and FRotator.MakeFromEuler then
            return FRotator.MakeFromEuler(Game:ConstructFVectorByLuaTable({ X = 0, Y = 0, Z = yaw }))
        end
        return nil
    end)
    return (ok and rot) or nil
end

-- 取图片子控件 pic 并灌图：uw:GetWidgetFromName("pic") → img:SetImageContent(AssetRef[图key])
local function paintPic(e)
    local actor = e.actor
    local c = cfg()
    local childName = c.SpriteChildName or "pic"
    local wc
    pcall(function()
        if type(actor.GetComponentByClass) == "function" then
            wc = actor:GetComponentByClass("WidgetComponent")
        end
    end)
    if not wc then
        pcall(function()
            for _, nm in ipairs({ "UI", "Widget", "WidgetComp", "WidgetComponent" }) do
                local okC, comp = pcall(function() return actor:GetComponentByName(nm) end)
                if okC and comp then wc = comp; break end
            end
        end)
    end
    diagOnce("wc拿到", wc ~= nil)
    if not wc then return false end

    local uw
    pcall(function() uw = wc:GetUserWidgetObject() end)
    if not uw then pcall(function() uw = wc:GetWidget() end) end
    if not uw then
        pcall(function()
            local okP, pawn = pcall(function() return Game:GetPlayerCharacterByPlayerKey(nil) end)
            if okP and pawn then uw = wc:GetUserWidgetObject(pawn) end
        end)
    end
    diagOnce("uw拿到", uw ~= nil)
    if not uw then return false end

    local img
    if type(uw.GetWidgetFromName) == "function" then
        pcall(function() img = uw:GetWidgetFromName(childName) end)
    end
    diagOnce("pic图片控件拿到", img ~= nil)
    if not img then return false end

    local ref = (type(AssetRef) == "table" and e.imageKey and AssetRef[e.imageKey]) or nil
    if not ref then
        if not diag["图片key未注册"] then
            diag["图片key未注册"] = true
            print("[ComboSprite][Client][WARN] 图片 key 未注册: " .. tostring(e.imageKey))
        end
        return false
    end
    local okWrite = false
    if type(img.SetImageContent) == "function" then
        pcall(function() img:SetImageContent(ref); okWrite = true end)
    end
    diagOnce("SetImageContent写入成功", okWrite)
    return okWrite
end

-- 生成一个 Sprite Actor：先隐藏 → 灌图（异步重试）→ 显示 + Q弹动画 → dur 后销毁
local function spawnOne(host, loc, rot, imageKey, scale, dur)
    if not host or type(host.AddTimerOnce) ~= "function" or not loc then return end
    local c = cfg()
    local key = c.SpritePresetKey or "46_ActorPreset_238138533"
    local ref = (type(AssetRef) == "table" and AssetRef[key]) or nil
    if not ref then
        if not diag["Sprite资源未注册"] then
            diag["Sprite资源未注册"] = true
            print("[ComboSprite][Client][WARN] AssetRef[" .. tostring(key) .. "] 未注册，跳过")
        end
        return
    end
    local okA, actor = pcall(function()
        return CreativeGameAPI.CreateActor(ref, Game:ConstructFVectorByLuaTable(loc), nil, nil, nil)
    end)
    if not okA or not actor then
        if not diag["创建失败"] then
            diag["创建失败"] = true
            print("[ComboSprite][Client][WARN] CreateActor 失败 err=" .. tostring(actor))
        end
        return
    end
    pcall(function() actor:K2_SetActorLocation(cmVec(loc), false, nil, true) end)
    if rot then pcall(function() actor:K2_SetActorRotation(rot, false) end) end
    pcall(function() actor:SetActorScale3D(Game:ConstructFVectorByLuaTable({ X = 0.001, Y = 0.001, Z = 0.001 })) end)
    local hiddenOk = false
    pcall(function() actor:SetActorHiddenInGame(true); hiddenOk = true end)

    local e = { actor = actor, imageKey = imageKey, tries = 0, shown = not hiddenOk, dead = false, animStarted = false }
    print("[ComboSprite][Client] spawn imageKey=" .. tostring(imageKey)
        .. " pos=(" .. string.format("%.1f,%.1f,%.1f", loc.X or 0, loc.Y or 0, loc.Z or 0) .. ")")
    local function paintTick()
        if e.dead then return end
        if paintPic(e) then
            if not e.shown then
                pcall(function() actor:SetActorHiddenInGame(false) end)
                e.shown = true
            end
            if not e.animStarted then
                e.animStarted = true
                playPopAnim(host, actor, scale,
                    type(c.PopAnimDuration) == "number" and c.PopAnimDuration or 0.45,
                    type(c.PopAnimInterval) == "number" and c.PopAnimInterval or 0.025)
            end
            return
        end
        e.tries = e.tries + 1
        if e.tries >= 12 then
            if not diag["放弃"] then
                diag["放弃"] = true
                print("[ComboSprite][Client][WARN] 12 次重试仍未灌图，保持隐藏")
            end
            return
        end
        host:AddTimerOnce(0.1, paintTick)
    end
    paintTick()
    host:AddTimerOnce(math.max(dur or 1.7, 0.1), function()
        e.dead = true
        pcall(function() CreativeGameAPI.DestroyActor(actor) end)
    end)
end

-- 消行时调用：rows=行号表，renderer=ClientRenderer，host 提供 AddTimerOnce。
-- 按 #rows（消除行数）从 Config.UI.ComboImgByRows 选图；>5 回落到 5。
function ComboSpriteClient.Show(owner, renderer, rows)
    local c = cfg()
    if c.Enabled == false then return false end
    if type(rows) ~= "table" or #rows == 0 or not renderer or not owner then return false end
    local U = Config.UI or {}
    local byRows = U.ComboImgByRows or {}
    local n = math.max(1, math.min(#rows, 5))
    local imageKey = byRows[n] or byRows[5]
    if not imageKey then
        if not diag["无图片映射"] then
            diag["无图片映射"] = true
            print("[ComboSprite][Client][WARN] UI.ComboImgByRows 无图片映射，跳过")
        end
        return false
    end
    local loc = spriteLoc(renderer, rows)
    if not loc then return false end
    local rot = spriteRot(renderer)
    local scale = (type(c.SpriteScale) == "number") and c.SpriteScale or 5
    local dur = (type(U.ComboImgDuration) == "number") and U.ComboImgDuration
        or ((type(c.Duration) == "number") and c.Duration or 1.7)
    spawnOne(owner, loc, rot, imageKey, scale, dur)
    return true
end

return ComboSpriteClient
