-- 奖励与皮肤配置（签到 / 成就 / 升级 / 欢乐豆直解锁；无商店系统）
-- 四类皮肤：2D背景 / 方块皮肤 / 配套框 / 头像，共 47 件。
-- 口径：以「资源分配」与「数值总览」为准；「签到奖励」表第 1 天写的是"白金女战士头像"，
--       与「资源分配」（银发花冠长者头像）及「等级经验」（白金女战士头像=Lv9）冲突，本表按资源分配取。
-- 默认外观（Lv1）不是具名头像，未计入；道具块 9~12 与垃圾块 8 也不属于 7 种常规方块皮肤。
-- imageKey：头像 id 14~37 已按「资源分配」表头像顺序绑定用户提供的 24 个 ImagePreset key；
--           id 38~40 及其他类型未分配图片键。key 须先在 WOW Editor 注册 + update preset，
--           使 AssetRef.lua / ImagePreset.lua 含该键，否则 AssetRef[imageKey] 为 nil。禁止写裸数字 ID。
-- 纯数据模块，无引擎 API 依赖，Server / Client 均可 require。

local SkinConfig = {}

local T = {
    BACKGROUND = "2D背景",
    BLOCK     = "方块皮肤",
    FRAME     = "配套框",
    AVATAR    = "头像",
}
local S = {
    SIGN_IN     = "签到",
    ACHIEVEMENT = "成就",
    LEVEL       = "等级",
    BEANS       = "欢乐豆",
}

SkinConfig.Type = T
SkinConfig.Source = S
SkinConfig.TypeOrder = { T.BACKGROUND, T.BLOCK, T.FRAME, T.AVATAR }
SkinConfig.SourceOrder = { S.SIGN_IN, S.ACHIEVEMENT, S.LEVEL, S.BEANS }

-- 成就达成条件，键与下方 Items 的 achievement 字段对应
SkinConfig.AchievementConditions = {
    ["初露锋芒"] = "首次赢得1场有效PVP",
    ["方块常客"] = "累计完成20场有效PVP",
    ["连胜新星"] = "连续赢得3场PVP",
    ["势不可挡"] = "连续赢得5场PVP",
    ["三战成名"] = "累计完成3场有效PVP",
    ["第一桶金"] = "累计赢得对手投入的豆子达到1000（累计赢豆1000）",
    ["徒手高手"] = "全场未成功释放主动技能并获胜（不释放技能获胜）",
    ["四消达人"] = "单场至少3次四行消除并获胜（单场3次四消）",
    ["初试身手"] = "累计完成5场有效PVP",
    ["稳扎稳打"] = "累计完成50场有效PVP",
    ["百战镀金"] = "累计赢得30场有效PVP",
}

