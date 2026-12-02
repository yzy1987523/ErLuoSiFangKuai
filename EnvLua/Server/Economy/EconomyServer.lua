-- EconomyServer：服务端权威经济系统（存档读写 / 初始发放 / 签到 / 经验等级 / 成就 / 皮肤解锁 / 押注托管派彩）
-- ServerOnly：CustomSaveAPI 由 ClassicGameState require 注入；本模块只依赖全局 CustomSaveAPI / CreativeGameAPI。
-- 设计来源：doc/plans/2026-11-23-economy-system-design.md；数值：EconomyConfig + SkinConfig + TetrisProgressConfig。
--
-- 权威口径：所有数字只在服务端 GameState 读写；客户端只发 RPC + 展示回传。
-- 存档 17 字段全部标量；列表（Achievements/AchClaimed/OwnedItems/LevClaimed）用逗号分隔 ID 串。
local EconomyConfig = require("EnvLua.Common.Tetris.EconomyConfig")
local SaveConfig    = require("EnvLua.Common.Tetris.TetrisSaveConfig")
local Progress      = require("EnvLua.Common.Tetris.TetrisProgressConfig")
local SkinConfig    = require("EnvLua.Server.Economy.SkinConfig")
local SkinUtil      = require("EnvLua.Common.Tetris.SkinUtil")

local EconomyServer = {}

-- RPC 用英文类型名 → SkinConfig 中文类型（避免协议里传中文）
local SKIN_TYPE_TO_ITEM_TYPE = {
    frame = "配套框", block = "方块皮肤", background = "2D背景", avatar = "头像",
}
local Keys, Defaults = EconomyConfig.Keys, EconomyConfig.Defaults

local function num(v) return tonumber(v) or 0 end
local function clampLevel(lv)
    lv = math.floor(num(lv))
    local maxLv = #(Progress.Levels or {})
    return math.max(1, math.min(maxLv > 0 and maxLv or 10, lv))
end

-- ===== 存档读写（CustomSaveAPI ServerOnly）=====
local function readField(ps, field)
    local v = nil
    pcall(function() v = CustomSaveAPI.GetPlayerCustomSaveData(ps, Keys[field]) end)
    return v
end
local function writeField(ps, field, value)
    local ok, r = pcall(function()
        return CustomSaveAPI.SetPlayerCustomSaveData(ps, Keys[field], value)
    end)
    if not ok or r == false then
        print("[Eco][WARN] 写档失败 field=" .. tostring(field) .. " ok=" .. tostring(ok) .. " r=" .. tostring(r))
    end
    return ok and r ~= false
end

local function readAll(ps)
    local ctx = {}
    for field, def in pairs(Defaults) do
        local v = readField(ps, field)
        if v == nil then v = def end
        ctx[field] = v
    end
    ctx.Beans = math.max(0, num(ctx.Beans))
    ctx.Exp = math.max(0, num(ctx.Exp))
    ctx.Level = clampLevel(ctx.Level)
    return ctx
end

local function writeAll(ps, ctx)
    for field in pairs(Defaults) do
        writeField(ps, field, ctx[field])
    end
end

-- ===== 皮肤 ID 索引（SkinConfig source 驱动）=====
local bySignDay, byLevel, byAchievement = {}, {}, {}
do
    local S = SkinConfig.Source or {}
    for _, it in ipairs(SkinConfig.Items or {}) do
        if it.source == S.SIGN_IN and num(it.day) > 0 then bySignDay[num(it.day)] = it.id end
        if it.source == S.LEVEL and num(it.level) > 0 then byLevel[num(it.level)] = it.id end
        if it.source == S.ACHIEVEMENT and it.achievement and it.achievement ~= "" then
            byAchievement[it.achievement] = it.id
        end
    end
end

-- ID 串工具
local function parseIds(s)
    local set = {}
    if type(s) ~= "string" then return set end
    for seg in s:gmatch("[^,]+") do
        local v = tonumber(seg)
        if v then set[v] = true end
    end
    return set
