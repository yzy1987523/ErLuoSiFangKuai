-- P4-1：客户端单人闭环驱动（绕开 UI 流程，先验证双盘渲染）。
-- 本地盘：Common Board + ClientGame，重力自动演进，ClientRenderer 渲染（左）。
-- 对手盘：接收服务端 AIDriver 快照，ToRenderState → 第二个 ClientRenderer 渲染（右）。
-- 不依赖编辑器 UI 控件；用 OnRoundStart 自动启动。
local Board = require("EnvLua.Common.Tetris.TetrisBoard")
local ClientGame = require("EnvLua.Client.Tetris.Game.ClientGame")
local ClientInput = require("EnvLua.Client.Tetris.Input.ClientInput")
local ClientRenderer = require("EnvLua.Client.Tetris.Renderer.ClientRenderer")
local Snapshot = require("EnvLua.Common.Tetris.TetrisSnapshot")
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local GarbageFxClient = require("EnvLua.Client.Tetris.GarbageFxClient")
local ClearFxClient = require("EnvLua.Client.Tetris.ClearFxClient")
local ScorePopupClient = require("EnvLua.Client.Tetris.ScorePopupClient")
local ComboSpriteClient = require("EnvLua.Client.Tetris.ComboSpriteClient")

local TetrisClientBattle = {}
TetrisClientBattle.__index = TetrisClientBattle

local STEP_M = ((Config.Render or {}).CellSize or 1.0) + ((Config.Render or {}).CellGap or 0.02)

TetrisClientBattle.Current = nil  -- 当前实例，供 GameState 转发对手盘快照
TetrisClientBattle.PendingBoardTransform = nil  -- [P7] 开局广播早于 Battle 创建时的盘面基底缓存

function TetrisClientBattle:new(host)
    local o = setmetatable({}, self)
    o.host = host
    o.running = false
    o.localGame = nil
    o.localRenderer = nil
    o.oppRenderer = nil
    o.input = nil
    o._tickCount = 0
    o.selfKey = 0
    o._settled = false
    -- 由 TetrisClient 注入的回调（HUD/结算/排行榜），默认 no-op
    o.onSettle = nil
    o.onHud = nil
    o.onLeaderboard = nil
    o.onPlayerInfo = nil
    o.quality = 0.8
    o.aiName = "AI"
    o.aiLevelKey = nil   -- [AI 头像] 由 TetrisClient 注入 Easy/Normal/Hard
    o._isAIOpponent = nil   -- nil=未判定；true=AI 对手；false=真人对手（供换皮使用）
    -- [技能] 由 TetrisClient 在开局前注入已选技能 key（单技能设计），传给 ClientGame 与 ClientInput
    o.selectedSkill = nil
    -- [音效] 由 TetrisClient 注入的 AudioManager 实例，传给 ClientGame
    o.audio = nil
    -- [PieceQueue] 由 TetrisClient 注入的服务端统一序列（nil=回退本地随机）
    o.pieceQueue = nil
    o.pieceQueueLen = 0         -- 跨端 table 不可 #，长度显式传入
    -- [P7] 盘面基底 + 下落门控：必须「基底已到」且「loading 已隐藏」才开始下落
    o._boardReady = false
    o._loadingHidden = false
    o._fallStarted = false
    o._quitFrozen = false   -- [QuitPanel] 对方退出后冻结下落；一局只置一次，不随新局复用
    o._opponentIsAI = false -- [AI接管] 对局中对方退出后由 AI 接管：对手盘改收 AI 快照，不冻结本地
    o._boardSeats = nil
    -- [P8] 权威对账：本地即时跑，每落一块上报 lastLockedPiece；服务端回 ack 比对 score/lines
    o._authSeq = 0
    o._authLastLockSeq = 0
    o._authAckScore = nil
    o._authAckLines = nil
    o._authMismatch = 0
    o._authTopOutReported = false
    -- [快照去重] 双人定期上报：画面没变不发，静止 1s 补发，首份/over 立即发（规则见 TetrisSnapshot 的 FrameSender）。
    o._reportSnapElapsed = 0
    o._reportSender = nil   -- 进入双人上报时创建
    o._reportResume = nil   -- 上次发出的续盘信息串
    return o
end

-- [P8] 检测本地盘新落定的块并上报（type/rot/x/y 由 Board.lockPiece 旁路记录，随机源交给客户端）
function TetrisClientBattle:_reportLockedPieces()
    if not self.running then return end
    local b = self.localGame and self.localGame.board
    if not b then return end
    -- [P8] 顶出检测放最前：顶出块是 spawn 失败块，不经过 lockPiece，lastLockedPiece 不会变化
    if b.isGameOver and b.topoutSeq and not self._authTopOutReported then
        self._authTopOutReported = true
        pcall(function()
            local gs = Game:GetGameState()
            -- [双人修复] 首参带 selfKey：服务端按 playerKey 分影子盘，双人不再互相去重吞掉
            if gs then gs:CallServerFunction("Auth_TopOut", self.selfKey or 0, self._authSeq) end
        end)
        print("[Auth][Client] 上报顶出 key=" .. tostring(self.selfKey) ..
            " topoutSeq=" .. tostring(b.topoutSeq) .. " authSeq=" .. tostring(self._authSeq))
    end
    if not b.lastLockedPiece then return end
    local lockSeq = b.lastLockedPiece.seq or 0
    if lockSeq <= self._authLastLockSeq then return end
    self._authLastLockSeq = lockSeq
    local p = b.lastLockedPiece
    self._authSeq = self._authSeq + 1
    local seq, t, r, x, y = self._authSeq, p.type, p.rot, p.x, p.y
    pcall(function()
        local gs = Game:GetGameState()
        -- [双人修复] 首参带 selfKey：服务端按 playerKey 分影子盘，双人不再互相去重吞掉
        if gs then gs:CallServerFunction("Auth_Piece", self.selfKey or 0, seq, t, r, x, y) end
    end)
    if self._authSeq % 5 == 0 then
        print("[Auth][Client] 上报落块 key=" .. tostring(self.selfKey) .. " seq=" .. tostring(seq) ..
            " type=" .. tostring(t) .. " rot=" .. tostring(r) .. " x=" .. tostring(x) .. " y=" .. tostring(y))
    end
end

-- [P8] 服务端权威 ack：与本地 score/lines 比对，不一致则计数告警（手感不受影响，仅作权威校验）
-- [双人修复] playerKey 首参：multicast 广播给双方，只应用属于自己的 ack（playerKey=0 为单人兜底）。
function TetrisClientBattle:OnAuthAck(playerKey, seq, score, lines, over)
    local k = tonumber(playerKey) or 0
    if k ~= 0 and (self.selfKey or 0) ~= 0 and k ~= self.selfKey then return end
    self._authAckScore, self._authAckLines = score, lines
    local b = self.localGame and self.localGame.board
    if not b then return end
    local localScore, localLines = b.score or 0, b.lines or 0
    if score ~= localScore or lines ~= localLines then
        self._authMismatch = self._authMismatch + 1
        if self._authMismatch <= 3 then
            print("[Auth][Client][WARN] 权威不一致 seq=" .. tostring(seq) ..
                " 本地=" .. tostring(localScore) .. "/" .. tostring(localLines) ..
                " 服务端=" .. tostring(score) .. "/" .. tostring(lines))
        end
    end
