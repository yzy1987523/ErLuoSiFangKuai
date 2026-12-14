-- 俄罗斯方块 AI 对手：纯逻辑，给定 board 计算最优落点 {rot, x}。
-- 评分采用经典特征（消行 / 空洞 / 凹凸 / 总高），偏好消行多、空洞少、表面平整的摆放。
local TetrisConfig = require("EnvLua.Common.Tetris.TetrisConfig")

local TetrisAI = {}

-- 复制当前盘面（仅值），用于模拟落子后评估
local function cloneGrid(board)
    local g = {}
    for r = 1, board.rows do
        g[r] = {}
        for c = 1, board.cols do
            g[r][c] = board.grid[r][c]
        end
    end
    return g
end

-- [Bot 多样性] 打法风格权重：不同风格对同一组特征给出不同优先级，令 AI 落子不再千篇一律。
-- default 完全等于历史权重（opts=nil 时走它），保证真人提示/P1Verify 探针行为不变。
local STYLE_WEIGHTS = {
    default    = { line = 120, hole = 70, land = 4,  bump = 2,   agg = 0.5 },
    lineHunter = { line = 155, hole = 55, land = 3,  bump = 1,   agg = 0.3 },  -- 激进追消行
    flatStack  = { line = 100, hole = 85, land = 2,  bump = 6,   agg = 1.2 },  -- 求表面平整
    digger     = { line = 90,  hole = 40, land = 10, bump = 1.5, agg = 0.4 },  -- 压低堆叠
}
local STYLE_NAMES = { "default", "lineHunter", "flatStack", "digger" }

-- 评估一个盘面：分数越高越好（Dellacherie 风格特征：消行/落地高度/空洞/凹凸）
-- maxHeight 为落子后盘面最高点（行号越小越高），用于计算落地高度惩罚。
local function evaluate(g, rows, cols, maxHeight, w)
    local heights = {}
    local holes = 0
    for c = 1, cols do
        local h = 0
        local seen = false
        for r = 1, rows do
            if g[r][c] ~= nil then
                if not seen then h = rows - r + 1; seen = true end
            elseif seen then
                holes = holes + 1   -- 悬空空位 = 空洞
            end
        end
        heights[c] = h
    end
    local agg = 0
    for c = 1, cols do agg = agg + heights[c] end
    local bump = 0
    for c = 1, cols - 1 do bump = bump + math.abs(heights[c] - heights[c + 1]) end
    local lines = 0
    for r = 1, rows do
        local full = true
        for c = 1, cols do
            if g[r][c] == nil then full = false; break end
        end
        if full then lines = lines + 1 end
    end
    -- [AI 改进] 落地高度：块堆得越高越差（y 越小越高）。用最高点代替误伤平铺的 agg 线性惩罚，
    -- 让 AI 愿意保留规整空行做消行，而不是为避免增高把方块摊得到处都是。
    local landing = rows - (maxHeight or rows) + 1   -- 越高 landing 越大
    -- 权重：消行奖励最大，空洞惩罚最重，落地高度/凹凸次之；w 由打法风格决定（nil=default 历史值）
    w = w or STYLE_WEIGHTS.default
    return lines * w.line - holes * w.hole - landing * w.land - bump * w.bump - agg * w.agg
end

-- 计算当前下落方块的落点。返回 {rot=旋转态, x=列, y=落点行} 或 nil（无合法落点=即将顶出）。
-- quality 保留以兼容调用方；落点由 opts 决定：
--   opts = nil            → 历史确定性行为（default 权重 + 严格取最优），真人提示/P1Verify 不变。
--   opts = { style, rng, jitter } → Bot 多样性：按风格评分，在「分数 >= 最优 - jitter」的近优候选里
--                              用 rng 抽一个，使同盘面不再唯一解；seed 由 driver 给定故可复现。
function TetrisAI.bestMove(board, quality, opts)
    local cols = board.cols
    local rows = board.rows
    local active = board:getActive()
    if not active then return nil end
    -- 注意：下面的 local type = active.type 会遮蔽全局 type()，故 opts 类型判定必须放在它之前。
    local diverse = type(opts) == "table"
    local type = active.type

    local w = diverse and (STYLE_WEIGHTS[opts.style] or STYLE_WEIGHTS.default) or STYLE_WEIGHTS.default
    local rng = diverse and opts.rng or nil
    local jitter = diverse and (tonumber(opts.jitter) or 0) or 0
    -- 确定性模式（opts=nil）：严格 > 取第一个最优；多样性模式：收集所有近优候选供抽选
    local candidates = {}
    local best = nil
    local bestScore = -1e9
    for rot = 1, 4 do
        local cells = board:getPieceCells(type, rot)
        for x = 1, cols do
            -- 顶部合法性（y=1）；不合法直接跳过该列
            if board:canPlace({ type = type }, x, 1, rot) then
                -- 向下落到最低合法位置
                local y = 1
                while board:canPlace({ type = type }, x, y + 1, rot) do y = y + 1 end
                -- 模拟落子后的盘面
                local g = cloneGrid(board)
                local maxHeight = rows  -- 落子后最高点（行号最小者）
                for _, cc in ipairs(cells) do
                    local gr = y + cc.r - 1
                    local gc = x + cc.c - 1
                    if gr >= 1 and gr <= rows and gc >= 1 and gc <= cols then
                        g[gr][gc] = type
                        if gr < maxHeight then maxHeight = gr end
                    end
                end
                local sc = evaluate(g, rows, cols, maxHeight, w)
                if not diverse then
                    if sc > bestScore then
                        bestScore = sc
                        best = { rot = rot, x = x, y = y }
                    end
                else
                    if sc > bestScore then bestScore = sc end
                    candidates[#candidates + 1] = { rot = rot, x = x, y = y, score = sc }
                end
            end
        end
    end

    if not diverse then return best end
    -- [近优候选] 只保留分数接近最优的解，避免抽到明显糟糕的落点；jitter 越大变化越多。
    local pool = {}
    for _, c in ipairs(candidates) do
        if c.score >= bestScore - jitter then pool[#pool + 1] = c end
    end
    if #pool == 0 then return candidates[1] end
    local pick
    if rng and #pool > 1 then
        local ok, idx = pcall(function()
            local r = rng()
            return math.floor((r or 0) * #pool) + 1
        end)
        if not ok or not idx or idx < 1 or idx > #pool then idx = 1 end
        pick = pool[idx]
    else
        pick = pool[1]
    end
    return { rot = pick.rot, x = pick.x, y = pick.y }
end

-- 供 driver 按 seed 选风格（避免各调用方硬编码风格名）
function TetrisAI.PickStyle(rng)
    if type(rng) ~= "function" then return "default" end
    local ok, idx = pcall(function() return math.floor((rng() or 0) * #STYLE_NAMES) + 1 end)
    if not ok or not idx or idx < 1 or idx > #STYLE_NAMES then idx = 1 end
    return STYLE_NAMES[idx]
end

return TetrisAI
