-- ClientGame：编排 Board 状态机 + 道具/技能/AI，不碰任何 UI 控件、不直接调引擎 API。
--
-- 纪律（见 .codebuddy/客户端重写功能清单.md）：
--   1. 不设置 board.game —— Board 残留的 UI/音效回调自然失效，表现只由 pending* 数据标记驱动。
--   2. 跨端 requester 用 playerKey 数字，不持有对方 Game 对象。
--   3. 所有 UI 表现通过 BuildUIState() 输出；渲染通过 renderer 接口；跨端通过 versus 接口。
--   4. 定时器统一走注入的 scheduler.After(seconds, fn)（点号调用；引擎侧用 AddTimerOnce 递归实现）。
--      【坑】注入端 After(delay,fn) 是点号签名，若用冒号 `scheduler:After` 会把 scheduler 表当首参传入，
--      delay 收到表、fn 收到数字 → AddTimerOnce 失败且被 pcall 吞掉 → 定时器（含提示图隐藏）永不触发。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local TetrisAI = require("EnvLua.Common.Tetris.TetrisAI")
local Interfaces = require("EnvLua.Client.Tetris.Interfaces")

local ClientGame = {}
ClientGame.__index = ClientGame

local SKILL_CFG = Config.Skill or {}
local CLEAR_CFG = Config.Clear or {}
local TIMING_CFG = Config.Timing or {}

---@param board table TetrisBoard 实例（纯数据）
---@param deps table|nil { renderer, versus, scheduler, playerKey, isAI, quality }
function ClientGame:new(board, deps)
    deps = deps or {}
    local o = setmetatable({}, self)
    o.board = board
    o.renderer = deps.renderer
    o.versus = deps.versus
    o.audio = deps.audio   -- [音效] AudioManager 实例（客户端可用），仅真人盘注入
    -- [特效客户端化] 本地消行特效回调 onClearFx(rows, blastRows, blastFx)，由 Battle 注入指向 ClearFxClient。
    -- ClientGame 仍不直接调引擎 API，只在此抛出表现事件（方块消失瞬间触发）。
    o.onClearFx = deps.onClearFx
    -- [飘字客户端化 2026-11-29] onScorePopup(rows, delta, combo)，由 Battle 注入指向 ScorePopupClient。
    o.onScorePopup = deps.onScorePopup
    -- [ComboSprite 客户端化 2026-11-29] onComboSprite(rows)，由 Battle 注入指向 ComboSpriteClient（替代旧 2D ComboImg）。
    o.onComboSprite = deps.onComboSprite
    o.scheduler = deps.scheduler or { After = function(delay, fn) fn() end }
    o.playerKey = deps.playerKey or 0
    o.isAI = deps.isAI == true
    o.quality = deps.quality or 1.0

    -- 技能数据层（与 Board 分离，UI 只读 UIState）
    o.power = 0
    o.bars = SKILL_CFG.InitBars or 0
    o.selectedSkills = {}
    o.cd = {}
    o.s06Charged = false
    o.s07Charged = false
    o.hints = {}
    o.lastSkill = nil
    -- [表现] Combo 图边沿检测：每次真实消行 comboSeq+1、clearRows=本次行数，供 UI 显示/换图
    o.comboSeq = 0
    o.clearRows = 0
    -- [表现] 扔垃圾提示：我方发出待落地的垃圾行数（>0 显示 Send 图，定时清零）
    o.garbageSent = 0
    o._garbageSentSeq = 0

    -- 状态机
    o.running = false
    o._clearBusy = false
    o._lockFlashPending = false  -- [落地→爆炸提速] 短定时已挂起标志，防重复 doClear
    o._rockTimer = nil
    o._lastSpawnSeq = board.spawnSeq or 0
    o._lastOutgoing = 0

    -- AI 难度映射（清单 §6）
    o.aiQuality = deps.quality or 1.0
    return o
end

function ClientGame:_emitVersus(kind, n, payload)
    if self.versus and type(self.versus.Send) == "function" then
        self.versus:Send(kind, n, self.playerKey, payload)
    end
end

function ClientGame:_hint(name, seconds)
    self.hints[name] = true
    local dur = seconds or 1.7
    self.scheduler.After(dur, function()
        self.hints[name] = nil
        print("[Hint] 到期清除 " .. tostring(name) .. " (" .. tostring(dur) .. "s)")
    end)
end

