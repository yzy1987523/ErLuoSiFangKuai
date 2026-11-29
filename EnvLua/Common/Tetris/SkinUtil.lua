-- SkinUtil：换皮共享工具（纯数据，Server / Client 均可 require）
-- 统一处理「皮肤 item.id → 资源键 / 存档字段」的映射，避免双端各写一套。
-- 资源当前均为占位键（见 TetrisConfig.Skin），真实资源到位后只改配置。
local Config      = require("EnvLua.Common.Tetris.TetrisConfig")
local SaveConfig  = require("EnvLua.Common.Tetris.TetrisSaveConfig")

local SkinUtil = {}
local S = Config.Skin or {}

SkinUtil.Types = S.Types or { "frame", "block", "background", "avatar" }
SkinUtil.Labels = S.Labels or {}
SkinUtil.SaveFields = S.SaveFields or {}

local function numId(v)
    local n = tonumber(v) or 0
    if n < 0 then n = 0 end
    return math.floor(n)
end
SkinUtil.NormalizeId = numId

function SkinUtil.IsSkinType(t)
    for _, v in ipairs(SkinUtil.Types) do
        if v == t then return true end
    end
    return false
end

-- 读客户端镜像里某类的已装备 item.id（0 = 默认）
function SkinUtil.GetEquipped(skinType)
    local field = SkinUtil.SaveFields[skinType]
    if not field then return 0 end
    return numId(SaveConfig.Get(field))
end

function SkinUtil.SetEquipped(skinType, id)
    local field = SkinUtil.SaveFields[skinType]
    if not field then return nil end
    local v = numId(id)
    SaveConfig.Set(field, v)
    return v
end

-- 皮肤 item.id → 图片资源 key（没有对应条目时返回默认键，仍可能为 nil）
function SkinUtil.ImageKey(skinType, id)
    local group = S[skinType]
    local map = group and group.ImageKeys
    -- 棋盘框按组区分（大框/头像框/小框各一套）；无 slot 参数时按大框取，兼容旧调用
    if skinType == "frame" then map = group and group.BigImageKeys end
    if type(map) ~= "table" then return nil end
    local n = numId(id)
    return map[n] or map[0]
end

-- 方块皮肤 item.id → 1..8 模型 key 表（缺省回落到默认组）
function SkinUtil.ModelSet(id)
    local sets = S.Block and S.Block.ModelSets
    if type(sets) ~= "table" then return nil end
    return sets[numId(id)] or sets[0]
end

-- 棋盘配套框 item.id → 档位序号（0=默认，1~5=五套配套框）
function SkinUtil.FrameBoardIndex(id)
    local map = S.Frame and S.Frame.BoardIndexById
    local n = numId(id)
    return (type(map) == "table" and map[n]) or 0
end

-- 棋盘框三组资源查询：slot = "Big" / "Head" / "Small"
local FRAME_SLOT_KEYS = { Big = "BigImageKeys", Head = "HeadImageKeys", Small = "SmallImageKeys" }
function SkinUtil.FrameKey(slot, id)
    local field = FRAME_SLOT_KEYS[slot]
    local f = S.Frame
    local map = (f and field) and f[field] or nil
    if type(map) ~= "table" then return nil end
    local idx = SkinUtil.FrameBoardIndex(id)
    return map[idx] or map[0]
end

-- 解析 AssetRef 句柄；未注册返回 nil（禁止裸数字 ID）
function SkinUtil.Ref(key)
    if type(key) ~= "string" or type(AssetRef) ~= "table" then return nil end
    return AssetRef[key]
end

return SkinUtil
