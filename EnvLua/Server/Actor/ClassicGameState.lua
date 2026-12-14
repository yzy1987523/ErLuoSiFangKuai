---@class ClassicGameState:WoWClassicGameState
-- 服务端 GameState 挂载脚本。P0 验证：注册 C→S 白名单 + 向客户端广播 ping。
local ClassicGameState = {}

local WoWClassicGameState = require("EnvLua.Core.WoWClassicGameState")
local TetrisConfig = require("EnvLua.Common.Tetris.TetrisConfig")
local Snapshot = require("EnvLua.Common.Tetris.TetrisSnapshot")
-- [PieceQueue] 服务端统一方块序号队列（1000 长，双端/AI 各自独立游标消费）
local okPQ, TetrisPieceQueue = pcall(require, "EnvLua.Common.Tetris.TetrisPieceQueue")
if not okPQ then TetrisPieceQueue = nil end
-- [消行飘字] 3D Actor UI（ServerOnly 灌字）：复用旧 TetrisScorePopup 对象池
local okPopup, TetrisScorePopup = pcall(require, "EnvLua.Server.Tetris.TetrisScorePopup")
if not okPopup then TetrisScorePopup = nil end
-- [飘字生成端 2026-11-29] "Client"=客户端本地生成（验证官方 3D 挂件 bug 是否修复），"Server"=原服务端生成。
-- 用代码内硬开关，避免 Common 配置未同步导致双端重复生成（历史踩坑）。
local POPUP_SPAWN_SIDE = "Client"
-- [结算] 触发引擎胜负/积分/队伍 Domain API 注入（均 ServerOnly，须在服务端脚本 require）
pcall(require, "EnvLua.Core.LuaHint.GameOutcomeAPI")
pcall(require, "EnvLua.Core.LuaHint.BattleDataAPI")
pcall(require, "EnvLua.Core.LuaHint.PlayerAPI")
-- [P9] 设置存档：CustomSaveAPI（ServerOnly），须在服务端脚本 require 触发注入
pcall(require, "EnvLua.Core.LuaHint.CustomSaveAPI")
-- [存档] 诊断开关已关闭（2026-11-29）：真实读写 CustomSaveAPI 生效。
local DIAG_CLEAR_SAVE_ONCE = false
local _diagClearedSaveKeys = {}
local DIAG_SKIP_SAVE = false
-- [经济系统] 服务端权威模块（存档/签到/等级/成就/押注托管派彩）
local okEco, EconomyServer = pcall(require, "EnvLua.Server.Economy.EconomyServer")
if not okEco then EconomyServer = nil print("[Eco][WARN] EconomyServer 加载失败: " .. tostring(EconomyServer)) end
-- [Shop] 官方商城 API（ServerOnly）+ 购买成功事件 ID（唯一真相来源 RcEventIdDefine）
pcall(require, "EnvLua.Core.LuaHint.PropShopAPI")
pcall(require, "EnvLua.Core.Define.RcEventIdDefine")
local EV_PROP_PURCHASED = (type(RcEventIdDefine) == "table" and RcEventIdDefine.PropPurchased) or 230000
-- [QuitPanel] 玩家退出会话事件（RcEventIdDefine.lua:226-230，@output PlayerState, bIsEscape）
local EV_PLAYER_EXIT_GAME = (type(RcEventIdDefine) == "table" and RcEventIdDefine.PlayerExitGame) or 20003
local BEAN_PROP_KEY = "40_PropPreset_1"
local function beanPropId()
    if type(PropPreset) ~= "table" then return nil end
    return PropPreset[BEAN_PROP_KEY]
end
local SaveConfig = require("EnvLua.Common.Tetris.TetrisSaveConfig")  -- 存档字段唯一真相来源（经济/设置/换皮）
-- [P9] 设置字段复用统一存档表；key 与老存档一致
local SAVE_KEY_LANG = SaveConfig.Keys.Lang
local SAVE_KEY_BGM  = SaveConfig.Keys.BgmVolume
local SAVE_KEY_SFX  = SaveConfig.Keys.SfxVolume
local TetrisBackgroundWidget = require("EnvLua.Server.Tetris.TetrisBackgroundWidget")  -- 正确版：基于出生点装置生成远景背景挂件
local TetrisScene3DUIServer = require("EnvLua.Server.Tetris.TetrisScene3DUIServer")
local SkinApplyServer = require("EnvLua.Server.Tetris.SkinApplyServer")  -- [Skin] 换皮落地（大框/小框/背景/头像框）

-- [自测钩子] 单开验证「第二方 3D Actor」链路：false=关闭（正式）。
-- 用法：改 true → wow-sync.ps1 -Action push → 真机单开进对局，看 [SelfTest2P] 日志 + 第二方盘旁的 hold/next/+XX/特效。
-- ⚠ 双人真机务必保持 false；验证完改回 false 并重新 push。假玩家 key 用负数段避免与真实 key 冲突。
local SELF_TEST_2P = false
local SELF_TEST_FAKE_KEY = -99999

-- 排行榜类型：CustomRank[RankType]，未注入时回退数字（与 TetrisMatch:LeaderboardRankType 一致）
local function rankTypeByName(name)
    if type(CustomRank) ~= "table" then pcall(require, "EnvLua.Core.Define.CommonDefine") end
    if type(CustomRank) == "table" and CustomRank[name] ~= nil then return CustomRank[name] end
    local map = { Rank1 = 1, Rank2 = 2, Rank3 = 3, Rank4 = 4, Rank5 = 5 }
    return map[name] or 1
end
local function rankType(Config)
    return rankTypeByName((Config.Leaderboard and Config.Leaderboard.RankType) or "Rank1")
end
-- 豆数榜使用独立 CustomRank，避免与胜场榜互相覆盖
local function beanRankType(Config)
    return rankTypeByName((Config.Leaderboard and Config.Leaderboard.BeanRankType) or "Rank2")
end

-- 兼容 atan2：部分 Lua 环境（Lua 5.3）已移除 math.atan2，仅保留两参 math.atan。
local function atan2compat(y, x)
    local ok, v = pcall(function() return math.atan2(y, x) end)
    if ok then return v end
    ok, v = pcall(function() return math.atan(y, x) end)
    if ok then return v end
    if x > 0 then return math.atan(y / x) end
    if x < 0 then return math.atan(y / x) + (y >= 0 and math.pi or -math.pi) end
    if y > 0 then return math.pi / 2 end
    if y < 0 then return -math.pi / 2 end
    return 0
end

-- [P7] 读出出生点装置世界位置（米）。用于按「玩家实际站位离哪个出生点近」判定我方/对方。
-- InstanceAPI 为 ServerOnly（Core/LuaHint/InstanceAPI.lua L3），必须服务端读；不可读返回 nil。
local function spawnPointLocM(spawnKey)
    if type(CreativeInstance) ~= "table" or not spawnKey or type(InstanceAPI) ~= "table" then return nil end
    local id = CreativeInstance[spawnKey]
    if id == nil then return nil end
    local ok, loc = pcall(function() return InstanceAPI.GetInstanceLocation(id) end)
    if ok and loc and loc.X ~= nil and loc.Y ~= nil then
        return { X = loc.X, Y = loc.Y, Z = loc.Z or 0 }
    end
    return nil
end

