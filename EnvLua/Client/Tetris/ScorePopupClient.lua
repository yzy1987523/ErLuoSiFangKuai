-- ScorePopupClient：客户端本地生成消行得分 3D 飘字（2026-11-29，验证官方是否修复客户端 3D 挂件 bug）
-- 与服务端 TetrisScorePopup 等价：分数 +XX（盘面右侧/多行竖直居中）+ 连击评价（上方，晚 0.2s），各 1.7s。
--
-- 【验证目标】旧 bug（2026-11-17 实跑）：客户端 wc:GetUserWidgetObject() 恒 nil → 拿不到 UMG → 无法灌字。
-- 当前 Core/LuaHint：WoWWidgetComponentBase:GetUserWidgetObject 已标 @realm Both（客户端参数可省、取本地玩家 widget），
-- WoWClientCustomUIText:SetTextContent/SetTextColor 已标 @realm ClientOnly。本模块每步打 [Popup][Client][DIAG] 日志，
-- 实跑据此判定 bug 是否修复：uw=非nil + SetTextContent ok = 已修复；uw 恒 nil = 仍未修复。
--
-- 【回退】改 SPAWN_SIDE = "Server" 即回到服务端生成（GameState 同步改 POPUP_SPAWN_SIDE）。
-- 单位：CreateActor 用米；K2_SetActorLocation 用厘米（cmVec 显式 ×100）。资源：AssetRef["<Key>"] 句柄。
-- 每次新建 Actor + DestroyActor 回收（消行频率低，不设对象池，避开隐藏/复用坑）。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")

local ScorePopupClient = {}

-- 生成端开关（代码内硬开关，与配置解耦，避免 Common 配置未同步导致双端重复生成）
local SPAWN_SIDE = "Client"

function ScorePopupClient.IsClientMode()
    return SPAWN_SIDE == "Client"
end

local diag = {}   -- key -> true，关键步骤只打一次，避免刷屏

local function diagOnce(key, value)
    if diag[key] then return end
    diag[key] = true
    print("[Popup][Client][DIAG] " .. key .. "=" .. tostring(value))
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

-- 分数与服务端 scaleForScore 对齐：[ScoreForScaleMin,ScoreForScaleMax] → [ScaleMin,ScaleMax]
local function scaleForScore(score)
    local c = cfg()
    local lo = (type(c.ScoreForScaleMin) == "number") and c.ScoreForScaleMin or 100
    local hi = (type(c.ScoreForScaleMax) == "number") and c.ScoreForScaleMax or 400
    local smin = (type(c.ScaleMin) == "number") and c.ScaleMin or 5
    local smax = (type(c.ScaleMax) == "number") and c.ScaleMax or 8
    local s = tonumber(score) or 0
    if s <= lo then return smin end
    if hi <= lo or s >= hi then return smax end
    return smin + (s - lo) / (hi - lo) * (smax - smin)
end

-- [Q弹动效] easeOutBack：t∈[0,1] 从 0 单调递增到峰值≈1.099（≈1.1 倍超调）再回落到 1.0。
-- 标准公式 f(t)=1+c3*(t-1)^3+c1*(t-1)^2，c1=1.70158、c3=c1+1；峰值发生在 t≈0.6。
-- 曲线起止连续平滑（丝滑），中段过冲再回落（Q弹），恰好满足 0→1.1×→1.0×。
local function easeOutBack(t)
    if t <= 0 then return 0 end
    if t >= 1 then return 1 end
    local c1 = 1.70158
    local c3 = c1 + 1
    local u = t - 1
    return 1 + c3 * u * u * u + c1 * u * u
end

-- 用 easeOutBack 曲线逐帧缩放 Actor；duration 秒走完，interval 秒一步（递归 AddTimerOnce，实测可靠）。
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

