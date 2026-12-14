-- TetrisClient：客户端总控，驱动 UI 流程状态机（准备→开始→难度→技能→Loading），
-- 并串联 UI/音效；对局本体交给 TetrisClientBattle（双盘渲染+输入+结算上报）。
-- 由 ClientGameMain 转发生命周期；不直接写控件（在 ClientUI）、不做玩法渲染（在 Battle）。
--
-- 流程：准备 → 开始 → (帮助/语言/声音/排行榜) → AI难度 → 技能选择 → Loading → 对战 → 结算 → 重置
-- 权威事件：CustomUIClicked=120000（InstanceID 必须 number，见 RcEventIdDefine.lua）
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local ClientUI = require("EnvLua.Client.Tetris.UI.ClientUI")
local AudioManager = require("EnvLua.Client.Tetris.Audio.AudioManager")
local SoundPanelClient = require("EnvLua.Client.Tetris.Audio.SoundPanelClient")
local LangPanelClient = require("EnvLua.Client.Tetris.Audio.LangPanelClient")
local LoadingPanelClient = require("EnvLua.Client.Tetris.UI.LoadingPanelClient")
local QuitPanelClient = require("EnvLua.Client.Tetris.UI.QuitPanelClient")
local OpponentStartPanelClient = require("EnvLua.Client.Tetris.UI.OpponentStartPanelClient")
local StartPanelClient = require("EnvLua.Client.Tetris.UI.StartPanelClient")
local RankPanelClient = require("EnvLua.Client.Tetris.UI.RankPanelClient")
local Battle = require("EnvLua.Client.Tetris.TetrisClientBattle")
local DressPanel = require("EnvLua.Client.Tetris.UI.DressPanel")
local SkillSelectPanelClient = require("EnvLua.Client.Tetris.UI.SkillSelectPanelClient")
local AIDifficultyPanelClient = require("EnvLua.Client.Tetris.UI.AIDifficultyPanelClient")
local YazhuPanelClient = require("EnvLua.Client.Tetris.UI.YazhuPanelClient")
local HelpPanelClient = require("EnvLua.Client.Tetris.UI.HelpPanelClient")
local ChengzhangPanelClient = require("EnvLua.Client.Tetris.UI.ChengzhangPanelClient")
local QiandaoPanelClient = require("EnvLua.Client.Tetris.UI.QiandaoPanelClient")
local JiesuanPanelClient = require("EnvLua.Client.Tetris.UI.JiesuanPanelClient")
local SaveConfig = require("EnvLua.Common.Tetris.TetrisSaveConfig")
local EconomyConfig = require("EnvLua.Common.Tetris.EconomyConfig")
local SkinApplyClient = require("EnvLua.Client.Tetris.SkinApplyClient")
local SkinUtil = require("EnvLua.Common.Tetris.SkinUtil")
local ClientRenderer = require("EnvLua.Client.Tetris.Renderer.ClientRenderer")

print("[DIAG][LOAD] TetrisClient 模块已加载 v=20261129a")

-- [临时测试] 单人点「开始」后显示押注界面；点确认只回到原单人流程，不上报服务端/不改存档。
-- 测试完把本开关改回 false（或删除临时分支）即可恢复正式流程。
local TEMP_SINGLE_BET_PANEL_TEST = false

local TetrisClient = {}
TetrisClient.__index = TetrisClient
-- 模块单例：客户端 GameState 收到服务端广播（双方就绪 AllReady）后据此回调当前实例
TetrisClient.Current = nil
-- [P7 模式分流] 早期 P7_ModeInfo 可能早于实例创建，缓存于此模块表（两端 require 拿到同一对象）
TetrisClient.PendingModeInfo = nil
-- [PieceQueue] 服务端统一序列可能早于实例创建，缓存于此模块表
TetrisClient.PendingPieceQueue = nil
TetrisClient.PendingPieceQueueLen = 0
-- [Yazhu] BetDone 广播可能早于实例创建，缓存于此模块表
TetrisClient.PendingBetDone = nil
-- [Yazhu] 单方押注进度广播早于实例创建时缓存（{gen, playerKey, amount}）
TetrisClient.PendingBetProgress = nil
-- [QuitPanel] 对方退出广播早于实例创建时缓存（{quitterKey, bIsEscape}）
TetrisClient.PendingPlayerQuit = nil
-- [AI接管] 静默接管广播早于实例创建时缓存（{quitterKey, seat, gen}）
TetrisClient.PendingAITakeover = nil

local EV_CLICK = 120000
-- PlayerBorn(10000)：玩家角色在出生点生成时触发。日志证实该事件比 OnRoundStart 晚约 5s，
-- 而引擎在玩家出生时会把 CustomUI 控件重置回编辑器默认态（关闭按钮默认隐藏），
-- 导致 OnRoundStart 里提前 ShowForce 的按钮被覆盖回隐藏。故需出生后补发显示。
pcall(require, "EnvLua.Core.Define.RcEventIdDefine")
local EV_PLAYER_BORN = (type(RcEventIdDefine) == "table" and RcEventIdDefine.PlayerBorn) or 10000
local LOADING_SEC = 3
-- [BigFrame3D] Battle 构建后会立即上报 hold/next 给服务端灌 3D 大框，RPC 往返+灌图约 1~2s。
-- 若此时立刻隐藏 loading，玩家会看到一瞬默认图；故先保持 loading，缓冲后再隐藏。
local BIGFRAME_WARMUP_SEC = 1.8
-- [Loading] 硬保底：进 battle(3s) + 灌图缓冲(1.8s) + 2s 余量。
-- 任何一步抛错/定时器丢失都必须撤掉遮罩，绝不让玩家永久停在 loading。
local LOADING_HARD_TIMEOUT_SEC = LOADING_SEC + BIGFRAME_WARMUP_SEC + 2.0

---@param host WoWGameMain 提供 AddVPEvent/AddTimerOnce/AddTimer 的宿主
function TetrisClient:new(host)
    local o = setmetatable({}, self)
    o.host = host
    o.phase = "init"
    o.board = nil
    o.renderer = nil
    o.game = nil
    o.input = nil
    o.ui = nil
    o.protocol = nil
    o.audio = nil
    o.selfKey = 0
    o.opponentBoard = nil  -- 对手盘镜像（收到快照后渲染，P6）
    o._tickTimer = nil
    o._flowButtons = {}
    o._readyGen = 0             -- 双方就绪代号（与服务端握手，跨局递增）
    o._allReadyHandled = false  -- 本局是否已处理 AllReady（幂等，防补发重复进 loading）
    o._pendingAllReadyGen = nil -- [跨局修复] 早于技能选择到达的 AllReady 代号，选完技能后再消费
    o._dualAllReadyGen = nil    -- [跨局修复] DualAI 定向 AllReady 代号，拒绝上一局的迟到广播
    o._battles = {}             -- [跨局修复] 所有存活 Battle 实例；重开时必须全部 Stop（不能只停 self.battle）
    o._betGen = 0               -- [Yazhu] 押注代号（与服务端握手，独立于 ready gen）
    o._betHandled = false       -- [Yazhu] 本局是否已处理 BetDone（幂等）
    o.betAmount = 0             -- [Yazhu] 双方取小后的最终押注额（双方 BetDone 后同步）
    o._opponentQuitFrozen = false  -- [QuitPanel] 对方已退出；在 loading 期收到时据此冻结随后创建的 battle
    o._aiTakeover = nil            -- [AI接管] 本局静默接管信息 {quitterKey,seat,gen}；nil=未接管
    o._dualAI = nil                -- [DualAI] 分拆为各自单人人机 {gen,reason,keys,bets,firstKey}
    o._dualAIBetPending = false    -- [DualAI] 是否等待本玩家自己的押注
    -- [BO3] 临时胜局计数（回开始界面清零）：myWins/oppWins 谁先到 2 谁赢整场
    o.myWins = 0
    o.oppWins = 0
    o._modeInfo = nil           -- [P7] 服务端权威模式 {isVersus,playerCount}，点开始时决定是否跳过 AI 难度面板
    o.pieceQueue = nil          -- [PieceQueue] 服务端统一方块序号序列（nil=回退本地随机）
    o.pieceQueueLen = 0         -- [PieceQueue] 序列长度（跨端 table 不可 #，必须显式传）
    o._pieceQueueGen = nil      -- [PieceQueue] 序列对应的就绪 gen（防跨局串扰）
    o._settingsLoaded = false   -- [P9] 存档是否已回传（仅存档流程语义用；关闭键显示不依赖此标志）
    o._isFirstPlay = false      -- [P9] 是否首次玩（服务端无任何存档）
    o._langSnapshot = nil       -- [P9] 打开多语言界面时的语言快照
    o._soundSnapshot = nil      -- [P9] 打开声音界面时的音量快照
    TetrisClient.Current = o
    return o
end

-- [跨局修复] 统一停止本场所有 Battle 实例。
-- 旧实现只 Stop self.battle：迟到 AllReady 造成 _startBattle 重入时，旧实例（含 renderer/方块 Actor）
-- 仍在运行，新盘叠在旧盘上，表现为「盘面没初始化」。这里按实例列表全部收掉。
function TetrisClient:_stopAllBattles(tag)
    local list = self._battles or {}
    local n = 0
    for i = #list, 1, -1 do
        local b = list[i]
        if b then
            n = n + 1
            pcall(function() b:Stop() end)
        end
        list[i] = nil
    end
    self.battle = nil
    if Battle and Battle.Current then Battle.Current = nil end
    if n > 0 then
        print("[Battle][Cleanup] tag=" .. tostring(tag) .. " 已停 battle 数=" .. tostring(n))
    end
end

-- ===== [P7 模式分流] 服务端权威单/双人信息 =====
-- 服务端开局 0.8s 会主动广播 P7_ModeInfo；若广播早于本实例创建则被 GameState 缓存为 Pending，
-- Init 时先取缓存，再主动请求一次（覆盖丢包/晚进入），确保点「开始」前能拿到权威模式。
function TetrisClient:_takePendingModeInfo()
    local p = TetrisClient.PendingModeInfo
    if p then
        TetrisClient.PendingModeInfo = nil
        self:OnModeInfo(p[1], p[2])
    end
end

function TetrisClient:_requestModeInfo(tries)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then
        if tries > 0 then self.host:AddTimerOnce(0.4, function() self:_requestModeInfo(tries - 1) end) end
        return
    end
    local ok = pcall(function() gs:CallServerFunction("P7_RequestModeInfo", self.selfKey or 0) end)
    if not ok and tries > 0 then
        self.host:AddTimerOnce(0.4, function() self:_requestModeInfo(tries - 1) end)
    end
end

function TetrisClient:OnModeInfo(isVersus, playerCount)
    self._modeInfo = {
        isVersus = (isVersus == true or isVersus == 1),
        playerCount = tonumber(playerCount) or 0,
    }
    -- [AI接管] 回到大厅后只认单人广播：清掉强制单人门控（服务端结算后已 BroadcastModeInfo 单人）
    if self._modeInfo.isVersus == false then self._forceSingleAfterTakeover = false end
    print("[P7][Mode][Client] 模式已缓存 isVersus=" .. tostring(self._modeInfo.isVersus) ..
        " 真人数=" .. tostring(self._modeInfo.playerCount))
end

-- ===== [QuitPanel] 对方退出游戏：服务端广播的兜底缓存 =====
function TetrisClient:_takePendingPlayerQuit()
    local p = TetrisClient.PendingPlayerQuit
    if not p then return end
    TetrisClient.PendingPlayerQuit = nil
    self:OnOpponentQuit(p[1], p[2])
end

-- 只给仍在场的玩家弹提示；退出者本人按 playerKey 过滤（multicast 会回广播给发送方相关客户端）。
function TetrisClient:OnOpponentQuit(quitterKey, bIsEscape)
    local qk = tonumber(quitterKey) or 0
    if qk > 0 and self.selfKey and qk == self.selfKey then return end
    print("[QuitPanel][Client] 对方退出 quitterKey=" .. tostring(qk) ..
        " selfKey=" .. tostring(self.selfKey) .. " escape=" .. tostring(bIsEscape))
    self._opponentQuitFrozen = true
    -- 正在对局则立即冻结下落；若还在 loading/技能阶段，battle 创建后由 _startBattle 补冻结。
    if self.battle and self.battle.FreezeForOpponentQuit then
        pcall(self.battle.FreezeForOpponentQuit, self.battle)
    end
    if self.quitPanel then self.quitPanel:Show() end
end

-- ===== [AI接管] 早期广播缓存取回（与 _takePendingPlayerQuit 对称）=====
function TetrisClient:_takePendingAITakeover()
    local p = TetrisClient.PendingAITakeover
    if not p then return end
    TetrisClient.PendingAITakeover = nil
    self:OnAITakeover(p[1], p[2], p[3])
end

-- ===== [DualAI] 早期分拆广播缓存取回 =====
function TetrisClient:_takePendingDualAISplit()
    local p = TetrisClient.PendingDualAISplit
    if not p then return end
    TetrisClient.PendingDualAISplit = nil
    self:OnDualAISplit(p[1], p[2], p[3], p[4], p[5])
end

function TetrisClient:_takePendingDualAIAllReady()
    local p = TetrisClient.PendingDualAIAllReady
    if not p then return end
    TetrisClient.PendingDualAIAllReady = nil
    self:OnDualAIAllReady(p[1], p[2], p[3], p[4])
end

