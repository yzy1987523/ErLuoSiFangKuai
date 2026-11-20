-- 消行弹出（3D Actor UI）：每次消行用 2 个 Actor ——
--   ① 分数 +XX：盘面右侧、被消行区域竖直居中，立即显示；
--   ② 连击评价文字：在分数上方 RatingHeightOffsetM 米，晚 RatingDelay 秒显示，按 combo 换文字与颜色。
-- 两者各显示 1.7s 后归还；多行只显示一个「本次消行总分」。
--
-- 对象池放在模块级 local：require 单例 → 对战双方两个 TetrisGame 共用同一份池。
-- 池初始预热 2 个；free 为空时【直接新建】（池满也新建，不设上限），符合「池满就创建新的」。
-- 摆到哪一盘由借用方 renderer 的 origin / boardCenter / boardRight / boardYaw 决定。
--
-- 单位：CreativeGameAPI.CreateActor 是 Domain API，Location 用米；
--       K2_TeleportTo 是 Class API，用厘米（下面 cmVec 显式换算）。
-- 资源：PresetKey 走 AssetRef["<Key>"] 句柄；须在 WOW Editor 注册 + update preset 后才可解析。
--       两个 Actor 共用同一预设 / 同一 score 子控件，只是写入的文字与颜色不同。
-- 防闪字：创建/回收时把 score 文本置空；显示前先写文本，写进所有玩家 UMG 后才取消隐藏。
local TetrisConfig = require("EnvLua.Server.Tetris.TetrisConfig")

local TetrisScorePopup = {}

local pool = {
    free = {},          -- 空闲条目（Actor 已隐藏）
    busy = {},          -- 借出中（重开时由 Reset 强制收回）
    built = 0,          -- 已创建 Actor 总数
    serial = 0,         -- 借用代际 token，防旧定时器误归还已复用的条目
    generation = 0,     -- Reset 代际，让上一局残留定时器自动失效
    refWarned = false,
    failWarned = false,
    scaleWarned = false,
    colorWarned = false,
}

-- 前向声明：createEntry 在文件前半段就要清空文本，而写入函数定义在后面。
local writeText, clearText

local function cfg()
    return TetrisConfig.ScorePopup or {}
end

-- 米 -> 厘米向量（Class API 如 K2_TeleportTo 用厘米）
local function cmVec(loc)
    return Game:ConstructFVectorByLuaTable({ X = loc.X * 100, Y = loc.Y * 100, Z = loc.Z * 100 })
end

-- 弹出数字尺寸：按【本次弹出的分数】线性映射，[ScoreForScaleMin, ScoreForScaleMax] → [ScaleMin, ScaleMax]，两端 clamp。
-- 默认 100→5、200→6、300→7、400→8；分数含 combo 加分。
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

local function hideActor(actor)
    pcall(function()
        if actor.SetActorHiddenInGame then actor:SetActorHiddenInGame(true) end
    end)
end

local function showActor(actor)
    pcall(function()
        if actor.SetActorHiddenInGame then actor:SetActorHiddenInGame(false) end
    end)
end

-- 文本挂件旋转：按「每个盘面实例」的 boardYaw + 本模块自己的双盘偏航偏置，
-- 与 ClearRowFrameRot 同构但读 ScorePopup.RotationBiasByIndex，避免两套配置互相串用。
local function popupRot(renderer)
    if type(renderer) ~= "table" then return nil end
    local c = cfg()
    local bias = 0
    if type(c.RotationBiasByIndex) == "table" then
        bias = c.RotationBiasByIndex[renderer.boardIndex] or 0
    end
    local yaw = (renderer.boardYaw or 0) + bias
    if type(FRotator) == "table" and FRotator.MakeFromEuler then
        local ok, rot = pcall(function()
            return FRotator.MakeFromEuler(Game:ConstructFVectorByLuaTable({ X = 0, Y = 0, Z = yaw }))
        end)
        if ok and rot then return rot end
    end
    return renderer.rot