-- [特效] 服务端播消行粒子特效（SceneEffectAPI 全类 ServerOnly，客户端不能调；世界空间粒子一次创建全员可见）。
-- P6 停掉旧 TetrisMatch 后，含 SceneEffectAPI 的 TetrisRenderer 渲染链路整条不再运行，故消行特效消失。
-- 本方法用 P7 已缓存的盘面几何 _boardGeom 按 seat 定位，坐标算法对齐 TetrisRenderer:PlayClearEffectAt。
-- 【重要】seat 语义是纯几何槽位（0=SpawnPointKey 前方盘，1=SpawnPointKey2 前方盘），
-- 不等于「我方/对方」——真人可能出生在任一 seat。调用方须用 _humanSeat/_oppSeat 传入，不能写死 0/1。
-- 【爆炸行特殊】含爆破块的满行【不播普通消行特效】，改用 BlastRowEffectPresetKey（与竖版光束
-- BlastEffectPresetKey 同一个资源 100032，即"横竖一样"），尺寸/位置也走 BlastRow* 那套独立配置；
-- 其余行才播普通 EffectPresetKey(3617487677)。对齐旧 TetrisRenderer:PrePlayClearEffects/PlayClearEffectAt。
-- @param seat number 几何槽位 0 或 1（对应 _boardGeom.o0/o1）
-- @param rows table 被消除的行号列表（1 基，顶行=1）
-- @param blastRows table|nil 本次消行里含爆破块的行号，必须在 doClear() 前用 getFullRows()+getBlastRows() 预检
function ClassicGameState:PlayClearFxForSeat(seat, rows, blastRows)
    if type(rows) ~= "table" or #rows == 0 then return end
    if type(SceneEffectAPI) ~= "table" or not SceneEffectAPI.CreateSceneEffect then return end
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return end
    local g = self._boardGeom
    if not g then
        print("[Fx][Server/GS][WARN] 盘面几何未就绪，跳过消行特效 seat=" .. tostring(seat))
        return
    end
    local o = (seat == 1) and g.o1 or g.o0
    local right = (seat == 1) and g.r1 or g.r0
    if not o or not right then return end

    local cl = C.Clear or {}
    local r = C.Render or {}
    local step = (r.CellSize or 1.0) + (r.CellGap or 0.02)
    local cols = ((C.Board or {}).Cols or 10)
    local w = (cols - 1) * step
    local normalKey = cl.EffectPresetKey or "13_EffectPreset_3617487677"
    local blastKey = cl.BlastRowEffectPresetKey or cl.BlastEffectPresetKey or normalKey
    local normalRef = (type(AssetRef) == "table") and AssetRef[normalKey] or nil
    local blastRef = (type(AssetRef) == "table") and AssetRef[blastKey] or nil
    if not normalRef and not blastRef then
        if not self._fxRefWarned then
            self._fxRefWarned = true
            print("[Fx][Server/GS][WARN] 消行特效资源均未注册 AssetRef[" .. tostring(normalKey) .. "]/[" .. tostring(blastKey) .. "]")
        end
        return
    end
    -- 爆炸行集合：这些行改用 blastKey（横版）+ BlastRow* 配置，绝不播普通 normalKey
    local isBlast = {}
    if type(blastRows) == "table" then
        for _, br in ipairs(blastRows) do isBlast[br] = true end
    end
    local dur = cl.EffectDuration or 1.0
    -- 盘面水平中心（含 right 投影），竖直按行取 o.Z-(row-1)*step
    local cx = o.X + right.X * (w / 2)
    local cy = o.Y + right.Y * (w / 2)
    -- 【爆炸行端点锚点】条特效轴心在条的一端，条长已缩放贴合盘宽 w；要铺满整行，
    -- 必须把端点锚在盘面的一端，而非盘心。实跑确认条朝 +right 铺，故端点锚在 right 负方向端
    -- = origin = cx - right*(w/2)（盘面最左列），条从此处朝右铺满整行。
    local axisX = o.X
    local axisY = o.Y
    local made, blastMade = 0, 0
    for _, row in ipairs(rows) do
        local blast = (isBlast[row] == true)
        local ref = blast and blastRef or normalRef
        if ref then
            local off = (blast and (cl.BlastRowEffectPositionOffset or cl.EffectPositionOffset))
                or cl.EffectPositionOffset or {}
            local baseX, baseY
            if blast then
                -- 爆炸行：以条端点锚点(左端 origin)为基准 + side 微调（side 相对锚点，0=贴左端）
                baseX, baseY = axisX, axisY
            else
                -- 普通行：仍以盘心为基准 + side 微调
                baseX, baseY = cx, cy
            end
            local side = blast and cl.BlastRowEffectSideOffsetM or cl.EffectSideOffsetM
            local pos
            if type(side) == "number" then
                pos = { X = baseX + right.X * side, Y = baseY + right.Y * side,
                    Z = o.Z - (row - 1) * step + (off.Z or 0) }
            else
                -- 旧投影算法：把 Offset 的 X/Y 投影到 right 后平移
                local along = (off.X or 0) * right.X + (off.Y or 0) * right.Y
                pos = { X = baseX + right.X * along, Y = baseY + right.Y * along,
                    Z = o.Z - (row - 1) * step + (off.Z or 0) }
            end
            -- [诊断] 打印每行实际落点：爆炸行应落在盘面左端 origin（条朝右铺满整行）
            print("[Fx][Server/GS] 行特效落点 row=" .. tostring(row) .. " blast=" .. tostring(blast) ..
                " side=" .. tostring(side) .. " base=(" .. tostring(baseX) .. "," .. tostring(baseY) .. ")" ..
                " pos=(" .. tostring(pos.X) .. "," .. tostring(pos.Y) .. "," .. tostring(pos.Z) .. ")")
            local ok, id = pcall(function()
                return SceneEffectAPI.CreateSceneEffect(ref, Game:ConstructFVectorByLuaTable(pos), dur)
            end)
            if ok and id and id ~= 0 then
                -- 【爆炸条朝向】条长轴是资源本地 Y；必须设 yaw=boardYaw 才对齐盘面 right。
                -- 旧版横版特效漏设 rotation（yaw=0），而 seat0 盘面 yaw=180° → 条朝反向铺、锚哪端都反出去。
                if blast then
                    -- 【条长轴=资源本地 Y】竖版光束用 {X=-90,Z=boardYaw} 实跑正确（本地 Y 被立起成竖直）。
                    -- 横版不立起时本地 Y 经 Yaw=θ 后沿 (-sinθ, cosθ)；要贴合盘面 right=(rx,ry) 需 θ=atan2(-rx,ry)。
                    -- 而 boardYaw=atan2(rx,-ry)（forward=(-ry,rx)），二者恰差 180° → 横版必须 Yaw=boardYaw+180，
                    -- 否则条朝 right 反方向铺：锚左端就往左射出盘外（实跑截图书证）。
                    local forward = { X = -right.Y, Y = right.X, Z = 0 }
                    local boardYaw = math.deg(atan2compat(forward.Y, forward.X)) or 0
                    local flip = cl.BlastRowYawFlip180
                    if flip == nil then flip = true end
                    local yaw = boardYaw + (flip and 180 or 0)
                    print("[Fx][Server/GS] 爆炸条朝向 row=" .. tostring(row) ..
                        " right=(" .. tostring(right.X) .. "," .. tostring(right.Y) .. ")" ..
                        " boardYaw=" .. tostring(boardYaw) .. " flip=" .. tostring(flip) ..
                        " yaw=" .. tostring(yaw))
                    pcall(function()
                        if type(FRotator) == "table" and FRotator.MakeFromEuler then
                            SceneEffectAPI.SetSceneEffectRotation(id, FRotator.MakeFromEuler(
                                Game:ConstructFVectorByLuaTable({ X = 0, Y = 0, Z = yaw })))
                        end
                    end)
                end
                local scale = (blast and (cl.BlastRowEffectScale or cl.EffectScale))
                    or cl.EffectScale or { X = 1, Y = 1, Z = 1 }
                pcall(function()
                    SceneEffectAPI.SetSceneEffectScale(id, Game:ConstructFVectorByLuaTable({
                        X = scale.X or 1, Y = scale.Y or 1, Z = scale.Z or 1,
                    }))
                end)
                made = made + 1
                if blast then blastMade = blastMade + 1 end
            end
        end
    end
    print("[Fx][Server/GS] 消行粒子特效 seat=" .. tostring(seat) ..
        " (human=" .. tostring(self._humanSeat) .. "/opp=" .. tostring(self._oppSeat) .. ")" ..
        " 行数=" .. tostring(#rows) .. " 爆炸行=" .. tostring(blastMade) .. " 成功=" .. tostring(made) ..
        " pos0=(" .. tostring(cx) .. "," .. tostring(cy) .. "," .. tostring(o.Z) .. ")")
end

-- [爆破特效] 服务端播爆破竖版光束（SceneEffectAPI 全类 ServerOnly，客户端不能调）。
-- 爆破道具消除整列时 Board:clearLines 会写 pendingBlastFx={ {col,bottom,top}, ... }，
-- 调用方在 doClear() 后 consumeBlastFx() 交给本方法；光束锚在该列盘底、由下往上播放。
-- 旧 TetrisRenderer:PlayBlastEffectAt 随 P6 停掉 TetrisMatch 后不再运行，这里以服务端粒子复刻。
-- 坐标：Domain API 米，直接取 _boardGeom 的 o/right，与 PlayClearFxForSeat 同一套几何。
-- 【重要】seat 是纯几何槽位，调用方必须传 _humanSeat/_oppSeat，不能写死 0/1。
-- @param seat number 几何槽位 0/1（对应 _boardGeom.o0/o1）
-- @param blastFx table 爆破列列表 { {col, bottom, top}, ... }
function ClassicGameState:PlayBlastFxForSeat(seat, blastFx)
    if type(blastFx) ~= "table" or #blastFx == 0 then return end
    if type(SceneEffectAPI) ~= "table" or not SceneEffectAPI.CreateSceneEffect then return end
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return end
    local g = self._boardGeom
    if not g then
        if not self._blastFxGeomWarned then
            self._blastFxGeomWarned = true
            print("[Fx][Server/GS][WARN] 盘面几何未就绪，跳过爆破特效 seat=" .. tostring(seat))
        end
        return
    end
    local o = (seat == 1) and g.o1 or g.o0
    local right = (seat == 1) and g.r1 or g.r0
    if not o or not right then return end

    local cl = C.Clear or {}
    local r = C.Render or {}
    local step = (r.CellSize or 1.0) + (r.CellGap or 0.02)
    local key = cl.BlastEffectPresetKey or cl.EffectPresetKey or "13_EffectPreset_100032"
    local ref = (type(AssetRef) == "table") and AssetRef[key] or nil
    if not ref then
        if not self._blastFxRefWarned then
            self._blastFxRefWarned = true
            print("[Fx][Server/GS][WARN] 爆破特效资源未注册 AssetRef[" .. tostring(key) .. "]")
        end
        return
    end
    local off = cl.BlastEffectOffset or {}
    local erot = cl.BlastEffectRot or { X = -90, Y = 0, Z = 0 }
    local sc = cl.BlastEffectScale or { X = 7, Y = 2.5, Z = 1 }
    local dur = cl.EffectDuration or 0.5
    -- 盘面朝向：right=(fry,-frx) → forward=(-right.Y,right.X)，与 _popupRendererForSeat 一致
    local forward = { X = -right.Y, Y = right.X, Z = 0 }
    local boardYaw = math.deg(atan2compat(forward.Y, forward.X)) or 0
    local made = 0
    for _, bf in ipairs(blastFx) do
        local col = tonumber(bf.col) or 1
        local bottom = tonumber(bf.bottom) or ((C.Board or {}).Rows or 20)
        -- 锚点=该列盘底 cellLocation(bottom,col)，再叠加配置偏移（均为米）
        local pos = {
            X = o.X + right.X * ((col - 1) * step) + (off.X or 0),
            Y = o.Y + right.Y * ((col - 1) * step) + (off.Y or 0),
            Z = o.Z - (bottom - 1) * step + (off.Z or 0),
        }
        local ok, id = pcall(function()
            return SceneEffectAPI.CreateSceneEffect(ref, Game:ConstructFVectorByLuaTable(pos), dur)
        end)
        if ok and id and id ~= 0 then
            -- 竖版光束：Pitch/Roll 由 BlastEffectRot 给出，Yaw 叠 boardYaw 正对玩家
            pcall(function()
                if type(FRotator) == "table" and FRotator.MakeFromEuler then
                    SceneEffectAPI.SetSceneEffectRotation(id, FRotator.MakeFromEuler(
                        Game:ConstructFVectorByLuaTable({
                            X = erot.X or 0, Y = erot.Y or 0, Z = boardYaw + (erot.Z or 0),
                        })))
                end
            end)
            pcall(function()
                SceneEffectAPI.SetSceneEffectScale(id, Game:ConstructFVectorByLuaTable({
                    X = sc.X or 1, Y = sc.Y or 1, Z = sc.Z or 1,
                }))
            end)
            made = made + 1
        end
    end
    print("[Fx][Server/GS] 爆破竖版光束 seat=" .. tostring(seat) ..
        " (human=" .. tostring(self._humanSeat) .. "/opp=" .. tostring(self._oppSeat) .. ")" ..
        " 列数=" .. tostring(#blastFx) .. " 成功=" .. tostring(made) ..
        " yaw=" .. tostring(boardYaw))
end

-- [特效客户端化 2026-11-20] 消行/爆炸特效改由各客户端本地播（CreativeGameAPI.CreateActor 粒子 Actor，
-- 与 GarbageFxClient 同款）。服务端只做权威判定 + 广播事件；SceneEffectAPI 是 ServerOnly 故不再用于表现。
-- 专用广播 P7_ClearFx(fromKey, seat, rows, blastRows, blastFx)——扁平参数，避免嵌套 table 跨端风险。
-- @param fromKey number 消行玩家的 playerKey（AI=0）；客户端据此过滤"自己盘"避免与本地 onClearFx 重复播
-- @param seat number 几何槽位 0/1（调用方传运行时 _humanSeat/_oppSeat，不写死）
-- @param rows table 被消行号
-- @param blastRows table|nil 含爆破块的行号
-- @param blastFx table|nil 竖版光束列数据（扁平列号表，见下方说明）
function ClassicGameState:BroadcastClearFx(fromKey, seat, rows, blastRows, blastFx)
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if okCfg and type(C) == "table" and C.Clear and C.Clear.FxSpawnSide == "Server" then
        -- 回退开关：Server 模式走老 SceneEffectAPI，这里不广播
        return
    end
    -- blastFx 是 { {col,bottom,top}, ... }（含嵌套子表），先拍平成扁平列号表 {col1,col2,...}；
    -- bottom 客户端可从 Board.Rows 推，无需跨端传嵌套表（竖版光束只按 col 定位）。
    local flatCols = nil
    if type(blastFx) == "table" and #blastFx > 0 then
        flatCols = {}
        for _, bf in ipairs(blastFx) do
            if type(bf) == "table" then
                flatCols[#flatCols + 1] = tonumber(bf.col) or 1
            else
                flatCols[#flatCols + 1] = tonumber(bf) or 1
            end
        end
    end
    local okSend, errSend = pcall(function()
        self:CallClientFunctionMulticast("P7_ClearFx", fromKey or 0, seat, rows, blastRows, flatCols)
    end)
    if not okSend then
        print("[Fx][Server/GS][ERR] 广播 P7_ClearFx 失败: " .. tostring(errSend))
    end
    print("[Fx][Server/GS] 广播 P7_ClearFx fromKey=" .. tostring(fromKey) ..
        " seat=" .. tostring(seat) ..
        " rows=" .. tostring(rows and #rows or 0) ..
        " blastRows=" .. tostring(blastRows and #blastRows or 0) ..
        " blastCols=" .. tostring(flatCols and #flatCols or 0))
end

-- [消行飘字] 3D Actor UI（ServerOnly）：复用旧 TetrisScorePopup，按 seat 几何把 +XX / 连击评价
-- 弹在"被消行右侧"。renderer 表只需 TetrisScorePopup 用到的几个字段（origin/right/forward/center/yaw）。
-- @param seat number 几何槽位 0/1；@param rows 消行行号；@param delta 本次得分增量；@param combo 连击数
-- 构造给 TetrisScorePopup 用的兼容 renderer（只含它实际读取的几何字段）
function ClassicGameState:_popupRendererForSeat(seat)
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return nil end
    local g = self._boardGeom
    if not g then return nil end
    local o = (seat == 1) and g.o1 or g.o0
    local right = (seat == 1) and g.r1 or g.r0
    if not o or not right then return nil end
    local r = C.Render or {}
    local step = (r.CellSize or 1.0) + (r.CellGap or 0.02)
    local cols = ((C.Board or {}).Cols or 10)
    local w = (cols - 1) * step
    -- right=(fry,-frx) → forward=(-right.Y, right.X)（对齐 resolveBoardTransform 的 posYaw）
    local forward = { X = -right.Y, Y = right.X, Z = 0 }
    local center = { X = o.X + right.X * (w / 2), Y = o.Y + right.Y * (w / 2), Z = o.Z }
    local yaw = math.deg(atan2compat(forward.Y, forward.X)) or 0
    return {
        origin = o, boardRight = right, boardForward = forward, boardCenter = center,
        boardYaw = yaw, boardIndex = (seat == 1) and 2 or 1,
        rot = nil, hideLoc = { X = o.X, Y = o.Y, Z = o.Z - 50 },
    }, C
end

-- [飘字客户端化 2026-11-29] 广播 P7_PopupFx(fromKey, seat, rows, delta, combo) 给所有客户端。
-- 消行方自己客户端已当帧本地弹，OnPopupFx 内按 fromKey==selfKey 过滤；对方客户端按 seat 选 oppRenderer 弹。
function ClassicGameState:BroadcastPopupFx(fromKey, seat, rows, delta, combo)
    if type(rows) ~= "table" or #rows == 0 then return end
    pcall(function()
        self:CallClientFunctionMulticast("P7_PopupFx", fromKey or 0, seat, rows, delta or 0, combo or 0)
    end)
    print("[Popup][Server/GS] 广播 P7_PopupFx fromKey=" .. tostring(fromKey)
        .. " seat=" .. tostring(seat) .. " rows=" .. tostring(#rows)
        .. " delta=" .. tostring(delta) .. " combo=" .. tostring(combo))
end

function ClassicGameState:PlayScorePopupForSeat(seat, rows, delta, combo)
    -- [2026-11-29] Client 模式：服务端不建 3D Actor，改为广播给各客户端按 seat 本地生成。
    -- fromKey 由调用方传入（真人 key / AI=0），客户端据此过滤"自己盘已本地弹过"的重复。
    if POPUP_SPAWN_SIDE == "Client" then
        self:BroadcastPopupFx(self._popupFromKey or 0, seat, rows, delta, combo)
        return
    end
    if not TetrisScorePopup then return end
    local renderer, C = self:_popupRendererForSeat(seat)
    if not renderer or not C then return end
    local sp = C.ScorePopup or {}
    if sp.Enabled == false then return end
    local gain = tonumber(delta) or 0
    if gain <= 0 then return end
    local ok, res = pcall(function()
        return TetrisScorePopup.Show(self, renderer, rows, gain, combo)
    end)
    if not ok then
        print("[Popup][Server/GS][WARN] 飘字 Show 报错: " .. tostring(res))
        return
    end
    print("[Popup][Server/GS] 飘字 seat=" .. tostring(seat) .. " +" .. tostring(gain) ..
        " combo=" .. tostring(combo) .. " 显示=" .. tostring(res))
end

-- [飘字修复] 客户端消行当帧直接上报行号/得分增量，服务端不再依赖影子盘重放。
-- 影子盘不回放对手发来的垃圾/落石，落石后必然与客户端盘面发散，导致后续消行 delta=0/rows 为空而不弹飘字。
-- 这里按上报方 playerKey 反推几何 seat（与 Auth_Piece/特效同规则），单人 key=0 走 _humanSeat 兜底。
function ClassicGameState:P7_ScorePopup(playerKey, rows, delta, combo)
    local key = tonumber(playerKey) or 0
    if type(rows) ~= "table" or #rows == 0 then return end
    local gain = tonumber(delta) or 0
    if gain <= 0 then return end
    local seat = self:_seatOfKey(key)
    print("[Popup][Server/GS] 客户端上报 key=" .. tostring(key) .. " seat=" .. tostring(seat) ..
        " rows=" .. tostring(#rows) .. " delta=" .. tostring(gain))
    -- [Client 模式] 服务端只负责中转给对方客户端；消行方自己已本地弹（带 fromKey 过滤防双份）
    self._popupFromKey = key
    pcall(function() self:PlayScorePopupForSeat(seat, rows, gain, combo) end)
    self._popupFromKey = nil
end

-- [Actor版特效辅助] 米 -> 厘米 FVector（Class API K2_TeleportTo 用厘米）
local function fxCmVec(loc)
    return Game:ConstructFVectorByLuaTable({
        X = (loc.X or 0) * 100, Y = (loc.Y or 0) * 100, Z = (loc.Z or 0) * 100,
    })
end

-- [Actor版特效辅助] yaw(度) -> FRotator，沿用项目 MakeFromEuler(Z=yaw) 约定；失败返回 nil。
local function fxRotYaw(yawDeg)
    local ok, rot = pcall(function()
        if type(FRotator) == "table" and FRotator.MakeFromEuler then
            return FRotator.MakeFromEuler(Game:ConstructFVectorByLuaTable({ X = 0, Y = 0, Z = yawDeg or 0 }))
        end
        return nil
    end)
    if ok and rot then return rot end
    return nil
end

-- [Actor版特效] 扔垃圾拖尾（EffectActor_Throw）：
-- 服务端 CreateActor → 该 Actor 的粒子组件 effect_throw_1 已设 AutoActivate，生成即播；
-- 逐帧 K2_TeleportTo 传送 Actor 本体实现连续飞行（服务端创建会复制到客户端，全员可见）；
-- 终点停住，Duration 后 DestroyActor。任一关键 API 不可用则 return false 让调用方回退旧粒子。
local function playGarbageFxActor(self, actorRef, gc, fromPos, targetPos, fromSeat, targetSeat, rows)
    if not actorRef then return false end
    if type(CreativeGameAPI) ~= "table" or not CreativeGameAPI.CreateActor
        or not CreativeGameAPI.DestroyActor then return false end

    local aScale = gc.ActorScale or { X = 1, Y = 1, Z = 1 }
    local scaleVec = Game:ConstructFVectorByLuaTable({
        X = aScale.X or 1, Y = aScale.Y or 1, Z = aScale.Z or 1,
    })
    local bias = (type(gc.ActorRotationBiasDeg) == "number") and gc.ActorRotationBiasDeg or 0
    local spawnRot = fxRotYaw(bias) or fxRotYaw(0)   -- 编辑器已定朝向，默认零旋转+可调 bias
    local okA, actor = pcall(function()
        return CreativeGameAPI.CreateActor(actorRef, Game:ConstructFVectorByLuaTable(fromPos), spawnRot, scaleVec, nil)
    end)
    if not okA or not actor then
        if not self._gfxActorFailWarned then
            self._gfxActorFailWarned = true
            print("[Fx][Server/GS][WARN] 垃圾特效 Actor CreateActor 失败，回退 SceneEffect: " .. tostring(actor))
        end
        return false
    end

    -- K2_TeleportTo 的 DestRotation 不能为 nil：优先取 Actor 自身真实旋转。
    local moveRot = spawnRot
    local okR, realRot = pcall(function()
        if type(actor.K2_GetActorRotation) == "function" then return actor:K2_GetActorRotation() end
        return nil
    end)
    if okR and realRot then moveRot = realRot end

    local travel = (type(gc.TravelDuration) == "number") and gc.TravelDuration or 0.6
    local dur = (type(gc.Duration) == "number") and gc.Duration or 1.0
    local step = (type(gc.TravelStep) == "number" and gc.TravelStep > 0) and gc.TravelStep or 0.03
    if dur < travel then dur = travel end
    local destroyed = false
    local function destroyFx()
        if destroyed then return end
        destroyed = true
        pcall(function() CreativeGameAPI.DestroyActor(actor) end)
    end

    if targetPos and travel > 0 and moveRot then
        local elapsed = 0
        local function move()
            if destroyed then return end
            elapsed = elapsed + step
            local t = elapsed / travel
            if t > 1 then t = 1 end
            local p = {
                X = fromPos.X + (targetPos.X - fromPos.X) * t,
                Y = fromPos.Y + (targetPos.Y - fromPos.Y) * t,
                Z = fromPos.Z + (targetPos.Z - fromPos.Z) * t,
            }
            pcall(function() actor:K2_TeleportTo(fxCmVec(p), moveRot) end)
            if t < 1 then self:AddTimerOnce(step, move) end
        end
        self:AddTimerOnce(step, move)
    end
    self:AddTimerOnce(dur, destroyFx)
    print("[Fx][Server/GS] 扔垃圾 Actor 特效已生成 fromSeat=" .. tostring(fromSeat) ..
        " → targetSeat=" .. tostring(targetSeat) .. " 行数=" .. tostring(#(rows or {}))
        .. " travel=" .. tostring(travel) .. " dur=" .. tostring(dur) .. " moveRot=" .. tostring(moveRot ~= nil))
    return true
end

-- [特效] 扔垃圾拖尾特效：起点=fromSeat 盘最左列/消行中行，终点=对手盘心。
-- 默认走 Actor 版（EffectActor_Throw，粒子 AutoActivate 自动播 + 连续飞行）；
-- 回退走旧 SceneEffect 两段式（起点粒子 + 延迟在目标盘播到达粒子）。
-- @param fromSeat number 投掷方几何槽位 0/1
-- @param rows table|nil 本次消行行号（决定起点竖直位置，nil 取盘中行）
function ClassicGameState:PlayGarbageFx(fromSeat, rows)
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return end
    local gc = C.GarbageEffect or {}
    if gc.Enabled == false then return end
    -- [客户端模式] SpawnSide="Client"：拖尾由各客户端 GarbageFxClient 本地生成，服务端完全不播，避免双份叠加。
    if gc.SpawnSide == "Client" then return end
    local g = self._boardGeom
    if not g then
        if not self._gfxGeomWarned then
            self._gfxGeomWarned = true
            print("[Fx][Server/GS] 垃圾特效跳过：盘面几何未就绪")
        end
        return
    end

    local targetSeat = (fromSeat == 1) and 0 or 1
    local o = (fromSeat == 1) and g.o1 or g.o0
    local right = (fromSeat == 1) and g.r1 or g.r0
    local to = (targetSeat == 1) and g.o1 or g.o0
    local toRight = (targetSeat == 1) and g.r1 or g.r0
    if not o or not right or not to or not toRight then return end

    local r = C.Render or {}
    local step = (r.CellSize or 1.0) + (r.CellGap or 0.02)
    local cols = ((C.Board or {}).Cols or 10)
    local halfW = (cols - 1) * step / 2
    local side = -(halfW + (type(gc.SideOffsetM) == "number" and gc.SideOffsetM or 0))
    local D = (type(gc.DistanceFrontM) == "number") and gc.DistanceFrontM or 0
    local hgt = (type(gc.HeightOffsetM) == "number") and gc.HeightOffsetM or 0

    local minRow, maxRow
    for _, row in ipairs(rows or {}) do
        local n = tonumber(row)
        if n then minRow = math.min(n, minRow or n); maxRow = math.max(n, maxRow or n) end
    end
    local midRow = minRow and ((minRow + maxRow) / 2) or (((C.Board or {}).Rows or 20) / 2)
    -- 起点：盘心沿 -right 到最左列，再沿 forward 前置 D（近似用 right 方向叠加）
    local fromPos = {
        X = o.X + right.X * (side + D),
        Y = o.Y + right.Y * (side + D),
        Z = o.Z - (midRow - 1) * step + hgt,
    }
    -- 终点：目标盘心
    local targetPos = {
        X = to.X + toRight.X * halfW,
        Y = to.Y + toRight.Y * halfW,
        Z = to.Z + (type(gc.TargetHeightOffsetM) == "number" and gc.TargetHeightOffsetM or 0),
    }

    -- === 主路径：EffectActor（AutoActivate 粒子 + 连续飞行）===
    if gc.UseActorEffect ~= false then
        local actorKey = gc.ActorPresetKey or "46_ActorPreset_778521937"
        local actorRef = (type(AssetRef) == "table" and AssetRef[actorKey]) or nil
        if actorRef then
            if playGarbageFxActor(self, actorRef, gc, fromPos, targetPos, fromSeat, targetSeat, rows) then
                return
            end
        elseif not self._gfxActorRefWarned then
            self._gfxActorRefWarned = true
            print("[Fx][Server/GS][WARN] 垃圾特效 Actor 资源未注册 AssetRef[" .. tostring(actorKey) .. "]，回退 SceneEffect")
        end
    end

    -- === 回退路径：旧 SceneEffect 两段式 ===
    if type(SceneEffectAPI) ~= "table" or not SceneEffectAPI.CreateSceneEffect then return end
    local key = gc.PresetKey or "13_EffectPreset_1193030723"
    local ref = (type(AssetRef) == "table" and AssetRef[key]) or nil
    if not ref then
        if not self._gfxRefWarned then
            self._gfxRefWarned = true
            print("[Fx][Server/GS][WARN] 垃圾特效 SceneEffect 资源未注册 AssetRef[" .. tostring(key) .. "]")
        end
        return
    end
    local scale = gc.Scale or { X = 3, Y = 3, Z = 3 }
    local travel = (type(gc.TravelDuration) == "number") and gc.TravelDuration or 0.6
    local dur = (type(gc.Duration) == "number") and gc.Duration or 1.0
    local function spawnAt(pos)
        local ok, id = pcall(function()
            return SceneEffectAPI.CreateSceneEffect(ref, Game:ConstructFVectorByLuaTable(pos), dur)
        end)
        if ok and id and id ~= 0 then
            pcall(function()
                SceneEffectAPI.SetSceneEffectScale(id, Game:ConstructFVectorByLuaTable({
                    X = scale.X or 1, Y = scale.Y or 1, Z = scale.Z or 1,
                }))
            end)
        end
    end
    pcall(function() spawnAt(fromPos) end)
    self:AddTimerOnce(travel, function() pcall(function() spawnAt(targetPos) end) end)
    print("[Fx][Server/GS] 扔垃圾拖尾(SceneEffect回退) fromSeat=" .. tostring(fromSeat) ..
        " → targetSeat=" .. tostring(targetSeat) .. " 行数=" .. tostring(#(rows or {})))
end

-- [P7] 按出生点装置算盘面基底（origin=左上角、right=横向单位向量，单位米）。
-- 移植自旧 TetrisRenderer:ResolveOrigin 的 settle（L149-180），只保留客户端 ClientRenderer 需要的 origin/right。
-- InstanceAPI 为 ServerOnly，必须服务端算；装置未就绪/不可读时返回 nil，由调用方重试。
local function resolveBoardTransform(spawnKey)
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return nil end
    local so = C.SceneObjects or {}
    local key = spawnKey or so.SpawnPointKey
    if type(CreativeInstance) ~= "table" or not key then return nil end
    local id = CreativeInstance[key]
    if id == nil or type(InstanceAPI) ~= "table" then return nil end

    local okL, loc = pcall(function() return InstanceAPI.GetInstanceLocation(id) end)
    if not okL or not loc or loc.X == nil then return nil end

    local R = C.Render or {}
    local step = (R.CellSize or 1.0) + (R.CellGap or 0.02)
    local w = (((C.Board or {}).Cols or 10) - 1) * step
    local h = (((C.Board or {}).Rows or 20) - 1) * step
    local lift = (type(C.BoardHeightOffsetM) == "number") and C.BoardHeightOffsetM or 1.3
    local dist = (type(C.BoardForwardDistM) == "number") and C.BoardForwardDistM or 8
    local offDeg = (type(C.BoardYawOffsetDeg) == "number") and C.BoardYawOffsetDeg or 0
    local side = (type(C.BoardSideOffsetM) == "number") and C.BoardSideOffsetM or 0
    local flipAxis = (C.BoardFlipAxis180 == true)

    -- 装置朝向：实测 +Yaw 指向装置背面，基准补 180°（与旧 ResolveOrigin 一致）。
    local fx, fy = 0, 1
    local okR, rot = pcall(function() return InstanceAPI.GetInstanceRotation(id) end)
    if okR and rot and rot.Yaw then
        local yr = math.rad((rot.Yaw or 0) + 180)
        if rot.Pitch then
            local pr = math.rad(rot.Pitch or 0)
            fx, fy = math.cos(pr) * math.cos(yr), math.cos(pr) * math.sin(yr)
        else
            fx, fy = math.cos(yr), math.sin(yr)
        end
    end
    local len = math.sqrt(fx * fx + fy * fy)
    if len < 1e-6 then fx, fy = 0, 1 else fx, fy = fx / len, fy / len end

    local posYaw = atan2compat(fy, fx) + offDeg * math.pi / 180
    local frameYaw = posYaw + (flipAxis and math.pi or 0)
    local frx, fry = math.cos(frameYaw), math.sin(frameYaw)
    local right = { X = fry, Y = -frx, Z = 0 }
    local ffx, ffy = math.cos(posYaw), math.sin(posYaw)
    local cx = loc.X + ffx * dist + right.X * side
    local cy = loc.Y + ffy * dist + right.Y * side
    local cz = loc.Z + lift + h / 2
    local origin = { X = cx - right.X * (w / 2), Y = cy - right.Y * (w / 2), Z = cz + h / 2 }
    return origin, right
end

--- Callback after Actor BeginPlay.
-- 延迟广播，确保客户端 GameState 已就绪并能收到同名方法调用。
function ClassicGameState:OnReceiveBeginPlay()
    print("[P0][Server/GS] OnReceiveBeginPlay 触发")

    -- [DualAI] 双 AI 分拆状态（与 _takeover 互斥）：拒绝开始/押注超时/技能超时时启用。
    self._dualAI = nil
    self._dualAIGen = 0
    self._dualAIDrivers = {}
    self._dualAIBetTimer = nil
    self._dualAISkillTimer = nil
    self._dualAIBetFirstKey = nil
    self._dualAISkillFirstKey = nil

    -- 1) 注册 C→S 白名单方法（后续客户端可 CallServerFunction("P0_OnClientPing")）
    local okReg, errReg = pcall(function()
        self:RegisterServerFunction("P0_OnClientPing")
        self:RegisterServerFunction("P2_OnSnapshotAck")  -- [P2] 快照回执白名单
        self:RegisterServerFunction("P5_ReportResult")       -- [P5] 结算上报
        self:RegisterServerFunction("P5_RequestLeaderboard") -- [P5] 排行榜请求
        self:RegisterServerFunction("P5_RequestAI")          -- [P5-5b] 单人请求启动 AI
        self:RegisterServerFunction("P5_ReportFrame")        -- [P5-5b] 双人对手盘帧中转
        self:RegisterServerFunction("P7_HideMasks")          -- [P7] 选完技能后隐藏 Mask 场景对象（ServerOnly）
        self:RegisterServerFunction("P7_RequestPlayerInfo")  -- [P7] 请求玩家名字+头像序号（服务端分配）
        self:RegisterServerFunction("P7_RequestBoardTransform") -- [P7] 请求盘面基底（出生点几何，ServerOnly 计算）
        self:RegisterServerFunction("P7_LockBoardSeats")   -- [P7] 关闭空闲界面时锁定玩家↔seat 映射（站位此刻可靠）
        self:RegisterServerFunction("Auth_Piece")            -- [P8] 客户端上报每块(type,rot,x,y)，服务端重放权威分数
        self:RegisterServerFunction("Auth_TopOut")           -- [P8] 客户端显式上报顶出，服务端据此权威判 over
        self:RegisterServerFunction("P7_ScorePopup")         -- [飘字] 客户端消行当帧上报 rows/delta，服务端按 key→seat 弹飘字
        self:RegisterServerFunction("P7_ReportBigFrame")     -- [BigFrame3D] 客户端上报 hold/next/backlight，服务端灌 3D 大框
        self:RegisterServerFunction("P7_PlayerReady")        -- [P7] 双方就绪：客户端选完技能上报，服务端仲裁后广播 AllReady
        self:RegisterServerFunction("P7_ReportBet")         -- [押注] 真人对战双方押注上报，服务端仲裁后广播 BetDone
        self:RegisterServerFunction("P5_VersusEvent")        -- [对战] 技能/垃圾/减益跨端事件中转
        self:RegisterServerFunction("P9_SaveSettings")       -- [P9] 保存语言/音量到存档
        self:RegisterServerFunction("P9_RequestSettings")    -- [P9] 开局读取语言/音量存档
        self:RegisterServerFunction("P10_QueryEco")          -- [Eco] 拉取经济全量快照
        self:RegisterServerFunction("P10_SignIn")            -- [Eco] 七日签到
        self:RegisterServerFunction("P10_ClaimAchievement")  -- [Eco] 领取成就奖励
        self:RegisterServerFunction("P10_ClaimLevel")        -- [Eco] 领取等级奖励
        self:RegisterServerFunction("P10_UnlockByBeans")     -- [Eco] 欢乐豆直解锁皮肤
        self:RegisterServerFunction("P10_SaveSkin")          -- [Skin] 换皮字段批量落盘（不校验/不广播）
        self:RegisterServerFunction("P5_ReportMatchStats")   -- [Eco] 最终结算上报本场统计（无技能胜/四消）
        self:RegisterServerFunction("P7_RequestModeInfo")    -- [P7] 模式信息请求（单人/双人，UI 分流用）
        self:RegisterServerFunction("P7_RequestPieceQueue")  -- [PieceQueue] 客户端漏收队列时请求补发
        self:RegisterServerFunction("P11_OpenBeanShop")      -- [Shop] 开始界面入口：服务端打开官方购买弹窗
        self:RegisterServerFunction("P12_StartScreenClicked") -- [StartUI] 点开始界面按钮上报，服务端广播给其他客户端
        self:RegisterServerFunction("P12_StartRejected")      -- [DualAI] 对方点开始时拒绝 → 分拆为各自单人人机
        self:RegisterServerFunction("P7_DualAIBet")           -- [DualAI] 分拆后各自的押注额上报
        self:RegisterServerFunction("P7_DualAIReady")         -- [DualAI] 分拆后各自的技能就绪上报
    end)
    print("[P0][Server/GS] RegisterServerFunction = " .. tostring(okReg) .. " " .. tostring(errReg))

    -- [Shop] 购买成功事件在服务端监听：@listen PlayerState=nil，@output PlayerState, PropID。
    -- 开始界面购买可能早于 OnRoundStart，故在 BeginPlay 注册；AddVPEvent 由 Release 自动清理。
    if not self._shopPurchaseRegistered then
        self._shopPurchaseRegistered = true
        local okEv, errEv = pcall(function()
            self:AddVPEvent(EV_PROP_PURCHASED, self._onPropPurchased, self, nil)
        end)
        print("[Shop][Server/GS] PropPurchased 监听注册 event=" .. tostring(EV_PROP_PURCHASED) ..
            " ok=" .. tostring(okEv) .. (okEv and "" or (" err=" .. tostring(errEv))))
    end

    -- 2) 正确版远景背景挂件：加载期（BeginPlay）即基于出生点装置生成（与 TetrisMatch:Init 同流程）。
    self:_initBackgroundWidgets()

    -- 3) [P7 模式分流] 尽早广播单人/双人：只依赖真人数，不等出生点几何。
    -- 客户端点「开始」时据此决定是否显示 AI 难度面板；晚进入/丢包由客户端 P7_RequestModeInfo 兜底。
    self:AddTimerOnce(0.8, function()
        self:BroadcastModeInfo()
    end)

    -- 4) 延迟下发盘面基底（客户端据此建双盘；装置晚注入时内部重试）。
    -- 【时序修正】此处不再自动 StartAI：旧版开局 2s 就无条件拉起 AI，玩家还在开始界面未进战斗，
    -- AI 独自跑完整局并触发消行特效/快照刷屏。AI 现在只由客户端真正进入 Battle 后
    -- 经 P5_RequestAI 触发（单人分支，见 TetrisClientBattle:Start），未进战斗则 AI 不启动。
    -- 同时移除 P0/P2 早期验证性广播（ping/假快照），它们只是调试残留、开局刷日志。
    self:AddTimerOnce(2.0, function()
        self:BroadcastBoardTransform()
    end)

    -- 5) [QuitPanel] 监听玩家退出会话：@listen PlayerState=nil（全部玩家），@output PlayerState, bIsEscape。
    -- 服务端权威捕获后退给所有客户端，由仍在场的一端弹最高层提示面板；AddVPEvent 由 Release 自动清理。
    if not self._playerExitRegistered then
        self._playerExitRegistered = true
        local okEv, errEv = pcall(function()
            self:AddVPEvent(EV_PLAYER_EXIT_GAME, function(quitterPs, bIsEscape)
                self:_onPlayerExitGame(quitterPs, bIsEscape)
            end)
        end)
        print("[QuitPanel][Server/GS] PlayerExitGame 监听注册 event=" .. tostring(EV_PLAYER_EXIT_GAME) ..
            " ok=" .. tostring(okEv) .. (okEv and "" or (" err=" .. tostring(errEv))))
    end
end

-- [AI接管] 生命周期统一状态：真人对战中的任意时刻（开始界面/押注/技能/加载/对局）对手退出，
-- 都进入同一接管态；仅启动时机不同——对局中立刻启动（有快照续盘），开局阶段延迟到全员就绪后启动。
-- 判定参与者： occupies seat 或事件时刻仍有>=2人（退出者 PlayerState 可能滞留，故两者取或）。
function ClassicGameState:_takeoverActive()
    return self._takeover and self._takeover.active == true
end

function ClassicGameState:_dualAIActive()
    return self._dualAI and self._dualAI.active == true
end

-- [Bot 多样性] 生成每局不同的 AI 随机种子：os.time + 本地单调计数 + salt。
-- 每次启动 AI 都 increment，保证同一场 BO3 的不同回合、以及不同场次都不同；seed 会打进 driver 日志便于复现。
function ClassicGameState:_makeAISeed(salt)
    self._aiSeedCounter = (self._aiSeedCounter or 0) + 1
    local t = 0
    pcall(function() t = os.time() or 0 end)
    local n = math.floor(tonumber(salt) or 0) % 100000
    return (math.floor(t) % 1000000) * 1000 + (self._aiSeedCounter % 1000) * 100 + (n % 100)
end

-- [DualAI] 三类触发统一入口：彻底解除本场两名真人的配对，之后各自独立单人人机 BO3。
-- 跨端 table 会被沙箱 wrapper 化，key/bet 一律用字符串下发，客户端自行拆成本地 table。
function ClassicGameState:_enterDualAISplit(reason, firstKey, firstBet)
    if self:_dualAIActive() or self:_takeoverActive() then
        print("[DualAI][Server/GS] 已处于接管/分拆态，忽略重复触发 reason=" .. tostring(reason))
        return
    end
    local keys, seen = {}, {}
    local function addKey(k)
        k = tonumber(k) or 0
        if k > 0 and not seen[k] then seen[k] = true; keys[#keys + 1] = k end
    end
    if self._seatKeys then addKey(self._seatKeys[0]); addKey(self._seatKeys[1]) end
    for k in pairs(self._startClickedKeys or {}) do addKey(k) end
    for k in pairs(self._betKeys or {}) do addKey(k) end
    for k in pairs(self._readyKeys or {}) do addKey(k) end
    addKey(firstKey)
    if #keys > 2 then
        local trimmed = {}
        for i = 1, 2 do trimmed[i] = keys[i] end
        keys = trimmed
    end
    if #keys == 0 then
        print("[DualAI][Server/GS][WARN] 找不到可拆分的真人 key，忽略触发 reason=" .. tostring(reason))
        return
    end

    local betByKey = {}
    for k, v in pairs(self._betKeys or {}) do betByKey[tonumber(k) or 0] = tonumber(v) or 0 end
    if firstKey and tonumber(firstKey) > 0 then
        betByKey[tonumber(firstKey)] = tonumber(firstBet) or 0
    end
    for _, k in ipairs(keys) do
        if betByKey[k] == nil then betByKey[k] = 0 end
    end

    if self._dualAIBetTimer then pcall(function() self:RemoveTimer(self._dualAIBetTimer) end); self._dualAIBetTimer = nil end
    if self._dualAISkillTimer then pcall(function() self:RemoveTimer(self._dualAISkillTimer) end); self._dualAISkillTimer = nil end
    self._dualAIBetFirstKey = nil
    self._dualAISkillFirstKey = nil

    self._dualAIGen = (self._dualAIGen or 0) + 1
    self._dualAI = {
        active = true, gen = self._dualAIGen, reason = reason,
        keys = keys, betByKey = betByKey,
        skillByKey = self._dualAISkillByKey or {},
        wins = {}, settled = {},
    }
    -- 清掉 PVP 等待态；betByKey 已快照进 _dualAI，双方不再互相等待。
    self._betKeys = {}
    self._readyKeys = {}

    local keyParts, betParts = {}, {}
    for _, k in ipairs(keys) do
        keyParts[#keyParts + 1] = tostring(k)
        betParts[#betParts + 1] = tostring(k) .. ":" .. tostring(betByKey[k] or 0)
    end
    local keysStr = table.concat(keyParts, ",")
    local betsStr = table.concat(betParts, ";")
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P7_DualAISplit", self._dualAIGen, tostring(reason),
            keysStr, betsStr, tonumber(firstKey) or 0)
    end)
    print("[DualAI][Server/GS] 分拆 gen=" .. tostring(self._dualAIGen) ..
        " reason=" .. tostring(reason) .. " keys=" .. keysStr .. " bets=" .. betsStr ..
        " 广播ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    self:BroadcastModeInfo(true)
end

-- [DualAI] B 点「拒绝」时上报：只解除配对，不立刻开打；双方之后各自走自己的单人流程。
function ClassicGameState:P12_StartRejected(playerKey, gen)
    local key = tonumber(playerKey) or 0
    print("[DualAI][Server/GS] P12_StartRejected key=" .. tostring(key) .. " gen=" .. tostring(gen))
    if key <= 0 then return end
    if self:_dualAIActive() or self:_takeoverActive() then return end
    self:_enterDualAISplit("start_reject", key, 0)
end

function ClassicGameState:_isMatchParticipant(quitterKey)
    local key = tonumber(quitterKey) or 0
    if key <= 0 then
        print("[AITakeover][Server/GS] 参与者判定=false key=0（退出事件未给出有效 playerKey）")
        return false
    end
    local seatHit = false
    local sk = self._seatKeys
    if sk and ((sk[0] ~= 0 and sk[0] == key) or (sk[1] ~= 0 and sk[1] == key)) then
        seatHit = true
    end
    local count = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then count = ps:Num() end
    end)
    -- 早期（开始界面/押注界面）seat 未锁、退出者 PS 可能已从人数统计里消失：
    -- 不能只信当前人数与 _modeInfo 缓存；「本场见过两人」和「点过开始」都要能证明是对战参与者。
    local modeVersus = (self._modeInfo and self._modeInfo.isVersus) == true
    local startClicked = (self._startClickedKeys and self._startClickedKeys[key]) == true
    local everVersus = self._everVersus == true
    local hasBet = self._betKeys ~= nil and next(self._betKeys) ~= nil
    local hasReady = self._readyKeys ~= nil and next(self._readyKeys) ~= nil
    local hasQueue = self._pieceQueue ~= nil
    local hit = seatHit or count >= 2 or modeVersus or startClicked
        or (everVersus and not self._sessionSettled) or hasBet or hasReady or hasQueue
    print("[AITakeover][Server/GS] 参与者判定=" .. tostring(hit) ..
        " key=" .. tostring(key) .. " seat=" .. tostring(seatHit) ..
        " 人数=" .. tostring(count) .. " modeVersus=" .. tostring(modeVersus) ..
        " startClicked=" .. tostring(startClicked) .. " everVersus=" .. tostring(everVersus) ..
        " settled=" .. tostring(self._sessionSettled == true) ..
        " bet=" .. tostring(hasBet) .. " ready=" .. tostring(hasReady) ..
        " queue=" .. tostring(hasQueue))
    return hit
end

-- [AI接管] 真正拉起服务端 AI driver。有 seed 快照=对局中续盘；无快照=开局阶段新盘。
function ClassicGameState:_spawnTakeoverDriver()
    if not self:_takeoverActive() then return end
    if self._p3Driver and self._p3Driver.running then
        print("[AITakeover][Server/GS] 接管 driver 已在运行，跳过重复启动")
        return
    end
    local t = self._takeover
    local snap = self._lastSnapByKey and self._lastSnapByKey[t.quitterKey] or nil
    local q = tonumber(self._aiQuality) or 0.5
    local diffKey = self._aiLevelKey or "Easy"
    local aiFallInterval = (TetrisConfig.GetAIFallInterval and TetrisConfig.GetAIFallInterval(diffKey)) or nil
    local okDrv, drvOrErr = pcall(function()
        local Driver = require("EnvLua.Server.Tetris.TetrisAIDriver")
        if self._p3Driver then
            pcall(function() self._p3Driver:Stop() end)
            self._p3Driver = nil
        end
        local aiSeed = self:_makeAISeed(t.quitterKey)
        self._p3Driver = Driver:new(self, {
            quality = q, tag = "AI-TAKEOVER", interval = 0.1, snapshotEvery = 1,
            aiSeed = aiSeed,
            skillKey = nil, pieceQueue = self._pieceQueue,
            seedSnapshot = snap, gravityInterval = aiFallInterval,
            initialLayout = nil,   -- 接管盘由 seed 决定；无 seed 即空盘
        })
        self._p3Driver:Start()
    end)
    print("[AITakeover][Server/GS] 启动接管AI ok=" .. tostring(okDrv) ..
        " quality=" .. tostring(q) .. " 快照=" .. tostring(snap ~= nil) ..
        (okDrv and "" or (" err=" .. tostring(drvOrErr))))
end

-- [DualAI] 为指定真人启动自己的 AI 对手：难度/技能/速度都按该真人自身的押注与选择。
function ClassicGameState:_spawnDualAIDriver(targetKey)
    if not self:_dualAIActive() then return end
    local d = self._dualAI
    local key = tonumber(targetKey) or 0
    if key <= 0 then return end
    self._dualAIDrivers = self._dualAIDrivers or {}
    if self._dualAIDrivers[key] and self._dualAIDrivers[key].running then
        print("[DualAI][Server/GS] Driver 已运行，跳过 key=" .. tostring(key))
        return
    end
    local bet = tonumber(d.betByKey and d.betByKey[key]) or 0
    local diffKey = "Easy"
    local q = 0.8
    local aiFallInterval = nil
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if okCfg and C and C.DualAI then
        diffKey = C.DualAI.DifficultyByBet and C.DualAI.DifficultyByBet[bet] or C.DualAI.DefaultDifficulty or "Easy"
    end
    if okCfg and C and C.AI and C.AI.DifficultyLevels and C.AI.DifficultyLevels[diffKey] then
        q = tonumber(C.AI.DifficultyLevels[diffKey].Quality) or 0.8
    end
    if okCfg and C and C.GetAIFallInterval then aiFallInterval = C.GetAIFallInterval(diffKey) end
    local skillKey = (d.skillByKey and d.skillByKey[key]) or nil
    local okDrv, drvOrErr = pcall(function()
        local Driver = require("EnvLua.Server.Tetris.TetrisAIDriver")
        local old = self._dualAIDrivers[key]
        if old then pcall(function() old:Stop() end) end
        local aiSeed = self:_makeAISeed(key)
        self._dualAIDrivers[key] = Driver:new(self, {
            quality = q, tag = "AI-DUAL-" .. tostring(key), interval = 0.1, snapshotEvery = 1,
            aiSeed = aiSeed,
            skillKey = skillKey, pieceQueue = self._pieceQueue, seedSnapshot = nil,
            gravityInterval = aiFallInterval, initialLayout = nil, targetKey = key,
        })
        self._dualAIDrivers[key]:Start()
        -- [DualAI 开局兜底] 补注 driver 创建前真人已扔出的攻击（开局 3s 窗口）。
        local pending = self._dualAIPendingAttack and self._dualAIPendingAttack[key]
        if pending then
            local b = self._dualAIDrivers[key].board
            if b then
                if (pending.garbage or 0) > 0 then pcall(function() b:addGarbage(pending.garbage) end) end
                if (pending.noRotate or 0) > 0 then b.noRotateNext = (b.noRotateNext or 0) + pending.noRotate end
                if pending.swap then b.swapRequested = true; b.pendingSwapNext = true end
                if (pending.rockfall or 0) > 0 and type(b.queueRockfall) == "function" then
                    pcall(function() b:queueRockfall(pending.rockfall) end)
                end
                print("[DualAI][Server/GS] 补注开局暂存攻击 key=" .. tostring(key) ..
                    " garbage=" .. tostring(pending.garbage or 0))
            end
            self._dualAIPendingAttack[key] = nil
        end
    end)
    print("[DualAI][Server/GS] 启动 Driver key=" .. tostring(key) .. " bet=" .. tostring(bet) ..
        " 难度=" .. tostring(diffKey) .. " quality=" .. tostring(q) .. " skill=" .. tostring(skillKey) ..
        " ok=" .. tostring(okDrv) .. (okDrv and "" or (" err=" .. tostring(drvOrErr))))
end

-- [AI接管] 进入接管态：记录退出方，静默广播 P7_AITakeover（不弹退出提示）。
-- 对局中（有快照）立即启动 AI；开局阶段等 AllReady 后再启动，避免 AI 独自跑完/顶出。
function ClassicGameState:_startAITakeover(quitterKey, quitterSeat)
    if self:_takeoverActive() then
        print("[AITakeover][Server/GS] 已有接管，忽略重复退出 key=" .. tostring(quitterKey))
        return
    end
    local snap = self._lastSnapByKey and self._lastSnapByKey[quitterKey] or nil
    self._takeoverGen = (self._takeoverGen or 0) + 1
    self._takeover = {
        active = true, quitterKey = quitterKey, seat = quitterSeat,
        gen = self._takeoverGen, snapReady = (snap ~= nil),
    }
    -- [回归修复] 开局/押注阶段退出可能残留上一局的 ready 记账，
    -- 不清会让在场玩家的 P7_PlayerReady 被判「重复」→ 本局永不广播 AllReady → 客户端卡 loading。
    -- 注意不动 _allReadyBroadcast：它是「loading 阶段退出」分支的判据。
    self._readyKeys = {}
    print("[AITakeover][Server/GS] 静默接管 key=" .. tostring(quitterKey) ..
        " seat=" .. tostring(quitterSeat) .. " 快照=" .. tostring(snap ~= nil) ..
        " gen=" .. tostring(self._takeoverGen))
    -- 立即刷新模式为单人：开局阶段退出后，在场玩家点开始应走单人 AI 流程
    self:BroadcastModeInfo(true)
    if self._sessionSettled then
        -- 结算阶段退出：本局已结束，不再起 AI（否则 AI 在结算/大厅空跑）
        print("[AITakeover][Server/GS] 结算阶段退出 → 不再启动 AI")
    elseif snap then
        self:_spawnTakeoverDriver()   -- 对局中：续盘接管
    elseif self._allReadyBroadcast then
        -- loading 阶段退出：AllReady 已广播过、没有下一次触发点，延后 3s 与开战对齐
        local gsRef = self
        self:AddTimerOnce(3.0, function() gsRef:_spawnTakeoverDriver() end)
        print("[AITakeover][Server/GS] loading 阶段退出 → 3s 后启动接管AI")
    else
        print("[AITakeover][Server/GS] 开局阶段退出（无快照）→ AI 延迟到 AllReady 后启动")
    end
    local okB, errB = pcall(function()
        self:CallClientFunctionMulticast("P7_AITakeover", quitterKey, quitterSeat or 0, self._takeoverGen)
    end)
    print("[AITakeover][Server/GS] 广播 P7_AITakeover ok=" .. tostring(okB) ..
        (okB and "" or (" err=" .. tostring(errB))))
end

-- [QuitPanel] 对方退出：对战参与者一律静默 AI 接管（任意时刻），非对战参与者保持旧提示。
function ClassicGameState:_onPlayerExitGame(quitterPs, bIsEscape)
    local key = 0
    if quitterPs and type(quitterPs.GetPlayerKey) == "function" then
        local ok, k = pcall(function() return quitterPs:GetPlayerKey() end)
        if ok then key = tonumber(k) or 0 end
    end
    print("[QuitPanel][Server/GS] PlayerExitGame key=" .. tostring(key) ..
        " escape=" .. tostring(bIsEscape))
    if self:_dualAIActive() then
        -- [DualAI] 分拆后两人已无交集：一方退出只结束它自己的对局，不广播对方退出提示。
        -- 同时把退出者标为「整场已结算」，否则它永远不结算会让 _dualAI 残留到下一场，
        -- 导致 P7_PlayerReady 被分拆态忽略、新对局卡在等待提示。
        local d = self._dualAI
        d.settled = d.settled or {}
        d.settled[key] = true
        local drv = self._dualAIDrivers and self._dualAIDrivers[key]
        if drv then pcall(function() drv:Stop() end); self._dualAIDrivers[key] = nil end
        local allDone = true
        for _, k in ipairs(d.keys or {}) do
            if not d.settled[k] then allDone = false end
        end
        if allDone then
            for _, rest in pairs(self._dualAIDrivers or {}) do pcall(function() rest:Stop() end) end
            self._dualAIDrivers = {}
            self._dualAI = nil
            self:BroadcastModeInfo(true)
            print("[DualAI][Server/GS] 分拆双方均已结束，清理分拆态")
        end
        print("[DualAI][Server/GS] 分拆态退出，忽略对另一玩家的影响 key=" .. tostring(key) ..
            " 全结束=" .. tostring(allDone))
        return
    end
    if self:_isMatchParticipant(key) then
        self:_startAITakeover(key, self:_seatOfKey(key))
        return
    end
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P7_PlayerQuit", key, bIsEscape and 1 or 0)
    end)
    print("[QuitPanel][Server/GS] 广播 P7_PlayerQuit ok=" .. tostring(ok) ..
        (ok and "" or (" err=" .. tostring(err))))
end

-- ===== 远景背景 3D UI 挂件：完全复刻正确版 TetrisMatch 的调用链 =====
-- 正确版基于「出生点装置(CreativeInstance + InstanceAPI)」用 TetrisBackgroundWidget.Spawn 生成，
-- 不依赖盘面基底；near best 无 TetrisMatch（客户端权威架构），故把其 Init/重试/兜底/刷图四环节搬到这里。
local function bgSpawnKeys()
    local so = TetrisConfig.SceneObjects or {}
    local keys = {}
    if so.SpawnPointKey then keys[#keys + 1] = { key = so.SpawnPointKey, index = 1 } end
    if so.SpawnPointKey2 then keys[#keys + 1] = { key = so.SpawnPointKey2, index = 2 } end
    return keys
end

-- 对应正确版 TetrisMatch:Init 内的远景挂件生成段。
function ClassicGameState:_initBackgroundWidgets()
    local cfg = TetrisConfig.BackgroundWidget
    if not (cfg and cfg.Enabled) then return end
    self._bgWidgets = {}
    for _, sk in ipairs(bgSpawnKeys()) do
        self._bgWidgets[sk.index] = TetrisBackgroundWidget.Spawn(sk.key, sk.index)
    end
    -- 准备阶段重试：等待出生点装置与 ActorPreset 注入就绪（0.2s×150）。
    self._bgRetry = { pending = {}, tries = 0, max = 150 }
    for i, actor in pairs(self._bgWidgets) do
        if not actor then self._bgRetry.pending[i] = true end
    end
    if next(self._bgRetry.pending) then
        self:_retryBackgroundWidgets()
    end
end

-- 对应正确版 TetrisMatch:_retryBackgroundWidgets。
function ClassicGameState:_retryBackgroundWidgets()
    if not self._bgRetry or not next(self._bgRetry.pending) then return end
    self._bgRetry.tries = (self._bgRetry.tries or 0) + 1
    if self._bgRetry.tries > (self._bgRetry.max or 150) then
        print(string.format("[BGWidget][GS][WARN] 准备阶段重试超时(%d次)，交由开局兜底", self._bgRetry.tries))
        self._bgRetry.pending = {}
        return
    end
    local keys = bgSpawnKeys()
    for i in pairs(self._bgRetry.pending) do
        for _, sk in ipairs(keys) do
            if sk.index == i then
                local actor = TetrisBackgroundWidget.Spawn(sk.key, sk.index)
                if actor then
                    self._bgWidgets[i] = actor
                    self._bgRetry.pending[i] = nil
                    print(string.format("[BGWidget][GS] 准备阶段重试成功 index=%s (第%d次)", tostring(i), self._bgRetry.tries))
                end
                break
            end
        end
    end
    if next(self._bgRetry.pending) then
        self:AddTimerOnce(0.2, function() self:_retryBackgroundWidgets() end)
    end
end

-- 对应正确版 TetrisMatch:BuildGames 里的兜底补生成（盘面基底就绪/难度键注入时再补一次）。
-- near best 无分阶段构建接管，故兜底不设 _bgBuildStarted 终止重试，而是继续补生成 + 刷图。
function ClassicGameState:_ensureBackgroundWidgetsFallback()
    local cfg = TetrisConfig.BackgroundWidget
    if not (cfg and cfg.Enabled) then return end
    self._bgWidgets = self._bgWidgets or {}
    for _, sk in ipairs(bgSpawnKeys()) do
        if not self._bgWidgets[sk.index] then
            self._bgWidgets[sk.index] = TetrisBackgroundWidget.Spawn(sk.key, sk.index)
            -- 兜底生成成功则清掉对应重试 pending（若重试仍在跑）
            if self._bgWidgets[sk.index] and self._bgRetry then
                self._bgRetry.pending[sk.index] = nil
            end
        end
    end
    self:RefreshBackgroundOpponentImages()
end

-- 对应正确版 TetrisMatch:RefreshBackgroundOpponentImages + _applyBgOpponentImages。
function ClassicGameState:RefreshBackgroundOpponentImages()
    local cfg = TetrisConfig.BackgroundWidget
    if not (cfg and cfg.Enabled and cfg.ImageChildName and cfg.OpponentImages) then return end
    if cfg.SpawnMode ~= "Server" then return end  -- [Skin] Client 模式：背景由客户端生成+灌图
    if not self._bgWidgets then return end
    local kind = self._bgImageKey or "Human"
    local key = cfg.OpponentImages[kind] or cfg.OpponentImages.Human
    if not key then return end
    local imgID = (type(AssetRef) == "table" and AssetRef[key]) or key
    local pending = {}
    for i, actor in pairs(self._bgWidgets) do
        if actor then pending[#pending + 1] = { actor = actor, name = cfg.ImageChildName, imgID = imgID } end
    end
    if #pending > 0 then self:_applyBgOpponentImages(pending, 0) end
end

function ClassicGameState:_applyBgOpponentImages(pending, tries)
    if not pending or #pending == 0 then return end
    local remain = {}
    for _, p in ipairs(pending) do
        local ok = false
        pcall(function() ok = TetrisBackgroundWidget.SetChildImage(p.actor, p.name, p.imgID) end)
        if not ok then remain[#remain + 1] = p end
    end
    if #remain > 0 and tries < 10 then
        self:AddTimerOnce(0.3, function() self:_applyBgOpponentImages(remain, tries + 1) end)
    end
end

-- [P5-5b] 启动服务端 AI（单人模式由客户端 P5_RequestAI 触发）
-- 每局都新建 Driver/Board：上一局若真人先顶出，AI 未自停，旧 driver.running 仍为 true，
-- 若只看 running 做幂等会跳过 new，导致第二局 AI 盘沿用上局残局 → 表现为「AI 盘没初始化」。
function ClassicGameState:StartAI()
    local okDrv, drvOrErr, aiFallInterval = pcall(function()
        local Driver = require("EnvLua.Server.Tetris.TetrisAIDriver")
        if self._p3Driver then
            pcall(function() self._p3Driver:Stop() end)  -- 停旧定时器/推进
            self._p3Driver = nil
        end
        -- [AI 下落速度] 单人打 AI 时两块盘分开配置：真人盘 FallInterval（0.8/0.3/0.1），
        -- AI 盘 AIFallInterval（0.8/0.22/0.05 秒每格）。快档步长直接取该间隔。
        local aiFallInterval = (TetrisConfig.GetAIFallInterval and TetrisConfig.GetAIFallInterval(self._aiLevelKey)) or nil
        local aiSeed = self:_makeAISeed(0)
        self._p3Driver = Driver:new(self, {
            quality = self._aiQuality or 0.8,
            aiSeed = aiSeed,
            skillKey = self._aiSkillKey,          -- AI 用与玩家相同的技能
            tag = "AI-P3", interval = 0.1, snapshotEvery = 1,
            pieceQueue = self._pieceQueue,        -- [PieceQueue] 与真人同源序列；nil 时 AI 回退本地随机
            -- [单人初始盘面] 与真人盘同一份配置，AI 盘按所选难度预填；双人 nil 不预填。
            initialLayout = (TetrisConfig.GetInitialLayout and TetrisConfig.GetInitialLayout(self._aiLevelKey)) or nil,
            gravityInterval = aiFallInterval,     -- AI 盘逐格下落间隔（秒）；nil 时回退 Board 原重力
        })
        self._p3Driver:Start()
        return self._p3Driver, aiFallInterval
    end)
    print("[P5][Server/GS] StartAI = " .. tostring(okDrv) .. " " .. tostring(okDrv and "" or drvOrErr) ..
        " AI下落间隔=" .. tostring(okDrv and aiFallInterval or "-") .. "s")
end

-- ===== P7：盘面基底下发（按出生点计算，扁平 13 标量，避免嵌套 table 跨端风险）=====
-- seat0 = SpawnPointKey 前方盘，seat1 = SpawnPointKey2 前方盘；单人时另一 seat 的 playerKey=0（客户端当 AI 盘）。
-- 出生点装置晚注入时 0.5s 重试最多 10 次；几何只算一次并缓存。
-- 【时序修复 2026-11-29】几何准备与 seat 映射计算解耦：
--   早期 BeginPlay+2s 仅准备几何/3D 场景（recomputeSeats 省略），不按站位算 seat——
--   此时玩家随机出生点可能仍在出生/传送途中，站位是过渡值，会偶发把「玩家↔盘面」映射判反（表现为互换盘面/控制权错配）。
--   seat 映射推迟到「关闭空闲界面」(P7_LockBoardSeats) 或 Battle 请求(P7_RequestBoardTransform) 时算，
--   这两个时机玩家已落位、站位可靠，且一次性锁定供后续 hold/next/特效/权威盘共用。
-- @param recomputeSeats boolean|nil true=此刻站位可靠，重新按站位计算并广播 seat；nil=仅准备几何，不算 seat/不下发
function ClassicGameState:BroadcastBoardTransform(recomputeSeats)
    local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or type(C) ~= "table" then return end
    local so = C.SceneObjects or {}

    -- 几何只算一次（出生点固定）；playerKey 每次重读，保证晚进入的玩家也能拿到正确 seat
    local g = self._boardGeom
    if not g then
        local o0, r0 = resolveBoardTransform(so.SpawnPointKey)
        local o1, r1 = resolveBoardTransform(so.SpawnPointKey2)
        if not o0 or not r0 or not o1 or not r1 then
            self._boardRetry = (self._boardRetry or 0) + 1
            if self._boardRetry <= 10 then
                print("[P7][Server/GS] 出生点尚未就绪，盘面基底重试 " .. tostring(self._boardRetry) .. "/10")
                self:AddTimerOnce(0.5, function() self:BroadcastBoardTransform(recomputeSeats) end)
            else
                print("[P7][Server/GS] 出生点持续不可用，放弃盘面基底下发（客户端用占位基底兜底）")
            end
            return
        end
        g = { o0 = o0, r0 = r0, o1 = o1, r1 = r1 }
        self._boardGeom = g
        -- [飘字] 几何就绪即预热 3D Actor 池（仅 Server 模式；Client 模式由各客户端本地生成，服务端不预热）
        if POPUP_SPAWN_SIDE == "Server" and TetrisScorePopup then
            pcall(function()
                local renderer = self:_popupRendererForSeat(0)
                if renderer then TetrisScorePopup.Prewarm(renderer) end
            end)
        end
        -- [BGS] 几何首次就绪即生成远景背景挂件（服务端生成+灌图，实跑验证可显示）
        self:_ensureBackgroundWidgets(0)
        -- [S3D] 几何首次就绪即生成其余场景 3D UI（BigFrame3D/BehindBoardWidget/BoardBackdrop3D）
        pcall(function()
            TetrisScene3DUIServer.Ensure(self, g)
            -- 大框生成后，若客户端已上报过 hold/next，补灌一次（避免上报早于大框生成而丢失）
            if self._bigFrameData then
                for idx, d in pairs(self._bigFrameData) do
                    TetrisScene3DUIServer.SetBigFrameHoldNext(self, idx, d[1], d[2], d[3])
                end
            end
        end)
        -- [Skin] 3D Actor 已生成，先用当前缓存的装备状态落地一次（seat 稍后确定会再刷）
        pcall(function() SkinApplyServer.Apply(self) end)
    end
    local o0, r0, o1, r1 = g.o0, g.r0, g.o1, g.r1

    -- 【时序修复】几何已就绪但这是早期调用（BeginPlay+2s）→ 站位未稳，只建场景不锁 seat。
    -- 真正算 seat 交给 P7_LockBoardSeats（客户端关闭空闲界面时上报）或 P7_RequestBoardTransform（Battle 请求时）。
    if not recomputeSeats then
        print("[P7][Server/GS] 几何就绪，早期不锁 seat（等待关闭空闲界面的可靠时机）")
        return
    end

    -- 按「玩家实际站位离哪个出生点近」分配 seat（playerKey 大小与出生点无必然关系，不能按 key 排序猜）。
    -- pawns 为 LuaArray（:Num()/:Get(i) 0 基）；pawn:GetPlayerState() 取 key；K2_GetActorLocation 厘米→米。
    local loc0 = spawnPointLocM(so.SpawnPointKey)
    local loc1 = spawnPointLocM(so.SpawnPointKey2)
    local function dist2M(loc, xm, ym)
        if not loc then return math.huge end
        local dx, dy = (loc.X or 0) - xm, (loc.Y or 0) - ym
        return dx * dx + dy * dy
    end
    local keyBySeat = { [0] = 0, [1] = 0 }   -- 0 = 该 seat 无真人（单人时 AI 盘占位）
    local okPawns, pawns = pcall(function() return Game:GetAllPlayerPawns() end)
    if okPawns and pawns and pawns.Num then
        for i = 0, pawns:Num() - 1 do
            local pawn = pawns:Get(i)
            if pawn then
                local key = 0
                pcall(function()
                    local ps = pawn:GetPlayerState()
                    if ps and ps.GetPlayerKey then key = ps:GetPlayerKey() or 0 end
                end)
                local locCM = nil
                pcall(function() locCM = pawn:K2_GetActorLocation() end)
                if locCM and locCM.X and loc0 and loc1 then
                    local xm, ym = locCM.X / 100.0, locCM.Y / 100.0   -- Class API 厘米 → 米
                    local d0, d1 = dist2M(loc0, xm, ym), dist2M(loc1, xm, ym)
                    local seat = (d0 <= d1) and 0 or 1
                    keyBySeat[seat] = key
                    print("[P7][Server/GS] 玩家 key=" .. tostring(key) ..
                        " 站位m=(" .. tostring(xm) .. "," .. tostring(ym) .. ")" ..
                        " d0=" .. tostring(math.sqrt(d0)) .. " d1=" .. tostring(math.sqrt(d1)) ..
                        " → seat" .. tostring(seat))
                else
                    print("[P7][Server/GS][WARN] 玩家 key=" .. tostring(key) .. " 站位/出生点读取失败，跳过距离判定")
                end
            end
        end
    end
    local p0, p1 = keyBySeat[0] or 0, keyBySeat[1] or 0
    -- [BigFrame3D] 缓存 seat→playerKey（bigframe_1=seat0, bigframe_2=seat1），供 hold/next 上报按 playerKey 定位大框
    self._seatKeys = { [0] = p0, [1] = p1 }
    -- [特效] 缓存真人所在 seat 与对手 seat：消行特效必须按「真人实际站位」定位，
    -- 不能写死 我方=seat0/对方=seat1（真人可能出生在 SpawnPoint2=seat1，写死会导致特效左右互换）。
    -- 单人时只有一个 seat 有真人(p~=0)，另一个即 AI 盘；双人有线时取第一个真人为我方。
    local humanSeat = nil
    if p0 ~= 0 then humanSeat = 0 elseif p1 ~= 0 then humanSeat = 1 end
    if humanSeat then
        self._humanSeat = humanSeat
        self._oppSeat = (humanSeat == 0) and 1 or 0
        print("[P7][Server/GS] seat 归属缓存: 我方(真人)=seat" .. tostring(self._humanSeat) ..
            " 对方(AI)=seat" .. tostring(self._oppSeat))
    end
    -- [Skin] seat 确定后按座位玩家重刷：3D 大框 front / 小框 / 背景 / 双方头像框
    pcall(function() SkinApplyServer.Apply(self) end)
    -- [BigFrame3D] seat 刚确定：补灌「seat 未定时暂存」的 hold/next，消除大框初秒默认图
    self:_flushBigFramePending()
    -- [自测钩子] 单开时模拟第二方 3D Actor（真实双人自动跳过）
    self:_selfTestSecondSeat()

    local okSend, err = pcall(function()
        self:CallClientFunctionMulticast("P7_BoardTransform",
            p0, o0.X, o0.Y, o0.Z, r0.X, r0.Y, r0.Z,
            p1, o1.X, o1.Y, o1.Z, r1.X, r1.Y, r1.Z)
    end)
    print("[P7][Server/GS] BoardTransform 下发=" .. tostring(okSend) ..
        " 出生点0=" .. (loc0 and ("(" .. tostring(loc0.X) .. "," .. tostring(loc0.Y) .. ")") or "nil") ..
        " 出生点1=" .. (loc1 and ("(" .. tostring(loc1.X) .. "," .. tostring(loc1.Y) .. ")") or "nil") ..
        " seat0[玩家" .. tostring(p0) .. "] origin=(" .. tostring(o0.X) .. "," .. tostring(o0.Y) .. "," .. tostring(o0.Z) .. ")" ..
        " right=(" .. tostring(r0.X) .. "," .. tostring(r0.Y) .. "," .. tostring(r0.Z) .. ")" ..
        " seat1[玩家" .. tostring(p1) .. "] origin=(" .. tostring(o1.X) .. "," .. tostring(o1.Y) .. "," .. tostring(o1.Z) .. ")" ..
        (okSend and "" or (" err=" .. tostring(err))))
end

-- [BGS] 远景背景挂件：改为正确版调用链（出生点装置 + TetrisBackgroundWidget）。
-- 保留此函数名作为兼容转发：几何就绪 / 难度键注入时都走「兜底生成 + 按难度刷图」。
-- 难度图键 _bgImageKey 由单人 P5_RequestAI(quality) 注入，双人时固定 Human。
function ClassicGameState:_ensureBackgroundWidgets(tries)
    self:_ensureBackgroundWidgetsFallback()
end

-- ===== [P7] 模式信息广播（单人/双人）=====
-- 与盘面基底解耦：只依赖当前真人数（Game:GetAllPlayerStates() 返回 LuaArray，:Num() 取长度、0 基）。
-- 客户端点「开始」时据此分流：真人对战跳过 AI 难度面板直接进技能选择，单人才显示 AI 难度。
-- 广播时机：BeginPlay 后 0.8s 一次 + 玩家晚生成时延迟重播 + 客户端主动请求时重发。
-- 【关键】开局早期 PlayerState 可能尚未生成（PlayerBorn 比 OnRoundStart 晚数秒），
-- 此时读到 0/1 人不能定死单人，须延迟重播直到真人数>=2 或重试用尽。
local MODE_RETRY_DELAYS = { 1.5, 3.0, 5.0 }
function ClassicGameState:BroadcastModeInfo(skipRetry)
    local playerCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then playerCount = ps:Num() end
    end)
    -- [AI接管] 接管态视为单人：在场玩家点开始走 AI 难度面板；退出者 PlayerState 滞留也不算双人
    local isVersus = (playerCount >= 2) and not self:_takeoverActive() and not self:_dualAIActive()
    self._modeInfo = { isVersus = isVersus, playerCount = playerCount }
    -- [AI接管] 独立记录「本场见过两名真人」：_modeInfo.isVersus 会被接管态/晚到单人广播覆盖，
    -- 早期退出时若退出者 PS 已移除，靠这个痕迹仍能把退出者判为对战参与者。
    if playerCount >= 2 and not self._sessionSettled then self._everVersus = true end
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P7_ModeInfo", isVersus and 1 or 0, playerCount)
    end)
    print("[P7][Mode][Server/GS] 广播 isVersus=" .. tostring(isVersus) ..
        " 真人数=" .. tostring(playerCount) .. " 接管=" .. tostring(self:_takeoverActive()) ..
        " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    if not skipRetry and playerCount < 2 then
        self._modeRetry = (self._modeRetry or 0) + 1
        if self._modeRetry <= #MODE_RETRY_DELAYS then
            local d = MODE_RETRY_DELAYS[self._modeRetry]
            self:AddTimerOnce(d, function() self:BroadcastModeInfo() end)
            print("[P7][Mode][Server/GS] 真人数<2，安排 " .. tostring(d) .. "s 后重播 (" ..
                tostring(self._modeRetry) .. "/" .. tostring(#MODE_RETRY_DELAYS) .. ")")
        end
    end
end

-- [P7] 客户端兜底请求（开局广播丢包/晚进入时重发当前权威模式；skipRetry 避免请求风暴导致重播堆积）
function ClassicGameState:P7_RequestModeInfo()
    self:BroadcastModeInfo(true)
end

-- [P7] 客户端兜底请求（开局广播丢包/晚到时重发缓存）
-- 【时序修复】此请求发生在 Battle:Start（进战斗时玩家早已落位），站位可靠 → 传 true 计算并锁定 seat。
function ClassicGameState:P7_RequestBoardTransform()
    self:BroadcastBoardTransform(true)
end

-- [P7 时序修复] 客户端「关闭空闲界面」时上报：此刻玩家已入场且随机出生点站位稳定，
-- 在此计算并锁定「玩家↔seat」映射，替代原 BeginPlay+2s 的过渡站位判定（偶发互换盘面根因）。
-- 与 P7_RequestBoardTransform 共用一套计算，重复调用会重算，但两者都在可靠时机、结果一致。
function ClassicGameState:P7_LockBoardSeats()
    print("[P7][Server/GS] P7_LockBoardSeats 收到（关闭空闲界面，锁定 seat）")
    self:BroadcastBoardTransform(true)
end

-- [BigFrame3D] 客户端上报自己盘的 hold/next/backlight，服务端灌对应盘的 3D 大框。
-- 参数：selfKey（玩家标识，用于定位 seat）、holdType/nextType（1..7/道具 9..11/nil）、backlight（bool）。
function ClassicGameState:P7_ReportBigFrame(selfKey, holdType, nextType, backlight)
    local k = tonumber(selfKey) or 0
    local seat = nil
    -- [双人修复] 确认双人 = 两个 seat 都有真人。此时 key 未匹配绝不 fallback 到 _humanSeat，
    -- 否则第二方的 hold/next 会被灌进第一方大框（正是"一方没有"的表现）。
    local versusKnown = self._seatKeys and self._seatKeys[0] ~= 0 and self._seatKeys[1] ~= 0
    if self._seatKeys then
        if self._seatKeys[0] ~= 0 and self._seatKeys[0] == k then seat = 0
        elseif self._seatKeys[1] ~= 0 and self._seatKeys[1] == k then seat = 1 end
    end
    -- 单人兜底：仅当「未确认双人」时 selfKey 为 0/未匹配才用缓存的真人 seat
    if not seat and not versusKnown and self._humanSeat ~= nil then seat = self._humanSeat end
    if seat == nil then
        -- seat 尚未确定（盘面基底还没算出）：按 playerKey 暂存，seat 就绪后由 _flushBigFramePending 补灌，
        -- 避免首帧上报因 seat 未定被直接丢弃导致大框初秒是默认图。
        self._bigFramePendingByKey = self._bigFramePendingByKey or {}
        self._bigFramePendingByKey[k] = { holdType, nextType, backlight }
        print("[BigFrame3D][Server] seat 未定，暂存 playerKey=" .. tostring(k) .. " 的 hold/next，待 seat 就绪补灌")
        return
    end
    local boardIndex = seat + 1  -- seat0→bigframe_1, seat1→bigframe_2
    -- 缓存最新值：大框若尚未生成，Ensure 生成后会用该缓存补灌一次
    self._bigFrameData = self._bigFrameData or {}
    self._bigFrameData[boardIndex] = { holdType, nextType, backlight }
    pcall(function()
        TetrisScene3DUIServer.SetBigFrameHoldNext(self, boardIndex, holdType, nextType, backlight)
    end)
end

-- [BigFrame3D] seat 就绪后，把「seat 未定时按 playerKey 暂存」的 hold/next 转成 boardIndex 补灌。
-- 调用点：BroadcastBoardTransform 算出 _seatKeys/_humanSeat 之后。
function ClassicGameState:_flushBigFramePending()
    local pending = self._bigFramePendingByKey
    if not pending or not self._seatKeys then return end
    local versusKnown = self._seatKeys[0] ~= 0 and self._seatKeys[1] ~= 0
    for key, d in pairs(pending) do
        local seat = nil
        if self._seatKeys[0] ~= 0 and self._seatKeys[0] == key then seat = 0
        elseif self._seatKeys[1] ~= 0 and self._seatKeys[1] == key then seat = 1 end
        if seat == nil and not versusKnown and self._humanSeat ~= nil then seat = self._humanSeat end
        if seat ~= nil then
            local boardIndex = seat + 1
            self._bigFrameData = self._bigFrameData or {}
            self._bigFrameData[boardIndex] = d
            pcall(function()
                TetrisScene3DUIServer.SetBigFrameHoldNext(self, boardIndex, d[1], d[2], d[3])
            end)
            pending[key] = nil
            print("[BigFrame3D][Server] 补灌暂存 hold/next playerKey=" .. tostring(key) ..
                " → bigframe_" .. tostring(boardIndex))
        end
    end
end

-- [自测钩子] 单开验证「第二方 3D Actor」链路：bigframe_2 的 hold/next、第二方盘飘字、第二方消行特效。
-- 仅 SELF_TEST_2P=true 且检测到单开（另一 seat 无真人）时执行一次；真实双人自动跳过，绝不干扰。
function ClassicGameState:_selfTestSecondSeat()
    if not SELF_TEST_2P or self._selfTestDone then return end
    if not self._seatKeys or self._humanSeat == nil then return end
    local humanSeat = self._humanSeat
    local oppSeat = (humanSeat == 0) and 1 or 0
    if self._seatKeys[oppSeat] and self._seatKeys[oppSeat] ~= 0 then
        print("[SelfTest2P] 检测到真实双人，跳过自测")
        self._selfTestDone = true
        return
    end
    self._selfTestDone = true
    print("[SelfTest2P] 单开自测启动 humanSeat=" .. tostring(humanSeat) .. " oppSeat=" .. tostring(oppSeat) ..
        " → 验证 bigframe_" .. tostring(oppSeat + 1) .. " / 飘字 / 特效")
    -- 延迟 1.5s 确保大框 Actor + UMG 异步就绪（SetBigFrameHoldNext 内部另有 0.3s×12 重试）
    self:AddTimerOnce(1.5, function()
        local boardIndex = oppSeat + 1
        pcall(function() TetrisScene3DUIServer.SetBigFrameHoldNext(self, boardIndex, 1, 2, false) end)
        print("[SelfTest2P] 已灌 bigframe_" .. tostring(boardIndex) ..
            " hold=1 next=2（看第二方盘旁是否显示 hold/next 图）")
        pcall(function() self:PlayScorePopupForSeat(oppSeat, { 5, 6 }, 300, 2) end)
        print("[SelfTest2P] 已在 seat" .. tostring(oppSeat) .. " 弹飘字 +300（看第二方盘旁是否显示）")
        pcall(function() self:BroadcastClearFx(0, oppSeat, { 5, 6 }, nil, nil) end)
        print("[SelfTest2P] 已广播 seat" .. tostring(oppSeat) .. " 消行特效（看第二方盘是否亮）")
        print("[SelfTest2P] 背景 index=2 是否已生成见上方 [BGWidget] / [Tetris][BGWidget] 日志")
    end)
end

-- ===== P8：服务端权威账本（客户端本地即时操作，随机源/每块落点由客户端上报，服务端重放得权威分数）=====
-- 客户端每落一块上报 (seq, type, rot, x, y) = Board.lockPiece 记录的 lastLockedPiece（含重力落定与硬降的实际位置）。
-- 影子 Board 直接把 active 设为该值再 lockPiece()，不调用 spawn()/hardDrop()，因此完全不依赖服务端随机、落点与客户端逐格一致。
-- lockPiece 内部无消行时会自己 spawn 下一块（随机），但下一次上报会直接覆盖 active，不影响权威判定。
-- 【双人修复】影子盘/seq/顶出标志按 playerKey 分槽：self._auth[key]={board,seq,topOut}，
-- 双人两个玩家各自从 seq=1 上报，不再互相去重吞块；特效/飘字按上报方实际 seat 定位。
-- 单人（selfKey 读不到=0）走 key=0 槽，行为与旧版一致。
function ClassicGameState:_authSlotOf(key)
    self._auth = self._auth or {}
    local slot = self._auth[key]
    if not slot then
        slot = { board = nil, seq = 0, topOut = false }
        self._auth[key] = slot
    end
    return slot
end

-- 由上报 playerKey 反推该玩家所在几何 seat（0/1）：供特效/飘字定位到自己的盘。
-- 匹配不到（如单人 key=0）时回退 _humanSeat，保证单人行为不变。
function ClassicGameState:_seatOfKey(key)
    if self._seatKeys then
        if self._seatKeys[0] ~= 0 and self._seatKeys[0] == key then return 0 end
        if self._seatKeys[1] ~= 0 and self._seatKeys[1] == key then return 1 end
    end
    return self._humanSeat or 0
end

function ClassicGameState:Auth_Piece(playerKey, seq, pieceType, rot, x, y)
    local key = tonumber(playerKey) or 0
    local okB, Board = pcall(require, "EnvLua.Common.Tetris.TetrisBoard")
    if not okB or not Board then return end
    seq = tonumber(seq) or 0
    local slot = self:_authSlotOf(key)
    -- [重开] 新局客户端 seq 从 1 重新开始：检测到回退即认定新局，重置该玩家权威影子盘/顶出标志。
    if seq < (slot.seq or 0) then
        print("[Auth][Server/GS] 检测到新局 key=" .. tostring(key) .. "(seq=" .. tostring(seq) ..
            "<" .. tostring(slot.seq) .. ")，重置权威盘与顶出标志")
        self._auth[key] = { board = nil, seq = 0, topOut = false }
        slot = self._auth[key]
    end
    if seq <= (slot.seq or 0) then return end   -- 去重/乱序：只接受该玩家严格递增 seq
    if not slot.board then
        -- [单人初始盘面] 权威影子盘必须与客户端真人盘同起点：按所选难度预填，并按同一开关做开局无分消除，
        -- 否则客户端已消掉的满行会在影子盘里残留、下一次落块被误判消行导致权威分数对不上。双人不传 layout。
        local initLayout = (TetrisConfig.GetInitialLayout and TetrisConfig.GetInitialLayout(self._aiLevelKey)) or nil
        local okNew, b = pcall(function()
            local nb = Board:new(nil, nil, initLayout)
            nb.isAI = false
            nb.suppressTopOut = true   -- 影子盘内部 spawn 的随机块不判 over，权威 over 由 Auth_TopOut 显式给
            if initLayout and initLayout.AutoClearOnStart then
                local cleared = nb:clearLines(false)
                if cleared and cleared > 0 then
                    print("[Auth][Server/GS] 影子盘开局预填消行 " .. tostring(cleared) .. " 行（不计分）")
                end
            end
            return nb
        end)
        if not okNew or not b then
            print("[Auth][Server/GS] 影子盘创建失败 key=" .. tostring(key) .. ": " .. tostring(b))
            return
        end
        slot.board = b
    end
    local b = slot.board
    slot.seq = seq
    local mySeat = self:_seatOfKey(key)

    pcall(function()
        -- 直接按上报的落定状态摆好活动块再锁定，绕开 spawn() 的随机 type/nextQueue
        b.active = {
            type = pieceType,
            rot = tonumber(rot) or 1,
            x = tonumber(x) or 1,
            y = tonumber(y) or 1,
        }
        b:lockPiece()
        -- 同步消行状态机（对齐 ClientGame.tick：lockPaused→doClear→clearing→坍塌→出下一块）
        local guard = 0
        while guard < 8 and (b.lockPaused or b.clearing) do
            guard = guard + 1
            -- [爆破行预检] doClear 前满行仍在网格里，先查出含爆破块的行号；清行后就查不到了。
            local blastRows = nil
            if b.lockPaused then
                local okPre, rowsPre = pcall(function() return b:getFullRows() end)
                if okPre and rowsPre and #rowsPre > 0 then
                    local okB, br = pcall(function() return b:getBlastRows(rowsPre) end)
                    if okB and br and #br > 0 then blastRows = br end
                end
                pcall(function() b:doClear() end)
            end
            -- [特效] 我方盘消行：doClear 后取被消行号播粒子特效（ServerOnly，服务端播全员可见）。
            local rows = b:consumeClearedRows()
            -- [爆破特效] doClear 清整列时置的 pendingBlastFx，服务端播竖版光束（与消行特效同源同 seat）
            local blastFx = b:consumeBlastFx()
            if rows and #rows > 0 then
                -- [双人修复] mySeat 已在函数开头按上报 playerKey 反推（见 _seatOfKey），
                -- 双方各自消行各自定位，不再写死 _humanSeat。
                local okCfg2, C2 = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
                local fxClientMode = not (okCfg2 and type(C2) == "table" and C2.Clear
                    and C2.Clear.FxSpawnSide == "Server")
                if fxClientMode then
                    -- [特效客户端化·2026-11-20] 恢复广播：自己盘由本地 onClearFx 当帧播（快、无延迟），
                    -- 同时广播给【对方客户端】让它替我这份播一次（客户端 Actor 不跨端，对方看不到我方本地生成）。
                    -- 广播带 fromKey=key，接收方按 fromKey==selfKey 过滤自己 → 自己不重复播。
                    pcall(function() self:BroadcastClearFx(key, mySeat, rows, blastRows, blastFx) end)
                else
                    -- [回退] Server 模式保留老 SceneEffectAPI
                    pcall(function() self:PlayClearFxForSeat(mySeat, rows, blastRows) end)
                    if blastFx and #blastFx > 0 then
                        pcall(function() self:PlayBlastFxForSeat(mySeat, blastFx) end)
                    end
                end
                -- [飘字] 已改为客户端消行当帧走 P7_ScorePopup 上报；影子盘不回放垃圾/落石，
                -- 这里再弹会与客户端盘面发散（落石后 delta=0/rows 为空），故不再从 Auth_Piece 触发。
            end
            if b.clearing then
                pcall(function() b:applyClearCollapse() end)
                pcall(function() b:finishClear() end)
            end
        end
    end)

    pcall(function()
        -- [双人修复] 首参带 playerKey，客户端按 key 过滤只应用自己的权威结果
        self:CallClientFunctionMulticast("Auth_Ack", key, seq, b.score or 0, b.lines or 0, slot.topOut == true)
    end)
    self._authLogged = (self._authLogged or 0) + 1
    if self._authLogged % 5 == 0 then
        print("[Auth][Server/GS] 重放 key=" .. tostring(key) .. " seat=" .. tostring(mySeat) ..
            " seq=" .. tostring(seq) .. " type=" .. tostring(pieceType) ..
            " rot=" .. tostring(rot) .. " x=" .. tostring(x) .. " y=" .. tostring(y) ..
            " → score=" .. tostring(b.score) .. " lines=" .. tostring(b.lines) ..
            " over=" .. tostring(slot.topOut == true))
    end
end

-- [P8] 客户端显式上报顶出：服务端权威记 over，并回一帧 ack 让客户端确认。
-- [双人修复] 按 playerKey 分槽记顶出，双方各自判 over，互不覆盖。
function ClassicGameState:Auth_TopOut(playerKey, authSeq)
    local key = tonumber(playerKey) or 0
    -- [结算同步] 顶出是权威的「本方结束」事件：立刻广播给所有客户端（客户端 _settle 幂等）。
    -- 旧路径只靠输方 0.3s 快照里的 snap.over，而输方 _settle 同帧会掐断快照链，
    -- 对手收不到结束信息 → 一边已结束、另一边继续跑。
    -- 广播放在 slot.topOut 去重之前：BO3 每回合都会顶出，影子盘 topOut 靠 seq 回退重置，可能残留。
    pcall(function() self:CallClientFunctionMulticast("P5_OpponentTopOut", key) end)
    self._topOutKey = key
    local slot = self:_authSlotOf(key)
    if slot.topOut then return end
    slot.topOut = true
    local b = slot.board
    local score, lines = b and (b.score or 0) or 0, b and (b.lines or 0) or 0
    pcall(function()
        self:CallClientFunctionMulticast("Auth_Ack", key, tonumber(authSeq) or (slot.seq or 0), score, lines, true)
    end)
    print("[Auth][Server/GS] 权威顶出已确认 key=" .. tostring(key) ..
        " authSeq=" .. tostring(authSeq) .. " score=" .. tostring(score) .. " lines=" .. tostring(lines))
end

-- [P2] 客户端回执：客户端 ApplySnapshot 后可调此白名单方法回报。
function ClassicGameState:P2_OnSnapshotAck(tag, ok)
    print("[P2][Server/GS] P2_OnSnapshotAck 收到: tag=" .. tostring(tag) .. " ok=" .. tostring(ok))
end

-- C→S 接收端：客户端调用时触发，验证反向通道。
function ClassicGameState:P0_OnClientPing(msg)
    print("[P0][Server/GS] P0_OnClientPing 收到客户端调用: " .. tostring(msg))
end

-- [Eco] 结算按 playerKey 找 PlayerState（LuaArray 0 基；GetPlayerKey 为稳定标识）。
-- 原 findPlayerStateByKey 定义在本函数之后，Lua 下会被解析成全局 nil，故结算路径改用本局部辅助。
local function psByKeyInArray(arr, key)
    key = tonumber(key) or 0
    if not arr or not arr.Num then return nil end
    for i = 0, arr:Num() - 1 do
        local ps = arr:Get(i)
        if ps and ps.GetPlayerKey then
            local ok, k = pcall(function() return ps:GetPlayerKey() end)
            if ok and k == key then return ps end
        end
    end
    return nil
end

-- ===== P5：结算上报（胜数榜 + 引擎胜负/积分 + 权威判定）=====
-- 一局结束客户端调一次；单人打 AI 也走这里（win=true 时 playerKey 是本地玩家）。
-- 【权威判定】单人模式用该玩家服务端影子盘的 Auth_TopOut 标记覆盖客户端自报：真人被权威判顶出→必输，
-- 防止客户端误判/虚报。双人模式双方各有独立影子盘，权威标记可靠但胜负仍沿用客户端上报（不干涉对战结果）。
-- 【引擎上报】GameOutcomeAPI.SetTeamRoundOutcome / BattleDataAPI.SetPlayerIntegral 均 ServerOnly，
-- 只能在这里调；队伍 ID 取 PlayerAPI.GetPlayerTeamID，取不到回退玩家列表序号。
function ClassicGameState:P5_ReportResult(win, playerKey, final)
    print("[P5][Server/GS] ReportResult 自报win=" .. tostring(win) .. " playerKey=" .. tostring(playerKey) ..
          " final=" .. tostring(final))
    -- [AI接管] 标记本局已进入结算：结算阶段对手退出不再启动接管 AI
    self._sessionSettled = true
    -- [结算] 停掉服务端 AI：真人先顶出时 AI 不会自停，否则它继续推进/广播快照；
    -- 同时确保下局 StartAI 一定 new 出全新棋盘（配合 StartAI 的强制重建）。
    if self._p3Driver then
        pcall(function() self._p3Driver:Stop() end)
        self._p3Driver = nil
    end
    -- [DualAI] 分拆后各自与 AI 打 BO3：中间回合只记胜场，整场最终按自己押注一次 ±stake。
    if self:_dualAIActive() then
        local d = self._dualAI
        local key = tonumber(playerKey) or 0
        local finalWin = (win == true)
        d.wins = d.wins or {}
        d.settled = d.settled or {}
        d.wins[key] = (d.wins[key] or 0) + (finalWin and 1 or 0)
        local target = 2
        local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
        if okCfg and C and C.DualAI then target = tonumber(C.DualAI.RoundWinTarget) or target end
        local dualFinal = (final == true) or (d.wins[key] >= target)
        print("[DualAI][Server/GS] 回合结算 key=" .. tostring(key) .. " win=" .. tostring(finalWin) ..
            " 本人胜场=" .. tostring(d.wins[key]) .. "/" .. tostring(target) ..
            " final=" .. tostring(dualFinal))
        -- [BO3] 非最终局：放开本人下一轮的定向 ready，否则 P7_DualAIReady 会因
        -- d.readyKeys[key] 仍为 true 判「重复」，下一局永远等不到定向 AllReady。
        if not dualFinal then
            d.readyKeys = d.readyKeys or {}
            d.readyKeys[key] = nil
            -- [跨局修复] 中间回合必须清掉该玩家的旧 AI Driver：
            -- 旧实现只清 readyKeys，_spawnDualAIDriver 又因 running=true 跳过重建，
            -- 下一局对手盘继续收上一局残盘快照 → 表现为「新回合盘面没初始化」。
            -- 这里不走 Driver:Stop()（它会补发 over 快照污染新局），直接停推进并移除实例。
            local oldDrv = self._dualAIDrivers and self._dualAIDrivers[key]
            if oldDrv then
                oldDrv.running = false
                if oldDrv._timer then
                    pcall(function() self:RemoveTimer(oldDrv._timer) end)
                    oldDrv._timer = nil
                end
                self._dualAIDrivers[key] = nil
                print("[DualAI][Server/GS] 中间回合已清旧 Driver key=" .. tostring(key))
            end
        end
        if dualFinal and not d.settled[key] then
            d.settled[key] = true
            local bet = tonumber(d.betByKey and d.betByKey[key]) or 0
            local players = Game:GetAllPlayerStates()
            local ps = psByKeyInArray(players, key)
            if ps and EconomyServer then
                pcall(EconomyServer.OnValidPVPSettle, self, ps, key, {
                    win = finalWin,
                    noSkillWin = (self._noSkillWinByKey and self._noSkillWinByKey[key] == true),
                    bestQuad = (self._bestQuadByKey and self._bestQuadByKey[key]) or 0,
                })
            else
                print("[DualAI][Server/GS][WARN] 最终结算找不到玩家 key=" .. tostring(key))
            end
            local drv = self._dualAIDrivers and self._dualAIDrivers[key]
            if drv then pcall(function() drv:Stop() end); self._dualAIDrivers[key] = nil end
            pcall(function()
                self:CallClientFunctionMulticast("P7_DualAIFinal", key, finalWin and 1 or 0, bet, d.wins[key])
            end)
            print("[DualAI][Server/GS] 整场结算 key=" .. tostring(key) .. " stake=" .. tostring(bet) ..
                " win=" .. tostring(finalWin))
        end
        if dualFinal then
            local allDone = true
            for _, k in ipairs(d.keys or {}) do
                if not d.settled[k] then allDone = false end
            end
            if allDone then
                for _, drv in pairs(self._dualAIDrivers or {}) do pcall(function() drv:Stop() end) end
                self._dualAIDrivers = {}
                self._dualAI = nil
                self:BroadcastModeInfo(true)
                print("[DualAI][Server/GS] 双方均完成分拆结算，清理分拆态")
            end
        end
        return
    end
    -- [BO3] 回合结算不上传排行榜、不做引擎胜负上报；仅最终结算（有人累计2胜）才上报。
    if final ~= true then
        print("[P5][Server/GS] 回合结算：跳过排行榜/引擎上报")
        return
    end
    -- [AI接管] 整场结束回大厅：清掉本场对战痕迹，避免下一场大厅里普通退出被误判为对战参与者。
    -- 注意只在 final=true 清；BO3 回合结算(final=false)上面已 return，痕迹要保留给下一局。
    self._everVersus = false
    self._startClickedKeys = nil
    -- [结算同步] 最终结算时再补发一次顶出者，覆盖 Auth_TopOut 广播丢失/早到的情况；
    -- 客户端 _settle 幂等，重复广播无副作用。输方上报时可直接用 playerKey 兜底。
    local topKey = self._topOutKey
    if not topKey and not (win == true) then topKey = tonumber(playerKey) or 0 end
    if topKey and topKey > 0 then
        pcall(function() self:CallClientFunctionMulticast("P5_OpponentTopOut", topKey) end)
    end
    local okCfg, Config = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or not Config then return end
    local players = Game:GetAllPlayerStates()
    if not players or not players.Num then return end

    -- 真人数（LuaArray 0 基）：单人(含 AI)才启用权威覆盖
    local playerCount = players:Num()
    local finalWin = (win == true)
    -- [双人修复] 顶出标志改为按上报方 playerKey 取槽位；单人 key=0 槽仍等价于旧单例。
    local reportSlot = self._auth and self._auth[tonumber(playerKey) or 0]
    if playerCount < 2 and reportSlot and reportSlot.topOut then
        if finalWin then
            print("[P5][Server/GS] 权威改判：客户端自报赢，但服务端权威顶出已确认 → 改判输")
        end
        finalWin = false
    end

    -- ===== 胜数榜（赢 +1，输不扣）=====
    local rt = rankType(Config)
    for i = 0, players:Num() - 1 do
        local ps = players:Get(i)
        if ps and ps.GetPlayerKey and ps:GetPlayerKey() == playerKey then
            if type(RankAPI) == "table" then
                if finalWin then
                    local cur = 0
                    if RankAPI.GetPlayerScore then
                        local okScore, v = pcall(function() return RankAPI.GetPlayerScore(ps, rt) end)
                        if okScore and type(v) == "number" then cur = v end
                    end
                    local newVal = cur + 1
                    pcall(function() RankAPI.SubmitScore(ps, rt, newVal) end)
                    print("[P5][Server/GS] 玩家 " .. tostring(playerKey) .. " 胜数 " .. tostring(cur) .. " → " .. tostring(newVal))
                else
                    print("[P5][Server/GS] 玩家 " .. tostring(playerKey) .. " 输，不扣胜数")
                end
            end
            break
        end
    end
    if type(RankAPI) == "table" and RankAPI.RefreshRank then pcall(function() RankAPI.RefreshRank(rt) end) end

    -- ===== [Eco][结算同步] 有效 PVP 最终结算：一条权威最终上报即为整场结算 =====
    -- 旧逻辑要求两个客户端各自上报 final=true 才各自派彩；一方没收到结束信息时，
    -- 它的 stake 永远取不走 → 押注豆子不支付。现在按上报方胜负反推对手，一次给
    -- 双方派彩；用 _betGen 作本场 ID 幂等，第二条上报不会重复统计/加减豆。
    local reportKey = tonumber(playerKey) or 0
    if EconomyServer and self._takeover and self._takeover.active then
        -- [AI接管] 优先分支：退出方 ps 可能仍被计为真人数，故不依赖 playerCount。
        -- 押注按人机结果结算：在场玩家按胜负走 PVP 口径（±stake + 统计/经验），不叠加 AI 豆奖励（避免双倍）；
        -- 退出方只清 stake 记录（ps 可能已销毁，不写档）。
        local settleId = self._betGen or 0
        if self._finalSettledId ~= settleId then
            self._finalSettledId = settleId
            local econPs = psByKeyInArray(players, reportKey) or players:Get(0)
            if econPs then
                pcall(EconomyServer.OnValidPVPSettle, self, econPs, reportKey, {
                    win = finalWin,
                    noSkillWin = (self._noSkillWinByKey and self._noSkillWinByKey[reportKey] == true),
                    bestQuad = (self._bestQuadByKey and self._bestQuadByKey[reportKey]) or 0,
                })
            else
                print("[Eco][WARN] 接管结算找不到在场玩家 key=" .. tostring(reportKey))
            end
            local qk = tonumber(self._takeover.quitterKey) or 0
            if qk > 0 then
                local stale = 0
                pcall(function() stale = EconomyServer.TakeBet(qk) or 0 end)
                print("[AITakeover][Eco] 退出方 stake 清账 key=" .. tostring(qk) ..
                    " stake=" .. tostring(stale) .. "（ps 可能已销毁，不写档）")
            end
            -- 整场结束：清接管态/快照缓存，刷新模式为单人（客户端下次点开始走 AI 难度面板）
            self._takeover = nil
            self._lastSnapByKey = nil
            self._reportFrameCache = nil
            self:BroadcastModeInfo(true)
            print("[AITakeover][Server/GS] 整场结算完成，接管态已清，模式刷新为单人")
        else
            print("[AITakeover][Eco] 本场已结算，跳过重复派彩 settleId=" .. tostring(settleId))
        end
    elseif EconomyServer and playerCount >= 2 then
        local settleId = self._betGen or 0
        if self._finalSettledId ~= settleId then
            self._finalSettledId = settleId
            for i = 0, players:Num() - 1 do
                local ps = players:Get(i)
                if ps then
                    local key = 0
                    pcall(function() if ps.GetPlayerKey then key = ps:GetPlayerKey() or 0 end end)
                    -- 显式 if：避免 `(cond) and finalWin or (not finalWin)` 在 finalWin=false 时被 or 分支翻转
                    local thisWin
                    if (tonumber(key) or 0) == reportKey then
                        thisWin = finalWin
                    else
                        thisWin = not finalWin
                    end
                    pcall(EconomyServer.OnValidPVPSettle, self, ps, key, {
                        win = thisWin,
                        noSkillWin = (self._noSkillWinByKey and self._noSkillWinByKey[key] == true),
                        bestQuad = (self._bestQuadByKey and self._bestQuadByKey[key]) or 0,
                    })
                end
            end
        else
            print("[Eco][Settle] 本场已结算，跳过重复派彩 settleId=" .. tostring(settleId))
        end
    elseif playerCount < 2 and EconomyServer then
        -- 人机：整场最终结算 1 次；仅获胜才发经验+豆（按所选难度 100/150/200），失败不发；
        -- 仍不计 PVP 统计/成就/胜场榜。finalWin 已被单人权威顶出标记改判过。
        local econPs = psByKeyInArray(players, reportKey) or players:Get(0)
        if econPs then
            local diff = self._aiLevelKey or self._bgImageKey
            pcall(EconomyServer.OnAIModeReward, self, econPs, reportKey, diff, finalWin)
        else
            print("[Eco][WARN] 人机奖励找不到玩家 key=" .. tostring(reportKey))
        end
    end

    -- ===== 豆数榜：取服务端权威存档值，覆盖提交（RankAPI.SubmitScore 语义为覆盖）=====
    -- 双榜都只在最终结算刷新一次；客户端仅在打开排行榜时拉取展示。
    if type(RankAPI) == "table" and type(RankAPI.SubmitScore) == "function" and EconomyServer then
        local brt = beanRankType(Config)
        for i = 0, players:Num() - 1 do
            local ps = players:Get(i)
            if ps then
                local okB, beans = pcall(EconomyServer.GetBeans, ps)
                if okB then pcall(function() RankAPI.SubmitScore(ps, brt, beans) end) end
            end
        end
        if type(RankAPI.RefreshRank) == "function" then pcall(function() RankAPI.RefreshRank(brt) end) end
    end

    -- ===== 引擎胜负/积分上报（ServerOnly，仅服务端）=====
    local settle = Config.Settle or {}
    if settle.ReportOutcome == false then return end
    if type(GameOutcomeAPI) ~= "table" or type(GameOutcomeAPI.SetTeamRoundOutcome) ~= "function" then
        print("[Outcome][Server/GS][WARN] GameOutcomeAPI 不可用，跳过引擎胜负上报")
        return
    end
    local O = settle.OutcomeType or { Win = 1, Lose = 2, Draw = 3 }
    for i = 0, players:Num() - 1 do
        local ps = players:Get(i)
        if ps then
            -- 队伍 ID：真人队伍取 PlayerAPI 真实 teamID；取不到回退玩家列表序号（稳定唯一）
            local teamID = nil
            pcall(function()
                if type(PlayerAPI) == "table" and type(PlayerAPI.GetPlayerTeamID) == "function" then
                    teamID = PlayerAPI.GetPlayerTeamID(ps)
                end
            end)
            if type(teamID) ~= "number" then teamID = i + 1 end
            -- 结算发起方按权威结果定胜负；其余真人（双人对手）取反。单人只有发起方一个真人。
            local key = 0
            pcall(function() if ps.GetPlayerKey then key = ps:GetPlayerKey() or 0 end end)
            -- 显式判断，避免 `(a) and finalWin or (not finalWin)` 在 finalWin=false 时被 or 分支翻转
            local thisWin
            if key == playerKey then
                thisWin = finalWin
            else
                thisWin = not finalWin
            end
            local outcome = thisWin and O.Win or O.Lose
            local okReport, errReport = pcall(function()
                GameOutcomeAPI.SetTeamRoundOutcome(teamID, outcome, thisWin)
            end)
            print("[Outcome][Server/GS] 队伍#" .. tostring(teamID) .. " key=" .. tostring(key) ..
                " outcome=" .. tostring(outcome) .. " endFighting=" .. tostring(thisWin) ..
                " ok=" .. tostring(okReport) .. (okReport and "" or (" err=" .. tostring(errReport))))
            -- 积分：推该玩家自己的权威盘分数（分槽后双人各自准确）
            if type(BattleDataAPI) == "table" and type(BattleDataAPI.SetPlayerIntegral) == "function" then
                local slot = self._auth and self._auth[key]
                local score = (slot and slot.board and slot.board.score) or 0
                pcall(function() BattleDataAPI.SetPlayerIntegral(ps, score) end)
            end
        end
    end
end

-- ===== P9：设置存档（语言/音量）。CustomSaveAPI 仅 ServerOnly，客户端经 RPC 桥接 =====
-- 回传用 multicast + playerKey 过滤，避免依赖未验证的单播 PC 获取。
local function findPlayerStateByKey(key)
    if type(key) ~= "number" then return nil end
    local ok, arr = pcall(function() return Game:GetAllPlayerStates() end)
    if not ok or not arr or not arr.Num then return nil end
    for i = 0, arr:Num() - 1 do
        local ps = arr:Get(i)
        if ps and ps.GetPlayerKey then
            local okKey, k = pcall(function() return ps:GetPlayerKey() end)
            if okKey and k == key then return ps end
        end
    end
    return nil
end

-- C→S：保存当前语言/音量到玩家存档
function ClassicGameState:P9_SaveSettings(key, lang, bgm, sfx)
    -- [临时诊断 2026-11-20][验证后删除] 跳过写档：直接 return，不写任何存档。
    if DIAG_SKIP_SAVE then
        print("[DIAG跳过写档] key=" .. tostring(key) .. " lang=" .. tostring(lang) ..
            " bgm=" .. tostring(bgm) .. " sfx=" .. tostring(sfx) .. "（验证后进流程则删除本段）")
        return
    end
    if type(CustomSaveAPI) ~= "table" then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end
    local L = (type(lang) == "number" and lang >= 1 and lang <= 3) and math.floor(lang) or nil
    local B = (type(bgm) == "number") and math.max(0, math.min(1, bgm)) or nil
    local S = (type(sfx) == "number") and math.max(0, math.min(1, sfx)) or nil
    if L then pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_LANG, L) end) end
    if B then pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_BGM, B) end) end
    if S then pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_SFX, S) end) end
    print("[P9][Server/GS] 存档已写 key=" .. tostring(key) .. " lang=" .. tostring(L) ..
        " bgm=" .. tostring(B) .. " sfx=" .. tostring(S))
end

-- C→S：开局读取语言/音量并回传客户端；无存档回退默认 2 / 0.6 / 0.6
function ClassicGameState:P9_RequestSettings(key)
    if type(CustomSaveAPI) ~= "table" then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end

    -- [临时诊断 2026-11-20][验证后删除] 每个账号首次读档时清空三项存档，使后续读取得到 nil（等价新账号/首次玩）。
    -- 目的：验证"旧账号坏存档导致进不去"。验证完连同顶部 DIAG_CLEAR_SAVE_ONCE 开关一并删除。
    if DIAG_CLEAR_SAVE_ONCE and type(key) == "number" and not _diagClearedSaveKeys[key] then
        _diagClearedSaveKeys[key] = true
        local r1, r2, r3 = false, false, false
        pcall(function() r1 = CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_LANG, nil) end)
        pcall(function() r2 = CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_BGM, nil) end)
        pcall(function() r3 = CustomSaveAPI.SetPlayerCustomSaveData(ps, SAVE_KEY_SFX, nil) end)
        print("[DIAG清档] 账号 key=" .. tostring(key) .. " 三项存档已清空 lang=" .. tostring(r1) ..
            " bgm=" .. tostring(r2) .. " sfx=" .. tostring(r3) .. "（一次性，验证后进流程则删除本段）")
    end

    -- [临时诊断 2026-11-20][验证后删除] 跳过读档：不读任何存档，回传默认 2/0.6/0.6、hasSave=false（等价首次玩）。
    if DIAG_SKIP_SAVE then
        pcall(function() self:CallClientFunctionMulticast("P9_SettingsData", key, 2, 0.6, 0.6, false) end)
        print("[DIAG跳过读档] 回传默认 key=" .. tostring(key) .. " lang=2 bgm=0.6 sfx=0.6 hasSave=false（验证后进流程则删除本段）")
        return
    end

    -- 先留原始返回值：三个键全为 nil 即首次玩（无任何存档），hasSave 回传供客户端识别。
    local rawLang, rawBgm, rawSfx = nil, nil, nil
    pcall(function() rawLang = CustomSaveAPI.GetPlayerCustomSaveData(ps, SAVE_KEY_LANG) end)
    pcall(function() rawBgm = CustomSaveAPI.GetPlayerCustomSaveData(ps, SAVE_KEY_BGM) end)
    pcall(function() rawSfx = CustomSaveAPI.GetPlayerCustomSaveData(ps, SAVE_KEY_SFX) end)
    local hasSave = (rawLang ~= nil or rawBgm ~= nil or rawSfx ~= nil)
    local lang = (type(rawLang) == "number" and rawLang >= 1 and rawLang <= 3) and rawLang or 2
    local bgm  = (type(rawBgm) == "number") and rawBgm or 0.6
    local sfx  = (type(rawSfx) == "number") and rawSfx or 0.6
    lang, bgm, sfx = math.floor(lang), math.max(0, math.min(1, bgm)), math.max(0, math.min(1, sfx))
    pcall(function() self:CallClientFunctionMulticast("P9_SettingsData", key, lang, bgm, sfx, hasSave) end)
    print("[P9][Server/GS] 存档已读并回传 key=" .. tostring(key) .. " lang=" .. tostring(lang) ..
        " bgm=" .. tostring(bgm) .. " sfx=" .. tostring(sfx) .. " hasSave=" .. tostring(hasSave))
end

-- [Eco] 客户端最终结算上报本场统计（无技能释放、单场四消次数），按 playerKey 存供 OnValidPVPSettle 消费
function ClassicGameState:P5_ReportMatchStats(key, noSkillWin, bestQuad)
    self._noSkillWinByKey = self._noSkillWinByKey or {}
    self._bestQuadByKey = self._bestQuadByKey or {}
    local k = tonumber(key) or 0
    self._noSkillWinByKey[k] = (noSkillWin == true or noSkillWin == 1)
    self._bestQuadByKey[k] = math.max(0, tonumber(bestQuad) or 0)
    print("[Eco][Stats] 上报 key=" .. tostring(k) .. " noSkillWin=" .. tostring(self._noSkillWinByKey[k]) ..
          " bestQuad=" .. tostring(self._bestQuadByKey[k]))
end

-- ===== P10：经济系统 RPC（存档/签到；服务端权威）=====
function ClassicGameState:P10_QueryEco(key)
    if not EconomyServer then return end
    local ps = findPlayerStateByKey(key)
    if not ps then print("[Eco][WARN] QueryEco 找不到玩家 key=" .. tostring(key)); return end
    pcall(EconomyServer.QueryEco, self, ps, key)
    -- [Skin] 读档后把该玩家装备缓存到服务端，供 3D 框/背景按座位落地
    local okRead, f, b, bg, av = pcall(EconomyServer.ReadSkinIds, ps)
    if okRead then
        SkinApplyServer.SetPlayer(self, key, f, b, bg, av)
        pcall(function() SkinApplyServer.Apply(self) end)
    end
end

-- [Skin] C→S 纯写档：换皮在客户端本地生效，面板关闭/回合结束批量提交这 4 个字段。
-- 不做类型校验、不做状态广播、不触发 3D/UI 落地，避免再走旧的装备权威链。
function ClassicGameState:P10_SaveSkin(key, frameId, blockId, bgId, avatarId)
    if DIAG_SKIP_SAVE then return end
    if type(CustomSaveAPI) ~= "table" or not SaveConfig then return end
    local ps = findPlayerStateByKey(key)
    if not ps then print("[Skin][WARN] SaveSkin 找不到玩家 key=" .. tostring(key)); return end
    local function norm(v)
        local n = tonumber(v) or 0
        if n < 0 then n = 0 end
        return math.floor(n)
    end
    local f, b, bg, av = norm(frameId), norm(blockId), norm(bgId), norm(avatarId)
    local K = SaveConfig.Keys
    pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, K.EquipFrame, f) end)
    pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, K.EquipBlock, b) end)
    pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, K.EquipBackground, bg) end)
    pcall(function() CustomSaveAPI.SetPlayerCustomSaveData(ps, K.EquipAvatar, av) end)
    print("[Skin][Server] 换皮存档已写 key=" .. tostring(key) ..
        " frame=" .. tostring(f) .. " block=" .. tostring(b) ..
        " bg=" .. tostring(bg) .. " avatar=" .. tostring(av))
