-- TetrisProgressConfig：成长界面（成就/等级）纯数据模块
-- 数据来源：doc/俄罗斯方块_奖励与商店配置表.xlsx 的「成就配置」「等级经验」「资源分配」sheet；
-- 奖励 imageKey 复用 EnvLua/Server/Economy/SkinConfig.lua 的 Items（同一份真相来源）。
-- 本期只做展示：成就完成状态/经验进度不接存档，界面按配置写死条目与门槛。
-- 文本字段均为三语表 {zh, en, ar}（1=中文 2=英文 3=阿文），用 TetrisProgressConfig.Text(v, lang) 取。
-- 纯数据模块，无引擎 API 依赖，Client / Server 均可 require。
local TetrisProgressConfig = {}

-- 三语取值：字符串直接返回；表按 lang 取，缺语言回退英文
function TetrisProgressConfig.Text(v, lang)
    if type(v) == "string" then return v end
    if type(v) ~= "table" then return nil end
    local l = lang or 2
    if l < 1 or l > 3 then l = 2 end
    return v[l] or v[2] or v[1]
end

-- 成就 11 项：成就配置 sheet 顺序；condition=达成条件；reward=外观奖励；imageKey=奖励图 key
TetrisProgressConfig.Achievements = {
    { name = { "初露锋芒", "First Blood", "أول ظهور" },
      condition = { "首次赢得1场有效PVP", "Win your 1st valid PVP match", "الفوز بأول مباراة صالحة" },
      reward = { "绯红骑士头像", "Crimson Knight Avatar", "صورة الفارس القاني" },
      imageKey = "23_ImagePreset_181444273549598" },
    { name = { "方块常客", "Block Regular", "معتاد المكعبات" },
      condition = { "累计完成20场有效PVP", "Complete 20 valid PVP matches", "إكمال 20 مباراة صالحة" },
      reward = { "冒险工程师头像", "Adventure Engineer Avatar", "صورة مهندس المغامرة" },
      imageKey = "23_ImagePreset_181443152097162" },
    { name = { "连胜新星", "Rising Streak", "نجم الانتصارات المتتالية" },
      condition = { "连续赢得3场PVP", "Win 3 PVP matches in a row", "الفوز بـ3 مباريات متتالية" },
      reward = { "蓝衣贵族战士头像", "Blue Noble Warrior Avatar", "صورة المحارب النبيل الأزرق" },
      imageKey = "23_ImagePreset_181443139916016" },
    { name = { "势不可挡", "Unstoppable", "لا يُقهر" },
      condition = { "连续赢得5场PVP", "Win 5 PVP matches in a row", "الفوز بـ5 مباريات متتالية" },
      reward = { "赤瞳暗王头像", "Red-Eyed Dark King Avatar", "صورة الملك الداكن ذو العيون الحمراء" },
      imageKey = "23_ImagePreset_181443850662624" },
    { name = { "十连霸主", "Ten-Win Dominator", "سيد الانتصارات العشرة" },
      condition = { "连续赢得10场PVP", "Win 10 PVP matches in a row", "الفوز بـ10 مباريات متتالية" },
      reward = { "埃及金字塔背景", "Egyptian Pyramid Background", "خلفية الهرم المصري" },
      imageKey = "23_ImagePreset_181442359562973" },
    { name = { "第一桶金", "First Fortune", "أول ثروة" },
      condition = { "累计赢得对手投入的豆子达到1000", "Win 1,000 beans from opponents", "ربح 1000 حبة من الخصوم" },
      reward = { "珠宝商人头像", "Jeweler Avatar", "صورة تاجر المجوهرات" },
      imageKey = "23_ImagePreset_181443841685069" },
    { name = { "徒手高手", "Barehand Master", "خبير اليدين" },
      condition = { "全场未成功释放主动技能并获胜", "Win without using an active skill", "الفوز دون استخدام مهارة نشطة" },
      reward = { "祖母绿游侠头像", "Emerald Ranger Avatar", "صورة الحارس الزمردي" },
      imageKey = "23_ImagePreset_181444359491332" },
    { name = { "四消达人", "Tetris Master", "خبير المسح الرباعي" },
      condition = { "单场至少3次四行消除并获胜", "Clear 4 lines 3 times in one match and win", "مسح 4 صفوف 3 مرات في مباراة والفوز" },
      reward = { "紫冠女法师头像", "Purple-Crowned Mage Avatar", "صورة الساحرة ذات التاج البنفسجي" },
      imageKey = "23_ImagePreset_181443941165436" },
    { name = { "初试身手", "First Steps", "الخطوات الأولى" },
      condition = { "累计完成5场有效PVP", "Complete 5 valid PVP matches", "إكمال 5 مباريات صالحة" },
      reward = { "青巾旅人头像", "Blue-Scarf Traveler Avatar", "صورة المسافر ذو الوشاح الأزرق" },
      imageKey = "23_ImagePreset_181441976784455" },
    { name = { "稳扎稳打", "Steady Progress", "تقدم ثابت" },
      condition = { "累计完成50场有效PVP", "Complete 50 valid PVP matches", "إكمال 50 مباراة صالحة" },
      reward = { "绿兜帽游侠头像", "Green-Hood Ranger Avatar", "صورة الحارس ذو القلنسوة الخضراء" },
      imageKey = "23_ImagePreset_181443907182649" },
    { name = { "百战镀金", "Gilded Veteran", "قديم مذهّب" },
      condition = { "累计赢得30场有效PVP", "Win 30 valid PVP matches", "الفوز بـ30 مباراة صالحة" },
      reward = { "黄金配套框", "Gold Frame Set", "إطار ذهبي" },
      imageKey = "23_ImagePreset_181442105985476" },
}

