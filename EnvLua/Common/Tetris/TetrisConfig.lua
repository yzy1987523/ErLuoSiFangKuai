-- 俄罗斯方块配置：盘面尺寸、方块定义、手感参数、渲染映射。
-- 纯数据，不依赖引擎 API。
local TetrisConfig = {}

-- ===================== 盘面 =====================
TetrisConfig.Board = {
    Cols = 10,   -- 宽（列）；9×20=180，上下两区各 90，低于单资源 ≈100 上限
    Rows = 20,   -- 高（行）
    -- 网格坐标约定：row 1 = 最顶行，row Rows = 最底行；col 1 = 最左列
}

-- ===================== 消行节奏 =====================
-- 即将消除的行：其方块在锁定的当帧直接归还对象池（立即消失）；
-- 其余需要下落的块延迟 ClearDelay 秒后，再按现存 parent-shift 方式整体下移。
TetrisConfig.Clear = {
    -- ===== [特效客户端化·2026-11-20 时序模型] =====
    -- 正确流程：方块消失瞬间 = 特效起播；特效完整播完 = 立刻坍塌（两盘一致）。
    -- 特效时长即坍塌等待时长，ClientGame / TetrisAIDriver / ClearFxClient 三处共用，严格对齐。
    EffectDuration = 0.5,       -- 普通消行特效时长（秒）
    -- 【普通消行坍塌停留旋钮】特效播完后额外空等多久才坍塌（秒）。默认 0.25。
    -- 调大 = 满行/消除结果停留更久、坍塌更慢；调 0 = 特效播完立刻坍塌（旧行为）。只影响普通消行，爆炸不受影响。
    NormalCollapseHold = 0.1,
    BlastEffectDuration = 1.0,  -- 爆炸横条 / 竖版光束特效时长（秒）
    -- 【爆炸坍塌提前补偿】秒。实跑 After 定时器触发比设定晚约 0.2s，坍塌视觉偏慢；
    -- 爆炸坍塌等待 = BlastEffectDuration - BlastCollapseLead，使坍塌与特效结束对齐。默认 0.2，按需调。
    BlastCollapseLead = 0.12,
    -- 【已弃用】ResumeDelay / PreClearDelay / BlastAfterFxDelay：特效改客户端当帧播后，
    -- 坍塌等待直接=特效时长，不再叠加 RPC 补偿/提前量/播完再等。保留字段仅为兼容旧回退分支。
    ResumeDelay = 0.3,
    PreClearDelay = 0.5,
    BlastAfterFxDelay = 0.4,
    ClearDelay = 1,    -- 单位：秒（旧字段，保留兼容）。消除→下落→出块 的总窗口。
    LockFlashDelay = 0.15,  -- 【落地→爆炸提速旋钮】单位：秒。满行亮起后延迟多久触发爆炸(doClear)。
    -- 原实现要等下一个重力 tick(0.8s)才消行，手感拖沓；设为 0.15 后落地→爆炸约 0.15s。
    -- 0 或负数 = 关闭提前触发，退回等重力 tick 的旧行为。只影响真人盘，AI 盘不受影响。
    -- 【正常消行】资源 + 尺寸 + 位置（与下方「爆炸消行」是两套独立配置，互不影响）。
    EffectPresetKey = "13_EffectPreset_3617487677",  -- 正常消行（横版、按行）特效资源 Key（AssetRef，需在 VSCode 插件注册并执行 update preset）。
    -- 特效尺寸（缩放倍数）。FVector，各分量默认 1.0 = 原始大小；
    -- 例 {X=2,Y=2,Z=2} 放大到 2 倍，{X=0.5,Y=0.5,Z=0.5} 缩小一半。
    -- 由 SceneEffectAPI.SetSceneEffectScale 在创建后应用（CreateSceneEffect 无缩放参数）。
    -- x：高度，y：长度
    EffectScale = { X = 7.2, Y = 7.2, Z = 7.2 },
    -- 【客户端普通消行条朝向加成，度】新 ActorPreset(1877399573) 需设 yaw=boardYaw+本值才正对相机。
    -- 默认 180（与爆炸横条 BlastRowYawFlip180 一致：两条都是横条铺满整行、大概率同源需同样翻转）；
    -- 若实跑条朝反/看不见，改 0；尺寸不对再调上面 EffectScale。
    EffectRowYawAdd = 180,
    -- 【客户端普通消行条锚点】"end"=锚 col=1 盘面端点（默认，端点轴心条必须这样，否则整条偏出盘看不见）；
    -- "center"=旧盘心锚点（旧 SceneEffect 3617487677 的中心轴心行为，回退对比用）。
    EffectRowAnchorMode = "end",
    -- 水平偏移（米）：沿盘面本地右向量 right，正 = 玩家右手侧，负 = 左手侧，0 = 盘面水平中心。
    -- 标量直接乘 right，效果与盘面偏航无关；双盘各自沿自身 right 平移，保持一致。
    EffectSideOffsetM = 6,
    -- 位置的竖直微调（单位：米）：仅 Z 生效，正值沿世界 +Z 抬高、负值下移；X/Y 已废弃不读取。
    EffectPositionOffset = { X = 0.0, Y = 0.0, Z = 0.0 },

    -- 【爆炸消行】满行内含爆破块时，该行改用「原来的」横版特效，id / 尺寸 / 位置全部保持换特效前的原样。
    -- 与上方正常消行分开设置：改这里的 Scale / Offset 不会影响 3617487677，反之亦然。
    BlastRowEffectPresetKey = "13_EffectPreset_100032",
    BlastRowEffectScale = { X = 7.0, Y = 1.5, Z = 1.0 },  -- 换特效前的 EffectScale 原值（8f72054 之前）
    -- 【2026-11-19 修正】原值 {X=0,Y=-5.25,Z=0} 走旧投影算法（along=off.X*right.X+off.Y*right.Y），
    -- 但两个盘的 right 方向相反（seat0≈(0,-1)、seat1≈(0,+1)），投影后世界偏移都朝 -Y，
    -- 玩家视角变成"一个偏左一个偏右"，且真人 seat 每局互换 → 横版爆炸特效位置每次都不一样。
    -- 现改用下面的标量 SideOffsetM 定位（沿各盘自身 right 平移），X/Y 不再参与；仅 Z 作竖直微调。
    BlastRowEffectPositionOffset = { X = 0.0, Y = 0.0, Z = 0.0 },
    -- 【生效的定位方式】数字 = 沿盘面本地 right 平移 N 米（正=玩家右手侧，负=左手侧，0=盘心）。
    -- 双盘各自沿自身 right，视觉一致。注意：资源 100032 的视觉中心与正常行 3617487677 不同，
    -- 不能直接照搬正常行的 side=1（实跑偏右不少）；0 = 盘心，如需微调再按视觉左右改正负。
    BlastRowEffectSideOffsetM = -1,
    -- 【爆炸横条朝向】条长轴=资源本地 Y。横版必须 Yaw=boardYaw+180 才能贴盘面 right 铺满整行，
    -- 否则条朝 right 反向铺出盘外（锚左端往左射）。true=+180（正确）；false=上一版反向行为（对比用）。
    -- 代码读 cl.BlastRowYawFlip180，nil 时也按 true 处理。
    BlastRowYawFlip180 = true,
    -- 两种横版特效共用 EffectDuration / 朝向 / 行中心；下方 BlastEffectPresetKey 的竖版光束
    --（按列锚定盘底、带 -90° 旋转）是另一套表现，会与爆炸行横版特效同时播放。
    -- 爆破道具竖版消除特效：道具爆破改为一整列消除，在该列「最下方块」处由下往上播放竖版光束。
    BlastEffectPresetKey = "13_EffectPreset_100032",  -- 竖版特效资源 Key；nil = 复用上面的 EffectPresetKey（若有专用竖向 VFX，填其 Key 并将 BlastEffectRot 设为 0）
    BlastEffectScale = { X = 7, Y = 2.5, Z = 1.0 },  -- 竖版缩放（绝对倍数，1.0=原始大小）：X=水平宽度，Y=竖直长度，Z=深度厚度；按需微调，代码不限制尺寸。
    BlastEffectRot = { X = -90.0, Y = 0.0, Z = 0.0 },    -- 将横版特效立为竖版的额外旋转(Pitch=-90 朝上)；yaw 自动叠 boardYaw 正对玩家
    BlastEffectOffset = { X = 0.0, Y = 0.0, Z = 0.0 },    -- 位置微调（米）

    -- ===== [特效客户端化 2026-11-20] 消行/爆炸特效改客户端本地播 =====
    -- SceneEffectAPI 是 ServerOnly，客户端播不了；改走 CreativeGameAPI.CreateActor 生成
    -- "粒子组件已设 AutoActivate 的 ActorPreset"（与 GarbageEffect 同款，见 GarbageFxClient）。
    -- clearFx 事件由服务端权威消行时广播（P5_VersusEvent），各客户端各自生成 Actor，双方各自可见。
    FxSpawnSide = "Client",  -- "Client"=客户端本地播（当前）；"Server"=回退老 SceneEffectAPI（对比用）
    -- ActorPresetKey（用户已给；须在 WOW Editor 注册 + update preset，AssetRef 才有键，否则 ClearFxClient 打一次 WARN 跳过）：
    --   普通消行横条 = 46_ActorPreset_1877399573；爆炸横条 = 46_ActorPreset_719361273。
    --   竖版光束 = 爆炸资源旋转生成（Pitch=-90 立起 + boardYaw），故与爆炸横条同 key，用 BlastEffectRot/Scale 区分。
    FxActorPresetKey = "46_ActorPreset_1064057379",              -- 普通消行横条 ActorPreset
    BlastRowFxActorPresetKey = "46_ActorPreset_719361273",       -- 爆炸横条 ActorPreset
    BlastColumnFxActorPresetKey = "46_ActorPreset_719361273",    -- 竖版光束：爆炸资源旋转生成，同 key

    -- ===== [临时诊断开关·已关闭] 曾用于验证资源能否渲染，测完已改回 nil =====
    -- 设为数字=普通消行特效强制放到盘心正前方 N 米；nil=正常盘面定位。爆炸横条/竖版光束始终不受影响。
    FxDebugSpawnInFrontM = nil,
}

-- ===================== 给对手扔垃圾时的拖尾飞行特效 =====================
-- 触发：flushOutgoingGarbage() 真的把垃圾行写入对手 pendingGarbage 时（单人/无对手不播）。
-- 轨迹：起点 = 被消除行区域「最左侧列中心 + 竖直居中」（多行取行区间中点，只播一个）；
--       终点 = 对手盘面几何中心（对端 renderer.boardCenter）。
-- 实现：可见表现仍是 SceneEffect 特效（不用 3D Actor 当投掷物）；位移靠「附着到隐形载体 Actor」实现。
--       SetSceneEffectPosition 对一次性世界粒子实跑无效（DIAG: setOk=true 但原地不动），
--       官方另有 CreateSceneEffectOnActor：特效挂到载体上，逐帧 K2_TeleportTo 传送载体即可带动特效。
--       载体是无可见组件的 EmptyActor；AttachToActor=false 可退回纯 SetSceneEffectPosition。
-- 单位：CreateSceneEffect / SetSceneEffectPosition 用米；K2_TeleportTo 用厘米（代码里 cmVec ×100）。
-- 与 Clear 里的消行特效完全独立：独立资源 / 时长 / 缩放 / 偏移，改这里不影响消行表现。
TetrisConfig.GarbageEffect = {
    Enabled = true,
    -- 拖尾粒子；须在 WOW Editor 注册 + update preset 后 AssetRef 才有该键，未注册时打印一次警告并跳过。
    PresetKey = "13_EffectPreset_1193030723",
    -- [Actor版特效·2026-11-19] 用 EffectActor 替代 SceneEffect 两段式：粒子组件 effect_throw_1 已在编辑器设 AutoActivate，
    -- Actor 一生成粒子自动播；服务端 CreateActor（会复制到客户端，全员可见）+ 逐帧传送实现真正连续飞行。
    -- UseActorEffect=true 走 Actor 版；资源缺失或 CreateActor 失败时自动回退旧 SceneEffect 两段式。
    -- SpawnSide="Client"=每个客户端本地生成（GarbageFxClient，双端各自可见）；"Server"=服务端统一播（全员一份）。
    SpawnSide = "Client",
    UseActorEffect = false,                        -- 客户端模式：服务端不再播，彻底避免双份叠加
    ActorPresetKey = "46_ActorPreset_778521937",  -- EffectActor_Throw（已注册 AssetRef）
    ActorScale = { X = 2, Y = 2, Z = 2 },          -- CreateActor 生成缩放（1.0=预设原始大小，拖尾尺寸在编辑器调组件）
    ActorRotationBiasDeg = 0,                      -- 在"朝向飞行方向 yaw"基础上叠加的偏移，微调拖尾朝向
    AttachToActor = true,                             -- true = 特效附着隐形载体，由载体传送实现真位移
    CarrierActorPresetKey = "46_ActorPreset_1585104836",  -- 隐形根 EmptyActor（已注册，无可见几何）
    PoolSize = 2,                                     -- 载体预热数量；双方共用一份池
    Duration = 1.6,                                    -- 特效总时长（秒），需 >= TravelDuration（含飞行到位后停留）
    TravelDuration = 1.2,                              -- 起点 → 终点的飞行时长（秒）：0.6→1.2 放慢，约 13m/s
    TravelStep = 0.03,                                 -- 补间间隔（秒），越小轨迹越平滑
    Scale = { X = 3, Y = 3, Z = 3 },                  -- SetSceneEffectScale 绝对倍数（1.0 = 原始大小）
    SideOffsetM = -3.0,                                 -- 起点：沿"该盘外侧"外移 N 米（自动按盘面位置定向，避开 3D 大框侧面）
    TargetSideOffsetM = -3.0,                           -- 终点：沿"该盘外侧"外移 N 米（与起点同理，避开 3D 大框侧面）
    DistanceFrontM = -0.5,                              -- 起点：沿 boardForward 的前置距离（米）
    HeightOffsetM = 0,                                 -- 起点：世界 +Z 微调（米）
    TargetHeightOffsetM = 0,                           -- 终点：对手盘底行再沿世界 +Z 微调（米）
    TargetRow = nil,                                   -- 终点行（1基，顶=1）；nil = 最下一行(Board.Rows)
    TargetCol = 1,                                     -- 终点边缘所在的列（1基）：1=最左列边缘，Cols=最右列边缘
    HideLocM = { X = 0, Y = 0, Z = -200 },             -- 载体归还后的停放位置（米），无可见几何
}

-- ===================== 初始预填版面（已迁移） =====================
-- 旧的全局 TetrisConfig.InitialLayout 已废弃：现在只有【单人 AI 模式】按所选难度预填，
-- 3 个配置位置在下方 TetrisConfig.AI.DifficultyLevels.Easy/Normal/Hard.InitialLayout。
-- 双人对战永远不预填（空盘开局）。保留此空壳仅为兼容旧代码读取，Board 不再读它。
TetrisConfig.InitialLayout = { Enabled = false, AutoClearOnStart = false }

-- ===================== 方块（四格骨牌） =====================
-- 7 种标准 Tetromino，spawn 形态用 0/1 矩阵表示（1 = 占位）。
-- 旋转态由矩阵旋转自动生成，O 型旋转后形态不变。
TetrisConfig.PieceType = {
    I = 1, O = 2, T = 3, J = 4, L = 5, S = 6, Z = 7,
    -- 道具方块（单格）：格值 9/10/11，注意避开垃圾块格值 8
    ITEM_BLAST = 9,   -- 爆破块：消除时清除以本格为中心的 5×5 区域
    ITEM_SHIFT = 10,  -- 位移块：消除时所有行整体右移 1 列
    ITEM_CHARGE = 11, -- 充能块：消除时立即 +1 power
    ITEM_STONE = 12,  -- 落石块：消除时对对手触发「落石」状态（其下次方块锁定后生成随机列垃圾块下落）
}

