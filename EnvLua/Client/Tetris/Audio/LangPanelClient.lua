-- LangPanelClient：客户端动态多语言设置面板（资源 UMG 方式），参考 SoundPanelClient 实现。
-- 点击开始界面的语言入口时由客户端本地加载 languagepanela CanvasPreset，
-- 用控件对象方法开交互/高亮语言图标，按 UUID 绑定关闭 + 3 个语言按钮。
-- 资源层级（控件名见 .codebuddy/widgets.txt）：
--   languagepanel > language_bg_0/1/2 / language_btn_close / language_line_btn_0/1/2 / language_icon_0/1/2
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientWidget.lua:18         GetInstanceUUID()->number|nil（CustomUIClicked @listen 用）
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity / SetImageOpacity @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
--
-- 设计：language_icon_0/1/2 是 3 个语言的高亮指示器（标准图），运行时按当前语言高亮对应图标
--       （亮一个、暗两个）。点击语言按钮 → deps.setLang(i) → ui:SetLang()（内部刷全局 Contents
--       + 多语言组件），再 Refresh() 更新本面板高亮。全局 Contents 刷新不在本模块做。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local LangPanelClient = {}
LangPanelClient.__index = LangPanelClient

local EV_CLICK = 120000
local CLOSE_BTN = "language_btn_close"
local LINE_BTNS = { "language_line_btn_0", "language_line_btn_1", "language_line_btn_2" }
local ICONS     = { "language_icon_0", "language_icon_1", "language_icon_2" }  -- 高亮指示器（zh/en/ar）
local CONTAINERS = { "languagepanel", "language_bg_0", "language_bg_1", "language_bg_2" }

function LangPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.widgets = {}
    o.visible = false
    return o
end

function LangPanelClient:_widget(name)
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

-- 显示面板：canvas → root → 容器 → 全部子控件；缓存按钮/图标并开交互、恢复不透明度、提层级
function LangPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Panel")

    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    for _, nm in ipairs(CONTAINERS) do
        local w = self:_widget(nm)
        if w then setVisible(w, true) end
    end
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

    -- 缓存按钮 + 开交互 + 恢复不透明度；图标稍后由 Refresh 按语言高亮
    for _, name in ipairs({ CLOSE_BTN, LINE_BTNS[1], LINE_BTNS[2], LINE_BTNS[3],
                           ICONS[1], ICONS[2], ICONS[3] }) do
        local w = self:_widget(name)
        if w then
            self.widgets[name] = w
            pcall(function() w:SetInteraction(true) end)
            pcall(function() w:SetOpacity(1.0) end)
        end
    end
    self:Refresh()
end

-- 高亮当前语言图标：亮的 opacity=1，其余 opacity=0（图标是标准图，只切透明度）
function LangPanelClient:Refresh()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    for i, name in ipairs(ICONS) do
        local w = self.widgets[name]
        if w then
            local on = (i == lang)
            pcall(function() w:SetVisible(on) end)
            pcall(function() w:SetImageOpacity(on and 1.0 or 0.0) end)
        end
    end
end

function LangPanelClient:RefreshLang()
    self:Refresh()
end

-- 官方标准按钮绑定：uuid 必须 number
function LangPanelClient:_bindButton(name, fn)
    local w = self.widgets[name]
    if not w then return end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then return end
    self.host:AddVPEvent(EV_CLICK, function(_self, _ps)
        fn()
        self:Refresh()
    end, self, n)
end

function LangPanelClient:_build()
    self:_bindButton(CLOSE_BTN, function()
        if self.deps.onClose then self.deps.onClose() end
        self:Close()
    end)
    for i, name in ipairs(LINE_BTNS) do
        local lang = i
        self:_bindButton(name, function()
            if self.deps.setLang then self.deps.setLang(lang) end
        end)
    end
end

-- 点击入口：懒加载 canvas（首次）→ 显示 → 绑定 → 高亮；资源未注册时回退旧预置面板
function LangPanelClient:Open()
    self.visible = true
    if self.canvas then
        self:_showAll()
        return
    end
    if self.loading then return end
    local key = (Config.LangUI or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        if self.deps.fallbackOpen then self.deps.fallbackOpen() end
        return
    end
    self.loading = true
    local ok = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            if not canvas then return end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            if self.deps.onOpen then self.deps.onOpen() end
            -- 引擎加载后可能异步重置可见性：0.3s 后补写一次
            self.host:AddTimerOnce(0.3, function()
                if self.canvas and self.visible then self:_showAll() end
            end)
        end)
    end)
    if not ok then self.loading = false end
end

function LangPanelClient:Close()
    self.visible = false
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
    if self.deps.onClosed then self.deps.onClosed() end
end

function LangPanelClient:Destroy()
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
    self.visible = false
end

return LangPanelClient