local function splitSimple(str, sep)
    local out = {}
    for part in string.gmatch(tostring(str or ""), "[^" .. sep .. "]+") do
        out[#out + 1] = part
    end
    return out
end

function TetrisClient:_reportStartRejected()
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then gs:CallServerFunction("P12_StartRejected", self.selfKey or 0, self._readyGen or 0) end
    end)
    print("[DualAI][Client] 上报拒绝开始 key=" .. tostring(self.selfKey) ..
        " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

function TetrisClient:_applyDualAIDifficulty(bet)
    local betKey = tonumber(bet) or 0
    local difficulty = (Config.DualAI and Config.DualAI.DifficultyByBet and Config.DualAI.DifficultyByBet[betKey])
        or (Config.DualAI and Config.DualAI.DefaultDifficulty) or "Easy"
    self.aiLevelKey = difficulty
    local level = (Config.AI and Config.AI.DifficultyLevels and Config.AI.DifficultyLevels[difficulty]) or {}
    self.aiQuality = tonumber(level.Quality) or 0.8
    self.aiName = self:GetAIName()
    print("[DualAI][Client] 按押注额定难度 bet=" .. tostring(betKey) ..
        " → " .. tostring(difficulty) .. " quality=" .. tostring(self.aiQuality))
end

function TetrisClient:_enterDualAIBet()
    self._dualAIBetPending = true
    self._betHandled = false
    self._allReadyHandled = false   -- 分拆后是自己的新一局，允许处理定向 AllReady
    self.phase = "bet"
    if self.startPanel then self.startPanel:Hide() end
    if self.ui then self.ui:OnStartClicked() end
    if self.yazhuPanel and self.yazhuPanel:HasDynamicPanel() then
        if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        self.yazhuPanel:Show()
        print("[DualAI][Client] → 进入自己的押注界面")
    else
        self:_applyDualAIDifficulty(0)
        self:_enterSkillSelect()
    end
end

function TetrisClient:_backToStartForDualAI()
    self:_stopAllBattles("dual-back")
    if self.yazhuPanel then self.yazhuPanel:Hide() end
    if self.skillSelectPanel then self.skillSelectPanel:Hide() end
    if self.jiesuanPanel then self.jiesuanPanel:Close() end
    if self.ui then self.ui:OnExitClicked() end
    if self.startPanel then self.startPanel:Show() end
    self.phase = "prepare"
    self.myWins, self.oppWins = 0, 0
    print("[DualAI][Client] 拒绝方回开始界面，等待自己点开始")
end

-- [DualAI] 服务端解除配对：双方会话从此完全解耦，之后各走各的押注/技能/BO3。
function TetrisClient:OnDualAISplit(gen, reason, keysStr, betsStr, firstKey)
    local g = tonumber(gen) or 0
    if self._dualAI and self._dualAI.gen == g then return end
    local keys = {}
    for _, v in ipairs(splitSimple(keysStr, ",")) do keys[#keys + 1] = tonumber(v) or 0 end
    local bets = {}
    for _, part in ipairs(splitSimple(betsStr, ";")) do
        local kv = splitSimple(part, ":")
        if #kv >= 2 then bets[tonumber(kv[1]) or 0] = tonumber(kv[2]) or 0 end
    end
    local first = tonumber(firstKey) or 0
    self._dualAI = { gen = g, reason = tostring(reason), keys = keys, bets = bets, firstKey = first }
    -- [回归修复] 分拆是全新的一局：清掉上局遗留的就绪/押注幂等标记与方块队列，
    -- 否则定向 AllReady 会被旧 _allReadyHandled 幂等跳过，表现为一直卡在 loading。
    self._allReadyHandled = false
    self._betHandled = false
    self.pieceQueue, self.pieceQueueLen, self._pieceQueueGen = nil, 0, nil
    self._aiTakeover = nil
    if self.battle and self.battle.OnAITakeover then
        pcall(self.battle.OnAITakeover, self.battle, 0, 0, g)
    end
    self._opponentQuitFrozen = false
    if self.quitPanel then pcall(self.quitPanel.Hide, self.quitPanel) end
    if self.opponentStartPanel then self.opponentStartPanel:Close() end
    if self.yazhuPanel then self.yazhuPanel:Hide() end
    local myKey = tonumber(self.selfKey) or 0
    local myBet = bets[myKey] or 0
    print("[DualAI][Client] 分拆生效 gen=" .. tostring(g) .. " reason=" .. tostring(reason) ..
        " selfKey=" .. tostring(myKey) .. " firstKey=" .. tostring(first) .. " myBet=" .. tostring(myBet))

    if reason == "start_reject" then
        if myKey == first then
            self:_backToStartForDualAI()
        else
            self:_enterDualAIBet()
        end
    elseif reason == "bet_timeout" then
        if myKey == first then
            self._dualAIBetPending = false
            self.betAmount = myBet
            self._betHandled = true
            self:_applyDualAIDifficulty(myBet)
            self.phase = "betDone"
            self:_enterSkillSelect()
        else
            self:_enterDualAIBet()
        end
    elseif reason == "skill_timeout" then
        self._dualAIBetPending = false
        self.betAmount = myBet
        self._betHandled = true
        self:_applyDualAIDifficulty(myBet)
        self.phase = "betDone"
        if myKey == first then
            self.phase = "ready"   -- 已选技能：重新上报自己这局的 ready
            self.host:AddTimerOnce(0.2, function() self:_reportPlayerReady() end)
        else
            self:_enterSkillSelect()
        end
    else
        self:_enterDualAIBet()
    end
end

-- [AI接管] 对方退出后由服务端简单 AI 静默接管：只切对手盘数据源，不冻结、不弹提示。
function TetrisClient:OnAITakeover(quitterKey, seat, gen)
    local qk = tonumber(quitterKey) or 0
    if qk > 0 and self.selfKey and qk == self.selfKey then return end  -- 退出者本人不处理
    if self._aiTakeover and self._aiTakeover.gen == (tonumber(gen) or 0) then return end  -- 幂等
    self._aiTakeover = { quitterKey = qk, seat = tonumber(seat) or 0, gen = tonumber(gen) or 0 }
    -- 接管优先于旧退出提示：撤销可能的冻结标记（服务端只发一种广播，这里防早期缓存竞态）
    self._opponentQuitFrozen = false
    print("[AITakeover][Client] 静默接管 quitterKey=" .. tostring(qk) ..
        " seat=" .. tostring(seat) .. " gen=" .. tostring(gen) ..
        " phase=" .. tostring(self.phase))
    -- 关键：不调 FreezeForOpponentQuit、不 Show quitPanel；旧退出提示若已弹出则收起
    if self.quitPanel and self.quitPanel.Hide then pcall(self.quitPanel.Hide, self.quitPanel) end
    if self.battle and self.battle.OnAITakeover then
        pcall(self.battle.OnAITakeover, self.battle, qk, self._aiTakeover.seat, self._aiTakeover.gen)
    else
        -- 还在 loading/技能阶段：battle 创建后由 _startBattle 补做接管标记
        print("[AITakeover][Client] battle 未就绪，待 _startBattle 补做接管标记")
    end
    -- [AI接管] 押注阶段退出：对方不会再押注，面板的「等待对方押注」会永久挂起。
    -- 直接收起押注面板进技能选择；押注额保留（若已报过），服务端 need=1 已能推进结算。
    if self.phase == "bet" then
        print("[AITakeover][Client] 押注阶段退出 → 跳过等待，直接进技能选择")
        if self.yazhuPanel then
            self.yazhuPanel:Hide()
            if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        end
        self._betHandled = true
        self.phase = "betDone"
        -- [回归修复] 原实现无条件 0.3s 后 _enterSkillSelect()：若此时 AllReady 已到、
        -- 客户端已进 loading，技能面板会被重新盖回来（EnterBattle 只收 loading，不收技能面板）。
        -- 加 phase 门控 + 单次标记，避免与 OnBetDone 的 1s 定时器双调度。
        if not self._takeoverSkillTimer then
            self._takeoverSkillTimer = true
            self.host:AddTimerOnce(0.3, function()
                self._takeoverSkillTimer = nil
                if self.phase == "betDone" then self:_enterSkillSelect() end
            end)
        end
    end
end

-- 是否真人对战：本地人数与服务端权威取「或」。
-- 本地看到 2 人立即判双人（不依赖广播是否及时）；本地只看到 1 人时以服务端为准
-- （客户端 GetAllPlayerStates 可能只返回 relevant 玩家，且服务端开局早期可能误判单人后重播纠正）。
function TetrisClient:IsVersusMode()
    -- [DualAI] 分拆后两人已无交集，无论本地人数如何一律按单人。
    if self._dualAI then return false end
    -- [AI接管] 接管局一律按单人：服务端已在接管态把模式广播为单人，且退出者 PlayerState 可能滞留，
    -- 若仍按本地人数判双人，会在开局阶段再进押注/等就绪而卡住。这里最高优先级短路。
    if self._aiTakeover or self._forceSingleAfterTakeover then return false end
    local count = 0
    pcall(function()
        local arr = Game:GetAllPlayerStates()
        if arr and arr.Num then count = arr:Num() end
    end)
    if count >= 2 then return true end
    if self._modeInfo then return self._modeInfo.isVersus end
    return false
end

-- ===== P9：设置存档（语言/音量）C→S 请求与回传应用 =====
-- GameState 在 OnStart 时刻可能尚未就绪，失败/未就绪时 0.4s 重试。
function TetrisClient:_requestSettings(tries)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then
        if tries > 0 then
            self.host:AddTimerOnce(0.4, function() self:_requestSettings(tries - 1) end)
        end
        return
    end
    local ok = pcall(function() gs:CallServerFunction("P9_RequestSettings", self.selfKey) end)
    if not ok and tries > 0 then
        self.host:AddTimerOnce(0.4, function() self:_requestSettings(tries - 1) end)
    else
        print("[P9][Client] 读档请求已发 key=" .. tostring(self.selfKey))
    end
end

-- [BGM] 幂等起播：OnStart 时本地玩家可能尚未生成导致 StartBGM 跳过，这里重试取 ps 并补播。
-- 已在播（bgmUUID 有效）则直接返回，不重切，避免每次调用都停旧播新。
function TetrisClient:_ensureBGM(tries)
    if not self.audio then return end
    if self.audio.bgmUUID then return end  -- 已在播，幂等跳过
    -- 只有在 audio.ps 为空时才重新取；绝不覆盖已有的有效 ps（否则所有音效/BGM 的播放目标会失效）
    if not self.audio.ps then
        local ps = nil
        if type(Game) == "table" and Game.GetPlayerStateByPlayerKey then
            local ok, p = pcall(function() return Game:GetPlayerStateByPlayerKey(nil) end)
            if ok and p then ps = p end
        end
        if not ps then
            if tries > 0 then
                self.host:AddTimerOnce(0.5, function() self:_ensureBGM(tries - 1) end)
            else
                print("[Audio][WARN] _ensureBGM 重试耗尽仍取不到本地玩家，BGM 未播放")
            end
            return
        end
        self.audio.ps = ps
        if (not self.selfKey or self.selfKey == 0) and ps.GetPlayerKey then
            self.selfKey = ps:GetPlayerKey() or 0
        end
    end
    -- StartBGM 可能因 AssetRef 尚未注入而失败；失败则继续重试，直到成功起播（幂等：已在播则上面已返回）
    local ok = self.audio:StartBGM()
    if not ok and tries > 0 then
        self.host:AddTimerOnce(0.5, function() self:_ensureBGM(tries - 1) end)
    elseif not ok then
        print("[Audio][WARN] _ensureBGM 重试耗尽，BGM 仍未起播")
    end
end

-- 语言/音量变更后写存档（服务端 CustomSaveAPI 落盘）
function TetrisClient:_saveSettings()
    if not self.audio or not self.ui then return end
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    local lang = self.ui.lang or 2
    local bgm = self.audio.bgmVolume or 0.6
    local sfx = self.audio.sfxVolume or 0.6
    pcall(function() gs:CallServerFunction("P9_SaveSettings", self.selfKey, lang, bgm, sfx) end)
end

-- [P9] 打开设置面板时记录快照
function TetrisClient:_snapshotLang()
    self._langSnapshot = self.ui and self.ui.lang or nil
end

function TetrisClient:_snapshotSound()
    if not self.audio then
        self._soundSnapshot = nil
        return
    end
    self._soundSnapshot = { bgm = self.audio.bgmVolume or 0.6, sfx = self.audio.sfxVolume or 0.6 }
end

-- [P9] 关闭面板时对比快照：有变化才写存档（无变化不产生 RPC）
function TetrisClient:_flushLangOnClose()
    local old = self._langSnapshot
    self._langSnapshot = nil
    if old == nil or not self.ui then return end
    local cur = self.ui.lang
    if cur == old then return end
    print("[P9][Client] 语言已改变 " .. tostring(old) .. " → " .. tostring(cur) .. "，关闭界面写存档")
    self:_saveSettings()
end

function TetrisClient:_flushSoundOnClose()
    local old = self._soundSnapshot
    self._soundSnapshot = nil
    if not old or not self.audio then return end
    local bgm = self.audio.bgmVolume or 0.6
    local sfx = self.audio.sfxVolume or 0.6
    if math.abs(bgm - old.bgm) < 0.001 and math.abs(sfx - old.sfx) < 0.001 then return end
    print("[P9][Client] 音量已改变 bgm=" .. tostring(old.bgm) .. "→" .. tostring(bgm) ..
        " sfx=" .. tostring(old.sfx) .. "→" .. tostring(sfx) .. "，关闭界面写存档")
    self:_saveSettings()
end

-- 存档回传后应用：换语言 + 按数值设置音量（BGM 音量变化才停旧重播）
function TetrisClient:OnSettingsLoaded(lang, bgm, sfx, hasSave)
    self._isFirstPlay = (hasSave ~= true)
    print("[P9][Client] 设置读档 lang=" .. tostring(lang) .. " bgm=" .. tostring(bgm) ..
        " sfx=" .. tostring(sfx) .. " hasSave=" .. tostring(hasSave) ..
        (self._isFirstPlay and "（首次玩，使用默认设置）" or ""))
    if type(lang) == "number" and lang >= 1 and lang <= 3 and self.ui then
        self.ui:SetLang(lang)  -- 更新 self.lang 并切换全部多语言内容
        -- [动态面板] 读档换语言不走面板按钮回调，需显式同步各动态面板
        if self.soundPanel then self.soundPanel:RefreshLang() end
        if self.loadingPanel then self.loadingPanel:RefreshLang() end
        if self.quitPanel then self.quitPanel:RefreshLang() end
        if self.startPanel then self.startPanel:RefreshLang() end
        if self.rankPanel then self.rankPanel:RefreshLang() end
        if self.skillSelectPanel then self.skillSelectPanel:RefreshLang() end
        if self.aiPanel then self.aiPanel:RefreshLang() end
        if self.yazhuPanel then self.yazhuPanel:RefreshLang() end
        if self.helpPanel then self.helpPanel:RefreshLang() end
        if self.chengzhangPanel then self.chengzhangPanel:RefreshLang() end
        if self.qiandaoPanel then self.qiandaoPanel:RefreshLang() end
    end
    if self.audio then
        if type(bgm) == "number" then self.audio:SetVolume("bgm", bgm) end
        if type(sfx) == "number" then self.audio:SetVolume("sfx", sfx) end
    end
    if self.ui and self.ui.RefreshSoundText then self.ui:RefreshSoundText() end
    -- [P9] 存档已应用。关闭键显示统一由 OnRoundStart + 1s 定时触发，不在此处提前显示。
    self._settingsLoaded = true
    -- [Eco] P9 通道已验证可用，借此拉取经济全量快照（豆/经验/等级/签到/成就）
    self:_requestEco(6)
end

-- ===== [Eco] 经济系统：C→S 请求 + S→C 回传应用 =====
function TetrisClient:_requestEco(tries)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then
        if tries > 0 then self.host:AddTimerOnce(0.4, function() self:_requestEco(tries - 1) end) end
        return
    end
    local ok = pcall(function() gs:CallServerFunction("P10_QueryEco", self.selfKey) end)
    if not ok and tries > 0 then
        self.host:AddTimerOnce(0.4, function() self:_requestEco(tries - 1) end)
    else
        print("[Eco][Client] 经济快照请求已发 key=" .. tostring(self.selfKey))
    end
end

-- 服务端全量快照回传：写入客户端存档镜像 + 刷新签到/成长/开始界面豆数
function TetrisClient:OnEcoUpdate(snap)
    SaveConfig.ApplySnapshot(snap)
    self._ecoLoaded = true
    if self.qiandaoPanel and self.qiandaoPanel.SetProgress then
        self.qiandaoPanel:SetProgress(SaveConfig.Get("SignDay"), SaveConfig.Get("SignClaimed"))
    end
    if self.chengzhangPanel and self.chengzhangPanel.SetProgress then
        self.chengzhangPanel:SetProgress(
            SaveConfig.Get("Exp"), SaveConfig.Get("Level"), SaveConfig.Get("Achievements"),
            SaveConfig.Get("AchClaimed"), SaveConfig.Get("LevClaimed"))
    end
    -- [StartPanel] 动态开始界面豆数 dou_value：余额变化后必须重刷
    -- （原先调用的 ui:RefreshBeans 在 ClientUI 中并不存在，且面板打开后无人重写文本）
    if self.startPanel then self.startPanel:Refresh() end
    if DressPanel and DressPanel.Refresh then DressPanel.Refresh() end  -- 解锁/扣豆后即时刷新装扮面板
    -- [Skin] 快照中含 Equip* 字段：同步到换皮状态并本地落地一次（服务端广播迟到时的兜底）
    SkinApplyClient.SetState(self.selfKey,
        SkinUtil.GetEquipped("frame"), SkinUtil.GetEquipped("block"),
        SkinUtil.GetEquipped("background"), SkinUtil.GetEquipped("avatar"), self.selfKey)
    self:ApplySkin()
end

-- [Skin] 装备皮肤：只写本地存档镜像 + 本地立即生效；落盘走关闭面板/回合结束的批量存档
function TetrisClient:EquipSkin(skinType, itemId)
    print("[Skin][Client] EquipSkin 进入 skinType=" .. tostring(skinType) .. " id=" .. tostring(itemId) ..
        " selfKey=" .. tostring(self.selfKey))
    if not SkinUtil.IsSkinType(skinType) then
        print("[Skin][Client] EquipSkin 类型不合法，已返回")
        return false
    end
    local id = SkinUtil.NormalizeId(itemId)
    SkinUtil.SetEquipped(skinType, id)
    local f = SkinUtil.GetEquipped("frame")
    local b = SkinUtil.GetEquipped("block")
    local bg = SkinUtil.GetEquipped("background")
    local av = SkinUtil.GetEquipped("avatar")
    SkinApplyClient.SetState(self.selfKey, f, b, bg, av, self.selfKey)
    self:ApplySkin()
    self._skinSaveDirty = true
    print("[Skin][Client] 本地已装备 type=" .. tostring(skinType) .. " id=" .. tostring(id) .. "（待存档）")
    return true
end

-- [Skin] 统一的换皮落盘时机：装扮面板关闭 / 回合结束调用；不做校验广播，只写 4 个存档字段。
function TetrisClient:_flushSkinSave()
    if not self._skinSaveDirty then return end
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    local f = SkinUtil.GetEquipped("frame")
    local b = SkinUtil.GetEquipped("block")
    local bg = SkinUtil.GetEquipped("background")
    local av = SkinUtil.GetEquipped("avatar")
    local ok, sent = pcall(function()
        return gs:CallServerFunction("P10_SaveSkin", self.selfKey or 0, f, b, bg, av)
    end)
    if ok and sent then
        self._skinSaveDirty = false
        print("[Skin][Client] 换皮存档已提交 frame=" .. tostring(f) .. " block=" .. tostring(b) ..
            " bg=" .. tostring(bg) .. " avatar=" .. tostring(av))
    else
        print("[Skin][Client][WARN] 换皮存档提交失败 ok=" .. tostring(ok) .. " sent=" .. tostring(sent))
    end
end

-- [Skin] 统一落地入口（2D 头像框/头像 + 双盘 cube 模型）
function TetrisClient:ApplySkin()
    local battle = self.battle or Battle.Current
    pcall(function()
        SkinApplyClient.Apply(self.ui, self.selfKey,
            (battle and battle._oppPlayerKey) or 0,
            battle and battle.localRenderer or nil,
            battle and battle.oppRenderer or nil,
            (battle and battle._isAIOpponent) or false)
    end)
end

function TetrisClient:OnSignInResult(day, beans, itemId)
    print("[Eco][Client] 签到结果 day=" .. tostring(day) .. " beans=" .. tostring(beans) .. " item=" .. tostring(itemId))
end

function TetrisClient:OnLevelUp(level, itemId)
    print("[Eco][Client] 升级 Lv" .. tostring(level) .. " 解锁 item=" .. tostring(itemId))
    if self.chengzhangPanel and self.chengzhangPanel.RefreshLang then self.chengzhangPanel:RefreshLang() end
end

function TetrisClient:OnAchievementUnlocked(id, itemId)
    print("[Eco][Client] 成就 #" .. tostring(id) .. " 解锁 item=" .. tostring(itemId))
    if self.chengzhangPanel and self.chengzhangPanel.RefreshLang then self.chengzhangPanel:RefreshLang() end
end

-- [Eco] 签到入口：服务端权威 RPC（客户端不再本地加豆），按天领取
function TetrisClient:_requestSignIn(day)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    pcall(function() gs:CallServerFunction("P10_SignIn", self.selfKey, day) end)
    print("[Eco][Client] 签到请求已发 key=" .. tostring(self.selfKey) .. " day=" .. tostring(day))
end

-- [Eco] 领取成就/等级奖励：服务端权威 RPC
function TetrisClient:_requestClaimAchievement(id)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    pcall(function() gs:CallServerFunction("P10_ClaimAchievement", self.selfKey, id) end)
    print("[Eco][Client] 领取成就请求已发 key=" .. tostring(self.selfKey) .. " id=" .. tostring(id))
end

function TetrisClient:_requestClaimLevel(lv)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    pcall(function() gs:CallServerFunction("P10_ClaimLevel", self.selfKey, lv) end)
    print("[Eco][Client] 领取等级请求已发 key=" .. tostring(self.selfKey) .. " lv=" .. tostring(lv))
end

-- [Eco] 欢乐豆直解锁皮肤：服务端权威扣豆 + 写 OwnedItems
function TetrisClient:_requestUnlockByBeans(item)
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then return end
    local itemId = tonumber(item and item.id) or 0
    pcall(function() gs:CallServerFunction("P10_UnlockByBeans", self.selfKey or 0, itemId) end)
    print("[Eco][Client] 欢乐豆解锁请求已发 key=" .. tostring(self.selfKey) .. " id=" .. tostring(itemId))
end

-- [Shop] 开始界面 addicon：只请求服务端打开官方商城购买弹窗。
-- 购买由官方商城处理；购买成功后的 +1000 Beans 由服务端 PropPurchased 事件权威发放。
function TetrisClient:_requestOpenBeanShop()
    if (self.selfKey or 0) <= 0 then
        local ps = self:_resolveLocalPs()
        if ps then self:_applyLocalPs(ps, "shop") end
    end
    local okGs, gs = pcall(function() return Game:GetGameState() end)
    if not okGs or not gs then
        print("[Shop][Client][WARN] GameState 未就绪，打开商城请求放弃")
        return
    end
    local ok, sent = pcall(function()
        return gs:CallServerFunction("P11_OpenBeanShop", self.selfKey or 0)
    end)
    print("[Shop][Client] 请求打开官方商城 key=" .. tostring(self.selfKey or 0) ..
        " ok=" .. tostring(ok) .. " sent=" .. tostring(sent))
end

-- ===== 初始化（OnStart） =====
-- [双人修复 2026-11-20] 解析本地玩家 PlayerState。
-- 首选 WoWGameplayStatics.GetLocalPlayerState（LuaHint @realm Both，语义明确=本地玩家）；
-- 回退 Game:GetPlayerStateByPlayerKey(nil)（客户端省略参数=本地玩家）。
-- 全程 pcall：即使某 API 运行时未注入也不抛错。
function TetrisClient:_resolveLocalPs()
    local ps = nil
    if type(WoWGameplayStatics) == "table" and type(WoWGameplayStatics.GetLocalPlayerState) == "function" then
        local ok, p = pcall(function() return WoWGameplayStatics.GetLocalPlayerState() end)
        if ok and p then ps = p end
    end
    if not ps and type(Game) == "table" and type(Game.GetPlayerStateByPlayerKey) == "function" then
        local ok, p = pcall(function() return Game:GetPlayerStateByPlayerKey(nil) end)
        if ok and p then ps = p end
    end
    return ps
end

-- [双人修复] 校验 ps 有效（GetPlayerKey 非零）后，刷新 self.ps / self.selfKey / ui.ps。
-- 关键：CustomUIAPI.SetWidgetOpacity 的写入目标就是 ui.ps；双人里若它是 nil 或错误玩家，
-- 显示指令会写错对象 → 一方按钮可见、另一方不可见。任何时机拿到有效本地玩家都同步刷新。
function TetrisClient:_applyLocalPs(ps, tag)
    local key = nil
    if ps and type(ps.GetPlayerKey) == "function" then
        local ok, k = pcall(function() return ps:GetPlayerKey() end)
        if ok then key = tonumber(k) end
    end
    if not ps or not key or key <= 0 then
        print("[DIAG][HelpUI] _applyLocalPs(" .. tostring(tag) ..
            ") 无效本地玩家(ps=" .. tostring(ps ~= nil) .. " key=" .. tostring(key) .. ")，跳过")
        return false
    end
    self.ps = ps
    self.selfKey = key
    if self.ui then self.ui.ps = ps end
    print("[DIAG][HelpUI] _applyLocalPs(" .. tostring(tag) .. ") 本地玩家 key=" .. tostring(key))
    return true
end

function TetrisClient:Init()
    -- [双人修复] 本地玩家不再依赖 OnStart 早期那一次取值；三处时机（Init/OnRoundStart/PlayerBorn）都会校准。
    local ps = self:_resolveLocalPs()
    self:_applyLocalPs(ps, "Init")
    ps = self.ps   -- 若校验失败仍为 nil，交给后续时机校准；audio/ui 持 nil 时写控件由后续刷新 ui.ps 兜底

    -- [P9] 开局读档：尽早向服务端请求语言/音量设置，回传后由 OnSettingsLoaded 应用（带重试）
    self:_requestSettings(12)

    -- [P7 模式分流] 取早期广播缓存 + 主动请求权威单/双人（决定点「开始」时是否显示 AI 难度面板）
    self:_takePendingModeInfo()
    self:_requestModeInfo(12)
    -- [QuitPanel] 取早期对方退出广播缓存（早于实例创建时由 GameState 暂存）
    self:_takePendingPlayerQuit()
    -- [AI接管] 取早期静默接管广播缓存；与旧退出提示互斥（接管优先）
    self:_takePendingAITakeover()
    -- [DualAI] 取早期分拆广播缓存（优先级高于接管）
    self:_takePendingDualAISplit()
    self:_takePendingDualAIAllReady()

    -- [Yazhu] 取早期 BetDone 广播缓存（早于实例创建时由 GameState 暂存）
    if TetrisClient.PendingBetDone ~= nil then
        local cached = TetrisClient.PendingBetDone
        TetrisClient.PendingBetDone = nil
        local gen, finalBet = cached[1], cached[2]
        self.host:AddTimerOnce(0.1, function() self:OnBetDone(gen, finalBet) end)
    end
    -- [Yazhu] 取早期押注进度广播缓存（对方先押时可能早于面板实例创建）
    if TetrisClient.PendingBetProgress ~= nil then
        local cached = TetrisClient.PendingBetProgress
        TetrisClient.PendingBetProgress = nil
        self.host:AddTimerOnce(0.1, function()
            self:OnOpponentBet(cached[1], cached[2], cached[3])
        end)
    end

    -- 音效（真人盘才建）；传 host 供 BGM 循环定时器使用
    -- [BGM] 不在此起播：BGM 仅在 ClientUI:ShowStart() 时经 onStartScreen 回调触发
    self.audio = AudioManager:new(ps, self.host)

    -- UI（流程 + HUD）
    local selfRef = self
    self.ui = ClientUI:new(self.host, ps, {
        requestLeaderboard = function()
            -- 新架构：排行榜经 GameState 的 P5 白名单方法请求，数据回传到 Battle.Current.OnLeaderboard
            pcall(function()
                local gs = Game:GetGameState()
                if gs then gs:CallServerFunction("P5_RequestLeaderboard") end
            end)
        end,
        adjustVolume = function(kind, delta)
            if not selfRef.audio then return end
            if kind == "bgm" then selfRef.audio:AdjustBGM(delta) else selfRef.audio:AdjustSFX(delta) end
            -- [P9] 不在此写存档，等关闭声音界面时对比快照决定是否写入
        end,
        -- [局内技能 icon] 返回玩家最终所选技能 key（技能选择晚于 UI 创建，故动态取）
        getSkillKey = function() return selfRef.selectedSkill end,
        getVolumes = function()
            if not selfRef.audio then return { bgm = 0.6, sfx = 0.6 } end
            return { bgm = selfRef.audio.bgmVolume or 0.6, sfx = selfRef.audio.sfxVolume or 0.6 }
        end,
        -- [BGM] 进入开始界面时由 UI 回调起播（覆盖 H.BtnClose/Init 等所有入口）
        onStartScreen = function()
            selfRef:_ensureBGM(16)
        end,
    })

    -- [SoundPanel] 客户端资源声音面板：点击入口时本地加载 UMG 资源（audiopanel），
    -- 未注册资源时自动回退到 ClientUI 的预置 CustomUI 面板。
    self.soundPanel = SoundPanelClient:new(self.host, {
        adjustVolume = function(kind, delta)
            if not selfRef.audio then return end
            if kind == "bgm" then selfRef.audio:AdjustBGM(delta) else selfRef.audio:AdjustSFX(delta) end
        end,
        getVolumes = function()
            if not selfRef.audio then return { bgm = 0.6, sfx = 0.6 } end
            return { bgm = selfRef.audio.bgmVolume or 0.6, sfx = selfRef.audio.sfxVolume or 0.6 }
        end,
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        getPlayerState = function() return selfRef.ps end,   -- 动态面板写控件/打开按钮交互需具体 PlayerState
        fallbackOpen = function()
            if selfRef.ui then selfRef.ui:ShowSoundPanel() end
        end,
        onOpen = function()
            -- 与旧面板一致：记录来源界面，关闭时恢复（从对局中打开尤其重要）
            if selfRef.ui and selfRef.ui.screen ~= "sound" then
                selfRef.ui._soundPrevScreen = selfRef.ui.screen
                selfRef.ui.screen = "sound"
            end
        end,
        onClose = function()
            if selfRef.ui and selfRef.ui.screen == "sound" and selfRef.ui._soundPrevScreen then
                selfRef.ui.screen = selfRef.ui._soundPrevScreen
            end
            if selfRef.ui then selfRef.ui._soundPrevScreen = nil end
            selfRef:_flushSoundOnClose()   -- 音量变化写存档（与旧面板关闭一致）
        end,
    })

    -- [LangPanel] 客户端资源多语言面板：语言入口本地加载 languagepanela，切换语言走 ui:SetLang
    self.langPanel = LangPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        setLang = function(lang)
            if selfRef.ui then selfRef.ui:SetLang(lang) end
            if selfRef.soundPanel then selfRef.soundPanel:RefreshLang() end  -- 声音面板两行名字同步
            if selfRef.loadingPanel then selfRef.loadingPanel:RefreshLang() end  -- loading_text 同步
            if selfRef.quitPanel then selfRef.quitPanel:RefreshLang() end        -- 退出提示三语同步
            if selfRef.startPanel then selfRef.startPanel:RefreshLang() end      -- 开始界面三语图片同步
            if selfRef.rankPanel then selfRef.rankPanel:RefreshLang() end        -- [RankPanel] 表头三语同步
            if selfRef.skillSelectPanel then selfRef.skillSelectPanel:RefreshLang() end
            if selfRef.aiPanel then selfRef.aiPanel:RefreshLang() end
            if selfRef.opponentStartPanel then selfRef.opponentStartPanel:RefreshLang() end
        end,
        fallbackOpen = function()
            selfRef:_snapshotLang()
            if selfRef.ui then selfRef.ui:ShowLangSelect() end
        end,
        onOpen = function()
            -- 与旧面板一致：记录来源界面 + 语言快照，关闭时恢复/对比写档
            selfRef:_snapshotLang()
            if selfRef.ui and selfRef.ui.screen ~= "lang" then
                selfRef.ui._langPrevScreen = selfRef.ui.screen
                selfRef.ui.screen = "lang"
            end
        end,
        onClose = function()
            selfRef:_flushLangOnClose()
        end,
        onClosed = function()
            if selfRef.ui and selfRef.ui.screen == "lang" and selfRef.ui._langPrevScreen then
                selfRef.ui.screen = selfRef.ui._langPrevScreen
            end
            if selfRef.ui then selfRef.ui._langPrevScreen = nil end
        end,
    })

    -- [LoadingPanel] 客户端资源 loading 面板：双方就绪后本地加载 UMG 资源，
    -- 遮罩/进度条/loading_text 由本模块负责；资源未注册时 ClientUI:ShowLoading() 走旧预置面板。
    self.loadingPanel = LoadingPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
    })

    -- [QuitPanel] 对方退出提示：本地加载 quittipa，UILayers.Quit=400 高于 loading。
    -- 语言取本机存档：P9_RequestSettings → P9_SettingsData → ui:SetLang
    self.quitPanel = QuitPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
    })

    -- [StartPanel] 客户端资源开始界面：动态 UMG 负责 8 个入口，签到/成就暂为占位。
    -- 旧预置开始面板仅在资源未注册时由 ClientUI:ShowStart() 显示。
    self.startPanel = StartPanelClient:new(self.host, {
        getBeans = function() return SaveConfig.GetBeans() end,
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onStart = function() selfRef:_onStartGame() end,
        onRank = function()
            local dynamic = selfRef.rankPanel and selfRef.rankPanel:HasDynamicPanel()
            if selfRef.ui then selfRef.ui:OpenLeaderboard(dynamic) end
            if selfRef.rankPanel then selfRef.rankPanel:ClearRows(); selfRef.rankPanel:Open() end
        end,
        onLang = function()
            if selfRef.langPanel then selfRef.langPanel:Open() end
        end,
        onHelp = function()
            if selfRef.helpPanel and selfRef.helpPanel:HasDynamicPanel() then
                selfRef.helpPanel:Open()
            elseif selfRef.ui then
                selfRef.ui:ShowDetailHelp()
            end
        end,
        onAchieve = function()
            if selfRef.chengzhangPanel then selfRef.chengzhangPanel:Open() end
        end,
        onSign = function()
            if selfRef.qiandaoPanel then selfRef.qiandaoPanel:Open() end
        end,
        onSound = function()
            print("[DIAG][Flow] onSound 入口回调触发（动态开始界面 startbtn_3）")
            selfRef:_snapshotSound()
            if selfRef.soundPanel then selfRef.soundPanel:Open() end
        end,
        onSkin = function()
            if selfRef._openSkinPanel then selfRef:_openSkinPanel() end
        end,
        onBuyBeans = function()
            selfRef:_requestOpenBeanShop()
        end,
    })
    if self.ui then self.ui.startPanelDynamic = self.startPanel:HasDynamicPanel() end
    -- [StartUI] 取回可能早于实例创建的「对手点开始」广播缓存
    if TetrisClient.PendingStartScreenClick ~= nil then
        local cachedKey = TetrisClient.PendingStartScreenClick
        TetrisClient.PendingStartScreenClick = nil
        self.host:AddTimerOnce(0.1, function() self:OnOpponentStartScreen(cachedKey) end)
    end

    -- [OpponentStartPanel] 对方点开始时弹确认窗：btn_yes 等同点开始游戏，btn_no 仅关闭，倒计时到 0 自动同意
    self.opponentStartPanel = OpponentStartPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onYes = function(reason)
            print("[OpponentStart][Client] 确认开始 reason=" .. tostring(reason) .. " → 等同点击开始游戏")
            selfRef:_onStartGame()
        end,
        onNo = function()
            print("[OpponentStart][Client] 拒绝 → 上报服务端，分拆为各自单人人机")
            selfRef:_reportStartRejected()
        end,
    })

    -- [SkillSelectPanel] 客户端技能选择界面：动态 UMG 负责 2 个技能框显示；选中/就绪流程仍走 ClientUI
    self.skillSelectPanel = SkillSelectPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onChoose = function(index) selfRef:_onSkillSlot(index) end,
    })

    -- [AIDifficultyPanel] 客户端 AI 难度选择界面：动态 UMG 负责 3 个难度按钮；选中流程仍走 _onDifficulty
    self.aiPanel = AIDifficultyPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onDifficulty = function(level) selfRef:_onDifficulty(level) end,
    })

    -- [QiandaoPanel] 客户端签到界面：动态 UMG 负责 7 天签到卡片（本期只展示）
    self.qiandaoPanel = QiandaoPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onClose = function() end,
        onClaim = function(day) selfRef:_requestSignIn(day) end,   -- [Eco] 服务端权威签到（按天）
    })

    -- [ChengzhangPanel] 客户端成长界面：动态 UMG 负责成就/等级两页翻页（本期只展示）
    self.chengzhangPanel = ChengzhangPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onClose = function() end,
        onClaimAchievement = function(id) selfRef:_requestClaimAchievement(id) end,
        onClaimLevel = function(lv) selfRef:_requestClaimLevel(lv) end,
    })

    -- [JiesuanPanel] 客户端结算界面：BO3 回合/最终结算 + 下一局/返回按钮
    self.jiesuanPanel = JiesuanPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onNextRound = function() selfRef:_onNextRound() end,
        onBack = function() selfRef:_onFinalBack() end,
    })

    -- [HelpPanel] 客户端详细帮助界面：动态 UMG 负责 3 页（技能/道具/操作）+ 页签切换
    self.helpPanel = HelpPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onClose = function() end,
    })

    -- [YazhuPanel] 客户端押注界面：动态 UMG 负责 4 组押注按钮 + 豆数/押注值显示；流程触发点后续接入
    self.yazhuPanel = YazhuPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        getBeans = function() return SaveConfig.GetBeans() end,
        onSelect = function(index)
            local amount = (Config.Yazhu and Config.Yazhu.Options and Config.Yazhu.Options[index + 1]) or 0
            print("[DIAG][Flow] 押注选组 index=" .. tostring(index) .. " amount=" .. tostring(amount))
        end,
        onConfirm = function(amount)
            selfRef:_onBetConfirm(amount)
        end,
    })

    -- [RankPanel] 客户端资源排行榜：数据仍走现有 RPC，动态 UMG 负责显示 10 行 + 表头 + 页签
    self.rankPanel = RankPanelClient:new(self.host, {
        getLang = function() return selfRef.ui and selfRef.ui.lang or 2 end,
        onClose = function()
            if selfRef.ui then selfRef.ui:CloseLeaderboard(true) end
        end,
    })

    -- 流程按钮注册
    self:_registerFlowButtons()
    -- [改为直接隐藏空闲界面] 空闲界面默认由编辑器显示，关闭按钮默认隐藏（编辑器端也设为默认隐藏，这里兜底）。
    -- 不再等玩家点关闭：开局到点由 OnRoundStart 直接隐藏空闲界面并进入开始界面。
    local H = Config.HelpUI or {}
    print("[DIAG][HelpUI] Init 阶段 phase=" .. tostring(self.phase) ..
        " BtnClose=" .. tostring(H.BtnClose) .. " → HideForce + WidgetOpacity(0)")
    -- 按钮显隐走两套：可见性开关(HideForce→SetWidgetVisible false) + 控件整体透明度(WidgetOpacity 0)。
    if self.ui then
        self.ui:HideForce(H.BtnClose)
        self.ui:WidgetOpacity(H.BtnClose, 0.0)
    end

    -- 玩家出生后补发显示：引擎在出生时把 CustomUI 重置回编辑器默认态（隐藏），
    -- 会覆盖 OnRoundStart 提前下发的 ShowForce。监听 PlayerBorn 在出生后重新显示。
    -- @listen 前两参 PlayerState/TeamID 传 nil 表示不过滤；@output 首个为 PlayerState。
    -- [双人修复] 用 @output PlayerState 校准本地玩家（OnStart 早期可能没取到），再补发显示，
    -- 确保 SetWidgetOpacity 写到刚出生的本地玩家身上，而不是 nil/错误对象。
    local selfRef = self
    pcall(function()
        self.host:AddVPEvent(EV_PLAYER_BORN, function(bornPs)
            -- [双人修复] @listen 传 nil=不过滤，@output 可能是【对方玩家】的 ps，绝不能直接用它覆盖 ui.ps
            -- （否则显示又写错对象）。出生事件只当作"玩家已就绪"的信号：重新解析权威本地玩家来校准。
            local bornKey = nil
            if bornPs and type(bornPs.GetPlayerKey) == "function" then
                local ok, k = pcall(function() return bornPs:GetPlayerKey() end)
                if ok then bornKey = k end
            end
            print("[DIAG][HelpUI] PlayerBorn 触发 bornKey=" .. tostring(bornKey) ..
                " → 重新解析本地玩家（空闲界面已改为自动隐藏）")
            local localPs = selfRef:_resolveLocalPs()
            if localPs then
                selfRef:_applyLocalPs(localPs, "PlayerBorn")
            elseif bornPs then
                -- 权威解析拿不到、但出生信号带 ps：仅此时用它兜底（打印告警便于真机识别是否取到对方）
                print("[DIAG][HelpUI] PlayerBorn 权威解析失败，用 @output 兜底（注意可能是对方玩家）")
                selfRef:_applyLocalPs(bornPs, "PlayerBorn(@output兜底)")
            end
            -- 空闲界面隐藏不再在此触发：统一由 OnRoundStart 定时自动隐藏（PlayerBorn 实测不触发，且避免早于落位）。
        end, self, nil, nil)
    end)
