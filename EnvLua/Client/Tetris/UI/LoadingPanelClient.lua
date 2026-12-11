-- LoadingPanelClient：客户端动态 Loading 面板（资源 UMG 方式），参考 SoundPanelClient 实现。
-- 双方选完技能后由本地加载 loading CanvasPreset，显示遮罩 + 进度条 0→100，进入对局时隐藏。
-- 资源层级（控件名见结构图）：
--   loading > 正方形 27(遮罩背景图) / 默认进度条 1(进度条) / loading_text(文本)
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/LuaHint/WoWClientCustomUIProgressBar.lua  SetMinValue / SetMaxValue / SetValue @ClientOnly（对象方法）
--   Core/LuaHint/WoWClientCustomUIText.lua:18      SetTextContent(Text) @ClientOnly
--   Core/WoWClientUserWidget.lua                   GetWidgetFromName / GetAllWidgets / SetVisible / SetZOrder @ClientOnly
--
-- 设计：
--   - 进度条走对象方法（SetMinValue/SetMaxValue/SetValue），无需 UUID；值每次都写（引擎不缓存）。
--   - loading_text 多语言：内置 zh/en/ar 三语文案（与 Config.LangUI.Contents 的加载中条目一致），
--     按 deps.getLang() 刷新；切语言时由 TetrisClient 调 RefreshLang() 同步。
--   - 资源未注册（AssetRef[key]=nil）时回退旧预置面板（ClientUI:ShowLoading/HideLoading）。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local LoadingPanelClient = {}
LoadingPanelClient.__index = LoadingPanelClient

local BG_NAME = "正方形 27"
local BAR_NAME = "默认进度条 1"
local TEXT_NAME = "loading_text"
local LOADING_TEXTS = { "加载中...", "Loading...", "جارٍ التحميل..." }

function LoadingPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.bg = nil
    o.bar = nil
    o.text = nil
    o.visible = false
    o.progressGen = 0
    return o
end

-- 动态面板是否可用：配置 key 存在且 AssetRef 已注册（未注册时上层走旧预置面板）
function LoadingPanelClient:HasDynamicPanel()
    local key = (Config.LoadingPanel or {}).ClientPanelKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function LoadingPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

local function setVisible(w, visible)
    if not w then return end
    pcall(function() w:SetVisible(visible) end)
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    if okU and uuid then
        pcall(function() CustomUIAPI.SetWidgetVisible(nil, uuid, visible) end)
        pcall(function() CustomUIAPI.SetWidgetVisible(nil, tostring(uuid), visible) end)
    end
end

-- 显示面板：canvas → 全部子控件；缓存 bg/bar/text + 提层级
function LoadingPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Loading")
    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    local okA, all = pcall(function() return canvas:GetAllWidgets() end)
    if okA and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            for i = 0, (tonumber(n) or 0) - 1 do
                local okC, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okC and w then setVisible(w, true) end
            end
        end
    end
    self.bg = self:_widget(BG_NAME)
    self.bar = self:_widget(BAR_NAME)
    self.text = self:_widget(TEXT_NAME)
    self:SetProgress(0)
    self:RefreshLang()
end

-- 进度条 0~100（对象方法，无需 UUID；值每次写）
function LoadingPanelClient:SetProgress(value)
    local bar = self.bar
    if not bar then return end
    local v = math.max(0, math.min(100, tonumber(value) or 0))
    pcall(function() bar:SetMinValue(0) end)
    pcall(function() bar:SetMaxValue(100) end)
    pcall(function() bar:SetValue(v) end)
end

-- loading_text 多语言（与 Config.LangUI.Contents「加载中」条目文案一致）
function LoadingPanelClient:RefreshLang()
    if not self.text then return end
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    local t = LOADING_TEXTS[lang]
    pcall(function() self.text:SetTextContent(t) end)
end

-- 显示 loading：懒加载 canvas（首次）→ 显示 → 进度动画 0→100；资源未注册时回退旧面板
function LoadingPanelClient:Show()
    self.visible = true
    local myGen = (self.progressGen or 0) + 1
    self.progressGen = myGen
    if self.canvas then
        self:_showAll()
        self:_startProgress(myGen)
        return
    end
    if self.loading then return end
    local key = (Config.LoadingPanel or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        if self.deps.fallbackShow then self.deps.fallbackShow() end
        return
    end
    self.loading = true
    local ok = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            if not canvas then
                if self.deps.fallbackShow then self.deps.fallbackShow() end
                return
            end
            -- 异步加载期间可能已被 Hide（如提前进入对局）→ 不再弹出遮罩
            if not self.visible then return end
            self.canvas = canvas
            self:_showAll()
            self:_startProgress(myGen)
        end)
    end)
    if not ok then
        self.loading = false
        if self.deps.fallbackShow then self.deps.fallbackShow() end
    end
end

-- 进度动画：LoadingTime 秒内 0→100，每 0.5s 走一格；令牌 myGen 防止旧动画残留
function LoadingPanelClient:_startProgress(myGen)
    local duration = Config.LoadingTime or 3
    local step, elapsed = 0.5, 0
    local function tick()
        if self.progressGen ~= myGen or not self.visible then return end
        elapsed = elapsed + step
        self:SetProgress(math.min(100, math.floor(elapsed / duration * 100 + 0.5)))
        if elapsed < duration then self.host:AddTimerOnce(step, tick) end
    end
    tick()
end

-- 隐藏 loading：杀进度动画 + 隐藏 canvas；资源未注册时回退旧面板
function LoadingPanelClient:Hide()
    self.visible = false
    self.progressGen = (self.progressGen or 0) + 1
    if not self.canvas then
        if self.deps.fallbackHide then self.deps.fallbackHide() end
        return
    end
    pcall(function() self.canvas:SetVisible(false) end)
    -- [回归修复] Show() 的 _showAll() 对每个子控件单独下发过 SetWidgetVisible(true)：
    -- 只隐藏父 canvas 时，CustomUIAPI 层子控件仍是 visible=true，任何一次父面板被带出
    -- 都会把 loading 遮罩重新显示，且之后没有第二次 Hide → 表现为「卡在 loading」。
    local okA, all = pcall(function() return self.canvas:GetAllWidgets() end)
    if okA and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            for i = 0, (tonumber(n) or 0) - 1 do
                local okC, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okC and w then setVisible(w, false) end
            end
        end
    end
end

function LoadingPanelClient:Destroy()
    self.visible = false
    self.progressGen = (self.progressGen or 0) + 1
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.bg, self.bar, self.text = nil, nil, nil
end

return LoadingPanelClient