end

function ClassicGameState:P10_SignIn(key, day)
    if not EconomyServer then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end
    pcall(EconomyServer.SignIn, self, ps, key, day)
end

function ClassicGameState:P10_ClaimAchievement(key, id)
    if not EconomyServer then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end
    pcall(EconomyServer.ClaimAchievement, self, ps, key, id)
end

function ClassicGameState:P10_ClaimLevel(key, lv)
    if not EconomyServer then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end
    pcall(EconomyServer.ClaimLevel, self, ps, key, lv)
end

function ClassicGameState:P10_UnlockByBeans(key, itemId)
    if not EconomyServer then return end
    local ps = findPlayerStateByKey(key)
    if not ps then return end
    pcall(EconomyServer.UnlockByBeans, self, ps, key, itemId)
end

-- [Shop] 官方商城购买成功：服务端是唯一加豆点。PropID 取 PropPreset["40_PropPreset_1"]，
-- 不读黑板 CustomInt1；非欢乐豆购买只打日志，不加豆。
function ClassicGameState:_onPropPurchased(ps, propID)
    local key = nil
    if ps and type(ps.GetPlayerKey) == "function" then
        local ok, k = pcall(function() return ps:GetPlayerKey() end)
        if ok then key = tonumber(k) end
    end
    local pid = tonumber(propID) or 0
    local targetId = beanPropId()
    print("[Eco][Shop] PropPurchased key=" .. tostring(key) .. " propID=" .. tostring(pid) ..
        " target=" .. tostring(targetId))
    if targetId == nil then
        print("[Eco][Shop][WARN] PropPreset 未注入，查找 key=" .. BEAN_PROP_KEY .. " 失败")
        return
    end
    if pid ~= tonumber(targetId) then return end
    if not EconomyServer or not ps or not key or key <= 0 then
        print("[Eco][Shop][WARN] 加豆跳过：EconomyServer/ps/key 无效 key=" .. tostring(key))
        return
    end
    local ok, err = pcall(EconomyServer.GrantBeans, self, ps, key, 1000, "shop_purchase")
    if not ok then
        print("[Eco][Shop][WARN] GrantBeans 调用失败 key=" .. tostring(key) .. " err=" .. tostring(err))
    end