end

-- 右侧 + 多行上下居中的位置（米）。
-- 水平：盘心 + right*(半宽 + SideOffsetM)，再沿 boardForward 前置 DistanceFrontM。
-- 竖直：取被消行区域的中心行 (minRow+maxRow)/2，按与 cellLocation 一致的 o.Z - (row-1)*step 换算。
local function popupLoc(renderer, rows)
    local r = TetrisConfig.Render
    local c = cfg()
    local step = r.CellSize + r.CellGap
    local o = renderer.origin or r.BoardOrigin
    local right = renderer.boardRight or { X = 1, Y = 0, Z = 0 }
    local fwd = renderer.boardForward or { X = 0, Y = 1, Z = 0 }
    local center = renderer.boardCenter
    if not center then
        local w = (TetrisConfig.Board.Cols - 1) * step
        center = { X = o.X + right.X * (w / 2), Y = o.Y + right.Y * (w / 2), Z = o.Z }
    end
    local minRow, maxRow = nil, nil
    for _, row in ipairs(rows) do
        local n = tonumber(row)
        if n then
            if not minRow or n < minRow then minRow = n end
            if not maxRow or n > maxRow then maxRow = n end
        end
    end
    if not minRow then return nil end
    local midRow = (minRow + maxRow) / 2
    local halfW = (TetrisConfig.Board.Cols - 1) * step / 2
    local side = halfW + (type(c.SideOffsetM) == "number" and c.SideOffsetM or 0)
    local D = (type(c.DistanceFrontM) == "number") and c.DistanceFrontM or 0
    local hgt = (type(c.HeightOffsetM) == "number") and c.HeightOffsetM or 0
    return {
        X = center.X + right.X * side + fwd.X * D,
        Y = center.Y + right.Y * side + fwd.Y * D,
        Z = o.Z - (midRow - 1) * step + hgt,
    }
end

-- 新建池条目：ActorPreset(AssetRef) + CreativeGameAPI.CreateActor（Location 单位米）。
-- 新建时直接把 loc 交给 CreateActor，避免异步 spawn 后的首次 Teleport 被丢弃。
local function createEntry(loc, rot)
    local c = cfg()
    local key = c.PresetKey
    local ref = (type(AssetRef) == "table" and AssetRef[key])
        or (type(CreativeAsset) == "table" and CreativeAsset[key])
    if not ref then
        if not pool.refWarned then
            pool.refWarned = true
            print("[Tetris][ScorePopup][WARN] 资源键未注册(占位待替换): " .. tostring(key))
        end
        return nil
    end
    -- 创建时只给基准缩放（ScaleMin）；按分数变化的尺寸由 place() 的 SetActorScale3D 运行时覆盖。
    local sc = c.Scale or { X = 1, Y = 1, Z = 1 }
    local scaleVec = Game:ConstructFVectorByLuaTable({
        X = sc.X or 1, Y = sc.Y or 1, Z = sc.Z or 1,
    })
    local ok, obj = pcall(function()
        if type(CreativeGameAPI) == "table" and CreativeGameAPI.CreateActor then
            return CreativeGameAPI.CreateActor(ref, Game:ConstructFVectorByLuaTable(loc), rot, scaleVec, nil)
        end
        return nil
    end)
    if not ok or not obj then
        if not pool.failWarned then
            pool.failWarned = true
            print("[Tetris][ScorePopup][WARN] Actor 创建失败: " .. tostring(obj))
        end
        return nil
    end
    pool.built = pool.built + 1
    print(string.format("[Tetris][ScorePopup] 新建 Actor (累计 %d)", pool.built))
    local e = { actor = obj, visible = false }
    -- 初始化：先隐藏，再把 score 文本置空，去掉编辑器里预置的默认文字。
    -- 异步 spawn 时这条清空可能未生效，显示前 place() 还会再写一次正确值。
    hideActor(obj)
    clearText(e)
    return e
