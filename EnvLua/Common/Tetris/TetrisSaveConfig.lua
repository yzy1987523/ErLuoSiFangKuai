-- TetrisSaveConfig：玩家存档配置表（双端共享）
-- 声明存档字段 key 与默认值；真实读写走服务端 CustomSaveAPI（ServerOnly，见 Core/LuaHint/CustomSaveAPI.lua），
-- 接入 RPC 前由本模块维护客户端运行时余额镜像，供装扮/确认/开始界面共用。
-- SaveDataKey 支持点号分层；新增存档字段时，在 Keys 与 Defaults 中各加一项即可。
local TetrisSaveConfig = {
    -- 存档字段 → SaveDataKey
    Keys = {
        Beans = "Tetris.Beans",   -- 豆数
    },

    -- 存档缺失 / 首次玩时的默认值
    Defaults = {
        Beans = 1000,
    },
}

local runtimeBeans = nil

-- 当前余额（首次读取取默认值）
function TetrisSaveConfig.GetBeans()
    if runtimeBeans == nil then
        runtimeBeans = tonumber(TetrisSaveConfig.Defaults.Beans) or 0
    end
    return runtimeBeans
end

function TetrisSaveConfig.SetBeans(v)
    runtimeBeans = math.max(0, tonumber(v) or 0)
    return runtimeBeans
end

-- 扣豆；余额不足返回 false 且不扣
function TetrisSaveConfig.SpendBeans(n)
    n = tonumber(n) or 0
    if n <= 0 then return true end
    local cur = TetrisSaveConfig.GetBeans()
    if cur < n then return false end
    runtimeBeans = cur - n
    return true
end

return TetrisSaveConfig
