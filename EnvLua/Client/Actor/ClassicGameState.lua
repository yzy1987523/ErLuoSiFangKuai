---@class ClassicGameState:WoWClassicGameState
local ClassicGameState = {}

local WoWClassicGameState = require("EnvLua.Core.WoWClassicGameState")

-- ===== P0 验证：S→C 广播接收（服务端 CallClientFunctionMulticast 会调本端同名方法）=====
function ClassicGameState:P0_OnServerPing(msg)
    print("[P0][Client/GS] P0_OnServerPing 收到服务端广播: " .. tostring(msg))
end

-- ===== P9：设置读档回传（语言/音量）。服务端 multicast，按 playerKey 过滤只应用自己的 =====
function ClassicGameState:P9_SettingsData(key, lang, bgm, sfx, hasSave)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current then return end
    if key ~= nil and Client.Current.selfKey ~= nil and key ~= Client.Current.selfKey then return end
    pcall(Client.Current.OnSettingsLoaded, Client.Current, lang, bgm, sfx, hasSave)
end

-- ===== [Eco] 服务端权威经济回传（全量快照 / 签到 / 升级 / 成就）=====
function ClassicGameState:P10_EcoUpdate(snap)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current or not Client.Current.OnEcoUpdate then return end
    if type(snap) == "table" and snap.key ~= nil and Client.Current.selfKey ~= nil and snap.key ~= Client.Current.selfKey then return end
    pcall(Client.Current.OnEcoUpdate, Client.Current, snap)
end

-- [Skin] 服务端广播四类已装备皮肤（全玩家可见，用于双方头像框/方块/头像）
function ClassicGameState:P10_SkinState(key, frame, block, background, avatar)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current then return end
    local okS, SkinApplyClient = pcall(require, "EnvLua.Client.Tetris.SkinApplyClient")
    if not okS then return end
    pcall(SkinApplyClient.SetState, key, frame, block, background, avatar, Client.Current.selfKey)
    pcall(Client.Current.ApplySkin, Client.Current)
end

function ClassicGameState:P10_SignInResult(key, day, beans, itemId)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current or not Client.Current.OnSignInResult then return end
    if key ~= nil and Client.Current.selfKey ~= nil and key ~= Client.Current.selfKey then return end
    pcall(Client.Current.OnSignInResult, Client.Current, day, beans, itemId)
end

function ClassicGameState:P10_LevelUp(key, level, itemId)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current or not Client.Current.OnLevelUp then return end
    if key ~= nil and Client.Current.selfKey ~= nil and key ~= Client.Current.selfKey then return end
    pcall(Client.Current.OnLevelUp, Client.Current, level, itemId)
end

function ClassicGameState:P10_AchievementUnlocked(key, id, itemId)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current or not Client.Current.OnAchievementUnlocked then return end
    if key ~= nil and Client.Current.selfKey ~= nil and key ~= Client.Current.selfKey then return end
    pcall(Client.Current.OnAchievementUnlocked, Client.Current, id, itemId)
end

-- ===== P5-5b：双人对手盘帧（服务端只转给对手；回退 multicast 时按 senderKey 过滤自己）=====
-- 帧格式见 TetrisSnapshot.FromFrame：grid="" 的帧沿用本端按发送方缓存的同版本盘面。
function ClassicGameState:P5_OpponentFrame(senderKey, gridVer, grid, act, score, over)
    local sk = tonumber(senderKey) or 0
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    local battle = okBT and Battle.Current or nil
    local selfKey = (battle and tonumber(battle.selfKey)) or 0
    if selfKey == 0 then
        local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
        selfKey = (okC and Client.Current and tonumber(Client.Current.selfKey)) or 0
    end
    if sk ~= 0 and sk == selfKey then return end
    -- 先解码再看 Battle：Battle 未就绪时也要把盘面记进缓存，后续不带盘面的帧才接得上
    local okSnap, Snapshot = pcall(require, "EnvLua.Common.Tetris.TetrisSnapshot")
    if not okSnap then return end
    self._oppFrameCache = self._oppFrameCache or {}
    local cache = self._oppFrameCache[sk] or {}
    self._oppFrameCache[sk] = cache
    local okDec, snap = pcall(Snapshot.FromFrame, cache, gridVer, grid, act, score, over)
    if not okDec or not snap then
        if cache.missVer ~= gridVer then
            cache.missVer = gridVer
            print("[P5][Client/GS] 对手盘帧无法还原 sender=" .. tostring(sk) .. " gridVer=" .. tostring(gridVer) ..
                (okDec and "（缺盘面，等下一关键帧）" or (" err=" .. tostring(snap))))
        end
        return
    end
    if not battle then return end
    snap.tag = "versus"
    snap.senderKey = sk
    pcall(battle.OnOpponentSnapshot, battle, snap)
