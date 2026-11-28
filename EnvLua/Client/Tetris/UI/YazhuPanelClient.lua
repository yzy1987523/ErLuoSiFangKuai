-- YazhuPanelClient：客户端动态押注界面（ClientLoadUMGResAsync 加载 UMG Preset）
-- 结构（控件名来自结构图）：
--   helppanel > background / help_mid(help_btn_close, 版本号)   ← 同一 canvas 里的帮助页，需隐藏
--   yazhupanel > bg / dou_back(dou_value, dou) / group_0..3 / title / yes / tip / mask(mask_tip)
-- 流程：真人对战点开始 → 本面板（跳过 AI 难度）→ 默认高亮 100（余额不足则 0）→ 选 0/100/200/500
--   → yes 确认（显示 mask「等待对方押注」+ 上报服务端）→ 双端押注齐 → 「成功押注XXX」1s → 技能选择。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua  SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local YazhuPanelClient = {}
YazhuPanelClient.__index = YazhuPanelClient

local EV_CLICK = 120000
local ROOT = "yazhupanel"
local HELP_ROOT = "helppanel"
local CONTAINERS = { "yazhupanel", "dou_back", "group_0", "group_1", "group_2", "group_3", "mask" }
local GROUPS = 4
local MASK = "mask"
local MASK_TIP = "mask_tip"
local TIP = "tip"
local YES = "yes"

function YazhuPanelClient:HasDynamicPanel()
    local key = (Config.Yazhu or {}).PanelClientKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function YazhuPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    o.beans = 0
    o.selectedIndex = nil
    o.selectedAmount = 0
    o.confirmed = false
    o._maskState = "none"   -- none / waiting / success
    o._tipVisible = false   -- tip 是否已显示（点 select 时置 true，_showAll 据此恢复）
    return o
end

function YazhuPanelClient:_widget(name)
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

-- 按钮文本（WoWClientCustomUIButton:SetButtonText，LuaHint 已核实）
local function setBtnText(w, s)
    if not w then return end
    pcall(function() w:SetButtonText(tostring(s)) end)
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

local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

function YazhuPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

function YazhuPanelClient:_options()
    local opts = (Config.Yazhu or {}).Options or { 0, 100, 200, 500 }
    return opts
end

-- 当前余额
function YazhuPanelClient:_beans()
    if self.deps.getBeans then
        local v = tonumber(self.deps.getBeans())
        if v then self.beans = v end
    end
    return self.beans
end

-- 三语图：Config.Yazhu.LangImages[控件名] = {zh,en,ar}；yes/select_X 走按钮图，其余走图片
function YazhuPanelClient:RefreshLang()
    if not self.canvas then return end
    local lang = self:_lang()
    local map = (Config.Yazhu or {}).LangImages or {}
    for nm, keys in pairs(map) do
        if nm ~= "title" then   -- title 是文本控件，不走图片 API
            local key = type(keys) == "table" and keys[lang] or nil
            if key then
                local w = self.widgets[nm] or self:_widget(nm)
                if w then
                    if nm == YES or nm:find("select_", 1, true) then
                        setBtnImg(w, key)
                    else
                        setImg(w, key)
                    end
                end
            end
        end
    end
    -- title 是文本组件（非图片），yes 是按钮文本：三语直接写
    local C = Config.Yazhu or {}
    local lang = self:_lang()
    local titleArr = C.TitleTexts or {}
    setText(self.widgets.title or self:_widget("title"), titleArr[lang] or titleArr[2] or "押注")
    local confirmArr = C.ConfirmTexts or {}
    setBtnText(self.widgets[YES] or self:_widget(YES), confirmArr[lang] or confirmArr[2] or "确认")
    if self._maskState ~= "none" then self:_applyMaskText() end
    if self._tipVisible then self:_applyTipText() end
end

-- 写余额 + 4 组金额 + 选中标记
function YazhuPanelClient:RefreshContent()
    if not self.canvas then return end
    setText(self.widgets.dou_value, self:_beans())
    for i = 0, GROUPS - 1 do
        -- value_X 金额由编辑器预置，代码不写
        setVisible(self.widgets["select_bz_" .. i], self.selectedIndex == i)
    end
    if self._tipVisible then self:_applyTipText() end
end

function YazhuPanelClient:SetBeans(n)
    self.beans = tonumber(n) or 0
    self:RefreshContent()
end

