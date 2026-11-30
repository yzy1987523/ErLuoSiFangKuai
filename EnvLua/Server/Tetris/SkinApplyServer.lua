-- SkinApplyServer：服务端换皮落地（共享 3D 对象 + 按玩家 2D 头像框）
-- 目标位置（用户 2026-11-29 指定）：
--   棋盘：大框 Actor 的 front 组件 / 小框 Actor 的 小框 组件 / 双方头像框图片控件
--   背景：远景 Actor 的 WidgetComponent 子图片控件
-- 资源全部为占位（TetrisConfig.Skin），统一用 AssetRef / CreativeAsset 句柄，禁止裸 ID。
-- 所有引擎调用均 pcall 包裹：控件异步未就绪时由下一次装备/几何就绪调用补刷。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local SkinUtil = require("EnvLua.Common.Tetris.SkinUtil")
local TetrisBackgroundWidget = require("EnvLua.Server.Tetris.TetrisBackgroundWidget")

local SkinApplyServer = {}
local SK = Config.Skin or {}

local function refOf(key)
    if type(key) ~= "string" then return nil end
    local r = nil
    pcall(function()
        if type(AssetRef) == "table" then r = AssetRef[key] end
        if not r and type(CreativeAsset) == "table" then r = CreativeAsset[key] end
    end)
    return r
end

local function pawns()
    local arr = nil
    pcall(function() arr = Game:GetAllPlayerPawns() end)
    return arr
end