-- 等级 10 项：level=等级、total=累计经验门槛、need=本级所需经验、reward=奖励（三语）、imageKey=奖励图
TetrisProgressConfig.Levels = {
    { level = 1,  total = 0,    need = 0,   reward = { "默认外观", "Default Look", "المظهر الافتراضي" },                 imageKey = "23_ImagePreset_181442811470122" },  -- head_0：默认头像
    { level = 2,  total = 100,  need = 100, reward = { "翡翠弓箭手头像", "Emerald Archer Avatar", "صورة الرامي الزمردي" }, imageKey = "23_ImagePreset_181442808150795" },
    { level = 3,  total = 250,  need = 150, reward = { "蓝巾剑士头像", "Blue-Scarf Swordsman Avatar", "صورة المقاتل ذو الوشاح الأزرق" }, imageKey = "23_ImagePreset_181440980410653" },
    { level = 4,  total = 450,  need = 200, reward = { "罗马斗兽场背景", "Roman Colosseum Background", "خلفية الكولوسيوم الروماني" }, imageKey = "23_ImagePreset_181442818938122" },
    { level = 5,  total = 700,  need = 250, reward = { "花冠少女头像", "Flower-Crowned Girl Avatar", "صورة الفتاة ذات إكليل الزهور" }, imageKey = "23_ImagePreset_181441517311736" },
    { level = 6,  total = 1000, need = 300, reward = { "豪爽勇士头像", "Heroic Warrior Avatar", "صورة المحارب الشجاع" }, imageKey = "23_ImagePreset_181442847540177" },
    { level = 7,  total = 1400, need = 400, reward = { "蓝围巾骑士头像", "Blue-Scarf Knight Avatar", "صورة الفارس ذو الوشاح الأزرق" }, imageKey = "23_ImagePreset_181441958246627" },
    { level = 8,  total = 1900, need = 500, reward = { "金属方块皮肤", "Metal Block Skin", "جلد المكعب المعدني" }, imageKey = "23_ImagePreset_181443640316119" },
    { level = 9,  total = 2500, need = 600, reward = { "白金女战士头像", "Platinum Female Warrior Avatar", "صورة المحاربة البلاتينية" }, imageKey = "23_ImagePreset_181440998209269" },
    { level = 10, total = 3200, need = 700, reward = { "军事配套框", "Military Frame Set", "إطار عسكري" }, imageKey = "23_ImagePreset_181444018317251" },
}

-- 每页显示项数（左右按钮翻页）
TetrisProgressConfig.PageSize = { Achievement = 3, Level = 4 }

return TetrisProgressConfig