-- 默认高亮：余额 >= DefaultAmount 选 DefaultAmount，否则选 0
function YazhuPanelClient:ApplyDefault()
    local opts = self:_options()
    local beans = self:_beans()
    local want = (Config.Yazhu or {}).DefaultAmount or 100
    if beans < want then want = 0 end
    local idx = 0
    for i, v in ipairs(opts) do
        if v == want then idx = i - 1 break end
    end
    self:SetSelected(idx)
    self:ShowTip()   -- 默认选中也要显示「你押注了XX」
    print("[YazhuPanel][DIAG] 默认选中 index=" .. tostring(idx) .. " amount=" .. tostring(opts[idx + 1]) ..
          " beans=" .. tostring(beans))
end

function YazhuPanelClient:SetSelected(index)
    index = tonumber(index) or 0
    if index < 0 or index >= GROUPS then index = 0 end
    self.selectedIndex = index
    self.selectedAmount = tonumber(self:_options()[index + 1]) or 0
    self:RefreshContent()
end

function YazhuPanelClient:SelectedAmount()
    return self.selectedAmount or 0
end

-- ===== mask 文案 =====
function YazhuPanelClient:_applyMaskText()
    local w = self.widgets[MASK_TIP] or self:_widget(MASK_TIP)
    if not w then
        print("[YazhuPanel][DIAG] mask_tip 控件未找到")
        return
    end
    local texts = (Config.Yazhu or {}).MaskTexts or {}
    local lang = self:_lang()
    local fmt
    if self._maskState == "success" then
        local arr = texts.success or {}
        fmt = arr[lang] or arr[2] or "成功押注%d"
        local okF, s = pcall(string.format, fmt, tonumber(self.selectedAmount) or 0)
        setText(w, okF and s or tostring(fmt))
    else
        local arr = texts.waiting or {}
        fmt = arr[lang] or arr[2] or "等待对方押注"
        setText(w, fmt)
    end
    print("[YazhuPanel][DIAG] mask 文案 state=" .. tostring(self._maskState) ..
          " lang=" .. tostring(lang) .. " amount=" .. tostring(self.selectedAmount))
end

-- tip 控件：点 yes 后显示「你押注了XX」（本机押注额，三语）
function YazhuPanelClient:_applyTipText()
    local w = self.widgets[TIP] or self:_widget(TIP)
    if not w then
        print("[YazhuPanel][DIAG] tip 控件未找到")
        return
    end
    local arr = (Config.Yazhu or {}).TipTexts or {}
    local lang = self:_lang()
    local fmt = arr[lang] or arr[2] or "你押注了%d"
    local okF, s = pcall(string.format, fmt, tonumber(self.selectedAmount) or 0)
    setText(w, okF and s or tostring(fmt))
    print("[YazhuPanel][DIAG] tip 文案 lang=" .. tostring(lang) .. " amount=" .. tostring(self.selectedAmount))
end

function YazhuPanelClient:ShowTip()
    self._tipVisible = true
    setVisible(self.widgets[TIP] or self:_widget(TIP), true)
    self:_applyTipText()
end

function YazhuPanelClient:HideTip()
    self._tipVisible = false
    setVisible(self.widgets[TIP] or self:_widget(TIP), false)
end

function YazhuPanelClient:ShowMask(state)
    self._maskState = state or "waiting"
    self.confirmed = true
    setVisible(self.widgets[MASK] or self:_widget(MASK), true)
    setVisible(self.widgets[MASK_TIP] or self:_widget(MASK_TIP), true)
    self:_applyMaskText()
    self:ShowTip()
end

function YazhuPanelClient:HideMask()
    self._maskState = "none"
    setVisible(self.widgets[MASK] or self:_widget(MASK), false)
    setVisible(self.widgets[MASK_TIP] or self:_widget(MASK_TIP), false)
    self:HideTip()
end