-- 在 WidgetComponent 内按候选名找图片控件并灌图（服务端链路：GetUserWidgetObject(pawn)）
local function paintWidgetComponent(actor, comp, names, imgRef, tag)
    local uw = nil
    local arr = pawns()
    if arr and type(arr.Num) == "function" then
        for i = 0, arr:Num() - 1 do
            local pawn = arr:Get(i)
            if pawn then
                pcall(function() uw = comp:GetUserWidgetObject(pawn) end)
                if not uw then pcall(function() uw = comp:GetWidget(pawn) end) end
                if uw then break end
            end
        end
    end
    if not uw then return false end
    for _, nm in ipairs(names or {}) do
        local widget = nil
        pcall(function() widget = uw:GetWidgetFromName(nm) end)
        if widget and type(widget.SetImageContent) == "function" then
            local ok = pcall(function() widget:SetImageContent(imgRef) end)
            if ok then
                print("[Skin][Server] " .. tostring(tag) .. " 图片已换 name=" .. tostring(nm))
                return true
            end
        end
    end
    -- 具名控件未命中：遍历 UMG 子控件，取第一个图片控件（与背景挂件灌图回退一致）
    local all = nil
    pcall(function() all = uw:GetAllWidgets() end)
    if all then
        local n = 0
        pcall(function() n = (type(all.Num) == "function") and all:Num() or #all end)
        for i = 0, (tonumber(n) or 0) - 1 do
            local widget = nil
            pcall(function()
                widget = (type(all.Get) == "function") and all:Get(i) or all[i + 1]
            end)
            if widget and type(widget.SetImageContent) == "function" then
                local ok = pcall(function() widget:SetImageContent(imgRef) end)
                if ok then
                    print("[Skin][Server] " .. tostring(tag) .. " 图片已换(遍历) idx=" .. tostring(i))
                    return true
                end
            end
        end
    end
    return false
end

-- 对指定 Actor 的某个组件换皮：优先 UMG 图片，其次 StaticMesh 网格。
local function paintComponent(actor, compNames, imgKey, modelKey, tag)
    if not actor or not compNames then return false end
    local imgRef = SkinUtil.Ref(imgKey)
    local modelRef = refOf(modelKey)
    local comp = nil
    for _, nm in ipairs(compNames) do
        pcall(function()
            local c = actor:GetComponentByName(nm)
            if c and not comp then comp = c end
        end)
        if comp then break end
    end
    if not comp then
        pcall(function() comp = actor:GetComponentByClass("WidgetComponent") end)
    end
    if not comp then
        print("[Skin][Server][WARN] " .. tostring(tag) .. " 组件未找到")
        return false
    end
    if imgRef and paintWidgetComponent(actor, comp, SK.Frame and SK.Frame.ImageChildNames, imgRef, tag) then
        return true
    end
    if modelRef and type(comp.SetStaticMesh) == "function" then
        local ok = pcall(function() comp:SetStaticMesh(modelRef) end)
        if ok then
            print("[Skin][Server] " .. tostring(tag) .. " 网格已换 key=" .. tostring(modelKey))
            return true
        end
    end
    return false
end

-- 2D 头像框：CustomUI 控件按玩家个性化写；数字 InstanceID + UUID 字符串双写（项目既定纪律）。
local function paintHeadFrame(ps, key, frameId)
    local map = SK.Frame and SK.Frame.HeadFrameWidgets
    if type(map) ~= "table" or not map[1] or not map[2] then return end
    local imgKey = SkinUtil.FrameKey("Head", frameId)
    local ref = SkinUtil.Ref(imgKey)
    if not ref then
        print("[Skin][Server][WARN] 头像框图未注册 key=" .. tostring(imgKey))
        return
    end
    for idx = 1, 2 do
        local rawKey = map[idx]
        local numericId = (type(CreativeInstance) == "table") and CreativeInstance[rawKey] or nil
        if numericId then
            pcall(function()
                CustomUIAPI.SetImageWidgetContent(ps, numericId, ref)
                CustomUIAPI.SetImageWidgetContent(ps, rawKey, ref)
            end)
        end
    end
end

-- 缓存单个玩家的装备（key = PlayerState:GetPlayerKey()）
function SkinApplyServer.SetPlayer(gs, key, frame, block, background, avatar)
    if not gs then return end
    gs._skinByKey = gs._skinByKey or {}
    local k = tonumber(key) or 0
    gs._skinByKey[k] = {
        frame = SkinUtil.NormalizeId(frame),
        block = SkinUtil.NormalizeId(block),
        background = SkinUtil.NormalizeId(background),
        avatar = SkinUtil.NormalizeId(avatar),
    }
end

function SkinApplyServer.Get(gs, key)
    local k = tonumber(key) or 0
    local e = gs and gs._skinByKey and gs._skinByKey[k]
    if not e then return 0, 0, 0, 0 end
    return e.frame or 0, e.block or 0, e.background or 0, e.avatar or 0
end

-- 全量落地：几何/Actor 就绪后调用；装备变更时再次调用即可增量刷新。
function SkinApplyServer.Apply(gs)
    if not gs or not gs._boardGeom then return end
    local scene = gs._scene3d or {}
    -- 背景取图口径：
    --   双人：每个盘用自己座位玩家的装备背景。
    --   单人(AI 对战)：只有一个真人，两个盘都改用该真人的装备背景；
    --                 只有真人是默认背景(id=0)时才回退到难度图(Human/Easy/Normal/Hard)。
    local versus = gs._seatKeys and gs._seatKeys[0] ~= 0 and gs._seatKeys[1] ~= 0
    local humanBgId = 0
    if not versus then
        local humanSeat = gs._humanSeat or 0
        local humanKey = gs._seatKeys and gs._seatKeys[humanSeat] or 0
        local _, _, bg = SkinApplyServer.Get(gs, humanKey)
        humanBgId = bg or 0
    end
    for boardIndex = 1, 2 do
        local key = gs._seatKeys and gs._seatKeys[boardIndex - 1] or 0
        local frameId, _, bgId = SkinApplyServer.Get(gs, key)
        if not versus then bgId = humanBgId end
        local bigImgKey = SkinUtil.FrameKey("Big", frameId)
        local smallImgKey = SkinUtil.FrameKey("Small", frameId)
        local modelKey = (SK.Frame and SK.Frame.ModelKeys and SK.Frame.ModelKeys[frameId])
            or (SK.Frame and SK.Frame.ModelKeys and SK.Frame.ModelKeys[0])

        local big = scene[SK.Frame and SK.Frame.BigActorKeys and SK.Frame.BigActorKeys[boardIndex]]
        if big then
            pcall(function()
                paintComponent(big, SK.Frame.BigComponentNames, bigImgKey, modelKey,
                    "大框 front board=" .. tostring(boardIndex))
            end)
        end
        local small = scene[SK.Frame and SK.Frame.SmallActorKeys and SK.Frame.SmallActorKeys[boardIndex]]
        if small then
            pcall(function()
                paintComponent(small, SK.Frame.SmallComponentNames, smallImgKey, modelKey,
                    "小框 board=" .. tostring(boardIndex))
            end)
        end
        -- 背景：id=0 走回原有难度/Human 图链路（切回默认时把皮肤图刷掉）；
        -- 具名皮肤用装扮界面同一张 imageKey 覆盖远景 Actor。
        -- 单人时 bgId 已被统一成真人装备值，因此 AI 盘同样换成皮肤图。
        if bgId == 0 then
            pcall(function()
                if type(gs.RefreshBackgroundOpponentImages) == "function" then
                    gs:RefreshBackgroundOpponentImages()
                end
            end)
        elseif (Config.BackgroundWidget or {}).SpawnMode == "Server" then
            -- Client 模式：背景由客户端生成+灌图，服务端不再触碰共享 Actor
            local bgActor = gs._bgWidgets and gs._bgWidgets[boardIndex]
            local bgRef = SkinUtil.Ref(SkinUtil.ImageKey("background", bgId))
            if bgActor and bgRef then
                local childName = (Config.BackgroundWidget or {}).ImageChildName or "正方形 29"
                pcall(function()
                    TetrisBackgroundWidget.SetChildImage(bgActor, childName, bgRef)
                end)
            end
        end
    end

    -- 头像框按每个玩家自己的棋盘皮肤写（2D 个性化控件）
    local arr = nil
    pcall(function() arr = Game:GetAllPlayerStates() end)
    if arr and type(arr.Num) == "function" then
        for i = 0, arr:Num() - 1 do
            local ps = arr:Get(i)
            if ps then
                local okKey, pk = pcall(function() return ps:GetPlayerKey() end)
                if okKey and pk then
                    local frameId = SkinApplyServer.Get(gs, pk)
                    pcall(function() paintHeadFrame(ps, pk, frameId) end)
                end
            end
        end
    end
    print("[Skin][Server] 已落地 3D 框/背景/头像框")
end

return SkinApplyServer
