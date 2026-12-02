-- EconomyConfig：经济系统共享配置（服务端权威；双端均可 require 的纯数据模块）
-- 存档字段 key/默认值沿用 TetrisSaveConfig（唯一真相来源），本模块只放经济规则数值。
-- 设计来源：doc/plans/2026-11-23-economy-system-design.md；数值表：奖励与商店配置表.xlsx。
local SaveConfig = require("EnvLua.Common.Tetris.TetrisSaveConfig")

local EconomyConfig = {}

-- 存档字段别名 → 实际 SaveDataKey（复用 SaveConfig.Keys，不重复定义字符串）
EconomyConfig.Keys = SaveConfig.Keys
EconomyConfig.Defaults = SaveConfig.Defaults

-- 押注档位（双人；取双方 min 执行）
EconomyConfig.BetTiers = { 0, 100, 200, 500 }

-- 经验规则（仅有效 PVP：双人 + 进入最终结算整场 1 次）
EconomyConfig.Exp = {
    PerValidPVP = 50,   -- 有效对局完赛（输仍加 50）
    PerWin      = 150,  -- 获胜额外：完赛 50 + 胜 150 = 胜利共 200
}

-- 人机奖励（单人 BO3 最终结算整场 1 次；仅获胜才发；经验与豆同值；不计 PVP 统计/成就）
-- 难度 key 来自 ClassicGameState._aiLevelKey，未知 key 回退 Normal。
EconomyConfig.AIReward = {
    Easy   = { Exp = 100, Beans = 100 },
    Normal = { Exp = 150, Beans = 150 },
    Hard   = { Exp = 200, Beans = 200 },
}

-- 成就判定阈值（索引对应 TetrisProgressConfig.Achievements 1..11）
-- check = 字段名 + 比较类型；>= 达标。stat 字段存于 Tetris.Eco.*
EconomyConfig.AchievementRules = {
    { field = "PvPWin",         min = 1 },    -- 1 初露锋芒：首次赢得1场有效PVP
    { field = "PvPTotal",       min = 20 },   -- 2 方块常客：累计20场有效PVP
    { field = "MaxWinStreak",   min = 3 },    -- 3 连胜新星：连续3场
    { field = "MaxWinStreak",   min = 5 },    -- 4 势不可挡：连续5场
    { field = "PvPTotal",       min = 3 },    -- 5 三战成名：累计完成3场有效PVP
    { field = "WonBeans",       min = 1000 }, -- 6 第一桶金：累计赢豆≥1000
    { field = "NoSkillWin",     min = 1 },    -- 7 徒手高手：未放技能获胜
    { field = "BestQuadInMatch",min = 3 },    -- 8 四消达人：单场≥3次四消并获胜
    { field = "PvPTotal",       min = 5 },    -- 9 初试身手：累计5场
    { field = "PvPTotal",       min = 50 },   -- 10 稳扎稳打：累计50场
    { field = "PvPWin",         min = 30 },   -- 11 百战镀金：累计30胜
}

return EconomyConfig