-- id：稳定编号 1~47；day / level：0 表示不适用；achievement："" 表示不适用；
-- price：欢乐豆直解锁价格，签到/成就/升级项为 0；condition：表格「获取条件」原文；
-- desc：表格「制作与使用说明」；pieceCount：该套皮肤包含的图片张数。
-- imageKey：头像与 2D背景的静态图 key；2D背景共 11 件，已按顺序绑定 10 张，地中海露台背景待补。
-- boardImageKey / boardIndex：配套框对应棋盘图的 key 与档位序号（0=默认 1=银 2=冰 3=金 4=军事 5=赛博），
--                              完整索引表见 SkinConfig.BoardImageKeys；默认档无配套框条目，仅存在于索引表。
-- dressImageKey：方块皮肤【仅装扮界面展示】用的整图 key，与局内渲染无关；
--                局内 Hold/Next 图标走 TetrisConfig.PieceImages，3D 方块走 ColorModelIDs，勿混用。
SkinConfig.Items = {
    { id=1,  name="冰雪极光背景",     type=T.BACKGROUND, source=S.SIGN_IN,     day=3, level=0,  achievement="",       price=0,    condition="累计第3天",       desc="静态背景", imageKey="23_ImagePreset_181444279304951", pieceCount=1 },
    { id=2,  name="埃及金字塔背景",   type=T.BACKGROUND, source=S.ACHIEVEMENT, day=0, level=0,  achievement="三战成名", price=0,    condition="三战成名",       desc="静态背景", imageKey="23_ImagePreset_181442359562973", pieceCount=1 },
    { id=3,  name="罗马斗兽场背景",   type=T.BACKGROUND, source=S.LEVEL,       day=0, level=4,  achievement="",       price=0,    condition="Lv4",            desc="静态背景", imageKey="23_ImagePreset_181442818938122", pieceCount=1 },
    { id=4,  name="巴黎铁塔背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=600,  condition="巴黎铁塔背景",   desc="静态背景", imageKey="23_ImagePreset_181441476065260", pieceCount=1 },
    { id=5,  name="宇宙星空背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=800,  condition="宇宙星空背景",   desc="静态背景", imageKey="23_ImagePreset_181444113027090", pieceCount=1 },
    { id=6,  name="冰块方块皮肤",     type=T.BLOCK,      source=S.SIGN_IN,     day=5, level=0,  achievement="",       price=0,    condition="累计第5天",       desc="7种常规方块各1张，按对应形状使用", dressImageKey="23_ImagePreset_181441763502926", pieceCount=7 },
    { id=7,  name="金属方块皮肤",     type=T.BLOCK,      source=S.LEVEL,       day=0, level=8,  achievement="",       price=0,    condition="Lv8",            desc="7种常规方块各1张，按对应形状使用", dressImageKey="23_ImagePreset_181443640316119", pieceCount=7 },
    { id=8,  name="珠光方块皮肤",     type=T.BLOCK,      source=S.BEANS,        day=0, level=0,  achievement="",       price=1100, condition="珠光方块皮肤",   desc="7种常规方块各1张，按对应形状使用", dressImageKey="23_ImagePreset_181443815780823", pieceCount=7 },
    { id=9,  name="冰雪配套框",       type=T.FRAME,      source=S.SIGN_IN,     day=7, level=0,  achievement="",       price=0,    condition="累计第7天",       desc="大框、小框、人物信息框共3张", boardIndex=2, boardImageKey="23_ImagePreset_181441860365904", pieceCount=3 },
    { id=10, name="黄金配套框",       type=T.FRAME,      source=S.ACHIEVEMENT, day=0, level=0,  achievement="百战镀金", price=0,    condition="百战镀金",       desc="大框、小框、人物信息框共3张", boardIndex=3, boardImageKey="23_ImagePreset_181442105985476", pieceCount=3 },
    { id=11, name="军事配套框",       type=T.FRAME,      source=S.LEVEL,       day=0, level=10, achievement="",       price=0,    condition="Lv10",           desc="大框、小框、人物信息框共3张", boardIndex=4, boardImageKey="23_ImagePreset_181444018317251", pieceCount=3 },
    { id=12, name="白银配套框",       type=T.FRAME,      source=S.BEANS,        day=0, level=0,  achievement="",       price=1500, condition="白银配套框",     desc="大框、小框、人物信息框共3张", boardIndex=1, boardImageKey="23_ImagePreset_181441329211970", pieceCount=3 },
    { id=13, name="赛博朋克配套框",   type=T.FRAME,      source=S.BEANS,        day=0, level=0,  achievement="",       price=2000, condition="赛博朋克配套框", desc="大框、小框、人物信息框共3张", boardIndex=5, boardImageKey="23_ImagePreset_181443966253779", pieceCount=3 },
    { id=14, name="银发花冠长者头像", type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=400,  condition="银发花冠长者头像", desc="头像图片按名称对应", imageKey="23_ImagePreset_181442811470122", pieceCount=1 },
    { id=15, name="祖母绿游侠头像",   type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="徒手高手", price=0,    condition="徒手高手",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181444359491332", pieceCount=1 },
    { id=16, name="绯红骑士头像",     type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="初露锋芒", price=0,    condition="初露锋芒",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181444273549598", pieceCount=1 },
    { id=17, name="冒险工程师头像",   type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="方块常客", price=0,    condition="方块常客",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443152097162", pieceCount=1 },
    { id=18, name="赤瞳暗王头像",     type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="势不可挡", price=0,    condition="势不可挡",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443850662624", pieceCount=1 },
    { id=19, name="翡翠弓箭手头像",   type=T.AVATAR,     source=S.LEVEL,       day=0, level=2,  achievement="",       price=0,    condition="Lv2",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181442808150795", pieceCount=1 },
    { id=20, name="豪爽勇士头像",     type=T.AVATAR,     source=S.LEVEL,       day=0, level=6,  achievement="",       price=0,    condition="Lv6",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181442847540177", pieceCount=1 },
    { id=21, name="护目镜探险家头像", type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=200,  condition="护目镜探险家头像", desc="头像图片按名称对应", imageKey="23_ImagePreset_181442633017061", pieceCount=1 },
    { id=22, name="红巾女盗头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=300,  condition="红巾女盗头像",   desc="头像图片按名称对应", imageKey="23_ImagePreset_181441590796816", pieceCount=1 },
    { id=23, name="暗影女爵头像",     type=T.AVATAR,     source=S.LEVEL,       day=0, level=9,  achievement="",       price=0,    condition="Lv9",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181443097179217", pieceCount=1 },
    { id=24, name="花冠少女头像",     type=T.AVATAR,     source=S.LEVEL,       day=0, level=5,  achievement="",       price=0,    condition="Lv5",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181441517311736", pieceCount=1 },
    { id=25, name="白金女战士头像",   type=T.AVATAR,     source=S.SIGN_IN,     day=1, level=0,  achievement="",       price=0,    condition="累计第1天",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181440998209269", pieceCount=1 },
    { id=26, name="蓝衣贵族战士头像", type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="连胜新星", price=0,    condition="连胜新星",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443139916016", pieceCount=1 },
    { id=27, name="珠宝商人头像",     type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="第一桶金", price=0,    condition="第一桶金",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443841685069", pieceCount=1 },
    { id=28, name="紫冠女法师头像",   type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="四消达人", price=0,    condition="四消达人",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443941165436", pieceCount=1 },
    { id=29, name="蓝巾剑士头像",     type=T.AVATAR,     source=S.LEVEL,       day=0, level=3,  achievement="",       price=0,    condition="Lv3",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181440980410653", pieceCount=1 },
    { id=30, name="蓝围巾骑士头像",   type=T.AVATAR,     source=S.LEVEL,       day=0, level=7,  achievement="",       price=0,    condition="Lv7",            desc="头像图片按名称对应", imageKey="23_ImagePreset_181441958246627", pieceCount=1 },
    { id=31, name="银发女爵头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=400,  condition="银发女爵头像",   desc="头像图片按名称对应", imageKey="23_ImagePreset_181444278435832", pieceCount=1 },
    { id=32, name="青巾旅人头像",     type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="初试身手", price=0,    condition="初试身手",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181441976784455", pieceCount=1 },
    { id=33, name="绿兜帽游侠头像",   type=T.AVATAR,     source=S.ACHIEVEMENT, day=0, level=0,  achievement="稳扎稳打", price=0,    condition="稳扎稳打",       desc="头像图片按名称对应", imageKey="23_ImagePreset_181443907182649", pieceCount=1 },
    { id=34, name="暗紫贵公子头像",   type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=300,  condition="暗紫贵公子头像", desc="角色头像", imageKey="23_ImagePreset_181444325144105", pieceCount=1 },
    { id=35, name="红袍斗士头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=200,  condition="红袍斗士头像",   desc="角色头像", imageKey="23_ImagePreset_181444675294355", pieceCount=1 },
    { id=36, name="银发长者头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=200,  condition="银发长者头像",   desc="角色头像", imageKey="23_ImagePreset_181444702944081", pieceCount=1 },
    { id=37, name="红缎双马尾头像",   type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=300,  condition="红缎双马尾头像", desc="角色头像", imageKey="23_ImagePreset_181443130061981", pieceCount=1 },
    { id=38, name="金甲剑客头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=400,  condition="金甲剑客头像",   desc="角色头像", pieceCount=1 },
    { id=39, name="紫袍领主头像",     type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=300,  condition="紫袍领主头像",   desc="角色头像", pieceCount=1 },
    { id=40, name="皇家紫骑士头像",   type=T.AVATAR,     source=S.BEANS,        day=0, level=0,  achievement="",       price=400,  condition="皇家紫骑士头像", desc="角色头像", pieceCount=1 },
    { id=41, name="伦敦河岸背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=800,  condition="伦敦河岸背景",   desc="静态背景", imageKey="23_ImagePreset_181441486236062", pieceCount=1 },
    { id=42, name="黄昏草原背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=600,  condition="黄昏草原背景",   desc="静态背景", imageKey="23_ImagePreset_181443765781413", pieceCount=1 },
    { id=43, name="落日海岸背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=600,  condition="落日海岸背景",   desc="静态背景", imageKey="23_ImagePreset_181442570722005", pieceCount=1 },
    { id=44, name="暮色海桥背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=600,  condition="暮色海桥背景",   desc="静态背景", imageKey="23_ImagePreset_181442805359318", pieceCount=1 },
    { id=45, name="巴黎河畔背景",     type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=800,  condition="巴黎河畔背景",   desc="静态背景", imageKey="23_ImagePreset_181440987487105", pieceCount=1 },
    { id=46, name="地中海露台背景",   type=T.BACKGROUND, source=S.BEANS,        day=0, level=0,  achievement="",       price=800,  condition="地中海露台背景", desc="静态背景", pieceCount=1 },
    { id=47, name="果冻方块皮肤",     type=T.BLOCK,      source=S.BEANS,        day=0, level=0,  achievement="",       price=1000, condition="果冻方块皮肤",   desc="7种常规方块整套兑换", dressImageKey="23_ImagePreset_181441740887019", pieceCount=7 },
}

-- 表格「数值总览」给出的商店全部购买费用（豆）
SkinConfig.ShopTotalCost = 14600

-- 方块皮肤装扮界面：默认皮肤（Lv1 默认外观）展示图 key；
-- 首张需先注册 + update preset，否则 AssetRef[该 key] 为 nil。
SkinConfig.DefaultBlockSkinDressImageKey = "23_ImagePreset_181440923628549"
-- 背景/头像默认外观（Lv1 不是具名头像/背景，原本没有专用图）；
-- 这里复用活动工程已注册的资源作装扮界面示意图，等注册专用默认图后替换即可。
SkinConfig.DefaultBackgroundDressImageKey = "23_ImagePreset_181441388672421"  -- Normal 背景图
SkinConfig.DefaultAvatarDressImageKey     = "23_ImagePreset_181442811470122"  -- head_0：默认头像

-- 装扮界面头像展示顺序：head_0 已由 DefaultAvatarDressImageKey 作为默认项，不再重复列出。
-- 其余按活动工程 ImagePreset 的 head_N 编号升序；head_18 当前不存在，故 17 后直接到 19。
-- 仅影响装扮界面排列；item.id / 名字 / 获取条件 / 局内头像映射都不变。
SkinConfig.AvatarHeadOrder = {
    15, 25, 31, 32, 33, 34, 35, 36, 37,  -- head_1 ~ head_9
    16, 17, 18, 19, 20, 21, 22, 23,       -- head_10 ~ head_17
    24, 26, 27, 28, 29, 30,               -- head_19 ~ head_24
}

-- 棋盘图按档位序号索引（0=默认 1=银 2=冰 3=金 4=军事 5=赛博）；
-- 需注册 + update preset 后 AssetRef[SkinConfig.BoardImageKeys[i]] 才可用。
SkinConfig.BoardImageKeys = {
    [0] = "23_ImagePreset_181444682155459",  -- 默认
    [1] = "23_ImagePreset_181441329211970",  -- 银（白银配套框 id=12）
    [2] = "23_ImagePreset_181441860365904",  -- 冰（冰雪配套框 id=9）
    [3] = "23_ImagePreset_181442105985476",  -- 金（黄金配套框 id=10）
    [4] = "23_ImagePreset_181444018317251",  -- 军事（军事配套框 id=11）
    [5] = "23_ImagePreset_181443966253779",  -- 赛博（赛博朋克配套框 id=13）
}

-- 按 id / 类型 / 获取途径建立索引，避免调用方重复遍历
SkinConfig.TypeItems = {}
SkinConfig.SourceItems = {}
SkinConfig.CountByType = {}
SkinConfig.CountBySource = {}
for _, typeKey in ipairs(SkinConfig.TypeOrder) do
    SkinConfig.TypeItems[typeKey] = {}
    SkinConfig.CountByType[typeKey] = 0
end
for _, sourceKey in ipairs(SkinConfig.SourceOrder) do
    SkinConfig.SourceItems[sourceKey] = {}
    SkinConfig.CountBySource[sourceKey] = 0
end
for _, item in ipairs(SkinConfig.Items) do
    SkinConfig.TypeItems[item.type][item.id] = item
    SkinConfig.SourceItems[item.source][item.id] = item
    SkinConfig.CountByType[item.type] = SkinConfig.CountByType[item.type] + 1
    SkinConfig.CountBySource[item.source] = SkinConfig.CountBySource[item.source] + 1
end
SkinConfig.Total = #SkinConfig.Items

function SkinConfig.Get(id)
    return SkinConfig.Items[id]
end

return SkinConfig