end

-- [双人兜底] 动态解析 HelpUI 控件 ID：Config.HelpUI 在模块加载时用 ci() 求值，
-- 若某客户端加载时 CreativeInstance 未注入则 BtnClose/Panel 为 nil 且永久固化 → 写入被静默跳过。
-- 这里每次都从全局表按原始 UUID key 现查，Config 有值也用现查值校验，避免 nil 固化。
local HELP_PANEL_UUID = "1_CreativeInstance_23643900490162089"
local HELP_BTNCLOSE_UUID = "1_CreativeInstance_23643898864466685"
local function liveHelpWidget(cfgValue, uuidKey)
    if type(CreativeInstance) == "table" and CreativeInstance[uuidKey] then
        return CreativeInstance[uuidKey]
    end
    return cfgValue   -- 现查不到再退回 Config（可能也是 nil）
end

-- [改为直接隐藏空闲界面] 不再显示关闭按钮等玩家点击：到点直接隐藏空闲界面并进入开始界面。
-- 每次都重新解析本地玩家与控件 ID（防 CreativeInstance 注入晚导致 Config 值 nil 固化），
-- 两套显隐全写（可见性 + 透明度），并多次补发对抗引擎在玩家出生时把 CustomUI 重置回默认态。
function TetrisClient:_paintIdleHidden(tag)
    if not self.ui then return end
    if (self.selfKey or 0) <= 0 or not self.ps then
        self:_applyLocalPs(self:_resolveLocalPs(), "idleHide:" .. tostring(tag))
    end
    local H = Config.HelpUI or {}
    local panel = liveHelpWidget(H.Panel, HELP_PANEL_UUID)
    local btn   = liveHelpWidget(H.BtnClose, HELP_BTNCLOSE_UUID)
    -- Panel：HideForce(SetWidgetVisible false + 图片透明) + WidgetOpacity 整体透明
    self.ui:HideForce(panel)
    self.ui:Opacity(panel, 0.0)
    self.ui:HideForce(btn)
    self.ui:WidgetOpacity(btn, 0.0)