end

-- 3D 挂件子文本写入：GetUserWidgetObject(pawn) 按玩家角色返回各自的 UMG 实例，
-- 必须遍历所有 pawn，否则第 2 名玩家看到的是编辑器默认文本。
-- 子控件无 InstanceUUID，不能用 CustomUIAPI.SetTextContent(uuid, ...)，须直接对控件对象写。
-- color 非 nil 时对每个玩家实例调 SetTextColor({X=R,Y=G,Z=B})，用于连击评价文字。
-- force=true 时绕过缓存强制重写（超时兜底用）；缓存同时校验颜色，避免只换文字颜色时被短路。
-- 返回是否对【所有】玩家的 UMG 都写入成功；未成功时调用方需继续补写。
writeText = function(e, text, color, force)
    local actor = e.actor
    local colorKey = "nil"
    if color then
        colorKey = tostring(color.X) .. "," .. tostring(color.Y) .. "," .. tostring(color.Z)
    end
    local childName = cfg().ChildName or "score"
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
    if not wc then return false end
    local plist
    pcall(function() plist = Game:GetAllPlayerPawns() end)
    if not plist or type(plist.Num) ~= "function" then return false end
    local n = plist:Num()
    if n <= 0 then return false end
    -- 缓存按「已写入的文本 + 颜色 + pawn 数量」判定：内容/颜色变了必须重写。
    -- 只看文本和 pawn 数会让换色的评价文字（或回收时的空文本）短路掉本次正确写入。
    if not force and e.appliedText == text and e.appliedColorKey == colorKey and e.textPawnN == n then
        return true
    end
    local written = 0
    for i = 0, n - 1 do
        local pawn = plist:Get(i)
        if pawn then
            local uw
            pcall(function() uw = wc:GetUserWidgetObject(pawn) end)
            if not uw then pcall(function() uw = wc:GetWidget(pawn) end) end
            if uw then
                local tw
                pcall(function() tw = uw:GetWidgetFromName(childName) end)
                if tw and type(tw.SetTextContent) == "function" then
                    pcall(function() tw:SetTextContent(text) end)
                    if color then
                        if type(tw.SetTextColor) == "function" then
                            pcall(function() tw:SetTextColor(color) end)
                        elseif not pool.colorWarned then
                            pool.colorWarned = true
                            print("[Tetris][ScorePopup][WARN] SetTextColor 不可用，评价文字颜色保持编辑器默认")
                        end
                    end
                    written = written + 1
                end
            end
        end
    end
    if written >= n then
        e.appliedText = text
        e.appliedColorKey = colorKey
        e.textPawnN = n
        return true
    end
    if not e.textWarned then
        e.textWarned = true
        print(string.format("[Tetris][ScorePopup][WARN] 文本控件 '%s' 未全部命中(%d/%d)，持续补写",
            tostring(childName), written, n))
    end
    return false
end

-- 初始化 / 回收时把 score 文本置空，同时把颜色复位为默认白，
-- 避免上一局的评价颜色残留到下一次的分数数字上。
-- 清空未确认时清掉 appliedText，保证下次显示一定会重新写入正确分数。
clearText = function(e)
    if not writeText(e, "", cfg().DefaultColor, true) then
        e.appliedText = nil
        e.appliedColorKey = nil
        e.textPawnN = nil
    end
end