-- 位置：与服务端 popupLoc 同一算法（盘心 + right*(半宽+SideOffset) + forward*DistanceFront，
-- 竖直取被消行区域中心行）。renderer 为 ClientRenderer（originM/rightM）。
local function popupLoc(renderer, rows)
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
    return {
        X = center.X + right.X * side + fwd.X * D,
        Y = center.Y + right.Y * side + fwd.Y * D,
        Z = o.Z - (midRow - 1) * step + hgt,
    }
end

-- 朝向：forward=(-right.Y,right.X)，yaw=atan2(forward.Y,forward.X)+RotationBias
local function popupRot(renderer)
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

-- 【核心诊断】取 UMG 子文本控件并写文本。客户端链路：wc:GetUserWidgetObject()（无参）→ uw:GetWidgetFromName("score") → tw:SetTextContent。
-- 多路径兜底：GetWidget() / 传本地 pawn / GetAllWidgets 遍历（按 GetProxy():GetName() 匹配）。
local function writeText(e)
    local actor = e.actor
    local c = cfg()
    local childName = c.ChildName or "score"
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
    pcall(function() uw = wc:GetUserWidgetObject() end)   -- 客户端：参数可省，取本地玩家 widget
    if not uw then pcall(function() uw = wc:GetWidget() end) end
    if not uw then
        pcall(function()
            local okP, pawn = pcall(function() return Game:GetPlayerCharacterByPlayerKey(nil) end)
            if okP and pawn then uw = wc:GetUserWidgetObject(pawn) end
        end)
    end
    diagOnce("uw拿到(旧bug点)", uw ~= nil)
    if not uw then return false end

    local tw
    if type(uw.GetWidgetFromName) == "function" then
        pcall(function() tw = uw:GetWidgetFromName(childName) end)
    end
    diagOnce("GetWidgetFromName可用", type(uw.GetWidgetFromName) == "function")
    if not tw and type(uw.GetAllWidgets) == "function" then
        pcall(function()
            local ws = uw:GetAllWidgets()
            if type(ws) == "table" then
                for _, w in pairs(ws) do
                    local nm
                    pcall(function() if type(w.GetProxy) == "function" then nm = w:GetProxy():GetName() end end)
                    if nm == childName then tw = w; break end
                end
            elseif type(ws) == "userdata" and type(ws.Num) == "function" then
                for i = 0, ws:Num() - 1 do
                    local w = ws:Get(i)
                    local nm
                    pcall(function() if type(w.GetProxy) == "function" then nm = w:GetProxy():GetName() end end)
                    if nm == childName then tw = w; break end
                end
            end
        end)
    end
    diagOnce("score文本控件拿到", tw ~= nil)
    if not tw then return false end

    local okWrite = false
    if type(tw.SetTextContent) == "function" then
        pcall(function() tw:SetTextContent(e.text); okWrite = true end)
    elseif type(tw.SetText) == "function" then
        pcall(function() tw:SetText(e.text); okWrite = true end)
    end
    if okWrite and e.color and type(tw.SetTextColor) == "function" then
        pcall(function() tw:SetTextColor(e.color) end)
    end
    diagOnce("SetTextContent写入成功", okWrite)
    if okWrite and not diag["结论"] then
        diag["结论"] = true
        print("[Popup][Client] 结论：客户端 3D 挂件链路可用（官方 bug 已修复），飘字走客户端本地生成")
    end
    return okWrite
end