end

-- ===== [结算同步] 服务端权威顶出广播：对手据此结束，不依赖 0.3s over 快照 =====
function ClassicGameState:P5_OpponentTopOut(topKey)
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if not okBT or type(Battle) ~= "table" then return end
    local key = tonumber(topKey) or 0
    if not Battle.Current or not Battle.Current.OnOpponentTopOut then
        print("[P5][Sync][Client/GS][WARN] Battle 未就绪，顶出广播丢弃 key=" .. tostring(key))
        return
    end
    -- 顶出者本人按本地判输，只有对手处理这条广播
    if key == (Battle.Current.selfKey or 0) then return end
    pcall(Battle.Current.OnOpponentTopOut, Battle.Current, key)
end

-- ===== 对战事件接收（服务端 P5_VersusEvent 中转广播）→ 转给 Battle 的 OnVersusEvent =====
function ClassicGameState:P5_VersusEvent(kind, n, fromKey, payload)
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnVersusEvent then
        pcall(Battle.Current.OnVersusEvent, Battle.Current, kind, n, fromKey, payload)
    end
end

-- ===== [Yazhu] 任一方押注到达的服务端进度广播（两端都收，TetrisClient 过滤自己）=====
function ClassicGameState:P7_BetProgress(gen, playerKey, amount)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    if not Client.Current or not Client.Current.OnOpponentBet then
        Client.PendingBetProgress = { gen, playerKey, amount }
        return
    end
    pcall(Client.Current.OnOpponentBet, Client.Current, gen, playerKey, amount)
end

-- ===== [Yazhu] 服务端仲裁双方押注齐后下发，两端显示「成功押注XXX」再进技能选择 =====
function ClassicGameState:P7_BetDone(gen, finalBet)
    print("[Yazhu][Client/GS] BetDone 收到 gen=" .. tostring(gen) .. " 最终押注=" .. tostring(finalBet))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then
        print("[Yazhu][Client/GS][WARN] TetrisClient require 失败，BetDone 丢弃")
        return
    end
    if not Client.Current or not Client.Current.OnBetDone then
        print("[Yazhu][Client/GS][WARN] TetrisClient.Current 不可用，BetDone 缓存待取")
        Client.PendingBetDone = { gen, finalBet }
        return
    end
    pcall(Client.Current.OnBetDone, Client.Current, gen, finalBet)
end

-- ===== [StartUI] 对手点了开始界面按钮（服务端广播，客户端按 playerKey 过滤自己）=====
function ClassicGameState:P12_OpponentStartScreen(playerKey)
    local key = tonumber(playerKey) or 0
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    if Client.Current and Client.Current.OnOpponentStartScreen then
        pcall(Client.Current.OnOpponentStartScreen, Client.Current, key)
        Client.PendingStartScreenClick = nil
    else
        -- 早于 TetrisClient 实例创建时缓存，Init 里取回
        Client.PendingStartScreenClick = key
        print("[StartUI][Client/GS] TetrisClient 未创建，缓存对手点开始 key=" .. tostring(key))
    end
end