-- ===================== 技能（数据层效果，不写控件） =====================
function ClientGame:SetSkills(list)
    self.selectedSkills = {}
    for _, key in ipairs(list or {}) do
        if Config.Skills and Config.Skills[key] then
            self.selectedSkills[#self.selectedSkills + 1] = key
        end
    end
end

function ClientGame:IsSkillReady(key)
    if not self:HasSkill(key) then return false end
    if (self.cd[key] or false) then return false end
    return self.power > 0
end

function ClientGame:HasSkill(key)
    for _, k in ipairs(self.selectedSkills) do if k == key then return true end end
    return false
end

--- 释放技能：扣 1 power，执行数据层效果，CD 与提示通过 UIState 输出。
---@param key string SK01/SK02/SK06/SK07/SK08
---@return boolean success, string|nil reason
function ClientGame:UseSkill(key)
    if not Config.SkillEnabled then return false, "disabled" end
    if not self:HasSkill(key) then return false, "notSelected" end
    if self.power <= 0 then return false, "noPower" end
    if self.cd[key] then return false, "cooling" end

    self.power = self.power - 1
    self.lastSkill = key
    -- [音效] 技能释放音（对齐旧 TetrisGame:PlaySkillSound）
    if self.audio and self.audio.PlaySkill then pcall(function() self.audio:PlaySkill() end) end
    local def = Config.Skills[key] or {}

    if key == "SK01" then
        -- 跨端：对手下一块禁止旋转（无 CD）
        self:_emitVersus("noRotate", 1)
    elseif key == "SK02" then
        -- 本地：清底 N 行，不计分/不送攻击
        self.board:clearBottomRows(def.clearRows or 2)
    elseif key == "SK06" then
        -- 本地增益 → 跨端伤害：下次真实消行攻击 +1，CD 在消行结算时解除
        self.s06Charged = true
        self.cd.SK06 = true
        self.board.attackBonusNext = (self.board.attackBonusNext or 0) + (def.attackBonus or 1)
    elseif key == "SK07" then
        -- 本地：下次真实消行时额外清底 1 行（ignoreState）
        self.s07Charged = true
        self.cd.SK07 = true
    elseif key == "SK08" then
        -- 跨端：对手下一个方块左右方向互换，CD 在对手块落地时解除（收 versus 回执）
        self:_emitVersus("swap", 1)
        self.cd.SK08 = true
    end

    self:_hint("BigTip_" .. key, 1.5)
    return true
end

-- 对手回执：SK08 对手当前块落地 → 解 CD；SK01 被限制块生成/落地 → 施法方 caster 图显隐
function ClientGame:OnVersusFeedback(kind, fromKey)
    if fromKey and fromKey ~= 0 and fromKey == self.playerKey then return end
    if kind == "swapLanded" then
        self.cd.SK08 = nil
    elseif kind == "noRotateStart" then
        -- 我施加的限制在被限制方已真正生效（其被锁块 spawn）→ 点亮施法方 caster 图
        self._noRotateCastActive = true
        print("[SK01] 收到 noRotateStart → 施法方 caster 图显示")
    elseif kind == "noRotateLanded" then
        -- 被限制块的限制已结束（落地）→ 隐藏施法方 caster 图
        self._noRotateCastActive = false
        print("[SK01] 收到 noRotateLanded → 施法方 caster 图隐藏")
    end
end

-- 受术方本地的"施法方替身"：跨端无法传真实施法方对象，用 no-op stub 让 Board 的减益
-- 状态机（spawn 应用 noRotate/swapLR、lock 解除）能推进。施法方 UI 由施法方本地 UseSkill 负责。
-- Board 在 spawnPiece 诊断行会直接调 stub:GetPlayerState()（无 pcall），故这些方法必须齐全。
function ClientGame:_makeRequesterStub()
    return {
        isAI = true,
        s08Charged = false,
        GetPlayerState = function() return nil end,
        ShowRotationRestrictCasterUI = function() end,
        ShowS08Indicator = function() end,
        UpdateSkillUI = function() end,
    }
end

-- 接收对手施加的减益（由 Battle:OnVersusEvent 调用，纯数据写入 Board）
function ClientGame:ApplyVersusEffect(kind, n, fromKey)
    local b = self.board
    if kind == "noRotate" then
        b.noRotateNext = (b.noRotateNext or 0) + (n or 1)
        b.pendingRotateLockRequester = self:_makeRequesterStub()
        -- [SK01 提示] 被限制方：victim 图由本地 rotateLockRequester 在场状态驱动（落地才隐藏），
        -- 并经 pollVersusFeedback 在 spawn/落地边沿发 noRotateStart/Landed 回执给施法方驱动其 caster 图。
        print("[SK01] 收到 noRotate 减益 层数=" .. tostring(b.noRotateNext) .. "（victim图本地驱动+回执施法方）")
    elseif kind == "swap" then
        b.swapRequested = true
        b.pendingSwapRequester = self:_makeRequesterStub()
        self._swapFromKey = fromKey or 0   -- 记录施法方，落地后回执 swapLanded 解其 CD
        -- [SK08 flipVictim 图] 不再用 _hint("FlipImg",1.7) 定时隐藏：被翻转块在场时间取决于落地时机。
        -- flipVictimImgs 由 BuildUIState 的 pendingSwap（= b.swapLrRequester 在场）驱动，落地才隐藏。
        print("[SK08] 收到 swap 减益（flipVictim 图由被翻转块落地状态驱动）")
    elseif kind == "garbage" then
        b:addGarbage(n or 0)
        -- 收垃圾提示改由状态驱动的图片系统（garbageRecv → _syncGarbageHints）负责，
        -- 不再用一次性 GarbageImg 文本提示（会在垃圾升起前就 1.7s 消失）。
    elseif kind == "rockfall" then
        b:queueRockfall(n or 5)
        self:_hint("StoneImg", 1.7)
    end
end

-- [对战] 轮询：受术方的 swap 减益被 Board 消费（当前块落地）后，回执施法方解除 SK08 CD。
-- 同时检测 SK01 被限制块 rotateLockRequester 的 spawn/落地边沿，回执施法方驱动 caster 图。
-- 由 Battle 的 gravityTick 每帧调用（ClientGame.tick 有多个 early-return，放这里可靠）。
function ClientGame:pollVersusFeedback()
    local b = self.board
    local cur = (b.swapRequested == true)
    if self._prevSwapRequested == true and cur == false and self._swapFromKey then
        self:_emitVersus("swapLanded", 0)
        print("[Versus][Client] swapLanded 回执 → fromKey=" .. tostring(self._swapFromKey))
        self._swapFromKey = nil
    end
    self._prevSwapRequested = cur

    -- [SK01] 被限制方：被锁块 spawn（requester 置位）→ 发 noRotateStart；落地（清空）→ 发 noRotateLanded。
    -- 只有真正被限制的盘 requester 才非 nil；施法方本地盘恒 nil，不会误发。
    local nr = (b.rotateLockRequester ~= nil)
    if self._prevRotateLockActive ~= nil and nr ~= self._prevRotateLockActive then
        self:_emitVersus(nr and "noRotateStart" or "noRotateLanded", 0)
        print("[SK01] 回执 " .. (nr and "noRotateStart(被锁块spawn)" or "noRotateLanded(被锁块落地)"))
    end
    self._prevRotateLockActive = nr
end

-- ===================== 消行结算（强时序，清单 §3） =====================
-- delta = 本次 doClear 前后的分数增量，由 tick 传入；飘字改为客户端当帧上报，
-- 不再依赖服务端影子盘重放（落石后影子盘与客户端发散会导致 delta=0/rows 空而不弹）。
function ClientGame:_startClearSequence(cleared, blastRows, delta)
    if self._clearBusy then
        print("[ClearDbg] _startClearSequence 被_clearBusy挡住 cleared=" .. tostring(cleared))
        return
    end
    self._clearBusy = true
    self._clearLastCount = cleared
    -- [表现] 触发 Combo 图：序号递增（边沿）+ 记录本次消除行数（换图）
    self.comboSeq = (self.comboSeq or 0) + 1
    self.clearRows = cleared
    -- [音效] 消行 + Combo 音（对齐旧 TetrisGame:PlayLineClearSound）
    if self.audio and self.audio.PlayLineClear then
        pcall(function() self.audio:PlayLineClear(cleared, self.board.combo or 0) end)
    end
    -- [爆炸标记] 先取走爆破标记，判断本次是否爆炸消行
    local isBlastClear = false
    local okBlast, blastFx = pcall(function() return self.board:consumeBlastFx() end)
    if okBlast and blastFx and #blastFx > 0 then isBlastClear = true end
    -- [特效客户端化·2026-11-20 时序重构] 特效在方块消失当帧本地播（原先绕 Auth_Piece RPC 往返 ~0.5s 才播）。
    -- 坍塌等待 = 特效实际时长（普通 0.5s / 爆炸 1.0s），播完即坍塌，不再叠加 ResumeDelay/PreClearDelay/AfterFxDelay。
    -- fxDur 与 ClearFxClient 的销毁定时器共用同一配置，保证"特效结束=坍塌"严格对齐。
    local fxDur = isBlastClear
        and (type(CLEAR_CFG.BlastEffectDuration) == "number" and CLEAR_CFG.BlastEffectDuration or 1.0)
        or (type(CLEAR_CFG.EffectDuration) == "number" and CLEAR_CFG.EffectDuration or 0.5)
    self._clearTarget = fxDur
    if isBlastClear then
        -- 爆炸手感已对：保持"特效播完即坍塌"（含提前补偿），不受普通消行的 hold 影响。
        local lead = (type(CLEAR_CFG.BlastCollapseLead) == "number") and CLEAR_CFG.BlastCollapseLead or 0
        self._clearTarget = math.max(0.1, fxDur - lead)
    else
        -- [普通消行停留] 特效播完后额外空等一小段再坍塌，让满行/消除结果多停留一会儿。
        local hold = (type(CLEAR_CFG.NormalCollapseHold) == "number") and CLEAR_CFG.NormalCollapseHold or 0
        self._clearTarget = fxDur + hold
    end
    self._clearElapsed = 0
    print("[ClearDbg] _startClearSequence 开始 cleared=" .. tostring(cleared) ..
        " 爆炸=" .. tostring(isBlastClear) .. " 特效时长=" .. tostring(fxDur) ..
        "s 坍塌等待=" .. tostring(self._clearTarget) .. "s")

    -- [修复] 每一步独立 pcall 断点：任何一步抛错只记日志，绝不阻断后续 After 注册与 tick 自驱动。
    -- 旧版这里任一步抛错会连带中断 scheduler:After 注册 + gravityTick 递归调度 → 表现为"消行卡住后一动不动"。
    -- [当前版本] 3D 消行框/爆破竖列框已去掉（用户要求）；仍消费标记避免数据残留。
    -- 消行表现靠服务端粒子特效（PlayClearFxForSeat）+ Combo图/分数提示。
    -- [垃圾特效] 先取走本次消除行号并留存，供稍后发 garbage 时作 payload 带出（起点按真实消行位置）
    local okFx, errFx = pcall(function()
        local rows = self.board:consumeClearedRows()
        if rows and #rows > 0 then
            self._lastClearRows = rows
            -- [特效客户端化] 方块消失当帧本地播特效（rows 此刻已消费=方块已消失，与画面同步）。
            -- 先前特效走影子盘 RPC 往返 ~0.5s 才播 → 表现为"方块消失后 0.5s 才出特效"，现改为同帧。
            if type(self.onClearFx) == "function" then
                self.onClearFx(rows, blastRows, (not okBlast) and nil or blastFx)
            end
            -- [飘字客户端化 2026-11-29] Client 模式：当帧本地生成 3D 飘字（验证官方 bug 是否修复）；
            -- 同时仍上报服务端，由服务端广播给【对手客户端】弹对方盘（对手盘数据不在本客户端）。
            -- 双端协议：P7_ScorePopup(playerKey, rows, delta, combo)，服务端按 key 反推 seat 并广播。
            if delta and delta > 0 then
                local combo = self.board.combo or 0
                if type(self.onScorePopup) == "function" then
                    pcall(function() self.onScorePopup(rows, delta, combo) end)
                end
                -- [ComboSprite] 消行行数对应图片：3D 左侧 Sprite（替代旧 2D ComboImg，已丢弃）
                if type(self.onComboSprite) == "function" then
                    pcall(function() self.onComboSprite(rows) end)
                end
                -- key 若为 0（开局尚未解析），上报前现取一次本地玩家，避免双人时两人都落到 humanSeat。
                local reportKey = self.playerKey or 0
                if reportKey == 0 then
                    pcall(function()
                        local ps = Game:GetPlayerStateByPlayerKey(nil)
                        if ps and ps.GetPlayerKey then reportKey = ps:GetPlayerKey() or reportKey end
                    end)
                end
                pcall(function()
                    local gs = Game:GetGameState()
                    if gs then
                        gs:CallServerFunction("P7_ScorePopup", reportKey, rows, delta, combo)
                    end
                end)
                print("[Popup][Client] 消行飘字 rows=" .. tostring(#rows) ..
                    " delta=" .. tostring(delta) .. " combo=" .. tostring(combo) ..
                    " 本地弹=" .. tostring(type(self.onScorePopup) == "function"))
            end
        end
    end)
    if not okFx then print("[ClearDbg][ERR] 消行标记清理报错(已隔离): " .. tostring(errFx)) end

    pcall(function()
        if self.board.pendingBlastImg then self:_hint("BlastImg", 1.7); self.board.pendingBlastImg = nil end
        if self.board.pendingShiftImg then self:_hint("ShiftImg", 1.7); self.board.pendingShiftImg = nil end
    end)

    -- After 只作快速通道；回调内也 pcall 防止引擎吞错。tick 自驱动是可靠兜底。
    local okTimer, errTimer = pcall(function()
        self.scheduler.After(self._clearTarget, function()
            local okF, errF = pcall(function() self:_finishClearSequence(cleared) end)
            if not okF then print("[ClearDbg][ERR] After回调内finish失败: " .. tostring(errF)) end
        end)
    end)
    if not okTimer then print("[ClearDbg][ERR] 注册消行After失败(已隔离): " .. tostring(errTimer)) end
end

function ClientGame:_finishClearSequence(cleared)
    if not self._clearBusy then
        print("[ClearDbg] _finishClearSequence 跳过(未busy/已完成，防重入)")
        return
    end
    self._clearBusy = false   -- 先清标志：After 与 tick 双通道同时到达时只执行一次
    local b = self.board
    print("[ClearDbg] _finishClearSequence 已触发 cleared=" .. tostring(cleared) ..
        " clearing=" .. tostring(b.clearing) .. " fullRows=" .. tostring(b._clearFullRows ~= nil))

    local ok, err = pcall(function()
        -- 2) 位移（早于坍塌！清单 §3 强约束）
        b:executePendingShift()
        -- 3) 坍塌
        b:applyClearCollapse()
        -- 4) SK07 额外清底行（坍塌后、垃圾前，ignoreState）
        if self.s07Charged then
            b:clearBottomRows(1, true)
            self.s07Charged = false
            self.cd.SK07 = nil
            self:_hint("S07Indicator", 1.5)
        end
        -- 5) 垃圾升起（必须在坍塌之后）
        b:applyGarbage()

        -- 6) 出下一块（内部含落石判断）
        b:finishClear()

        -- 7) 结算跨端攻击 + 技能收尾
        local outgoing = b:consumeOutgoingGarbage() or 0
        if outgoing > 0 then
            -- [垃圾特效] payload 带真实消行行号（对手据此定位拖尾起点）
            self:_emitVersus("garbage", outgoing, self._lastClearRows)
            -- [表现] 点亮"扔垃圾"提示：我方发出 N 行；对手盘垃圾升起时机客户端不可见，
            -- 用固定时长降级（GarbageHint.SendDuration，默认 2.2s）后清零隐藏。
            self._garbageSentSeq = (self._garbageSentSeq or 0) + 1
            local seq = self._garbageSentSeq
            self.garbageSent = outgoing
            local gameRef = self
            self.scheduler.After(Config.GarbageHint and Config.GarbageHint.SendDuration or 2.2, function()
                -- 代际令牌：只有本次发送的定时器能清，避免连续发送相同行数时串扰
                if gameRef._garbageSentSeq == seq then gameRef.garbageSent = 0 end
            end)
            print("[Hint] 扔垃圾 Send 提示 +" .. tostring(outgoing) .. " 行")
        end
        self.lastOutgoing = outgoing

        -- 7b) [落石] 本次消除含落石块 → 上报对手（走 versus，对齐垃圾链路）。
        -- 每个落石块触发一轮落石（5~9 随机列灰块），由对手盘下次锁定时 tryEnterRockfall 消费。
        local stoneAttacks = 0
        pcall(function() stoneAttacks = b:consumeStoneAttack() or 0 end)
        for _ = 1, stoneAttacks do
            self:_emitVersus("rockfall", math.random(5, 9))
        end
        if stoneAttacks > 0 then
            self:_hint("StoneImg", 1.7)
            if self.audio and self.audio.PlayItem then
                pcall(function() self.audio:PlayItem("stone") end)
            end
            print("[Rockfall] 真人消除落石块 " .. tostring(stoneAttacks) .. " 个 → 上报对手")
        end

        if self.s06Charged then
            self.s06Charged = false
            self.cd.SK06 = nil
            self:_hint("AttackBuffImg", 1.7)
        end

        -- 8) 充能道具：取走 pendingItemCharge 转成 bar/power
        local charge = b.pendingItemCharge or 0
        if charge > 0 then
            b.pendingItemCharge = 0
            -- [数值对齐] 服务端 ConsumeItemCharge：每个充能块直接 +1 power（受 MaxPower 限制），
            -- 不走 _addBar（3 换 1）。否则充能道具效力被削弱到 1/3。
            local maxPower = SKILL_CFG.MaxPower or 3
            self.power = math.min(self.power + charge, maxPower)
            self:_hint("ChargeItemImg", 1.7)
            if self.audio and self.audio.PlayItem then
                pcall(function() self.audio:PlayItem("charge") end)
            end
        end
    end)
    if not ok then print("[ClearDbg][ERR] _finishClearSequence 内部报错(已隔离): " .. tostring(err)) end

    print("[ClearDbg] _finishClearSequence 完成 clearing=" .. tostring(b.clearing) ..
        " active=" .. tostring(b:getActive() ~= nil) .. " isOver=" .. tostring(b:isOver()))