-- 每帧补摆：CreateActor 异步，首次位置/显隐可能被静默丢弃（项目既有坑）。
-- 【防闪字】顺序固定为：先写文本 → 再设尺寸/位置 → 最后才决定显隐。
-- 文本没写进全部玩家 UMG 前绝不显示（不再"超时先显示空/旧字后补写"）；
-- 已经显示后即使某次补写失败也不隐藏，交给后续 tick 重试，避免闪断。
-- K2_TeleportTo 的两个参数都不能为 nil，故 rot 为空时只切显隐。
local function place(e)
    local ok = writeText(e, e.text or "", e.color)
    -- 尺寸/位置先于显隐：CreateActor 的 Scale 只在创建时生效，池条目复用必须每次重设；
    -- 异步 spawn 会丢弃首次设置，故随 tick 持续补设。SetActorScale3D 收 FVector 倍数，无单位。
    if e.scale then
        local okS = pcall(function()
            e.actor:SetActorScale3D(Game:ConstructFVectorByLuaTable({
                X = e.scale, Y = e.scale, Z = e.scale,
            }))
        end)
        if not okS and not pool.scaleWarned then
            pool.scaleWarned = true
            print("[Tetris][ScorePopup][WARN] SetActorScale3D 不可用，尺寸保持创建时的基准值")
        end
    end
    if e.loc and e.rot then
        pcall(function() e.actor:K2_TeleportTo(cmVec(e.loc), e.rot) end)
    end
    if ok then
        if not e.visible then
            showActor(e.actor)
            e.visible = true
        end
    elseif not e.visible then
        hideActor(e.actor)
    end
end