end

-- 自动进入开始界面（替代原「玩家点关闭按钮」的副作用）：只走一次；重复补发只重压隐藏。
-- 【顺序】先显示开始界面、再隐藏 HelpUI（ShowStart 内部已在显示遮挡图/开始面板后才下发隐藏）。
-- seat 锁延后到玩家落位后：原在点击时锁，现点击被移除，故由定时兜底（Battle 侧仍会再算一次）。
function TetrisClient:_autoCloseIdle(tag)
    if not self.ui then return end
    local sc = self.ui.screen
    if sc ~= "none" and sc ~= "prepare" then
        -- 已在开始界面（或更后）：只补隐藏，不重复进流程
        self:_paintIdleHidden(tag)
        print("[DIAG][Idle] _autoCloseIdle(" .. tostring(tag) .. ") 已进流程，补隐藏 screen=" .. tostring(sc))
        return
    end
    if self._idleAutoClosed then return end
    self._idleAutoClosed = true
    print("[DIAG][Idle] _autoCloseIdle(" .. tostring(tag) .. ") → 先显示开始界面，再隐藏空闲界面")
    local dynamic = self.startPanel and self.startPanel:HasDynamicPanel()
    self.ui.startPanelDynamic = dynamic
    self.ui:OnPrepareClosed()   -- ShowStart：先显示开始界面/遮挡图，再隐藏 HelpUI + 起 BGM
    if self.startPanel then self.startPanel:Show() end
    -- 延迟 0.15s 再压一次隐藏：确保在 ShowStart 的 CLICK_GUARD(0.1s) 显示回调之后（动态 ID 解析兜底）
    local selfRef2 = self
    self.host:AddTimerOnce(0.15, function()
        selfRef2:_paintIdleHidden("显示开始界面后补隐藏")
    end)
    -- [P7 时序] 玩家出生比 OnRoundStart 晚约 5s，此刻锁 seat 会读到过渡站位；延后 6s 再锁。
    local selfRef = self
    self.host:AddTimerOnce(6.0, function()
        pcall(function()
            local gs = Game:GetGameState()
            if gs then
                gs:CallServerFunction("P7_LockBoardSeats")
                print("[P7][Client] 直接隐藏空闲界面 → 延后 6s 上报 P7_LockBoardSeats（锁定 seat）")
            end
        end)
        -- 出生期引擎可能把 Panel 重置回默认可见，落位后再压一次隐藏
        selfRef:_paintIdleHidden("落位补隐藏6s")
    end)
