-- P3：服务端 AI 对手（纯数据，无界面/无 Actor/无结算/无排行榜）。
-- 持有一个 Board，用 TetrisAI 决策 + Bot 内部状态机推进，周期性产出快照供广播给客户端对手盘。
-- 只依赖 Common 纯逻辑 + host 的定时器，不依赖任何 Server 渲染/UI/音效模块。
local Board = require("EnvLua.Common.Tetris.TetrisBoard")
local TetrisAI = require("EnvLua.Common.Tetris.TetrisAI")
local Snapshot = require("EnvLua.Common.Tetris.TetrisSnapshot")
local TetrisConfig = require("EnvLua.Common.Tetris.TetrisConfig")

local TetrisAIDriver = {}
TetrisAIDriver.__index = TetrisAIDriver

-- 客户端 ClassicGameState 的同名方法接收，帧格式见 TetrisSnapshot.FromFrame。
local AI_FRAME_RPC = "P3_OnAIFrame"

-- 难度档位：按 quality 阈值划分（与 GameState 背景键 <=0.6/<=0.9 一致）；
-- 现在只用于技能释放等待回合数。下落速度：真人盘走 FallInterval（0.8/0.3/0.1），
-- AI 盘走 AIFallInterval（0.8/0.22/0.05 秒每格）。
--   easy   (<=0.6)：技能等 5 回合
--   normal (<=0.9)：技能等 3 回合
--   hard   (>0.9) ：满能量立即放技能
local function tierOf(quality)
    if quality <= 0.6 then return "easy" end
    if quality <= 0.9 then return "normal" end
    return "hard"
end

-- 把秒数换算成当前调度步数；快档步长 0.22/0.05 时，动画/落石仍按配置秒数对齐。
local function stepsFor(seconds, step)
    return math.max(1, math.floor(seconds / (step or 0.1) + 0.5))
end

-- [Bot 多样性] 私有 LCG PRNG（纯算术，规避沙箱 Lua 版本位运算兼容风险）：
-- 不污染全局 math.random（真人盘/队列生成用），同一 seed 可完整复现一局 AI 行为便于验证，
-- 不同 seed 令 Bot 每局打法不同。数值控制在 2^31 内，乘法不丢整数精度。
local function makeRng(seed)
    local s = math.floor(tonumber(seed) or 0) % 2147483647
    if s <= 0 then s = 16807 end
    return function()
        s = (s * 16807) % 2147483647
        return s / 2147483647
    end
end