end

-- [对战] 收到服务端中转的 versus 事件（技能减益/垃圾/落石）：过滤自己 → 转给逻辑层写镜像盘
function TetrisClientBattle:OnVersusEvent(kind, n, fromKey, payload)
    -- [结算] 已结算的对局不再接受垃圾/落石等减益，避免结算后仍改动本地盘
    if not self.running then return end
    local from = tonumber(fromKey) or 0
    -- multicast 会回传发送者本人：自己发的事件不作用于自己
    if from ~= 0 and from == self.selfKey then return end
    if not self.localGame then return end
    print("[Versus][Client] 收到 kind=" .. tostring(kind) .. " n=" .. tostring(n) ..
        " from=" .. tostring(from) .. " selfKey=" .. tostring(self.selfKey))
    -- [垃圾特效·客户端版] 收到垃圾：拖尾从对手盘 → 我方盘（起点用 payload 里的真实消行行号）
    if kind == "garbage" then
        pcall(function()
            GarbageFxClient.Play(self.host, self.oppRenderer, self.localRenderer, payload)
        end)
    end
    if kind == "swapLanded" or kind == "noRotateStart" or kind == "noRotateLanded" then
        -- 回执：SK08 落地解 CD / SK01 被锁块 spawn、落地驱动施法方 caster 图
        pcall(function() self.localGame:OnVersusFeedback(kind, from) end)
    else
        pcall(function() self.localGame:ApplyVersusEffect(kind, n, from) end)
    end
end

-- [P7 控制权] 远端表现事件选 renderer：坐标判据已把 localRenderer 绑到玩家面前盘。
-- selfKey 可读时，非 0 的 fromKey 一律代表对方（AI/自测 fromKey=0 也走对方盘），
-- 不再依赖服务端 seat 映射，避免 seat 偶发错配时特效/飘字落到我方盘。
-- selfKey=0 的单人兜底才按几何 seat 区分。
function TetrisClientBattle:_fxRendererForEvent(fromKey, seat)
    local from = tonumber(fromKey) or 0
    if from ~= 0 and from == self.selfKey then return nil end
    if (self.selfKey or 0) ~= 0 then return self.oppRenderer end
    local fxSeat = tonumber(seat)
    if fxSeat == self._fxSeatMine then return self.localRenderer end
    if fxSeat == self._fxSeatOther then return self.oppRenderer end
    -- [修复] selfKey=0 的单人兜底：BoardTransform 晚到/5s 占位基底时 _fxSeat* 为 nil，
    -- 返回 nil 会让整局 AI 盘消行特效静默丢弃。远端表现事件默认属于对方/AI 盘
    -- （自己盘已由本地 onClearFx 当帧播），回退 oppRenderer 保证不丢。
    if not self._fxSeatFallbackWarned then
        self._fxSeatFallbackWarned = true
        print("[Fx][Client][WARN] seat 缓存未就绪，远端特效回退 oppRenderer from=" ..
            tostring(from) .. " seat=" .. tostring(seat))
    end
    return self.oppRenderer
end