-- 生成一个飘字 Actor：先隐藏 → 写文本（异步重试 12×0.1s）→ 显示 → dur 后销毁。
local function spawnOne(host, loc, rot, text, color, scale, dur, tag)
    if not host or type(host.AddTimerOnce) ~= "function" or not loc then return end
    local c = cfg()
    local key = c.PresetKey
    local ref = (type(AssetRef) == "table" and key and AssetRef[key]) or nil
    if not ref then
        if not diag["ref未注册"] then
            diag["ref未注册"] = true
            print("[Popup][Client][WARN] AssetRef[" .. tostring(key) .. "] 未注册，跳过飘字")
        end
        return
    end
    local okA, actor = pcall(function()
        return CreativeGameAPI.CreateActor(ref, Game:ConstructFVectorByLuaTable(loc), nil, nil, nil)
    end)
    if not okA or not actor then
        if not diag["创建失败"] then
            diag["创建失败"] = true
            print("[Popup][Client][WARN] CreateActor 失败 err=" .. tostring(actor))
        end
        return
    end
    -- CreateActor 直传 transform 项目实测可能不生效，显式补设（厘米）
    pcall(function() actor:K2_SetActorLocation(cmVec(loc), false, nil, true) end)
    if rot then pcall(function() actor:K2_SetActorRotation(rot, false) end) end
    -- [Q弹动效] 初始尺寸设为极小（≈0），显示时由 easeOutBack 曲线放大到 1.1× 再回落到 1.0×
    pcall(function() actor:SetActorScale3D(Game:ConstructFVectorByLuaTable({ X = 0.001, Y = 0.001, Z = 0.001 })) end)
    local hiddenOk = false
    pcall(function() actor:SetActorHiddenInGame(true); hiddenOk = true end)

    local e = { actor = actor, text = text, color = color, tries = 0, shown = not hiddenOk, dead = false, animStarted = false }
    print("[Popup][Client] spawn " .. tostring(tag) .. " text=" .. tostring(text)
        .. " pos=(" .. string.format("%.1f,%.1f,%.1f", loc.X or 0, loc.Y or 0, loc.Z or 0) .. ")")
    local function writeTick()
        if e.dead then return end
        if writeText(e) then
            if not e.shown then
                pcall(function() actor:SetActorHiddenInGame(false) end)
                e.shown = true
            end
            -- [Q弹动效] 文本就绪且显示后才启动缩放动画（0→≈1.1×→1.0×）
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
                print("[Popup][Client][WARN] 12 次重试仍未写入文本（bug 未修复？），保持隐藏")
            end
            return
        end
        host:AddTimerOnce(0.1, writeTick)
    end
    writeTick()
    host:AddTimerOnce(math.max(dur or 1.7, 0.1), function()
        e.dead = true
        pcall(function() CreativeGameAPI.DestroyActor(actor) end)
    end)
end

-- 消行时调用：rows 行号表、delta 分数增量、combo 连击数、renderer=ClientRenderer、host 提供 AddTimerOnce。
function ScorePopupClient.Show(owner, renderer, rows, delta, combo)
    if SPAWN_SIDE ~= "Client" then return false end
    local c = cfg()
    if c.Enabled == false then return false end
    local gain = tonumber(delta) or 0
    if gain <= 0 or type(rows) ~= "table" or #rows == 0 or not renderer or not owner then return false end
    local loc = popupLoc(renderer, rows)
    if not loc then return false end
    local rot = popupRot(renderer)
    local value = math.floor(gain + 0.5)
    local okFmt, formatted = pcall(function() return string.format(c.Format or "+%d", value) end)
    local text = (okFmt and formatted) or ("+" .. tostring(value))
    local dur = (type(c.Duration) == "number") and c.Duration or 1.7

    spawnOne(owner, loc, rot, text, c.DefaultColor, scaleForScore(gain), dur, "分数")

    if c.RatingEnabled ~= false then
        local words = c.RatingWords or { "Good", "Great", "Amazing", "Unbelievable" }
        local colors = c.RatingColors or {}
        local n = math.max(1, math.min(math.floor(tonumber(combo) or 1), #words))
        local up = (type(c.RatingHeightOffsetM) == "number") and c.RatingHeightOffsetM or 2.0
        local ratingLoc = { X = loc.X, Y = loc.Y, Z = loc.Z + up }
        local delay = (type(c.RatingDelay) == "number") and c.RatingDelay or 0.2
        owner:AddTimerOnce(delay, function()
            spawnOne(owner, ratingLoc, rot, words[n] or "Good", colors[n],
                (type(c.RatingScale) == "number") and c.RatingScale or 5,
                (type(c.RatingDuration) == "number") and c.RatingDuration or dur, "评价")
        end)
    end
    return true
end

return ScorePopupClient
