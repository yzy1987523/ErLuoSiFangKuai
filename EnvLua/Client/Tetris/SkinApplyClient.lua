-- SkinApplyClient：客户端换皮落地（方块 cube 模型 / 双方头像框 / 双方头像 / 远景背景）
-- 3D 大框 front、小框仍是服务端生成的共享 Actor，由 SkinApplyServer 负责；
-- 远景背景改客户端生成（SpawnMode="Client"），本模块直接给 renderer 灌背景皮肤图。
-- 状态来源：服务端 P10_SkinState(key, frame, block, bg, avatar) 广播，按 playerKey 存储。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local SkinUtil = require("EnvLua.Common.Tetris.SkinUtil")
local SaveConfig = require("EnvLua.Common.Tetris.TetrisSaveConfig")

local SkinApplyClient = {}
local state = {}          -- [playerKey] = { frame, block, background, avatar }
local lastSelfKey = 0

function SkinApplyClient.SetState(key, frame, block, background, avatar, selfKey)
    local k = tonumber(key) or 0
    state[k] = {
        frame = SkinUtil.NormalizeId(frame),
        block = SkinUtil.NormalizeId(block),
        background = SkinUtil.NormalizeId(background),
        avatar = SkinUtil.NormalizeId(avatar),
    }
    if selfKey ~= nil then lastSelfKey = tonumber(selfKey) or 0 end
    print("[Skin][Client] 状态 key=" .. tostring(k) ..
        " frame=" .. tostring(state[k].frame) .. " block=" .. tostring(state[k].block) ..
        " bg=" .. tostring(state[k].background) .. " avatar=" .. tostring(state[k].avatar))
end

function SkinApplyClient.Get(key)
    return state[tonumber(key) or 0]
end

-- 本机默认取服务端广播的状态；尚未收到广播时回退客户端存档镜像（读档延迟兜底）
function SkinApplyClient.Self()
    local e = state[lastSelfKey]
    if e then return e end
    return {
        frame = SkinUtil.GetEquipped("frame"),
        block = SkinUtil.GetEquipped("block"),
        background = SkinUtil.GetEquipped("background"),
        avatar = SkinUtil.GetEquipped("avatar"),
    }
end

local function writeImage(ui, id, key, tag)
    if not ui or not id then return end
    local ref = SkinUtil.Ref(key)
    if not ref then
        print("[Skin][Client][WARN] " .. tostring(tag) .. " 图片未注册 key=" .. tostring(key))
        return
    end
    -- 只换图，不改显隐：头像/头像框的可见性由 HUD 流程（ClientUI:SetPlayerInfo/_setHudVisible）负责，
    -- 开局前换装时强制显示会把 HUD 子控件带到开始界面。
    pcall(function() ui:Image(id, key) end)
end

-- 统一落地入口。ui/battle 可为空（开局前装备时只写 2D 控件，battle 创建后再补一次）。
function SkinApplyClient.Apply(ui, selfKey, oppKey, localRenderer, oppRenderer)
    local SK = Config.Skin or {}
    if selfKey ~= nil then lastSelfKey = tonumber(selfKey) or 0 end
    -- 直接用本次传入的 selfKey 取自己状态，避免 lastSelfKey 被开局前的 Apply(ui,nil,...) 覆盖成 0
    local mine = state[tonumber(selfKey) or 0] or SkinApplyClient.Self()
    local theirs = state[tonumber(oppKey) or 0]   -- nil=AI/未-known → 保持默认外观

    -- 1) 双方头像框（棋盘皮肤）：0=默认图也照写，防止换回默认时残留上一套
    local w = SK.Frame and SK.Frame.HeadFrameWidgets
    if w then
        writeImage(ui, w[1], SkinUtil.FrameKey("Head", mine.frame), "我方头像框")
        if theirs then
            writeImage(ui, w[2], SkinUtil.FrameKey("Head", theirs.frame), "对方头像框")
        end
    end

    -- 2) 头像 icon：仅装备了具名头像才覆盖服务端分配的序号图
    local A = Config.AvatarUI or {}
    if mine.avatar > 0 then
        writeImage(ui, A.SelfAvatarIcon, SkinUtil.ImageKey("avatar", mine.avatar), "我方头像")
    end
    if theirs and theirs.avatar > 0 then
        writeImage(ui, A.OppAvatarIcon, SkinUtil.ImageKey("avatar", theirs.avatar), "对方头像")
    end

    -- 3) 方块：换 7 个基础块 cube 的 StaticMesh（对手盘用对方皮肤）
    if localRenderer then
        pcall(function() localRenderer:SetSkinModels(SkinUtil.ModelSet(mine.block)) end)
    end
    if oppRenderer and theirs then
        pcall(function() oppRenderer:SetSkinModels(SkinUtil.ModelSet(theirs.block)) end)
    end

    -- 4) 远景背景：图键统一在技能选择阶段由 TetrisClient:_prepareBackgroundFromSkin 定好
    --    （BG_PLANNED_KEY），这里不再改背景，避免战斗期时序竞争覆盖。
end

return SkinApplyClient