TetrisConfig.Pieces = {
    [TetrisConfig.PieceType.I] = {
        name = "I",
        shape = {
            { 0, 0, 0, 0 },
            { 1, 1, 1, 1 },
            { 0, 0, 0, 0 },
            { 0, 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.O] = {
        name = "O",
        -- 4×4 框，2×2 块居中（行/列 2~3）。旋转对 4×4 框中心对称，故旋转不变形（SRS O 行为）。
        -- 与 I 同用 4×4 框：二者都「绕 4×4 框中心转」，其余 5 种绕 3×3 框中心格转。
        shape = {
            { 0, 0, 0, 0 },
            { 0, 1, 1, 0 },
            { 0, 1, 1, 0 },
            { 0, 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.T] = {
        name = "T",
        shape = {
            { 0, 1, 0 },
            { 1, 1, 1 },
            { 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.J] = {
        name = "J",
        shape = {
            { 1, 0, 0 },
            { 1, 1, 1 },
            { 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.L] = {
        name = "L",
        shape = {
            { 0, 0, 1 },
            { 1, 1, 1 },
            { 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.S] = {
        name = "S",
        shape = {
            { 0, 1, 1 },
            { 1, 1, 0 },
            { 0, 0, 0 },
        },
    },
    [TetrisConfig.PieceType.Z] = {
        name = "Z",
        shape = {
            { 1, 1, 0 },
            { 0, 1, 1 },
            { 0, 0, 0 },
        },
    },
    -- 道具方块：1×1 单格（形状即一个占位）。3 种仅在「能力」上不同，外观靠 Next/Hold 图标与 3D 浮空图区分。
    [TetrisConfig.PieceType.ITEM_BLAST] = { name = "BLAST", shape = { { 1 } } },
    [TetrisConfig.PieceType.ITEM_SHIFT] = { name = "SHIFT", shape = { { 1 } } },
    [TetrisConfig.PieceType.ITEM_CHARGE] = { name = "CHARGE", shape = { { 1 } } },
    [TetrisConfig.PieceType.ITEM_STONE]  = { name = "STONE",  shape = { { 1 } } },  -- 落石块：道具方块（单格）
}

-- ===================== 道具方块（单格 + 3 种道具） =====================
-- 道具方块：按「自上次道具落地以来落下的普通方块数(sinceItem)」决定概率（见下方 ItemWarmup/ItemStartProb/ItemIncPerPiece/ItemMaxProb）：
--   前 ItemWarmup 个普通方块必为普通（道具不出现）；之后道具概率 = ItemStartProb + (sinceItem-ItemWarmup)*ItemIncPerPiece（封顶 ItemMaxProb）；
--   一个道具真正落地后 sinceItem 清零，重新走 Warmup。具体道具类型仍由独立小洗牌袋(Types)均匀分配、不连续重复。
-- 三种道具（格值见 PieceType.ITEM_*，避开垃圾块 8）：
--   9  = 爆破块：消除含本格的方块时，清除本格所在的【一整列】（跳过本应整体消除的满行），并在该列最下方块处播放竖版消除特效
--   10 = 位移块：消除含本格的方块时，所有行整体向右平移 1 列（每行从最右格起右移 1，目标格被占/越界则跳过）
--   11 = 充能块：消除含本格的方块时，立即额外获得 1 个 power（技能能量）
TetrisConfig.Item = {
    Debug = false,                     -- 调试：打印 2D 图片解析 / 3D 组件生成与定位日志（上线前改 false）
    DebugFirstItem = true,            -- 【调试】true = 本局第一个方块强制为 FirstItemType（便于单独测试某一种道具效果）
    FirstItemType = 9,                 -- 【调试】DebugFirstItem 开启时，首块强制的道具类型（与 PieceType.ITEM_* 对应，默认 9=爆破）
    -- 道具概率（基于「落地方块数」，替代旧的概率/大袋方案）：
    ItemWarmup = 10,                  -- 前 N 个普通方块必为普通（道具不出现）
    ItemStartProb = 0.5,              -- 第 N+1 个起，道具起始概率（0.5 = 50%）
    ItemIncPerPiece = 0.1,            -- 每多落 1 个普通方块，道具概率 +10%（封顶见下）
    ItemMaxProb = 1.0,                -- 道具概率上限（1.0 = 100%，此后必出道具；改小可保留不确定性）
    Types = { 9, 10, 11, 12 },         -- 与 PieceType.ITEM_* 对应（含落石 12）
    TypeMin = 9,                        -- 道具类别下界：格值 >= TypeMin 即视为道具（与类型无关、可无限扩充）

    -- （道具出块改由上方 ItemWarmup/ItemStartProb/ItemIncPerPiece/ItemMaxProb 控制；旧的 BigBag / Prob 方案已废弃）
    BlockModelKey = "50_CreativeAsset_115324270",  -- 道具方块本体：灰色 1×1 立方（复用垃圾块灰模 ColorModelIDs[8]）
    BlastRadius = 2,                    -- 【已废弃】爆破改为消除一整列，不再按半径；保留字段仅供参考

    -- 3D 浮空图标：活动道具方块上方挂一个 3D UI 图片控件显示对应道具图。
    -- 图片与 2D Next/Hold 共用 TetrisConfig.PieceImages[9/10/11]（单一图源，不要在此重复定义）。
    -- 待编辑器提供：① 带 WidgetComponent 的 Actor 预设（PresetKey）；② Widget 内图片组件名（ImageChildName）。
    Widget3D = {
        Enabled = true,                -- 资源就绪后改为 true 才生成浮空图标
        PresetKey = "46_ActorPreset_1822956872",   -- 带 WidgetComponent 的 Actor 预设
        ImageChildName = "icon",          -- Widget 内图片组件名（运行时按道具切换图）
        LiftM = 0.0,                             -- 垂直偏移（米，正=抬高 / 负=压低）；默认 0 = 与方块同高。想上下调位置就改这个
        FrontOffsetM = 0.51,                       -- 沿「盘面正前方（朝玩家）」的偏移距离（米）；= -boardForward * FrontOffsetM。想前后调位置就改这个
        PoolSize = 24,                           -- 3D 图标池上限（道具同存数量，正常对局难超；超限的道具格不显示图标）
        PrewarmCount = 2,                        -- 开局预创建 N 个 UI 池条目（异步生成），消除首次出现道具时 1~2 帧空窗，使下落中道具块立即显示图标
    },
}

-- 道具消除后释放能力时的音效（按 PieceType 对应）：爆破/位移/充能/落石。
-- 键为 SoundPreset 资源标识，经 AssetRef 解析为句柄后由 TetrisGame:PlayItemSound 播放；资源未注册则跳过。
TetrisConfig.ItemSounds = {
    [9]  = "19_SoundPreset_181439257054372",  -- 爆破块消除→爆破能力音效
    [10] = "19_SoundPreset_181438153456570",  -- 位移块消除→位移能力音效
    [11] = "19_SoundPreset_181438477818720",  -- 充能块消除→充能能力音效
    [12] = "19_SoundPreset_181437270571482",  -- 落石块消除→落石能力音效
}

-- 判断格值是否为「道具块」：单一类别，格值 >= Item.TypeMin 即道具（灰色块 + 3D 图，与类型无关、可无限扩充）。
-- 垃圾块 = 8 已 < TypeMin，普通方块 1..7 也更小的范围，故不会误判。
TetrisConfig.IsItemType = function(v)
    if type(v) == "table" then return v.item ~= nil end   -- 格子结构 {color,item}
    return type(v) == "number" and v >= (TetrisConfig.Item.TypeMin or 9)   -- 方块类别号(active.type)
end

-- ===================== 旋转（数据层与渲染层共享的唯一真相） =====================
-- 统一两侧旋转规则：旋转用矩阵 CW 旋转（TetrisBoard.rotateMatrixCW），
-- 渲染层用「轴心 + 偏移旋转(rotateOffset)」复现同一旋转，二者数学等价（已验证任意 n 下等价）。
-- 旋转轴心（SRS 约定）：
--   I / O  → 4×4 框中心 = (2.5, 2.5)（框内 1-based 坐标，即两格之间）
--   T/S/Z/J/L → 3×3 框中心格 = (2, 2)（即中间那格）
-- 数据层 rotateMatrixCW 对 3×3 固定中心格、对 4×4 固定框中心，天然符合上述轴心；
-- 渲染层 piecePivot 显式取此轴心，确保两侧永不漂移。
TetrisConfig.Rotation = {
    -- 旋转框尺寸（格）：I/O 4×4，其余 3×3
    Box = { [1] = 4, [2] = 4, [3] = 3, [4] = 3, [5] = 3, [6] = 3, [7] = 3, [9] = 1, [10] = 1, [11] = 1 },
    -- 旋转轴心（框内 1-based 坐标 r=行, c=列）
    Pivot = {
        [1] = { r = 2.5, c = 2.5 }, [2] = { r = 2.5, c = 2.5 },
        [3] = { r = 2, c = 2 },     [4] = { r = 2, c = 2 },
        [5] = { r = 2, c = 2 },     [6] = { r = 2, c = 2 },
        [7] = { r = 2, c = 2 },
        [9] = { r = 1, c = 1 },     [10] = { r = 1, c = 1 },
        [11] = { r = 1, c = 1 },
    },
    -- SRS 踢墙偏移表。键为 (from, to) 旋转态（0..3 = rot-1）；偏移 (x, y)，y 向上为正。
    -- 数据层棋盘 y 向下为正，应用时 newY = y - ky。
    -- 3×3 方块（T/S/Z/J/L）共用 JLSTZ 表；I 用专属 4×4 表；O 旋转不变形，只试 (0,0)。
    JLSTZ = {
        [0] = { [1] = { {0,0},{-1,0},{-1,1},{0,-2},{-1,-2} } },
        [1] = { [0] = { {0,0},{ 1,0},{ 1,-1},{0,2},{ 1,2} },
                [2] = { {0,0},{ 1,0},{ 1,-1},{0,2},{ 1,2} } },
        [2] = { [1] = { {0,0},{-1,0},{-1,1},{0,-2},{-1,-2} },
                [3] = { {0,0},{ 1,0},{ 1,1},{0,-2},{ 1,-2} } },
        [3] = { [2] = { {0,0},{-1,0},{-1,-1},{0,2},{-1,2} },
                [0] = { {0,0},{-1,0},{-1,-1},{0,2},{-1,2} } },
    },
    I = {
        [0] = { [1] = { {0,0},{-2,0},{ 1,0},{-2,-1},{ 1,2} } },
        [1] = { [0] = { {0,0},{ 2,0},{-1,0},{ 2,1},{-1,-2} },
                [2] = { {0,0},{-1,0},{ 2,0},{-1, 2},{ 2,-1} } },
        [2] = { [1] = { {0,0},{ 1,0},{-2,0},{ 1,-2},{-2, 1} },
                [3] = { {0,0},{ 2,0},{-1,0},{ 2, 1},{-1,-2} } },
        [3] = { [2] = { {0,0},{-2,0},{ 1,0},{-2,-1},{ 1, 2} },
                [0] = { {0,0},{ 1,0},{-2,0},{ 1,-2},{-2, 1} } },
    },
}

-- ===================== 手感 / 节奏 =====================
TetrisConfig.Timing = {
    -- 重力下落间隔（秒），随等级提升而缩短；索引 = 等级，超出取最后一个
    -- GravityIntervalByLevel = { 0.80, 0.72, 0.63, 0.55, 0.51, 0.48, 0.43, 0.42, 0.37, 0.33, 0.30, 0.28, 0.27, 0.26, 0.25 },
    GravityIntervalByLevel = { 0.80},
    SoftDropInterval = 0.05,  -- 软降时的下落间隔（秒）
    LockDelay = 0.25,         -- 触底后的锁定延迟（秒）：方块落到底不立刻锁定，给玩家滑动/转身窗口
    LockResetLimit = 15,       -- 落地后「移动/旋转重置」延迟的最大次数（超过后不再重置，防止无限拖延）
    LinesPerLevel = 10,       -- 每消除多少行升 1 级
    MaxLevel = 15,
    FallingStoneInterval = 0.25,  -- 落石状态中垃圾块下落间隔（秒/格），单独配置；默认 0.25
}

-- ===================== 计分 =====================
TetrisConfig.Score = {
    -- 只有「消行」计分；锁定 / 软降 / 硬降不再加分（加分唯一入口见 TetrisBoard:clearLines）。
    -- 本次消行得分 = LineClear[本次消行数] * level + ComboBonus * combo。
    -- combo：连续两次落块都触发消行才 +1；任一次落块没消行即清零（见 clearLines / lockPiece）。
    LineClear = { 100, 300, 500, 800 },  -- 1/2/3/4 行基础分（乘以等级）
    ComboBonus = 50,                      -- 每级 combo 的固定加分（不乘 level），combo 2 时 +100
}

-- ===================== 消行得分数字 + 连击评价（3D Actor UI，双方共用对象池） =====================
-- 每次消行显示 2 个 Actor：分数 +XX（下方）与评价文字（上方，晚 0.2s 出现），各显示 1.7s。
-- 消行时在「被消行的右侧、多行竖直居中」显示 1 个 +XX；多行只显示本次消行的总分。
-- PresetKey 须在 WOW Editor 注册带 WidgetComponent 的 ActorPreset，子级文本控件命名为 score，
-- 再执行 update preset 让 AssetRef 生成该键；未注册时只警告一次并静默跳过，不影响消行流程。
-- 防闪字：Actor 创建与回收时都把 score 文本置空，且只有文本写进所有玩家 UMG 后才显示。
TetrisConfig.ScorePopup = {
    Enabled = true,
    SpawnSide = "Client",                -- [2026-11-29 验证开关·文档] 实际以 ScorePopupClient.SPAWN_SIDE 与 GameState.POPUP_SPAWN_SIDE 两个硬开关为准（防配置未同步导致双端重复生成）
    PresetKey = "46_ActorPreset_1269798043",  -- 已在活动工程 AssetRef 注册（2026-11-29 核实）
    ChildName = "score",                  -- 3D 挂件内子级文本控件名（编辑器内命名）
    PoolSize = 2,                         -- 初始预热 2 个；双方共用同一份池（池满仍可新建）
    Duration = 1.7,                       -- 显示时长（秒），到点归还
    TickInterval = 0.05,                 -- 异步 spawn / UMG 延迟就绪的补摆补写间隔（秒）
    TextReadyTimeout = 0.4,              -- 超过此时长强制重写一次文本（绕过缓存）；未写进全部 UMG 前仍不显示
    -- 位置（米）：盘心 + right*(半宽 + SideOffsetM)；竖直取被消行区域中心。
    SideOffsetM = 2.2,                   -- 超出盘面右边缘的额外距离（沿盘面 right，正=玩家右手侧）
    DistanceFrontM = 0.51,                -- [2026-11-29] 沿 boardForward 往前 0.51m（原 -0.51=往后退，被盘面挡住；与 Server 配置一致）
    HeightOffsetM = 0,                   -- 世界 +Z 微调
    -- 弹出数字尺寸：按【本次弹出的分数】线性映射，100 分 → 5，400 分及以上 → 8，中间等比。
    ScaleMin = 5,                         -- 分数 <= ScoreForScaleMin 时的缩放
    ScaleMax = 8,                         -- 分数 >= ScoreForScaleMax 时的缩放
    ScoreForScaleMin = 100,               -- 消 1 行 = 100 分
    ScoreForScaleMax = 400,               -- 400 分及以上封顶
    Scale = { X = 5, Y = 5, Z = 5 },     -- CreateActor 创建时的基准缩放；显示时由 SetActorScale3D 按分数覆盖
    -- [Q弹动效] easeOutBack：尺寸 0→峰值≈1.1×→回落到 1.0×；显示后启动，逐帧 SetActorScale3D
    PopAnimDuration = 0.45,              -- 动画总时长（秒）；0→1.1× 约在前 60%，之后回落到 1.0×
    PopAnimInterval = 0.025,             -- 每步间隔（秒）；越小越丝滑（0.025≈40fps）
    -- [ComboSprite 2026-11-29] 消行行数对应图片 3D Sprite（盘面左侧，与飘字对称；复用上面 SideOffsetM/DistanceFrontM/PopAnim*）
    SpritePresetKey = "46_ActorPreset_238138533",  -- 带 WidgetComponent 的 ActorPreset，子图片控件名 pic
    SpriteChildName = "pic",             -- WidgetComponent 内图片子控件名
    SpriteScale = 8,                  -- Sprite Actor 最终缩放（Q弹动画的终点）；2026-11-29 由 5 放大 2.5 倍
    RotationBiasByIndex = { [1] = 0, [2] = 0 },  -- 双盘朝向额外偏航（度）
    Format = "+%d",                      -- 文本格式：+XX

    -- ===== 连击评价（第 2 个 Actor）：沿用同一 ActorPreset / 同一 score 文本控件，只改文字与颜色 =====
    RatingEnabled = true,
    RatingDelay = 0.2,                    -- 分数先显示这么久，再显示评价文字（秒）
    RatingDuration = 1.7,                 -- 评价 Actor 自身显示时长（秒）；分数用上面的 Duration
    RatingHeightOffsetM = 3.0,            -- 评价 Actor 在分数 Actor 上方的世界 +Z 偏移（米）
    RatingScale = 5,                      -- 评价 Actor 缩放（分数 Actor 按分数在 5~8 间变化）
    RatingWords = { "Good", "Great", "Amazing", "Unbelievable" },  -- combo 1 / 2 / 3 / 4+ 依次
    RatingColors = {                      -- SetTextColor 的 {X=R,Y=G,Z=B}，各分量 0~1
        { X = 0.20, Y = 0.55, Z = 1.00 },  -- Good 蓝
        { X = 0.20, Y = 0.90, Z = 0.30 },  -- Great 绿
        { X = 0.70, Y = 0.30, Z = 1.00 },  -- Amazing 紫
        { X = 1.00, Y = 0.85, Z = 0.10 },  -- Unbelievable 黄（combo >= 4）
    },
    DefaultColor = { X = 1.0, Y = 1.0, Z = 1.0 },  -- 分数文本 / 清空时复位用的白色
}

-- ===================== 渲染层映射（3D 世界） =====================
-- 单位：米。CreateActor 使用米制；Class API（如 K2_TeleportTo）使用厘米，切勿混用。
TetrisConfig.Render = {
    -- 3D 方块预设：编辑器注册后由 AssetRef 解析（须执行 update preset 生成 AssetRef.lua）
    BlockAssetRefKey = "44_CreativeAsset_3400003",
    -- 下区（底 10 行）方块预设：单资源动态实例上限约 100，底 10 行用第二个资源分摊，避免创建失败
    BlockAssetRefKeyBottom = "44_CreativeAsset_3400006",
    -- Actor 模式（CreateActor）使用的预设键：CreateActor 需要 ActorPreset 类型，
    -- 不能用动态实例的 CreativeAsset 键（如 44_CreativeAsset_*）。Actor 模式无实例上限，单预设即可覆盖全盘。
    BlockActorPresetKey = "46_ActorPreset_2074770",
    
    -- 备用方块模型（圆角方块积木）
    BlockModelID = "2205202",
    -- 边框（左/右/下三侧外框）资源：与方块同模型，用【动态实例】生成（InstanceAPI.CreateInstance），
    -- 因此必须是 CreativeAsset（44_CreativeAsset_*），不能传 ActorPreset。
    BorderAssetRefKey = "44_CreativeAsset_3400003",
    -- 外边框（立方体方框）总开关：true=生成左/右/下三侧外框；false=不生成（纯盘面，无立方体方框）
    BorderEnabled = false,

    BlockScale = 1,        -- 方块模型缩放，按模型实际尺寸调整

    -- 兜底隐藏方式：ToggleInstanceVisible 对部分动态实例无效时开启，
    -- 改为把不需要显示的格子缩放设为 0（需先确认 SetInstanceScale 对实例有效）。
    UseScaleToHide = false,

    -- 显隐语义翻转开关（保留作逃生舱；现有证据表明并非语义问题）
    InvertVisible = false,

    -- 强制 Actor 模式：用 CreativeGameAPI.CreateActor 造真实 Actor，绕过动态实例
    --（InstanceAPI.CreateInstance）≈100 的池上限。实测 CreateActor 可生成 200+ 个对象。
    ForceActorMode = true,

    -- 整体方块模式：活动方块用「1 个隐藏根 Actor + 4 个挂在其上的子方块」组成整体，
    -- 位移/旋转只传送根（1 次调用），落地后根归位、棋盘单元方块接管显示，消行时单元方块消失。
    -- 棋盘静态层（已落定方块）仅在锁定/消行时全量同步，平时零流量，是消除逐格延迟的关键。
    UseWholePiece = true,
    -- 旋转方向符号：对齐数据层 rotateMatrixCW（默认 +1）。之前为修正“看背面导致镜像”误改成 -1，
    -- 现已将渲染层绕竖直轴转 180° 看到正面，本符号必须恢复 +1 才能与数据层一致。
    PieceSpinSign = 1,

    -- 整体方块（统一运动）实现优先级：方案3(附着子Actor) > 方案2(组件,已证不可用) > 方案1(4 Actor)。
    --
    -- 方案3（当前启用）：1 个隐形根 Actor(EmptyActor) + 4 个方块子 Actor 附着在根上。
    --   移动/下落/旋转只传送「根 Actor」一次 → 4 子 Actor 随根原子跟随。
    --   关键：子 Actor 是真实 Actor，其「附着关系」会被复制（不同于方案2 的组件 transform 不复制），
    --   因此客户端也能看到 4 格同步移动/旋转，彻底消除错位与 4 倍流量。
    --   旋转通过对「根 Actor」设绕 Y(Pitch) 轴 (rot-1)*90° 实现；子 Actor 相对偏移在构建时按 rot=1 烘焙，随根转动。
    --   前置（编辑器注册 + update preset 进入 AssetRef）：
    --     1) PieceRootPresetKey   —— 隐形根(EmptyActor) 46_ActorPreset_1670711180，必须有；
    --     2) PieceChildPresetKey  —— 方块子 Actor（复用盘面方块预设 46_ActorPreset_2074770），必须有。
    UseWholePieceAttach = true,
    PieceQueueSize = 7,        -- 方块队列预生成深度（轻量队列封装用；默认 7 覆盖全部形状）
    -- 方案2（已证不可用，关闭）：本引擎不复制运行时 AddComponent 子组件的 transform，客户端全叠原点。
    UseWholePieceV2 = false,

    PieceRootPresetKey = "46_ActorPreset_1585104836", -- 隐形根（EmptyActor）
    PieceChildPresetKey = "46_ActorPreset_2074770",   -- 方块子 Actor（与盘面同模型，已注册）
    PieceComponentPresetKey = "47_ComponentPreset_5", -- StaticMeshComponent（方案2 用，已弃用）
    PieceMeshAssetKey = "44_CreativeAsset_3400003",  -- 立方体（方案2 用，已弃用）

    -- 开局预览：初始化时 7 种方块已全部建好，此开关让它们先摆在盘面前方排成一排，
    -- 暂停下落 PreviewSeconds 秒供肉眼核对形状，再正式开始下落。仅整体模式(方案3)有效。
    PreviewBeforeStart = true,
    PreviewSeconds = 3,
    -- 开局展示区（7 种方块停车场）布局参数。每块棋盘在自身盘面上方并排摆出 7 种方块（双方共 14 个）。
    -- 偏移全部在此控制；单位：HeightCells / GapCells 为「格」（格距 = CellSize + CellGap），NormalOffsetM 为「米」。
    Showcase = {
        HeightCells = 13,    -- 盘面上方多少格（沿世界 Z 抬高）
        GapCells = 4,        -- 相邻方块间隔多少格（沿盘面 right 居中展开 7 列）
        NormalOffsetM = 5, -- 沿盘面显示法线(由 boardRight 推导，含 BoardFlipAxis180 翻转)偏移米；
                             --   正 = 朝玩家方向弹出盘面、负 = 贴回盘面（仅改 X/Y，不影响高度）
    },
    -- 消行动画：把会下落的方块临时挂到 parent-shift 根整体下移，移完拆父还原为独立 Actor。
    -- 关闭则消行退化为逐格传送（更安全但流量大、可能出现逐格延迟）。
    UseParentShiftOnClear = true,

    -- 下一个方块预览：游戏进行中(有方块正在下落时)在盘面一侧显示 nextQueue[1]。
    -- 为此再预建一套 7 种整体实例作预览专用(与活动方块的 7 个互不干扰)，
    -- 连同活动 7 个 + Hold 7 个共 21 个 = 每型 3 个(活动/下一/暂存)，即使三者同型(7-bag 跨袋边界可能出现)也能同屏渲染。
    EnableNextPreview = false,
    NextPreviewSide = "right",  -- "left" = 盘面左侧(旧行为)；"right" = 盘面右侧
    NextPreviewLeftCells = 0,   -- 预览区与盘面之间的间距格数（沿预览所在侧的“外移”方向）；0 表示自动 = Cols + 3
    -- 预览方块位置偏移量（单位：格，沿盘面轴向）：
    --   right = 沿预览所在侧的“外移”方向额外外移(+) / 内移(-)的格数（与 NextPreviewLeftCells 同向）；
    --   z     = 竖直方向偏移格数（+ 抬高 / - 降低）。用于微调预览的确切落点。
    NextPreviewOffset = { right = 0, z = 0 },

    -- Hold 暂存方块：固定在盘面左侧显示 board.holdType（无暂存时隐藏全部）。
    -- 同样预建一套 7 种整体实例作 Hold 专用(与活动/下一预览都不冲突)，带来总数 21 个。
    EnableHoldPreview = false,
    HoldPreviewSide = "left",   -- 固定左侧
    HoldPreviewGapCells = 0,    -- 与盘面间距格数（沿“外移”方向）；0 = 自动 = Cols + 3
    -- Hold 方块位置偏移量（单位：格，沿盘面轴向，语义同 NextPreviewOffset）：
    --   right = 沿“外移”方向额外格数；z = 竖直偏移格数。
    HoldPreviewOffset = { right = -9, z = 0 },

    -- 实例创建后需若干帧才真正 spawn，过早下发显隐会被静默丢弃。
    -- SettleFrames：开局前 N 次刷新强制全量下发显隐（忽略脏检查），确保每格都被成功设置。
    -- SettleInterval：稳定期每次刷新的间隔（秒）。
    SettleFrames = 8,
    SettleInterval = 0.1,
    -- 在此之前持续尝试解析底层 Actor，超过后放弃，避免每帧无谓开销
    ActorResolveFrames = 12,
    CellSize = 1.0,          -- 单个格子边长（米）
    CellGap = 0.02,          -- 格子间隙（米），避免模型互相穿插
    -- 盘面左上角在世界中的锚点（米）；BoardOrigin.Z 为顶行高度，向下递减
    BoardOrigin = { X = 0.0, Y = 0.0, Z = 10.0 },

    -- 是否把盘面锚定到本地玩家附近。开启后忽略 BoardOrigin，改用
    -- 玩家坐标 + AnchorOffset，避免在空旷的世界原点找不到盘面。
    AnchorToPlayer = false,  -- 已弃用：盘面仅以 SceneObjects.SpawnPointKey 定位，不再锚定玩家
    -- 相对玩家的偏移（米，世界轴向，与角色朝向无关）：
    -- X 正 = 东 / Y 正 = 北 / Z 正 = 上。棋盘是平行于 XZ 的竖直面。
    AnchorOffset = { X = 0.0, Y = 8.0, Z = 21.0 },  -- 抬高锚点：盘面总高 ≈(20-1)*1.02≈19.4m，须保证底行在地面之上（Z=12 时底行没入地下，约 7 行看不见）

    -- 每种方块（子方块）对应的「彩色模型」AssetRef Key（网格资源，形如 "44_CreativeAsset_*" / "50_CreativeAsset_*"）。
    -- 引擎无运行时改材质接口，颜色必须烘焙进模型；渲染层用 SetStaticMesh 把单元方块换成对应彩色网格。
    -- 数值 1..7 对应 TetrisConfig.PieceType（I/O/T/J/L/S/Z），8 = 垃圾块（灰色）。
    -- 未填 / 未注册（AssetRef 解析为 nil）→ 回退默认单色模型（BlockActorPresetKey / PieceChildPresetKey）。
    -- 用法：把 7 个着色方块模型（与现有盘面方块同规格的立方体）在编辑器注册 → 执行 update preset →
    --       把生成的 7 个 Key 填到下面（替换 PLACEHOLDER_x）。垃圾块单独用灰色模型。当前为占位，待替换真实 Key。
    -- 8 个模型按编号顺序（1=I 2=O 3=T 4=J 5=L 6=S 7=Z 8=垃圾）；各模型已烘焙好对应颜色。
    ColorModelIDs = {
        [1] = "50_CreativeAsset_114280860",        -- I 青色（Cyan）
        [2] = "50_CreativeAsset_114956395",        -- O 黄色（Yellow）
        [3] = "50_CreativeAsset_116336317",        -- T 紫色（Purple）
        [4] = "50_CreativeAsset_119832590",        -- J 蓝色（Blue）
        [5] = "50_CreativeAsset_114505299",        -- L 橙色（Orange）
        [6] = "50_CreativeAsset_115828003",        -- S 绿色（Green）
        [7] = "50_CreativeAsset_110257472",        -- Z 红色（Red）
        [8] = "50_CreativeAsset_115324270",        -- 垃圾块 灰色（Gray）
    },

    -- Ghost（落点预览）专用 8 个彩色立方体模型：1-7 对应 I/O/T/J/L/S/Z，8 = 道具预览。
    -- 未注册（AssetRef 解析 nil）→ 回退 ColorModelIDs，不崩。
    GhostModelIDs = {
        [1] = "50_CreativeAsset_112991521",  -- I
        [2] = "50_CreativeAsset_116681585",  -- O
        [3] = "50_CreativeAsset_114037719",  -- T
        [4] = "50_CreativeAsset_118009607",  -- J
        [5] = "50_CreativeAsset_111556137",  -- L
        [6] = "50_CreativeAsset_118645579",  -- S
        [7] = "50_CreativeAsset_112784729",  -- Z
        [8] = "50_CreativeAsset_112738349",  -- 道具预览
    },

    -- 道具方块本体专用 4 个模型，依次对应 爆破9/位移10/充能11/落石12。
    -- 未注册 → 回退 ColorModelIDs[8]（灰色），不崩。
    ItemModelIDs = {
        [9]  = "50_CreativeAsset_112888628",  -- 爆破
        [10] = "50_CreativeAsset_118017548",  -- 位移
        [11] = "50_CreativeAsset_113028196",  -- 充能
        [12] = "50_CreativeAsset_113126150",  -- 落石
    },

    -- ===== 模型旋转修正（度）：模型导入朝向不标准时，绕对应轴旋转；全 0 = 不转 =====
    -- 结构：{ X = Pitch, Y = Yaw, Z = Roll }，由 FRotator.MakeFromEuler 应用。
    -- 谁用：GhostModelRotation[1..8] 作用于 ghost 模型（键与 GhostModelIDs 对应）；
    --       ItemModelRotation[9..12] 作用于道具本体模型（键与 ItemModelIDs 对应）。
    -- 缺省（未填该项）= 零旋转。你按需填，例如绕 Roll 转 90°：{ X=0, Y=0, Z=90 }。
    GhostModelRotation = {
        -- [1] = { X = 0, Y = 0, Z = 90 },  -- 示例：I ghost 绕 Roll 90°
    },
    ItemModelRotation = {
        -- [9]  = { X = 0, Y = 0, Z = 90 },  -- 示例：爆破绕 Roll 90°
        -- [10] = { X = 0, Y = 180, Z = 0 }, -- 示例：位移绕 Yaw 180°
    },

    -- ===================== 落点预览（Ghost / 落地预览） =====================
    -- 方案A：盘面上 1 个 3D UI Actor（WidgetComponent），UMG 内 1 个图片控件显示「方块整体形状图」；
    -- 下落开始设一次图，之后只靠旋转该 Actor（K2_TeleportTo + makePieceRotator）表达朝向，落点 = hardDrop 目标。
    -- 全部为占位键，替换真实资源后即可生效。
    Ghost = {
        Enabled = true,
        Debug = false,                                  -- true：每 60 帧打印 ghost 状态（actor/控件/落点）便于排查
        ActorPresetKey = "46_ActorPreset_588552338",   -- TODO：替换为盘面上 WidgetComponent Actor 的 AssetRef Key
        ImageChildName = { "fk_preview" },            -- UMG 内图片控件名（需与编辑器一致）
        -- 8 张图（1=I 2=O 3=T 4=J 5=L 6=S 7=Z 8=垃圾）；道具 9/10/11 暂复用第 8 张
        ImageKeys = {
            [1] = "23_ImagePreset_181444770133562",   -- I
            [2] = "23_ImagePreset_181441436225423",   -- O
            [3] = "23_ImagePreset_181443437357787",   -- T
            [4] = "23_ImagePreset_181442727713774",   -- J
            [5] = "23_ImagePreset_181442404463554",   -- L
            [6] = "23_ImagePreset_181442935656754",   -- S
            [7] = "23_ImagePreset_181442033467598",   -- Z
            [8] = "23_ImagePreset_181441211138765",   -- 垃圾
            [9] = "23_ImagePreset_181441211138765",   -- 道具(占位复用垃圾图)
            [10] = "23_ImagePreset_181441211138765",  -- 道具(占位复用垃圾图)
            [11] = "23_ImagePreset_181441211138765",  -- 道具(占位复用垃圾图)
            [12] = "23_ImagePreset_181441211138765",  -- 落石(与 PieceImages[12] 同源)
        },
        Opacity = 1,                              -- 半透明，和实时下落块区分
        ParkLocM = { X = 0, Y = 0, Z = -200 },       -- 无活动块时 Actor 停放位置（图片隐藏，位置不重要）
        Scale = { X = 2.34, Y = 2.34, Z = 2.34 },
        ScaleI = { X = 3.3, Y = 3.3, Z = 3.3 },       -- I 型单独缩放
        ScaleO = { X = 1.75, Y = 1.75, Z = 1.75 },       -- O 型单独缩放（2x2，按图标实际尺寸填）
        ScaleItem = { X = 0.83, Y = 0.83, Z = 0.83 },    -- 道具(9/10/11)单独缩放
        SpinAxis = "X",                                  -- 绕法向内旋转轴：X=Roll=绕本地法向(+X)原地转图（正确轴）；若仍镜像改 "Y"(法向为+Y时)
        SpinSign = -1,                                   -- 面内旋转方向：X 轴下之前的"镜像"实为方向反了，故取反；若仍反改 1
    },
}

-- ===================== 原生 UI（引擎自带 HUD / 屏幕操作按钮） =====================
-- 用 NativeControlAPI 控制，类型枚举见 EnvLua/Core/Define/CommonDefine.lua:668 NativeControlType（1~30）。
TetrisConfig.NativeUI = {
    Enabled = true,        -- 进入游戏即隐藏原生 UI，且不再还原
    -- 需要保留显示的控件类型（填 NativeControlType 数值），空表 = 全隐藏。
    -- 注意：NativeControlType 由编辑器运行时注入，本文件（纯数据）里不便直接引用，需要保留时填数字，
    -- 例：KeepTypes = { 1 } 表示保留小地图。
    KeepTypes = {},
    RetryFrames = 6,       -- 开局重发次数：原生 UI 会在角色生成后被重建，一次下发可能被覆盖
    RetryInterval = 0.5,   -- 重发间隔（秒）
}

-- ===================== 盘面背后 3D UI 挂件（WidgetComponent Actor） =====================
-- 需求：每个盘面（双盘各一）的「背后」各生成 1 个带 WidgetComponent 的 Actor，用于显示 3D UI。
-- 定位完全复用盘面基底（盘面背后方向）：
--   挂件位置 = 盘心 + 视线前向(装置→盘面, 即 boardForward) * DistanceBehindM（盘面背后若干米）；
--   旋转复用盘面偏航 self.rot（与盘面同向，使 3D UI 正面朝向玩家）。
-- 必须在 AssetRef 注册该 ActorPreset 并执行 update preset（GenerateAssetRef.lua 才会生成键）。
TetrisConfig.BehindBoardWidget = {
    Enabled = true,                                   -- 是否生成盘面背后 3D UI 挂件
    SpawnMode = "Client",                             -- 生成端：客户端生成 Actor + 本地灌对手分数/小框皮肤；服务端跳过
    PresetKey = "46_ActorPreset_1273493010",           -- 带 WidgetComponent 的 Actor 预设键（AssetRef）
    DistanceBehindM = 0.51,                               -- 盘心沿视线方向再向后推的距离（盘面背后，调此值）
    Scale = { X = 7.52, Y = 7.52, Z = 7.52 },                   -- 整体缩放（影响 WidgetComponent 的世界尺寸）
    SideOffsetM = 0,                                   -- 沿盘面右向量 right 的左右偏移（正=玩家右手侧）
    HeightOffsetM = 0,                                 -- 沿世界 +Z 的额外抬高（与盘心高度叠加）
    -- 每个棋盘的额外偏置旋转（绕竖直/Yaw 轴，单位°）：按棋盘 index 区分，让挂件呈对称倾斜。
    -- 1号 +45°、2号 −45°；未列出的棋盘不额外偏置（0°）。
    -- 测试时用-45，正式用-180
    RotationBiasByIndex = { [1] = -180, [2] = 180 },
    -- 挂件 Actor 上「对方分数」文本组件：运行时从 Actor 实例按 组件名/类名 直接获取（不依赖 UUID）。
    -- 两个挂件各生成一个，组件就在各自 Actor 下，按实例获取天然互不干扰（盘1挂件显盘2分、盘2挂件显盘1分）。
    -- 候选名与候选类都会尝试，第一个拿到且有 SetText/SetTextContent 方法的即用；按需增删以匹配编辑器命名。
    OpponentScoreTextCompName = { "ScoreText", "Text", "OpponentScore", "Score", "TextComp", "Label" },
    OpponentScoreTextCompClass = { "TextComponent", "TextRenderComponent", "WoWTextComponent", "WidgetComponent" },
    -- 当文本组件是 WidgetComponent 内部的 UMG 子控件时填这里：UMG 内文本控件的名字（编辑器里给该文本控件命的名）。
    OpponentScoreTextChildName = { "ui_enemyscore", "ScoreText", "Text", "OpponentScore", "Score", "Label" },
}

-- ===================== 盘面前方 3D 大框（用户所述“3D大框”，替代双方 2D 的 Hold/Next 显示） =====================
-- 与 BehindBoardWidget 相对：延法线方向相反——位于「盘面前方（朝玩家一侧）」，即 盘心 - boardForward * DistanceFrontM。
-- 每个盘面（双盘各一）各生成一个带 WidgetComponent 的 Actor，其 UMG 内含 Hold / Next 两个图片控件；
-- 运行时按 HoldImageChildName / NextImageChildName 在 UMG 内定位图片控件并注入 PieceImages 图片（与 2D Hold/Next 同源）。
-- 显示道具图片（类型 >= Item.TypeMin，即 PieceImages[9/10/11]）时颜色强制为白色；普通方块按 PieceTint 染色。
TetrisConfig.BigFrame3D = {
    Enabled = true,                                       -- 默认关闭；填入下方 PresetKey 并置 true 后生效（替代 2D Hold/Next）
    SpawnMode = "Client",                                 -- 生成端：客户端生成 Actor + 本地灌 Hold/Next/backlight/大框皮肤；服务端跳过
    -- 3D 大框 Actor 预设键（46_ActorPreset_*，带 WidgetComponent 的 UMG，内含 Hold / Next 两个 Image 控件）
    -- 【必填】在编辑器里创建一个带 WidgetComponent 的 ActorPreset，UMG 内放两个 Image 控件，注册后填入其键
    PresetKey = "46_ActorPreset_612940845",
    DistanceFrontM = -0.5,                                  -- 盘心沿 +boardForward（与 BehindBoardWidget 同侧=朝玩家可见侧）的距离；调大以避开 0.6m 处的背后挂件，避免重叠。与 DistanceBehindM 同为 +forward 侧。
    Scale = { X = 2.52, Y = 2.52, Z = 2.52},                    -- 整体缩放（影响 WidgetComponent 的世界尺寸）
    SideOffsetM = 0,                                       -- 沿盘面右向量 right 的左右偏移（正=玩家右手侧）
    HeightOffsetM = -0,                                     -- 沿世界 +Z 的额外抬高
    -- 按棋盘 index 的额外偏置旋转（绕竖直/Yaw 轴，单位°）：双盘对称倾斜。
    -- 必须与可见的「背后挂件(BehindBoardWidget)」用相同偏置，因为玩家始终在盘面同一侧(-forward)看两者，
    -- 两者 WidgetComponent 法线都需指向 -forward（朝玩家）。翻反(180/-180)会让前方大框背面朝玩家→整片不可见。
    RotationBiasByIndex = { [1] = 0, [2] = 0 },
    -- UMG 内图片控件名（编辑器里给 Hold / Next 图片控件命的名）：按顺序匹配第一个有效的。
    -- 你的结构是 ui → front → hold / next，真实控件名是 "hold" / "next"，中间容器为 "front"（FrontContainerName）。
    FrontContainerName = "front",                              -- hold/next 所在的中间容器（ui 下的 front 组），用于按层级定位
    HoldImageChildName = { "hold", "Hold", "HoldImg", "HoldImage", "Image_Hold" },
    NextImageChildName = { "next", "Next", "NextImg", "NextImage", "Image_Next" },
    -- 攻势技能(SK06)高亮：ui 下与 front 同级的 backlight 图片，默认隐藏；点击攻势时显示、攻击结算(方块落地/消行)后隐藏
    BacklightChildName = { "backlight", "Backlight", "BackLight", "Glow" },
}

-- ===================== 消行提示框（3D Actor UI，双方共用 4 个对象池） =====================
-- 消除时按「被消除的每一行」各显示一个刚好框住整行的长条图片（一次最多 4 行 = 俄罗斯方块消行上限）。
-- 生成方式照 BigFrame3D：带 WidgetComponent 的 ActorPreset + AssetRef + CreativeGameAPI.CreateActor（Location 单位米）。
-- 池放在 TetrisRenderer.lua 的模块级 local，require 单例 → 对战双方两个 renderer 共用同一份 PoolSize 个 Actor，
-- 借出的 Actor 摆到哪一盘由借用方 renderer 的 origin/boardYaw 决定。
-- 
--        只需替换 PresetKey（在编辑器注册 + update preset 生成 AssetRef 键），其余逻辑无需改动。
TetrisConfig.ClearRowWidget = {
    Enabled = false,   -- 当前版本关闭 3D 消行框（用户要求）；消行表现靠粒子特效 + Combo图/分数，不画框
    PresetKey = "46_ActorPreset_2125630218",   
    PoolSize = 4,                               -- 池容量 = 单次最多消行数；双方共用（不是每方 4 个）
    -- 沿 +boardForward（朝玩家可见侧）的前置距离，避免被盘面方块挡住；看不见时调符号/大小
    DistanceFrontM = -0.5,
    SideOffsetM = 0,                            -- 沿盘面 right 的左右微调（米）
    HeightOffsetM = 0,                          -- 沿世界 +Z 的上下微调（米）
    -- 覆盖整行宽度：整盘黑底 Scale={X=11,Y=11,Z=23} 对应 10 列 × 20 行，
    -- 故宽度沿用 X=11、Y=11，单行高度 Z = 23/20 ≈ 1.15。
    Scale = { X = 1, Y = 1, Z = 1 },
    RotationBiasByIndex = { [1] = 0, [2] = 0 },
    -- 【消行表现时序】阶段：落地锁定 → 预检满行/爆破块 → 显示框 + 同时播普通消行特效
    --   → 等 PreClearDelay(特效空白帧 0.25s) → 清除方块并播爆炸特效
    --   → 特效播完(EffectDuration 收尾)后隐藏框 → 坍塌。
    -- CreateActor 是异步的：补摆等待门只负责让框显示出来，**不阻塞清除**，
    -- 这样「特效开始 → 0.25s → 清除」严格对齐特效爆点。
    PreClearDelay = 0.25,  -- 普通消行特效的空白帧前摇（秒）：框+特效同时起手，延迟这么久后清除方块
    ReadyFrames = 4,       -- 框至少成功补摆的次数（补摆门每 0.05s 主动补摆一次）
    ReadyWarmup = 0.25,    -- 框最短预热/补摆持续秒数，覆盖 CreateActor 异步 spawn
    ReadyTimeout = 1.0,    -- 补摆门最长持续秒数（超时只停补摆，不影响清除）
    -- 此字段保留兼容、已不生效（显示时长由消除流程状态机决定）。
    Duration = nil,
}

-- ===================== 盘面背面黑底背板（BoardBackdrop3D） =====================
-- 与 BigFrame3D 同构，但位于「盘面背面（远离玩家一侧）」= 盘心 - boardForward * DistanceBehindM，
-- 用作盘面/方块的实心黑底背景，避免被环境透视。每个盘面（双盘各一）各生成一个带 WidgetComponent 的 Actor，
-- 其 UMG 为纯黑填充（不需要 Hold/Next/backlight 子控件）。生成/重定位复用 BigFrame3D 同款逻辑。
-- 资源键(PresetKey)占位为 nil 时本模块自动跳过，不会创建/报错。
TetrisConfig.BoardBackdrop3D = {
    Enabled = true,                                       -- 是否生成盘面背面黑底背板
    SpawnMode = "Server",                                 -- 生成端："Server"=服务端生成（当前）/ "Client"=后期客户端生成
    -- 黑底背板 Actor 预设键（46_ActorPreset_*，带 WidgetComponent 的 UMG，UMG 内填纯黑底色/图片）。
    -- 【占位】在编辑器里创建带 WidgetComponent 的 ActorPreset（UMG 放一个黑色 Image/底色），注册后填入其键；nil 时自动跳过。
    PresetKey = "46_ActorPreset_1434872060",
    DistanceBehindM = -0.5,                                 -- 盘心沿 -boardForward（盘面背面、远离玩家）的距离；调大让背板更靠后
    Scale = { X = 11, Y = 11, Z = 23},               -- 整体缩放（影响 WidgetComponent 的世界尺寸；按需比盘面大一圈）
    SideOffsetM = 0,                                       -- 沿盘面右向量 right 的左右偏移（正=玩家右手侧）
    HeightOffsetM = 0,                                     -- 沿世界 +Z 的额外抬高
    -- 按棋盘 index 的偏置旋转（绕竖直/Yaw 轴，单位°）：默认与 BigFrame3D 同朝向；
    -- 若希望黑底正面朝玩家(透过盘缘可见)，可把对应 index 设为 180（翻正）。
    RotationBiasByIndex = { [1] = 0, [2] = 0 },
}

TetrisConfig.BoardBackdrop3D_small = {
    Enabled = true,                                       -- 是否生成盘面背面黑底背板
    SpawnMode = "Server",                                 -- 生成端："Server"=服务端生成（当前）/ "Client"=后期客户端生成
    -- 黑底背板 Actor 预设键（46_ActorPreset_*，带 WidgetComponent 的 UMG，UMG 内填纯黑底色/图片）。
    -- 【占位】在编辑器里创建带 WidgetComponent 的 ActorPreset（UMG 放一个黑色 Image/底色），注册后填入其键；nil 时自动跳过。
    PresetKey = "46_ActorPreset_1434872060",
    DistanceBehindM = 0.51,                                 -- 盘心沿 -boardForward（盘面背面、远离玩家）的距离；调大让背板更靠后
    Scale = { X = 1, Y = 11, Z = 22},               -- 整体缩放（影响 WidgetComponent 的世界尺寸；按需比盘面大一圈）
    SideOffsetM = 0.5,                                       -- 沿盘面右向量 right 的左右偏移（正=玩家右手侧）
    HeightOffsetM = 0,                                     -- 沿世界 +Z 的额外抬高
    -- 按棋盘 index 的偏置旋转（绕竖直/Yaw 轴，单位°）：默认与 BigFrame3D 同朝向；
    -- 若希望黑底正面朝玩家(透过盘缘可见)，可把对应 index 设为 180（翻正）。
    RotationBiasByIndex = { [1] = 180, [2] = -180},
}

-- ===================== 远景背景 3D UI 挂件（背景图 WidgetComponent Actor） =====================
-- 需求：每个盘面（双盘各一）的「背后更远处」各生成 1 个带 WidgetComponent 的 Actor，用于显示远景背景图。
-- 生成方式完全照搬 BehindBoardWidget（仅依赖出生点装置 + ActorPreset(AssetRef)），纯背景、不挂接 renderer、
-- 不依赖文本组件；数值请按实际背景图尺寸/位置自行调整。
-- 必须在 AssetRef 注册该 ActorPreset 并执行 update preset（GenerateAssetRef.lua 才会生成键）。
TetrisConfig.BackgroundWidget = {
    Enabled = true,                                   -- 是否生成远景背景 3D UI 挂件（双盘 → 2 个 Actor）
    -- 【3D UI 生成端开关】"Server"=服务端生成+灌图；"Client"=客户端生成+灌图。
    -- 2026-11-29 改为客户端生成：服务端 Spawn/Flash 加闸全部跳过，客户端 EnsureBackgroundWidget 读此开关。
    SpawnMode = "Client",
    PresetKey = "46_ActorPreset_830160950",           -- 带 WidgetComponent 的远景背景 Actor 预设键（AssetRef）
    DistanceBehindM = -1,                              -- 盘心沿视线方向再向后推的距离（远景，比 BehindBoardWidget 更远）
    Scale = { X = 13, Y = 13, Z = 13 },               -- 整体缩放（对齐正确版 13；原 153 为错误放大）
    SideOffsetM = -30,                                  -- 沿盘面右向量 right 的左右偏移（正=玩家右手侧）
    HeightOffsetM = 0,                                -- 沿世界 +Z 的额外抬高（与盘心高度叠加）
    -- 每个棋盘的额外偏置旋转（绕竖直/Yaw 轴，单位°）：按棋盘 index 区分，让远景呈对称倾斜。
    -- 1号 +180°、2号 −180°；未列出的棋盘不额外偏置（0°）。
    RotationBiasByIndex = { [1] = 180, [2] =-180 },
    -- 对手标识图：本挂件 UMG 内名为 ImageChildName 的图片子控件，按对手类型切换（真人/简单/普通/困难）。
    -- 名字需与编辑器里给该图片控件命的名完全一致（含空格/全角半角）。
    ImageChildName = "正方形 29",
    OpponentImages = {
        Human  = "23_ImagePreset_181444023748079",  -- 真人对手
        Easy   = "23_ImagePreset_181444023748079",  -- 简单 AI
        Normal = "23_ImagePreset_181441388672421",  -- 普通 AI
        Hard   = "23_ImagePreset_181442952477121",  -- 困难 AI
    },
}

-- ===================== 输入（CustomUI 按钮） =====================
-- 按钮需在编辑器 UI Editor 预放置，把 InstanceUUID 填到这里。
-- 来自全局表 CreativeInstance（形如 CreativeInstance["1_CreativeInstance_xxx"]）
-- CreativeInstance 由编辑器运行时注入；此处做 nil 保护，避免本地静态检查报错。
local function ci(key)
    if type(CreativeInstance) == "table" then
        return CreativeInstance[key]
    end
    return nil
end

TetrisConfig.UI = {
    BtnDown  = ci("1_CreativeInstance_23643900874412580"),  -- 硬降（本作无软降）
    BtnHold  = ci("1_CreativeInstance_23643900251825011"),
    BtnLeft  = ci("1_CreativeInstance_23643899028893263"),
    BtnRight = ci("1_CreativeInstance_23643902202474034"),
    BtnRoll  = ci("1_CreativeInstance_23643902309645984"),
    BtnSkill = ci("1_CreativeInstance_23643901308713165"),   -- 技能按钮（蓄满点击释放：向对手扔垃圾）
    BtnSkin  = ci("1_CreativeInstance_23643900575052139"),   -- 装扮面板入口按钮（开始界面）

    -- 分数 / 消行 / 等级 HUD 文本控件：
    --   在编辑器 UI Editor 中预放置「文本控件」，复制其 InstanceUUID 填到下面（形如 "1_CreativeInstance_xxxx"）。
    --   未放置 / 未填 → UpdateHUD 自动跳过（不报错）。占位 key 需替换为真实 InstanceUUID。
    ScoreLabel = ci("1_CreativeInstance_23643902076643527"),
    LinesLabel = ci("1_CreativeInstance_FILL_LINES"),
    LevelLabel = ci("1_CreativeInstance_FILL_LEVEL"),

    -- 2D 图片组件：显示 Hold / Next 方块（SetImageWidgetContent 换图）。填编辑器预放置的图片控件 InstanceUUID。
    HoldImg = ci("1_CreativeInstance_23643900748630271"),   -- Hold 槽图片组件
    NextImg = ci("1_CreativeInstance_23643898717166573"),   -- Next 槽图片组件

    -- Combo 图片组件：每次消除(按消除行数)显示对应图，到点自动隐藏（见 TetrisGame:ShowComboImage）。
    --   ComboImg        = 图片控件实例（容器），运行时按行数换图；
    --   ComboImgByRows  = 消除行数 → 图片 AssetRef 键（1/2/3 各一张，4&5 共用一张）；行数 >5 回落到 5；
    --   ComboImgDuration= 显示时长（秒），到点自动隐藏；连消时刷新为满窗口。
    ComboImg = ci("1_CreativeInstance_23643901081703507"),
    ComboImgByRows = {
        [1] = "23_ImagePreset_181442738434917",
        [2] = "23_ImagePreset_181444424376355",
        [3] = "23_ImagePreset_181444856678574",
        [4] = "23_ImagePreset_181444578235925",
        [5] = "23_ImagePreset_181444578235925",
    },
    ComboImgDuration = 1.7,   -- 显示时长（秒）

    -- 充能块消除提示图片：道具-充能块被消除时显示 1 秒后自动隐藏（见 TetrisGame:ShowChargeItemImage）。
    --   ChargeItemImg       = 图片控件实例（CreativeInstance），消除充能块时显示；
    --   ChargeItemImgDuration = 显示时长（秒），到点自动隐藏。
    ChargeItemImg = ci("1_CreativeInstance_23643901123532648"),
    ChargeItemImgDuration = 1.7,   -- 显示时长（秒）

    -- 爆炸（爆破）道具块消除提示图片：道具-爆破块(ITEM_BLAST=9)被消除时显示 BlastImgDuration 秒后自动隐藏（见 TetrisGame:ShowBlastImage）。
    --   BlastImg          = 图片控件实例（CreativeInstance），消除爆破块时显示；
    --   BlastImgDuration  = 显示时长（秒），到点自动隐藏（隐藏时透明度改 0）。
    BlastImg = ci("1_CreativeInstance_23643898862002159"),
    BlastImgDuration = 1.7,   -- 显示时长（秒）

    -- 位移道具消除提示图片：道具-位移块(ITEM_SHIFT=10)被消除时"同时"显示下方两张图，ShiftImgDuration 秒后自动隐藏（见 TetrisGame:ShowShiftImage）。
    --   原 3D 位移特效(PlayShiftEffectAt)已弃用，改用这两张 2D UI 图片表示位移效果。
    --   ShiftImg1 / ShiftImg2 = 图片控件实例（CreativeInstance），消除位移块时同时显示；
    --   ShiftImgDuration     = 显示时长（秒），到点自动隐藏（隐藏时透明度改 0）。
    ShiftImg1 = ci("1_CreativeInstance_23643900945912659"),
    ShiftImg2 = ci("1_CreativeInstance_23643900333628969"),
    ShiftImgDuration = 1.7,   -- 显示时长（秒）

    -- 道具消除提示图登记（编辑器编号 02/03/04 → PieceType 10/11/12；三个 ID 见 TetrisConfig.ItemHintImages）：
    --   01 爆破(9)  = BlastImg                    （沿用现有，本次不动）
    --   02 位移(10) = 23643900333628969          （仅登记；显示逻辑仍用 ShiftImg1/ShiftImg2，本次不动）
    --   03 充能(11) = 23643901123532648          （仅登记；与 UI.ChargeItemImg 同一控件，显示逻辑不动）
    --   04 落石(12) = 23643899521674335          （= UI.StoneImg，本次新增落石消除提示）
    -- 落石道具消除提示图片：道具-落石块(ITEM_STONE=12)被消除时显示 StoneImgDuration 秒后自动隐藏
    --   （见 TetrisGame:ShowStoneImage；隐藏时透明度改 0，开局初始化时隐藏）。
    StoneImg = ci("1_CreativeInstance_23643899521674335"),
    StoneImgDuration = 1.7,   -- 显示时长（秒）

    -- 垃圾行提示框（对战 / 人机）：根据双方 board.pendingGarbage 显示「即将发 / 即将收垃圾」。
    -- 即将给对手扔垃圾：对手盘 pendingGarbage>0（我刚发起的攻击尚未在对手盘落地）。
    GarbageSendHint = ci("1_CreativeInstance_23643899752970406"),
    -- 即将被对手扔垃圾：本盘 pendingGarbage>0（对手发的垃圾将在我下次落子时落入）。
    GarbageRecvHint = ci("1_CreativeInstance_23643901821514970"),

    -- 对手分数文本控件：显示 self.opponent.board.score（对战 / 人机通用）
    OpponentScoreLabel = ci("1_CreativeInstance_23643901269754603"),
    -- [BO3] 整场比分 / 赛制文本控件（对局 HUD 内的文本组件）：
    --   MatchScoreLabel = win_value，方向【对方 ：我方】，左右各 3 个空格，如 "0   ：   1"
    --   MatchRoundLabel = win_title，固定显示 "BO3"，不随回合变化
    MatchScoreLabel = ci("1_CreativeInstance_23643899913852340"),
    MatchRoundLabel = ci("1_CreativeInstance_23643901261280074"),
}

-- ===================== 道具消除提示图登记（编辑器编号 02/03/04） =====================
-- 三个提示控件 ID 与道具的对应关系（键为 PieceType.ITEM_*）。
--   02 位移(10)、03 充能(11)：仅登记，显示逻辑沿用 UI.ShiftImg1/2、UI.ChargeItemImg，本次未改。
--   04 落石(12)：本次接入提示（UI.StoneImg / TetrisGame:ShowStoneImage），消除落石块时显示 1.7s 后隐藏；
--                该控件同时是 UI.ShiftImg2（与位移提示共用），故两个提示各自独立计时显隐。
TetrisConfig.ItemHintImages = {
    [TetrisConfig.PieceType.ITEM_SHIFT]  = ci("1_CreativeInstance_23643900333628969"),  -- 02 位移(10)
    [TetrisConfig.PieceType.ITEM_CHARGE] = ci("1_CreativeInstance_23643901123532648"),  -- 03 充能(11)
    [TetrisConfig.PieceType.ITEM_STONE]  = ci("1_CreativeInstance_23643899521674335"),  -- 04 落石(12)
}

-- ===================== 垃圾行图片提示（替代 UI.GarbageSendHint/RecvHint 文本提示） =====================
-- 12 组件 = 3 语言(zh/en/ar) × {扔出Send, 收到Recv} × {底图base, 数字num}；底图已在场景按语言+类型设好默认内容，
-- 运行时只显隐对应组件 + 给数字图(num)换图（NumImages 行数 1~8，语言无关共用）。
-- nil 时 FlashGarbageHint/HideGarbageHint/UpdateGarbageHints 自动跳过，不报错。
TetrisConfig.GarbageHint = {
    Enabled = true,
    -- 客户端降级：我方发出垃圾后 SEND 提示的固定显示时长（秒）。旧版靠对手盘垃圾升起归零隐藏，
    -- 客户端拿不到对手盘 pendingGarbage，故用定时降级。
    SendDuration = 2.2,
    Components = {
        [1] = {  -- zh
            Send = { base = ci("1_CreativeInstance_23643902307206943"), num = ci("1_CreativeInstance_23643900084761451") },
            Recv  = { base = ci("1_CreativeInstance_23643901052682011"), num = ci("1_CreativeInstance_23643898075956766") },
        },
        [2] = {  -- en
            Send = { base = ci("1_CreativeInstance_23643898639510745"), num = ci("1_CreativeInstance_23643900738802786") },
            Recv  = { base = ci("1_CreativeInstance_23643901080731614"), num = ci("1_CreativeInstance_23643901473887207") },
        },
        [3] = {  -- ar
            Send = { base = ci("1_CreativeInstance_23643899943366286"), num = ci("1_CreativeInstance_23643901357562115") },
            Recv  = { base = ci("1_CreativeInstance_23643900563538121"), num = ci("1_CreativeInstance_23643901376145582") },
        },
    },
    NumImages = {
        [1] = "23_ImagePreset_181441986904127",
        [2] = "23_ImagePreset_181441439562369",
        [3] = "23_ImagePreset_181443909459194",
        [4] = "23_ImagePreset_181445050458701",
        [5] = "23_ImagePreset_181445069619803",
        [6] = "23_ImagePreset_181443837744871",
        [7] = "23_ImagePreset_181440913541048",
        [8] = "23_ImagePreset_181442656658594",
    },
}

-- ===================== 消行音效（统一基础音效 + 连击音效） =====================
-- 不管消 1/2/3/4+ 行，默认都播 Default；发生连击时按 combo 层数改播 ComboSounds 对应音效。
-- 键为 SoundPreset 资源标识，需在 WOW Editor 注册 + update preset，运行时经 AssetRef 解析为句柄。
-- 落石旁路用 clearLines(false)（不计连击），不传 combo，一律只播 Default。
TetrisConfig.ClearSounds = {
    Default = "19_SoundPreset_181440666235360",   -- 统一消行音效（与消行数无关）
    ComboStart = 2,                               -- combo 达到该层数才改用连击音效；设 1 = 每次消行都用连击音效
    PlayDefaultOnCombo = false,                   -- true = 连击时在连击音效之外额外叠加播放 Default
    ComboSounds = {                               -- 第 i 个对应 combo = ComboStart + i - 1，最后一个为更高 combo 兜底
        [1] = "19_SoundPreset_181437698626307",
        [2] = "19_SoundPreset_181440134062503",
        [3] = "19_SoundPreset_181440645321124",
        [4] = "19_SoundPreset_181437585907323",
        [5] = "19_SoundPreset_181438881546771",
    },
}

-- ===================== 输入手感（长按 / 自动横移 DAS-）ARR） =====================
-- 左右键支持「长按连续横移」：短按 = 点一次移一格（CustomUIClicked）；
-- 长按 = 按住越过引擎长按阈值后进入连发（CustomUILongPressed / CustomUILongPressReleased）。
-- DAS（Delayed Auto Shift）：按下后到首次连发的延迟；ARR（Auto Repeat Rate）：连发间隔。
-- 单位：秒。DAS 越小「起步越快」，ARR 越小「连发越快」。
TetrisConfig.Input = {
    LongPressEnabled = true,       -- 总开关：false = 左右键只响应短按，不进入长按连发
    DAS = 0.16,                    -- 首次连发延迟（秒）
    ARR = 0.06,                    -- 连发间隔（秒，越小越快
}

-- ===================== 方块图片资源（2D UI 显示 Hold / Next） =====================
-- 每种方块（type 1..7，顺序见 TetrisConfig.PieceType：I=1,O=2,T=3,J=4,L=5,S=6,Z=7）
-- 对应一张「图片资源 ImageID」，由 SetImageWidgetContent 注入到上面的 HoldImg / NextImg 槽位。
-- ImageID 需通过 vscode 插件注册预设（AssetRef）后获得；未填则对应槽位留空/隐藏。
TetrisConfig.PieceImages = {
    [1] = "23_ImagePreset_181443043387535",  -- I
    [2] = "23_ImagePreset_181443578873772",  -- O
    [3] = "23_ImagePreset_181441571605653",  -- T
    [4] = "23_ImagePreset_181442020947558",  -- J
    [5] = "23_ImagePreset_181441618721512",  -- L
    [6] = "23_ImagePreset_181443114759746",  -- S
    [7] = "23_ImagePreset_181444179307978",  -- Z
    -- 道具方块（9/10/11）：Next / Hold 与 3D 浮空图标共用同一套图（单一图源，见下）。
    [9]  = "23_ImagePreset_181444441905046",   -- 爆破块
    [10] = "23_ImagePreset_181443652373081",   -- 位移块
    [11] = "23_ImagePreset_181442081947966",   -- 充能块
    [12] = "23_ImagePreset_181444567644458",   -- 落石块（道具方块 ITEM_STONE）
}

-- Hold / Next 图片底色（白色底图，由 SetImageWidgetColor 叠加 tint 出各色）。
-- 分量 R/G/B ∈ [0,1]（不是 0~255），由下方 HEX 换算而来；改色直接改 PieceTintHex 即可。
-- 8 = 垃圾块（灰色），Next/Hold 通常不显示垃圾，预留以防复用。
TetrisConfig.PieceTintHex = {
    [1] = "1bdef2",  -- I 青
    [2] = "ffff3f",  -- O 黄
    [3] = "ae3dfd",  -- T 紫
    [4] = "016afe",  -- J 蓝
    [5] = "ffa700",  -- L 橙
    [6] = "18ed6f",  -- S 绿
    [7] = "fa2827",  -- Z 红
    [8] = "a0abb3",  -- 垃圾 灰
}
TetrisConfig.PieceTint = {
    [1] = { X = 0.10588, Y = 0.87059, Z = 0.94902 },  -- I 青 1bdef2
    [2] = { X = 1.00000, Y = 1.00000, Z = 0.24706 },  -- O 黄 ffff3f
    [3] = { X = 0.68235, Y = 0.23922, Z = 0.99216 },  -- T 紫 ae3dfd
    [4] = { X = 0.00392, Y = 0.41569, Z = 0.99608 },  -- J 蓝 016afe
    [5] = { X = 1.00000, Y = 0.65490, Z = 0.00000 },  -- L 橙 ffa700
    [6] = { X = 0.09412, Y = 0.92941, Z = 0.43529 },  -- S 绿 18ed6f
    [7] = { X = 0.98039, Y = 0.15686, Z = 0.15294 },  -- Z 红 fa2827
    [8] = { X = 0.62745, Y = 0.67059, Z = 0.70196 },  -- 垃圾 灰 a0abb3
}

-- ===================== 玩法枚举 =====================
-- 文档「玩法选择规则」：提供俄罗斯方块 / 四消两种玩法；切换规则支持「随机」。
TetrisConfig.GameMode = {
    Tetris = "tetris",   -- 俄罗斯方块（已实现）
    Match4 = "match4",   -- 四消（6×12 盘面 + 4 色方块，待资源与玩法模块，本期留桩）
    Puyo = "puyo",       -- 噗哟噗哟（四消，已实现：PuyoBoard/PuyoRenderer/PuyoGame）
    Random = "random",   -- 随机（从「已实现」的玩法中随机）
}

-- 调试：强制所有棋盘使用指定玩法（无选择按钮时测试用）。nil = 走正常选择流程。
-- 例：填 "puyo" 即可在不放置选择 UI 的情况下直接进入 Puyo。
TetrisConfig.ForceGameMode = nil

-- ===================== 玩法选择（开局前 UI 选择 → 传送到出生点） =====================
-- 方案：不切地图（当前 LevelPreset 仅 1 张），同图内先用 CustomUI 按钮选玩法，
-- 选完把玩家传送到各自出生点，再由 TetrisMatch 开局。
-- 按钮/文本需在编辑器 UI Editor 预放置，把 InstanceUUID 填到这里（与上面的 ci() 同源）。
-- 未放置（占位/未注入）时自动跳过选择阶段，保持「开局即玩」的旧行为，不影响现有流程。
-- 选择面板 = 父级面板（内含两个选择按键），面板整体显隐，按键各自注册点击事件。
TetrisConfig.ModeSelect = {
    Enabled = true,
    TimeoutSec = 20,          -- 无人选择时的超时秒数，超时按 DefaultMode 自动开局
    DefaultMode = "tetris",   -- 超时或跳过选择时的兜底玩法
    PanelKey  = ci("1_CreativeInstance_23643899474805030"),   -- 选择面板（父级）
    BtnTetris = nil,   -- 俄罗斯方块
    BtnMatch4 = nil,                                          -- 四消（旧桩，本期不做；留空不注册
    BtnPuyo   = nil,                                          -- 噗哟噗哟（复用原四消按钮）：本期不显示/不注册
}

-- ===================== 技能（俄罗斯方块：3 bar + 3 power） =====================
-- 规则：每消除 1 行获得 1 个 bar；集满 NeedBars(3) 个 bar 兑换 1 个 power（bar 清零）；
--       最多持有 MaxPower(3) 个 power；释放技能消耗 1 个 power（技能效果由所选 SK 决定）。
-- 控件：Bars = 3 个 bar 图片（按当前 bar 数显隐）；PowerSlots = 3 个 power 图片组件（按 power 数换图）。
-- （本作技能仅俄罗斯方块可用；噗哟暂未接入，见 PuyoGame:OnBtnSkill 占位。）
TetrisConfig.SkillEnabled = true
TetrisConfig.Skill = {
    NeedBars = 3,                                       -- 集满几个 bar 兑换 1 个 power
    MaxPower = 3,                                       -- 最多持有几个 power
    InitBars = 2,                                       -- 开局进度条预填的「蓄能格数」(0~NeedBars-1)；=1 → 逻辑进度 1/3 → 倒置渲染显示约 0.66；再消 2 行填满 1 个能量槽
    DescText = ci("1_CreativeInstance_23643899335684710"),   -- 技能说明文本控件
    Desc     = "消除 1 行得 1 bar，集满 3 bar 得 1 power；释放技能消耗 1 power",
    IconImage = ci("1_CreativeInstance_23643899882881827"),   -- 局内技能 icon 图片控件（Image 控件）
    -- 「技能可用」标志图片：有 power 且不在 CD 时显示；power 不足 / CD 中 / 技能未启用时隐藏。
    -- 【占位】在编辑器 UI Editor 放好该图片控件后，把下面的 FILL_ 占位键换成其 InstanceUUID；
    -- 未放置时 ci() 返回 nil，显隐逻辑自动跳过，不影响对局。
    ReadyImg = ci("1_CreativeInstance_23643901728269420"),
    BigTipInstance = ci("1_CreativeInstance_23643900834440806"),  -- 旧技能中央大图（已被下方图文提示取代，保留字段兼容）
    -- [技能提示] 新图文提示：图片面板 + 下挂两个文本（技能名 / 技能类型），仅自己施法时弹。
    SkillTipPanel = ci("1_CreativeInstance_23643898943370889"),   -- 提示图片面板（含背景图）
    SkillTipName  = ci("1_CreativeInstance_23643901007489963"),   -- 文本1：技能名
    SkillTipType  = ci("1_CreativeInstance_23643899299796102"),   -- 文本2：技能类型（敌方减益/己方增益）

    -- 3 个 bar 图片（按当前 bar 数显隐：bar0=第1格, bar1=第2格, bar2=第3格/满）
    --   编辑器里这 3 张图已是「亮起的 bar」样式，代码只切换显隐，不换图。
    Bars = {
        ci("1_CreativeInstance_23643901209584926"),
        ci("1_CreativeInstance_23643899890453574"),
        ci("1_CreativeInstance_23643900127986274"),
    },
    -- 3 个 power 图片组件：按当前 power 数替换为「有/无」图片
    PowerSlots = {
        ci("1_CreativeInstance_23643898058381685"),
        ci("1_CreativeInstance_23643900333482517"),
        ci("1_CreativeInstance_23643899552703951"),
    },
    PowerEmptyImg = "23_ImagePreset_181443179020119",    -- 无 power 时显示
    PowerFullImg  = "23_ImagePreset_181443890598929",    -- 有 power 时显示

    -- 能量进度条：替代上面 3 个离散蓄能条(Bars)。min=0, max=1; value = 当前蓄能进度(0 / 0.33 / 0.66，集满槽瞬显 0.99 后清零)。
    --   每消 1 行 +1/3；集满 NeedBars(3) 行填满 1 个能量槽(skillPower+1)并清零进度；3 槽(MaxPower)全满后不再增加能量进度。
    EnergyBar = ci("1_CreativeInstance_23643899686708477"),

    -- 技能不可用（power=0）时，把技能按钮 BtnSkill 图片调暗（opacity 0~1，越小越暗）；
    -- 引擎 Button 控件无 tint/灰度接口，此为「置灰/不可用」近似。有 power 时恢复 1（不透明）。
    -- 若需真·灰度，改走 SetButtonNormalImage 切换灰图（见 BtnDisabledImg）。
    DisabledOpacity = 0.4,
    BtnNormalImg    = nil,   -- 可用态按钮图资源 Key（ImagePreset）；与 BtnDisabledImg 同时填才走切图方案
    BtnDisabledImg  = nil,   -- 不可用态灰图资源 Key（ImagePreset）；与 BtnNormalImg 同时填才走切图方案
}

-- ===================== 技能库（开局由玩家三选一，见 doc/技能.xls） =====================
-- 本期开放 SK-01 / SK-02 / SK-06 三个（SK-03/04/05 暂未开放）。
-- 每个技能：
--   key      技能编号（与表格一致）
--   name     技能名称（用于提示文本）
--   desc     技能说明（写入 Skill.DescText，开局替换原说明）
--   imageKey 技能按钮图片：编辑器注册的 ImagePreset 资源 Key（形如 "23_ImagePreset_xxxx"），
--            运行前需在 VSCode 插件注册预设并执行 update preset，使 AssetRef[imageKey] 可用；
--            否则代码回退直接用该字符串（引擎可能不识别）。下方为占位 Key，请替换。
--   type     "buff"（己方增益）/ "debuff"（敌方减益）
--   其余字段为效果参数（clearRows / attackBonus），由 TetrisGame:OnBtnSkill 读取。
TetrisConfig.Skills = {
    SK01 = {
        key = "SK01", name = "禁止转动", type = "debuff", selectDesc = "限制对手旋转",
        desc = "对手接下来 1 个方块无法旋转（左右移动 / 软降 / 硬降 / Hold 不受影响）",
        imageKey = "23_ImagePreset_181445133927289",   -- 中央大图提示图片预设
        iconKey  = "23_ImagePreset_181442919461175",   -- 技能图标（局内 HUD / 选择按钮）
        -- "限制旋转"双向 UI（见 TetrisGame:ShowRotationRestrict*）：
        --   rotLockCasterImg = 施法方(我方)视图的 1 张图；
        --   rotLockVictimImg = 被限制方(对手)自身视图的 1 张"被限制"提示图；
        --   被限制方下一块真正进入"无法旋转"时：施法方显示 caster 图、被限制方显示 victim 图；该块落地(限制结束)时双方隐藏。
        --   （被翻转方左右翻转的 3 张图属 SK08.flipVictimImgs，与本技能无关）
        rotLockCasterImg = ci("1_CreativeInstance_23643901871727548"),
        rotLockVictimImg = ci("1_CreativeInstance_23643899098553539"),
    },
    SK02 = {
        key = "SK02", name = "清除最下方两行", type = "buff", clearRows = 2, selectDesc = "消除下方两行",
        desc = "删除可见区最下方 2 行，上方整体下移 2 行（不计分 / 不消行 / 不送攻击）",
        imageKey = "23_ImagePreset_181444855524605",   -- 中央大图提示图片预设
        iconKey  = "23_ImagePreset_181443391878538",   -- 技能图标（局内 HUD / 选择按钮）
    },
    SK06 = {
        key = "SK06", name = "攻势", type = "buff", attackBonus = 1, selectDesc = "强化下次垃圾",
        desc = "接下来 1 次消行结算时，攻击行数 +1（单消亦从 0 行变为 1 行）",
        imageKey = "23_ImagePreset_181441732151158",   -- 中央大图提示图片预设
        iconKey  = "23_ImagePreset_181443140642203",   -- 技能图标（局内 HUD / 选择按钮）
        attackBuffImg = ci("1_CreativeInstance_23643900207729698"),   -- 攻势消行触发时显示的图片提示（1.7s 后隐藏），ci() 转数字 key
    },
    SK07 = {
        key = "SK07", name = "赠送技能", type = "buff", selectDesc = "额外消除一行",
        desc = "释放后进入冷却：下次结算消除时，额外多消除下方一行；触发消除后冷却解除（冷却中再次点击提示：技能冷却中）。",
        imageKey = "23_ImagePreset_181444591440840",   -- 与中央大图提示共用同一图片预设
        iconKey  = "23_ImagePreset_181445135603547",   -- 技能图标（局内 HUD / 选择按钮）
        cdIndicator = ci("1_CreativeInstance_23643899321563373"),   -- 消行时显示，1.5s后隐藏
    },
    SK08 = {
        key = "SK08", name = "左右对调", type = "debuff", selectDesc = "对调对手方向",
        desc = "释放后进入冷却：对手下一个方块下落期间左右方向键互换；对手当前方块落地后冷却解除（冷却中再次点击提示：技能冷却中）。",
        imageKey = "23_ImagePreset_181444605973235",   -- 中央大图提示图片预设
        iconKey  = "23_ImagePreset_181441605832442",   -- 技能图标（局内 HUD / 选择按钮）
        indicator = ci(""),   -- 生效指示器组件：施法方视图显示，敌方该方块落地后隐藏
        -- "左右翻转"生效期间：被翻转方(受害者=被施法盘自身)视图显示的 3 张效果图（见 TetrisGame:ShowFlipVictimUI）；
        --   受害者下一块真正进入"左右互换"时显示，该块落地(翻转结束)时隐藏。
        flipVictimImgs = {
            ci("1_CreativeInstance_23643899076280686"),
            ci("1_CreativeInstance_23643898266489216"),
            ci("1_CreativeInstance_23643898879690775"),
        },
    },
}

-- 技能「中央大图提示」多语言图片表：按技能 key → 语言索引取图（1=zh, 2=en, 3=ar）。
--   中文(zh)沿用各技能原有的 imageKey，故此处只配 en/ar；语言=1 或缺项时回退 imageKey。
--   该组件(Skill.BigTipInstance)由 TetrisGame:ShowSkillBigTip 在技能释放瞬间独占换图，
--   因此不登记到 LangUI.Contents（否则开局设的图会被释放技能时覆盖）。
TetrisConfig.SkillBigTipImages = {
    SK01 = { [2] = "23_ImagePreset_181444105767028", [3] = "23_ImagePreset_181442632941610" },  -- 禁止转动
    SK02 = { [2] = "23_ImagePreset_181442677176419", [3] = "23_ImagePreset_181443930345123" },  -- 清除最下方两行
    SK06 = { [2] = "23_ImagePreset_181444965585201", [3] = "23_ImagePreset_181441694675053" },  -- 攻势
    SK07 = { [2] = "23_ImagePreset_181442246961813", [3] = "23_ImagePreset_181443992119071" },  -- 赠送技能
    SK08 = { [2] = "23_ImagePreset_181440920142887", [3] = "23_ImagePreset_181440939148006" },  -- 左右对调
}

-- ===================== 技能选择（开局前置 UI：开始游戏 → 三选一） =====================
-- 流程：开局先显示「开始游戏」按钮 → 点击后显示 3 个技能按钮（各自带技能图片）
-- → 点击任一技能 → 该玩家 3 个按钮全部失效 → 全部选完 / 超时 → 进入玩法选择或直接开局。
-- 控件 UUID 在编辑器 UI Editor 预放置后，从全局表 CreativeInstance 复制（形如 "1_CreativeInstance_xxxx"）。
-- 未放置 / 未注入时自动跳过本阶段，使用 DefaultSkill。
-- 若想「只保留技能选择、跳过玩法选择」，把 TetrisConfig.ModeSelect.Enabled 设为 false 即可。
TetrisConfig.SkillSelect = {
    Enabled = true,
    -- [客户端资源面板] 技能选择界面：UMG Preset，由客户端 ClientLoadUMGResAsync 加载生成
    ClientPanelKey = "51_UMGPreset_CustomAsset-3-3452-8b187c300a850affe1640adc5f5ffeb8ae6f61892a6fb365a357dce041805f42",
    -- 三语图：控件名 → {zh, en, ar} 的 ImagePreset key。
    -- skillpanel_title=图片标题；技能选择按钮X=图片按钮（与 AI 难度按钮共用同一套三语图）。
    LangImages = {
        skillpanel_title = { "23_ImagePreset_181442321433406", "23_ImagePreset_181444498367442", "23_ImagePreset_181441331199460" },
        ["技能选择按钮2"] = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
        ["技能选择按钮4"] = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
    },
    TimeoutSec = 20,                -- 无人选择时的超时秒数，超时按 DefaultSkill 开局
    DefaultSkill = "SK02",          -- 超时 / 跳过选择时的兜底技能（填 Skills 里的 key）
    ApplyImageToSkillIcon = true,    -- 进入游戏后，把局内技能 icon 图片控件替换为所选技能图片

    StartPanel = ci("1_CreativeInstance_23643901090745098"), -- 开始界面（容器面板，内含「开始游戏」按钮）：点击开始进入选择界面时整体隐藏
    StartBtn  = ci("1_CreativeInstance_23643901825073557"),  -- 「开始游戏」按钮：点击后显示技能选择面板
    PanelKey  = ci("1_CreativeInstance_23643901481771979"),  -- 技能选择面板（父级，内含 3 个技能按键）
    BtnSK01   = ci("1_CreativeInstance_23643901110827074"),  -- 技能按钮：SK-01 禁止转动
    BtnSK02   = ci("1_CreativeInstance_23643902157912974"),  -- 技能按钮：SK-02 清除最下方两行
    BtnSK06   = ci("1_CreativeInstance_23643900733325060"),  -- 技能按钮：SK-06 攻势
    BtnSK07   = ci("1_CreativeInstance_23643900548841233"),  -- 技能按钮：SK-07 赠送技能
    BtnSK08   = ci("1_CreativeInstance_23643901741151544"),  -- 技能按钮：SK-08 左右对调
    -- 选择界面各技能的独立图标组件（按钮本身只负责点击触发，图标显示在这些独立组件上）
    IconSK01  = ci("1_CreativeInstance_23643900737922680"),  -- SK-01 图标
    IconSK02  = ci("1_CreativeInstance_23643898435229426"),  -- SK-02 图标
    IconSK06  = ci("1_CreativeInstance_23643898516504238"),  -- SK-06 图标
    IconSK07  = ci("1_CreativeInstance_23643901228761309"),  -- SK-07 图标
    IconSK08  = ci("1_CreativeInstance_23643900267681567"),  -- SK-08 图标

    -- 技能选择阶段“等待对手”提示控件：对手未选完时显示给已选完的一方，进入 loading 时由代码隐藏。
    WaitHint = ci("1_CreativeInstance_23643900373784727"),

    -- 2 个技能槽位（开局从 Pool 随机抽 2 个技能填入）；每个槽位 = 按钮 + 图标 + 描述文本。
    --   以下 UUID 复用编辑器中原 SK02/SK07 的按钮与图标控件，作为「通用槽位」，内容由随机决定。
    SlotButtons = {
        ci("1_CreativeInstance_23643902157912974"),
        ci("1_CreativeInstance_23643900548841233"),
    },
    SlotIcons = {
        ci("1_CreativeInstance_23643898435229426"),
        ci("1_CreativeInstance_23643901228761309"),
    },
    SlotDescs = {
        ci("1_CreativeInstance_23643898380398915"),
        ci("1_CreativeInstance_23643900820675217"),
    },
    -- 候选技能池（从中随机抽 2 个；可调整顺序）
    Pool = { "SK01", "SK02", "SK06", "SK07", "SK08" },
    -- 其余 3 个已有技能框（未入选技能的容器/背景），开局统一隐藏
    HiddenFrames = {
        ci("1_CreativeInstance_23643900245158402"),
        ci("1_CreativeInstance_23643898285521782"),
        ci("1_CreativeInstance_23643901910120460"),
    },
}

-- 技能描述文本多语言（技能选择界面 2 个槽位 + 帮助页第 1 页共用）：按技能 key → 语言索引取短描述。
--   zh(1) 回退 Skills[key].selectDesc（中文版已在代码中，不重复给）；en(2)/ar(3) 取自 doc/技能.xls Sheet2 行 0~4。
--   槽位显示哪 2 个技能是开局随机决定的，故必须运行时按「技能+语言」取，不能登记到 LangUI.Contents。
TetrisConfig.SkillSelectTexts = {
    SK01 = { [2] = "Restrict Opponent's Rotation",         [3] = "تقييد دوران مكعب الخصم" },
    SK02 = { [2] = "Clear the Bottom Two Rows",            [3] = "امحُ الصفين السفليين" },
    SK06 = { [2] = "Boost the Next Garbage Attack",        [3] = "عزّز هجوم العوائق التالي" },
    SK07 = { [2] = "Clear One Extra Row",                  [3] = "امحُ صفًا إضافيًا" },
    SK08 = { [2] = "Reverse Opponent's Movement Controls", [3] = "اعكس اتجاهات تحكم الخصم" },
}

-- [技能提示] 施法弹窗图文：技能名 + 技能类型，按 key → 语言索引(1=zh,2=en,3=ar) 取。
-- 仅自己施法时弹（ClientGame:UseSkill → hint "BigTip_<key>" → ClientUI 显示本组控件）。
TetrisConfig.SkillTipTexts = {
    SK01 = { name = { [1]="禁止转动技能发动", [2]="Rotation Lock Activated",   [3]="تم تفعيل قفل الدوران" },
             type = { [1]="敌方减益",         [2]="Opponent Debuff",           [3]="تأثير سلبي على الخصم" } },
    SK02 = { name = { [1]="连锁清除技能发动", [2]="Chain Clear Activated",     [3]="تم تفعيل المحو المتسلسل" },
             type = { [1]="己方增益",         [2]="Self Buff",                 [3]="تعزيز ذاتي" } },
    SK06 = { name = { [1]="攻势技能发动",     [2]="Onslaught Activated",       [3]="تم تفعيل الهجوم الكاسح" },
             type = { [1]="己方增益",         [2]="Self Buff",                 [3]="تعزيز ذاتي" } },
    SK07 = { name = { [1]="赠送技能发动",     [2]="Bonus Clear Activated",     [3]="تم تفعيل المحو الإضافي" },
             type = { [1]="己方增益",         [2]="Self Buff",                 [3]="تعزيز ذاتي" } },
    SK08 = { name = { [1]="左右对调技能发动", [2]="Reverse Controls Activated",[3]="تم تفعيل عكس التحكم" },
             type = { [1]="敌方减益",         [2]="Opponent Debuff",           [3]="تأثير سلبي على الخصم" } },
}

-- ===================== 名字组件（对局 HUD：我方 / 对方 名字显示） =====================
TetrisConfig.NameUI = {
    SelfName = ci("1_CreativeInstance_23643899410907749"),  -- 我方名字组件（显示自己昵称）
    OppName  = ci("1_CreativeInstance_23643901189670902"),  -- 对方名字组件（显示对手昵称 / AI 角色名）
}

-- ===================== 准备阶段空闲展示版（开局前置，默认显示） =====================
-- 仅作"准备阶段空闲展示"：开局到点由 TetrisClient 直接隐藏 Panel + BtnClose 并进入开始界面（不再等玩家点关闭按钮）。
-- OpenBtn 已移至 TetrisConfig.DetailHelp（点它打开详细帮助，归 TetrisDetailHelp 配置/接管）。
TetrisConfig.HelpUI = {
    Panel     = ci("1_CreativeInstance_23643900490162089"),  -- 空闲展示容器（自动隐藏）
    BtnClose  = ci("1_CreativeInstance_23643898864466685"),  -- 关闭按钮（默认隐藏，保留作兜底绑定）
}

-- ===================== 详细帮助界面（由准备阶段界面的 OpenBtn 打开） =====================
-- 组件先用占位符(nil)，待编辑器放置后填入；逻辑已做 nil 容错，未放置的控件自动跳过。
-- 结构：Panel 容器 + BtnClose（关闭，回到准备阶段界面）+ OpenBtn（打开详细帮助，显示在准备阶段界面上）
--       + 3 个页面切换按钮(PageBtns[1..3]) + 3 个页面对应组件(Pages[1..3])；切页 = 显隐对应组件（同屏只显当前页）。
TetrisConfig.DetailHelp = {
    -- [客户端资源面板] 详细帮助界面 helppanel_more：由客户端本地加载 UMG；nil/未注册时回退下方预置 CustomUI。
    ClientPanelKey = "51_UMGPreset_CustomAsset-3-12338-c63973718e9594971c9ca7f834145ab878dfe62a9691f18f3936269f215b591a",
    Enabled  = true,
    Panel    = ci("1_CreativeInstance_23643898466317305"),   -- 详细帮助容器（占位）
    BtnClose = ci("1_CreativeInstance_23643901562637431"),   -- 关闭详细帮助（返回准备阶段界面）
    OpenBtn  = ci("1_CreativeInstance_23643902038707456"),  -- 打开详细帮助的按钮（显示在准备阶段界面上）
    PageBtns = {
        ci("1_CreativeInstance_23643901984393669"),  -- 第 1 页切换按钮（技能）
        ci("1_CreativeInstance_23643902160078595"),  -- 第 2 页切换按钮（道具）
        ci("1_CreativeInstance_23643899504006738"),  -- 第 3 页切换按钮（操作）
    },
    PageIndicators = {
        ci("1_CreativeInstance_23643901100643124"),  -- 第 1 页标志图片（技能）
        ci("1_CreativeInstance_23643900640296115"),  -- 第 2 页标志图片（道具）
        ci("1_CreativeInstance_23643899393863098"),  -- 第 3 页标志图片（操作）
    },
    Pages    = {
        ci("1_CreativeInstance_23643898276804644"),  -- 第 1 页容器（技能）
        ci("1_CreativeInstance_23643900769436086"),  -- 第 2 页容器（道具）
        ci("1_CreativeInstance_23643898304704134"),  -- 第 3 页容器（操作）
    },
    -- 每页内容项：{ img=图片组件(占位), res=图片资源键(占位), txt=文本组件(占位), text=文本内容(占位) }
    --   第 1 页=技能说明（5 个技能），第 2 页=道具说明（4 种道具），第 3 页=操作按钮说明（5 类操作）
    PageContents = {
        {  -- 第 1 页：技能（SK01/02/06/07/08）
            { img = ci("1_CreativeInstance_23643901306979515"), res = "23_ImagePreset_181442919461175", txt = ci("1_CreativeInstance_23643902245452647"), text = nil },  -- SK01 禁止转动
            { img = ci("1_CreativeInstance_23643901865567224"), res = "23_ImagePreset_181443391878538", txt = ci("1_CreativeInstance_23643898771416427"), text = nil },  -- SK02 清除最下方两行
            { img = ci("1_CreativeInstance_23643901942877834"), res = "23_ImagePreset_181443140642203", txt = ci("1_CreativeInstance_23643900012773396"), text = nil },  -- SK06 攻势
            { img = ci("1_CreativeInstance_23643898870755047"), res = "23_ImagePreset_181445135603547", txt = ci("1_CreativeInstance_23643901590396102"), text = nil },  -- SK07 赠送技能
            { img = ci("1_CreativeInstance_23643898174165902"), res = "23_ImagePreset_181441605832442", txt = ci("1_CreativeInstance_23643900325879210"), text = nil },  -- SK08 左右对调
        },
        {  -- 第 2 页：道具（爆破/位移/充能/落石）
            { img = ci("1_CreativeInstance_23643899065290183"), res = "23_ImagePreset_181444441905046", txt = ci("1_CreativeInstance_23643900275400453"), text = nil },  -- 爆破块
            { img = ci("1_CreativeInstance_23643900306043465"), res = "23_ImagePreset_181443652373081", txt = ci("1_CreativeInstance_23643901526573817"), text = nil },  -- 位移块
            { img = ci("1_CreativeInstance_23643900464223690"), res = "23_ImagePreset_181442081947966", txt = ci("1_CreativeInstance_23643900507838519"), text = nil },  -- 充能块
            { img = ci("1_CreativeInstance_23643902127812457"), res = "23_ImagePreset_181444567644458", txt = ci("1_CreativeInstance_23643901725221346"), text = nil },  -- 落石块
        },
        {  -- 第 3 页：操作按钮（左移/右移/旋转/技能/硬降(软硬同键)/Hold，共 6 项）
            { img = ci("1_CreativeInstance_23643900331463788"), res = nil, txt = ci("1_CreativeInstance_23643899504547328"), text = nil },  -- 左移            
            { img = ci("1_CreativeInstance_23643899249902371"), res = nil, txt = ci("1_CreativeInstance_23643901224091916"), text = nil },  -- 右移
            { img = ci("1_CreativeInstance_23643901270217712"), res = nil, txt = ci("1_CreativeInstance_23643898265479795"), text = nil },  -- 旋转
            { img = ci("1_CreativeInstance_23643899549320807"), res = nil, txt = ci("1_CreativeInstance_23643899214347528"), text = nil },  -- 技能
            { img = ci("1_CreativeInstance_23643901424318540"), res = nil, txt = ci("1_CreativeInstance_23643900076850751"), text = nil },  -- 硬降
            { img = ci("1_CreativeInstance_23643898275467445"), res = nil, txt = ci("1_CreativeInstance_23643900145816676"), text = nil },  -- Hold
        },
    },
}

-- 帮助界面 3 页文本多语言：HelpTexts[页码][项索引][语言1=zh,2=en,3=ar]。
--   与 PageContents 同序（页1=5技能 / 页2=4道具 / 页3=6操作）；中文取自 doc/技能.xls Sheet2「游戏内描述」列，
--   en/ar 取自同表 English / العربية 列。zh 也配齐：原来 PageContents.text 全为 nil（靠编辑器预设），
--   切回中文时必须有值可写，否则会残留上一语言的文字。
--   注：页3 严格按 doc/技能.xls Sheet2「按键」段的数量(4 条)与顺序填：
--       KEY-01 HOLD / KEY-02 旋转 / KEY-03 下落 / KEY-04 技能，不做与 PageContents 组件标签的语义映射。
--       超出 4 条的组件项在 _applyItems 中取不到文案 → 跳过（保持编辑器预设文本）。
TetrisConfig.HelpTexts = {
    [1] = {  -- 技能 5 项（与 Skills/PageContents[1] 同序：SK01/SK02/SK06/SK07/SK08）
        { [1] = "限制对手旋转",   [2] = "Restrict Opponent's Rotation",         [3] = "تقييد دوران مكعب الخصم" },
        { [1] = "消除下方两行",   [2] = "Clear the Bottom Two Rows",            [3] = "امحُ الصفين السفليين" },
        { [1] = "强化下次垃圾",   [2] = "Boost the Next Garbage Attack",        [3] = "عزّز هجوم العوائق التالي" },
        { [1] = "额外消除一行",   [2] = "Clear One Extra Row",                  [3] = "امحُ صفًا إضافيًا" },
        { [1] = "对调对手方向",   [2] = "Reverse Opponent's Movement Controls", [3] = "اعكس اتجاهات تحكم الخصم" },
    },
    [2] = {  -- 道具 4 项（爆破/位移/充能/落石）
        { [1] = "消除所在行和列",     [2] = "Clear This Block’s Row and Column",        [3] = "امحُ صف هذا المكعب وعموده" },
        { [1] = "右移一列",           [2] = "Shift Right by One Column",                [3] = "إزاحة عمود واحد إلى اليمين" },
        { [1] = "技能充能增加一格",   [2] = "Gain One Skill Charge",                    [3] = "احصل على شحنة مهارة واحدة" },
        { [1] = "向对手随机投落垃圾", [2] = "Drop Garbage Blocks Randomly on Opponent", [3] = "أسقط مكعبات عوائق عشوائيًا على الخصم" },
    },
    [3] = {  -- 按 xls「按键」段 4 条 + 原顺序：KEY-01 HOLD / KEY-02 旋转 / KEY-03 下落 / KEY-04 技能
        { [1] = "暂存当前方块",       [2] = "Hold the Current Block",                [3] = "احتفظ بالمكعب الحالي" },
        { [1] = "旋转当前方块",       [2] = "Rotate the Current Block",             [3] = "أدر المكعب الحالي" },
        { [1] = "当前方块直接落底",   [2] = "Drop the Current Block to the Bottom",  [3] = "أسقط المكعب الحالي مباشرة إلى القاع" },
        { [1] = "消耗充能槽释放技能", [2] = "Spend Skill Charge to Activate a Skill", [3] = "استهلك شحنة لتفعيل مهارة" },
    },
}

-- 帮助文本宽度适配：文本框宽度有限，长文案会溢出，故写入前按字符数折行（插入 \n）。
--   X（每行上限）= 当前语言下「全部帮助文本中最长一条」的 UTF-8 字符数 × Ratio（默认 0.5，即减半）；
--   某条文本字符数超过 X 时才折行。计数按字符而非字节（中文 3 字节/字、阿语 2 字节/字，不能用 #s）。
--   XByLang 可按语言写死覆盖（1=zh,2=en,3=ar）：填了就直接用该值，不再动态计算。
--   MinChars 为阈值下限保护，避免最长文本很短时把文案切成过多行。
--   FontSizeByLang = 按语言设置文本控件字号（CustomUIAPI.SetTextWidgetFontSize）；FontSize 为兜底。
TetrisConfig.HelpWrap = {
    Enabled  = true,
    Ratio    = 0.5,   -- 减半（仅对未在 XByLang 指定的语言生效）
    MinChars = 4,
    XByLang  = { [1] = 6 },   -- 中文固定每行 6 字；en/ar 仍按「最长减半」动态算
    FontSize        = 15,                      -- 未指定语言的兜底字号
    FontSizeByLang  = { [1] = 15, [2] = 12, [3] = 15 },  -- 英文 13，中文/阿语 15
    DebugWrap       = false,  -- true：日志打印折行前后的可见化文本（空格显示为 ·，换行显示为 ⏎），用于排查行首空格/对齐
    PadToAlign      = true,   -- 多行时每行末尾补空格到最长行等长，抵消居中/右对齐造成的第二行缩进
}

-- 技能选择界面「2 个槽位描述」文本宽度适配：规则与 HelpWrap 完全相同，但候选文本集是技能短描述
-- （SkillSelectTexts 的 en/ar + Skills[key].selectDesc 的 zh），X 按该集合的最长一条减半算，
-- 不沿用帮助页的 X（帮助页文案更长，直接沿用会导致技能描述几乎不折行，仍超出槽位文本框）。
-- 两处文本框宽度不同，故单独一份配置，便于分别调 X / 字号；字段含义见上方 HelpWrap 注释。
TetrisConfig.SkillSelectWrap = {
    Enabled  = true,
    Ratio    = 0.5,   -- 减半（仅对未在 XByLang 指定的语言生效）
    MinChars = 4,
    XByLang  = { [1] = 6 },   -- 中文固定每行 6 字；en/ar 按「技能描述最长减半」动态算
    FontSize        = 15,
    FontSizeByLang  = { [1] = 15, [2] = 12, [3] = 15 },  -- 与帮助页保持一致
    DebugWrap       = false,
    PadToAlign      = true,   -- 多行时尾部补空格，抵消居中/右对齐造成的视觉缩进
}

-- ===================== 多语言界面（由开始界面的 OpenBtn 打开） =====================
-- 4 个按钮：关闭、切换中文、切换英文、切换阿拉伯文；3 个语言标志图片（对应 zh/en/ar）。
-- Contents = 全局多语言组件注册表（面板内不需要内容，专门登记游戏中所有需随语言换内容的组件）：
--   每项含 图片组件(img)+3 语图(imgs) / 文本组件(txt)+3 语文本(texts) / 按钮组件(btn)+3 语图(btnNormal,btnPressed)。
--   只负责「按当前语言换内容」，不控制显隐：组件显隐仍由各自业务逻辑管理，关闭面板不会隐藏它们。
--   语言切换(ApplyLang) 与开局(ApplyContentsForAll) 时都会遍历刷新；字段缺失自动跳过。
TetrisConfig.LangUI = {
    Enabled  = true,
    -- [客户端资源面板] 多语言界面已做成 UMG 资源（languagepanela），由客户端本地加载生成；
    -- key 为 nil/未注册时自动回退到下方预置 CustomUI 面板。
    ClientPanelKey = "52_UMGCanvasPreset_23643901894730305",
    OpenBtn  = ci("1_CreativeInstance_23643899479386204"),   -- 打开多语言界面的按钮（在开始界面上，待填）
    Panel    = ci("1_CreativeInstance_23643899759141283"),   -- 多语言界面容器（待填）
    BtnClose = ci("1_CreativeInstance_23643899218128574"),   -- 关闭界面（待填）
    -- 3 个切换语言按钮，顺序固定 = {中文, 英文, 阿拉伯文}
    BtnLang  = {
        ci("1_CreativeInstance_23643899219233003"),  -- 切换中文
        ci("1_CreativeInstance_23643901746964797"),  -- 切换英文
        ci("1_CreativeInstance_23643899396547479"),  -- 切换阿拉伯文
    },
    -- 3 个语言标志图片，顺序固定 = {中文, 英文, 阿拉伯文}
    LangIndicators = {
        ci("1_CreativeInstance_23643899207371602"),  -- 中文标志
        ci("1_CreativeInstance_23643901449614918"),  -- 英文标志
        ci("1_CreativeInstance_23643900928254313"),  -- 阿拉伯文标志
    },
    -- 语言键（与上面顺序一一对应，供代码索引 imgs/texts 用）
    LangKeys = { "zh", "en", "ar" },
    -- 全局多语言组件注册表（按需增删条目）：每项可含 文本(txt/texts)、图片(img/imgs)、按钮(btn/btnNormal,btnPressed)；
    --   btnPressed 可留空（默认与常态同图，按下态用编辑器颜色区分）。字段按需填，缺失自动跳过；只换内容，不控制显隐。
    Contents = {
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 4 项：按钮（按下/常态同图，按下态用编辑器颜色区分）
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643901825073557"),
          btnNormal = { "23_ImagePreset_181443359919190", "23_ImagePreset_181441611429037", "23_ImagePreset_181441068320999" },
          btnPressed = { nil, nil, nil } },
        -- 第 5 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643902239482253"),
          imgs = { "23_ImagePreset_181444995847832", "23_ImagePreset_181443883931870", "23_ImagePreset_181444348767246" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 6 项：图片（3 语图）— 批量多语言图片组件之一
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643900634118681"),
          imgs = { "23_ImagePreset_181442355849755", "23_ImagePreset_181441324428374", "23_ImagePreset_181443214888209" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 7 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643899615420209"),
          imgs = { "23_ImagePreset_181442321433406", "23_ImagePreset_181444498367442", "23_ImagePreset_181441331199460" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 8 项：按钮（3 语常态图；按下图留空=与常态同图）
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643902157912974"),
          btnNormal = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
          btnPressed = { nil, nil, nil } },
        -- 第 9 项：按钮（与第 8 项共用同一套 3 语常态图）
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643900548841233"),
          btnNormal = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
          btnPressed = { nil, nil, nil } },
        -- 第 10 项：按钮（3 语常态图；按下图留空=与常态同图）
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643898739648472"),
          btnNormal = { "23_ImagePreset_181443458813702", "23_ImagePreset_181441949218658", "23_ImagePreset_181442732666801" },
          btnPressed = { nil, nil, nil } },
        -- 第 11 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643898154950204"),
          imgs = { "23_ImagePreset_181443899621250", "23_ImagePreset_181441887422676", "23_ImagePreset_181443930627259" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 12 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643899035599435"),
          imgs = { "23_ImagePreset_181444518089899", "23_ImagePreset_181441061446238", "23_ImagePreset_181442862257922" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 13 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643900367799363"),
          imgs = { "23_ImagePreset_181443710686977", "23_ImagePreset_181441247688051", "23_ImagePreset_181442462909476" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 14 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643902125743307"),
          imgs = { "23_ImagePreset_181443174655495", "23_ImagePreset_181444410701814", "23_ImagePreset_181445186305841" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 15 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643898853137712"),
          imgs = { "23_ImagePreset_181441662718554", "23_ImagePreset_181442214848193", "23_ImagePreset_181443529994338" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 16 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643901871727548"),
          imgs = { "23_ImagePreset_181442751886466", "23_ImagePreset_181441929416032", "23_ImagePreset_181441993945772" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 17 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643900207729698"),
          imgs = { "23_ImagePreset_181442241803037", "23_ImagePreset_181443820347944", "23_ImagePreset_181442776036294" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 18 项：图片（3 语图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643899321563373"),
          imgs = { "23_ImagePreset_181445178467336", "23_ImagePreset_181441290735191", "23_ImagePreset_181444704242649" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 19 项：图片（3 语图）— 道具提示 02 位移(10) 登记控件 23643900333628969
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643900333628969"),
          imgs = { "23_ImagePreset_181443783028840", "23_ImagePreset_181443910718973", "23_ImagePreset_181441027321745" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 20 项：图片（3 语图）— 道具提示 03 充能(11)，同时是 UI.ChargeItemImg（充能块消除提示图）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643901123532648"),
          imgs = { "23_ImagePreset_181443187283701", "23_ImagePreset_181442698241599", "23_ImagePreset_181443060841879" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 21 项：图片（3 语图）— 道具提示 04 落石(12)，同时是 UI.StoneImg / UI.ShiftImg2（共用同一控件）
        { txt = nil, texts = { nil, nil, nil },
          img = ci("1_CreativeInstance_23643899521674335"),
          imgs = { "23_ImagePreset_181443238290613", "23_ImagePreset_181444532518774", "23_ImagePreset_181444569072640" },
          btn = nil, btnNormal = { nil, nil, nil }, btnPressed = { nil, nil, nil } },
        -- 第 22~24 项：按钮（3 个按钮共用同一套 3 语常态图，与第 8/9 项相同；按下图留空）
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643900012158637"),
          btnNormal = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
          btnPressed = { nil, nil, nil } },
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643899828974623"),
          btnNormal = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
          btnPressed = { nil, nil, nil } },
        { txt = nil, texts = { nil, nil, nil }, img = nil, imgs = { nil, nil, nil },
          btn = ci("1_CreativeInstance_23643901829603942"),
          btnNormal = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
          btnPressed = { nil, nil, nil } },

        -- ===== 文本类多语言（zh / en / ar）=====
        -- 加载中...（LoadingScreen 上的进度提示）
        { txt = ci("1_CreativeInstance_23643901113237865"),
          texts = { "加载中...", "Loading...", "جارٍ التحميل..." } },
        -- 积分（2 处位置）
        { txt = ci("1_CreativeInstance_23643901167196824"), texts = { "积分", "Points", "النقاط" } },
        { txt = ci("1_CreativeInstance_23643900715792746"), texts = { "积分", "Points", "النقاط" } },
        -- 按最高胜场排名（排行榜标题）
        { txt = ci("1_CreativeInstance_23643902159186511"),
          texts = { "按最高胜场排名", "Ranked by Most Wins", "الترتيب حسب عدد الانتصارات" } },
        -- 排行榜表头：排名 / 玩家 / 胜场
        { txt = ci("1_CreativeInstance_23643901260048011"), texts = { "排名", "Rank", "الترتيب" } },
        { txt = ci("1_CreativeInstance_23643898175211101"), texts = { "玩家", "Player", "اللاعب" } },
        { txt = ci("1_CreativeInstance_23643899342953250"), texts = { "胜场", "Wins", "الانتصارات" } },
        -- 声音面板：背景音乐 / 音效
        { txt = ci("1_CreativeInstance_23643901309094119"), texts = { "背景音乐", "Background Music", "موسيقى الخلفية" } },
        { txt = ci("1_CreativeInstance_23643900821062855"), texts = { "音效", "Sound Effects", "المؤثرات الصوتية" } },
        -- 等待对方选择（技能选择阶段 WaitHint）
        { txt = ci("1_CreativeInstance_23643901392096015"), texts = { "等待对方选择", "Opponent Choosing...", "الخصم يختار..." } },
        -- 技能（2 处位置）
        { txt = ci("1_CreativeInstance_23643902310960369"), texts = { "技能", "Skill", "مهارة" } },
        { txt = ci("1_CreativeInstance_23643902199510857"), texts = { "技能", "Skill", "مهارة" } },
    },
}

-- ===================== 头像组件（对局 HUD：我方 / 对方 头像显示） =====================
-- 开局从 AvatarPresets 中随机分配；2 名玩家时洗牌分配保证两者头像不同。
TetrisConfig.AvatarUI = {
    -- 头像框（容器组件）：若为图片控件也会被填图，非图片则忽略
    -- SelfAvatar = ci("1_CreativeInstance_23643899970464328"),  -- 我方头像组件
    -- OppAvatar  = ci("1_CreativeInstance_23643902263045933"),  -- 对方头像组件（你给的顺序为 对方/我方）
    -- 头像 icon（实际显示头像图片的子控件）
    SelfAvatarIcon = ci("1_CreativeInstance_23643901196455156"),  -- 我方头像 icon 组件
    OppAvatarIcon  = ci("1_CreativeInstance_23643899284925003"),  -- 对方头像 icon 组件（顺序同上为 对方/我方）
    -- 头像图片候选池（AssetRef 图片键）：开局随机分配，真人/AI 都从这里取；2 人时保证双方不同。
    -- 注：下方第 2、3 项当前为同一张图(181444908600059)，系重复录入；AssignAvatars 已去重，
    --      故实际可用为 4 张。如你确实想要 5 张不同的，把第 3 项换成另一张图的键即可。
    AvatarPresets = {
        "23_ImagePreset_181443134637078",
        "23_ImagePreset_181442580203129",
        "23_ImagePreset_181444908600059",
        "23_ImagePreset_181442334583358",
        "23_ImagePreset_181441512885511",
    },
    -- [AI] 单人三档 AI 对手头像（head_ai_0/1/2），按难度 key 取用。
    -- 注意：这 3 个 key 必须经 WOW Editor 注册并 update preset 进入 AssetRef，
    -- 否则 ClientUI:Image 内部 AssetRef[key] 为 nil，头像不会换。
    AIAvatarKeys = {
        Easy   = "23_ImagePreset_181442230665639",   -- head_ai_0
        Normal = "23_ImagePreset_181444571162087",   -- head_ai_1
        Hard   = "23_ImagePreset_181443193193093",   -- head_ai_2
    },
}

-- ===================== 选完技能后隐藏的场景对象 =====================
-- 任意玩家点完技能即隐藏这些「场景对象」（CreativeInstance key），全程只执行一次。
-- 与 UI 控件不同，场景对象用 InstanceAPI.ToggleInstanceVisible(uuid, false) 隐藏（影响全体玩家，无需按玩家重复）。
TetrisConfig.HideAfterSkill = {
    "1_CreativeInstance_23643898160458360",
    "1_CreativeInstance_23643900034986535",
}

-- ===================== 选完技能后显示的 HUD =====================
-- 与 HideAfterSkill 相反：这些 UI 实例（CreativeInstance key）在「选完技能、显示 loading 时」
-- 一并 SetWidgetVisible(true) 给全体真人，作为游戏内 HUD。游戏开始后保持显示，不在隐藏 loading 时关闭。
TetrisConfig.ShowHudAfterSkill = {
    "1_CreativeInstance_23643901302086725",
}

-- ===================== 游戏提示文本（通用飘字） =====================
-- 任意提示（扔垃圾 / 被扔垃圾 / 技能就绪等）写入该文本，显示 HintDuration 秒后自动隐藏。
TetrisConfig.HintText = ci("1_CreativeInstance_23643900239436700")
-- Loading 加载界面：开局与「选技能后对象生成」期间显示的遮罩控件
TetrisConfig.LoadingScreen = ci("1_CreativeInstance_23643899809238462")
-- Loading 进度条：loading 显示期间 LoadingTime 秒内从 0 填充到 100%
TetrisConfig.LoadingProgress = ci("1_CreativeInstance_23643899128297494")
-- 启动前遮挡图：从显示「开始界面」起盖住画面，直到 loading 隐藏（进入对局）才隐藏；重开回开始界面会再次显示。
-- 把下面的 FILL 占位换成你在 UI Editor 新放图片的 InstanceUUID；未放置时 ci() 返回 nil，显隐逻辑自动跳过。
TetrisConfig.PreStartCover = ci("1_CreativeInstance_23643901701447055")
-- Loading 持续时间（秒）：初始遮罩超时隐藏、对象生成期 loading 到时、以及进度条填充动画时长。
-- 三处共用此值，改这一项即可统一调整 loading 节奏。默认 1 秒。
-- [客户端资源面板] 开始界面已做成 UMG 资源（start），由客户端本地加载生成；
-- 2026-11-29 换用 51_UMGPreset_CustomAsset（资源中心 UMG，首次使用下载），
-- 走与其它新面板（押注/签到/结算）相同的 PanelClientKey + ClientLoadUMGResAsync 加载路径。
-- key 为 nil/未注册时自动回退到 SkillSelect.StartPanel/StartBtn 预置面板。
TetrisConfig.StartScreen = {
    PanelClientKey = "51_UMGPreset_CustomAsset-3-6692-f78f2649cb095d4a91c7a0051dafcd58425256c1e93bf69ec0b850b83ed84192",
    -- 开始界面三语图片：控件名 → {zh, en, ar} 的 ImagePreset key。
    -- 当前只登记「开始游戏」按钮；标题图不做多语言，其余 startbtn_* 待提供 key 后填入即可生效。
    LangImages = {
        startpanel_startbtn = {
            "23_ImagePreset_181443359919190", "23_ImagePreset_181441611429037", "23_ImagePreset_181441068320999",
        },
    },
    -- 按钮说明文本三语 {zh, en, ar}：控件名 → 文案。切语言时由 StartPanelClient:RefreshLang 重刷。
    LabelTexts = {
        text_0   = { "排行榜", "Ranking",  "الترتيب" },
        text_1   = { "语言",   "Language", "اللغة" },
        text_2   = { "帮助",   "Help",     "مساعدة" },
        text_3   = { "声音",   "Sound",    "الصوت" },
        text_zb  = { "装扮",   "Dress Up", "الزي" },
        text_qd  = { "签到",   "Check In", "تسجيل الدخول" },
        text_cj  = { "成长",   "Growth",   "النمو" },
    },
    -- [StartUI] tip_text：对手已点「开始游戏」时我方显示（三语 {zh,en,ar}），默认隐藏。
    WaitingText = { "对方正在等待开始", "Opponent is waiting to start", "الخصم ينتظر البدء" },
}
-- [客户端资源面板] 押注界面（新结构：yazhupanel > bg/dou_back(dou_value,dou,dou_title)/group_0..3/
-- title/yes/df_dou_title/df_dou_value/tip_0/tip_1/mask(mask_tip)）。
-- 真人对战：点开始 → 押注界面（跳过 AI 难度）→ 选 0/100/200/500 → yes 确认 → 双端押注齐 → 成功提示 1s → 技能选择。
TetrisConfig.Yazhu = {
    PanelClientKey = "51_UMGPreset_CustomAsset-3-8051-230cc338ff2d297c9a97a93250e08c343a0362a8deb002bee56385755d083e68",
    -- 4 个押注选项金额（与 group_0..3 一一对应，value_X 写代码写入）
    Options = { 0, 100, 200, 500 },
    DefaultAmount = 100,             -- 余额 >= 100 时默认押 100，否则默认押 0
    SuccessShowSec = 1.0,            -- 双方押注齐后「成功押注XXX」显示时长
    -- mask_tip 文案（三语，%d 用 string.format 填押注额）
    MaskTexts = {
        waiting = { "等待对方押注", "Waiting for opponent's bet", "في انتظار رهان الخصم" },
        success = { "成功押注%d", "Bet %d placed", "تم الرهان %d" },
    },
    -- title/dou_title/df_dou_title 是文本控件（非图片）；yes 是按钮文本（SetButtonText）
    TitleTexts = { "押注", "Bet", "رهان" },
    ConfirmTexts = { "确认", "Confirm", "تأكيد" },
    DouTitleTexts = { "余额", "Balance", "الرصيد" },
    OppTitleTexts = { "对方押注", "Opponent Bet", "رهان الخصم" },
    -- df_dou_value：对方尚未上报押注时显示该文案；已押则直接写金额
    OppWaitingTexts = { "对方正在押注", "Opponent is betting", "الخصم يراهن" },
    -- tip_0/tip_1 文案（三语，%d 填本机选中的押注额）
    WinTexts = { "赢  +%d", "Win  +%d", "فوز  +%d" },
    LoseTexts = { "输  -%d", "Lose  -%d", "خسارة  -%d" },
    -- 三语图：控件名 → {zh,en,ar} 的 ImagePreset key；yes/select_X 走按钮图，其余走图片。
    LangImages = {},
}

-- [客户端资源面板] 签到界面 qiandaopanel（累计七日，本期只展示）。
TetrisConfig.SignInUI = {
    PanelClientKey = "51_UMGPreset_CustomAsset-3-10054-be0f50146eec5be805c227904f06a9d52980967bb0437a85cc1882af7ceb7300",
}

-- [客户端资源面板] 结算界面 endpanel（新结算 UMG）。3局2胜：回合结算显示胜局数、最终结算显示豆数增减。
TetrisConfig.SettleUI = {
    PanelClientKey = "51_UMGPreset_CustomAsset-3-3478-ecaaaed3eda0bcc43364650ea256bee2280cf171104a2cb29b001c267f9ac17d",
    -- 文案三语 {zh,en,ar}：title_0/title_1 固定；title_2 与按钮文字随回合/最终切换
    TitlePlayer = { "玩家",     "Player",      "لاعب" },
    TitleScore  = { "积分",     "Points",      "النقاط" },
    TitleWins   = { "获胜局数", "Wins",        "مرات الفوز" },
    TitleBeans  = { "豆数",     "Beans",       "الفاصولياء" },
    BtnNext     = { "开始下一局", "Next Round", "ابدأ الجولة التالية" },
    BtnBack     = { "返回",     "Back",        "رجوع" },
}

-- [客户端资源面板] 成长界面 chengzhangpanel（成就 11 项/每页 3 项 + 等级 10 级/每页 4 项，本期只展示）。
TetrisConfig.AchievementUI = {
    PanelClientKey = "51_UMGPreset_CustomAsset-3-16026-1a2ff1f76bb85db327919be1a6fd05df9a537047a53acd7fb3684171003a9c64",
}

-- 客户端动态 UMG 面板层级：数值越大越靠前；开始界面 < 浮层面板 < loading 遮罩 < 对方退出提示。
TetrisConfig.UILayers = {
    Start   = 100,
    Panel   = 200,
    Modal   = 250,
    Loading = 300,
    Quit    = 400,
}
-- [客户端资源面板] 对方退出提示 quittipa（QuitPanelClient 本地动态加载，最高层）
TetrisConfig.QuitPanel = {
    ClientPanelKey = "51_UMGPreset_CustomAsset-3-692-5e022f2aa360d6129e8889c50067cc9a7bb383dfa3ba7fe73989e5afe1a81496",
    TextName = "masktext",
    -- 1=zh / 2=en / 3=ar，与 Tetris.Lang 存档取值一致
    Texts = { "对方已退出游戏", "Opponent has left the game", "لقد غادر الخصم اللعبة" },
}
-- [客户端资源面板] 真人对战「对方已点开始游戏」确认弹窗：一端点开始，另一端弹出本面板。
-- 5 个控件：title / tip / btn_yes / btn_no / num；num 从 CountdownFrom 每秒倒数到 0，
-- 到 0 仍未选择则自动走 btn_yes（等同直接点「开始游戏」）；btn_no 只关闭面板。
TetrisConfig.OpponentStartPanel = {
    ClientPanelKey = "51_UMGPreset_CustomAsset-3-2216-2a01470eaadb78ce89ff49d802f90f6ae38843f8de76758f5c02108e57baab37",
    Layer = "Modal",             -- UILayers 名称，高于开始界面
    CountdownFrom = 5,           -- num 起始数字（倒数到 0）
    TickSec = 1.0,               -- 每秒一步：5→4→3→2→1→0
    AutoAgreeDelay = 0.25,       -- 显示 0 后延迟自动同意，保证玩家能看到 0
    TextName = {                 -- UMG 内实际子控件名（可在编辑器改名后同步这里）
        title = "title", tip = "tip", num = "num",
        yes = "btn_yes", no = "btn_no",
    },
    Texts = {                    -- 1=zh / 2=en / 3=ar
        title = { "对方已进入对局", "Opponent has entered the match", "لقد دخل الخصم المباراة" },
        tip   = { "对局即将开始", "The match is about to begin", "ستبدأ المباراة قريباً" },
        yes   = { "立即开始", "Start Now", "ابدأ الآن" },
        no    = { "拒绝", "Reject", "رفض" },
    },
}
-- [客户端资源面板] 解锁确认弹窗，由客户端本地加载生成
TetrisConfig.UnlockConfirm = {
    ClientPanelKey = "52_UMGCanvasPreset_23643900750496476",
}
-- [客户端资源面板] 装扮界面，由客户端本地加载生成；
-- key 为 nil/未注册时回退旧场景预置 UI（CreativeInstance 的面板）。
TetrisConfig.DressUI = {
    ClientPanelKey = "52_UMGCanvasPreset_23643901310651873",
}
-- [客户端资源面板] 排行榜界面已做成 UMG 资源（rankpanel），由客户端本地加载生成；
-- key 为 nil/未注册时自动回退到上方预置 Config.Leaderboard.Panel 面板。
TetrisConfig.RankScreen = {
    ClientPanelKey = "52_UMGCanvasPreset_23643901101532421",
}
-- [客户端资源面板] loading 界面已做成 UMG 资源（loading），由客户端本地加载生成；
-- key 为 nil/未注册时自动回退到上方预置 LoadingScreen/LoadingProgress 面板。
TetrisConfig.LoadingPanel = {
    ClientPanelKey = "52_UMGCanvasPreset_23643902236351999",
}
TetrisConfig.LoadingTime = 3
TetrisConfig.HintDuration = 2   -- 提示显示时长（秒），到点自动隐藏

-- ===================== AI 对手（单人模式） =====================
-- 单人时：第 2 块盘（无人类玩家的旁观盘）改为 AI 自动对战。
-- AI 自动选最优落点（朝向 + 列）、让方块自然下落、蓄满后自动放技能，并与人类互发垃圾。
-- 单人开局先弹「AI 难度选择面板」(PanelKey + 3 个难度按钮)，选完写入 match.aiDifficulty，
-- 落到 AI 盘 g.aiQuality（见 TetrisAI.bestMove 的 quality 参数：越低越易乱下、越弱）。
TetrisConfig.AI = {
    Enabled = true,        -- 单人模式把空盘变成自动机器人对手
    FreeLook = true,       -- AI 在场时人类不锁定相机，便于观察双方盘面

    -- 单人 AI 难度选择界面（控件需在编辑器 UI Editor 预放置，UUID 填这里）
    PanelKey = ci("1_CreativeInstance_23643900886574000"),  -- AiPanel：AI 难度选择容器面板
    BtnEasy   = ci("1_CreativeInstance_23643900012158637"),  -- 难度按钮：简单
    BtnNormal = ci("1_CreativeInstance_23643899828974623"),  -- 难度按钮：普通
    BtnHard   = ci("1_CreativeInstance_23643901829603942"),  -- 难度按钮：困难

    -- [客户端资源面板] AI 难度选择界面：CanvasPreset，由客户端 ClientLoadUMGResAsync 加载生成
    PanelClientKey = "51_UMGPreset_CustomAsset-3-2065-b1267d1089821aa3b486276c36e542fa61a222a99351911d95de9cfe894c9533",
    -- 三语图：控件名 → {zh, en, ar} 的 ImagePreset key（img=SetImageContent，btn=SetButton*Image）
    -- 按钮沿用 LangUI.Contents 第22~24项那套三语图；标题/背景三语图由用户提供。
    LangImages = {
        aipanel_title  = { "23_ImagePreset_181443174655495", "23_ImagePreset_181444410701814", "23_ImagePreset_181445186305841" },
        aipanel_back_0 = { "23_ImagePreset_181443899621250", "23_ImagePreset_181441887422676", "23_ImagePreset_181443930627259" },
        aipanel_back_1 = { "23_ImagePreset_181444518089899", "23_ImagePreset_181441061446238", "23_ImagePreset_181442862257922" },
        aipanel_back_2 = { "23_ImagePreset_181443710686977", "23_ImagePreset_181441247688051", "23_ImagePreset_181442462909476" },
        ["选择难度1"] = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
        ["选择难度2"] = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
        ["选择难度3"] = { "23_ImagePreset_181442823934602", "23_ImagePreset_181443015301493", "23_ImagePreset_181441210110636" },
    },

    -- 各难度对应的 AI 落子质量（0~1）：1=始终最优（困难）；越低越常以随机落点代替最优（越弱）。
    -- 影响 AI 强度，不影响下落速度（速度由重力区间决定）。
    -- Name：该难度 AI 在结算/对局中显示的角色名（玩家盘显示真实玩家名，AI 盘显示此名）。
    -- 多语言：Name = {zh, en, ar}，顺序与 LangKeys 一致；取名字用 TetrisClient:GetAIName() 按当前语言解析。
    DefaultDifficulty = "Normal",
    -- ===== 单人初始盘面：3 个配置位置（Easy / Normal / Hard）=====
    -- 仅单人 AI 模式生效：真人与 AI 双方盘都按所选难度预填；双人 PVP 完全不预填（空盘开局）。
    -- 字段：Enabled=是否预填；AutoClearOnStart=开局无分消除预填满行（双方一致）；
    -- Rows=数组(索引1=顶行)；ByRow=字典 {[row]=字符串}，行号 1=顶、Board.Rows=20=底。
    -- 字符串每字符一列：'.'=空，'1'~'7'=方块色，'8'=垃圾块，'9'~'12'=道具块；避免占用顶部 1~4 行（spawn 区）。
    -- 三份的 ByRow 由用户自行填写，直接改各自的 ByRow 即可。
    -- FallInterval：单人打 AI 时【真人盘】的逐格下落间隔（秒，越小越快）：简单0.8 / 普通0.3 / 困难0.1。
    -- AIFallInterval：单人打 AI 时【AI 盘】的逐格下落间隔（秒）：简单0.8 / 普通0.22 / 困难0.05。
    -- 两块盘分开配置；双人对战没有难度选择，双方都走 Timing.GravityIntervalByLevel（原速 0.8）。
    DifficultyLevels = {
        Easy = {
            Quality = 0.55,
            FallInterval = 0.8,
            AIFallInterval = 0.8,
            Name = { "小白", "Beginner", "مبتدئ" },
            InitialLayout = {
                Enabled = true, AutoClearOnStart = true, Rows = nil,
                ByRow = { [20] = "1111111.11" },
            },
        },
        Normal = {
            Quality = 0.80,
            FallInterval = 0.3,
            AIFallInterval = 0.22,
            Name = { "强敌", "Strong Opponent", "خصم قوي" },
            InitialLayout = {
                Enabled = true, AutoClearOnStart = true, Rows = nil,
                ByRow = { [20] = "1111111.11", [19] = "1111111.11" },
            },
        },
        Hard = {
            Quality = 1.00,
            FallInterval = 0.1,
            AIFallInterval = 0.05,
            Name = { "大师", "Master", "خبير" },
            InitialLayout = {
                Enabled = true, AutoClearOnStart = true, Rows = nil,
                ByRow = { [20] = "1111111.11", [19] = "1111111.11", [18] = "1111111.11", [17] = "1111111.1." },
            },
        },
    },
}

-- 单人按难度 key 取初始盘面配置；双人/未知难度返回 nil（=不预填）。双端共享此函数。
function TetrisConfig.GetInitialLayout(key)
    local levels = TetrisConfig.AI and TetrisConfig.AI.DifficultyLevels
    local level = (key ~= nil and levels and levels[key]) or nil
    if type(level) ~= "table" then return nil end
    local cfg = level.InitialLayout
    if type(cfg) ~= "table" or not cfg.Enabled then return nil end
    return cfg
end

-- 是否为已配置的单人 AI 难度档位（只认档位存在，不受 InitialLayout 开关影响）。
function TetrisConfig.IsDifficultyKey(key)
    local levels = TetrisConfig.AI and TetrisConfig.AI.DifficultyLevels
    return type(levels) == "table" and type(key) == "string" and type(levels[key]) == "table"
end

-- 单人按难度 key 取真人盘逐格下落间隔（秒）：Easy=0.8 / Normal=0.3 / Hard=0.1。
-- 双人/未知难度返回 nil，此时走 Timing.GravityIntervalByLevel（原速 0.8）。
function TetrisConfig.GetHumanFallInterval(key)
    local levels = TetrisConfig.AI and TetrisConfig.AI.DifficultyLevels
    local level = (key ~= nil and levels and levels[key]) or nil
    local v = level and tonumber(level.FallInterval)
    if v and v > 0 then return v end
    return nil
end

-- 单人按难度 key 取 AI 盘逐格下落间隔（秒）：Easy=0.8 / Normal=0.22 / Hard=0.05。
-- 双人/未知难度返回 nil，此时 AI 盘回退 Timing.GravityIntervalByLevel（原速 0.8）。
function TetrisConfig.GetAIFallInterval(key)
    local levels = TetrisConfig.AI and TetrisConfig.AI.DifficultyLevels
    local level = (key ~= nil and levels and levels[key]) or nil
    local v = level and tonumber(level.AIFallInterval)
    if v and v > 0 then return v end
    return nil
end

-- ===================== 结算界面 =====================
-- 一方失败 / 时间到 / 提前触发 时，给全体玩家弹出结算面板并显示分数。
-- 面板与文本控件需在编辑器 UI Editor 预放置，把 InstanceUUID 填到这里（与上面的 ci() 同源）。
TetrisConfig.Settle = {
    Enabled = true,
    PanelKey = ci("1_CreativeInstance_23643902119497962"),   -- 结算面板（父级 Widget，SetWidgetVisible 控制显隐）    
    P1Score = ci("1_CreativeInstance_23643899546295419"),  -- 玩家1 分数文本控件
    P2Score = ci("1_CreativeInstance_23643901135143270"),  -- 玩家2 分数文本控件
    WinnerLabel = ci("1_CreativeInstance_23643900539144808"),  -- 胜者ID 文本控件
    -- 结算整句格式（zh/en/ar，顺序与 LangKeys 一致）：%s 占位符依次为「名字、分数」/「胜者名」。
    -- 分数用 %s（tostring 后再格式化），避免 nil 走 %d 在沙箱里报错。
    ScoreFormat  = { "%s 分数: %s", "%s Points: %s", "%s النقاط: %s" },
    WinnerFormat = { "胜者: %s",    "Winner: %s",    "الفائز: %s" },
    TimeLimitSec = 0,     -- 对局时间上限（秒）；0 = 不限时（仅在「一方失败」时结束）
    -- 结束游戏 API：仅「提前触发结算」时调用（自然结束已走引擎流程，不调用）。
    -- 需填一个 function(match) 函数，内部调用引擎「结束游戏」接口；未填时回退 match:Stop()（触发 OnRoundEnd）。
    -- 例：EndGameCall = function(match) Game:EndGame() end
    EndGameCall = nil,
    ExitBtn    = ci("1_CreativeInstance_23643898739648472"),   -- 结算界面「结束游戏」按钮：点击执行 GameOutcomeAPI.SetRoundGameEnd(true)

    -- 引擎胜负上报：把每队的输赢告诉引擎（GameOutcomeAPI.SetTeamRoundOutcome），并推送分数（BattleDataAPI.SetPlayerIntegral）。
    -- 关闭后只走自建结算面板，引擎不知道谁赢谁输（影响官方结算/排名/MVP）。
    ReportOutcome = true,
    -- OutcomeType 取值：引擎桩只标注为 "Win/loss status"，本地未给枚举，需向编辑器/平台确认具体值。
    -- 默认按常见约定填 1=胜 2=负 3=平；若引擎要求枚举对象而非数字，改这里即可。
    OutcomeType = { Win = 1, Lose = 2, Draw = 3 },
}

-- ===================== 排行榜（胜利次数榜 + 欢乐豆榜） =====================
-- 使用引擎排行榜 Domain API（RankAPI，全局可直接调用）：
--   · RankType     = 胜场榜（CustomRank[Rank1]），最终结算胜者 +1；
--   · BeanRankType = 豆数榜（CustomRank[Rank2]），最终结算按服务端权威 Beans 提交。
--   · 两个榜都只在客户端打开排行榜时经 P5_RequestLeaderboard 拉取，本地不持久化。
-- 下方 UUID 均为「占位符」，请替换为编辑器里对应控件的真实 InstanceUUID（CreativeInstance 表的 key）。
TetrisConfig.Leaderboard = {
    RankType = "Rank1",            -- 胜场榜：CustomRank[RankType]（Rank1~Rank5）
    BeanRankType = "Rank2",        -- 豆数榜：CustomRank[BeanRankType]，与胜场榜分开
    Panel    = ci("1_CreativeInstance_23643899491022044"),  -- 排行榜面板（父级 Widget，整体显隐）【占位符】
    CloseBtn = ci("1_CreativeInstance_23643898643509751"),  -- 关闭按钮：点击隐藏 Panel【占位符】
    OpenBtn  = ci("1_CreativeInstance_23643900829394542"),  -- 打开排行榜按钮：点击拉取前十并显示 Panel
    -- 10 个「名次名字」文本控件（对应排名 1~10）
    NameText = {
        ci("1_CreativeInstance_23643901424354642"),
        ci("1_CreativeInstance_23643899797613861"),
        ci("1_CreativeInstance_23643899720537054"),
        ci("1_CreativeInstance_23643899914726166"),
        ci("1_CreativeInstance_23643898867319784"),
        ci("1_CreativeInstance_23643900468150134"),
        ci("1_CreativeInstance_23643900389663295"),
        ci("1_CreativeInstance_23643901695509631"),
        ci("1_CreativeInstance_23643898127140728"),
        ci("1_CreativeInstance_23643902196946070"),
    },
    -- 10 个「胜利数量」文本控件（与 NameText 一一对应）；第10个 UUID 缺失，暂留占位
    WinText = {
        ci("1_CreativeInstance_23643898566382304"),
        ci("1_CreativeInstance_23643900651930017"),
        ci("1_CreativeInstance_23643899212710441"),
        ci("1_CreativeInstance_23643899121421071"),
        ci("1_CreativeInstance_23643898759460289"),
        ci("1_CreativeInstance_23643901573291172"),
        ci("1_CreativeInstance_23643901598421050"),
        ci("1_CreativeInstance_23643900837876014"),
        ci("1_CreativeInstance_23643902214048815"),
        ci("1_CreativeInstance_23643898337195608"),
    },
}

-- ===================== 双人对战（经典对攻） =====================
-- 固定 2 名玩家：各自出生点前方一块棋盘，各自独立控制；
-- 消行给对手底部塞垃圾行，先顶出者判负（最后存活胜）。
TetrisConfig.Versus = {
    Enabled = true,
    -- 消 N 行 → 给对手发几行垃圾（按 cleared 行数索引；无对应档位按 0）。
    --   经典规则：1 行=0、2 行=1、3 行=2、4 行(Tetris)=4。
    GarbageTable = { [1] = 1, [2] = 3, [3] = 5, [4] = 7 },
    MaxPending = 30,   -- 待注入垃圾行上限（防止无限堆叠）
}

-- ===================== 场景标记对象（编辑器预放置的 CreativeInstance Actor） =====================
-- UUID 来自全局表 CreativeInstance（编辑器运行时注入），运行时按 key 动态取（不在加载期取，避免 nil）。
--   盘面与固定相机均以 SpawnPointKey（出生点装置）为唯一基准；CameraMarkerKey / SpawnMarkerKey 已废弃不再使用。
TetrisConfig.SceneObjects = {
    -- 出生点装置：玩家在此生成；棋盘在其前方 BoardForwardDistM 米处生成（来自全局表 CreativeInstance）。
    -- 盘面与固定相机均以该装置为唯一基准（CameraMarkerKey / SpawnMarkerKey 已废弃）。
    -- 出生点装置 1：第 1 名玩家在此生成，棋盘在其正前方 BoardForwardDistM 米处
    SpawnPointKey   = "1_CreativeInstance_23643902170822016",
    
    -- 出生点装置 2：第 2 名玩家在此生成（无第 2 人时该盘作为旁观盘渲染）
    SpawnPointKey2  = "1_CreativeInstance_23643899581850377",    
}

-- 出生点装置前方生成棋盘的距离（米，可配置）：棋盘中心 = 装置位置 + 世界 +Y(北) * 该值。
TetrisConfig.BoardForwardDistM = 32

-- 盘面左右偏移（米，沿盘面右向量 right，正=向玩家右手侧移）：与 BoardForwardDistM 垂直，仅平移不改朝向/前后。
TetrisConfig.BoardSideOffsetM = 0

-- 盘面相对玩家朝向的额外旋转（度，从上方俯视）：仅微调“盘心落点”方位（绕出生装置公转），不改盘面自身轴向。
-- 当前朝向源用角色 Actor 前向（pawn:GetActorForwardVector）；若盘面仍不正对，调此值：
--   盘偏右 → 给负值（逆时针转回正前）；盘偏左 → 给正值。例如偏右约 90° 先试 -90。
TetrisConfig.BoardYawOffsetDeg = 0

-- 盘面“自身轴向”翻转 180°：仅翻转盘面本地系（right/法线/旋转轴），盘心位置不变（不绕出生装置公转）。
-- 与 BoardYawOffsetDeg 的区别：后者会让盘面绕出生装置公转到背后；本开关让盘面留在原位、原地翻正。
-- 用于玩家始终看“背面”导致左右/旋转全部镜像时，置 true 即可看到正面（配合 PieceSpinSign=+1 与正常按键方向）。
TetrisConfig.BoardFlipAxis180 = true

-- 盘面整体离地高度（米）：棋盘底行距“出生点装置所在水平面”的间隙，越大盘面越悬空越高。
TetrisConfig.BoardHeightOffsetM = -8.5

-- ===================== [位置隔离] 对方盘虚拟位置（客户端本地推算） =====================
-- 新架构：每个客户端只拿服务端下发的「我方盘 basis」（生成点正前方 X 米），
-- 对方盘 basis 由客户端按此偏移在本地算出，不依赖另一个出生点装置 → 双方盘组各自隔离在各自出生点附近。
-- 偏移在「我方盘局部坐标系」里表示：
--   forward = 从我方盘面朝玩家的方向（= -盘面显示法线；对方盘放斜前方即 forward 分量 > 0）
--   right   = 我方盘面横向单位向量（服务端下发的 right）
--   Z       = 世界竖直方向（米）
-- 对方盘 origin = 我方盘 origin + forward*ForwardM + right*RightM + (0,0,ZM)
-- 对方盘 right  = 我方盘 right（两盘平行，不旋转）
-- 【待填】以下 3 个值由用户提供具体米数后写死；当前为占位默认，实跑后可微调。
TetrisConfig.OpponentBoardOffset = {
    ForwardM = 8,    -- 沿盘面 forward（朝玩家方向）偏移米数（占位默认，待用户提供）
    RightM   = 10,   -- 沿盘面 right（右手侧）偏移米数（占位默认，待用户提供）
    ZM       = 0,    -- 世界竖直方向偏移米数（占位默认）
}

-- 固定相机（玩家自身第三人称相机）参数：
TetrisConfig.Camera = {
    PlayerToBoardM = 22,  -- 占位：玩家站位到盘面水平距离（SetCameraOffset 方案暂未用）
    CamBackM = 3,         -- 相机在玩家身后的退后距离（米，SetCameraDistance）
    OffsetXM = 0,         -- 新方案：盘已在玩家正前方，相机默认看向盘心；X 偏移通常设 0（前/后微调）
    OffsetYM = 0,         -- Y 偏移通常设 0（左/右微调）
    OffsetZM = 0,         -- Z 偏移：相机相对默认位的上下（米）；想俯视盘面上方设正值，想仰视设负值
    ZExtraM = 0,          -- 兼容旧名（被 OffsetZM 优先读取）
    LockMovement = false, -- 是否锁定玩家移动（固定位置，仅供观战）—— 临时去掉限制：允许玩家自由移动
    LockRotation = false,  -- 是否锁定摄像机旋转（玩家无法自由转视角，始终看向盘心）—— 临时去掉限制：允许自由转视角
}

-- ===================== 调试 =====================
TetrisConfig.Debug = {
    PrintBoardBounds = false,  -- Build 完成后打印盘面世界坐标范围
    PrintGrid = false,        -- 每次刷新打印期望显隐的字符画（排查行列映射用，较刷屏）
    DumpCellStatus = false,    -- 逐行打印 已创建/当前显示/期望显示，定位“生成了但被隐藏”或“没生成”
    ShowPieceInfo = false,    -- 每次生成新下落方块时上屏（已改由 HUD 显示分数，默认关闭避免刷屏）
    ShowPieceInfoPopup = false, -- false = 聊天框(SendQuickMenuMessage)；true = 屏幕弹窗(SendBattlePopupMessage)
    ShowGameOverInfo = false,  -- 结束时上屏结算
    PrintGarbage = false,     -- 对战：打印发/收垃圾行日志
    DropDbg = false,           -- 下落时每 15 帧打印所有子块实际坐标 vs 预期坐标（[Tetris][DropDbg]）
    LockDbg = false,           -- 锁定加分调试：打印哪块盘(玩家/对手)在 lockPiece 加分，以及对手分控件是否写入成功
    MirrorAISkill = false,     -- 调试：AI 对手的所选技能强制与真人玩家一致（便于双侧对照测试技能效果）
    AIAutoCast = true,         -- 调试：AI 攒满 power 后立即自动施放技能（默认 true 沿用现有 AI 行为；设 false 可关闭 AI 自动施放，便于对照）
}

-- ===================== 噗哟噗哟（四消）玩法 =====================
-- 复用 Tetris 的渲染几何（Render）与场景标记（SceneObjects：出生点装置），
-- 不重复定义盘面定位逻辑；仅描述 Puyo 专属参数。
TetrisConfig.Puyo = {
    Board = { Cols = 6, Rows = 12 },   -- classic 6×12
    Colors = 4,                        -- 颜色数（预留 5 色扩展）
    BlockScale = 0.5,                  -- 噗哟彩色方块模型缩放（独立于俄方块；模型偏大就调小，如 0.8/0.5）
    PairSpinSign = 1,                  -- 旋转方向符号（对齐数据层 CW）
    GravityInterval = 0.8,             -- 重力下落间隔（秒）
    -- 连锁计分（chain 倍数）
    ChainBonus = { [1] = 10, [2] = 30, [3] = 70, [4] = 120, [5] = 200 },
    ShowGhost = false,                 -- 幽灵（落点预览）对子（false = 关闭盘面落点预览）
    -- 消除动画时序（分步骤：停顿 → 回收+特效 → 等特效完 → 下落）
    ClearPauseSec = 0.35,                       -- 消除前停顿（秒）：先等待 x 秒，方块仍可见
    ClearEffectKey = "13_EffectPreset_100021",  -- 消除特效资源 Key（AssetRef；编辑器注册并 update preset）
    ClearEffectDuration = 0.5,                  -- 特效播放时长（秒）：等特效播完再执行下落
    ClearEffectScale = { X = 1.0, Y = 1.0, Z = 1.0 },     -- 特效缩放
    ClearEffectOffset = { X = 0, Y = 0, Z = 0 },         -- 特效位置额外偏移（米）
    PreviewSideCells = 9,              -- 预览区与盘面间距（沿盘面右向量外移的格数）
    -- 4 色方块模型（SetStaticMesh 换色用）：编辑器已注册的 CreativeAsset。
    BlockMesh = {
        [1] = "50_CreativeAsset_119799555",
        [2] = "50_CreativeAsset_115405987",
        [3] = "50_CreativeAsset_114457864",
        [4] = "50_CreativeAsset_118057836",
    },
    -- 复用 Tetris 的渲染与场景资源（盘面对齐/对象池/出生点）
    Render = TetrisConfig.Render,
    SceneObjects = TetrisConfig.SceneObjects,
}

-- ===================== 音频控制（音效音量 / 背景音乐音量） =====================
-- 引擎 AudioAPI 没有全局音量接口，音量只能每次 PlayAudio 时按 Volume(0~1) 传入；
-- 本模块据此维护 SFX/BGM 两套音量，并在改 BGM 音量时"停了重播"以套用。
TetrisConfig.Audio = {
    -- 默认 BGM 的 SoundPreset 资源键（在 vscode 插件注册的预设 Key）。
    BGMId = "19_SoundPreset_181437779376545",
    -- 按 AI 难度切换的 BGM（共 3 个文件）。当前先用默认占位，后续替换为各自的 SoundPreset Key；
    -- 取值键为 TetrisMatch.aiDifficulty（"Easy"/"Normal"/"Hard"），非 AI 对局(-1)走默认 BGMId。
    DifficultyBGM = {
        Easy   = "19_SoundPreset_181437779376545",   
        Normal = "19_SoundPreset_181439165202430",   
        Hard   = "19_SoundPreset_181437739478113",   -- 占位（后续替换）
    },
    Step = 0.1,   -- 每次点击增减幅度（0.1 = 10%，0~1 共 10 档）
    -- 事件音效（胜利 / 失败 / 方块落地锁定 / 释放技能）：资源键为 SoundPreset Key（经 AssetRef 解析）。
    -- nil 时对应音效自动跳过；音量乘音效音量 GetSFXVolume。
    Sounds = {
        Win   = "19_SoundPreset_181439672508467",  -- 胜利音效
        Lose  = "19_SoundPreset_181436843579026",  -- 失败音效
        Lock  = "19_SoundPreset_181437772959480",  -- 方块落地锁定音效
        Skill = "19_SoundPreset_181437151818414",  -- 释放技能音效（OnBtnSkill 消耗 power 后播放）
    },
}

-- 声音控制面板：5 个按键 + 打开入口 + 可选音量百分比文本。
-- 以下 UUID 均为编辑器 UI Editor 中预放置的控件，按 CreativeInstance 全局表取（未放置则对应项为 nil → 自动跳过）。
--   PanelKey      面板容器（承载 5 个按键与文本）
--   BtnClose     关闭（仅收起面板，不改音量）
--   BtnBgmDown/Up 减少/增加 背景音乐音量
--   BtnSfxDown/Up 减少/增加 音效音量
--   OpenBtn      打开声音面板的入口按钮（放在开始界面或常驻 HUD 上，由你决定）
--   BgmText/SfxText 显示当前音量百分比的文本（可选，未放置则跳过）
TetrisConfig.SoundSettings = {
    Enabled = true,    -- 开关：控件已放置，启用本面板
    -- [客户端资源面板] 声音界面已做成 UMG 资源（audiopanel），点击入口时由客户端本地加载生成。
    -- 在 WOW Editor 注册该 UMG/UMGCanvas + update preset 后，把 AssetRef key 填到这里；
    -- key 为 nil/未注册时自动回退到下方预置 CustomUI 面板。
    ClientPanelKey = "52_UMGCanvasPreset_23643900678115017",
    PanelKey = ci("1_CreativeInstance_23643901336117929"),   -- 面板容器
    BtnClose = ci("1_CreativeInstance_23643899277285886"),   -- 关闭（仅收起面板，不改音量）
    BtnBgmDown = ci("1_CreativeInstance_23643900208512335"), -- 减少 背景音乐音量
    BtnBgmUp   = ci("1_CreativeInstance_23643900508509317"), -- 增加 背景音乐音量
    BtnSfxDown = ci("1_CreativeInstance_23643901685117635"), -- 减少 音效音量
    BtnSfxUp   = ci("1_CreativeInstance_23643899927873497"), -- 增加 音效音量
    OpenBtn = ci("1_CreativeInstance_23643902006366678"),   -- 打开/重新打开面板入口（开始界面上的按钮）
    GameOpenBtn = ci("1_CreativeInstance_23643899862601205"),                                      -- 游戏界面内的「打开声音面板」入口按钮（占位，待编辑器放置后填 UUID；与操作按钮同时机显示/隐藏）
    BgmText = ci("1_CreativeInstance_23643902335526508"),    -- BGM 音量百分比文本
    SfxText = ci("1_CreativeInstance_23643900218483727"),    -- 音效音量百分比文本
}

-- ===================== 换皮（四类皮肤实际生效配置） =====================
-- 资源当前全部为【占位】：沿用已在活动工程 AssetRef 注册的 ImagePreset / CreativeAsset 键，
-- 后续在 WOW Editor 注册真实资源 + update preset 后，只需替换本段的 key，玩法代码不用改。
-- id=0 表示默认外观（未装备具名皮肤）。皮肤存档字段见 TetrisSaveConfig.Keys。
TetrisConfig.Skin = {
    Types = { "frame", "block", "background", "avatar" },
    Labels = { frame = "棋盘", block = "方块", background = "背景", avatar = "头像" },
    SaveFields = {
        frame = "EquipFrame", block = "EquipBlock",
        background = "EquipBackground", avatar = "EquipAvatar",
    },

    -- 1) 棋盘/配套框：3D 大框(front) + 3D 小框(小框) + 双方头像框 2D 图片控件
    Frame = {
        -- host._scene3d 中 actor 的缓存 key（按座位 1/2）
        BigActorKeys   = { [1] = "bigframe_1",   [2] = "bigframe_2" },
        SmallActorKeys = { [1] = "behind_1",     [2] = "behind_2" },
        -- 组件名 / WidgetComponent 内图片子控件候选名
        BigComponentNames   = { "front", "Front", "WidgetComponent" },
        SmallComponentNames = { "小框", "WidgetComponent" },
        ImageChildNames     = { "front", "小框", "Image", "Background", "Creative_CustomImage_C_5400" },
        BoardIndexById      = { [9] = 2, [10] = 3, [11] = 4, [12] = 1, [13] = 5 },
        -- 若目标是 StaticMesh 组件（而非 UMG 图片），按占位模型键换网格
        ModelKeys = {
            [0] = "50_CreativeAsset_108143357",
            [9] = "50_CreativeAsset_111556137", [10] = "50_CreativeAsset_112738349",
            [11] = "50_CreativeAsset_112784729", [12] = "50_CreativeAsset_112991521",
            [13] = "50_CreativeAsset_114037719",
        },
        -- 棋盘框真实局内资源：3 组 × 6 张，索引 = 棋盘档位（0=默认，1~5 对应 5 套配套框）。
        -- 装扮界面示意图仍用 SkinConfig.BoardImageKeys；这里只管局内大框/小框/头像框换图。
        BigImageKeys = {
            [0] = "23_ImagePreset_181444953981566", [1] = "23_ImagePreset_181445182295785",
            [2] = "23_ImagePreset_181445174989376", [3] = "23_ImagePreset_181440972948048",
            [4] = "23_ImagePreset_181441279764351", [5] = "23_ImagePreset_181441668272545",
        },
        HeadImageKeys = {
            [0] = "23_ImagePreset_181443548420183", [1] = "23_ImagePreset_181442900549988",
            [2] = "23_ImagePreset_181441450217006", [3] = "23_ImagePreset_181442167593104",
            [4] = "23_ImagePreset_181442613317882", [5] = "23_ImagePreset_181444748065617",
        },
        SmallImageKeys = {
            [0] = "23_ImagePreset_181443168595518", [1] = "23_ImagePreset_181442881555776",
            [2] = "23_ImagePreset_181441017674729", [3] = "23_ImagePreset_181444196413116",
            [4] = "23_ImagePreset_181443799080185", [5] = "23_ImagePreset_181442935781753",
        },
        -- 头像框图片控件（我方 / 对方）
        -- 必须存 ci(...) 数字 InstanceID：ClientUI.writeWidget 会数字 + 反查 UUID 双写。
        -- 存原始 UUID 字符串只会写一次字符串形态，客户端 CustomUIAPI 写入会静默失效。
        HeadFrameWidgets = {
            [1] = ci("1_CreativeInstance_23643898473480052"),
            [2] = ci("1_CreativeInstance_23643899249133052"),
        },
    },

    -- 2) 方块：换 7 个基础块组成 cube 的 StaticMesh（8=垃圾块沿用同组）
    Block = {
        ModelSets = {
            [0] = {
                [1] = "50_CreativeAsset_114280860", [2] = "50_CreativeAsset_114956395",
                [3] = "50_CreativeAsset_116336317", [4] = "50_CreativeAsset_119832590",
                [5] = "50_CreativeAsset_114505299", [6] = "50_CreativeAsset_115828003",
                [7] = "50_CreativeAsset_110257472", [8] = "50_CreativeAsset_115324270",
            },
            -- 真实方块皮肤模型：每组 7 个对应 7 种常规方块；[8] 垃圾块沿用默认模型，不随皮肤变。
            -- 皮肤 id 按 SkinConfig：6=冰块、47=果冻、7=金属、8=珠光。
            [6] = {  -- 冰块方块皮肤
                [1] = "50_CreativeAsset_111826221", [2] = "50_CreativeAsset_114827144",
                [3] = "50_CreativeAsset_115474353", [4] = "50_CreativeAsset_115737732",
                [5] = "50_CreativeAsset_115241120", [6] = "50_CreativeAsset_119234077",
                [7] = "50_CreativeAsset_115865921", [8] = "50_CreativeAsset_115324270",
            },
            [47] = { -- 果冻方块皮肤
                [1] = "50_CreativeAsset_113294100", [2] = "50_CreativeAsset_114600647",
                [3] = "50_CreativeAsset_116343345", [4] = "50_CreativeAsset_116770869",
                [5] = "50_CreativeAsset_115213954", [6] = "50_CreativeAsset_110330142",
                [7] = "50_CreativeAsset_113971151", [8] = "50_CreativeAsset_115324270",
            },
            [7] = {  -- 金属方块皮肤
                [1] = "50_CreativeAsset_110772877", [2] = "50_CreativeAsset_114759647",
                [3] = "50_CreativeAsset_113056916", [4] = "50_CreativeAsset_117141156",
                [5] = "50_CreativeAsset_114669705", [6] = "50_CreativeAsset_118091186",
                [7] = "50_CreativeAsset_119303725", [8] = "50_CreativeAsset_115324270",
            },
            [8] = {  -- 珠光方块皮肤
                [1] = "50_CreativeAsset_113348604", [2] = "50_CreativeAsset_115209604",
                [3] = "50_CreativeAsset_111727680", [4] = "50_CreativeAsset_115284904",
                [5] = "50_CreativeAsset_110132389", [6] = "50_CreativeAsset_110065709",
                [7] = "50_CreativeAsset_116892800", [8] = "50_CreativeAsset_115324270",
            },
        },
    },

    -- 3) 背景：远景 Actor 换图。key 全部来自装扮界面 SkinConfig.Items 的 imageKey
    --    （imageKeyOf 对 BACKGROUND 直接取 imageKey）。id=0 不配图 = 保持原有难度/Human 背景图。
    Background = {
        ImageKeys = {
            [0]  = "23_ImagePreset_181441388672421",  -- 默认背景皮肤图（暂沿用装扮界面默认示意图）
            [1]  = "23_ImagePreset_181444279304951",  -- 冰雪极光
            [2]  = "23_ImagePreset_181442359562973",  -- 埃及金字塔
            [3]  = "23_ImagePreset_181442818938122",  -- 罗马斗兽场
            [4]  = "23_ImagePreset_181441476065260",  -- 巴黎铁塔
            [5]  = "23_ImagePreset_181444113027090",  -- 宇宙星空
            [41] = "23_ImagePreset_181441486236062",  -- 伦敦河岸
            [42] = "23_ImagePreset_181443765781413",  -- 黄昏草原
            [43] = "23_ImagePreset_181442570722005",  -- 落日海岸
            [44] = "23_ImagePreset_181442805359318",  -- 暮色海桥
            [45] = "23_ImagePreset_181440987487105",  -- 巴黎河畔
            -- id=46 地中海露台：SkinConfig 本身未分配 imageKey，待编辑器注册后补
        },
    },

    -- 4) 头像：HUD 头像 icon 换图。key 全部来自装扮界面 SkinConfig.Items 的 imageKey。
    --    id=0 = head_0 默认头像，覆盖 ClientUI 先写入的服务端随机序号图。
    Avatar = {
        ImageKeys = {
            [0]  = "23_ImagePreset_181442811470122",  -- head_0：默认头像
            [14] = "23_ImagePreset_181442811470122", [15] = "23_ImagePreset_181444359491332",
            [16] = "23_ImagePreset_181444273549598", [17] = "23_ImagePreset_181443152097162",
            [18] = "23_ImagePreset_181443850662624", [19] = "23_ImagePreset_181442808150795",
            [20] = "23_ImagePreset_181442847540177", [21] = "23_ImagePreset_181442633017061",
            [22] = "23_ImagePreset_181441590796816", [23] = "23_ImagePreset_181443097179217",
            [24] = "23_ImagePreset_181441517311736", [25] = "23_ImagePreset_181440998209269",
            [26] = "23_ImagePreset_181443139916016", [27] = "23_ImagePreset_181443841685069",
            [28] = "23_ImagePreset_181443941165436", [29] = "23_ImagePreset_181440980410653",
            [30] = "23_ImagePreset_181441958246627", [31] = "23_ImagePreset_181444278435832",
            [32] = "23_ImagePreset_181441976784455", [33] = "23_ImagePreset_181443907182649",
            [34] = "23_ImagePreset_181444325144105", [35] = "23_ImagePreset_181444675294355",
            [36] = "23_ImagePreset_181444702944081", [37] = "23_ImagePreset_181443130061981",
        },
    },
}

-- [DualAI] 真人对战分拆为各自单人人机 BO3 的配置。
-- 触发源：拒绝开始 / 首押注后10秒无人押注 / 首ready后10秒无人选技能。
TetrisConfig.DualAI = {
    BetTimeoutSec = 10.0,
    SkillTimeoutSec = 10.0,
    -- 押注额 → AI 难度：0/100 简单，200 普通，500 困难；其他值回退简单。
    DifficultyByBet = {
        [0] = "Easy", [100] = "Easy", [200] = "Normal", [500] = "Hard",
    },
    DefaultDifficulty = "Easy",
    RoundWinTarget = 2,
}

return TetrisConfig