end

-- [Shop] 开始界面 addicon → C→S RPC → 服务端打开官方商城「欢乐豆」购买弹窗。
-- 价格校验/扣 WOW币/发货都由官方商城完成；Lua 只负责拉起弹窗与购买成功后的 Beans 记账。
function ClassicGameState:P11_OpenBeanShop(key)
    local k = tonumber(key) or 0
    local ps = findPlayerStateByKey(k)
    if not ps then
        print("[Shop][Server/GS][WARN] 打开商城找不到玩家 key=" .. tostring(k))
        return
    end
    local targetId = beanPropId()
    if targetId == nil then
        print("[Shop][Server/GS][WARN] PropPreset 未注入，查找 key=" .. BEAN_PROP_KEY .. " 失败")
        return
    end
    if type(PropShopAPI) ~= "table" or type(PropShopAPI.ShowTargetProp) ~= "function" then
        print("[Shop][Server/GS][WARN] PropShopAPI.ShowTargetProp 不可用")
        return
    end
    local ok, err = pcall(PropShopAPI.ShowTargetProp, ps, targetId)
    print("[Shop][Server/GS] 打开欢乐豆购买弹窗 key=" .. tostring(k) ..
        " propID=" .. tostring(targetId) .. " ok=" .. tostring(ok) ..
        (ok and "" or (" err=" .. tostring(err))))
