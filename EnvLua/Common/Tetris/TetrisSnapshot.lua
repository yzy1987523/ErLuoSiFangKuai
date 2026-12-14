-- 棋盘快照：把 Board 的渲染相关状态打包成可跨端传输的精简 table。
-- 供 P2 验证「服务端发快照 → 客户端收快照 → ApplySnapshot 渲染」链路。
-- 纯 Lua，不依赖引擎 API，双端可用。
local TetrisSnapshot = {}

local Board = require("EnvLua.Common.Tetris.TetrisBoard")
local TetrisConfig = require("EnvLua.Common.Tetris.TetrisConfig")

-- grid 用扁平字符串编码：每格 1 字符（空='.'，色 1..8 用字符 '1'..'8'，道具格用其 item 值字符）。
-- [压缩] 行尾的 '.' 省略；全空行写成单个 '.'。空盘 20x10 从 219 字节降到 39 字节。
-- ApplyToBoard/ToRenderState 解析时超出行长的列一律当空格，故解析端无需改动。
-- 之所以不用嵌套 table，是为规避 RPC 对深层 table 的未知限制；扁平字符串最稳。
function TetrisSnapshot.EncodeGrid(board)
    local rows, cols = board.rows, board.cols
    local lines = {}
    for r = 1, rows do
        local buf = {}
        local lastFilled = 0
        for c = 1, cols do
            local cell = board.grid[r] and board.grid[r][c]
            local ch = "."
            if not cell then
                ch = "."
            elseif type(cell) == "number" then
                ch = tostring(cell)
            elseif type(cell) == "table" then
                -- { color=..., item=... }：优先用 item（道具块），否则 color
                local v = cell.item or cell.color or 0
                ch = string.char(48 + (v % 10))  -- 0->'0' 9->'9'
            end
            buf[c] = ch
            if ch ~= "." then lastFilled = c end
        end
        if lastFilled == 0 then
            lines[#lines + 1] = "."
        else
            lines[#lines + 1] = table.concat(buf, "", 1, lastFilled)
        end
    end
    return table.concat(lines, "|")   -- 行间用 | 分隔
end

-- 从真实 Board 实例构造快照 table。
function TetrisSnapshot.Capture(board, meta)
    local a = board:getActive()
    return {
        rows = board.rows,
        cols = board.cols,
        grid = TetrisSnapshot.EncodeGrid(board),
        active = a and { type = a.type, rot = a.rot, x = a.x, y = a.y } or nil,
        activeCells = board.getActiveCells and board:getActiveCells() or nil,  -- P4 对手盘活动块渲染
        score = board.score or 0,
        lines = board.lines or 0,
        level = board.level or 1,
        over = board.isGameOver and true or false,
        -- [AI接管] 续盘所需：预览队列 + hold，跨端用扁平 number 数组/单值，避免 table 深层嵌套
        nextQueue = board.getNextQueue and board:getNextQueue() or board.nextQueue or nil,
        holdType = board.getHoldType and board:getHoldType() or board.holdType or nil,
        tag = meta and meta.tag or "",            -- 发送方标识（AI/对手）
        senderKey = meta and meta.senderKey or 0, -- P5-5b 双人快照：发送者 playerKey，客户端据此过滤自己
    }
end

-- 从快照 table 还原可读信息（P2 只做校验打印，P4 接 Renderer）。
function TetrisSnapshot.Describe(snap)
    if type(snap) ~= "table" then return "非法快照:" .. tostring(snap) end
    local gridLen = snap.grid and #snap.grid or 0
    local rowCount = 0
    if type(snap.grid) == "string" then
        for _ in snap.grid:gmatch("[^|]+") do rowCount = rowCount + 1 end
    end
    return string.format("tag=%s %dx%d grid字符数=%d 行数=%d score=%s lines=%s level=%s over=%s active=%s",
        tostring(snap.tag), tostring(snap.cols), tostring(snap.rows), gridLen, rowCount,
        tostring(snap.score), tostring(snap.lines), tostring(snap.level), tostring(snap.over),
        snap.active and (tostring(snap.active.type) .. "@" .. tostring(snap.active.x) .. "," .. tostring(snap.active.y)) or "nil")
end

-- 把快照写回一个 Board 实例的渲染相关字段（P3 用于本地镜像校验；P4 供对手盘 Renderer 读取）。
function TetrisSnapshot.ApplyToBoard(snap, board)
    if type(snap) ~= "table" or not board then return false end
    local rows, cols = snap.rows or board.rows, snap.cols or board.cols
    board.rows, board.cols = rows, cols
    board.grid = board.grid or {}
    local rowIdx = 0
    for line in tostring(snap.grid or ""):gmatch("[^|]+") do
        rowIdx = rowIdx + 1
        if rowIdx <= rows then
            board.grid[rowIdx] = board.grid[rowIdx] or {}
            for c = 1, cols do
                local ch = line:sub(c, c)
                if ch == "." or ch == "" then
                    board.grid[rowIdx][c] = nil
                else
                    local v = tonumber(ch)
                    if v then board.grid[rowIdx][c] = { color = v } end
                end
            end
        end
    end
    board.score = snap.score or 0
    board.lines = snap.lines or 0
    board.level = snap.level or 1
    board.isGameOver = snap.over and true or false
    board.active = snap.active and {
        type = snap.active.type, rot = snap.active.rot, x = snap.active.x, y = snap.active.y,
    } or nil
    -- [AI接管] 续盘：预览队列/hold 有则还原，无则沿用 Board 自带随机序列（不视为错误）
    if type(snap.nextQueue) == "table" and #snap.nextQueue > 0 then
        board.nextQueue = {}
        for i = 1, #snap.nextQueue do board.nextQueue[i] = snap.nextQueue[i] end
    end
    if snap.holdType ~= nil then board.holdType = snap.holdType end
    return true
end

-- 把快照转成 ClientRenderer 需要的 RenderState（对手盘渲染用）。
-- RenderState: grid[row][col]={color=1..8,item=nil}, active={cells={{row,col,colorType}}}, ghost=nil
function TetrisSnapshot.ToRenderState(snap)
    local rs = { grid = {}, active = nil, ghost = nil, nextQueue = {}, holdType = nil, effects = {} }
    if type(snap) ~= "table" then return rs end
    local rows, cols = snap.rows or 20, snap.cols or 10
    local r = 0
    for line in tostring(snap.grid or ""):gmatch("[^|]+") do
        r = r + 1
        if r <= rows then
            rs.grid[r] = {}
            for c = 1, cols do
                local ch = line:sub(c, c)
                if ch ~= "." and ch ~= "" then
                    local v = tonumber(ch)
                    if v then rs.grid[r][c] = { color = v } end
                end
            end
        end
    end
    if type(snap.activeCells) == "table" and #snap.activeCells > 0 then
        rs.active = { cells = snap.activeCells }
    elseif snap.active then
        rs.active = { type = snap.active.type, rot = snap.active.rot, x = snap.active.x, y = snap.active.y, cells = {} }
    end
    return rs
end

-- ===================== 对手盘帧（AIDriver 下发 / 真人上报与中转共用） =====================
-- 帧是扁平标量 (gridVer, grid, act, score, over)：grid 只在盘面变化或定期关键帧时携带，其余帧为 ""；
-- 活动块压成一个整数 act；activeCells / tag 等对手盘渲染可推导或不用的字段不上线。

-- 十进制分段，日志里可直读：type*100000 + rot*10000 + (x+50)*100 + (y+50)；0 = 无活动块。
-- x/y 加偏移以容纳踢墙后的负值；type≤12、rot≤4 时最大约 125 万，varint 3 字节。
local ACTIVE_XY_OFFSET = 50
-- 画面没变时的补发间隔（秒）：防止接收端尚未就绪时丢掉唯一一份
local HEARTBEAT_INTERVAL = 1.0
-- 不带盘面的帧至少每隔这么久补带一次完整盘面（秒），接收端偶发漏收也能自愈
local KEYFRAME_INTERVAL = 3.0
-- 盘面版本号本 VM 内递增（16383 回绕，varint 不超 2 字节）：多个发送方、前后多局都不会撞号
local gridVerSeq = 0

function TetrisSnapshot.PackActive(a)
    if not a then return 0 end
    return a.type * 100000 + a.rot * 10000 + (a.x + ACTIVE_XY_OFFSET) * 100 + (a.y + ACTIVE_XY_OFFSET)
end

function TetrisSnapshot.UnpackActive(n)
    n = tonumber(n) or 0
    if n <= 0 then return nil end
    return {
        type = math.floor(n / 100000),
        rot = math.floor(n / 10000) % 10,
        x = math.floor(n / 100) % 100 - ACTIVE_XY_OFFSET,
        y = n % 100 - ACTIVE_XY_OFFSET,
    }
end

-- 发送端状态：记录上次发出的画面，按统一规则节流、分配盘面版本号、决定本帧是否携带完整盘面。
local FrameSender = {}
FrameSender.__index = FrameSender

-- minInterval：画面变化时两次发送的最小间隔（秒）；由定时器驱动、本身已够稀疏的发送方传 0。
function TetrisSnapshot.NewFrameSender(minInterval)
    return setmetatable({ minInterval = minInterval or 0, gridVer = 0 }, FrameSender)
end

-- 采样当前盘面：返回 nil = 本次不发；否则返回待发帧 { gridVer, grid, withGrid, act, score, over }，发出后调 Commit。
-- 首份、over 立即发；force 也立即发且必带完整盘面（终局补发、消行当帧等）。
function FrameSender:Next(board, now, force)
    local f = {
        grid = TetrisSnapshot.EncodeGrid(board),
        act = TetrisSnapshot.PackActive(board:getActive()),
        score = board.score or 0,
        over = board.isGameOver and 1 or 0,
    }
    local gridChanged = f.grid ~= self.grid
    if not (force or self.sentAt == nil or f.over == 1) then
        local elapsed = now - self.sentAt
        if not gridChanged and f.act == self.act and f.score == self.score then
            if elapsed < HEARTBEAT_INTERVAL then return nil end
        elseif elapsed < self.minInterval then
            return nil
        end
    end
    if gridChanged then
        gridVerSeq = gridVerSeq % 16383 + 1
        self.gridVer = gridVerSeq
    end
    f.gridVer = self.gridVer
    f.withGrid = gridChanged or force or f.over == 1
        or self.gridSentAt == nil or now - self.gridSentAt >= KEYFRAME_INTERVAL
    return f
end

function FrameSender:Commit(f, now)
    self.grid, self.act, self.score = f.grid, f.act, f.score
    self.sentAt = now
    if f.withGrid then self.gridSentAt = now end
end

-- 接收端：把一帧还原成与 Capture 同形状的快照（tag/senderKey 由调用方补），对手盘渲染链路无需改动。
-- cache 由接收方按发送方长期持有，记录最近收到的盘面及其版本号：grid="" 时沿用同版本缓存；
-- 版本对不上说明漏收了带盘面的帧，返回 nil，等发送方下一个关键帧自愈，避免把活动块画在旧盘面上。
function TetrisSnapshot.FromFrame(cache, gridVer, grid, act, score, over)
    if type(grid) == "string" and grid ~= "" then
        cache.grid, cache.gridVer = grid, gridVer
    elseif cache.grid == nil or cache.gridVer ~= gridVer then
        return nil
    end
    local rows, cols = TetrisConfig.Board.Rows, TetrisConfig.Board.Cols
    local active = TetrisSnapshot.UnpackActive(act)
    return {
        rows = rows,
        cols = cols,
        grid = cache.grid,
        active = active,
        activeCells = active and Board.getActiveCells({ active = active, rows = rows, cols = cols }) or nil,
        score = tonumber(score) or 0,
        over = over == 1,
    }
end

-- [AI接管] 续盘信息：「行数,等级,hold,预览队列...」的逗号分隔整数串（hold 为空记 0）。
-- 只有真人上报携带（变化时/带盘面时），服务端留底给 AI 接管续盘；对手盘渲染不用，中转时不下发。
function TetrisSnapshot.EncodeResume(board)
    local parts = { board.lines or 0, board.level or 1, board.holdType or 0 }
    local q = board.nextQueue or {}
    for i = 1, #q do parts[#parts + 1] = q[i] end
    return table.concat(parts, ",")
end

function TetrisSnapshot.ApplyResume(snap, s)
    if type(s) ~= "string" or s == "" then return end
    local v = {}
    for n in s:gmatch("[^,]+") do v[#v + 1] = tonumber(n) or 0 end
    snap.lines = v[1] or 0
    snap.level = v[2] or 1
    snap.holdType = (v[3] or 0) > 0 and v[3] or nil
    local q = {}
    for i = 4, #v do q[#q + 1] = v[i] end
    snap.nextQueue = q
end

return TetrisSnapshot
