-- SkinUtil：换皮共享工具（纯数据，Server / Client 均可 require）
-- 统一处理「皮肤 item.id → 资源键 / 存档字段」的映射，避免双端各写一套。
-- 资源当前均为占位键（见 TetrisConfig.Skin），真实资源到位后只改配置。
local Config      = require("EnvLua.Common.Tetris.TetrisConfig")
local SaveConfig  = require("EnvLua.Common.Tetris.TetrisSaveConfig")

local SkinUtil = {}

-- 不缓存 Config.Skin：模块可能在 TetrisConfig 赋值 Skin 段之前被加载（循环 require/加载顺序），
-- 缓存会导致 S 永久为空表 → ImageKey 全返回 nil。每次调用现取，保证拿到完整配置。
local function skinCfg()
    return Config.Skin or {}
end

SkinUtil.Types = { "frame", "block", "background", "avatar" }

-- 配置组名是大写（Frame/Block/Background/Avatar），调用侧统一用小写皮肤类型。
local GROUP_KEYS = {
    frame = "Frame", block = "Block", background = "Background", avatar = "Avatar",
}
local function group(skinType)
    return skinCfg()[GROUP_KEYS[skinType] or skinType]
end

local function fields()
    return skinCfg().SaveFields or {}
end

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
    local field = fields()[skinType]
    if not field then return 0 end
    return numId(SaveConfig.Get(field))
end

function SkinUtil.SetEquipped(skinType, id)
    local field = fields()[skinType]
    if not field then return nil end
    local v = numId(id)
    SaveConfig.Set(field, v)
    return v
end

-- 皮肤 item.id → 图片资源 key（没有对应条目时返回默认键，仍可能为 nil）
function SkinUtil.ImageKey(skinType, id)
    local g = group(skinType)
    local map = g and g.ImageKeys
    -- 棋盘框按组区分（大框/头像框/小框各一套）；无 slot 参数时按大框取，兼容旧调用
    if skinType == "frame" then map = g and g.BigImageKeys end
    if type(map) ~= "table" then return nil end
    local n = numId(id)
    return map[n] or map[0]
end

-- 方块皮肤 item.id → 1..8 模型 key 表（缺省回落到默认组）
function SkinUtil.ModelSet(id)
    local b = group("block")
    local sets = b and b.ModelSets
    if type(sets) ~= "table" then return nil end
    return sets[numId(id)] or sets[0]
end

-- 棋盘配套框 item.id → 档位序号（0=默认，1~5=五套配套框）
function SkinUtil.FrameBoardIndex(id)
    local f = group("frame")
    local map = f and f.BoardIndexById
    local n = numId(id)
    return (type(map) == "table" and map[n]) or 0
end

-- 棋盘框三组资源查询：slot = "Big" / "Head" / "Small"
local FRAME_SLOT_KEYS = { Big = "BigImageKeys", Head = "HeadImageKeys", Small = "SmallImageKeys" }
function SkinUtil.FrameKey(slot, id)
    local field = FRAME_SLOT_KEYS[slot]
    local f = group("frame")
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