end

-- [SkinPanel] 装扮面板入口：转交 DressPanel 模块（动态加载 canvas preset）
function TetrisClient:_openSkinPanel()
    DressPanel.Open(self.host, self.ui, {
        onBeansChanged = function()
            if self.startPanel then self.startPanel:Refresh() end
        end,
        onEquip = function(skinType, itemId)
            self:EquipSkin(skinType, itemId)
        end,
        onUnlockByBeans = function(item)
            self:_requestUnlockByBeans(item)
        end,
        onClose = function()
            self:_flushSkinSave()
        end,
    })
end

-- 流程按钮（准备/开始/难度/技能/帮助/语言/声音/排行榜/结算）
function TetrisClient:_registerFlowButtons()
    local U = Config.UI or {}
    local S = Config.SkillSelect or {}
    local A = Config.AI or {}
    local H = Config.HelpUI or {}
    local D = Config.DetailHelp or {}
    local L = Config.LangUI or {}
    local SD = Config.SoundSettings or {}
    local LB = Config.Leaderboard or {}
    local ST = Config.Settle or {}

    -- 绑定时跳过 nil ID（控件未在编辑器放置时 ci() 返回 nil），避免 table index is nil 崩溃。
    -- [诊断] 仅打印，不改变回调签名/过滤参数，避免干预点击派发。
    local function bind(id, fn)
        if type(id) ~= "number" then
            print("[DIAG][Flow] bind 跳过：id 非 number=" .. tostring(id))
            return
        end
        self.host:AddVPEvent(EV_CLICK, function()
            print("[DIAG][Flow] 预置按钮点击 id=" .. tostring(id))
            fn()
        end, self, id, nil)
        self._flowButtons[#self._flowButtons + 1] = id
    end

    -- [改为直接隐藏空闲界面] 关闭按钮已默认隐藏、不再作为入口；保留绑定仅作兜底，
    -- 万一被点击也走 _autoCloseIdle 的幂等路径，避免重复进入开始界面/重复锁 seat。
    bind(H.BtnClose, function() self:_autoCloseIdle("click兜底") end)
    bind(U.BtnSkin, function() self:_openSkinPanel() end)   -- [SkinPanel] 装扮面板（动态加载 UMG）
    bind(D.OpenBtn, function()
        if self.helpPanel and self.helpPanel:HasDynamicPanel() then
            self.helpPanel:Open()
        else
            self.ui:ShowDetailHelp()
        end
    end)
    bind(D.BtnClose, function() self.ui:CloseDetailHelp() end)
    bind(S.StartBtn, function() self:_onStartGame() end)
    bind(A.BtnEasy, function() self:_onDifficulty("Easy") end)
    bind(A.BtnNormal, function() self:_onDifficulty("Normal") end)
    bind(A.BtnHard, function() self:_onDifficulty("Hard") end)
    bind(SD.OpenBtn, function()
        print("[DIAG][Flow] SD.OpenBtn 声音入口回调触发（旧预置面板）")
        self:_snapshotSound()
        if self.soundPanel then self.soundPanel:Open() end
    end)
    -- [声音] 游戏界面内的声音入口按钮：同样打开声音面板
    bind(SD.GameOpenBtn, function()
        self:_snapshotSound()
        if self.soundPanel then self.soundPanel:Open() end
    end)
    bind(SD.BtnClose, function()
        self.ui:HideSoundPanel()
        self:_flushSoundOnClose()
    end)
    bind(LB.OpenBtn, function()
        local dynamic = self.rankPanel and self.rankPanel:HasDynamicPanel()
        self.ui:OpenLeaderboard(dynamic)   -- 内部仅在此时请求服务端双榜数据
        if self.rankPanel then self.rankPanel:ClearRows(); self.rankPanel:Open() end
    end)
    bind(LB.CloseBtn, function()
        local dynamic = self.rankPanel and self.rankPanel:HasDynamicPanel()
        self.ui:CloseLeaderboard(dynamic)
        if self.rankPanel then self.rankPanel:Close() end
    end)
    bind(L.OpenBtn, function()
        if self.langPanel then self.langPanel:Open() end   -- 内部含 fallback → ui:ShowLangSelect()
    end)
    bind(L.BtnClose, function()
        if self.langPanel and self.langPanel.canvas then
            self.langPanel:Close()
        else
            self.ui:CloseLangSelect()
            self:_flushLangOnClose()
        end
    end)
    bind(ST.ExitBtn, function() self:_onSettleExit() end)
    for _, id in ipairs(D.PageBtns or {}) do
        bind(id, function() self.ui:SetHelpPage((self.ui.helpPage % 3) + 1) end)
    end
    for i, id in ipairs(L.BtnLang or {}) do
        local lang = i
        bind(id, function()
            self.ui:SetLang(lang)  -- [P9] 只切界面语言，关闭语言界面时对比快照再决定是否写存档
            if self.soundPanel then self.soundPanel:RefreshLang() end  -- [SoundPanel] 动态面板两行名字同步多语言
            if self.loadingPanel then self.loadingPanel:RefreshLang() end  -- [LoadingPanel] loading_text 同步
            if self.startPanel then self.startPanel:RefreshLang() end      -- [StartPanel] 三语图片同步
            if self.rankPanel then self.rankPanel:RefreshLang() end        -- [RankPanel] 表头三语同步
            if self.skillSelectPanel then self.skillSelectPanel:RefreshLang() end
            if self.aiPanel then self.aiPanel:RefreshLang() end
            if self.opponentStartPanel then self.opponentStartPanel:RefreshLang() end
            if self.yazhuPanel then self.yazhuPanel:RefreshLang() end
            if self.helpPanel then self.helpPanel:RefreshLang() end
            if self.chengzhangPanel then self.chengzhangPanel:RefreshLang() end
            if self.qiandaoPanel then self.qiandaoPanel:RefreshLang() end
        end)
    end
    for i, id in ipairs(S.SlotButtons or {}) do
        local slot = i
        bind(id, function() self:_onSkillSlot(slot) end)
    end
    bind(SD.BtnBgmDown, function() self.ui:AdjustVolume("bgm", -1) end)
    bind(SD.BtnBgmUp, function() self.ui:AdjustVolume("bgm", 1) end)
    bind(SD.BtnSfxDown, function() self.ui:AdjustVolume("sfx", -1) end)
    bind(SD.BtnSfxUp, function() self.ui:AdjustVolume("sfx", 1) end)
end

-- ===== 流程状态转换 =====
-- 单人「点开始」后的原流程（AI 难度 → 技能选择）；临时押注测试确认后回调这里继续。
local function showSingleStartFlow(self)
    if Config.AI and Config.AI.Enabled then
        if self.aiPanel and self.aiPanel:HasDynamicPanel() then
            print("[DIAG][Flow] → 显示动态 AI 面板")
            self.ui:_goto("difficulty", function() self.aiPanel:Show() end)
        else
            print("[DIAG][Flow] → 显示旧预置 AI 面板")
            self.ui:ShowAIDifficulty()
        end
    elseif self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel() then
        local picked = self.skillSelectPanel:DrawSkills()
        if self.ui then self.ui.selectedSkills = picked end
        self.skillSelectPanel:Show()
    else
        self.ui:ShowSkillSelect()
    end
end

function TetrisClient:_onStartGame()
    -- [跨局修复] 从开始界面开新的一场：先清掉上一场残留的 battle/广播缓存/接管标记。
    self:_stopAllBattles("start-game")
    self._pendingAllReadyGen = nil
    self._dualAllReadyGen = nil
    self._aiTakeover = nil
    TetrisClient.PendingAITakeover = nil
    -- [DualAI 跨场修复] 清掉上一场回大厅时写死的单人标记：_forceSingleAfterTakeover 只在
    -- OnModeInfo(false) 才清，若新一场服务端广播 isVersus=true 就永远清不掉 → IsVersusMode() 恒 false
    -- → 第二次点开始直接走单人，进不了 PVP 也就无从再次触发分拆。_modeInfo 置 nil 让本次 _requestModeInfo
    -- 的权威广播刷新；在此之前 IsVersusMode() 回退「本地人数>=2」判断，两名真人在场即可正常进 PVP。
    self._forceSingleAfterTakeover = false
    self._modeInfo = nil
    if self._dualAI then
        -- [DualAI] 分拆后双方已无交集：点开始只进入自己的押注界面，不再向对方广播等待提示。
        print("[DualAI][Client] 分拆态点开始 → 进入自己的押注界面")
        self.myWins, self.oppWins = 0, 0
        self.betAmount = 0
        self._allReadyHandled = false
        self:_enterDualAIBet()
        return
    end
    -- [StartUI] 上报「我已点开始界面按钮」，服务端广播给对手显示等待提示（单人跳过）
    self:_reportStartScreenClicked()
    if self.opponentStartPanel then self.opponentStartPanel:Close() end  -- 自己点开始时关掉可能残留的确认窗
    self._tempSingleBetTest = nil   -- [临时测试] 切模式时不把上局的测试态带进 PVP
    -- [BO3] 新的一场：清零临时胜局计数（回合结算不清零，只有回开始界面/点开始才清零）
    self.myWins, self.oppWins = 0, 0
    if self.ui and self.ui.SetMatchScore then self.ui:SetMatchScore(0, 0) end
    self._allReadyHandled = false   -- 新一局：允许再次处理全员就绪广播
    self._betHandled = false        -- [Yazhu] 新一局：允许再次处理押注完成广播
    self:_requestModeInfo(4)        -- [P7] 点开始时刷新权威模式（此时玩家已生成，避免开局早期误判）
    self.ui:OnStartClicked()
    if self.startPanel then self.startPanel:Hide() end   -- 隐藏动态开始界面
    -- [P7 模式分流] 真人对战跳过 AI 难度面板直接进技能选择；单人才显示（Config.AI.Enabled 回归为功能总开关）
    print("[DIAG][Flow] 点开始 versus=" .. tostring(self:IsVersusMode()) ..
          " aiEnabled=" .. tostring(Config.AI and Config.AI.Enabled) ..
          " aiDynamic=" .. tostring(self.aiPanel and self.aiPanel:HasDynamicPanel()) ..
          " skillDynamic=" .. tostring(self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel()))
    if self:IsVersusMode() then
        -- [Yazhu] 真人对战：跳过 AI 难度，先进押注界面；资源未注册则回退直接技能选择
        if self.yazhuPanel and self.yazhuPanel:HasDynamicPanel() then
            print("[DIAG][Flow] → 真人对战：显示押注界面")
            if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
            self.yazhuPanel:Show()
        elseif self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel() then
            local picked = self.skillSelectPanel:DrawSkills()
            if self.ui then self.ui.selectedSkills = picked end
            self.skillSelectPanel:Show()
        else
            self.ui:ShowSkillSelect()
        end
    elseif TEMP_SINGLE_BET_PANEL_TEST and self.yazhuPanel and self.yazhuPanel:HasDynamicPanel() then
        -- [临时测试] 单人先看押注界面；yes 由 _onBetConfirm 的临时分支接回 showSingleStartFlow。
        print("[DIAG][Flow] → [临时测试] 单人显示押注界面")
        self._tempSingleBetTest = true
        if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        self.yazhuPanel:Show()
    else
        -- 正式流程：单人 AI 难度 → 技能选择
        showSingleStartFlow(self)
    end
end

-- ===== [Yazhu] 真人对战押注流程 =====
-- 点 yes：面板已显示 mask「等待对方押注」，此处上报服务端仲裁；1.5s 重发兜底防广播漏收。
function TetrisClient:_onBetConfirm(amount)
    if self._dualAI and self._dualAIBetPending then
        -- [DualAI] 自己的押注只影响自己那场 AI 的难度，不再走双人 BetDone 等待。
        self._dualAIBetPending = false
        self.betAmount = tonumber(amount) or 0
        self._betHandled = true
        self:_applyDualAIDifficulty(self.betAmount)
        if self.yazhuPanel then
            self.yazhuPanel:Hide()
            if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        end
        pcall(function()
            local gs = Game:GetGameState()
            if gs then
                gs:CallServerFunction("P7_DualAIBet", self.selfKey or 0, self.betAmount, self._dualAI.gen)
            end
        end)
        self.phase = "betDone"
        self:_enterSkillSelect()
        return
    end
    if self._tempSingleBetTest then
        -- [临时测试] 单人押注界面只做显示/交互测试：不上报服务端、不写押注额，直接回原单人流程。
        self._tempSingleBetTest = nil
        print("[Yazhu][Client][临时] 单人押注确认 amount=" .. tostring(amount) ..
              "（不上报，继续 AI 难度流程）")
        if self.yazhuPanel then
            self.yazhuPanel:Hide()
            if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        end
        showSingleStartFlow(self)
        return
    end
    self.betAmount = tonumber(amount) or 0
    self.phase = "bet"
    print("[Yazhu][Client] 确认押注 amount=" .. tostring(self.betAmount) .. " gen=" .. tostring(self._betGen))
    self:_reportBet()
end

function TetrisClient:_reportBet()
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then
            gs:CallServerFunction("P7_ReportBet", self.selfKey or 0, self.betAmount or 0, self._betGen or 0)
        end
    end)
    print("[Yazhu][Client] 上报押注 key=" .. tostring(self.selfKey) .. " amount=" .. tostring(self.betAmount) ..
        " gen=" .. tostring(self._betGen) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    self.host:AddTimerOnce(1.5, function()
        if self.phase == "bet" and not self._betHandled then self:_reportBet() end
    end)
end

-- [Yazhu] 任一方押注到达时服务端广播进度；本机过滤自己，只更新对方押注额
function TetrisClient:OnOpponentBet(gen, playerKey, amount)
    local key = tonumber(playerKey) or 0
    local selfKey = tonumber(self.selfKey) or 0
    if key ~= 0 and selfKey ~= 0 and key == selfKey then return end
    if self.yazhuPanel then
        self.yazhuPanel:SetOpponentBet(amount)
    end
    print("[Yazhu][Client] 对方押注进度 gen=" .. tostring(gen) ..
          " playerKey=" .. tostring(key) .. " amount=" .. tostring(amount))
end

-- 服务端广播双方押注齐：本机显示「成功押注XXX」1s → 隐藏押注界面 → 进入技能选择
function TetrisClient:OnBetDone(gen, finalBet)
    if self._betHandled then
        print("[Yazhu][Client] BetDone 重复广播，幂等跳过 gen=" .. tostring(gen))
        return
    end
    self._betHandled = true
    self._betGen = (tonumber(gen) or 0) + 1
    self.phase = "betDone"
    -- [Yazhu] 双方押注取较小值为最终押注额（服务端仲裁下发）
    self.betAmount = tonumber(finalBet) or self.betAmount or 0
    print("[Yazhu][Client] 双方押注齐 → 显示成功提示 gen=" .. tostring(gen) ..
        " 最终押注=" .. tostring(self.betAmount))
    if self.yazhuPanel then
        self.yazhuPanel.selectedAmount = self.betAmount   -- 成功提示用最终押注额
        self.yazhuPanel:ShowMask("success")
    end

    local sec = (Config.Yazhu and Config.Yazhu.SuccessShowSec) or 1.0
    self.host:AddTimerOnce(sec, function()
        if self.yazhuPanel then
            self.yazhuPanel:Hide()
            if self.yazhuPanel.Reset then self.yazhuPanel:Reset() end
        end
        self:_enterSkillSelect()
    end)
end

-- [BG/Skin] 技能选择阶段一次性决定背景图（此时装备状态已到）：
--   暂时完全不走难度图：无论默认装备还是具名皮肤，一律取皮肤图（默认 id=0 也有配置图）。
-- 结果注入 ClientRenderer，挂件生成后首帧直接灌，避免战斗期时序竞争。
function TetrisClient:_prepareBackgroundFromSkin()
    local mine = SkinApplyClient.Get(self.selfKey)
    if not mine then
        mine = { background = SaveConfig.Get("EquipBackground") or 0 }
    end
    local bgId = SkinUtil.NormalizeId(mine.background)
    local finalKey = SkinUtil.ImageKey("background", bgId)
    ClientRenderer.SetBackgroundPlannedKey(finalKey)
    print("[BG][Plan] 技能阶段决策 selfKey=" .. tostring(self.selfKey) ..
        " bgId=" .. tostring(bgId) .. " finalKey=" .. tostring(finalKey))
end

-- 押注完成后 / 单人跳过 AI 后的技能选择入口（动态面板优先）
function TetrisClient:_enterSkillSelect()
    self:_prepareBackgroundFromSkin()
    if self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel() then
        local picked = self.skillSelectPanel:DrawSkills()
        if self.ui then self.ui.selectedSkills = picked end
        self.skillSelectPanel:Show()
        print("[DIAG][Flow] → 押注后进入动态技能选择面板")
    else
        self.ui:ShowSkillSelect()
        print("[DIAG][Flow] → 押注后进入旧预置技能选择面板")
    end
end

-- 按当前语言取 AI 角色名：DifficultyLevels[key].Name = {zh, en, ar}，顺序与 LangKeys 一致。
-- 兼容旧的字符串 Name（未迁移三语时直接返回）。
function TetrisClient:GetAIName()
    local key = self.aiLevelKey
    if not key then return self.aiName or "AI" end
    local level = (Config.AI and Config.AI.DifficultyLevels and Config.AI.DifficultyLevels[key]) or {}
    local name = level.Name
    if type(name) == "table" then
        local lang = (self.ui and self.ui.lang) or 2
        return name[lang] or name[2] or name[1] or "AI"
    end
    return name or "AI"
end

function TetrisClient:_onDifficulty(name)
    local level = (Config.AI and Config.AI.DifficultyLevels and Config.AI.DifficultyLevels[name]) or {}
    self.aiLevelKey = name              -- 保存难度 key，显示时按当前语言现取角色名
    self.aiQuality = level.Quality or 0.8
    self.aiName = self:GetAIName()
    print("[DIAG][Flow] 选难度 name=" .. tostring(name) ..
          " aiVisible=" .. tostring(self.aiPanel and self.aiPanel.visible) ..
          " skillDynamic=" .. tostring(self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel()))
    if self.aiPanel and self.aiPanel.visible then self.aiPanel:Hide() end
    -- [BG/Skin] 单人选完 AI 即进入技能面板（不走 _enterSkillSelect），此处定背景图
    self:_prepareBackgroundFromSkin()
    if self.skillSelectPanel and self.skillSelectPanel:HasDynamicPanel() then
        -- 动态技能面板：只隐藏旧 AI 预置面板，不调 OnDifficultyChosen（它会显示旧技能面板）
        local A = Config.AI or {}
        if self.ui then
            self.ui:Show(A.PanelKey, false)
            self.ui:Show(A.BtnEasy, false)
            self.ui:Show(A.BtnNormal, false)
            self.ui:Show(A.BtnHard, false)
            self.ui.selectedSkills = self.skillSelectPanel:DrawSkills()
        end
        self.skillSelectPanel:Show()
    else
        self.ui:OnDifficultyChosen()
    end
end

function TetrisClient:_onSkillSlot(index)
    local key = self.ui:OnSkillChosen(index)
    if not key then return end
    if self.skillSelectPanel and self.skillSelectPanel.visible then
        self.skillSelectPanel:ShowWaitHint()
    end
    self.selectedSkill = key
    -- 选完技能通知服务端隐藏 Mask 场景对象（ToggleInstanceVisible 是 ServerOnly，只能在服务端做）
    pcall(function()
        local gs = Game:GetGameState()
        if gs then gs:CallServerFunction("P7_HideMasks") end
    end)
    -- [P7 双方就绪] 选完技能仅上报"本方已就绪"，不再自己进 loading：
    -- 自己选完后 UI 显示 WaitHint（等待对方选择技能），等服务端确认双方（单人为 AI）都就绪后
    -- 广播 P7_AllReady，两端一起进 loading。单人 AI 视为恒就绪，仍走同一条双方就绪流程。
    self.phase = "ready"
    self:_reportPlayerReady()
    -- [跨局修复] 若 AllReady 早于本方技能选择到达，当时被缓存；此刻已 ready，补消费一次。
    -- 不缓存会卡住等待；直接消费而不加 phase/gen 门禁会让迟到旧广播在对局中途弹 loading。
    local pending = self._pendingAllReadyGen
    self._pendingAllReadyGen = nil
    if pending ~= nil then
        print("[P7][Ready][Client] 消费技能选择前缓存的 AllReady gen=" .. tostring(pending))
        self:OnAllReady(pending)
    end
end

-- ===== [StartUI] 点开始界面按钮 → 服务端广播给对手显示「对方正在等待开始」=====
function TetrisClient:_reportStartScreenClicked()
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then gs:CallServerFunction("P12_StartScreenClicked", self.selfKey or 0) end
    end)
    print("[StartUI][Client] 上报点开始 selfKey=" .. tostring(self.selfKey) ..
        " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

-- 对手点开始回调（S→C P12_OpponentStartScreen）：过滤自己；已离开开始界面则忽略
function TetrisClient:OnOpponentStartScreen(playerKey)
    local key = tonumber(playerKey) or 0
    if self.selfKey ~= nil and key == self.selfKey then return end
    -- 已离开开始界面（押注/技能/Loading/对局）不再弹：自己点开始也会回传广播，避免自弹
    if not self.startPanel or not self.startPanel.visible then return end
    self.startPanel:SetWaitingTip(true)
    if self.opponentStartPanel then self.opponentStartPanel:Show() end
    print("[StartUI][Client] 对手已点开始 key=" .. tostring(key) .. " → 显示 tip_text + 确认弹窗")
end

-- [P7 双方就绪] 上报本玩家就绪给服务端仲裁。gen 代号防跨局/漏收串扰。
function TetrisClient:_reportPlayerReady()
    self._readyGen = self._readyGen or 0
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then
            if self._dualAI then
                gs:CallServerFunction("P7_DualAIReady", self.selfKey or 0, self.selectedSkill, self._dualAI.gen)
            else
                -- [回归修复] P7_PlayerReady 保持原有两参契约；技能 key 只在分拆态由 P7_DualAIReady 上报。
                gs:CallServerFunction("P7_PlayerReady", self.selfKey or 0, self._readyGen)
            end
        end
    end)
    print("[P7][Ready][Client] 上报 ready selfKey=" .. tostring(self.selfKey) ..
        " gen=" .. tostring(self._readyGen) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    -- 兜底重发：广播万一漏收（晚进入者），只要仍停在 ready 阶段就每 1.5s 重发一次；
    -- 服务端按 playerKey 去重 + gen 落后补发，OnAllReady 幂等，重发安全。
    self.host:AddTimerOnce(1.5, function()
        if self.phase == "ready" and not self._allReadyHandled then self:_reportPlayerReady() end
    end)
    -- [单人/接管兜底] 单人 AI 恒就绪：3s 仍没收到 AllReady（广播漏收/gen 错位/人数误判）
    -- 就本地进 loading，绝不把「等待对方选择技能」永久挂起。刻意不推进 _readyGen，
    -- 后续真正广播到达时 OnAllReady 被 _allReadyHandled 幂等跳过，不会重复开局。
    -- 真人对战与 DualAI 分拆仍由服务端仲裁（分拆态有自己的定向 AllReady 重发链）。
    self.host:AddTimerOnce(3.0, function()
        if self._allReadyHandled or self.phase ~= "ready" then return end
        if self._dualAI or self:IsVersusMode() then return end
        print("[P7][Ready][Client] 单人/接管 AllReady 超时 → 本地进 loading gen=" .. tostring(self._readyGen))
        self._allReadyHandled = true
        self.pieceQueue, self.pieceQueueLen, self._pieceQueueGen = nil, 0, nil
        self:_enterLoading("single-fallback")
    end)
    -- [DualAI 兜底] 定向 AllReady 丢失 / 服务端分拆态已清时，不能永久停在 ready：
    -- 5s 后本地按随机队列进 loading（给服务端「重复 ready 补发」留足时间）。
    -- 服务端 P7_DualAIReady 收到后已排 driver，对手盘的定向 AI 快照仍会到达。
    if self._dualAI and not self._dualFallbackTimer then
        self._dualFallbackTimer = true
        self.host:AddTimerOnce(5.0, function()
            self._dualFallbackTimer = nil
            if self._allReadyHandled or self.phase ~= "ready" or not self._dualAI then return end
            print("[DualAI][Client] 定向 AllReady 超时 → 本地进 loading dualGen=" ..
                tostring(self._dualAI and self._dualAI.gen))
            self._allReadyHandled = true
            self.pieceQueue, self.pieceQueueLen, self._pieceQueueGen = nil, 0, nil
            self:_enterLoading("dual-fallback")
        end)
    end
end

-- [PieceQueue] 接收服务端统一下发的方块序号序列；按 gen 与当前局对齐。
function TetrisClient:OnPieceQueue(gen, len, queue)
    -- [PQ] 跨端 wrapper 不能 #：长度用服务端传来的标量，合法性用 type 判断
    local n = tonumber(len) or 0
    self.pieceQueue = (type(queue) == "table" and n > 0) and queue or nil
    self.pieceQueueLen = self.pieceQueue and n or 0
    self._pieceQueueGen = gen
    print("[PQ][Client] 序列已缓存 gen=" .. tostring(gen) .. " len=" .. tostring(self.pieceQueueLen))
end

-- [Loading] 统一撤除遮罩：EnterBattle 收起旧预置 loading / 启动遮挡图 / 技能提示，
-- loadingPanel:Hide() 收起动态 UMG。两路分开 pcall，任一路失败不影响另一路。
-- _loadingCleared 幂等：硬保底定时器不会在已进对局后重复操作。
function TetrisClient:_hideLoadingUI(reason)
    if self._loadingCleared then return end
    self._loadingCleared = true
    local okU = pcall(function()
        if self.ui then self.ui:EnterBattle() end
    end)
    local okP = pcall(function()
        if self.loadingPanel then self.loadingPanel:Hide() end
    end)
    print("[Loading] 撤除遮罩 reason=" .. tostring(reason) ..
        " ui=" .. tostring(okU) .. " panel=" .. tostring(okP))
end

-- [Loading] 统一进入 loading：先挂开局定时器 + 硬保底，再写 UI。
-- UI 写入整体包 pcall（GS 转发 AllReady 时也套了 pcall，异常会被静默吞掉），
-- 这样即使某一步写控件抛错，也绝不会让「遮罩已显示但开局定时器没注册」的死锁发生。
function TetrisClient:_enterLoading(tag)
    self.phase = "loading"
    self._loadingCleared = false
    self.host:AddTimerOnce(LOADING_SEC, function() self:_startBattle() end)
    self.host:AddTimerOnce(LOADING_HARD_TIMEOUT_SEC, function()
        if self._loadingCleared then return end
        -- 玩家已回大厅/进结算时不再强行把 screen 切成 battle
        if self.phase ~= "loading" and self.phase ~= "battle" then
            self._loadingCleared = true
            return
        end
        print("[Loading][WARN] " .. tostring(tag) .. " 超时未进对局 → 强制撤除遮罩")
        self:_hideLoadingUI("hard-timeout:" .. tostring(tag))
    end)
    pcall(function()
        self.ui:OnAllReady()
        if self.skillSelectPanel then self.skillSelectPanel:Hide() end
        local dynamicLoading = self.loadingPanel and self.loadingPanel:HasDynamicPanel()
        self.ui:ShowLoading(dynamicLoading)
        if self.loadingPanel then self.loadingPanel:Show() end
    end)
end

-- [P7 双方就绪] 服务端广播全员就绪：隐藏等待提示/技能面板 → 进 loading → LOADING_SEC 秒后一起开局。
-- 幂等：服务端为补发漏收者可能多次广播，本方只处理一次。
function TetrisClient:OnAllReady(gen)
    local g = tonumber(gen) or 0
    -- [跨局修复] 旧 gen 的迟到广播必须丢弃，否则会把上一局的 loading 带进当前对局。
    if g < (self._readyGen or 0) then
        print("[P7][Ready][Client] 旧 gen AllReady 忽略 arrival=" .. tostring(g) ..
              " expected=" .. tostring(self._readyGen))
        return
    end
    -- [跨局修复] 只允许 ready 阶段进 loading；技能选择/对局/结算阶段的广播先缓存或直接忽略。
    -- 早到（技能选择阶段）缓存到 _onSkillSlot 里本方 ready 后再消费，避免双方握手卡死。
    if self.phase ~= "ready" then
        -- 只缓存「技能选择/押注」这种尚未 ready 但本局仍在进行中的早到广播；
        -- 对局中/结算/大厅/已 loading 的迟到广播一律丢弃，绝不能留到下一局误触发。
        if self.phase == "battle" or self.phase == "settle" or self.phase == "loading"
            or self.phase == "over" or self.phase == "prepare" then
            print("[P7][Ready][Client] 对局中/非本局 AllReady 丢弃 phase=" .. tostring(self.phase) ..
                  " gen=" .. tostring(g))
            return
        end
        self._pendingAllReadyGen = g
        print("[P7][Ready][Client] 技能选择阶段早到 AllReady 已缓存 phase=" .. tostring(self.phase) ..
              " gen=" .. tostring(g))
        return
    end
    if self._allReadyHandled then
        print("[P7][Ready][Client] AllReady 重复广播，幂等跳过 gen=" .. tostring(gen))
        return
    end
    self._allReadyHandled = true
    self._readyGen = g + 1   -- 推进代号，供下一局握手
    -- [PieceQueue] 本局 gen 队列缺失（漏收广播）→ 请求服务端补发，loading 3s 内可达；
    -- 仍未到则建板时回退本地随机，不阻塞开局。
    if not self.pieceQueue or self._pieceQueueGen ~= tonumber(gen) then
        pcall(function()
            local gs = Game:GetGameState()
            if gs then gs:CallServerFunction("P7_RequestPieceQueue") end
        end)
        print("[PQ][Client] 本局队列缺失/跨局，已请求补发 gen=" .. tostring(gen))
    end
    print("[P7][Ready][Client] AllReady 收到 gen=" .. tostring(gen) ..
        " → 新代号=" .. tostring(self._readyGen))
    self:_enterLoading("p7")
end

-- [DualAI] 只属于自己这局的 AllReady：按 targetKey 过滤，另一玩家无交集。
function TetrisClient:OnDualAIAllReady(targetKey, gen, len, queueStr)
    if not self._dualAI then return end
    local tk = tonumber(targetKey) or 0
    local myKey = tonumber(self.selfKey) or 0
    if myKey <= 0 then
        pcall(function()
            local ps = Game:GetPlayerStateByPlayerKey(nil)
            if ps and ps.GetPlayerKey then myKey = tonumber(ps:GetPlayerKey()) or 0 end
        end)
        if myKey > 0 then self.selfKey = myKey end
    end
    if tk ~= myKey then return end
    -- [跨局修复] 定向 AllReady 也只允许 ready 阶段进 loading；旧 gen 直接丢弃。
    -- 分拆态已有 5s 本地兜底进 loading，这里忽略迟到广播不会卡死。
    local dg = tonumber(gen) or 0
    if self._dualAllReadyGen and dg < self._dualAllReadyGen then
        print("[DualAI][Client] 旧定向 AllReady 忽略 gen=" .. tostring(dg) ..
              " last=" .. tostring(self._dualAllReadyGen))
        return
    end
    if self.phase ~= "ready" then
        print("[DualAI][Client] 非 ready 阶段忽略定向 AllReady phase=" .. tostring(self.phase) ..
              " gen=" .. tostring(dg))
        return
    end
    self._dualAllReadyGen = dg
    if self._allReadyHandled then
        print("[DualAI][Client] 定向 AllReady 重复，幂等跳过 targetKey=" .. tostring(tk))
        return
    end
    self._allReadyHandled = true
    -- 这里的 gen 是「分拆代号」不是 P7 就绪代号，绝不能拿它推进 _readyGen，
    -- 否则分拆结束后的下一局 ready 代号会与服务端错位。
    self.phase = "loading"
    -- [回归修复] 队列元素必须是【数字】：Board 用 TetrisConfig.Pieces[t] 索引，
    -- 字符串 t 会让 Pieces["3"] 为 nil → spawn 报错被 pcall 吞掉 → loading 永久停留。
    -- len 是元素个数，解析数不符就整体回退本地随机，绝不把半成品队列注入建板。
    local n = tonumber(len) or 0
    self.pieceQueue, self.pieceQueueLen, self._pieceQueueGen = nil, 0, nil
    if n > 0 then
        local parts = {}
        for seg in string.gmatch(tostring(queueStr or ""), "[^,]+") do
            local v = tonumber(seg)
            if v then parts[#parts + 1] = v end
        end
        if #parts == n then
            self.pieceQueue = parts
            self.pieceQueueLen = n
            self._pieceQueueGen = tonumber(gen) or 0
        else
            print("[DualAI][Client] 队列长度不符 期望=" .. tostring(n) ..
                " 解析=" .. tostring(#parts) .. " → 回退本地随机")
        end
    end
    print("[DualAI][Client] 定向 AllReady targetKey=" .. tostring(tk) ..
        " gen=" .. tostring(gen) .. " 队列=" .. tostring(self.pieceQueueLen))
    self:_enterLoading("dual")
end

-- [P5][回归修复] 排行榜数据落地统一入口：大厅（Battle.Current=nil）与对战中都走这里。
-- 原实现只在 battle.onLeaderboard 里写面板，而排行榜入口在开始界面，回包常因无 Battle 实例被丢弃。
function TetrisClient:ApplyLeaderboard(list, beanList)
    self._lastLeaderboard = list
    self._lastBeanLeaderboard = beanList
    local dynamic = self.rankPanel and self.rankPanel:HasDynamicPanel()
    if self.ui then self.ui:FillLeaderboard(list, dynamic) end
    if self.rankPanel then self.rankPanel:SetEntries(list, beanList) end
end

function TetrisClient:_startBattle()
    -- [跨局修复] 只接受 loading 阶段触发：迟到/重复的 3s 定时器不能在对局中再开一局。
    if self.phase ~= "loading" then
        print("[TetrisClient] _startBattle 忽略：phase=" .. tostring(self.phase))
        return
    end
    -- [跨局修复] 开新盘前清掉所有残留 battle（含 renderer/方块 Actor），杜绝新旧盘叠加。
    self:_stopAllBattles("start-battle")
    -- 新架构：对局本体交给 Battle（双盘渲染+输入+模式判断+结算上报）。
    -- 这里只负责 UI 流程切换 + 通过回调把 HUD/结算/排行榜接回 TetrisClient。
    local selfRef = self
    -- [回归修复] 原实现这行在 pcall 之外：一旦写控件抛错，整个 _startBattle 抛出且无人捕获，
    -- loading 遮罩永久停留、控制台还没有任何错误日志。
    pcall(function() self.ui:HideSkillHintUI() end)
    self.phase = "battle"
    -- [BigFrame3D] 不再立即 EnterBattle 隐藏 loading：先构建 Battle（内部立即上报 hold/next），
    -- 等 RPC 往返把 3D 大框灌好后，再隐藏 loading + 启动重力，避免玩家看到一瞬默认图。

    local ok, err = pcall(function()
        self.battle = Battle:new(self.host)
        self._battles[#self._battles + 1] = self.battle
        -- [结算同步] 注入权威本地玩家 key：顶出广播据此过滤自己（Battle:Start 内也会自行校准）
        if self.selfKey and self.selfKey ~= 0 then self.battle.selfKey = self.selfKey end
        -- [PieceQueue] 注入统一下发序列（可能早于实例创建而缓存到模块表）
        if not self.pieceQueue and TetrisClient.PendingPieceQueue then
            self.pieceQueue = TetrisClient.PendingPieceQueue
            self.pieceQueueLen = TetrisClient.PendingPieceQueueLen or 0
            TetrisClient.PendingPieceQueue = nil
            TetrisClient.PendingPieceQueueLen = 0
        end
        self.battle.pieceQueue = self.pieceQueue
        self.battle.pieceQueueLen = self.pieceQueueLen
        print("[PQ][Client] 建板序列注入 len=" .. tostring(self.pieceQueueLen) ..
            (self.pieceQueue and "（本地随机已禁用）" or "（回退本地随机）"))
        -- 回调：结算显示（Battle 已完成服务端上报）
        self.battle.onSettle = function(win, score, opponentScore)
            selfRef:_endBattle(win, score, opponentScore)
        end
        -- 回调：HUD 更新（第二参=对手分数）
        self.battle.onHud = function(uiState, opponentScore)
            if selfRef.ui then selfRef.ui:UpdateHUD(uiState, opponentScore) end
            -- [S3D] 小框改客户端生成：本盘小框显示对手分，对手盘小框显示我方分。
            if selfRef.battle then
                if selfRef.battle.localRenderer and opponentScore ~= nil then
                    pcall(function() selfRef.battle.localRenderer:SetOpponentScore(opponentScore) end)
                end
                if selfRef.battle.oppRenderer and uiState and uiState.score ~= nil then
                    pcall(function() selfRef.battle.oppRenderer:SetOpponentScore(uiState.score) end)
                end
            end
        end
        -- 回调：排行榜数据 → 填表（统一走 ApplyLeaderboard，与大厅回包同一条落地路径）
        self.battle.onLeaderboard = function(list, beanList)
            selfRef:ApplyLeaderboard(list, beanList)
        end
        -- 回调：玩家名字 + 头像序号 → 写对局 HUD（并缓存名字供结算拼整句用）
        self.battle.onPlayerInfo = function(myName, oppName, myAvatar, oppAvatar, oppKey, oppAvatarKey)
            selfRef.myName = myName
            selfRef.oppName = oppName
            -- oppAvatar 传数字序号；单人 AI 改传专属头像 key（ClientUI 同时支持两种形态）。
            local oppAvatarArg = oppAvatarKey or oppAvatar
            if selfRef.ui then selfRef.ui:SetPlayerInfo(myName, oppName, myAvatar, oppAvatarArg) end
            -- [Skin] 头像序号图先写，再用已装备皮肤覆盖（头像框/头像/cube）
            selfRef:ApplySkin()
        end
        -- 难度传给 AI（单人时 Battle 会用服务端 AI，难度影响 quality）
        self.battle.quality = self.aiQuality or 0.8
        self.battle.aiName = self:GetAIName()
        -- [单人初始盘面] 双人强制清空难度 key：既不预填测试盘面，也不会误把上次单人的难度传给服务端。
        if self:IsVersusMode() then
            self.battle.aiLevelKey = nil
        else
            self.battle.aiLevelKey = self.aiLevelKey   -- [AI 头像] Easy/Normal/Hard → head_ai_0/1/2
        end
        -- [技能修复] 把选中的技能 key 传给 Battle → ClientGame:SetSkills + ClientInput（否则技能全部不可用）
        self.battle.selectedSkill = self.selectedSkill
        -- [音效修复] 把 AudioManager 传给 Battle → ClientGame（消行/Combo/技能/道具音效）
        self.battle.audio = selfRef.audio
        print("[Skill] TetrisClient 注入选中技能=" .. tostring(self.selectedSkill))
        self.battle:Start()
        -- [QuitPanel] 对方在 loading/技能阶段已退出：新 battle 建好后立即冻结，避免随后误启动重力
        if selfRef._opponentQuitFrozen and selfRef.battle.FreezeForOpponentQuit then
            pcall(selfRef.battle.FreezeForOpponentQuit, selfRef.battle)
        end
        -- [AI接管] 静默接管广播早于 battle 创建：补做接管标记（不冻结）；并撤掉可能的旧冻结
        if selfRef._aiTakeover then
            local t = selfRef._aiTakeover
            if selfRef.battle.OnAITakeover then
                pcall(selfRef.battle.OnAITakeover, selfRef.battle, t.quitterKey, t.seat, t.gen)
            end
        end
        -- [DualAI] 分拆后对手盘同样只收自己 AI 的定向快照，并停掉真人快照上报。
        if selfRef._dualAI then
            if selfRef.battle.OnAITakeover then
                pcall(selfRef.battle.OnAITakeover, selfRef.battle, 0, 0, selfRef._dualAI.gen)
            end
        end
        -- [P7/BigFrame3D] 缓冲后再隐藏 loading + 启动重力：
        -- Start() 已立即本地灌 hold/next，等 BIGFRAME_WARMUP_SEC 让 UMG 异步加载完成，
        -- 玩家看到对局的瞬间大框图已就绪；同时避免玩家在 loading 期间看到方块提前下落。
        self.host:AddTimerOnce(BIGFRAME_WARMUP_SEC, function()
            if not selfRef.battle then
                -- 旧实现在这里直接 return，遮罩就再也没人撤了
                selfRef:_hideLoadingUI("battle-nil")
                return
            end
            selfRef:_hideLoadingUI("bigframe")
            pcall(function() selfRef.battle:SetLoadingHidden() end)
            print("[P7/BigFrame3D] 灌图缓冲 " .. tostring(BIGFRAME_WARMUP_SEC) ..
                "s 结束 → 隐藏 loading + 启动重力")
        end)
    end)
    if not ok then
        print("[TetrisClient] _startBattle 失败: " .. tostring(err))
        self:_hideLoadingUI("start-failed")
        return
    end
    -- [Skin] 双盘 renderer 已建好，立即套用方块皮肤（对手 key 可能还未到，到时 OnPlayerInfo 再补）
    self:ApplySkin()
    -- [BG/Skin] 挂件在 OnBoardTransform 里生成；生成后只补一次重刷（图键已在技能阶段定好）
    self.battle.onBackgroundReady = function()
        pcall(function()
            if selfRef.battle.localRenderer then selfRef.battle.localRenderer:RefreshBackgroundImage() end
            if selfRef.battle.oppRenderer then selfRef.battle.oppRenderer:RefreshBackgroundImage() end
        end)
    end

    -- 音效：开局确认（切曲）。真人对战不经 AI 难度面板、aiQuality 为空，固定用 Normal 避免误切 Hard
    if self.audio then
        local bgmKey = "Normal"
        if not self:IsVersusMode() then
            bgmKey = self.aiQuality == 0.55 and "Easy" or self.aiQuality == 0.8 and "Normal" or "Hard"
        end
        self.audio:SwitchBGMByDifficulty(bgmKey)
    end
end

-- [BO3] 一局结束：累计胜局 → 判定回合/最终 → 显示新结算界面。
-- 回合结算不上传排行榜；最终结算才让服务端 SubmitScore/RefreshRank + 引擎上报。
function TetrisClient:_endBattle(win, score, opponentScore, stats)
    self.phase = "settle"
    -- 结算即停技能就绪图呼吸灯（AddTimerOnce 递归链，不停会跨局续跑）。
    if self.ui and self.ui.StopReadyBreath then pcall(function() self.ui:StopReadyBreath() end) end
    if self.audio then
        if win then self.audio:PlayWin() else self.audio:PlayLose() end
        self.audio:StopBGM()
    end
    -- 累计胜局（临时，回开始界面清零）
    if win then self.myWins = (self.myWins or 0) + 1
    else self.oppWins = (self.oppWins or 0) + 1 end
    local final = (self.myWins >= 2 or self.oppWins >= 2)
    local winnerIsMe = (self.myWins >= 2)   -- 最终时以此定整场胜者；回合时用本局 win
    if not final then winnerIsMe = (win == true) end
    -- [AI接管] 对方已退出，BO3 无法继续：本局即最终局，结算面板只给「返回」。
    -- 若仍按回合结算会进入下一局技能选择，等一个永不上报 ready 的退出方 → WaitHint 永久挂起。
    if self._aiTakeover then
        final = true
        winnerIsMe = (win == true)          -- 整场胜者按本局人机胜负
    end
    -- [BO3] 比分文本：方向【对方 ：我方】，赛制固定 BO3，按累计胜局刷新
    if self.ui and self.ui.SetMatchScore then self.ui:SetMatchScore(self.oppWins, self.myWins) end
    -- [Eco][AI] 人机最终结算的展示奖励（仅显示；真实加豆由服务端 OnAIModeReward 权威写入）。
    -- 【口径】只有获胜才发/才显示，输了 human 行也显示 0；难度 key 缺失时按 quality 回退。
    local aiReward, aiMode = nil, false
    -- [AI接管] 接管局不按人机奖励展示：押注按本局人机胜负结算，结算面板走 PVP 的 ±bet 行
    if self._aiTakeover or self._dualAI then
        -- [DualAI] 与 AI 对战但按押注 ±stake 结算，结算面板走 PVP 的押注行。
        aiMode = false
    elseif final and not self:IsVersusMode() then
        aiMode = true
        if winnerIsMe then
            local cfg = EconomyConfig.AIReward or {}
            local key = self.aiLevelKey
            if not cfg[key] then
                local q = tonumber(self.aiQuality) or 0.8
                key = (q <= 0.6 and "Easy") or (q <= 0.9 and "Normal") or "Hard"
            end
            local reward = cfg[key] or cfg.Normal
            aiReward = reward and tonumber(reward.Beans) or 0
        end
    end
    print("[BO3][Client] 本局win=" .. tostring(win) .. " 累计 my=" .. tostring(self.myWins) ..
          " opp=" .. tostring(self.oppWins) .. " final=" .. tostring(final) ..
          " winnerIsMe=" .. tostring(winnerIsMe) .. " bet=" .. tostring(self.betAmount or 0) ..
          " aiMode=" .. tostring(aiMode) .. " aiReward=" .. tostring(aiReward))

    local selfRef = self
    -- [Eco] 最终结算先上报本场统计（无技能胜/四消），供服务端成就判定
    if final then
        pcall(function()
            local gs = Game:GetGameState()
            if gs then
                gs:CallServerFunction("P5_ReportMatchStats", selfRef.selfKey or 0,
                    (stats and stats.noSkillWin) and 1 or 0, (stats and stats.bestQuad) or 0)
            end
        end)
    end
    -- 上报胜负：回合 final=false（服务端只停AI不上传）；最终 final=true（排行榜+引擎+经济结算/派彩）
    local ok, err = pcall(function()
        local gs = Game:GetGameState()
        if gs then gs:CallServerFunction("P5_ReportResult", win and true or false, selfRef.selfKey or 0, final) end
    end)
    if not ok then print("[BO3] 结算上报失败: " .. tostring(err)) end
    -- [Eco] 豆子增减由服务端权威派彩；排行榜仅在打开面板时拉取，结算不再提前请求。

    -- 结算面板：新 UMG 显示本局/最终结果；旧预置结算保留不动（phase=settle 仍由旧 ExitBtn 可退出兜底）
    if self.jiesuanPanel then
        self.jiesuanPanel:Open({
            final = final, winnerIsMe = winnerIsMe,
            myName = self.myName, oppName = self.oppName,
            myScore = score or 0, oppScore = opponentScore or 0,
            myWins = self.myWins or 0, oppWins = self.oppWins or 0,
            bet = self.betAmount or 0, aiMode = aiMode, aiReward = aiReward,
        })
    end
end

-- [BO3] 回合结算按钮「开始下一局」：关结算 → 重置本局 ready 幂等 → 进技能选择；
-- 对方也选好后走既有 P7_PlayerReady/AllReady 握手直接进下一局游戏（无 AI 难度/押注界面）。
function TetrisClient:_onNextRound()
    -- [Bot局修复] PVP 转 bot 局结算后，引擎回合结束回调 OnRoundEnd 会把 phase 改成 "over"，
    -- 旧门禁 `phase ~= "settle"` 会静默 return，表现为结算面板上「开始下一局」点击无效。
    -- 改以「结算面板可见」判定结算态，并兼容 settle/over，避免依赖易被引擎覆盖的 phase。
    local settleVisible = self.jiesuanPanel and self.jiesuanPanel.visible
    if self.phase ~= "settle" and not (self.phase == "over" and settleVisible) then
        print("[DIAG][NextRound] 门禁拦截 phase=" .. tostring(self.phase) ..
              " jiesuanVisible=" .. tostring(settleVisible == true))
        return
    end
    print("[DIAG][NextRound] 进入 phase=" .. tostring(self.phase) ..
          " dualAI=" .. tostring(self._dualAI ~= nil) ..
          " takeover=" .. tostring(self._aiTakeover ~= nil))
    print("[BO3][Client] 开始下一局 → 技能选择 my=" .. tostring(self.myWins) .. " opp=" .. tostring(self.oppWins))
    if self.jiesuanPanel then self.jiesuanPanel:Close() end
    self._allReadyHandled = false   -- 新一局：允许再次处理 AllReady 广播
    self._opponentQuitFrozen = false -- [QuitPanel] 新一局重置冻结标记
    self._aiTakeover = nil          -- [AI接管] 新一局重置接管标记
    self._readyGen = (self._readyGen or 0)          -- 代号沿用递增，由 OnAllReady 推进，不重置
    self._pendingAllReadyGen = nil   -- [跨局修复] 丢掉上一局缓存的 AllReady
    self:_stopAllBattles("next-round")  -- 连同可能的孤儿 battle 一起停（不能只停 self.battle）
    self.phase = "select"            -- 先离开 settle，避免旧结算 ExitBtn 误触
    -- [midpanel] 重开/重进技能选择时显示遮挡图；下一局 ShowLoading 会 HideForce 隐藏
    if self.ui and self.ui.ShowForce then self.ui:ShowForce(Config.PreStartCover) end
    self:_enterSkillSelect()
end

-- [BO3] 最终结算按钮「返回」：回开始界面 + 清零临时胜局/押注。
function TetrisClient:_onFinalBack()
    -- [跨局修复] 结算面板 result 非最终局时，「返回」回调一律转下一局，
    -- 避免最终局标记串到本局导致 BO3 被清零、误回开始界面。
    local res = self.jiesuanPanel and self.jiesuanPanel.result
    if not (res and res.final == true) then
        print("[BO3][Client] onBack 但本局非最终结算 → 转下一局")
        self:_onNextRound()
        return
    end
    local settleVisible = self.jiesuanPanel and self.jiesuanPanel.visible
    if self.phase ~= "settle" and not (self.phase == "over" and settleVisible) then
        print("[BO3][Client] onFinalBack 门禁拦截 phase=" .. tostring(self.phase))
        return
    end
    if self.jiesuanPanel then self.jiesuanPanel:Close() end
    self.myWins, self.oppWins = 0, 0
    self.betAmount = 0
    self:_onSettleExit()
end

function TetrisClient:_onSettleExit()
    local settleVisible = self.jiesuanPanel and self.jiesuanPanel.visible
    if self.phase ~= "settle" and not (self.phase == "over" and settleVisible) then
        print("[BO3][Client] onSettleExit 门禁拦截 phase=" .. tostring(self.phase))
        return
    end
    -- [AI接管] 接管局回大厅：强制缓存模式为单人，确保下次点开始走 AI 难度面板（不依赖人数广播时序）
    local wasTakeover = (self._aiTakeover ~= nil)
    if wasTakeover then
        self._modeInfo = { isVersus = false, playerCount = 1 }
        self._forceSingleAfterTakeover = true
        print("[AITakeover][Client] 回大厅 → 强制单人模式，下次点开始走 AI 难度面板")
    end
    -- 对局清理（服务端胜负上报已由 _endBattle 完成）
    self:_stopAllBattles("settle-exit")
    if self.jiesuanPanel then self.jiesuanPanel:Close() end
    -- [BO3] 回开始界面清零临时胜局/押注 + 比分文本复位 0   ：   0
    self.myWins, self.oppWins = 0, 0
    self.betAmount = 0
    if self.ui and self.ui.SetMatchScore then self.ui:SetMatchScore(0, 0) end
    self.ui:OnExitClicked()
    if self.startPanel then self.startPanel:Show() end   -- 结算退出回开始界面
    self._opponentQuitFrozen = false -- [QuitPanel] 返回开始界面重置冻结标记
    self._aiTakeover = nil          -- [AI接管] 回大厅清接管标记；下次点开始走单人流程
    TetrisClient.PendingAITakeover = nil
    -- [DualAI] 分拆局回大厅：清掉分拆标记；_modeInfo 置 nil 交给下次点开始的服务端权威广播刷新，
    -- 不再写死单人——否则第二次点开始 IsVersusMode() 读残留 false，进不了 PVP 从而无法再次分拆。
    if self._dualAI then
        self._dualAI = nil
        self._dualAIBetPending = false
        self._modeInfo = nil
        self._forceSingleAfterTakeover = false
        print("[DualAI][Client] 回大厅清分拆标记 → 下次点开始重新判模式（可再次分拆）")
    end
    self.phase = "prepare"
end

-- ===== 生命周期（ClientGameMain 转发） =====
function TetrisClient:OnRoundStart()
    local H = Config.HelpUI or {}
    print("[DIAG][HelpUI] OnRoundStart phase=" .. tostring(self.phase) ..
        " BtnClose=" .. tostring(H.BtnClose))
    if self.phase == "init" then
        -- [双人修复] 校准本地玩家：Init 早期取不到、PlayerBorn 又晚于此时，这是最后兜底。
        if not self.ps or (self.selfKey or 0) <= 0 then
            self:_applyLocalPs(self:_resolveLocalPs(), "OnRoundStart")
        end
        self.ui:InitializeAll()   -- 控件已在场：补齐初始显隐/标志/排行榜文本/声音交互
        self:_requestSettings(6)  -- [P9] 补发读档请求（Init 时服务端白名单可能尚未注册）
        self:_requestModeInfo(6)  -- [P7] 补发模式请求（服务端白名单可能晚于 Init 注册）
        -- [P9] 存档回传兜底标记：6s 无响应则记 _settingsLoaded=true（仅供存档流程语义用，空闲界面隐藏不依赖它）。
        self.host:AddTimerOnce(6.0, function()
            if not self._settingsLoaded then
                print("[P9][Client] 存档回传超时，标记已加载（空闲界面已自动隐藏，不受影响）")
                self._settingsLoaded = true
            end
        end)
        -- 【改为直接隐藏空闲界面】不早于 1s（避免早于玩家落位/出生重置 CustomUI）；
        -- 首次到点隐藏空闲界面并进入开始界面，后续几次补发只重压隐藏，对抗引擎出生时把 Panel 恢复默认可见。
        local idleHideDelays = { 1.0, 1.6, 2.4, 3.5, 5.0 }
        for _, d in ipairs(idleHideDelays) do
            self.host:AddTimerOnce(d, function()
                self:_autoCloseIdle("delay" .. tostring(d))
            end)
        end
        self.phase = "prepare"
    end
end

function TetrisClient:OnRoundEnd()
    self.phase = "over"
    -- 兜底停表：即使未走 _endBattle（强制结束/断线）也不留呼吸定时器。
    if self.ui and self.ui.StopReadyBreath then pcall(function() self.ui:StopReadyBreath() end) end
    self:_flushSkinSave()
    self:_stopAllBattles("round-end")
    if self.audio then self.audio:StopBGM() end
end

function TetrisClient:OnDestroy()
    self:OnRoundEnd()
    if self.soundPanel then self.soundPanel:Destroy(); self.soundPanel = nil end
    if self.langPanel then self.langPanel:Destroy(); self.langPanel = nil end
    if self.loadingPanel then self.loadingPanel:Destroy(); self.loadingPanel = nil end
    if self.quitPanel then self.quitPanel:Destroy(); self.quitPanel = nil end
    if self.opponentStartPanel then self.opponentStartPanel:Destroy(); self.opponentStartPanel = nil end
    if self.startPanel then self.startPanel:Destroy(); self.startPanel = nil end
    if self.rankPanel then self.rankPanel:Destroy(); self.rankPanel = nil end
    if self.skillSelectPanel then self.skillSelectPanel:Destroy(); self.skillSelectPanel = nil end
    if self.aiPanel then self.aiPanel:Destroy(); self.aiPanel = nil end
    if self.yazhuPanel then self.yazhuPanel:Destroy(); self.yazhuPanel = nil end
    if self.helpPanel then self.helpPanel:Destroy(); self.helpPanel = nil end
    if self.chengzhangPanel then self.chengzhangPanel:Destroy(); self.chengzhangPanel = nil end
    if self.qiandaoPanel then self.qiandaoPanel:Destroy(); self.qiandaoPanel = nil end
    if self.jiesuanPanel then self.jiesuanPanel:Destroy(); self.jiesuanPanel = nil end
end

return TetrisClient