end

-- ===== P5：排行榜读取（GetTopN → S2C 回传；仅在客户端打开榜单时请求）=====
function ClassicGameState:P5_RequestLeaderboard()
    if type(RankAPI) ~= "table" or not RankAPI.GetTopN then return end
    local okCfg, Config = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or not Config then return end
    local okWin, winList = pcall(function() return RankAPI.GetTopN(rankType(Config), 10) end)
    local okBean, beanList = pcall(function() return RankAPI.GetTopN(beanRankType(Config), 10) end)
    if not okWin or type(winList) ~= "table" then winList = {} end
    if not okBean or type(beanList) ~= "table" then beanList = {} end
    pcall(function() self:CallClientFunctionMulticast("P5_LeaderboardData", winList, beanList) end)
    print("[P5][Server/GS] 排行榜已回传 胜场=" .. tostring(#winList) .. " 豆数=" .. tostring(#beanList))
end

-- ===== P5-5b：单人请求启动 AI =====
function ClassicGameState:P5_RequestAI(quality, skillKey, difficultyKey)
    if self:_dualAIActive() then
        print("[DualAI][Server/GS] P5_RequestAI 忽略：分拆态由独立 Driver 管理 key=" .. tostring(difficultyKey))
        return
    end
    -- [DualAI] 已进入单人人机对局：撤销「等第二人」的押注/技能超时计时，
    -- 避免玩家开打后 10s 被错误分拆（单人流程本就不需要等对方）。
    if self._dualAISkillTimer then
        pcall(function() self:RemoveTimer(self._dualAISkillTimer) end)
        self._dualAISkillTimer = nil
    end
    if self._dualAIBetTimer then
        pcall(function() self:RemoveTimer(self._dualAIBetTimer) end)
        self._dualAIBetTimer = nil
    end
    self._dualAISkillFirstKey = nil
    self._dualAIBetFirstKey = nil
    local playerCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then playerCount = ps:Num() end
    end)
    -- [BGS] 背景图键：单人按 AI quality 映射，双人固定 Human
    local q = tonumber(quality) or 0.8
    self._bgImageKey = (q <= 0.6 and "Easy") or (q <= 0.9 and "Normal") or "Hard"
    -- [AI接管] 接管态的 AI 由 _spawnTakeoverDriver 单独管理：这里只接收难度/技能，不重建 driver、
    -- 也不按滞留真人数清 _aiLevelKey，避免覆盖接管 AI 的难度与快照续盘。
    if self:_takeoverActive() then
        if TetrisConfig.IsDifficultyKey and TetrisConfig.IsDifficultyKey(difficultyKey) then
            self._aiLevelKey = difficultyKey
            self._aiQuality = q
        end
        -- [回归修复] 客户端走「单人兜底」本地进 loading 时，服务端没广播 AllReady、
        -- 也就没排接管 driver；这里补一次启动（_spawnTakeoverDriver 有 running 去重），
        -- 保证对手盘不会空着不动。
        if not (self._p3Driver and self._p3Driver.running) then
            pcall(function() self:_spawnTakeoverDriver() end)
        end
        print("[P5][Server/GS] P5_RequestAI 接管态：仅更新难度，不重建 AI key=" ..
            tostring(difficultyKey) .. " q=" .. tostring(q))
        pcall(function() SkinApplyServer.Apply(self) end)
        return
    end
    if playerCount >= 2 then
        self._bgImageKey = "Human"
        self._aiLevelKey = nil   -- 双人绝不预填，也清掉上一局可能残留的单人难度
        print("[P5][Server/GS] P5_RequestAI 忽略：当前是双人模式(" .. tostring(playerCount) .. "人)")
    else
        -- [难度透传] 只认档位是否存在；初始布局开关与速度分开读取，不能让未配布局时 AI 速度退回 0.8。
        if TetrisConfig.IsDifficultyKey and TetrisConfig.IsDifficultyKey(difficultyKey) then
            self._aiLevelKey = difficultyKey
        else
            self._aiLevelKey = nil
        end
        print("[P5][Server/GS] P5_RequestAI 单人模式，启动 AI quality=" .. tostring(q) ..
            " skillKey=" .. tostring(skillKey) .. " bgKey=" .. tostring(self._bgImageKey) ..
            " 难度=" .. tostring(self._aiLevelKey))
        self._aiQuality = q
        self._aiSkillKey = skillKey  -- AI 用与玩家相同的技能
        self:StartAI()
        -- [单人兜底] 若本局是客户端本地进的 loading（服务端未广播 AllReady），
        -- 这里清掉未闭环的 ready 记账，避免下一局首 ready 被判「重复」而再次等不到广播。
        self._readyKeys = {}
    end
    -- 难度键就绪后刷新背景灌图（几何可能早于本请求就绪，Ensure 内部幂等）
    self:_ensureBackgroundWidgets(0)
    -- [Skin] 难度图刷新可能覆盖换皮图，随后按已装备皮肤补刷一次
    pcall(function() SkinApplyServer.Apply(self) end)
end

-- ===== P5-5b：双人对手盘帧中转（帧格式见 TetrisSnapshot.FromFrame；只转给发送者以外的玩家）=====
-- resume 是续盘信息串（变化时/带盘面时才有，否则为 ""），只用于服务端留底，不转发。
function ClassicGameState:P5_ReportFrame(senderKey, gridVer, grid, act, score, over, resume)
    if self:_dualAIActive() then
        print("[DualAI][Server/GS] 分拆态忽略真人快照中转，双方对手盘只认各自 AI")
        return
    end
    -- [单人初始盘面] 只有双人客户端会上报这份快照：收到即确认本局是 PVP，
    -- 清掉可能残留的单人难度 key，保证权威影子盘按空盘重建、绝不预填测试盘面。
    self._aiLevelKey = nil
    -- [AI接管] 留底：按 senderKey 还原最后一帧完整快照（含续盘用的预览队列/hold），接管时据此续盘。
    -- 接管生效后不再覆盖（避免退出方迟到帧污染接管盘）。
    local key = tonumber(senderKey) or 0
    if key > 0 and not self:_takeoverActive() then
        self._reportFrameCache = self._reportFrameCache or {}
        local cache = self._reportFrameCache[key] or {}
        self._reportFrameCache[key] = cache
        if type(resume) == "string" and resume ~= "" then cache.resume = resume end
        local okDec, snap = pcall(Snapshot.FromFrame, cache, gridVer, grid, act, score, over)
        if okDec and snap then
            Snapshot.ApplyResume(snap, cache.resume)
            snap.senderKey = key
            self._lastSnapByKey = self._lastSnapByKey or {}
            self._lastSnapByKey[key] = snap
        end
    end
    local okSend, err = pcall(function()
        self:_relayOpponentFrame(key, gridVer, grid, act, score, over)
    end)
    if not okSend then print("[P5][Server/GS] 快照中转失败: " .. tostring(err)) end
end

-- [流量] 逐个单播给发送者以外的玩家，发送者不再收到自己的回流；
-- 一份都没发出去（PC 列表拿不到/单播不可用/对手已离开）时回退 multicast，客户端仍按 senderKey 过滤自己。
function ClassicGameState:_relayOpponentFrame(senderKey, gridVer, grid, act, score, over)
    local okUni, sent = pcall(function()
        local n = 0
        local pcs = Game:GetAllPlayerControllers()
        for i = 0, pcs:Num() - 1 do
            local pc = pcs:Get(i)
            if pc and pc:GetPlayerKey() ~= senderKey
                and self:CallClientFunction(pc, "P5_OpponentFrame", senderKey, gridVer, grid, act, score, over) then
                n = n + 1
            end
        end
        return n
    end)
    if okUni and sent > 0 then return end
    if not self._relayFallbackLogged then
        self._relayFallbackLogged = true
        print("[P5][Server/GS] 对手盘帧未能单播，回退 multicast sender=" .. tostring(senderKey) ..
            (okUni and " sent=0" or (" err=" .. tostring(sent))))
    end
    self:CallClientFunctionMulticast("P5_OpponentFrame", senderKey, gridVer, grid, act, score, over)
end

-- ===== 对战事件中转：技能减益/垃圾行/落石 C→S→C 广播 =====
-- 客户端施法方把 (kind, n, fromKey, payload) 上报，服务端广播给所有客户端；
-- 各客户端 OnVersusEvent 按 fromKey 过滤自己后，把效果写进本地镜像盘。
-- 【单人兜底】单人打 AI 时没有真人接收方；减益直接作用于本地 AI 盘由客户端 AIDriver 决定，
-- 这里仅做中转，不额外处理。payload 保留给未来的扩展（如 swapLanded 回执）。
function ClassicGameState:P5_VersusEvent(kind, n, fromKey, payload)
    if type(kind) ~= "string" then return end
    local cnt = tonumber(n) or 0
    local from = tonumber(fromKey) or 0
    local inDual = self:_dualAIActive()
    -- [DualAI] 分拆态两个真人已无交集：真人源(from>0)的事件绝不能再 multicast 给对方真人盘，
    -- 否则 A 扔的垃圾会落到 B 的真人盘（串盘）。真人→自己 AI 盘的注入走下面桥接。
    -- 非分拆态（正常 PVP / 单人 / 单边接管）保持原中转逻辑不变。
    if not (inDual and from > 0) then
        local ok, err = pcall(function()
            self:CallClientFunctionMulticast("P5_VersusEvent", kind, cnt, from, payload)
        end)
        if not ok then
            print("[Versus][Server/GS] 中转失败: " .. tostring(err))
            return
        end
    end
    print("[Versus][Server/GS] 中转 kind=" .. tostring(kind) .. " n=" .. tostring(cnt) ..
        " fromKey=" .. tostring(from) .. " dual=" .. tostring(inDual))

    -- [单人/DualAI AI 桥接] 真人扔出的垃圾/减益：客户端 multicast 会被自己过滤，AI 盘在服务端必须这里直接落地。
    -- 单边接管/单人用 _p3Driver；分拆态用 _dualAIDrivers[施法真人 key]（每个真人只打自己那条 AI）。
    local drv
    if inDual then
        if from > 0 then drv = self._dualAIDrivers and self._dualAIDrivers[from] end
    else
        drv = self._p3Driver
    end
    if not drv or not drv.running or not drv.board then
        -- [DualAI 开局兜底] driver 在 ready 后延 3s 才创建，这期间真人的攻击不能丢：
        -- 暂存到 _dualAIPendingAttack[施法key]，_spawnDualAIDriver 建盘后一次性补注。
        if inDual and from > 0 and cnt > 0 and
            (kind == "garbage" or kind == "rockfall" or kind == "noRotate" or kind == "swap") then
            self._dualAIPendingAttack = self._dualAIPendingAttack or {}
            local p = self._dualAIPendingAttack[from] or {}
            if kind == "garbage" then
                p.garbage = (p.garbage or 0) + cnt
            elseif kind == "rockfall" then
                p.rockfall = (p.rockfall or 0) + cnt
            elseif kind == "noRotate" then
                p.noRotate = (p.noRotate or 0) + cnt
            elseif kind == "swap" then
                p.swap = true
            end
            self._dualAIPendingAttack[from] = p
            print("[Versus][Server/GS] DualAI driver 未就绪，暂存攻击 kind=" .. tostring(kind) ..
                " from=" .. tostring(from) .. " cnt=" .. tostring(cnt))
        end
        return
    end
    if kind == "garbage" and cnt > 0 then
        pcall(function() drv.board:addGarbage(cnt) end)
        -- [特效] 真人盘扔垃圾：按施法 key 反查几何 seat 播拖尾（起点真人盘、终点 AI 盘），
        -- 分拆态两名真人seat 可能互换，不能写死 _humanSeat。
        if type(self.PlayGarbageFx) == "function" then
            local fxSeat = self:_seatOfKey(from)
            pcall(function() self:PlayGarbageFx(fxSeat, nil) end)
        end
        print("[Versus][Server/GS] AI桥接：真人→AI 注入垃圾 +" .. tostring(cnt) ..
            " 行 dual=" .. tostring(inDual) .. " from=" .. tostring(from))
    elseif kind == "noRotate" then
        pcall(function()
            drv.board.noRotateNext = (drv.board.noRotateNext or 0) + cnt
            -- [SK01 单人桥接] 补一个 stub requester，让 AI 盘 spawn 被锁块时 rotateLockRequester 能置位，
            -- AI driver 据此检测 spawn/落地边沿，向真人（施法方）发 noRotateStart/Landed 回执驱动 caster 图。
            drv.board.pendingRotateLockRequester = {
                isAI = true,
                GetPlayerState = function() return nil end,
                ShowRotationRestrictCasterUI = function() end,
            }
        end)
    elseif kind == "swap" then
        pcall(function() drv.board.swapRequested = true; drv.board.pendingSwapNext = true end)
        -- AI 块的 swapLanded 回执：真人需要解 SK08 CD；AI 落地后由 driver 侧发（简化：定时回执）
    elseif kind == "rockfall" then
        pcall(function() drv.board:queueRockfall(cnt) end)
        print("[Rockfall][Server/GS] 单人桥接：真人→AI 落石 +" .. tostring(cnt) .. " 列")
    end
end

-- ===== P7：选完技能后隐藏 Mask 场景对象（对齐历史 TetrisSkillSelect:HideSceneObjectsOnce）=====
-- Mask1/Mask2 是场景对象，InstanceAPI.ToggleInstanceVisible 为 ServerOnly，必须留在服务端。
-- 任意玩家点完技能即触发，全程只执行一次（场景对象为共享世界对象，隐藏影响全体玩家）。
function ClassicGameState:P7_HideMasks()
    if self._masksHidden then return end
    self._masksHidden = true
    if type(InstanceAPI) ~= "table" or type(InstanceAPI.ToggleInstanceVisible) ~= "function" then
        print("[P7][Server/GS] P7_HideMasks 跳过：InstanceAPI 不可用")
        return
    end
    local okCfg, Config = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
    if not okCfg or not Config then return end
    local list = Config.HideAfterSkill
    if type(list) ~= "table" then return end
    local hidden = 0
    for _, key in ipairs(list) do
        local id = (type(CreativeInstance) == "table" and CreativeInstance[key]) or nil
        if id ~= nil then
            local ok = pcall(function() InstanceAPI.ToggleInstanceVisible(id, false) end)
            if ok then hidden = hidden + 1 end
        end
    end
    print("[P7][Server/GS] P7_HideMasks 已隐藏 Mask 场景对象 " .. tostring(hidden) .. "/" .. tostring(#list))
end

-- ===== P7：双方就绪握手（真人对战等双方选完技能再一起开局；单人把 AI 视为就绪）=====
-- 客户端选完技能后 CallServerFunction("P7_PlayerReady", selfKey, gen)；服务端按 playerKey 去重记账，
-- 全员就绪（need = min(真人数,2)，单人 need=1 即 AI 恒就绪）后广播 P7_AllReady(gen)，两端同时进 loading。
-- gen 代号防跨局/重发串扰：广播成功后 gen+1 且清空 ready 表，旧 gen 的上报被忽略；
-- 若客户端 gen 落后（漏收广播，多为晚进入者），补发一次上一次广播的 gen（multicast，客户端侧幂等）。
-- ===== [StartUI] 对手点开始界面按钮：客户端上报，服务端广播给其他人（客户端按 key 过滤自己）=====
function ClassicGameState:P12_StartScreenClicked(playerKey)
    local key = tonumber(playerKey) or 0
    -- [AI接管] 点开始即留痕：开局/押注早期 seat 未锁、押注未上报时，也能证明该玩家属于本场对战。
    self._startClickedKeys = self._startClickedKeys or {}
    if key > 0 then self._startClickedKeys[key] = true end
    -- [AI接管] 新的一局开始：清掉上一局的结算/就绪标志，供退出时按正确阶段决定 AI 启动时机
    self._sessionSettled = false
    self._allReadyBroadcast = false
    -- [DualAI 跨场修复] 点开始=新一场边界：上一场 BO3 因一方未结算/退出而残留的 _dualAI 必须在这里兜底清掉，
    -- 否则 BroadcastModeInfo 持续判单人、客户端 IsVersusMode() 恒 false → 第二次点开始再也进不了 PVP，
    -- 也就无从再次触发分拆。正常分拆流程在 _onSettleExit/allDone 已清，这里只兜底"该清未清"的残留。
    if self:_dualAIActive() then
        for _, drv in pairs(self._dualAIDrivers or {}) do pcall(function() drv:Stop() end) end
        self._dualAIDrivers = {}
        self._dualAIPendingAttack = nil
        self._dualAI = nil
        self._dualAIBetFirstKey, self._dualAISkillFirstKey = nil, nil
        if self._dualAIBetTimer then pcall(function() self:RemoveTimer(self._dualAIBetTimer) end); self._dualAIBetTimer = nil end
        if self._dualAISkillTimer then pcall(function() self:RemoveTimer(self._dualAISkillTimer) end); self._dualAISkillTimer = nil end
        print("[DualAI][Server/GS] 点开始兜底清理残留分拆态，恢复可再次分拆 key=" .. tostring(key))
    end
    local playerCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then playerCount = ps:Num() end
    end)
    if playerCount >= 2 then
        -- [AI接管] 点开始时已确认有两名真人：即使 0.8s 的模式广播还没跑，也留下本场对战痕迹。
        self._everVersus = true
    else
        print("[StartUI][Server/GS] 单人/玩家不足，跳过等待提示广播 key=" .. tostring(key) ..
            " 真人数=" .. tostring(playerCount))
        return
    end
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P12_OpponentStartScreen", key)
    end)
    print("[StartUI][Server/GS] 广播对手点开始 key=" .. tostring(key) ..
        " 真人数=" .. tostring(playerCount) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

function ClassicGameState:P7_PlayerReady(playerKey, gen, skillKey)
    self._readyGen = self._readyGen or 0   -- 当前期望代号（本局广播将用这个值）
    local g = tonumber(gen) or 0
    local key = tonumber(playerKey) or 0

    if self:_dualAIActive() then
        print("[DualAI][Server/GS] 分拆态忽略双人 ready 上报 key=" .. tostring(key))
        return
    end
    self._dualAISkillByKey = self._dualAISkillByKey or {}
    if skillKey ~= nil then self._dualAISkillByKey[key] = skillKey end

    if g < self._readyGen then
        -- 客户端 gen 落后 = 没收到上一次 AllReady（晚进入/广播漏收）→ 补发上一版广播，客户端 OnAllReady 幂等
        local lastGen = self._readyGen - 1
        pcall(function() self:CallClientFunctionMulticast("P7_AllReady", lastGen) end)
        -- [PieceQueue] 漏收广播者往往也漏收队列，同 gen 补发一份（客户端幂等只取首次）
        if self._pieceQueueStr then
            pcall(function() self:CallClientFunctionMulticast("P7_PieceQueue", lastGen, #self._pieceQueue, self._pieceQueueStr) end)
        end
        -- [回归修复] 这里 return 会让本局不生成序列、不启动接管 AI，但客户端会因补发的旧
        -- AllReady 进 loading。接管态补排一次 driver，保证对手盘立刻有数据、不留空盘。
        if self:_takeoverActive() and not (self._takeover.snapReady)
            and not (self._p3Driver and self._p3Driver.running) then
            local gsRef = self
            self:AddTimerOnce(3.0, function() gsRef:_spawnTakeoverDriver() end)
            print("[AITakeover][Server/GS] gen 落后补发 → 3s 后补启动接管AI")
        end
        print("[P7][Ready][Server] 客户端 gen 落后(" .. tostring(g) .. "<" .. tostring(self._readyGen) ..
            ") 补发 AllReady gen=" .. tostring(lastGen) .. " playerKey=" .. tostring(key))
        return
    end
    if g > self._readyGen then
        -- [回归修复] 客户端代号超前（多为补发旧 AllReady 后客户端已推进）时不再忽略本局 ready，
        -- 以客户端为准校正服务端代号；否则本局永远等不到 AllReady → 卡 loading。
        print("[P7][Ready][Server] 客户端 gen 超前(" .. tostring(g) .. ">" .. tostring(self._readyGen) ..
            ") → 校正代号后继续 playerKey=" .. tostring(key))
        self._readyGen = g
    end

    self._readyKeys = self._readyKeys or {}
    -- [BO3][AI接管] 上一局 P5_ReportResult 会把 _sessionSettled 置 true； BO3 下一局不经过
    -- P12_StartScreenClicked，必须在本 gen 第一次 ready 时恢复「新一局进行中」标记，
    -- 否则下一局开局阶段对手退出会被误判为结算阶段退出而不启动接管 AI。
    -- 放在 gen 校验之后、去重之前：旧 gen 的迟到 ready 不会误清结算标记；重复 ready 也不会反复清。
    if next(self._readyKeys) == nil then
        self._sessionSettled = false
        self._allReadyBroadcast = false
        print("[P7][Ready][Server] 新一局首个 ready → 清结算/AllReady标记 gen=" .. tostring(g) ..
            " playerKey=" .. tostring(key))
    end
    if self._readyKeys[key] then
        print("[P7][Ready][Server] 重复 ready 忽略 playerKey=" .. tostring(key) .. " gen=" .. tostring(g))
        return
    end
    self._readyKeys[key] = true

    -- 服务端权威统计真人数（LuaArray :Num() 0 基），单人 need=1（AI 视为恒就绪）
    local playerCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then playerCount = ps:Num() end
    end)
    local need = math.max(1, math.min(playerCount, 2))
    -- [AI接管] 退出方 PlayerState 可能仍在场被计数，但已不会上报 ready：接管态只需在场 1 人就绪，
    -- 且清除其 ready 空位，避免 WaitHint 永久挂起（即便误进技能选择也能正常开局）。
    if self._takeover and self._takeover.active then
        need = 1
        local qk = tonumber(self._takeover.quitterKey) or 0
        if qk > 0 then self._readyKeys[qk] = nil end
    end
    local readyCount = 0
    for _ in pairs(self._readyKeys) do readyCount = readyCount + 1 end

    -- [DualAI] 只有在「确实要等第二位真人」(need>=2) 时才挂 10 秒技能超时分拆计时。
    -- 单人 need=1 会立刻广播 AllReady，绝不能挂计时器：否则 10s 后会把已开打的单人局错误分拆。
    if need >= 2 and readyCount == 1 and not self:_takeoverActive() and not self._dualAISkillTimer then
        local sec = 10.0
        local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
        if okCfg and C and C.DualAI then sec = tonumber(C.DualAI.SkillTimeoutSec) or sec end
        self._dualAISkillFirstKey = key
        self._dualAISkillTimer = self:AddTimerOnce(sec, function()
            self._dualAISkillTimer = nil
            if self:_dualAIActive() or self:_takeoverActive() then return end
            -- 本局 AllReady 已广播（握手闭环）说明并非「等第二人」场景：不再分拆。
            if self._allReadyBroadcast then return end
            local cnt = 0
            for _ in pairs(self._readyKeys or {}) do cnt = cnt + 1 end
            if cnt >= 2 then return end
            local bet = 0
            if self._betKeys and self._dualAISkillFirstKey then
                bet = tonumber(self._betKeys[self._dualAISkillFirstKey]) or 0
            end
            print("[DualAI][Server/GS] 技能超时 " .. tostring(sec) .. "s → 分拆 firstKey=" ..
                tostring(self._dualAISkillFirstKey))
            self:_enterDualAISplit("skill_timeout", self._dualAISkillFirstKey, bet)
        end)
        print("[DualAI][Server/GS] 首 ready 计时开始 " .. tostring(sec) .. "s key=" .. tostring(key))
    elseif (readyCount >= 2 or need < 2) and self._dualAISkillTimer then
        pcall(function() self:RemoveTimer(self._dualAISkillTimer) end)
        self._dualAISkillTimer = nil
        self._dualAISkillFirstKey = nil
    end

    print("[P7][Ready][Server] 收到 ready playerKey=" .. tostring(key) ..
        " 已就绪=" .. tostring(readyCount) .. "/" .. tostring(need) ..
        " 真人数=" .. tostring(playerCount) .. " gen=" .. tostring(g))

    if readyCount < need then return end   -- 还有人没就绪：等（WaitHint 由客户端维持显示）

    -- [DualAI] 本局就绪已完成（含单人 need=1）：撤销残留的技能超时计时，避免开局后 10s 被误分拆。
    if self._dualAISkillTimer then
        pcall(function() self:RemoveTimer(self._dualAISkillTimer) end)
        self._dualAISkillTimer = nil
        self._dualAISkillFirstKey = nil
    end

    local sendGen = self._readyGen
    -- [PieceQueue] 服务端统一生成 1000 长方块序号序列（单人/双人同流程），随 AllReady 一起下发；
    -- 客户端按 gen 幂等接收，AI driver 也复用 self._pieceQueue，三方游标各自独立从 1 开始。
    if TetrisPieceQueue then
        local okGen, q = pcall(function() return TetrisPieceQueue.GenerateSequence(1000) end)
        if okGen and type(q) == "table" and #q == 1000 then
            self._pieceQueue = q
            -- [PQ] 跨端 table 在客户端是 sandbox wrapper（# 与索引都会崩），
            -- 故下发逗号分隔字符串，客户端解析成本地普通 table 再使用。
            self._pieceQueueStr = table.concat(q, ",")
            print("[PQ][Server/GS] 已生成并广播序列 gen=" .. tostring(sendGen) ..
                " len=1000 head=" .. TetrisPieceQueue.Head(q, 12) ..
                " strBytes=" .. tostring(#self._pieceQueueStr))
            pcall(function() self:CallClientFunctionMulticast("P7_PieceQueue", sendGen, #q, self._pieceQueueStr) end)
        else
            print("[PQ][Server/GS][WARN] 序列生成失败 " .. tostring(q))
        end
    else
        print("[PQ][Server/GS][WARN] TetrisPieceQueue 模块不可用，客户端回退本地随机")
    end
    local ok, err = pcall(function() self:CallClientFunctionMulticast("P7_AllReady", sendGen) end)
    print("[P7][Ready][Server] 全员就绪 → 广播 P7_AllReady gen=" .. tostring(sendGen) ..
        " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    if ok then
        self._readyGen = sendGen + 1   -- 本局就绪已完成，下一局需重新握手
        self._readyKeys = {}
        self._allReadyBroadcast = true
        -- [AI接管] 开局阶段退出（无快照）的接管 AI 延迟到此刻启动：AllReady 后客户端进 loading，
        -- 约 LOADING_SEC(3s) 后开战；这里同样延后 3s，避免 AI 在技能选择期独自跑完/顶出。
        if self:_takeoverActive() and not (self._takeover.snapReady) then
            local gsRef = self
            self:AddTimerOnce(3.0, function() gsRef:_spawnTakeoverDriver() end)
            print("[AITakeover][Server/GS] AllReady → 3s 后启动接管AI（开局阶段退出）")
        end
    end
end

-- [Yazhu] 客户端点 yes 后 CallServerFunction("P7_ReportBet", playerKey, amount, gen)；
-- 服务端按 playerKey 去重记账，每收到一人押注即广播 P7_BetProgress(gen, key, amount) 供对方显示金额；
-- 真人数 need=min(count,2) 全部押注后广播 P7_BetDone(gen)；
-- gen 代号防跨局/重发串扰（与 ready gen 独立，押注发生在技能选择之前）。
function ClassicGameState:P7_ReportBet(playerKey, amount, gen)
    self._betGen = self._betGen or 0
    local g = tonumber(gen) or 0
    local key = tonumber(playerKey) or 0
    local amt = tonumber(amount) or 0

    if self:_dualAIActive() then
        print("[DualAI][Server/GS] 分拆态忽略双人押注上报 key=" .. tostring(key))
        return
    end

    if g < self._betGen then
        -- gen 落后 = 漏收广播 → 补发上一版，客户端幂等
        local lastBet = self._lastBetAmount or 0
        pcall(function() self:CallClientFunctionMulticast("P7_BetDone", self._betGen - 1, lastBet) end)
        return
    end
    if g > self._betGen then
        print("[Yazhu][Server/GS][WARN] 客户端 gen 超前(" .. tostring(g) .. ">" .. tostring(self._betGen) ..
            ") playerKey=" .. tostring(key))
        return
    end

    self._betKeys = self._betKeys or {}
    if self._betKeys[key] then
        print("[Yazhu][Server/GS] 重复押注忽略 playerKey=" .. tostring(key))
        return
    end
    self._betKeys[key] = amt

    -- [Yazhu] 单方押注到达即广播进度：对方据此把 df_dou_value 从「对方正在押注」刷成金额
    local okProg, errProg = pcall(function()
        self:CallClientFunctionMulticast("P7_BetProgress", g, key, amt)
    end)
    print("[Yazhu][Server/GS] 广播押注进度 key=" .. tostring(key) .. " amount=" .. tostring(amt) ..
        " ok=" .. tostring(okProg) .. (okProg and "" or (" err=" .. tostring(errProg))))

    local playerCount = 0
    pcall(function()
        local ps = Game:GetAllPlayerStates()
        if ps and ps.Num then playerCount = ps:Num() end
    end)
    local need = math.max(1, math.min(playerCount, 2))
    -- [AI接管] 退出方不会押注且其 PlayerState 可能滞留：接管态只需在场 1 人押注即可推进
    if self:_takeoverActive() then
        need = 1
        local qk = tonumber(self._takeover.quitterKey) or 0
        if qk > 0 then self._betKeys[qk] = nil end
    end
    local betCount = 0
    for _ in pairs(self._betKeys) do betCount = betCount + 1 end
    print("[Yazhu][Server/GS] 收到押注 playerKey=" .. tostring(key) .. " amount=" .. tostring(amt) ..
        " 已押=" .. tostring(betCount) .. "/" .. tostring(need) .. " gen=" .. tostring(g) ..
        " 接管=" .. tostring(self:_takeoverActive()))

    -- [DualAI] 只有在确实要等第二位真人押注(need>=2)时才挂 10 秒超时分拆计时；
    -- 单人/接管态不需要等对方押注，挂计时器只会让已开打的对局被误分拆。
    if need >= 2 and betCount == 1 and not self:_takeoverActive() and not self._dualAIBetTimer then
        local sec = 10.0
        local okCfg, C = pcall(require, "EnvLua.Common.Tetris.TetrisConfig")
        if okCfg and C and C.DualAI then sec = tonumber(C.DualAI.BetTimeoutSec) or sec end
        self._dualAIBetFirstKey = key
        self._dualAIBetFirstAmt = amt
        self._dualAIBetTimer = self:AddTimerOnce(sec, function()
            self._dualAIBetTimer = nil
            if self:_dualAIActive() or self:_takeoverActive() then return end
            -- 本局已进流程（AllReady 广播过）就不再因押注超时分拆。
            if self._allReadyBroadcast then return end
            local cnt = 0
            for _ in pairs(self._betKeys or {}) do cnt = cnt + 1 end
            if cnt >= 2 then return end
            print("[DualAI][Server/GS] 押注超时 " .. tostring(sec) .. "s → 分拆 firstKey=" ..
                tostring(self._dualAIBetFirstKey))
            self:_enterDualAISplit("bet_timeout", self._dualAIBetFirstKey, self._dualAIBetFirstAmt)
        end)
        print("[DualAI][Server/GS] 首押注计时开始 " .. tostring(sec) .. "s key=" .. tostring(key))
    elseif (betCount >= 2 or need < 2) and self._dualAIBetTimer then
        pcall(function() self:RemoveTimer(self._dualAIBetTimer) end)
        self._dualAIBetTimer = nil
        self._dualAIBetFirstKey = nil
    end

    if betCount < need then return end

    -- [DualAI] 本局押注齐（含单人）→ 撤销残留超时计时，避免进流程后 10s 被误分拆。
    if self._dualAIBetTimer then
        pcall(function() self:RemoveTimer(self._dualAIBetTimer) end)
        self._dualAIBetTimer = nil
        self._dualAIBetFirstKey = nil
    end

    local sendGen = self._betGen
    -- [Yazhu] 取双方押注的较小值为本局最终押注额
    local finalBet = nil
    for _, amt in pairs(self._betKeys) do
        if finalBet == nil or amt < finalBet then finalBet = amt end
    end
    finalBet = finalBet or 0
    local ok, err = pcall(function() self:CallClientFunctionMulticast("P7_BetDone", sendGen, finalBet) end)
    print("[Yazhu][Server/GS] 双方押注齐 → 广播 P7_BetDone gen=" .. tostring(sendGen) ..
        " 最终押注=" .. tostring(finalBet) .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
    if ok then
        self._betGen = sendGen + 1
        self._lastBetAmount = finalBet
        -- [结算同步] 新一场开始：清掉上一场的顶出者与「本场已结算」标记，
        -- 避免残留 key 被补发广播误用、或 _betGen 未变化时整场派彩被幂等跳过。
        self._topOutKey = nil
        self._finalSettledId = nil
        -- [Eco] 只记录押注额（不托管/不扣豆）；最终结算时双方一方 +stake 一方 -stake
        if EconomyServer then
            for betKey in pairs(self._betKeys) do
                pcall(EconomyServer.RecordBet, betKey, finalBet)
            end
        end
        self._betKeys = {}
    end
end

-- [DualAI] 分拆后各自押注：只写自己的 betByKey，不再参与双人 BetDone 仲裁。
function ClassicGameState:P7_DualAIBet(playerKey, amount, gen)
    if not self:_dualAIActive() then
        print("[DualAI][Server/GS] P7_DualAIBet 到达但非分拆态，忽略 key=" .. tostring(playerKey))
        return
    end
    local key = tonumber(playerKey) or 0
    if key <= 0 then return end
    local amt = tonumber(amount) or 0
    self._dualAI.betByKey[key] = amt
    if EconomyServer then pcall(EconomyServer.RecordBet, key, amt) end
    print("[DualAI][Server/GS] 各自押注落账 key=" .. tostring(key) .. " amount=" .. tostring(amt) ..
        " gen=" .. tostring(gen) .. " dualGen=" .. tostring(self._dualAI.gen))
end

-- [DualAI] 每个真人只推进自己那局：带 targetKey 的 AllReady，另一玩家不会因此进 loading。
function ClassicGameState:P7_DualAIReady(playerKey, skillKey, gen)
    if not self:_dualAIActive() then
        print("[DualAI][Server/GS] P7_DualAIReady 到达但非分拆态，忽略 key=" .. tostring(playerKey))
        return
    end
    local key = tonumber(playerKey) or 0
    if key <= 0 then return end
    local d = self._dualAI
    d.readyKeys = d.readyKeys or {}
    -- [回归修复] 客户端定向 AllReady 丢失/早到被缓存时会每 1.5s 重发 ready；
    -- 旧实现判「重复」直接 return，补发永远等不到 → 双方都卡在 loading。
    -- 现在重复 ready 也补发一次定向 AllReady（客户端 _allReadyHandled 幂等），
    -- 只在首次 ready 排 driver 启动定时器。
    local firstReady = not d.readyKeys[key]
    if not firstReady then
        print("[DualAI][Server/GS] 重复 ready → 补发定向 AllReady key=" .. tostring(key))
    end
    d.readyKeys[key] = true
    d.skillByKey = d.skillByKey or {}
    if skillKey ~= nil then d.skillByKey[key] = skillKey end

    if (not self._pieceQueue or not self._pieceQueueStr) and TetrisPieceQueue then
        local okGen, q = pcall(function() return TetrisPieceQueue.GenerateSequence(1000) end)
        if okGen and type(q) == "table" and #q == 1000 then
            self._pieceQueue = q
            self._pieceQueueStr = table.concat(q, ",")
        end
    end
    local qStr = self._pieceQueueStr or ""
    -- len 必须是「队列元素个数」，不能传 #qStr（逗号串的字节数）：
    -- 客户端按 len 校验解析结果，传字节数会校验失败回退本地随机；旧版更会把字符串序号直接用于建板报错。
    local qLen = (self._pieceQueue and #self._pieceQueue) or 0
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P7_DualAIAllReady", key, d.gen, qLen, qStr)
    end)
    print("[DualAI][Server/GS] 定向 AllReady targetKey=" .. tostring(key) ..
        " dualGen=" .. tostring(d.gen) .. " skill=" .. tostring(skillKey) ..
        " 队列=" .. tostring(qLen) ..
        " 广播ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))

    if firstReady then
        local gsRef = self
        self:AddTimerOnce(3.0, function()
            if not gsRef:_dualAIActive() then return end
            if gsRef._spawnDualAIDriver then
                pcall(function() gsRef:_spawnDualAIDriver(key) end)
            end
        end)
    end
end

-- [PieceQueue] 客户端漏收队列时请求补发：只回传给请求方（单播），用当前 gen 标记本局
function ClassicGameState:P7_RequestPieceQueue()
    if not self._pieceQueueStr then
        print("[PQ][Server/GS] 补发请求到达但本局队列尚未生成，忽略")
        return
    end
    local ok, err = pcall(function()
        self:CallClientFunctionMulticast("P7_PieceQueue", self._readyGen - 1, #self._pieceQueue, self._pieceQueueStr)
    end)
    print("[PQ][Server/GS] 补发序列 ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

-- ===== P7：玩家名字 + 头像序号（服务端分配，保证每人不同）=====
-- 头像不传图片本身，只分配序号 index（0/1/...），客户端按序号从 AvatarUI.AvatarPresets 选图。
-- 按 playerKey 排序后按序分配，保证双端一致、序号稳定不重复。
-- 单人 AI 对手由客户端自行用 aiName + 一个避开真人的序号填充（这里只下发真人）。
function ClassicGameState:P7_RequestPlayerInfo()
    local players = Game:GetAllPlayerStates()
    if not players or not players.Num then return end
    local list = {}
    for i = 0, players:Num() - 1 do
        local ps = players:Get(i)
        if ps then
            local key, name = 0, ""
            pcall(function() if ps.GetPlayerKey then key = ps:GetPlayerKey() or 0 end end)
            pcall(function() name = ps.PlayerName or "" end)
            list[#list + 1] = { playerKey = key, name = tostring(name), avatarIndex = 0 }
        end
    end
    table.sort(list, function(a, b) return a.playerKey < b.playerKey end)
    for i, e in ipairs(list) do e.avatarIndex = i - 1 end   -- 0 基序号
    for _, e in ipairs(list) do
        print("[P7][Server/GS] 玩家信息 key=" .. tostring(e.playerKey) ..
            " name=" .. tostring(e.name) .. " avatarIndex=" .. tostring(e.avatarIndex))
    end
    local okSend, err = pcall(function() self:CallClientFunctionMulticast("P7_PlayerInfo", list) end)
    if not okSend then print("[P7][Server/GS] P7_PlayerInfo 广播失败: " .. tostring(err)) end
end

--- Callback after Actor construction is complete.
function ClassicGameState:OnPostConstruct()
end

--- Callback for Actor EndPlay.
---@param EndPlayReason EndPlayReason End play reason.
function ClassicGameState:OnReceiveEndPlay(EndPlayReason)
    -- [飘字] 回合结束强制回收 3D Actor 池，避免跨局残留旧分数
    if TetrisScorePopup then pcall(function() TetrisScorePopup.Reset() end) end
end

local CClassicGameState = WoWClass(WoWClassicGameState, nil, ClassicGameState)
return CClassicGameState