end

function ClientGame:_addBar()
    local need = SKILL_CFG.NeedBars or 3
    local maxPower = SKILL_CFG.MaxPower or 3
    self.bars = self.bars + 1
    if self.bars >= need then
        self.bars = 0
        if self.power < maxPower then self.power = self.power + 1 end
    end
end

-- ===================== 落石节奏 =====================
function ClientGame:_scheduleRockfall()
    if self._rockTimer then return end
    local interval = TIMING_CFG.FallingStoneInterval or 0.25
    self._rockTimer = true
    local function step()
        if not self.running or not self.board.fallingStone then
            self._rockTimer = nil
            return
        end
        local still = self.board:stepStones()
        if still then
            self.scheduler.After(interval, step)
        else
            self._rockTimer = nil
        end
    end
    self.scheduler.After(interval, step)
end

-- [落石] Board:beginRockfallClear 回调：落石堆叠成满行时的消行表现序列。
-- 落石消行不计分/不触发道具/不送攻击：播消行音 → 延迟清除 → 坍塌 → afterRockfallClear 收尾。
-- [当前版本] 3D 消行框已去掉（用户要求），保留音效与坍塌；rows 参数仍由 Board 传入但不再用于画框。
function ClientGame:BeginRockfallClearSequence(rows)
    if self._rockfallSeqScheduled then return end
    self._rockfallSeqScheduled = true
    local cfg = Config.Clear or {}
    local effectDur = cfg.ResumeDelay or 0.3
    local clearDelay = cfg.ClearDelay or 0.5
    -- 播消行音（不画框）
    if self.audio and self.audio.PlayLineClear then pcall(function() self.audio:PlayLineClear(0, 0) end) end
    -- 延迟后：清除满行（不计分）+ 坍塌（落石消行不做位移/不升普通垃圾）
    self.scheduler.After(effectDur, function()
        if not self.running or not self.board then return end
        local b = self.board
        b:clearLines(false)
        b:applyClearCollapse()
        if self.renderer then pcall(function() self.renderer:Update(self:BuildRenderState()) end) end
    end)
    -- 收尾：afterRockfallClear 决定继续落石还是结束
    self.scheduler.After(effectDur + clearDelay, function()
        self._rockfallSeqScheduled = false
        if not self.running or not self.board then return end
        self.board:afterRockfallClear()
    end)