-- ===== 显示 / 控件缓存 =====
function YazhuPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then
        print("[YazhuPanel][DIAG] _showAll canvas=nil")
        return
    end
    print("[YazhuPanel][DIAG] _showAll 开始 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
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
            print("[YazhuPanel][DIAG] GetAllWidgets n=" .. tostring(n))
            for i = 0, (tonumber(n) or 0) - 1 do
                local okC, w = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okC and w then setVisible(w, true) end
            end
        else
            print("[YazhuPanel][DIAG] GetAllWidgets Num 失败 n=" .. tostring(n))
        end
    else
        print("[YazhuPanel][DIAG] GetAllWidgets 失败 ok=" .. tostring(okA))
    end

    -- 同一 canvas 里的 helppanel 是帮助页，必须隐藏；mask/tip 未确认时也隐藏（父面板显示会带出子控件）
    for _, nm in ipairs({ HELP_ROOT, "background", "help_mid", "help_btn_close", "版本号", MASK, MASK_TIP, TIP }) do
        setVisible(self:_widget(nm), false)
    end

    local names = { "bg", "title", "dou", "dou_value", YES, "tip", MASK, MASK_TIP }
    for i = 0, GROUPS - 1 do
        names[#names + 1] = "select_bz_" .. i
        names[#names + 1] = "icon"
        names[#names + 1] = "select_" .. i
    end
    for _, nm in ipairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[nm] = w
            if nm == YES then
                pcall(function() w:SetInteraction(true) end)
                pcall(function() w:SetOpacity(1.0) end)
            elseif nm:find("select_", 1, true) then
                -- 用户特意把选项按钮设为透明（只需要点击功能），不要恢复 opacity
                pcall(function() w:SetInteraction(true) end)
            end
        else
            print("[YazhuPanel][DIAG] 控件未找到 name=" .. nm)
        end
    end
    self:RefreshLang()
    self:RefreshContent()
    if self._maskState ~= "none" then
        setVisible(self.widgets[MASK], true)
        setVisible(self.widgets[MASK_TIP], true)
        self:_applyMaskText()
    end
    if self._tipVisible then
        setVisible(self.widgets[TIP], true)
        self:_applyTipText()
    end
end

function YazhuPanelClient:_bindButton(name, fn)
    if self._bound[name] then
        print("[YazhuPanel][DIAG] 绑定跳过（已绑定）name=" .. tostring(name))
        return
    end
    local w = self.widgets[name]
    if not w then
        print("[YazhuPanel][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[YazhuPanel][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name) .. " uuid=" .. tostring(uuid))
        return
    end
    local handler = function(_self, _ps)
        print("[YazhuPanel][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[YazhuPanel][DIAG] 绑定 name=" .. tostring(name) .. " id=" .. tostring(n) ..
          " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function YazhuPanelClient:_build()
    self:_bindButton(YES, function()
        if self.confirmed then return end
        self:ShowMask("waiting")
        if self.deps.onConfirm then self.deps.onConfirm(self:SelectedAmount()) end
    end)
    for i = 0, GROUPS - 1 do
        local index = i
        self:_bindButton("select_" .. i, function()
            if self.confirmed then return end
            self:SetSelected(index)
            self:ShowTip()   -- 点选择即显示/更新「你押注了XX」
            if self.deps.onSelect then self.deps.onSelect(index) end
        end)
    end
end

function YazhuPanelClient:Show()
    self.visible = true
    print("[YazhuPanel][DIAG] Show 入口 canvas=" .. tostring(self.canvas ~= nil) ..
          " loading=" .. tostring(self.loading) .. " visible=" .. tostring(self.visible))
    if self.canvas then
        self:_showAll()
        self:_build()
        self:ApplyDefault()
        return
    end
    if self.loading then
        print("[YazhuPanel][DIAG] Show 跳过：正在加载中")
        return
    end
    local key = (Config.Yazhu or {}).PanelClientKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[YazhuPanel] 资源未注册 key=" .. tostring(key))
        return
    end
    print("[YazhuPanel][DIAG] Show 发起加载 key=" .. tostring(key) .. " ref=" .. tostring(ref))
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[YazhuPanel][DIAG] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[YazhuPanel] 动态加载返回 nil")
                return
            end
            -- 异步加载期间可能已离开押注阶段 → 直接销毁，避免面板乱弹出
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            self:ApplyDefault()
            self.host:AddTimerOnce(0.25, function()
                print("[YazhuPanel][DIAG] 0.25s 补写 visible=" .. tostring(self.visible))
                if self.visible then
                    self:_showAll()
                    self:RefreshLang()
                end
            end)
        end)
    end)
    print("[YazhuPanel][DIAG] ClientLoadUMGResAsync 返回 ok=" .. tostring(ok) ..
          " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function YazhuPanelClient:Hide()
    self.visible = false
    setVisible(self.canvas, false)
end

-- 进入下一界面前重置：允许下一局重新押注
function YazhuPanelClient:Reset()
    self.confirmed = false
    self.selectedIndex = nil
    self.selectedAmount = 0
    self:HideMask()
    self:HideTip()
end

function YazhuPanelClient:Destroy()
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

return YazhuPanelClient