function TetrisAIDriver:new(host, opts)
    opts = opts or {}
    local o = setmetatable({}, self)
    o.host = host
    o.quality = opts.quality or 0.8
    o.tag = opts.tag or "AI"
    -- [DualAI] >0 时快照只推给该 targetKey 的客户端；0/nil 保持旧行为（广播给所有）。
    o.targetKey = tonumber(opts.targetKey) or 0
    -- [PieceQueue] 服务端统一序列（与真人同源）；nil=回退本地随机（老路径/队列未就绪）
    o.pieceQueue = opts.pieceQueue or nil
    -- [单人初始盘面] 与真人盘同一份 layout（按所选难度）；nil=双人/无配置，不预填。
    o.initialLayout = opts.initialLayout or nil
    -- [AI 下落速度] AI 盘专用逐格间隔（秒）；nil=回退 Board 原重力（0.8）。
    o.gravityInterval = tonumber(opts.gravityInterval) or nil
    -- [AI接管] 退出方最后一帧快照：Start 建盘后 ApplyToBoard 续盘；nil=全新盘（原单人路径不变）。
    o.seedSnapshot = opts.seedSnapshot or nil
    local step = tonumber(opts.interval) or 0.1
    if step <= 0 then step = 0.1 end
    -- 快档（<=0.3s）直接用逐格间隔做步长，避免 Normal=0.22 被 0.1 步长量化出节奏抖动；
    -- 慢档保持 0.1s 步长，快照/动画不至于过疏。
    o.interval = step
    if o.gravityInterval and o.gravityInterval > 0 then
        if o.gravityInterval <= 0.3 then
            o.interval = o.gravityInterval
        else
            o.interval = math.min(step, o.gravityInterval)
        end
    end
    o.snapshotEvery = opts.snapshotEvery or 3 -- 每 N 步广播一次快照
    -- [快照节流] 以「累计步长时间」为时钟：相同画面不重复发；最快 0.1s 一条；
    -- 首份/over/带消行行号立即发；静止每 1s 补发一次，保证客户端 Battle 就绪后能拿到画面。
    o._snapElapsed = 0
    o._frameSender = Snapshot.NewFrameSender(0.1)
    o.board = nil
    o.running = false
    o.stepCount = 0
    o.aiSeq = 0
    o._timer = nil
    o._clearPhase = nil   -- 消行分阶段：showRows → showCollapse → 出块
    o._clearWait = 0      -- 当前阶段剩余等待步数
    -- [节奏对齐] 下落/落石用时间累计控制，与真人盘一致（不随 interval 步长）
    o._fallElapsed = 0    -- 普通方块重力累计（达 getGravityInterval 下落一格）
    o._stoneElapsed = 0   -- 落石累计（达 FallingStoneInterval 下落一格）
    -- [难度控制] 档位 + 技能释放等待回合数
    o.tier = tierOf(o.quality)
    o.skillDelayTurns = (o.tier == "easy" and 5) or (o.tier == "normal" and 3) or 0
    -- [Bot 多样性] 每局独立 seed → 私有 RNG → 打法风格/候选抖动/技能延迟都在档位范围内浮动。
    -- 不传 aiSeed（旧调用/兼容）时 _rng=nil，bestMove 走确定性分支，行为与历史完全一致。
    o.aiSeed = tonumber(opts.aiSeed) or nil
    if o.aiSeed then
        o._rng = makeRng(o.aiSeed)
        o.style = TetrisAI.PickStyle(o._rng)
        -- jitter 以「分数单位」计（evaluate 里一行=120）；10~25 只近优微调，不抽到烂解。
        o.jitter = 10 + math.floor((o._rng() or 0) * 16)
        -- 技能延迟在档位基准 ±1~2 回合内浮动（hard 仍保持 0~1，不破坏"满能量即放"手感）。
        if o.tier == "easy" then
            o.skillDelayTurns = 4 + math.floor((o._rng() or 0) * 3)      -- 4~6
        elseif o.tier == "normal" then
            o.skillDelayTurns = 2 + math.floor((o._rng() or 0) * 3)      -- 2~4
        else
            o.skillDelayTurns = math.floor((o._rng() or 0) * 2)          -- 0~1
        end
    else
        o.style, o.jitter = nil, 0
    end
    -- [技能] AI 用与玩家相同的技能；能量/回合状态（与真人规则一致：消行得 bar，满 NeedBars 换 power）
    o.skillKey = opts.skillKey or nil
    o._bars = 0
    o._power = 0
    o._turnsSinceCast = 0  -- 距上次释放技能已过的落块回合（用于「等待 X 回合」）
    return o
end

