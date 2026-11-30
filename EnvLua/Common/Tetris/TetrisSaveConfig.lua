-- TetrisSaveConfig：玩家存档配置表（双端共享）
-- 声明存档字段 key 与默认值；真实读写走服务端 EconomyServer（CustomSaveAPI，ServerOnly）。
-- 客户端持运行时镜像：初始为默认值，服务端 P10_EcoUpdate 回传后 ApplySnapshot 覆盖。
-- SaveDataKey 支持点号分层；新增存档字段时，在 Keys 与 Defaults 中各加一项即可。
local TetrisSaveConfig = {
    -- 存档字段 → SaveDataKey（全部标量；列表为逗号分隔字符串）
    Keys = {
        Beans           = "Tetris.Eco.Beans",
        InitGranted     = "Tetris.Eco.InitGranted",
        SignDay         = "Tetris.Eco.SignDay",       -- 累计登录天数（可领取上限，按日期自动+1，封顶7）
        SignClaimed     = "Tetris.Eco.SignClaimed",   -- 已领取天数位掩码（bit0..6 对应第1..7天）
        LoginDayStamp   = "Tetris.Eco.LoginDayStamp", -- 上次登录日期（服务器天数，防同日重复累计）
        SignDayStamp    = "Tetris.Eco.SignDayStamp",  -- 上次领取日期（仅记录，不拦截补领）
        Exp             = "Tetris.Eco.Exp",
        Level           = "Tetris.Eco.Level",
        Achievements    = "Tetris.Eco.Achievements",
        AchClaimed      = "Tetris.Eco.AchClaimed",   -- 已领取成就 ID 串（达成后点击领取）
        OwnedItems      = "Tetris.Eco.OwnedItems",
        LevClaimed      = "Tetris.Eco.LevClaimed",   -- 已领取等级串（Lv1 免领，直接已解锁）
        PvPTotal        = "Tetris.Eco.PvPTotal",
        PvPWin          = "Tetris.Eco.PvPWin",
        WinStreak       = "Tetris.Eco.WinStreak",
        MaxWinStreak    = "Tetris.Eco.MaxWinStreak",
        WonBeans        = "Tetris.Eco.WonBeans",
        NoSkillWin      = "Tetris.Eco.NoSkillWin",
        BestQuadInMatch = "Tetris.Eco.BestQuadInMatch",
        -- 已装备皮肤 item.id（0 = 默认外观）；服务端权威，客户端镜像随快照刷新
        EquipFrame      = "Tetris.Eco.EquipFrame",
        EquipBlock      = "Tetris.Eco.EquipBlock",
        EquipBackground = "Tetris.Eco.EquipBackground",
        EquipAvatar     = "Tetris.Eco.EquipAvatar",
        -- 设置项纳入统一存档（原先由 P9 单独读写，key 保持不变以兼容老存档）
        Lang            = "Tetris.Lang",        -- 语言 1=zh / 2=en / 3=ar
        BgmVolume       = "Tetris.BgmVolume",   -- BGM 音量 0~1
        SfxVolume       = "Tetris.SfxVolume",   -- 音效音量 0~1
    },

    -- 存档缺失 / 首次玩时的默认值
    Defaults = {
        Beans = 1000, InitGranted = 0,
        SignDay = 0, SignClaimed = 0, LoginDayStamp = 0, SignDayStamp = 0,
        Exp = 0, Level = 1,
        Achievements = "", AchClaimed = "", OwnedItems = "", LevClaimed = "",
        PvPTotal = 0, PvPWin = 0, WinStreak = 0, MaxWinStreak = 0,
        WonBeans = 0, NoSkillWin = 0, BestQuadInMatch = 0,
        EquipFrame = 0, EquipBlock = 0, EquipBackground = 0, EquipAvatar = 0,
        Lang = 2, BgmVolume = 0.6, SfxVolume = 0.6,
    },
}

-- 客户端运行时镜像（服务端回传后覆盖）
local runtime = {}

local function num(v) return tonumber(v) or 0 end

function TetrisSaveConfig.Get(field)
    if runtime[field] == nil then
        runtime[field] = TetrisSaveConfig.Defaults[field]
    end
    return runtime[field]
end

-- 服务端全量回传后应用（P10_EcoUpdate）。只接受已知字段，避免脏数据注入。
function TetrisSaveConfig.ApplySnapshot(s)
    if type(s) ~= "table" then return end
    for field in pairs(TetrisSaveConfig.Defaults) do
        if s[field] ~= nil then runtime[field] = s[field] end
    end
    print("[SaveConfig] 应用经济快照 beans=" .. tostring(runtime.Beans) ..
          " exp=" .. tostring(runtime.Exp) .. " lv=" .. tostring(runtime.Level) ..
          " signDay=" .. tostring(runtime.SignDay) .. " owned=" .. tostring(runtime.OwnedItems))
end

function TetrisSaveConfig.GetBeans() return num(TetrisSaveConfig.Get("Beans")) end

function TetrisSaveConfig.SetBeans(v)
    runtime.Beans = math.max(0, num(v))
    return runtime.Beans
end

-- 写入客户端运行时镜像（只用于已知字段；存档权威仍在服务端）
function TetrisSaveConfig.Set(field, v)
    if TetrisSaveConfig.Defaults[field] == nil then return nil end
    runtime[field] = v
    return v
end

-- 扣豆；余额不足返回 false 且不扣（仅客户端镜像用；权威扣豆在服务端）
function TetrisSaveConfig.SpendBeans(n)
    n = num(n)
    if n <= 0 then return true end
    local cur = TetrisSaveConfig.GetBeans()
    if cur < n then return false end
    runtime.Beans = cur - n
    return true
end

-- 逗号分隔串 → 数字 ID 集合（OwnedItems / Achievements 用）
function TetrisSaveConfig.ParseIds(str)
    local set = {}
    if type(str) ~= "string" then return set end
    for seg in str:gmatch("[^,]+") do
        local v = tonumber(seg)
        if v then set[v] = true end
    end
    return set
end

return TetrisSaveConfig