local function release(e)
    if not e then return end
    e.token = nil
    for i = #pool.busy, 1, -1 do
        if pool.busy[i] == e then table.remove(pool.busy, i) end
    end
    hideActor(e.actor)
    e.visible = false
    -- 回收：清空本次分数，避免下次复用时先闪出上一次的 +XX
    e.textWarned = false
    clearText(e)
    e.text = nil
    e.color = nil
    pool.free[#pool.free + 1] = e
end

local function acquire(loc, rot)
    local e = table.remove(pool.free)
    if not e then
        e = createEntry(loc, rot)   -- 池满也新建，不设上限
        if not e then return nil end
    end
    pool.serial = pool.serial + 1
    e.token = pool.serial
    pool.busy[#pool.busy + 1] = e
    return e
end

-- 开局预热：补齐到 PoolSize 个（默认 2），创建后立即隐藏。
-- 资源仍是占位时 createEntry 会静默跳过，等真实资源注册后自动生效。
function TetrisScorePopup.Prewarm(renderer)
    if not cfg().Enabled or type(renderer) ~= "table" then return end
    local target = (type(cfg().PoolSize) == "number") and cfg().PoolSize or 2
    local loc = renderer.hideLoc or popupLoc(renderer, { 1 }) or TetrisConfig.Render.BoardOrigin
    local rot = popupRot(renderer)
    while pool.built < target do
        local e = createEntry(loc, rot)
        if not e then break end
        hideActor(e.actor)
        e.visible = false
        pool.free[#pool.free + 1] = e
    end
end

-- 重开 / 回合结束：强制收回所有借出条目。
-- 模块级池跨局存活，而 owner 的定时器可能已被 Release 清掉，不回收会导致新局借不到 Actor。
function TetrisScorePopup.Reset()
    pool.generation = pool.generation + 1
    for i = #pool.busy, 1, -1 do
        local e = table.remove(pool.busy, i)
        if e then
            e.token = nil
            e.text = nil
            e.color = nil
            hideActor(e.actor)
            e.visible = false
            pool.free[#pool.free + 1] = e
        end
    end
    -- 初始化：所有条目（含原本就空闲的）保持隐藏并把文本一律置空，杜绝跨局残留的旧分数。
    for _, e in ipairs(pool.free) do
        hideActor(e.actor)
        e.visible = false
        e.textWarned = false
        clearText(e)
    end
end

-- 借一个池条目显示一段文本（分数或连击评价），各自独立计时 duration 秒后归还。
-- 两个 Actor 共用同一份池；分数先调、评价延后 RatingDelay 秒再调。
local function showOne(owner, loc, rot, text, color, scale, duration, gen)
    local c = cfg()
    local e = acquire(loc, rot)
    if not e then return false end
    e.loc, e.rot, e.text, e.color, e.scale = loc, rot, text, color, scale
    e.textWarned = false
    -- 条目在创建 / 回收时已置空；place 内部严格「文本写成功才显示」
    place(e)

    local token = e.token
    local interval = (type(c.TickInterval) == "number" and c.TickInterval > 0) and c.TickInterval or 0.05
    -- UMG 长时间不就绪时的兜底：强制重写一次（绕过缓存），成功才显示。
    -- 绝不再"超时先显示空/旧文字然后补写"，那正是玩家看到的"文字显示后才变化"。
    local readyTimeout = (type(c.TextReadyTimeout) == "number") and c.TextReadyTimeout or 0.4
    owner:AddTimerOnce(readyTimeout, function()
        if gen ~= pool.generation or e.token ~= token then return end
        writeText(e, e.text or "", e.color, true)
        place(e)
    end)
    -- CreateActor 异步 spawn + 各玩家 UMG 延迟就绪：显示窗口内持续补摆 / 补写
    local function tick()
        if gen ~= pool.generation or e.token ~= token then return end
        place(e)
        owner:AddTimerOnce(interval, tick)
    end
    owner:AddTimerOnce(interval, tick)
    owner:AddTimerOnce(duration, function()
        if gen ~= pool.generation or e.token ~= token then return end
        release(e)
    end)
    return true
end

-- 消行时调用：rows = 被消除的行号列表（多行只弹一个总分，位置取行区间中心）
-- delta = 本次消行的得分增量（doClear 前后 board.score 差值）
-- combo = 本次消行后的连击数（1=Good / 2=Great / 3=Amazing / >=4=Unbelievable）
-- owner 借宿 AddTimerOnce。
function TetrisScorePopup.Show(owner, renderer, rows, delta, combo)
    local c = cfg()
    if not c.Enabled then return false end
    local gain = tonumber(delta) or 0
    if gain <= 0 then return false end
    if type(rows) ~= "table" or #rows == 0 then return false end
    if not owner or not renderer then return false end   -- owner 可能是引擎包装对象，不做类型判断
    if type(renderer) ~= "table" then return false end
    local loc = popupLoc(renderer, rows)
    if not loc then return false end
    local rot = popupRot(renderer)
    local value = math.floor(gain + 0.5)
    local okFmt, formatted = pcall(function()
        return string.format(c.Format or "+%d", value)
    end)
    local text = (okFmt and formatted) or ("+" .. tostring(value))

    local gen = pool.generation
    local scoreDur = (type(c.Duration) == "number") and c.Duration or 1.7
    -- ① 分数：立即显示，尺寸按本次总分 5~8
    local shown = showOne(owner, loc, rot, text, c.DefaultColor,
        scaleForScore(gain), scoreDur, gen)

    -- ② 连击评价：晚 RatingDelay 秒、在分数上方，自身也显示 1.7s
    if c.RatingEnabled ~= false then
        local words = c.RatingWords or { "Good", "Great", "Amazing", "Unbelievable" }
        local colors = c.RatingColors or {}
        local n = math.max(1, math.min(math.floor(tonumber(combo) or 1), #words))
        local up = (type(c.RatingHeightOffsetM) == "number") and c.RatingHeightOffsetM or 2.0
        local ratingLoc = { X = loc.X, Y = loc.Y, Z = loc.Z + up }
        local ratingScale = (type(c.RatingScale) == "number") and c.RatingScale or 5
        local ratingDur = (type(c.RatingDuration) == "number") and c.RatingDuration or scoreDur
        local delay = (type(c.RatingDelay) == "number") and c.RatingDelay or 0.2
        owner:AddTimerOnce(delay, function()
            if gen ~= pool.generation then return end   -- 重开后不再补弹上一局的评价
            showOne(owner, ratingLoc, rot, words[n] or "Good", colors[n],
                ratingScale, ratingDur, pool.generation)
        end)
    end
    return shown
end

return TetrisScorePopup
