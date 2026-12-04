-- UILayers：客户端动态 UMG 面板的层级管理。
-- 所有动态面板统一从这里取 ZOrder，避免各自写死 9999 导致互相遮挡。
-- 约定：数值越大越靠前；开始界面 < 浮层面板（声音/多语言/装扮等）< 弹窗（解锁确认）< loading 遮罩 < 对方退出提示。
-- 层级值在 TetrisConfig.UILayers 配置，调层级只改配置、不改各面板代码。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")

local UILayers = {}

local DEFAULT = { Start = 100, Panel = 200, Modal = 250, Loading = 300, Quit = 400 }

function UILayers.Z(name)
    local v = (Config.UILayers or {})[name]
    if type(v) ~= "number" then v = DEFAULT[name] or 0 end
    return v
end

-- 把 canvas 设到指定层级；返回是否调用成功
function UILayers.Apply(canvas, name)
    if not canvas then return false end
    local ok = pcall(function() canvas:SetZOrder(UILayers.Z(name)) end)
    return ok
end

return UILayers