function TetrisAIDriver:Start()
    if self.running then return end
    -- [PieceQueue] 从源头注入统一序列：Board:new 内 reset 已 fillQueue+spawn 出首块（序列[1]），
    -- 不能再额外 spawn（原第 56 行已删），否则 AI 首块变序列[2]，与真人错开一位。
    self.board = Board:new(self.pieceQueue, self.pieceQueue and #self.pieceQueue or 0, self.initialLayout)
    -- [AI接管] 从退出方最后一帧快照续盘：grid/active/score/lines/nextQueue/hold 还原，对方盘不跳变。
    if self.seedSnapshot then
        local okApply, errApply = pcall(function()
            Snapshot.ApplyToBoard(self.seedSnapshot, self.board)
        end)
        print("[P3][AIDriver] 接管续盘 ApplyToBoard ok=" .. tostring(okApply) ..
            (okApply and "" or (" err=" .. tostring(errApply))))
    end
    -- [AI 下落速度] AI 盘专用间隔（AIFallInterval）注入 Board；真人盘另走 FallInterval。
    if self.gravityInterval then self.board.gravityIntervalOverride = self.gravityInterval end
    -- [单人初始盘面] 与真人盘一致：预填满行按同一开关开局无分消除（不计分/不污染 combo）。
    if self.initialLayout and self.initialLayout.AutoClearOnStart then
        local cleared = self.board:clearLines(false)
        if cleared and cleared > 0 then
            print("[P3][AIDriver] 开局预填消行 " .. tostring(cleared) .. " 行（不计分）")
        end
    end
    self.board.index = 1
    self.board.isAI = true
    self.running = true
    self.stepCount = 0
    self._snapElapsed = 0
    self._frameSender = Snapshot.NewFrameSender(0.1)
    self._prevRotateLockActive = nil   -- [SK01] 重开时重置锁定边沿基准
    print("[P3][AIDriver] Start quality=" .. tostring(self.quality) .. " tag=" .. tostring(self.tag) ..
        " pieceQueue=" .. tostring(self.pieceQueue and #self.pieceQueue or 0) ..
        " aiSeed=" .. tostring(self.aiSeed) .. " style=" .. tostring(self.style) ..
        " jitter=" .. tostring(self.jitter))
    self:_schedule()
end

function TetrisAIDriver:Stop()
    self.running = false
    -- [终局兜底] 停驱动前补发最后一份画面：over/终局可能被节流挡在 0.1s 窗口内，
    -- 这里强制发一次，保证客户端拿到终局帧用于结算/定格。
    if self.board then
        local okFinal, errFinal = pcall(function() self:_broadcastSnapshot(true) end)
        if not okFinal then
            print("[P3][AIDriver] 终局快照补发失败: " .. tostring(errFinal))
        end
    end
    print("[P3][AIDriver] Stop")
end

function TetrisAIDriver:_schedule()
    if not self.running then return end
    local selfRef = self
    -- [Bot 多样性] 出手节奏 ±10% 抖动（仅驱动步长，不动消行动画 _clearWait 的秒数对齐）。
    local delay = self.interval
    if self._rng then
        delay = self.interval * (0.9 + (self._rng() or 0.5) * 0.2)
    end
    self._timer = self.host:AddTimerOnce(delay, function() selfRef:_step() end)
end

-- 推进游戏层状态机：lockPaused → doClear → clearing(满行消失) → 坍塌 → 出块。
-- 拆成多步 + 每步发快照，客户端才能看到「满行亮起消失 → 上方块下落 → 出下一块」的完整消行过程；
-- 旧版在同一步跑完 doClear→collapse→finishClear，客户端只看到整行瞬间消失、无过程。
function TetrisAIDriver:_advanceClear(b)
    if b.lockPaused then
        local scoreBefore = b.score or 0
        -- [爆破行预检] doClear 前满行仍在网格里，先查出含爆破块的行号；清行后就查不到了。
        local blastRows = nil
        local okPre, rowsPre = pcall(function() return b:getFullRows() end)
        if okPre and rowsPre and #rowsPre > 0 then
            local okB, br = pcall(function() return b:getBlastRows(rowsPre) end)
            if okB and br and #br > 0 then blastRows = br end
        end
        local cleared = 0
        local ok, err = pcall(function() cleared = b:doClear() end)
        if not ok then print("[ClearDbg][AI][ERR] doClear 报错: " .. tostring(err)) end
        if cleared > 0 then self:_addEnergy(cleared) end  -- [技能] 消行积累能量（与真人规则一致）
        -- [特效] 对方/AI 盘消行：取被消行号，经 host(GameState) 在 seat1 播粒子特效（SceneEffectAPI ServerOnly），
        -- 并暂存行号，让本步的快照立即发出（不受 0.1s 节流）。
        if cleared > 0 then
            local rows = b:consumeClearedRows()
            self._fxRows = (rows and #rows > 0) and rows or nil
            -- [垃圾特效] 单独留存消行行号：_fxRows 会随快照被清空，垃圾事件在稍后的收尾才发，
            -- 需要独立字段保证 payload 拿到真实行号。
            self._garbageRows = self._fxRows
            if self._fxRows and self.host then
                -- [特效] AI 盘用缓存的对手 seat（可能 0 或 1），与我方真人 seat 相反，避免特效左右互换
                local oppSeat = self.host._oppSeat or 1
                local blastFx = b:consumeBlastFx()
                local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
                local fxClientMode = not (okCfg and type(C) == "table" and C.Clear
                    and C.Clear.FxSpawnSide == "Server")
                if fxClientMode then
                    -- [客户端化] 广播事件，各客户端本地播横条+竖版光束
                    if type(self.host.BroadcastClearFx) == "function" then
                        pcall(function()
                            -- fromKey=0（AI 无固定 playerKey，客户端不会把它当"自己"过滤，和 AI 垃圾一致）
                            self.host:BroadcastClearFx(0, oppSeat, self._fxRows, blastRows, blastFx)
                        end)
                    end
                else
                    -- [回退] Server 模式保留老 SceneEffectAPI
                    if type(self.host.PlayClearFxForSeat) == "function" then
                        pcall(function() self.host:PlayClearFxForSeat(oppSeat, self._fxRows, blastRows) end)
                    end
                    if blastFx and #blastFx > 0 and type(self.host.PlayBlastFxForSeat) == "function" then
                        pcall(function() self.host:PlayBlastFxForSeat(oppSeat, blastFx) end)
                    end
                end
                -- [飘字] AI 盘也弹 +XX / 连击评价（Client 模式经服务端广播 fromKey=0，所有客户端本地生成）
                if type(self.host.PlayScorePopupForSeat) == "function" then
                    local delta = (b.score or 0) - scoreBefore
                    pcall(function()
                        self.host._popupFromKey = 0   -- AI 无 playerKey，客户端不过滤
                        self.host:PlayScorePopupForSeat(oppSeat, self._fxRows, delta, b.combo or 0)
                        self.host._popupFromKey = nil
                    end)
                end
            end
        end
        print("[ClearDbg][AI] lockPaused→doClear cleared=" .. tostring(cleared) ..
            " clearing=" .. tostring(b.clearing))
        if cleared > 0 and b.clearing then
            self._clearPhase = "showRows"
            -- [特效客户端化·2026-11-20 时序对齐] showRows 等待 = 特效实际时长（播完即坍塌）。
            -- 普通=EffectDuration(0.5s)、爆炸=BlastEffectDuration(1.0s)，与客户端 ClearFxClient 销毁定时器同源。
            local cl = TetrisConfig.Clear or {}
            local isBlast = (blastRows and #blastRows > 0)
            local fxDur = isBlast
                and (type(cl.BlastEffectDuration) == "number" and cl.BlastEffectDuration or 1.0)
                or (type(cl.EffectDuration) == "number" and cl.EffectDuration or 0.5)
            local collapseWait = fxDur
            if isBlast then
                local lead = (type(cl.BlastCollapseLead) == "number") and cl.BlastCollapseLead or 0
                collapseWait = math.max(0.1, fxDur - lead)
            else
                -- [普通消行停留] 与真人盘同源：特效播完后额外空等 NormalCollapseHold 再坍塌
                local hold = (type(cl.NormalCollapseHold) == "number") and cl.NormalCollapseHold or 0
                collapseWait = fxDur + hold
            end
            self._clearWait = stepsFor(collapseWait, self.interval)
            print("[ClearDbg][AI] showRows 等待=" .. tostring(self._clearWait) .. "步 特效=" .. tostring(fxDur)
                .. "s 坍塌等待=" .. tostring(collapseWait) .. "s")
        end
        return
    end
    if b.clearing then
        if self._clearPhase == "showRows" then
            self._clearWait = (self._clearWait or 0) - 1
            if self._clearWait > 0 then
                print("[ClearDbg][AI] clearing 展示满行消失 left=" .. tostring(self._clearWait))
                return
            end
            local ok, err = pcall(function() b:applyClearCollapse() end)
            if not ok then print("[ClearDbg][AI][ERR] applyClearCollapse 报错: " .. tostring(err)) end
            self._clearPhase = "showCollapse"
            self._clearWait = stepsFor(0.3, self.interval)  -- 0.3s 展示坍塌后阵列，步长变快也保持秒数
            print("[ClearDbg][AI] clearing 已坍塌，等待出块")
            return
        elseif self._clearPhase == "showCollapse" then
            self._clearWait = (self._clearWait or 0) - 1
            if self._clearWait > 0 then
                print("[ClearDbg][AI] clearing 展示坍塌 left=" .. tostring(self._clearWait))
                return
            end
            -- [统一动画框架] 分阶段坍塌展示走完后，按消行来源分支收尾：
            if self._clearIsRockfall then
                -- 落石消行：不计分/不道具/不垃圾/不攻击，afterRockfallClear 决定继续落石或结束出块。
                -- 坍塌（applyClearCollapse）已在 showRows→showCollapse 转换时执行，这里不重复。
                pcall(function() b:afterRockfallClear() end)
                self._clearIsRockfall = false
                self._clearPhase = nil
                print("[Rockfall][AI] 落石消行收尾完成 fallingStone=" .. tostring(b.fallingStone))
            else
                -- 普通消行：坍塌 → 垃圾升起 → 出块 → 消费 outgoing 上报给真人。
                pcall(function() b:applyClearCollapse() end)
                pcall(function() b:applyGarbage() end)
                local ok, err = pcall(function() b:finishClear() end)
                if not ok then print("[ClearDbg][AI][ERR] finishClear 报错: " .. tostring(err)) end
                self:_flushOutgoingToHuman(b)
                self._clearPhase = nil
                print("[ClearDbg][AI] clearing 出块完成 active=" .. tostring(b:getActive() ~= nil))
            end
            return
        else
            -- 兜底：clearing 挂起但无阶段记录 → 直接收尾，防止卡死
            pcall(function() b:applyClearCollapse() end)
            pcall(function() b:finishClear() end)
            self._clearPhase = nil
            print("[ClearDbg][AI] clearing 兜底收尾 clearing=" .. tostring(b.clearing))
            return
        end
    end
end

-- AI 规划：新块 spawn 后决策一次，旋转+平移到 bestMove 的 x/rot（不下落）。
-- 之后由 _step 每步 softDrop 一格，客户端就能看到逐格下落过程。
function TetrisAIDriver:_planPiece(b)
    if b.isGameOver or b.clearing or b.lockPaused then return end
    local a = b:getActive()
    if not a then return end
    if self.aiSeq == b.spawnSeq then return end  -- 本块已规划
    -- [Bot 多样性] 有 seed 时传风格/抖动/私有 RNG，同盘面近优候选里抽解；无 seed 走历史确定性分支。
    local aiOpts = self.aiSeed and { style = self.style, rng = self._rng, jitter = self.jitter } or nil
    local plan = TetrisAI.bestMove(b, self.quality, aiOpts)
    self.aiSeq = b.spawnSeq
    if not plan then return end
    local guard = 0
    while b.active and b.active.rot ~= plan.rot and guard < 5 do
        if not b:rotate(1) then break end
        guard = guard + 1
    end
    guard = 0
    while b.active and b.active.x ~= plan.x and guard < (b.cols + 2) do
        local dx = b.active.x < plan.x and 1 or -1
        if not b:move(dx) then break end
        guard = guard + 1
    end
    -- [落点校准] 旋转(SRS踢墙)/平移可能把块停在错误位置（顶部被占、noRotate 减益、踢墙偏移），
    -- 导致后续下落/硬降落在差位置（表现为「有时直接落下」）。校验未到位则直接把活动块设到
    -- bestMove 评估的精确落点（plan.x/plan.y/plan.rot），保证执行与评估一致。
    if b.active and (b.active.x ~= plan.x or b.active.rot ~= plan.rot) then
        if plan.y then
            local ok, pos = pcall(function()
                b.active.x = plan.x
                b.active.y = plan.y
                b.active.rot = plan.rot
                b.active.noRotate = nil
                b:markGhostDirty()
                return true
            end)
            if ok and pos then
                print("[P3][AIDriver] 落点校准→直接定位 x=" .. tostring(plan.x) ..
                    " y=" .. tostring(plan.y) .. " rot=" .. tostring(plan.rot))
                -- 直接定位到底：本块已就位，下一 _step 会按 FallInterval 走 softDrop，触底失败即 lockPiece
            end
        end
    end
end

function TetrisAIDriver:_step()
    if not self.running then return end
    local b = self.board
    if not b then self:_schedule(); return end
    -- [快照节流] 累计步长作为发送时钟（与动画/落石同基准，不依赖引擎时钟 API）
    self._snapElapsed = (self._snapElapsed or 0) + self.interval

    -- [落石] AI 盘被真人扔落石后，fallingStone 期间只驱动石头下落，禁止普通方块 spawn/重力。
    -- [节奏] 按 FallingStoneInterval（默认0.25s）累计时间才下落一格，与真人盘 ClientGame:_scheduleRockfall 一致，
    -- 不再每 0.1s 步长走一格（之前落石一闪而过看不到过程）。
    if b.fallingStone then
        -- [统一动画框架] 落石消行一旦进入 clearing，就交给 _advanceClear 走与普通消行相同的
        -- showRows(0.6s)→坍塌→showCollapse(0.3s) 分阶段，不再同步瞬间收尾。
        -- beginRockfallClear 兜底已 clearLines(false) 清满行+设 _clearFullRows/pendingClearedRows，动画数据齐备。
        if b.clearing then
            if self._clearPhase == nil then
                -- 首次进入：取被消行号播特效 + 启动分阶段（与普通消行完全一致的前摇）
                local rows = nil
                pcall(function() rows = b:consumeClearedRows() end)
                if rows and #rows > 0 and self.host then
                    local oppSeat = self.host._oppSeat or 1
                    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
                    local fxClientMode = not (okCfg and type(C) == "table" and C.Clear
                        and C.Clear.FxSpawnSide == "Server")
                    if fxClientMode then
                        -- [客户端化] 广播事件，各客户端本地播横条（落石消行不带爆破/竖版）
                        if type(self.host.BroadcastClearFx) == "function" then
                            pcall(function() self.host:BroadcastClearFx(0, oppSeat, rows, nil, nil) end)
                        end
                    elseif type(self.host.PlayClearFxForSeat) == "function" then
                        -- [回退] Server 模式保留老 SceneEffectAPI
                        pcall(function() self.host:PlayClearFxForSeat(oppSeat, rows) end)
                    end
                    print("[Rockfall][AI] 落石消行播特效 行数=" .. tostring(#rows))
                end
                self._clearIsRockfall = true
                self._clearPhase = "showRows"
                self._clearWait = stepsFor(0.6, self.interval)  -- 落石前摇 0.6s，步长变快也保持秒数
                self:_broadcastSnapshot()
            end
            -- 交回主状态机驱动分阶段（下面不 return，继续走 _advanceClear）
        else
            local stoneInterval = (TetrisConfig.Timing and TetrisConfig.Timing.FallingStoneInterval) or 0.25
            self._stoneElapsed = (self._stoneElapsed or 0) + self.interval
            if self._stoneElapsed >= stoneInterval then
                self._stoneElapsed = self._stoneElapsed - stoneInterval
                pcall(function() b:stepStones() end)
                self:_broadcastSnapshot()   -- 落石每下落一格发快照，客户端能看到逐格下落
            end
            self.stepCount = self.stepCount + 1
            self:_schedule()
            return
        end
    end

    self:_advanceClear(b)
    -- 消行/锁定挂起期间禁止 spawn 与下落：否则 clearing 等待阶段 active 为 nil 会被误判为"需要出块"，
    -- 提前 spawn 破坏分阶段过程（客户端就看不到满行消失→坍塌的过程）。
    local busy = b.clearing or b.lockPaused
    if not b.isGameOver and not busy then
        -- [AI 下落速度] 出块→规划→重力在同一推进步完成，去掉「规划占一步」的额外延迟。
        if not b:getActive() then
            pcall(function() b:advance("aiIdle") end)   -- 统一门禁：落石轮次在 lock 后消费，此处仅空盘兜底出块
        end
        local active = b:getActive()
        if active then
            if self.aiSeq ~= b.spawnSeq then
                self:_planPiece(b)
                self._fallElapsed = 0
                -- [回合] 每个新方块判定一次是否释放技能（回合累计在 _maybeCastSkill 内、有能量后才计）
                self:_maybeCastSkill(b)
            end
            -- [AI 下落速度] 两块盘分开配置：真人盘 FallInterval，AI 盘 AIFallInterval。
            -- AI 盘走 board:getGravityInterval()（由 AIFallInterval 注入），逐格 softDrop。
            local gInterval = 0.8
            pcall(function() gInterval = b:getGravityInterval() or 0.8 end)
            self._fallElapsed = (self._fallElapsed or 0) + self.interval
            if self._fallElapsed >= gInterval then
                self._fallElapsed = self._fallElapsed - gInterval
                local dropped = false
                pcall(function() dropped = b:softDrop() end)
                if not dropped and not b.isGameOver then
                    pcall(function() b:lockPiece() end)
                end
            end
        else
            self._fallElapsed = 0
        end
    end

    self.stepCount = self.stepCount + 1

    -- [SK01 单人桥接回执] AI 盘被锁块 spawn（rotateLockRequester 置位）/落地（清空）边沿 →
    -- 向真人（施法方）广播 noRotateStart/Landed，驱动其 caster 图。双人对战无 AI driver，不受影响。
    local nr = (b.rotateLockRequester ~= nil)
    if self._prevRotateLockActive ~= nil and nr ~= self._prevRotateLockActive then
        pcall(function()
            self:_broadcastVersus(nr and "noRotateStart" or "noRotateLanded", 0, nil)
        end)
        print("[SK01][AIDriver] 回执 " .. (nr and "noRotateStart(被锁块spawn)" or "noRotateLanded(被锁块落地)"))
    end
    self._prevRotateLockActive = nr

    -- 每步发快照：客户端能看到 active.y 逐格递增的下落过程
    if b.isGameOver or self.snapshotEvery <= 1 or self.stepCount % self.snapshotEvery == 0 then
        self:_broadcastSnapshot()
    end
    if b.isGameOver then
        print("[P3][AIDriver] AI 顶出，停止。score=" .. tostring(b.score))
        self.running = false
        return
    end
    self:_schedule()
end

-- [垃圾桥接] AI 消行产生的攻击行同步给真人盘：消费 outgoing → 经 GameState 以 fromKey=0
-- （AI 无固定 playerKey）广播 garbage 事件；客户端 OnVersusEvent 因 from==0 不过滤，
-- 走 ApplyVersusEffect("garbage") → addGarbage + Recv 提示。同时播扔垃圾拖尾特效。
function TetrisAIDriver:_flushOutgoingToHuman(b)
    local outgoing = 0
    local stoneAttacks = 0
    pcall(function() outgoing = b:consumeOutgoingGarbage() or 0 end)
    pcall(function() stoneAttacks = b:consumeStoneAttack() or 0 end)
    if outgoing <= 0 and stoneAttacks <= 0 then return end
    local gs = Game:GetGameState()
    if not gs then return end
    -- fromKey=0：客户端过滤规则 `from ~= 0 and from == selfKey` 不会拦 AI 事件
    if outgoing > 0 then
        -- [垃圾特效] payload 带 AI 本次消行行号，客户端据此定位拖尾起点（服务端 PlayGarbageFx 已由 SpawnSide=Client 关闭）
        -- [DualAI] 用 _broadcastVersus 按 targetKey 定向，避免分拆态串到另一个真人盘
        pcall(function()
            self:_broadcastVersus("garbage", outgoing, self._garbageRows)
        end)
        self._garbageRows = nil
        -- [特效] AI 盘扔垃圾：用 AI seat 播拖尾特效（起点 AI 盘、终点真人盘）。
        if self.host and type(self.host.PlayGarbageFx) == "function" then
            local aiSeat = self.host._oppSeat or 1
            pcall(function() self.host:PlayGarbageFx(aiSeat, self._fxRows) end)
        end
        print("[Versus][AI] 扔垃圾给真人 +" .. tostring(outgoing) .. " 行")
    end
    -- [落石] AI 消除落石块 → 上报真人（每个落石块一轮 5~9 随机列灰块）
    for _ = 1, stoneAttacks do
        pcall(function()
            self:_broadcastVersus("rockfall", math.random(5, 9), nil)
        end)
    end
    if stoneAttacks > 0 then
        print("[Rockfall][AI] 消除落石块 " .. tostring(stoneAttacks) .. " 个 → 上报真人")
    end
end

-- [节流规则] 画面没变就不发；两次发送至少间隔 0.1s（累计步长口径）；
-- 首份、over（客户端靠它结算）、带消行行号、Stop 终局补发立即走；静止期间每 1s 补发一次。
-- 跳过中间帧不影响表现：客户端渲染器按收到的状态重绘，终局帧由 over/Stop 兜底。
-- 规则与帧格式由 TetrisSnapshot 的 FrameSender 统一实现：下落过程中的帧只有活动块+分数，盘面变化时才带 grid。
function TetrisAIDriver:_broadcastSnapshot(forceSend)
    local now = self._snapElapsed or 0
    local f = self._frameSender:Next(self.board, now, forceSend or self._fxRows ~= nil)
    if not f then return end
    -- 消行行号只用来触发立即发送（客户端已不画对手盘 3D 消行框，不再随帧下发），发后清空避免重复
    self._fxRows = nil
    local ok, err = pcall(function()
        self:_sendFrame(f.gridVer, f.withGrid and f.grid or "", f.act, f.score, f.over)
    end)
    if not ok then
        print("[P3][AIDriver] 广播快照失败: " .. tostring(err))
        return
    end
    self._frameSender:Commit(f, now)
end

-- [DualAI] 有 targetKey 时单播给该真人，另一位玩家不再白收一份；
-- 拿不到 PC 或单播没发出时回退 multicast（客户端仍按 targetKey 过滤，与旧行为一致）。
function TetrisAIDriver:_sendFrame(gridVer, grid, act, score, over)
    local gs = Game:GetGameState()
    if not gs then return end
    local targetKey = self.targetKey or 0
    if targetKey > 0 then
        local okUni, sent = pcall(function()
            local pc = Game:GetPlayerControllerByPlayerKey(targetKey)
            return pc ~= nil and gs:CallClientFunction(pc, AI_FRAME_RPC, targetKey, gridVer, grid, act, score, over)
        end)
        if okUni and sent then return end
        if not self._unicastFallbackLogged then
            self._unicastFallbackLogged = true
            print("[P3][AIDriver] 单播失败，回退 multicast targetKey=" .. tostring(targetKey) ..
                " ok=" .. tostring(okUni) .. " sent=" .. tostring(sent))
        end
    end
    gs:CallClientFunctionMulticast(AI_FRAME_RPC, targetKey, gridVer, grid, act, score, over)
end

-- [DualAI] 对战事件（垃圾/落石/技能减益/SK01 回执）定向投递：有 targetKey 时只投给对应真人，
-- 避免分拆态两个 AI 的事件串到对方真人盘。与 _sendFrame 同构；fromKey 固定 0（AI 无 playerKey），
-- targetKey=0（单人/单边接管）时保持旧 multicast 行为不变。
function TetrisAIDriver:_broadcastVersus(kind, n, payload)
    local gs = Game:GetGameState()
    if not gs then return end
    local targetKey = self.targetKey or 0
    if targetKey > 0 then
        local okUni, sent = pcall(function()
            local pc = Game:GetPlayerControllerByPlayerKey(targetKey)
            return pc ~= nil and gs:CallClientFunction(pc, "P5_VersusEvent", kind, n or 0, 0, payload)
        end)
        if okUni and sent then return end
        if not self._vsUnicastFallbackLogged then
            self._vsUnicastFallbackLogged = true
            print("[P3][AIDriver] Versus 单播失败回退 multicast targetKey=" .. tostring(targetKey) ..
                " kind=" .. tostring(kind))
        end
    end
    gs:CallClientFunctionMulticast("P5_VersusEvent", kind, n or 0, 0, payload)
end

-- [技能] 消行积累能量：每消 1 行得 1 bar，满 NeedBars 换 1 power（与真人 TetrisGame:onLinesCleared 一致）
function TetrisAIDriver:_addEnergy(cleared)
    local cfg = TetrisConfig.Skill or {}
    local need = cfg.NeedBars or 3
    local maxPower = cfg.MaxPower or 3
    for _ = 1, cleared do
        if (self._power or 0) >= maxPower then break end
        self._bars = (self._bars or 0) + 1
        if self._bars >= need then
            self._bars = 0
            self._power = math.min((self._power or 0) + 1, maxPower)
        end
    end
end

-- [技能] 每产出一块（一个回合）判定一次是否释放：
--   需已选技能 + 有 power；简单/普通按 skillDelayTurns 等回合，困难(0)立即放。
--   释放后回合计数归零（重新计数）。
function TetrisAIDriver:_maybeCastSkill(b)
    if not self.skillKey then return end
    if (self._power or 0) <= 0 then return end  -- 没能量：不计时、不放
    if b.isGameOver or b.clearing or b.lockPaused then return end
    -- 有能量起，每产出一个新方块算一回合；达到 wait 回合才释放（困难 wait=0 → 立即）
    self._turnsSinceCast = (self._turnsSinceCast or 0) + 1
    local need = self.skillDelayTurns or 0
    if self._turnsSinceCast < need then
        print("[Skill][AI] 等待释放 turns=" .. tostring(self._turnsSinceCast) .. "/" .. tostring(need))
        return
    end
    self:_castSkill(b, self.skillKey)
    self._power = (self._power or 0) - 1
    self._turnsSinceCast = 0  -- 释放后重新计数
end

-- [技能] 施放：self-buff 直接改 AI 盘；debuff 经 GameState 广播给真人客户端（from=0 不过滤）。
-- 效果对齐 TetrisGame:OnBtnSkill；UI 提示走现有 versus/快照链，不在本纯数据层绘制。
function TetrisAIDriver:_castSkill(b, key)
    print("[Skill][AI] 释放技能 key=" .. tostring(key) .. " tier=" .. tostring(self.tier))
    local gs = Game:GetGameState()
    local function broadcast(kind, n)
        if not gs then return end
        pcall(function() self:_broadcastVersus(kind, n or 1, nil) end)
    end
    if key == "SK01" then
        -- 敌方减益：真人下一块无法旋转
        broadcast("noRotate", 1)
    elseif key == "SK08" then
        -- 敌方减益：真人方向左右对调
        broadcast("swap", 1)
    elseif key == "SK02" then
        -- 己方增益：清 AI 盘最下方 N 行
        local def = TetrisConfig.Skills and TetrisConfig.Skills.SK02
        local n = (def and def.clearRows) or 2
        pcall(function() b:clearBottomRows(n) end)
    elseif key == "SK06" then
        -- 己方增益：下次消行攻击 +1
        b.attackBonusNext = (b.attackBonusNext or 0) + 1
    elseif key == "SK07" then
        -- 己方增益：下次消行额外多消一行（简化为立即清 AI 盘最下方 1 行）
        pcall(function() b:clearBottomRows(1, true) end)
    else
        print("[Skill][AI] 未知技能 key=" .. tostring(key))
    end
end

return TetrisAIDriver
