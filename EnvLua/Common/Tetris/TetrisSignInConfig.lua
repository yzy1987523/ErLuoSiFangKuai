-- TetrisSignInConfig：签到界面（累计七日）纯数据模块
-- 数据来源：doc/俄罗斯方块_奖励与商店配置表.xlsx「签到奖励」sheet（7 天：外观 + 豆子）；
-- 第 1 天外观按「签到奖励」表原文=白金女战士头像（与 SkinConfig 采用资源分配表的口径不同，本表按签到表原文）。
-- rewardKind=avatar / background / block / frame / none；有外观时只显示外观、不显示豆子；无外观显示豆子图。
-- 本期只展示：签到状态/领取动作不接存档。
-- 文本字段三语表 {zh,en,ar}，用 TetrisSignInConfig.Text(v, lang) 取。
-- 纯数据模块，无引擎 API 依赖，Client / Server 均可 require。
local TetrisSignInConfig = {}

function TetrisSignInConfig.Text(v, lang)
    if type(v) == "string" then return v end
    if type(v) ~= "table" then return nil end
    local l = lang or 2
    if l < 1 or l > 3 then l = 2 end
    return v[l] or v[2] or v[1]
end

-- 豆子图标（无外观的天显示）
TetrisSignInConfig.BeanImageKey = "23_ImagePreset_181443626982863"

-- 7 天签到：day=天数；beans=豆子数；reward=外观名(三语) 或 nil；imageKey=外观图 key；kind=类型
TetrisSignInConfig.Days = {
    { day = 1, beans = 100, reward = { "白金女战士头像", "Platinum Female Warrior Avatar", "صورة المحاربة البلاتينية" }, imageKey = "23_ImagePreset_181440998209269", kind = "avatar" },
    { day = 2, beans = 200, reward = nil, imageKey = nil, kind = "none" },
    { day = 3, beans = 0,   reward = { "冰雪极光背景", "Aurora Ice Background", "خلفية الشفق القطبي" }, imageKey = "23_ImagePreset_181444279304951", kind = "background" },
    { day = 4, beans = 200, reward = nil, imageKey = nil, kind = "none" },
    { day = 5, beans = 0,   reward = { "冰块方块皮肤", "Ice Block Skin", "جلد المكعب الجليدي" }, imageKey = "23_ImagePreset_181441763502926", kind = "block" },
    { day = 6, beans = 200, reward = nil, imageKey = nil, kind = "none" },
    { day = 7, beans = 300, reward = { "冰雪配套框", "Snow Frame Set", "إطار ثلجي" }, imageKey = "23_ImagePreset_181441860365904", kind = "frame" },
}

return TetrisSignInConfig