-- [特效客户端化 2026-11-20] 服务端权威消行后经 P7_ClearFx 广播到此：本地播粒子。
-- 参数：fromKey(消行玩家key，AI=0)、seat(0/1)、rows、blastRows、blastCols。
-- [双人] 自己盘的消行已由本地 onClearFx 当帧播， multicast 回传的这份要过滤，避免重复/延迟双播。
-- AI(fromKey=0) 不过滤（同垃圾特效规则）。
function TetrisClientBattle:OnClearFx(fromKey, seat, rows, blastRows, blastCols)
    local from = tonumber(fromKey) or 0
    if from ~= 0 and from == self.selfKey then
        print("[Fx][Client] P7_ClearFx 过滤自己 from=" .. tostring(from) .. " selfKey=" .. tostring(self.selfKey))
        return
    end
    local rend = self:_fxRendererForEvent(from, seat)
    if not rend then
        -- 每次都打：warn-once 会把"整局丢特效"藏起来。
        print("[Fx][Client][WARN] P7_ClearFx 未定位 renderer from=" .. tostring(from) ..
            " seat=" .. tostring(seat) .. " mine=" .. tostring(self._fxSeatMine)
            .. " other=" .. tostring(self._fxSeatOther) .. " selfKey=" .. tostring(self.selfKey))
        return
    end
    local okRow, errRow = pcall(function() ClearFxClient.PlayRow(rend, rows, blastRows, self.host) end)
    if not okRow then print("[Fx][Client][ERR] PlayRow 异常: " .. tostring(errRow)) end
    -- blastCols（扁平列号）→ PlayColumn 期望的 { {col,bottom,top}, ... }；bottom 由 renderer 按 ROWS 推。
    if type(blastCols) == "table" and #blastCols > 0 then
        local blastFx = {}
        for _, col in ipairs(blastCols) do
            blastFx[#blastFx + 1] = { col = col, bottom = (Config.Board or {}).Rows or 20 }
        end
        local okCol, errCol = pcall(function() ClearFxClient.PlayColumn(rend, blastFx, self.host) end)
        if not okCol then print("[Fx][Client][ERR] PlayColumn 异常: " .. tostring(errCol)) end
    end
end

-- [飘字客户端化 2026-11-29] 服务端广播 P7_PopupFx(fromKey, seat, rows, delta, combo)：
-- 给【对方客户端】在自己屏幕上弹消行方的飘字（对手盘数据不在消行方客户端，只能服务端中转）。
-- fromKey == selfKey 时过滤：自己盘的消行已由本地 onScorePopup 当帧弹，避免双份。
function TetrisClientBattle:OnPopupFx(fromKey, seat, rows, delta, combo)
    if not ScorePopupClient.IsClientMode() then return end
    local from = tonumber(fromKey) or 0
    if from ~= 0 and from == self.selfKey then
        return
    end
    local fxSeat = tonumber(seat)
    local rend = self:_fxRendererForEvent(from, fxSeat)
    if not rend then
        print("[Popup][Client][WARN] P7_PopupFx 未定位 renderer from=" .. tostring(from) ..
            " seat=" .. tostring(fxSeat) .. " mine=" .. tostring(self._fxSeatMine)
            .. " other=" .. tostring(self._fxSeatOther))
        return
    end
    print("[Popup][Client] P7_PopupFx from=" .. tostring(from) .. " seat=" .. tostring(fxSeat)
        .. " delta=" .. tostring(delta) .. " combo=" .. tostring(combo))
    pcall(function() ScorePopupClient.Show(self.host, rend, rows, delta, combo) end)
    -- [ComboSprite] 同一份广播同时弹对方盘的「行数对应图片」3D Sprite（与飘字对称）
    pcall(function() ComboSpriteClient.Show(self.host, rend, rows) end)
end

-- 一局只结算一次：胜负上报（排行榜/引擎）由 TetrisClient:_endBattle 按 BO3 回合/最终决策。
function TetrisClientBattle:_settle(win, reason)
    if self._settled then return end
    self._settled = true
    -- [P8] 结算即停本地盘：重力 tick 与落块上报都检查 running，避免结算后继续跑/产生垃圾上报
    self.running = false
    -- [结算同步] Stop() 后 input 可能已置 nil（引擎 OnRoundEnd 抢先结束回合），补结算时不能再报错
    if self.input then pcall(function() self.input:Disable() end) end
    print("[P5] 结算: win=" .. tostring(win) .. " reason=" .. tostring(reason) .. " selfKey=" .. tostring(self.selfKey))

    -- 回调 TetrisClient 显示结算面板（带双方分数）+ 上报经济统计
    if self.onSettle then
        local myScore = (self.localGame and self.localGame.board.score) or 0
        local oppScore = self._lastOppScore or 0
        -- [Eco] 本场统计（供成就：徒手高手 / 四消达人）
        local stats = { noSkillWin = ((self._skillUsedCount or 0) == 0), bestQuad = self._quadCount or 0 }
        pcall(self.onSettle, win, myScore, oppScore, stats)
    end
end

-- [结算同步] 服务端权威顶出广播：对手已结束 → 本方判赢。
-- 不再依赖输方结算后已被掐断的 0.3s over 快照；_settle 自身幂等。
function TetrisClientBattle:OnOpponentTopOut(topKey)
    if self._settled then return end
    local b = self.localGame and self.localGame.board
    if b and b.isGameOver then
        -- 双方同时顶出：本地已判输，避免把同一事件误判成自己赢
        print("[P5][Sync] 本方也已顶出，忽略对手顶出广播 topKey=" .. tostring(topKey))
        return
    end
    print("[P5][Sync] 收到权威顶出 topKey=" .. tostring(topKey) ..
          " selfKey=" .. tostring(self.selfKey) .. " → 本方判赢")
    self:_settle(true, "opponent-topout-rpc")
end

-- 排行榜数据到达（胜场 + 豆数；仅本地展示缓存，不写存档）
function TetrisClientBattle:OnLeaderboard(list, beanList)
    self._leaderboard = list
    self._beanLeaderboard = beanList
    print("[P5] Battle 收到排行榜数据 胜场=" .. tostring(type(list) == "table" and #list or 0) ..
          " 豆数=" .. tostring(type(beanList) == "table" and #beanList or 0))
    if self.onLeaderboard then pcall(self.onLeaderboard, list, beanList) end
end

-- [P7] 玩家信息（服务端下发 {playerKey,name,avatarIndex}）：按 selfKey 区分我方/对方。
-- 双人：另一名真人即对方；单人：对方用 AI 难度名 + 专属 AI 头像（不再用 AvatarPresets 序号）。
function TetrisClientBattle:OnPlayerInfo(list)
    if type(list) ~= "table" then return end
    local myName, myAvatar, oppName, oppAvatar = nil, 0, nil, nil
    local oppAvatarKey = nil
    local oppFound = false
    self._oppPlayerKey = 0
    for _, e in ipairs(list) do
        if type(e) ~= "table" then goto continue end
        if e.playerKey == self.selfKey then
            myName = e.name
            myAvatar = e.avatarIndex or 0
        else
            oppName = e.name
            oppAvatar = e.avatarIndex or 0
            oppFound = true
            self._oppPlayerKey = e.playerKey or 0
        end
        ::continue::
    end
    self._isAIOpponent = not oppFound   -- 换皮按对手身份分流：AI 用我的皮肤，真人用对手皮肤
    if not oppFound then   -- 单人 AI 对手：名字取难度名，头像按难度取专属 key
        oppName = self.aiName or "AI"
        oppAvatar = (myAvatar + 1) % 8
        local A = Config.AvatarUI or {}
        local keys = A.AIAvatarKeys or {}
        local level = self.aiLevelKey or "Normal"
        oppAvatarKey = keys[level] or keys.Normal or keys.Easy or keys.Hard
        print("[P7] AI 头像 level=" .. tostring(level) .. " key=" .. tostring(oppAvatarKey))
    end
    print("[P7] 玩家信息: 我方=" .. tostring(myName) .. " idx=" .. tostring(myAvatar) ..
        " 对方=" .. tostring(oppName) .. " idx=" .. tostring(oppAvatar))
    if self.onPlayerInfo then
        pcall(self.onPlayerInfo, myName, oppName, myAvatar, oppAvatar, self._oppPlayerKey, oppAvatarKey)
    end
end

function TetrisClientBattle:Start()
    if self.running then return end
    self.running = true
    TetrisClientBattle.Current = self
    print("[P4] 启动单人闭环双盘渲染")

    -- 本地盘：origin 在世界原点偏左（X = -8m），对手盘偏右（X = +8m），Z 顶行 10m
    local originLocal = { X = -8.0, Y = 0.0, Z = 10.0 }
    local originOpp = { X = 8.0, Y = 0.0, Z = 10.0 }
    local right = { X = 1.0, Y = 0.0, Z = 0.0 }

    self.localRenderer = ClientRenderer:new(originLocal, right)
    self.oppRenderer = ClientRenderer:new(originOpp, right)

    -- [对战] 先取真实玩家 key：versus 事件按 fromKey 过滤自己，必须用真实 key 而非占位 1
    -- [结算同步] TetrisClient 已注入权威本地玩家 key 时保持它：顶出广播过滤自己与
    -- P5_ReportResult 的 playerKey 必须是同一个值，否则服务端反推双方胜负会错位。
    pcall(function()
        if (self.selfKey or 0) ~= 0 then return end
        local ps = Game:GetPlayerStateByPlayerKey(nil)
        if ps and ps.GetPlayerKey then self.selfKey = ps:GetPlayerKey() or 0 end
    end)

    -- [PieceQueue] 从源头注入服务端统一序列：reset 内 fillQueue+spawn 取到的首块=序列[1]，
    -- 双方/AI 按各自游标消费，同一序号落同一种方块（Hold 多吃一块导致的错位按既定语义接受）。
    -- [单人初始盘面] 仅单人 AI 模式按所选难度预填；双人对战 aiLevelKey=nil → 空盘开局。
    -- 配置位置：Common/TetrisConfig.lua → AI.DifficultyLevels.<Easy|Normal|Hard>.InitialLayout
    local layout = (Config.GetInitialLayout and Config.GetInitialLayout(self.aiLevelKey)) or nil
    self._initialLayout = layout
    local board = Board:new(self.pieceQueue, self.pieceQueueLen, layout)
    -- [下落速度] 单人打 AI 时真人盘走 FallInterval（0.8/0.3/0.1），AI 盘另走 AIFallInterval（0.8/0.22/0.05）。
    -- 重力调度/落地延迟统一走 board:getGravityInterval()；双人 aiLevelKey=nil → 保持原速。
    local humanFallInterval = (Config.GetHumanFallInterval and Config.GetHumanFallInterval(self.aiLevelKey)) or nil
    self._humanFallInterval = humanFallInterval
    if humanFallInterval then board.gravityIntervalOverride = humanFallInterval end
    print("[PQ][Battle] 本地盘建板 len=" .. tostring(self.pieceQueueLen or 0) ..
        " 首块=" .. tostring(board.active and board.active.type) ..
        " 预填=" .. tostring(layout ~= nil) .. " 难度=" .. tostring(self.aiLevelKey) ..
        " 真人下落间隔=" .. tostring(humanFallInterval or board:getGravityInterval()) .. "s")
    -- [落石修复] 注入精简 game 桩：Board:beginRockfallClear 需要 self.game 才走"特效+延迟清除+坍塌"正常路径；
    -- 客户端纪律不设完整 game（避免其它回调副作用），这里只暴露落石收尾必需的三个方法，
    -- 绑定到 localGame（在其构造后填充）。其余 Board 回调（PlayItemSound 等）保持 nil，pcall 下静默跳过。
    board.game = {
        OnRockfallStart = function()
            -- 落石开始/新一轮：立即启动石头下落循环（无需等重力 tick 兜底）
            if self.localGame then self.localGame:_scheduleRockfall() end
        end,
        BeginRockfallClearSequence = function(rows)
            if self.localGame then self.localGame:BeginRockfallClearSequence(rows) end
        end,
        ScheduleRockfallClearResume = function() end,  -- 收尾已并入 BeginRockfallClearSequence 定时器
        ScheduleStoneFall = function()
            -- 落石消行后若还有石头，重启 ClientGame 的石头下落循环
            if self.localGame then self.localGame:_scheduleRockfall() end
        end,
        OnRockfallEnd = function()
            if self.localGame then self.localGame:OnRockfallEnd() end
        end,
        -- [落地→爆炸提速] Board 满行锁定时通知：由 ClientGame 用 LockFlashDelay 短定时器
        -- 提前触发 doClear，不再干等 0.8s 的重力 tick。
        OnLockPaused = function()
            if self.localGame then self.localGame:_scheduleLockFlash() end
        end,
    }
    self.localGame = ClientGame:new(board, {
        renderer = self.localRenderer,
        -- [特效客户端化] 真人盘消行当帧本地播（方块消失瞬间=特效起播），绕开服务端 RPC 往返延迟。
        onClearFx = function(rows, blastRows, blastFx)
            -- [Eco] 成就统计：本场四行消除次数（"四消达人"要求单场≥3次）
            local rowCount = rows and #rows or 0
            if rowCount >= 4 then self._quadCount = (self._quadCount or 0) + 1 end
            print("[ClearFxClient] onClearFx 触发 rows=" .. tostring(rowCount)
                .. " blastRows=" .. tostring(blastRows and #blastRows or 0)
                .. " blastFx=" .. tostring(blastFx and #blastFx or 0))
            if not self.localRenderer then
                print("[ClearFxClient][WARN] onClearFx 无 localRenderer，跳过")
                return
            end
            local okRow, errRow = pcall(function()
                ClearFxClient.PlayRow(self.localRenderer, rows, blastRows, self.host)
            end)
            if not okRow then print("[ClearFxClient][ERR] PlayRow 异常: " .. tostring(errRow)) end
            if type(blastFx) == "table" and #blastFx > 0 then
                local okCol, errCol = pcall(function()
                    ClearFxClient.PlayColumn(self.localRenderer, blastFx, self.host)
                end)
                if not okCol then print("[ClearFxClient][ERR] PlayColumn 异常: " .. tostring(errCol)) end
            end
        end,
        -- [飘字客户端化 2026-11-29] 我方消行当帧本地弹 +XX / 连击评价（renderer=我方盘）
        onScorePopup = function(rows, delta, combo)
            if not ScorePopupClient.IsClientMode() then return end
            if not self.localRenderer then
                print("[Popup][Client][WARN] onScorePopup 无 localRenderer，跳过")
                return
            end
            pcall(function()
                ScorePopupClient.Show(self.host, self.localRenderer, rows, delta, combo)
            end)
        end,
        -- [ComboSprite 客户端化] 我方消行当帧本地弹「行数对应图片」3D Sprite（盘面左侧，替代旧 2D ComboImg）
        onComboSprite = function(rows)
            if not self.localRenderer then
                print("[ComboSprite][Client][WARN] onComboSprite 无 localRenderer，跳过")
                return
            end
            pcall(function()
                ComboSpriteClient.Show(self.host, self.localRenderer, rows)
            end)
        end,
        -- [对战] versus.Send 用冒号调用，首参是 versus 表本身；上报到服务端中转广播
        versus = { Send = function(_, kind, n, fromKey, payload)
            pcall(function()
                local gs = Game:GetGameState()
                if gs then gs:CallServerFunction("P5_VersusEvent", kind, n, fromKey, payload) end
            end)
            -- [垃圾特效·客户端版] 我方扔垃圾：拖尾从我方盘 → 对手盘（起点用本方真实消行行号）
            if kind == "garbage" then
                local rows = self.localGame and self.localGame._lastClearRows or nil
                pcall(function()
                    GarbageFxClient.Play(self.host, self.localRenderer, self.oppRenderer, rows)
                end)
            end
            print("[Versus][Client] 上报 kind=" .. tostring(kind) .. " n=" .. tostring(n) ..
                " from=" .. tostring(fromKey))
        end },
        scheduler = { After = function(delay, fn) self.host:AddTimerOnce(delay, fn) end },
        playerKey = self.selfKey,
        audio = self.audio,
    })
    -- [技能修复] 把开局前注入的已选技能传给逻辑层，否则 selectedSkills 恒空 → UseSkill 永远 notSelected
    if self.selectedSkill then
        pcall(function() self.localGame:SetSkills({ self.selectedSkill }) end)
    end
    print("[Skill] 已选技能注入: " .. tostring(self.selectedSkill) ..
        " → selectedSkills=" .. tostring(#(self.localGame.selectedSkills or {})))
    -- [P7] 不再立即 Start：等「盘面基底已到 + loading 已隐藏」才在 _tryBeginFall 里启动（原 self.localGame:Start() 已迁出）
    print("[P4] 本地盘 ClientGame 已构建（等待盘面基底）, 重力间隔=" .. tostring(board:getGravityInterval()))

    -- 诊断：6 个操作按钮 InstanceID 是否在当前工程注册（决定能否接输入）
    local U = Config.UI or {}
    print("[P4] CreativeInstance 存在=" .. tostring(type(CreativeInstance) == "table") ..
        " 按钮解析: Left=" .. tostring(U.BtnLeft) .. " Right=" .. tostring(U.BtnRight) ..
        " Roll=" .. tostring(U.BtnRoll) .. " Down=" .. tostring(U.BtnDown) ..
        " Hold=" .. tostring(U.BtnHold) .. " Skill=" .. tostring(U.BtnSkill))

    -- 接输入：包装 sink 统计每次按钮动作，验证输入真的驱动本地盘
    local selfRef = self
    local gameRef = self.localGame
    local inputSink = setmetatable({}, {
        __index = function(_, k)
            local v = gameRef[k]
            if type(v) == "function" then
                return function(_, ...)
                    if k == "ApplyAction" then
                        selfRef._inputCount = (selfRef._inputCount or 0) + 1
                        local act = ...
                        -- [Eco] 成就统计：本场技能释放次数（"徒手高手"要求=0）
                        if type(act) == "table" and (act.type == "skill" or act.action == "skill") then
                            selfRef._skillUsedCount = (selfRef._skillUsedCount or 0) + 1
                        end
                        if selfRef._inputCount % 5 == 0 then
                            print("[P4] 输入累计=" .. tostring(selfRef._inputCount) ..
                                " 最近动作=" .. tostring(type(act) == "table" and act.type or "?"))
                        end
                    end
                    local result = v(gameRef, ...)
                    -- 操作后立即刷新本地盘渲染，避免等 0.8s 重力 tick 才有反馈
                    if k == "ApplyAction" and selfRef.localRenderer then
                        pcall(function() selfRef.localRenderer:Update(gameRef:BuildRenderState()) end)
                    end
                    -- [P8] 硬降/操作导致落定后，立即把该块上报服务端权威重放
                    if k == "ApplyAction" then selfRef:_reportLockedPieces() end
                    return result
                end
            end
            return v
        end,
    })
    self.input = ClientInput:new(self.host, inputSink, self.selectedSkill)
    self.input:Enable()
    print("[P4] ClientInput 已启用，可点击左右/旋转/下落按钮操作本地盘")

    -- 取本地玩家 key（结算上报用）
    pcall(function()
        local ps = Game:GetPlayerStateByPlayerKey(nil)
        if ps and ps.GetPlayerKey then self.selfKey = ps:GetPlayerKey() or 0 end
    end)
    print("[P5] 本地玩家 key=" .. tostring(self.selfKey))

    -- [BigFrame3D] board 已在上面构建（reset→fillQueue，nextQueue[1]/holdType 此刻已可读），
    -- 立即上报一次 hold/next 给服务端灌 3D 大框。原逻辑只在 gravityTick 里上报，而重力循环
    -- 要等 loading 隐藏 + 盘面基底就绪后才启动，首次上报晚约一个重力周期（~0.8s），
    -- 导致进对局初秒大框仍是默认图。这里提前上报，不等重力循环。
    self:_reportBigFrame()

    -- [P7] 请求服务端分配玩家名字+头像序号（服务端按 playerKey 排序分配，回传 P7_PlayerInfo）
    pcall(function()
        local gs = Game:GetGameState()
        if gs then gs:CallServerFunction("P7_RequestPlayerInfo") end
    end)

    -- [P5-5b/权威人数] 模式判断推迟到盘面基底就绪后，用服务端下发的 seat(playerKey) 判定。
    -- 本地 GetAllPlayerStates 只作兜底（可能只返回 relevant 玩家→误判单人），见 _setupMode。
    local fallbackCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then fallbackCount = ps:Num() end
    end)
    self._fallbackPlayerCount = fallbackCount

    -- [P7] 盘面基底：优先取开局广播缓存，否则请求服务端重发；5s 超时用占位基底保证不卡死
    local pending = TetrisClientBattle.PendingBoardTransform
    if pending then
        TetrisClientBattle.PendingBoardTransform = nil
        self:OnBoardTransform(pending)
    else
        pcall(function()
            local gs = Game:GetGameState()
            if gs then gs:CallServerFunction("P7_RequestBoardTransform") end
        end)
    end
    local battleRef = self
    self.host:AddTimerOnce(5.0, function()
        if not battleRef._boardReady and battleRef.running then
            print("[P7][Battle][WARN] 盘面基底 5s 未到，使用占位基底继续")
            battleRef._boardReady = true
            battleRef:_setupMode(nil)   -- 无权威 seat 数据，回退本地人数
            battleRef:_tryBeginFall()
        end
    end)
end

-- [P5-5b/权威人数] 用服务端下发的 seat.playerKey（非0=该 seat 有真人）判定单/双人，启动对应流程。
-- 幂等：_modeStarted 保证 AI/快照上报只启动一次。realCount 为 nil 时回退本地 GetAllPlayerStates 值。
function TetrisClientBattle:_setupMode(realCount)
    if self._modeStarted or not self.running then return end
    local count = realCount
    if count == nil then count = self._fallbackPlayerCount or 0 end
    self.isVersus = count >= 2
    self._modeStarted = true
    -- [BG] 背景图已在技能选择阶段由 TetrisClient:_prepareBackgroundFromSkin 定好；
    -- 这里不再改图键，避免覆盖玩家装备的皮肤图。
    print("[P5-5b] 模式确定(权威人数=" .. tostring(count) .. ") → " .. (self.isVersus and "双人" or "单人AI"))
    if self.isVersus then
        -- [单人初始盘面] 双保险：若开局前 IsVersusMode() 判晚导致本地盘误预填，权威人数到齐后这里清掉，
        -- 同时取消开局消行；不动 active/nextQueue，避免破坏统一下方块序列。
        if self._initialLayout then
            local b = self.localGame and self.localGame.board
            if b then
                for r = 1, b.rows do
                    for c = 1, b.cols do b.grid[r][c] = nil end
                end
                b._clearFullRows = nil
                b.pendingClearedRows = nil
                pcall(function() self.localRenderer:Update(self.localGame:BuildRenderState()) end)
            end
            self._initialLayout = nil
            print("[Init] 双人模式：已清除误预填的配置盘（空盘开局）")
        end
        -- 双人：定期上报本地盘快照给服务端中转（带 senderKey）
        -- [去重] 与 AI 盘同规则：画面没变就不发（0.3s 定时已满足 0.1s 最小间隔），
        -- 首份、over 立即发；静止每 1s 补发一次，防止对手 Battle 尚未就绪时丢掉一份。
        local battleRef = self
        battleRef._reportSnapElapsed = 0
        battleRef._reportSender = Snapshot.NewFrameSender(0)
        battleRef._reportResume = nil
        local function reportSnapshot()
            -- [AI接管] 对方已由 AI 接管：停止真人快照上报（服务端不再中转，避免与 AI 快照竞争）
            if not battleRef.running or not battleRef.localGame or battleRef._opponentIsAI then return end
            battleRef:_reportVersusFrame()
            battleRef.host:AddTimerOnce(0.3, reportSnapshot)
        end
        self.host:AddTimerOnce(0.3, reportSnapshot)
    else
        -- 单人：请求服务端启动 AI（仅进入 Battle 后触发，服务端 P5_RequestAI 幂等）
        -- 同时把玩家所选技能 key 传给 AI，AI 用与玩家相同的技能
        pcall(function()
            local gs = Game:GetGameState()
            if gs then
                gs:CallServerFunction("P5_RequestAI", self.quality or 0.8, self.selectedSkill, self.aiLevelKey)
            end
        end)
    end
end

-- [P5-5b] 上报一帧本地盘给服务端中转（帧格式见 TetrisSnapshot.FromFrame，带 senderKey）。
-- 续盘信息只在变化或带盘面时携带，服务端用它给 AI 接管续盘留底；对手收到的中转帧不含这部分。
function TetrisClientBattle:_reportVersusFrame()
    local board = self.localGame.board
    self._reportSnapElapsed = (self._reportSnapElapsed or 0) + 0.3
    local now = self._reportSnapElapsed
    local f = self._reportSender:Next(board, now, false)
    if not f then return end   -- 同一画面且未到 1s 心跳点：跳过本次上报
    local resume = Snapshot.EncodeResume(board)
    local withResume = f.withGrid or resume ~= self._reportResume
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then
            gs:CallServerFunction("P5_ReportFrame", self.selfKey, f.gridVer, f.withGrid and f.grid or "",
                f.act, f.score, f.over, withResume and resume or "")
        end
    end)
    if not ok then
        print("[P5][Client] 快照上报失败: " .. tostring(err))
        return
    end
    self._reportSender:Commit(f, now)
    if withResume then self._reportResume = resume end
end

-- [P7 控制权] 按本地 pawn 与两个盘面中心的水平距离判定「我方盘」。
-- 坐标单位：pawn 位置来自 Class API=cm，盘面 origin/right 来自 BoardTransform=m；比较前统一换算成 m。
-- 返回 { mineIdx=1|2, px, py, d0, d1 }；失败返回 nil, 原因。
function TetrisClientBattle:_resolveSeatsByPosition(seats)
    local s0, s1 = seats[1], seats[2]
    if type(s0) ~= "table" or type(s1) ~= "table" then return nil, "seat 数据不完整" end
    if not (s0.origin and s0.right and s1.origin and s1.right) then return nil, "seat 基底缺失" end

    -- Game:GetPlayerCharacterByPlayerKey(nil) 在客户端省略 key 即本地 pawn（LuaHint @realm Both）。
    local okPawn, pawn = pcall(function()
        return Game:GetPlayerCharacterByPlayerKey(nil)
    end)
    if not okPawn or not pawn then return nil, "未取到本地 pawn" end
    local okLoc, loc = pcall(function() return pawn:K2_GetActorLocation() end)
    if not okLoc or not loc or loc.X == nil or loc.Y == nil then
        return nil, "本地 pawn 坐标不可用"
    end
    local px, py = (tonumber(loc.X) or 0) / 100.0, (tonumber(loc.Y) or 0) / 100.0  -- cm → m

    -- origin = 左上角第 1 格中心；盘心 = origin + right * ((Cols-1)*step/2)。
    local cols = (Config.Board or {}).Cols or 10
    local halfW = (((tonumber(cols) or 10) - 1) * STEP_M) / 2.0
    local function centerXY(s)
        local r = s.right
        return {
            X = (tonumber(s.origin.X) or 0) + (tonumber(r.X) or 0) * halfW,
            Y = (tonumber(s.origin.Y) or 0) + (tonumber(r.Y) or 0) * halfW,
        }
    end
    local c0, c1 = centerXY(s0), centerXY(s1)
    local function dist2(c)
        local dx, dy = px - c.X, py - c.Y
        return dx * dx + dy * dy
    end
    local d0, d1 = dist2(c0), dist2(c1)
    return { mineIdx = (d0 <= d1) and 1 or 2, px = px, py = py, d0 = d0, d1 = d1 }
end

-- [P7] 应用服务端下发的盘面基底。
-- 【控制权】主判据 = 本地 pawn 到盘面中心距离（近者为我方盘），必须早于 SetBasis/3D 挂件生成；
-- 坐标取不到时才回退 selfKey 匹配，再退 seat0 兜底（仅单人/异常场景）。
function TetrisClientBattle:OnBoardTransform(seats)
    if type(seats) ~= "table" or #seats < 2 then return end
    local mine, other = nil, nil
    local mineIdx, otherIdx = nil, nil

    local okPos, posInfo, posErr = pcall(function() return self:_resolveSeatsByPosition(seats) end)
    if okPos and type(posInfo) == "table" and posInfo.mineIdx then
        mineIdx = posInfo.mineIdx
        otherIdx = (mineIdx == 1) and 2 or 1
        print("[P7][Battle][Seat] 坐标判据生效: pawn=(" .. tostring(posInfo.px) .. "," ..
            tostring(posInfo.py) .. ")m d0=" .. tostring(math.sqrt(posInfo.d0)) ..
            "m d1=" .. tostring(math.sqrt(posInfo.d1)) .. "m → 我方 seat" .. tostring(mineIdx - 1) ..
            " selfKey=" .. tostring(self.selfKey))
        mine, other = seats[mineIdx], seats[otherIdx]
        if type(mine) ~= "table" or type(other) ~= "table" or
           not mine.origin or not mine.right or not other.origin or not other.right then
            mine, other, mineIdx, otherIdx = nil, nil, nil, nil
        end
    else
        local reason = (not okPos) and tostring(posInfo) or tostring(posErr or "坐标判据失败")
        print("[P7][Battle][Seat] 坐标判据不可用(" .. reason .. ")，回退 selfKey/占位兜底")
    end

    if not mineIdx then
        for i, s in ipairs(seats) do
            if type(s) == "table" and s.origin and s.right then
                if s.playerKey == self.selfKey and s.playerKey ~= 0 then
                    mine, mineIdx = s, i
                elseif not other then
                    other, otherIdx = s, i
                end
            end
        end
        -- 单人时若 selfKey 未匹配（如 selfKey=0 或读取晚于广播），退化为 seat0=自己、seat1=AI/对手
        if not mine then mine, mineIdx = seats[1], 1 end
        -- [修复] other 不能与 mine 同座：selfKey=0 时上面的循环会把 seat0 先塞进 other。
        if not other or other == mine then
            otherIdx = (mineIdx == 1) and 2 or 1
            other = seats[otherIdx]
        end
    end
    if not mine or not other or not mine.origin or not mine.right or not other.origin or not other.right then return end
    -- [双人修复 2026-12-07] 两个 seat 的 playerKey 都非 0 = 真人对战（与服务端 versusKnown 同判据）。
    -- 下面这段「权威 key 校正坐标判据」是按单人设计的（单人另一 seat key=0，真人 key 唯一可信）；
    -- 双人时服务端 seat 映射若判错，校正会把客户端本来算对的坐标判据强行改错 → 双方盘面/控制权互换。
    -- 故双人一律以「本地 pawn 离哪个盘近」的坐标判据为准，不按服务端 key 映射回改。
    local k0 = tonumber(seats[1] and seats[1].playerKey) or 0
    local k1 = tonumber(seats[2] and seats[2].playerKey) or 0
    local versusKnown = (k0 ~= 0 and k1 ~= 0)
    -- [修复] 权威 playerKey 校正坐标判据（仅单人）：服务端 seats[].playerKey 可信；
    -- 单人传送过渡期坐标判据偶发把玩家↔盘面判反（服务端 BroadcastBoardTransform 注释已记录），
    -- 判反会让 localRenderer.rightM 取到相反盘 → boardYaw 差 180°，
    -- 叠加普通行 SideOffsetM=6 + Scale=7.2³ 后整条出画。
    local curKey = tonumber(self.selfKey) or 0
    if versusKnown then
        print("[P7][Battle][Seat] 双人模式：跳过权威 key 校正，以坐标判据为准 mineIdx="
            .. tostring((mineIdx or 0) - 1) .. " selfKey=" .. tostring(curKey))
    end
    if curKey ~= 0 and not versusKnown then
        for i, s in ipairs(seats) do
            if type(s) == "table" and tonumber(s.playerKey) == curKey then
                if i ~= mineIdx then
                    print("[P7][Battle][Seat] 坐标判据与权威 key 冲突，改用 playerKey 匹配 seat"
                        .. tostring(mineIdx - 1) .. " → " .. tostring(i - 1))
                    mineIdx, otherIdx = i, (i == 1) and 2 or 1
                    mine, other = seats[mineIdx], seats[otherIdx]
                end
                break
            end
        end
    end
    -- [特效客户端化] 记录几何 seat(0/1，=索引-1) 到我方/对手的映射，供 clearFx 事件选 renderer
    self._fxSeatMine = (mineIdx or 1) - 1
    self._fxSeatOther = (otherIdx or 2) - 1
    -- [修复] 单人 selfKey 回填：selfKey=0 会让 _fxRendererForEvent 退化到 seat 缓存分支，
    -- BoardTransform 晚到时整局丢 AI 盘消行特效；用服务端权威 playerKey 补齐。
    if (tonumber(self.selfKey) or 0) == 0 then
        local mineKey = tonumber(mine.playerKey) or 0
        if mineKey ~= 0 then
            self.selfKey = mineKey
            if self.host and (tonumber(self.host.selfKey) or 0) == 0 then
                self.host.selfKey = mineKey
            end
            print("[P7][Battle][Seat] selfKey 回填(单人) = " .. tostring(mineKey))
        end
    end
    self._boardSeats = seats
    self._boardReady = true
    -- [权威人数] 两个 seat 中 playerKey 非 0 的个数 = 服务端权威真人数（单人另一 seat 为 0）
    local realCount = 0
    for _, s in ipairs(seats) do
        if type(s) == "table" and type(s.playerKey) == "number" and s.playerKey ~= 0 then
            realCount = realCount + 1
        end
    end
    -- [BG] 必须先定模式注入难度图键，再生成挂件，否则挂件首帧会灌成 Human
    self:_setupMode(realCount)
    if self.localRenderer then
        self.localRenderer:SetBasis(mine.origin, mine.right, mineIdx)
        pcall(function() self.localRenderer:Update(self.localGame:BuildRenderState()) end)
        -- [控制权] boardIndex 用坐标判据得到的真实 seat+1，不能用写死的 1/2：
        -- 我方盘可能是 seat1，此时 3D 挂件的朝向偏置/索引必须跟物理盘面走。
        pcall(function() self.localRenderer:EnsureBackgroundWidget(mineIdx) end)
        -- [视角] 我方盘只生成大框；对方盘只生成小框（分数映射保持原样）
        pcall(function() self.localRenderer:EnsureSceneWidgets(mineIdx, "big") end)
        self:_reportBigFrame()
    end
    if self.oppRenderer then
        self.oppRenderer:SetBasis(other.origin, other.right, otherIdx)
        pcall(function() self.oppRenderer:EnsureBackgroundWidget(otherIdx) end)
        pcall(function() self.oppRenderer:EnsureSceneWidgets(otherIdx, "small") end)
    end
    -- [Skin] 挂件已生成，再补一次换皮（_startBattle 时 renderer 尚未创建，皮肤键没落到实例上）
    print("[BG] 盘面就绪 onBackgroundReady=" .. tostring(self.onBackgroundReady ~= nil))
    if self.onBackgroundReady then pcall(self.onBackgroundReady) end
    print("[P7][Battle] 盘面基底已应用 我方 origin=(" .. tostring(mine.origin.X) .. "," ..
        tostring(mine.origin.Y) .. "," .. tostring(mine.origin.Z) .. ") 对手 origin=(" ..
        tostring(other.origin.X) .. "," .. tostring(other.origin.Y) .. "," .. tostring(other.origin.Z) .. ")")
    self:_tryBeginFall()
end

-- [P7] loading 隐藏事件：由 TetrisClient 在 EnterBattle 后显式通知。
function TetrisClientBattle:SetLoadingHidden()
    self._loadingHidden = true
    self:_tryBeginFall()
end

-- [P7] 两条件齐备才启动本地盘下落（重力循环从 Start 迁出，避免 loading 期间就落块）。
-- [BigFrame3D] 大框已改客户端生成：hold/next/backlight 直接写本地 renderer，不再发 RPC。
function TetrisClientBattle:_reportBigFrame()
    local game = self.localGame
    local board = game and game.board
    if not board then return end
    local ht = board.getHoldType and board:getHoldType() or nil
    local nq = board.getNextQueue and board:getNextQueue() or nil
    local nt = (nq and nq[1]) or nil
    local bl = (board.attackBonusNext and board.attackBonusNext > 0) and true or false
    -- 变更检测：nil 用哨兵 "#" 区分「未初始化」与「真的无内容(nil)」
    local hk = ht == nil and "#" or tostring(ht)
    local nk = nt == nil and "#" or tostring(nt)
    if self._bfLastHold == hk and self._bfLastNext == nk and self._bfLastBL == bl then return end
    self._bfLastHold, self._bfLastNext, self._bfLastBL = hk, nk, bl
    print("[BigFrame3D][Client] 本地灌图 hold=" .. tostring(ht) .. " next=" .. tostring(nt) ..
        " backlight=" .. tostring(bl) .. " selfKey=" .. tostring(self.selfKey))
    if self.localRenderer then
        pcall(function() self.localRenderer:SetBigFrameHoldNext(ht, nt, bl) end)
    end
end

function TetrisClientBattle:_tryBeginFall()
    if self._quitFrozen then return end
    if not (self._boardReady and self._loadingHidden and not self._fallStarted) then return end
    self._fallStarted = true
    local board = self.localGame and self.localGame.board
    if not board then return end
    self.localGame:Start()
    print("[P4] BeginFall：loading已隐藏+盘面基底已就绪，本地盘开始下落")
    local selfRef = self
    -- [初始消行] 按本次所选难度的同一份 layout 决定；双人无 layout → 不触发。
    local IC = self._initialLayout
    if IC and IC.Enabled and IC.AutoClearOnStart then
        self.host:AddTimerOnce(0.3, function()
            if not selfRef.running or not selfRef.localGame then return end
            local b = selfRef.localGame.board
            if not b or b:isOver() then return end
            local n = b:clearLines(false)
            if n and n > 0 then
                -- [修复] 开局无分消行不播特效，主动消费掉行号标记，
                -- 避免残留到下一次真实消行被 _startClearSequence 误用。
                b:consumeClearedRows()
                pcall(function() selfRef.localRenderer:Update(selfRef.localGame:BuildRenderState()) end)
                print("[Init] 开局预填消行 " .. tostring(n) .. " 行（不计分）")
            end
        end)
    end
    local function gravityTick()
        if not selfRef.running or not selfRef.localGame then return end
        local okTick, errTick = pcall(function()
            selfRef.localGame:tick()
            -- [对战] 轮询 swap 落地回执（解施法方 SK08 CD）
            selfRef.localGame:pollVersusFeedback()
            selfRef.localRenderer:Update(selfRef.localGame:BuildRenderState())
            -- [BigFrame3D] 上报 hold/next/backlight 给服务端灌 3D 大框（变更检测，避免每帧发 RPC）
            selfRef:_reportBigFrame()
            -- [P8] 重力自然落定也上报（与硬降同走 lockPiece 旁路记录，seq 去重）
            selfRef:_reportLockedPieces()
            if selfRef.onHud then pcall(selfRef.onHud, selfRef.localGame:BuildUIState(), selfRef._lastOppScore or 0) end
            selfRef._tickCount = selfRef._tickCount + 1
            if selfRef._tickCount % 20 == 0 then
                local rs = selfRef.localGame:BuildRenderState()
                local cnt = 0
                for _, line in pairs(rs.grid or {}) do for _ in pairs(line) do cnt = cnt + 1 end end
                print("[P4] 本地盘 tick#" .. tostring(selfRef._tickCount) ..
                    " 已落格数=" .. tostring(cnt) ..
                    " score=" .. tostring(rs and selfRef.localGame.board.score or 0))
            end
            if selfRef.localGame.board:isOver() then
                selfRef:_settle(false, "local-over")
                selfRef.input:Disable()
            end
        end)
        if not okTick then
            -- [修复] 断点：任何单帧异常都打日志，但绝不中断重力循环的递归调度。
            print("[P4][ERR] gravityTick 报错(已隔离，循环继续): " .. tostring(errTick))
        end
        -- [修复] 无论本帧成败都重新调度；结算时 _settle 会把 running 置 false，循环自然停。
        if selfRef.running and selfRef.localGame then
            selfRef.host:AddTimerOnce(selfRef.localGame.board:getGravityInterval(), gravityTick)
        end
    end
    self.host:AddTimerOnce(board:getGravityInterval(), gravityTick)
end

-- [AI接管] 对方退出后服务端简单 AI 静默接管：对手盘切收 AI 快照；不冻结、不清 renderer。
function TetrisClientBattle:OnAITakeover(quitterKey, seat, gen)
    if self._opponentIsAI and self._takeoverGen == (tonumber(gen) or 0) then return end
    self._opponentIsAI = true
    self._takeoverQuitterKey = tonumber(quitterKey) or 0
    self._takeoverGen = tonumber(gen) or 0
    -- 接管前若已因旧退出提示冻结（竞态），撤销冻结标记；battle 本身未 Stop，重力链按 running 续跑
    self._quitFrozen = false
    print("[AITakeover][Battle] 对手盘切 AI 快照 quitterKey=" .. tostring(self._takeoverQuitterKey) ..
        " seat=" .. tostring(seat) .. " gen=" .. tostring(self._takeoverGen) ..
        " running=" .. tostring(self.running))
end

-- 对手盘：由 GameState 的 P3_OnAIFrame / P5_OpponentFrame 把帧还原成快照后调用，画到右侧盘面。
function TetrisClientBattle:OnOpponentSnapshot(snap)
    if not self.running or not self.oppRenderer then return end
    -- [AI接管] 过滤退出方迟到真人快照（senderKey==quitterKey），避免与 AI 快照打架造成盘面回跳
    if self._opponentIsAI and type(snap) == "table" then
        local sk = tonumber(snap.senderKey) or 0
        if sk > 0 and sk == self._takeoverQuitterKey then return end
    end
    local rs = Snapshot.ToRenderState(snap)
    self.oppRenderer:Update(rs)
    -- [S3D] 小框(BehindBoardWidget)改客户端生成后，对手分数由本地快照直接写。
    -- 约定：盘1小框显盘2分、盘2小框显盘1分 → 对手分数写「我方盘」renderer。
    if snap.score ~= nil then
        pcall(function() self.localRenderer:SetOpponentScore(snap.score) end)
    end
    -- [当前版本] 对手盘消行 3D 框已去掉（用户要求）；对手盘消行表现靠服务端粒子特效（全员可见）。
    -- snap.clearedRows 不再用于画框，仅渲染层数据刷新。
    if type(snap) == "table" and snap.score then self._lastOppScore = snap.score end
    self._oppCount = (self._oppCount or 0) + 1
    if self._oppCount % 5 == 0 then
        local cnt = 0
        for _, line in pairs(rs.grid or {}) do for _ in pairs(line) do cnt = cnt + 1 end end
        print("[P4] 对手盘 快照#" .. tostring(self._oppCount) .. " 已落格数=" .. tostring(cnt) ..
            " tag=" .. tostring(snap.tag))
    end
    -- [P5] AI 盘顶出 → 玩家赢，结算一次
    if snap.over then
        self:_settle(true, "opponent-over")
    end
end

-- [QuitPanel] 对方退出：冻结本盘下落/输入与 ClientGame 子定时器，保留盘面渲染。
-- 不结算、不 Stop()（Stop 会释放 renderer 让盘面消失）；gravityTick 的 running 门控
-- 在下一次定时器触发时停止续链，_tryBeginFall 的 _quitFrozen 门控阻止迟到启动。
function TetrisClientBattle:FreezeForOpponentQuit()
    if self._quitFrozen then return end
    self._quitFrozen = true
    self.running = false
    if self.input then pcall(function() self.input:Disable() end) end
    if self.localGame then pcall(function() self.localGame:Stop() end) end
    print("[QuitPanel][Battle] 已冻结方块下落 running=" .. tostring(self.running))
end

function TetrisClientBattle:Stop()
    self.running = false
    if self.input then pcall(function() self.input:Disable() end) end
    if self.localRenderer then self.localRenderer:Release() end
    if self.oppRenderer then self.oppRenderer:Release() end
    self.input, self.localRenderer, self.oppRenderer, self.localGame = nil, nil, nil, nil
    print("[P4] 停止，输入与 Renderer 已释放")
end

return TetrisClientBattle
