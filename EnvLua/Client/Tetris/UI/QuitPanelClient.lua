-- QuitPanelClient：对方退出游戏时的提示面板（动态 UMG quittipa，最高层）。
-- 资源：Config.QuitPanel.ClientPanelKey =
--   AssetRef["51_UMGPreset_CustomAsset-3-692-5e022f2aa360d6129e8889c50067cc9a7bb383dfa3ba7fe73989e5afe1a81496"]
--   （编辑器 Preset 标题 quittipa；结构：quittipa > masktext 文本控件）
-- 文案：masktext 写「对方已退出游戏」。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua:30      GetAllWidgets @ClientOnly
--   Core/WoWClientUserWidget.lua:43      GetWidgetFromName(WidgetName) @ClientOnly
--   Core/WoWClientUserWidget.lua:53      SetVisible(bVisible) @ClientOnly
--   Core/WoWClientUserWidget.lua:58      SetZOrder(ZOrder) @ClientOnly（值越大越靠前）
--   Core/LuaHint/WoWClientCustomUIText.lua  SetTextContent(Text) @ClientOnly
--
-- 层级：UILayers "Quit"（400，高于 Loading 300 / Modal 250 / Panel 200 / Start 100）。
-- 引擎在父画布显示后会异步带出子控件并可能重排层级，故显示后延迟补写一次。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local QuitPanelClient = {}
QuitPanelClient.__index = QuitPanelClient

local function panelCfg()
    return Config.QuitPanel or {}
end

local function panelKey()
    local c = panelCfg()
    return c.ClientPanelKey or c.PanelClientKey
end

-- 文案：1=zh / 2=en / 3=ar；兼容旧的单字符串 Text 配置。
local function panelText(lang)
    local c = panelCfg()
    local arr = c.Texts or c.Text
    if type(arr) == "table" then
        return arr[lang] or arr[2] or arr[1] or "对方已退出游戏"
    end
    return arr or "对方已退出游戏"
end

function QuitPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.text = nil
    o.textName = nil
    return o
end

function QuitPanelClient:HasDynamicPanel()
    local key = panelKey()
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function QuitPanelClient:_widget(name)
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

-- 控件名候选：配置名优先，其次按项目惯例（masktext / mask_text / mask_tip）。
-- preset json 只存资源键与标题、不存子控件名；找不到时遍历全部子控件按名字兜底。
function QuitPanelClient:_findText()
    if not self.canvas then return nil end
    local names = { panelCfg().TextName, "masktext", "mask_text", "mask_tip" }
    for _, name in ipairs(names) do
        if type(name) == "string" and name ~= "" then
            local w = self:_widget(name)
            if w then return w, name end
        end
    end
    local okAll, all = pcall(function() return self.canvas:GetAllWidgets() end)
    if okAll and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            for i = 0, (tonumber(n) or 0) - 1 do
                local okW, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okW and w then
                    local okName, nm = pcall(function()
                        if type(w.GetName) == "function" then return w:GetName() end
                        if type(w.GetProxy) == "function" then
                            local proxy = w:GetProxy()
                            if proxy and type(proxy.GetName) == "function" then
                                return proxy:GetName()
                            end
                        end
                        return nil
                    end)
                    if okName and nm then
                        local flat = tostring(nm):gsub("[^%w]", ""):lower()
                        if flat == "masktext" then return w, tostring(nm) end
                    end
                end
            end
        end
    end
    return nil
end

-- 语言取本机存档（Tetris.Lang → P9_SettingsData → ui.lang），由 TetrisClient 注入 getLang。
function QuitPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    local n = tonumber(lang) or 2
    if n < 1 or n > 3 then n = 2 end
    return n
end

-- 读档回传/面板内切换语言时同步重写面板文案（面板未显示时无操作）。
function QuitPanelClient:RefreshLang()
    if not self.canvas or not self.text then return end
    local lang = self:_lang()
    local text = panelText(lang)
    local ok, err = pcall(function() self.text:SetTextContent(text) end)
    print("[QuitPanel] 文案刷新 lang=" .. tostring(lang) .. " name=" .. tostring(self.textName) ..
        " text=" .. text .. " ok=" .. tostring(ok) .. (ok and "" or (" err=" .. tostring(err))))
end

function QuitPanelClient:_applyText()
    if not self.text then
        self.text, self.textName = self:_findText()
    end
    if not self.text then
        print("[QuitPanel][WARN] masktext 文本控件未找到，提示文案写入失败")
        return
    end
    self:RefreshLang()
end

function QuitPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Quit")

    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    local okAll, all = pcall(function() return canvas:GetAllWidgets() end)
    if okAll and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            for i = 0, (tonumber(n) or 0) - 1 do
                local okW, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okW and w then setVisible(w, true) end
            end
        end
    end

    -- 显示父面板后子控件可能被异步重置，文本与层级都补写一次。
    self:_applyText()
    UILayers.Apply(canvas, "Quit")
end

-- 对方退出：懒加载 canvas → 最高层显示 → masktext 写「对方已退出游戏」。
function QuitPanelClient:Show()
    self.visible = true
    if self.canvas then
        self:_showAll()
        return
    end
    if self.loading then return end
    local key = panelKey()
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[QuitPanel][WARN] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[QuitPanel] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[QuitPanel][WARN] 动态加载返回 nil")
                return
            end
            -- 异步加载期间已隐藏/销毁：不弹面板，直接回收
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            -- 引擎异步带出子控件可能覆盖显隐/层级，0.25s、0.8s 各补写一次
            for _, delay in ipairs({ 0.25, 0.8 }) do
                self.host:AddTimerOnce(delay, function()
                    if not self.visible then return end
                    self:_showAll()
                end)
            end
        end)
    end)
    print("[QuitPanel] Show 发起加载 key=" .. tostring(key) .. " ok=" .. tostring(ok) ..
        " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function QuitPanelClient:Hide()
    self.visible = false
    if self.canvas then
        pcall(function() self.canvas:SetVisible(false) end)
    end
end

function QuitPanelClient:Destroy()
    self.visible = false
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.text = nil
    self.textName = nil
end

return QuitPanelClient