-- ===== P7：双方就绪广播（服务端仲裁双方/AI都准备好后下发，两端一起进 loading）=====
function ClassicGameState:P7_AllReady(gen)
    print("[P7][Ready][Client/GS] AllReady 收到 gen=" .. tostring(gen))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or not Client.Current or not Client.Current.OnAllReady then
        print("[P7][Ready][Client/GS][WARN] TetrisClient.Current 不可用，AllReady 未转发")
        return
    end
    pcall(Client.Current.OnAllReady, Client.Current, gen)
end

-- ===== [PieceQueue] 服务端统一下发的 1000 长方块序号序列（双端/AI 各自独立游标消费）=====
-- gen 与本局 AllReady 对齐；早于 TetrisClient 实例创建时缓存到模块表 PendingPieceQueue。
function ClassicGameState:P7_PieceQueue(gen, len, payload)
    -- [PQ] 跨端 table 是 sandbox userdata wrapper（# 与索引都会崩），服务端下发逗号分隔字符串，
    -- 这里解析成【本地普通 table】再往下传（gmatch 在 Common 双端已验证可用）。
    local expected = tonumber(len) or 0
    local queue = nil
    if type(payload) == "string" and expected > 0 then
        queue = {}
        for seg in payload:gmatch("[^,]+") do
            local v = tonumber(seg)
            if v then queue[#queue + 1] = v end
        end
    end
    local n = queue and #queue or 0
    print("[PQ][Client/GS] 收到序列 gen=" .. tostring(gen) .. " 期望=" .. tostring(expected) ..
        " 解析=" .. tostring(n) .. (n == expected and "" or " [WARN]长度不符"))
    if n ~= expected then queue = nil end   -- 解析失败 → 客户端回退本地随机，不崩
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC then return end
    if Client.Current and Client.Current.OnPieceQueue then
        pcall(Client.Current.OnPieceQueue, Client.Current, gen, n, queue)
        Client.PendingPieceQueue = nil
        Client.PendingPieceQueueLen = 0
    else
        Client.PendingPieceQueue = queue
        Client.PendingPieceQueueLen = n
        print("[PQ][Client/GS] TetrisClient 未创建，缓存到 Pending")
    end
end

-- ===== P7：模式信息（服务端权威单/双人）→ 转给 TetrisClient 供 UI 分流 =====
-- 参数扁平：isVersus(1/0)、playerCount（真人数）。可能早于 TetrisClient:Init 到达，故先缓存 Pending。
function ClassicGameState:P7_ModeInfo(isVersus, playerCount)
    local versus = (isVersus == true or isVersus == 1)
    print("[P7][Mode][Client/GS] 收到 isVersus=" .. tostring(versus) ..
        " 真人数=" .. tostring(playerCount))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC then return end
    -- 缓存挂在 TetrisClient 模块表上（require 拿到的就是它），避免 WoWClass impl 表与类对象不是同一对象
    if Client.Current and Client.Current.OnModeInfo then
        pcall(Client.Current.OnModeInfo, Client.Current, versus, playerCount)
        Client.PendingModeInfo = nil
    else
        Client.PendingModeInfo = { versus, playerCount }
        print("[P7][Mode][Client/GS] TetrisClient 未创建，缓存到 Pending")
    end
end

-- ===== [QuitPanel] 服务端 PlayerExitGame 广播 → 转给 TetrisClient 弹最高层提示面板 =====
function ClassicGameState:P7_PlayerQuit(quitterKey, bIsEscape)
    print("[QuitPanel][Client/GS] P7_PlayerQuit 收到 quitterKey=" .. tostring(quitterKey) ..
        " escape=" .. tostring(bIsEscape))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    -- 可能早于 TetrisClient 实例创建（退出发生在开局前），缓存到模块表由 Init 取回
    if Client.Current and Client.Current.OnOpponentQuit then
        pcall(Client.Current.OnOpponentQuit, Client.Current, quitterKey, bIsEscape)
        Client.PendingPlayerQuit = nil
    else
        Client.PendingPlayerQuit = { quitterKey, bIsEscape }
        print("[QuitPanel][Client/GS] TetrisClient 未创建，缓存到 Pending")
    end
end

-- ===== [AI接管] 服务端静默接管广播 → 转给 TetrisClient 切对手盘数据源（不弹提示、不冻结）=====
function ClassicGameState:P7_AITakeover(quitterKey, seat, gen)
    print("[AITakeover][Client/GS] P7_AITakeover 收到 quitterKey=" .. tostring(quitterKey) ..
        " seat=" .. tostring(seat) .. " gen=" .. tostring(gen))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    if Client.Current and Client.Current.OnAITakeover then
        pcall(Client.Current.OnAITakeover, Client.Current, quitterKey, seat, gen)
        Client.PendingAITakeover = nil
    else
        -- 早于 TetrisClient 实例创建（退出发生在加载期）时缓存，由 Init 取回
        Client.PendingAITakeover = { quitterKey, seat, gen }
        print("[AITakeover][Client/GS] TetrisClient 未创建，缓存到 Pending")
    end
end

-- ===== [DualAI] 服务端解除配对广播 → 两端各自进入独立单人人机流程 =====
function ClassicGameState:P7_DualAISplit(gen, reason, keysStr, betsStr, firstKey)
    print("[DualAI][Client/GS] P7_DualAISplit 收到 gen=" .. tostring(gen) ..
        " reason=" .. tostring(reason) .. " keys=" .. tostring(keysStr) ..
        " bets=" .. tostring(betsStr) .. " firstKey=" .. tostring(firstKey))
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    if Client.Current and Client.Current.OnDualAISplit then
        pcall(Client.Current.OnDualAISplit, Client.Current, gen, reason, keysStr, betsStr, firstKey)
        Client.PendingDualAISplit = nil
    else
        Client.PendingDualAISplit = { gen, reason, keysStr, betsStr, firstKey }
        print("[DualAI][Client/GS] TetrisClient 未创建，缓存到 Pending")
    end
end

-- ===== [DualAI] 只推送给目标真人的 AllReady =====
function ClassicGameState:P7_DualAIAllReady(targetKey, gen, len, queueStr)
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if not okC or type(Client) ~= "table" then return end
    if Client.Current and Client.Current.OnDualAIAllReady then
        pcall(Client.Current.OnDualAIAllReady, Client.Current, targetKey, gen, len, queueStr)
    else
        Client.PendingDualAIAllReady = { targetKey, gen, len, queueStr }
    end
end

-- ===== P7：玩家信息（服务端分配的名字+头像序号）=====
function ClassicGameState:P7_PlayerInfo(list)
    print("[P7][Client/GS] 玩家信息收到, 人数=" .. tostring(type(list) == "table" and #list or 0))
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnPlayerInfo then
        pcall(Battle.Current.OnPlayerInfo, Battle.Current, list)
    end
end

-- ===== P5：排行榜数据回传（服务端 GetTopN → 广播；胜场榜 + 豆数榜）=====
function ClassicGameState:P5_LeaderboardData(list, beanList)
    print("[P5][Client/GS] 排行榜数据收到 胜场=" .. tostring(type(list) == "table" and #list or 0) ..
          " 豆数=" .. tostring(type(beanList) == "table" and #beanList or 0))
    -- [P5][回归修复] 必须先把数据落到 TetrisClient 实例：排行榜入口在开始界面，
    -- 此时 Battle.Current 尚未创建，旧实现只转发 Battle 会让回包无人接收、面板一直空白。
    -- 对战中两条路径都会写（幂等），Battle 侧缓存仍保留给既有逻辑使用。
    local okC, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
    if okC and Client.Current and Client.Current.ApplyLeaderboard then
        pcall(Client.Current.ApplyLeaderboard, Client.Current, list, beanList)
    end
    -- 转给 Battle（本地仅作展示缓存，不写存档）
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnLeaderboard then
        pcall(Battle.Current.OnLeaderboard, Battle.Current, list, beanList)
    end
end

-- ===== P3：接收服务端 AI 对手盘帧，还原成快照后交给 Battle 画右侧对手盘 =====
-- 帧格式见 TetrisSnapshot.FromFrame：grid="" 的帧沿用本端缓存的同版本盘面。
function ClassicGameState:P3_OnAIFrame(targetKey, gridVer, grid, act, score, over)
    -- [DualAI] 服务端优先单播；回退 multicast 时只处理发给自己的帧，避免 A 的 AI 画到 B 的对手盘。
    local tk = tonumber(targetKey) or 0
    if tk > 0 then
        local okCl, Client = pcall(require, "EnvLua.Client.Tetris.TetrisClient")
        local myKey = (okCl and Client.Current and tonumber(Client.Current.selfKey)) or 0
        if tk ~= myKey then return end
    end
    -- 先解码再做 Battle 过滤：Battle 未就绪/双人过滤期间也要把盘面记进缓存，后续不带盘面的帧才接得上。
    local okSnap, Snapshot = pcall(require, "EnvLua.Common.Tetris.TetrisSnapshot")
    if not okSnap then return end
    self._aiFrameCache = self._aiFrameCache or {}
    local cache = self._aiFrameCache
    local okDec, snap = pcall(Snapshot.FromFrame, cache, gridVer, grid, act, score, over)
    if not okDec or not snap then
        if cache.missVer ~= gridVer then
            cache.missVer = gridVer
            print("[P3][Client/GS] AI帧无法还原 gridVer=" .. tostring(gridVer) ..
                (okDec and "（缺盘面，等下一关键帧）" or (" err=" .. tostring(snap))))
        end
        return
    end
    snap.tag = "AI"
    -- [P5-5b] 双人模式忽略 AI 快照（服务端可能误启 AI，双人对手盘只认真人快照）
    -- [AI接管] 例外：对局中对方退出后由 AI 接管，虽仍 isVersus=true，但对手盘须改收 AI 快照。
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.isVersus
        and not Battle.Current._opponentIsAI then return end
    -- [P4] 转发快照给 Battle 驱动，画右侧对手盘
    if okBT and Battle.Current then
        pcall(Battle.Current.OnOpponentSnapshot, Battle.Current, snap)
    end
    self._p3recv = (self._p3recv or 0) + 1
    -- 限频打印：每 5 帧一次，便于看 score/active 是否随 AI 演进变化
    if self._p3recv % 5 == 0 then
        print("[P3][Client/GS] AI帧#=" .. tostring(self._p3recv) ..
            " gridVer=" .. tostring(gridVer) .. " 带盘面=" .. tostring(grid ~= "") ..
            " score=" .. tostring(snap.score) ..
            " active=" .. tostring(snap.active and snap.active.type or "nil") ..
            " over=" .. tostring(snap.over))
    end
end

-- ===== P2 验证：S→C 快照接收 + ApplySnapshot 烟测 =====
function ClassicGameState:P2_OnBoardSnapshot(snap)
    print("[P2][Client/GS] P2_OnBoardSnapshot 收到, 类型=" .. type(snap))
    local okDescribe, desc = pcall(function()
        local Snapshot = require("EnvLua.Common.Tetris.TetrisSnapshot")
        return Snapshot.Describe(snap)
    end)
    print("[P2][Client/GS] ApplySnapshot 校验 = " .. tostring(okDescribe and desc or desc))

    -- 回执服务端（验证 C2S 带参数 + 确认客户端确实收到快照）
    local tag = (type(snap) == "table" and snap.tag) or "?"
    local selfRef = self
    pcall(function()
        selfRef:CallServerFunction("P2_OnSnapshotAck", tostring(tag), tostring(okDescribe))
    end)
end

-- ===== P7：盘面基底（服务端按出生点计算，扁平标量下发）=====
-- 开局广播时 Battle 可能尚未创建，先存模块级 Pending；Battle:Start 会主动取用。
function ClassicGameState:P7_BoardTransform(p0, o0x, o0y, o0z, r0x, r0y, r0z,
                                            p1, o1x, o1y, o1z, r1x, r1y, r1z)
    local seats = {
        { playerKey = p0, origin = { X = o0x, Y = o0y, Z = o0z }, right = { X = r0x, Y = r0y, Z = r0z } },
        { playerKey = p1, origin = { X = o1x, Y = o1y, Z = o1z }, right = { X = r1x, Y = r1y, Z = r1z } },
    }
    print("[P7][Client/GS] BoardTransform 收到 p0=" .. tostring(p0) .. " p1=" .. tostring(p1) ..
        " origin0=(" .. tostring(o0x) .. "," .. tostring(o0y) .. "," .. tostring(o0z) .. ")")
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if not okBT then return end
    if Battle.Current then
        pcall(Battle.Current.OnBoardTransform, Battle.Current, seats)
    else
        Battle.PendingBoardTransform = seats
        print("[P7][Client/GS] BoardTransform 已缓存到 Pending（Battle 未创建）")
    end
end

-- ===== [特效客户端化] P7_ClearFx：服务端权威消行后广播，转给 Battle 本地播粒子 =====
-- 参数扁平：fromKey, seat(0/1), rows, blastRows, blastCols（列号表）。
-- fromKey 用于过滤自己（multicast 回传发送者）：自己盘的消行已由本地 onClearFx 当帧播，不重复。
function ClassicGameState:P7_ClearFx(fromKey, seat, rows, blastRows, blastCols)
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnClearFx then
        local ok, err = pcall(Battle.Current.OnClearFx, Battle.Current, fromKey, seat, rows, blastRows, blastCols)
        if not ok then
            print("[Fx][Client/GS][ERR] P7_ClearFx 转发失败: " .. tostring(err))
        end
    else
        print("[Fx][Client/GS][WARN] P7_ClearFx 丢弃：Battle 未就绪 ok=" .. tostring(okBT)
            .. " current=" .. tostring(not not (okBT and Battle.Current)))
    end
end

-- ===== [飘字客户端化] P7_PopupFx：服务端中转消行飘字给对方客户端本地生成 =====
-- 参数：fromKey(消行玩家key), seat(0/1), rows, delta, combo。
-- 消行方自己已本地弹，客户端 Battle:OnPopupFx 内按 fromKey 过滤自己。
function ClassicGameState:P7_PopupFx(fromKey, seat, rows, delta, combo)
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnPopupFx then
        pcall(Battle.Current.OnPopupFx, Battle.Current, fromKey, seat, rows, delta, combo)
    end
end

-- ===== P8：服务端权威 ack（每块重放后的权威 score/lines/over），转给 Battle 对账 =====
-- [双人修复] 首参 playerKey：multicast 会广播给双方，客户端按 playerKey 过滤，只应用自己的权威结果。
function ClassicGameState:Auth_Ack(playerKey, seq, score, lines, over)
    local okBT, Battle = pcall(require, "EnvLua.Client.Tetris.TetrisClientBattle")
    if okBT and Battle.Current and Battle.Current.OnAuthAck then
        pcall(Battle.Current.OnAuthAck, Battle.Current, playerKey, seq, score, lines, over)
    end
end

-- ===== P0 验证：C→S 实发（服务端需已 RegisterServerFunction 白名单）=====
function ClassicGameState:OnReceiveBeginPlay()
    local selfRef = self
    self:AddTimerOnce(1.5, function()
        local ok, err = pcall(function()
            selfRef:CallServerFunction("P0_OnClientPing", "hello-from-client")
        end)
        print("[P0][Client/GS] CallServerFunction 发送 = " .. tostring(ok) .. " " .. tostring(err))
    end)
end

--- Callback after Actor construction is complete.
function ClassicGameState:OnPostConstruct() 

end

--- Callback for Actor EndPlay.
---@param EndPlayReason EndPlayReason End play reason.
function ClassicGameState:OnReceiveEndPlay(EndPlayReason) 

end

local CClassicGameState = WoWClass(WoWClassicGameState, nil, ClassicGameState)
return CClassicGameState
