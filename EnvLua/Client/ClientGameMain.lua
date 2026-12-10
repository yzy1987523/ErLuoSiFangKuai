-- ClientGameMain: editor-only GameMain for first-wave sandbox users.
-- Provides readable examples for VP events and AddEnvControlEvent usage.
---@class ClientGameMain:WoWGameMain
local ClientGameMain = {}

function ClientGameMain:ctor()
    print("[ClientGameMain]ctor")
end

-- 延迟 require TetrisClient（加载期 require 会因 WoWClass 未注入 / Core 内部模块白名单报错）
local TetrisClient = nil
local function GetTetrisClient()
    if not TetrisClient then
        TetrisClient = require("EnvLua.Client.Tetris.TetrisClient")
    end
    return TetrisClient
end

-- 客户端本地锁镜头输入：nil = 本地玩家，触屏/鼠标转视角一并屏蔽，不影响移动。
-- 回读 IsCameraInputLocked 作为运行时验证：accepted 为引擎是否接受请求，IsLocked 为实际锁定态。
local function SetCameraInputLocked(locked)
    if type(CameraAPI) ~= "table" then
        print("[ClientGameMain][Cam] CameraAPI 未注入，跳过镜头锁")
        return false
    end
    local okCall, accepted = pcall(function()
        return CameraAPI.LockCameraInput(nil, locked)
    end)
    local okQuery, lockedState = pcall(function()
        return CameraAPI.IsCameraInputLocked(nil)
    end)
    print("[ClientGameMain][Cam] LockCameraInput(" .. tostring(locked) .. ")"
        .. " pcall=" .. tostring(okCall) .. " accepted=" .. tostring(accepted)
        .. " | IsLocked=" .. tostring(okQuery and lockedState or ("查询失败:" .. tostring(lockedState))))
    return okCall and accepted == true
end

--- OnStart: 引擎加载期回调。OnStart / OnGameStart 存在引擎自带的时机问题（GameState、玩家、
-- UI 控件等可能尚未就绪），不作为游戏入口；真正入口统一放到 OnRoundStart。
function ClientGameMain:OnStart()
    print("[ClientGameMain]OnStart (跳过：入口在 OnRoundStart)")
end

--- OnGameStart: Callback when game process enters start.
function ClientGameMain:OnGameStart()
    print("[ClientGameMain]OnGameStart (跳过：入口在 OnRoundStart)")
end

--- OnRoundStart: 真正的游戏入口。
---@param Round number Current round index.
function ClientGameMain:OnRoundStart(Round)
    print("[ClientGameMain]OnRoundStart", Round)
    -- 构建版本确认：由 wow-sync.ps1 每次 push/sync 自增，用来确认当前跑的是否为最新上传版本
    local okVer, ver = pcall(function() return require("EnvLua.Common.BuildVersion") end)
    print("[BuildVersion] Client = " .. tostring(okVer and ver or ("读取失败:" .. tostring(ver))))
    -- 游戏入口一次性初始化：锁镜头 + 创建客户端总控（准备界面流程 + UI + 音效；对局交给 Battle）。
    -- OnRoundStart 可能被多次回调，用 self.client 守卫避免重复 new/Init。
    if not self.client then
        -- 整个游戏进程禁用转镜头：从开始界面起锁定，进程结束前再解锁
        SetCameraInputLocked(true)
        local ok, err = pcall(function()
            local Client = GetTetrisClient()
            self.client = Client:new(self)
            self.client:Init()
        end)
        if not ok then print("[ClientGameMain] 创建 TetrisClient 失败: " .. tostring(err)) end
    end
    -- 转发给总控：显示准备界面（点开始→难度→技能→Loading→Battle 双盘对战）
    if self.client then pcall(function() self.client:OnRoundStart() end) end
end

--- OnRoundEnd: Callback when a round ends.
---@param Round number Current round index.
function ClientGameMain:OnRoundEnd(Round)
    print("[ClientGameMain]OnRoundEnd", Round)
    if self.client then pcall(function() self.client:OnRoundEnd() end) end
end

--- OnGameEnd: Callback when game process finishes.
function ClientGameMain:OnGameEnd()
    print("[ClientGameMain]OnGameEnd")
end

--- OnDestroy: Cleanup callback before sandbox VM release. VP events registered via AddVPEvent are auto-removed after this callback returns
function ClientGameMain:OnDestroy()
    print("[ClientGameMain]OnDestroy")
    -- 进程释放前解锁，避免引擎跨进程残留锁定态
    SetCameraInputLocked(false)
    if self.client then pcall(function() self.client:OnDestroy() end) end
end

local CWoWGameMain = require("EnvLua.Core.WoWGameMain")
local CClientGameMain = WoWClass(CWoWGameMain, nil, ClientGameMain)
return CClientGameMain
