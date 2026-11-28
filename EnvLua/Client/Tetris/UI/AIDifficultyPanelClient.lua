-- AIDifficultyPanelClient：客户端动态 AI 难度选择界面（ClientLoadUMGResAsync 加载 UMG Preset）
-- 结构（控件名来自结构图）：
--   ai_panel > aipanel_title(图片，三语)
--            > aipanel_back_0 > 选择难度1(按钮，三语)
--            > aipanel_back_1 > 选择难度2(按钮，三语)
--            > aipanel_back_2 > 选择难度3(按钮，三语)
-- 难度映射：0=Easy / 1=Normal / 2=Hard（沿用 Config.AI.DifficultyLevels）
-- 流程与旧 ClientUI 一致：选难度 → deps.onDifficulty(level) → 隐藏面板 → 进技能选择。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua  SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/LuaHint/WoWClientCustomUIImage.lua   SetImageContent @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local AIDifficultyPanelClient = {}
AIDifficultyPanelClient.__index = AIDifficultyPanelClient

local EV_CLICK = 120000
local ROOT = "ai_panel"
local CONTAINERS = { "ai_panel", "aipanel_back_0", "aipanel_back_1", "aipanel_back_2" }
local SLOTS = {
    { back = "aipanel_back_0", button = "选择难度1", level = "Easy" },
    { back = "aipanel_back_1", button = "选择难度2", level = "Normal" },
    { back = "aipanel_back_2", button = "选择难度3", level = "Hard" },
}

function AIDifficultyPanelClient:HasDynamicPanel()
    local key = (Config.AI or {}).PanelClientKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function AIDifficultyPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    return o
end

function AIDifficultyPanelClient:_widget(name)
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
end

local function imgRef(key)
    if type(key) ~= "string" or type(AssetRef) ~= "table" then return nil end
    return AssetRef[key]
end

-- 图片控件换图（标题图 / 背景图）
local function setImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetImageContent(ref) end)
end

-- 图片按钮换图（normal + pressed 各一次）
local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

function AIDifficultyPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

-- 三语换图：从 Config.AI.LangImages[控件名] = {zh,en,ar} 取 key
function AIDifficultyPanelClient:RefreshLang()
    if not self.canvas then return end
    local lang = self:_lang()
    local map = (Config.AI or {}).LangImages or {}
    for _, nm in ipairs({ "aipanel_title", "aipanel_back_0", "aipanel_back_1", "aipanel_back_2",
                         "选择难度1", "选择难度2", "选择难度3" }) do
        local keys = map[nm]
        local key = type(keys) == "table" and keys[lang] or nil
        local w = self.widgets[nm] or self:_widget(nm)
        if not key then
            print("[AIPanel][Lang] 未配三语图 name=" .. nm .. " lang=" .. lang)
        elseif w then
            if nm == "选择难度1" or nm == "选择难度2" or nm == "选择难度3" then
                setBtnImg(w, key)
            else
                setImg(w, key)
            end
        end
    end
end

function AIDifficultyPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then
        print("[AIPanel][DIAG] _showAll canvas=nil")
        return
    end
    print("[AIPanel][DIAG] _showAll 开始 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Panel")

    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    for _, nm in ipairs(CONTAINERS) do setVisible(self:_widget(nm), true) end

    local okA, all = pcall(function() return canvas:GetAllWidgets() end)
    if okA and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            print("[AIPanel][DIAG] GetAllWidgets n=" .. tostring(n))
            for i = 0, (tonumber(n) or 0) - 1 do
                local okC, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okC and w then
                    setVisible(w, true)
                    local okNm, nm = pcall(function()
                        local pxy = w:GetProxy()
                        return pxy and pxy:GetName() or nil
                    end)
                    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
                    print("[AIPanel][DIAG] widget[" .. i .. "] name=" .. tostring(okNm and nm) ..
                          " uuid=" .. tostring(okU and uuid))
                end
            end
        else
            print("[AIPanel][DIAG] GetAllWidgets Num 失败 n=" .. tostring(n))
        end
    else
        print("[AIPanel][DIAG] GetAllWidgets 失败 ok=" .. tostring(okA))
    end

    for _, slot in ipairs(SLOTS) do
        for _, nm in ipairs({ slot.back, slot.button }) do
            local w = self:_widget(nm)
            if w then
                self.widgets[nm] = w
                if nm == slot.button then
                    pcall(function() w:SetInteraction(true) end)
                    pcall(function() w:SetOpacity(1.0) end)
                end
            else
                print("[AIPanel][DIAG] 控件未找到 name=" .. nm)
            end
        end
    end
    local title = self:_widget("aipanel_title")
    if title then self.widgets.aipanel_title = title end
    self:RefreshLang()
end

function AIDifficultyPanelClient:_bindButton(name, fn)
    if self._bound[name] then return end
    local w = self.widgets[name]
    if not w then return end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then return end
    local handler = function(_self, _ps) fn() end
    local okB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
    print("[AIPanel][DIAG] 绑定 name=" .. name .. " uuid=" .. tostring(n) .. " ok=" .. tostring(okB))
end

function AIDifficultyPanelClient:_build()
    for _, slot in ipairs(SLOTS) do
        local level = slot.level
        self:_bindButton(slot.button, function()
            if self.deps.onDifficulty then self.deps.onDifficulty(level) end
        end)
    end
end

function AIDifficultyPanelClient:Show()
    self.visible = true
    print("[AIPanel][DIAG] Show 入口 canvas=" .. tostring(self.canvas ~= nil) ..
          " loading=" .. tostring(self.loading) .. " visible=" .. tostring(self.visible))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then
        print("[AIPanel][DIAG] Show 跳过：正在加载中")
        return
    end
    local key = (Config.AI or {}).PanelClientKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[AIPanel] 资源未注册 key=" .. tostring(key))
        return
    end
    print("[AIPanel][DIAG] Show 发起加载 key=" .. tostring(key) .. " ref=" .. tostring(ref))
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[AIPanel][DIAG] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[AIPanel] 动态加载返回 nil")
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            self.host:AddTimerOnce(0.25, function()
                print("[AIPanel][DIAG] 0.25s 补写 visible=" .. tostring(self.visible))
                if self.visible then
                    self:_showAll()
                    self:RefreshLang()
                end
            end)
        end)
    end)
    print("[AIPanel][DIAG] ClientLoadUMGResAsync 返回 ok=" .. tostring(ok) ..
          " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function AIDifficultyPanelClient:Hide()
    self.visible = false
    setVisible(self.canvas, false)
end

function AIDifficultyPanelClient:Destroy()
    self.visible = false
    for name, handler in pairs(self._handlers or {}) do
        pcall(function() self.host:RemoveVPEvent(EV_CLICK, handler, self) end)
        self._handlers[name] = nil
    end
    self._bound = {}
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
end

return AIDifficultyPanelClient