end
local function addId(s, id)
    if not id then return s end
    local set = parseIds(s)
    if set[id] then return s end
    local out = {}
    for k in pairs(set) do out[#out + 1] = tostring(k) end
    out[#out + 1] = tostring(id)
    table.sort(out, function(a, b) return tonumber(a) < tonumber(b) end)
    return table.concat(out, ",")
end

-- ===== 欢乐豆 -> 玩家黑板变量（外部排行榜数据源）=====
-- 用 GlobalCustomVar_Int 注册的 CustomInt1(ID=100) 作为 CustomParameterID，
-- 写入玩家作用域而非全局作用域，避免多人对局互相覆盖。
-- 注：官方文档未说明玩家版 ID 是否复用全局预设 ID，此处加回读日志供实跑确认。
local BOARD_VAR_KEY = "9_GlobalCustomVar_Int_100"
local function syncBeansToPlayerBlackboard(ps, beans)
    local id = GlobalCustomVar_Int and GlobalCustomVar_Int[BOARD_VAR_KEY]
    if not id then
        print("[Eco][Board][WARN] GlobalCustomVar_Int 未注入，跳过黑板同步")
        return
    end
    if not ps then
        print("[Eco][Board][WARN] ps 为空，跳过黑板同步")
        return
    end
    local okSet = pcall(function()
        CreativeGameAPI.SetPlayerCustomParameterValue(id, ps, beans)
    end)
    local okGet, v = pcall(function()
        return CreativeGameAPI.GetPlayerCustomParameterValue(id, ps)
    end)
    print("[Eco][Board] id=" .. tostring(id) .. " beans=" .. tostring(beans) ..
          " set=" .. tostring(okSet) ..
          " readback=" .. (okGet and tostring(v) or "ERR"))
end

-- ===== 全量快照回传客户端 =====
-- 用扁平 table 广播（GameState multicast 支持 table 参数，参照 P7_PlayerInfo list）。
function EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    syncBeansToPlayerBlackboard(ps, math.floor(num(ctx.Beans)))
    if not gs then return end
    local snap = {}
    for field in pairs(Defaults) do snap[field] = ctx[field] end
    snap.key = key
    pcall(function() gs:CallClientFunctionMulticast("P10_EcoUpdate", snap) end)
    print("[Eco] 回传快照 key=" .. tostring(key) .. " beans=" .. tostring(ctx.Beans) ..
          " exp=" .. tostring(ctx.Exp) .. " lv=" .. tostring(ctx.Level))
end

-- ===== 换皮：已装备状态广播 + 装备写入 =====
-- 四字段一次广播（扁平参数，避免嵌套 table 跨端风险）；客户端按 key 过滤自己。
function EconomyServer.BroadcastSkinState(gs, key, ctx)
    if not gs or not ctx then return end
    pcall(function()
        gs:CallClientFunctionMulticast("P10_SkinState", key,
            ctx.EquipFrame or 0, ctx.EquipBlock or 0,
            ctx.EquipBackground or 0, ctx.EquipAvatar or 0)
    end)
    print("[Skin][Server] 广播装备 key=" .. tostring(key) ..
        " frame=" .. tostring(ctx.EquipFrame) .. " block=" .. tostring(ctx.EquipBlock) ..
        " bg=" .. tostring(ctx.EquipBackground) .. " avatar=" .. tostring(ctx.EquipAvatar))
end

function EconomyServer.ReadSkinIds(ps)
    local ctx = readAll(ps)
    return ctx.EquipFrame or 0, ctx.EquipBlock or 0, ctx.EquipBackground or 0, ctx.EquipAvatar or 0
end

-- [Rank] 排行榜豆数取服务端权威存档值；缺失字段回退 Defaults
function EconomyServer.GetBeans(ps)
    return num(readAll(ps).Beans)
end

-- C→S P10_UnlockByBeans：欢乐豆直解锁（无商店系统）。服务端校验价格/余额，扣豆 + 写 OwnedItems + 回传全量快照。
function EconomyServer.UnlockByBeans(gs, ps, key, itemId)
    local id = math.floor(num(itemId))
    if id <= 0 then return false end
    local item = SkinConfig.Get(id)
    local S = SkinConfig.Source or {}
    if not item or item.source ~= S.BEANS or num(item.price) <= 0 then
        print("[Eco][WARN] 欢乐豆解锁失败：item 非法 id=" .. tostring(id) ..
              " source=" .. tostring(item and item.source) .. " price=" .. tostring(item and item.price))
        return false
    end
    local ctx = readAll(ps)
    local owned = parseIds(ctx.OwnedItems)
    if owned[id] then
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return true
    end
    local price = num(item.price)
    if num(ctx.Beans) < price then
        print("[Eco][WARN] 欢乐豆余额不足 id=" .. tostring(id) .. " price=" .. tostring(price) ..
              " beans=" .. tostring(ctx.Beans))
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return false
    end
    ctx.Beans = num(ctx.Beans) - price
    ctx.OwnedItems = addId(ctx.OwnedItems, id)
    writeAll(ps, ctx)
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    print("[Eco][Unlock] 欢乐豆直解锁成功 key=" .. tostring(key) .. " id=" .. tostring(id) ..
          " price=" .. tostring(price) .. " beans=" .. tostring(ctx.Beans))
    return true
end

-- C→S P10_EquipSkin：服务端校验类型/合法性后写档 + 回传全量快照 + 广播给所有客户端。
-- 解锁统一由签到/升级/成就/欢乐豆直解锁写入 OwnedItems；装备只校验 item 类型合法。
function EconomyServer.EquipSkin(gs, ps, key, skinType, itemId)
    local field = SkinUtil.SaveFields[skinType]
    local itemType = SKIN_TYPE_TO_ITEM_TYPE[skinType]
    if not field or not itemType then
        print("[Skin][WARN] 非法皮肤类型 type=" .. tostring(skinType))
        return false
    end
    local id = SkinUtil.NormalizeId(itemId)
    if id > 0 then
        local item = SkinConfig.Get(id)
        if not item or item.type ~= itemType then
            print("[Skin][WARN] 装备失败：item 不存在或类型不符 id=" .. tostring(id) ..
                " type=" .. tostring(skinType))
            return false
        end
    end
    local ctx = readAll(ps)
    ctx[field] = id
    writeAll(ps, ctx)
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    EconomyServer.BroadcastSkinState(gs, key, ctx)
    return true
end

-- ===== 初始发放（首次登录 +1000 豆，每账号一次）=====
local function ensureInit(ps, ctx)
    if num(ctx.InitGranted) == 1 then return false end
    ctx.InitGranted = 1
    ctx.Beans = math.max(0, num(ctx.Beans)) + math.max(0, num(Defaults.Beans))
    print("[Eco] 初始发放 key=" .. tostring(ps) .. " beans=" .. tostring(ctx.Beans))
    return true
end

-- [Shop] 官方商城购买成功后的服务端加豆：唯一入口，不读黑板 CustomInt1。
function EconomyServer.GrantBeans(gs, ps, key, amount, reason)
    if type(CustomSaveAPI) ~= "table" then return false end
    amount = math.floor(num(amount))
    if amount <= 0 then return false end
    local ctx = readAll(ps)
    if ensureInit(ps, ctx) then
        print("[Eco][Shop] key=" .. tostring(key) .. " 初始发放已补发")
    end
    ctx.Beans = math.max(0, num(ctx.Beans)) + amount
    writeAll(ps, ctx)
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    print("[Eco][Shop] key=" .. tostring(key) .. " reason=" .. tostring(reason) ..
        " +" .. tostring(amount) .. " beans=" .. tostring(ctx.Beans))
    return ctx, true
end

-- [测试开关已关闭] 真实存档生效；勿再打开，否则 QueryEco 会用测试值覆盖玩家存档。
local DIAG_FORCE_TEST_ECO = false

local function serverDay()
    local ts = 0
    pcall(function() ts = tonumber(CreativeGameAPI.GetCurrentServerTime()) or 0 end)
    return math.floor(ts / 86400)
end

-- 每天首次登录按服务器日期累计 SignDay（封顶7），同日不重复；返回是否变化。
local function updateLoginDay(ctx)
    local today = serverDay()
    if today <= 0 then return false end
    if num(ctx.LoginDayStamp) >= today then return false end
    ctx.LoginDayStamp = today
    if num(ctx.SignDay) < 7 then
        ctx.SignDay = math.min(7, num(ctx.SignDay) + 1)
    end
    return true
end

-- C→S P10_QueryEco：读全量存档 + 登录天数累计 + 初始发放 + 回传
function EconomyServer.QueryEco(gs, ps, key)
    if type(CustomSaveAPI) ~= "table" then return end
    local ctx = readAll(ps)
    local changed = updateLoginDay(ctx)
    if ensureInit(ps, ctx) then changed = true end
    if DIAG_FORCE_TEST_ECO then
        ctx.Exp, ctx.PvPTotal, ctx.SignDay = 30, 25, 7
        ctx.SignClaimed, ctx.SignDayStamp = 0, 0
        changed = true
        print("[Eco][TEST] 强制测试值 Exp=30 PvPTotal=25 SignDay=7 SignClaimed=" .. tostring(ctx.SignClaimed))
    end
    -- [Eco] 统计字段达标即解锁成就（测试值/外部改档也能触发，不只依赖有效PVP结算）
    local newAch = {}
    EconomyServer.CheckAchievements(ctx, newAch)
    if #newAch > 0 then changed = true end
    if changed then writeAll(ps, ctx) end
    for _, v in ipairs(newAch) do
        pcall(function() gs:CallClientFunctionMulticast("P10_AchievementUnlocked", key, v.id, v.itemId) end)
    end
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    EconomyServer.BroadcastSkinState(gs, key, ctx)
    return ctx
end

-- ===== 七日签到（SignDay=已登录天数决定可领上限；SignClaimed=已领天数位掩码 bit0..6 对应第1..7天）=====
-- 位掩码兼容旧「顺序计数」存档：领过 n 天的计数 n 恰好等于低 n 位全 1 的掩码。
local function hasClaimed(mask, day)
    local bit = 2 ^ (day - 1)
    return math.floor(num(mask) / bit) % 2 >= 1
end

function EconomyServer.SignIn(gs, ps, key, day)
    if type(CustomSaveAPI) ~= "table" then return end
    day = math.floor(num(day))
    local ctx = readAll(ps)
    ensureInit(ps, ctx)
    local today = serverDay()
    local loginDays = num(ctx.SignDay)
    if day < 1 or day > 7 or day > loginDays then
        print("[Eco][SignIn] 无效天数 key=" .. tostring(key) .. " day=" .. tostring(day) .. " login=" .. tostring(loginDays))
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return ctx, false
    end
    if hasClaimed(ctx.SignClaimed, day) then
        print("[Eco][SignIn] 该天已领 key=" .. tostring(key) .. " day=" .. tostring(day))
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return ctx, false
    end
    ctx.SignClaimed = num(ctx.SignClaimed) + 2 ^ (day - 1)
    ctx.SignDayStamp = today
    local SignInCfg = require("EnvLua.Common.Tetris.TetrisSignInConfig")
    local item = (SignInCfg.Days or {})[day]
    local beans = item and num(item.beans) or 0
    ctx.Beans = math.max(0, num(ctx.Beans)) + beans
    local itemId = bySignDay[day]
    if itemId then ctx.OwnedItems = addId(ctx.OwnedItems, itemId) end
    writeAll(ps, ctx)
    print("[Eco][SignIn] key=" .. tostring(key) .. " 领取第" .. tostring(day) .. "天 +" .. tostring(beans) ..
          "豆 itemId=" .. tostring(itemId) .. " login=" .. tostring(loginDays) .. " mask=" .. tostring(ctx.SignClaimed))
    pcall(function() gs:CallClientFunctionMulticast("P10_SignInResult", key, day, beans, itemId or 0) end)
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    return ctx, true
end

-- ===== 等级检测（经验够了就升到对应最高级；只发外观不奖豆）=====
local function checkLevelUp(ctx, newLevels)
    local oldLv = num(ctx.Level)
    local exp = num(ctx.Exp)
    local lv = 1
    for _, row in ipairs(Progress.Levels or {}) do
        if exp >= num(row.total) then lv = num(row.level) end
    end
    lv = clampLevel(lv)
    if lv <= oldLv then return end
    for L = oldLv + 1, lv do
        local itemId = byLevel[L]
        if itemId then ctx.OwnedItems = addId(ctx.OwnedItems, itemId) end
        newLevels[#newLevels + 1] = { level = L, itemId = itemId or 0 }
    end
    ctx.Level = lv
    print("[Eco][LevelUp] " .. tostring(oldLv) .. " → " .. tostring(lv))
end

-- ===== 成就检测（统计字段 ≥ 阈值即达成；只发外观）=====
-- 用模块函数而非 local，供定义在前面的 QueryEco 在运行时调用
function EconomyServer.CheckAchievements(ctx, newAchievements)
    local rules = EconomyConfig.AchievementRules or {}
    local achs = Progress.Achievements or {}
    local set = parseIds(ctx.Achievements)
    for i, rule in ipairs(rules) do
        if not set[i] and num(ctx[rule.field]) >= num(rule.min) then
            set[i] = true
            ctx.Achievements = addId(ctx.Achievements, i)
            local achName = achs[i] and Progress.Text(achs[i].name, 1) or ""
            local itemId = byAchievement[achName]
            if itemId then ctx.OwnedItems = addId(ctx.OwnedItems, itemId) end
            newAchievements[#newAchievements + 1] = { id = i, itemId = itemId or 0 }
            print("[Eco][Achievement] 达成 #" .. tostring(i) .. " " .. tostring(achName) .. " itemId=" .. tostring(itemId))
        end
    end
end

-- ===== 有效 PVP 最终结算（整场 BO3 记 1 次）=====
-- params: { win=bool, noSkillWin=bool, bestQuad=number }
function EconomyServer.OnValidPVPSettle(gs, ps, key, params)
    if type(CustomSaveAPI) ~= "table" then return end
    local ctx = readAll(ps)
    ensureInit(ps, ctx)
    params = params or {}
    local win = (params.win == true)

    -- 统计
    ctx.PvPTotal = num(ctx.PvPTotal) + 1
    if win then
        ctx.PvPWin = num(ctx.PvPWin) + 1
        ctx.WinStreak = num(ctx.WinStreak) + 1
        if num(ctx.WinStreak) > num(ctx.MaxWinStreak) then ctx.MaxWinStreak = num(ctx.WinStreak) end
        if params.noSkillWin then ctx.NoSkillWin = num(ctx.NoSkillWin) + 1 end
    else
        ctx.WinStreak = 0
    end
    local bestQuad = math.max(0, num(params.bestQuad))
    if bestQuad > num(ctx.BestQuadInMatch) then ctx.BestQuadInMatch = bestQuad end

    -- 经验（完赛 +50，胜额外 +150 → 胜利共 +200；数值见 EconomyConfig.Exp）
    ctx.Exp = num(ctx.Exp) + num(EconomyConfig.Exp.PerValidPVP) + (win and num(EconomyConfig.Exp.PerWin) or 0)

    -- 押注结算：不托管；最终结算时赢家 +stake、输家 -stake（stake 在 P7_ReportBet 时记录）
    local stake = EconomyServer.TakeBet(key)
    if stake > 0 then
        if win then
            ctx.Beans = num(ctx.Beans) + stake
            ctx.WonBeans = num(ctx.WonBeans) + stake
        else
            ctx.Beans = math.max(0, num(ctx.Beans) - stake)
        end
        print("[Eco][Bet] 结算 key=" .. tostring(key) .. " stake=" .. tostring(stake) ..
              " win=" .. tostring(win) .. " beans=" .. tostring(ctx.Beans))
    end

    -- 升级 + 成就（写回 ctx）
    local newLevels, newAchievements = {}, {}
    checkLevelUp(ctx, newLevels)
    EconomyServer.CheckAchievements(ctx, newAchievements)
    writeAll(ps, ctx)

    print("[Eco][Settle] key=" .. tostring(key) .. " total=" .. tostring(ctx.PvPTotal) ..
          " win=" .. tostring(ctx.PvPWin) .. " streak=" .. tostring(ctx.WinStreak) ..
          " exp=" .. tostring(ctx.Exp) .. " lv=" .. tostring(ctx.Level) .. " beans=" .. tostring(ctx.Beans))

    for _, v in ipairs(newLevels) do
        pcall(function() gs:CallClientFunctionMulticast("P10_LevelUp", key, v.level, v.itemId) end)
    end
    for _, v in ipairs(newAchievements) do
        pcall(function() gs:CallClientFunctionMulticast("P10_AchievementUnlocked", key, v.id, v.itemId) end)
    end
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    return ctx
end

-- ===== 人机最终结算奖励（单人 BO3 整场 1 次；只加经验/豆，不计 PVP 统计/成就/胜场榜）=====
-- difficultyKey: "Easy"/"Normal"/"Hard"；未知或缺失回退 Normal。
-- 【口径 2026-12-01 用户纠正】只有玩家获胜才发；失败整场不发经验/豆。
function EconomyServer.OnAIModeReward(gs, ps, key, difficultyKey, win)
    if win ~= true then
        print("[Eco][AI] key=" .. tostring(key) .. " diff=" .. tostring(difficultyKey) ..
              " win=false，不发经验/豆")
        return
    end
    if type(CustomSaveAPI) ~= "table" then return end
    local cfg = EconomyConfig.AIReward or {}
    local reward = cfg[difficultyKey] or cfg.Normal
    if not reward then return end
    local expGain = math.max(0, num(reward.Exp))
    local beanGain = math.max(0, num(reward.Beans))
    local ctx = readAll(ps)
    ensureInit(ps, ctx)
    ctx.Exp = num(ctx.Exp) + expGain
    ctx.Beans = num(ctx.Beans) + beanGain
    local newLevels = {}
    checkLevelUp(ctx, newLevels)
    writeAll(ps, ctx)
    print("[Eco][AI] key=" .. tostring(key) .. " diff=" .. tostring(difficultyKey) ..
          " +exp=" .. tostring(expGain) .. " +beans=" .. tostring(beanGain) ..
          " exp=" .. tostring(ctx.Exp) .. " beans=" .. tostring(ctx.Beans) .. " lv=" .. tostring(ctx.Level))
    for _, v in ipairs(newLevels) do
        pcall(function() gs:CallClientFunctionMulticast("P10_LevelUp", key, v.level, v.itemId) end)
    end
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    return ctx
end

-- ===== 领取成就奖励（达成未领才可领；外观已在达成时发到 OwnedItems，此处记录领取状态）=====
function EconomyServer.ClaimAchievement(gs, ps, key, id)
    if type(CustomSaveAPI) ~= "table" then return end
    id = math.floor(num(id))
    local ctx = readAll(ps)
    ensureInit(ps, ctx)
    local achieved = parseIds(ctx.Achievements)
    local claimed = parseIds(ctx.AchClaimed)
    if id < 1 or not achieved[id] or claimed[id] then
        print("[Eco][ClaimAch] 拒绝 key=" .. tostring(key) .. " id=" .. tostring(id) ..
              " achieved=" .. tostring(achieved[id] == true) .. " claimed=" .. tostring(claimed[id] == true))
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return ctx, false
    end
    ctx.AchClaimed = addId(ctx.AchClaimed, id)
    writeAll(ps, ctx)
    print("[Eco][ClaimAch] key=" .. tostring(key) .. " 领取成就 #" .. tostring(id))
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    return ctx, true
end

-- ===== 领取等级奖励（Lv1 免领直接已解锁；已达等级才可领）=====
function EconomyServer.ClaimLevel(gs, ps, key, lv)
    if type(CustomSaveAPI) ~= "table" then return end
    lv = math.floor(num(lv))
    local ctx = readAll(ps)
    ensureInit(ps, ctx)
    local claimed = parseIds(ctx.LevClaimed)
    if lv <= 1 or lv > num(ctx.Level) or claimed[lv] then
        print("[Eco][ClaimLev] 拒绝 key=" .. tostring(key) .. " lv=" .. tostring(lv) ..
              " curLv=" .. tostring(ctx.Level) .. " claimed=" .. tostring(claimed[lv] == true))
        EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
        return ctx, false
    end
    ctx.LevClaimed = addId(ctx.LevClaimed, lv)
    writeAll(ps, ctx)
    print("[Eco][ClaimLev] key=" .. tostring(key) .. " 领取等级 Lv" .. tostring(lv))
    EconomyServer.BroadcastSnapshot(gs, key, ctx, ps)
    return ctx, true
end

-- ===== 押注额记录（不托管：开局只记 stake，最终结算时一方扣一方加）=====
local betByKey = {}  -- [playerKey] = stake（本场 BO3 共用；结算取走后清空）
function EconomyServer.RecordBet(key, stake)
    betByKey[tonumber(key) or 0] = math.max(0, num(stake))
    print("[Eco][Bet] 记录押注 key=" .. tostring(key) .. " stake=" .. tostring(betByKey[tonumber(key) or 0]))
end

function EconomyServer.TakeBet(key)
    local k = tonumber(key) or 0
    local stake = num(betByKey[k])
    betByKey[k] = nil
    return stake
end

return EconomyServer