end

-- [落石] Board 回调：ScheduleRockfallClearResume（兜底路径，BeginRockfallClearSequence 已覆盖，这里只清标记）
function ClientGame:ScheduleRockfallClearResume()
    -- 正常路径已由 BeginRockfallClearSequence 的定时器收尾；此回调仅 Board 兜底分支会调。
end

-- [落石] 落石结束：Board 会据此正常 spawn 下一块（spawn 在 Board:onRockfallFallingDone/afterRockfallClear 内已调）
function ClientGame:OnRockfallEnd()
    print("[Rockfall] 落石结束，恢复正常下落")
end

-- ===================== 主循环 =====================
function ClientGame:Start()
    self.running = true
end

function ClientGame:Stop()
    self.running = false
end

-- [消行执行] 执行满行的 doClear + 特效 + 坍塌链 + 当帧渲染，供三处共用：
--   ① 正常重力 tick 的 lockPaused 分支；② LockFlash 短定时；③ 硬降立即执行（0 延迟）。
-- 幂等：doClear 要求 lockPaused=true，故后到者复查 lockPaused 已清会直接返回，不会重复消行。
function ClientGame:_flushLockPausedClear()
    local b = self.board
    if not b or not b.lockPaused then return false end
    self._lockFlashPending = false  -- 无论谁先消费，都复位标志
    -- doClear 前预检爆炸行号（清行后网格已空查不到），供本地特效按行分流。
    local blastRows = nil
    local okPre, fullRows = pcall(function() return b:getFullRows() end)
    if okPre and fullRows and #fullRows > 0 then
        local okBR, br = pcall(function() return b:getBlastRows(fullRows) end)
        if okBR and br and #br > 0 then blastRows = br end
    end
    local scoreBefore = b.score or 0
    local cleared = b:doClear()
    local clearDelta = (b.score or 0) - scoreBefore
    print("[ClearDbg] flush lockPaused→doClear cleared=" .. tostring(cleared) ..
        " blastRows=" .. tostring(blastRows and #blastRows or 0))
    if cleared > 0 then
        for _ = 1, cleared do self:_addBar() end
        self:_startClearSequence(cleared, blastRows, clearDelta)
    end
    -- doClear 已把满行从 grid 清掉，立刻刷新渲染让方块当帧消失，不等 0.8s 重力 tick
    if self.renderer then
        pcall(function() self.renderer:Update(self:BuildRenderState()) end)
    end
    return true
end

-- [落地→爆炸提速] Board 满行锁定(lockPaused)时由 game 桩的 OnLockPaused 调用，重力落定走这条。
-- 不等 0.8s 后的下一次重力 tick，用短定时器提前触发 doClear。硬降不走这里（在 ApplyAction 里立即执行）。
function ClientGame:_scheduleLockFlash()
    local flash = (type(CLEAR_CFG.LockFlashDelay) == "number") and CLEAR_CFG.LockFlashDelay or 0
    if flash <= 0 then return end  -- 旋钮 <=0：关闭提前触发，退回等重力 tick 的旧行为
    if self._lockFlashPending then return end
    local b = self.board
    if not self.running or not b or not b.lockPaused then return end
    self._lockFlashPending = true
    local selfRef = self
    self.scheduler.After(flash, function()
        if not selfRef.running or not selfRef.board then return end
        if not selfRef.board.lockPaused then return end  -- 已被硬降/tick 消费，跳过
        print("[ClearDbg] LockFlash 提前 doClear 延迟=" .. tostring(flash) .. "s")
        pcall(function() selfRef:_flushLockPausedClear() end)
    end)
end

--- 每帧/每重力周期推进。返回是否发生了状态变化。
function ClientGame:tick()
    local b = self.board
    if not self.running or b:isOver() then return false end
    if b.fallingStone then
        self:_scheduleRockfall()
        return true
    end
    if b.clearing then
        -- [修复] 消行恢复改为重力 tick 自驱动：不依赖独立的 After timer。
        -- 即使 timer 丢失/回调被引擎吞掉，已验证稳定的重力循环仍能推进消行，杜绝永久卡死。
        if not self._clearBusy then
            -- 异常兜底：clearing 挂起但没有消行流程在跑 → 直接收尾，防止卡死
            print("[ClearDbg] tick clearing=true 但 clearBusy=false，强制收尾")
            local okR, errR = pcall(function() b:finishClear() end)
            if not okR then print("[ClearDbg][ERR] 强制收尾失败: " .. tostring(errR)) end
            return true
        end
        -- [修复] tick 自驱动仅作 After 定时器丢失时的兜底，绝不能抢在 After 前面：
        -- 阈值 = target + 一个重力周期宽限，确保 After(普通0.75s) 先触发，hold 不被吃掉。
        -- 旧代码直接用 target 判断，硬降后紧跟的 gravityTick 加 0.8 就跨过 0.75 → 瞬间坍塌。
        local gstep = b:getGravityInterval()
        self._clearElapsed = (self._clearElapsed or 0) + gstep
        local target = (self._clearTarget or 0.35) + gstep  -- 含一个重力周期的兜底宽限
        print("[ClearDbg] tick 消行等待 elapsed=" .. tostring(self._clearElapsed) ..
            "/" .. tostring(target) .. "(含兜底宽限) clearFullRows=" .. tostring(b._clearFullRows ~= nil))
        if self._clearElapsed >= target then
            local okF, errF = pcall(function() self:_finishClearSequence(self._clearLastCount or 0) end)
            if not okF then print("[ClearDbg][ERR] tick自驱动finish失败: " .. tostring(errF)) end
        end
        return false
    end
    if b.lockPaused then
        -- [消行执行] 走公共出口：doClear + 特效 + 当帧渲染（与硬降即时路径共用，靠 lockPaused 幂等防重复）
        self:_flushLockPausedClear()
        return true
    end

    -- AI 每块规划一次（spawnSeq 去重，hold 不递增）
    if self.isAI and b.spawnSeq ~= self._lastSpawnSeq and b:getActive() then
        self._lastSpawnSeq = b.spawnSeq
        self:aiStep()
        -- AI 自动放技能（power >= 1 时随机放已选技能）
        if self.power > 0 and #self.selectedSkills > 0 then
            self:UseSkill(self.selectedSkills[math.random(#self.selectedSkills)])
        end
    end

    return b:tick()
end

--- AI：bestMove → 设置 rot/x → 硬降（不旋转动画，直接落子）。
function ClientGame:aiStep()
    local b = self.board
    local mv = TetrisAI.bestMove(b, self.aiQuality)
    if not mv or not b.active then return end
    b.active.rot = mv.rot
    b.active.x = mv.x
    b:hardDrop()
end

-- 直接输入动作（Input 层调用，外观层不碰控件）
function ClientGame:ApplyAction(action)
    local b = self.board
    if not self.running or b:isOver() then return end
    if action.type == "move" then b:move(action.value or 0)
    elseif action.type == "rotate" then b:rotate(action.value or 1)
    elseif action.type == "softDrop" then b:softDrop()
    elseif action.type == "hardDrop" then
        b:hardDrop()
        -- [硬降即时消行] 硬降是玩家主动操作，满行应当立即消，不等 LockFlash 短定时/0.8s 重力 tick。
        -- hardDrop 内部 lockPiece 会触发 OnLockPaused 挂短定时，这里立即消费后，短定时复查 lockPaused 已清会跳过。
        if b.lockPaused then
            print("[ClearDbg] 硬降即时 doClear")
            pcall(function() self:_flushLockPausedClear() end)
        end
    elseif action.type == "hold" then b:hold()
    elseif action.type == "skill" then self:UseSkill(action.value) end
end

-- ===================== 输出（纯数据，下游只读） =====================
function ClientGame:BuildRenderState()
    local b = self.board
    local rs = Interfaces.NewRenderState()
    rs.grid = b.grid
    local a = b:getActive()
    if a then
        rs.active = { type = a.type, rot = a.rot, x = a.x, y = a.y, cells = b:getActiveCells() }
    end
    rs.ghost = b:getGhostCells()
    rs.nextQueue = b:getNextQueue()
    rs.holdType = b:getHoldType()
    rs.effects = {
        clearing = b.clearing or false,
        lockPaused = b.lockPaused or false,
        fallingStone = b.fallingStone or false,
        garbage = b.lastAppliedGarbage or 0,
        blast = b.pendingBlastFx,
        stone = b.stones,
    }
    return rs
end

function ClientGame:BuildUIState()
    local b = self.board
    local us = Interfaces.NewUIState()
    us.score = b.score or 0
    us.lines = b.lines or 0
    us.level = b.level or 1
    us.combo = b.combo or 0
    us.comboSeq = self.comboSeq or 0
    us.clearRows = self.clearRows or 0
    us.skillPower = self.power
    us.skillBars = self.bars
    us.skillCd = {}
    for k in pairs(self.cd) do us.skillCd[k] = true end
    us.hintImages = {}
    for k in pairs(self.hints) do us.hintImages[k] = true end
    -- [垃圾提示] RECV=我盘待注入行数；SEND=我方已发出待落地行数
    us.garbageRecv = b.pendingGarbage or 0
    us.garbageSent = self.garbageSent or 0
    -- [SK08 flipVictim 图] 被翻转方本地盘：swapLrRequester（被翻转块 spawn 时置位、落地 lockPiece 时清空）
    -- 表示"左右互换进行中"，驱动本机 flipVictimImgs（落地才隐藏）。旧字段 swapLrRequesterKey 不存在，恒 nil。
    us.pendingSwap = b.swapLrRequester ~= nil
    -- [SK01 victim 图] 被限制方本地盘：rotateLockRequester（spawn 被锁块时置位、落地 lockPiece 时清空）
    -- 表示"我被限制进行中"，驱动本机 rotLockVictimImg。旧字段名 rotateLockRequesterKey 不存在，恒 nil。
    us.pendingNoRotate = b.rotateLockRequester ~= nil
    -- [SK01 caster 图] 施法方：收到被限制方 noRotateStart/Landed 回执后置位/清空，驱动本机 rotLockCasterImg
    us.castNoRotate = self._noRotateCastActive == true
    return us
end

return ClientGame
