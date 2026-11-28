-- HelpPanelClient：客户端动态详细帮助界面（ClientLoadUMGResAsync 加载 UMG Preset）
-- 结构（控件名来自结构图 helppanel_more）：
--   helppanel_more > background
--                  > help_group_0 > help_itemgroup_0..4 > help_skill_icon_X / help_skill_X   （技能 5 项）
--                  > help_group_1 > help_itemgroup_0..3 > help_item_icon_X  / help_item_X    （道具 4 项）
--                  > help_group_2 > help_itemgroup_0..3 > help_ctrl_icon_X  / help_ctrl_X    （操作 4 项）
--                  > help_frame > help_btn_close_more
--                              > help_btn_background_0/1/2 > help_btn_0/1/2
-- 逻辑：默认显示 help_group_0；点 help_btn_X 切页（标志用透明度 1.0/0.0）；点关闭隐藏。
-- 文本/图沿用 Config.HelpTexts（三语）+ HelpWrap（折行/字号）+ DetailHelp.PageContents（图 key），
-- 与旧 ClientUI:_applyHelpText 完全一致的处理方式。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly
--     :23 SetTextFontSize(Size) @ClientOnly（动态控件用这个，非 CustomUIAPI.SetTextWidgetFontSize）
--   Core/LuaHint/WoWClientCustomUIButton.lua   SetButtonText / SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")
local TextWrap = require("EnvLua.Common.Tetris.TetrisTextWrap")

local HelpPanelClient = {}
HelpPanelClient.__index = HelpPanelClient

local EV_CLICK = 120000
local ROOT = "helppanel_more"
local GROUPS = 3

function HelpPanelClient:HasDynamicPanel()
    local key = (Config.DetailHelp or {}).ClientPanelKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function HelpPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    o.page = 1
    return o
end

function HelpPanelClient:_widget(name)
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

local function setText(w, s)
    if not w then return end
    pcall(function() w:SetTextContent(tostring(s)) end)
end

local function setFontSize(w, size)
    if not w then return end
    pcall(function() w:SetTextFontSize(size) end)
end

local function setOpacity(w, v)
    if not w then return end
    pcall(function() w:SetOpacity(v) end)
end

local function imgRef(key)
    if type(key) ~= "string" or type(AssetRef) ~= "table" then return nil end
    return AssetRef[key]
end

local function setImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetImageContent(ref) end)
end

function HelpPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

-- 每页的 (icon, text) 控件名前缀
local PAGE_PREFIX = {
    { "help_skill_icon_", "help_skill_" },
    { "help_item_icon_",  "help_item_"  },
    { "help_ctrl_icon_",  "help_ctrl_"  },
}
local PAGE_COUNTS = { 5, 4, 4 }

-- 与旧 ClientUI:_applyHelpText 一致：先字号后文本，按候选集折行
function HelpPanelClient:_applyHelpText(page)
    local lang = self:_lang()
    local wrap = Config.HelpWrap or {}
    local texts = (Config.HelpTexts or {})[page] or {}
    local candidates = {}
    for _, row in ipairs(texts) do if row then candidates[#candidates + 1] = row[lang] end end
    local limit = TextWrap.Limit(TextWrap.MaxChars(candidates), lang, wrap)
    local fontSize = TextWrap.FontSizeFor(lang, wrap)
    local contents = ((Config.DetailHelp or {}).PageContents or {})[page] or {}
    local prefix = PAGE_PREFIX[page]
    if not prefix then return end

    for i = 1, (PAGE_COUNTS[page] or 0) do
        local txt = texts[i] and texts[i][lang]
        if not txt and contents[i] then txt = contents[i].text end
        if txt then
            local w = self.widgets[prefix[2] .. (i - 1)]
            if fontSize then setFontSize(w, fontSize) end   -- 先字号
            local out = (limit and TextWrap.WrapText) and TextWrap.WrapText(txt, limit, wrap) or txt
            setText(w, out)                                 -- 后文本
        end
        local imgKey = contents[i] and contents[i].res
        if imgKey then
            setImg(self.widgets[prefix[1] .. (i - 1)], imgKey)
        end
    end
end

-- 切页：只显示当前 help_group_X，标志 help_btn_background_X 用透明度控制（1.0 当前 / 0.0 其余）
function HelpPanelClient:SetPage(page)
    page = math.max(1, math.min(GROUPS, page or 1))
    self.page = page
    print("[HelpPanel][DIAG] SetPage page=" .. tostring(page) .. " lang=" .. tostring(self:_lang()))
    for i = 1, GROUPS do
        setVisible(self.widgets["help_group_" .. (i - 1)], i == page)
        setOpacity(self.widgets["help_btn_background_" .. (i - 1)], i == page and 1.0 or 0.0)
    end
    self:_applyHelpText(page)
end

function HelpPanelClient:RefreshLang()
    if not self.canvas then return end
    self:_applyHelpText(self.page)
end

function HelpPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    print("[HelpPanel][DIAG] _showAll 开始 canvas=" .. tostring(canvas))
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Panel")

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

    local names = { "background", ROOT, "help_frame", "help_btn_close_more" }
    for g = 0, GROUPS - 1 do
        names[#names + 1] = "help_group_" .. g
        names[#names + 1] = "help_btn_background_" .. g
        names[#names + 1] = "help_btn_" .. g
        local prefix = PAGE_PREFIX[g + 1]
        for i = 0, (PAGE_COUNTS[g + 1] or 0) - 1 do
            names[#names + 1] = "help_itemgroup_" .. i
            names[#names + 1] = prefix[1] .. i
            names[#names + 1] = prefix[2] .. i
        end
    end
    for _, nm in ipairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[nm] = w
        else
            print("[HelpPanel][DIAG] 控件未找到 name=" .. nm)
        end
    end
    self:SetPage(self.page)
end

function HelpPanelClient:_bindButton(name, fn)
    if self._bound[name] then return end
    local w = self.widgets[name]
    if not w then
        print("[HelpPanel][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[HelpPanel][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name) .. " uuid=" .. tostring(uuid))
        return
    end
    local handler = function(_self, _ps)
        print("[HelpPanel][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[HelpPanel][DIAG] 绑定 name=" .. tostring(name) .. " id=" .. tostring(n) ..
          " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function HelpPanelClient:_build()
    self:_bindButton("help_btn_close_more", function()
        self:Close()
        if self.deps.onClose then self.deps.onClose() end
    end)
    for i = 0, GROUPS - 1 do
        local page = i + 1
        self:_bindButton("help_btn_" .. i, function() self:SetPage(page) end)
    end
end

function HelpPanelClient:Open()
    self.visible = true
    print("[HelpPanel][DIAG] Open 入口 canvas=" .. tostring(self.canvas ~= nil) ..
          " loading=" .. tostring(self.loading))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then return end
    local key = (Config.DetailHelp or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[HelpPanel] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[HelpPanel][DIAG] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[HelpPanel] 动态加载返回 nil")
                return
            end
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            self.host:AddTimerOnce(0.25, function()
                if self.visible then self:SetPage(self.page) end
            end)
        end)
    end)
    print("[HelpPanel][DIAG] ClientLoadUMGResAsync ok=" .. tostring(ok) .. " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function HelpPanelClient:Close()
    self.visible = false
    setVisible(self.canvas, false)
end

function HelpPanelClient:Destroy()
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

return HelpPanelClient
