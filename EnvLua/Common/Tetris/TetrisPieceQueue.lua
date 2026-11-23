-- [PieceQueue] 统一方块序号队列：服务端生成 1000 项，双端/AI 各自按独立游标消费。
-- 生成算法完全复用 TetrisBoard:nextPieceType()（7-bag + 道具小袋 + warmup 概率），
-- 与「原本地随机」同分布；仅循环边界做一次相邻去重（q[n] == q[1] 时替换 q[n]）。
-- 双端共享（EnvLua.Common.* 已实跑验证），本模块只依赖纯逻辑，不碰引擎 API。
local Board = require("EnvLua.Common.Tetris.TetrisBoard")

local TetrisPieceQueue = {}

-- 用「干净上下文」连调 nextPieceType：不能借 Board:new()/reset()，
-- 因为 reset 内部会 fillQueue(3) + spawn()+fillQueue(1) 偷跑消耗 4 次，且 DebugFirstItem 会被提前触发。
local function newGenContext()
    return setmetatable({
        bag = {},
        itemBag = nil,
        _lastItemType = nil,
        sinceItem = 0,
        _firstItemDone = false,
    }, { __index = Board })
end

-- 仅检查循环边界：q[n] 与 q[1] 相同时替换 q[n] 为普通块(1..7)中既 != q[1] 也 != q[n-1] 的值。
-- 队列内部（含 7-bag 跨袋边界、道具插入处）维持现有生成逻辑，不做任何改动。
function TetrisPieceQueue.FixBoundary(q)
    local n = #q
    if n < 2 or q[n] ~= q[1] then return false end
    local cand = {}
    for t = 1, 7 do
        if t ~= q[1] and t ~= q[n - 1] then cand[#cand + 1] = t end
    end
    if #cand == 0 then return false end  -- 理论上不会（7 个候选最多排除 2 个）
    q[n] = cand[math.random(1, #cand)]
    return true
end

-- 生成长度 n 的序号序列，返回 table（1 基，元素为 1..7 / 9..12）。
function TetrisPieceQueue.GenerateSequence(n)
    n = tonumber(n) or 1000
    local ctx = newGenContext()
    local q = {}
    for i = 1, n do
        q[i] = ctx:nextPieceType()
    end
    local fixed = TetrisPieceQueue.FixBoundary(q)
    print("[PQ][Gen] 生成序列 len=" .. #q .. " 边界修正=" .. tostring(fixed) ..
        " first=" .. tostring(q[1]) .. " last=" .. tostring(q[#q]))
    return q
end

-- 诊断串：前 count 项（默认 12），便于服务端/客户端日志比对。
function TetrisPieceQueue.Head(q, count)
    count = math.min(count or 12, q and #q or 0)
    local parts = {}
    for i = 1, count do parts[i] = tostring(q[i]) end
    return table.concat(parts, ",")
end

return TetrisPieceQueue
