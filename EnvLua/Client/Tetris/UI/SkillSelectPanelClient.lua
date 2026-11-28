-- SkillSelectPanelClient：客户端动态技能选择界面（ClientLoadUMGResAsync 加载 UMG Preset）
-- 结构（控件名来自结构图，根节点与 tip 沿用第一张图）：
--   skillpanel > skillpanel_title(图片标题)
--              > 技能框2 > skill_panel_title2 / 技能图标2 / 技能选择按钮2 / 描述文本2
--              > 技能框4 > skill_panel_title4 / skill_icon4 / 技能选择按钮4 / 描述文本4
--              > skillpaneltipback > skillpanel_tip
-- 流程与旧 ClientUI 一致：抽 2 个候选 → 点按钮选技能 → 显示等待提示 → 全员就绪隐藏。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua   SetButtonText / SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")
local TextWrap = require("EnvLua.Common.Tetris.TetrisTextWrap")

local SkillSelectPanelClient = {}
SkillSelectPanelClient.__index = SkillSelectPanelClient

local EV_CLICK = 120000
local ROOT = "skillpanel"
local CONTAINERS = { "skillpanel", "skillpaneltipback" }
-- 提示文本控件名候选：结构图标注为 skillpanel_tip，实跑若用无下划线名则自动兜底
local TIP_TEXT_NAMES = { "skillpaneltip", "skillpanel_tip" }
local SLOTS = {
    { frame = "技能框2", title = "skill_panel_title2", icon = "技能图标2", button = "技能选择按钮2", desc = "描述文本2" },
    { frame = "技能框4", title = "skill_panel_title4", icon = "技能图标4", button = "技能选择按钮4", desc = "描述文本4" },
}
-- skill_panel_titleX 固定写「技能」二字（三语），不是技能名
local TITLE_TEXT = { "技能", "SKILL", "مهارة" }
local TIP_BACK = "skillpaneltipback"
-- 标题图/技能选择按钮的三语 key 见 Config.SkillSelect.LangImages（未提供则保留资源预置图）

-- 动态面板是否可用
function SkillSelectPanelClient:HasDynamicPanel()
    local key = (Config.SkillSelect or {}).ClientPanelKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function SkillSelectPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    o.selectedSkills = {}
    o.tipText = nil
    return o
end

function SkillSelectPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

-- 提示文本控件：按候选名逐个找，兼容 skillpanel_tip / skillpaneltip
function SkillSelectPanelClient:_tipWidget()
    if self.tipText then return self.tipText end
    for _, nm in ipairs(TIP_TEXT_NAMES) do
        local w = self:_widget(nm)
        if w then
            self.tipText = w
            print("[SkillSelect][DIAG] 提示文本控件命中 name=" .. nm)
            return w
        end
    end
    return nil
end

local function setVisible(w, visible)
    if not w then return end
    pcall(function() w:SetVisible(visible) end)
end

-- 取 AssetRef 句柄（不要传整数 ID）
local function imgRef(key)
    if type(key) ~= "string" or type(AssetRef) ~= "table" then return nil end
    return AssetRef[key]
end

-- 写图片控件（技能图标 / 标题图）
local function setImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetImageContent(ref) end)
end

-- 写图片按钮（normal + pressed 各一次，照搬 StartPanelClient:setBtnImg 已验证写法）
local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

local function setText(w, s)
    if not w then return end
    pcall(function() w:SetTextContent(tostring(s)) end)
end

-- 显示全部控件：canvas → root → 具名容器 → GetAllWidgets，并提层级
function SkillSelectPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then
        print("[SkillSelect][DIAG] _showAll canvas=nil")
        return
    end
    print("[SkillSelect][DIAG] _showAll 开始 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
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
            print("[SkillSelect][DIAG] GetAllWidgets n=" .. tostring(n))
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
                    print("[SkillSelect][DIAG] widget[" .. i .. "] name=" .. tostring(okNm and nm) ..
                          " uuid=" .. tostring(okU and uuid))
                end
            end
        else
            print("[SkillSelect][DIAG] GetAllWidgets Num 失败 n=" .. tostring(n))
        end
    else
        print("[SkillSelect][DIAG] GetAllWidgets 失败 ok=" .. tostring(okA))
    end

    for _, slot in ipairs(SLOTS) do
        for _, key in ipairs({ "title", "icon", "button", "desc" }) do
            local nm = slot[key]
            local w = self:_widget(nm)
            if w then
                self.widgets[nm] = w
                if key == "button" then
                    pcall(function() w:SetInteraction(true) end)
                    pcall(function() w:SetOpacity(1.0) end)
                end
            else
                print("[SkillSelect][DIAG] 控件未找到 name=" .. tostring(nm))
            end
        end
    end
    -- 未选中时提示背景/文本隐藏；已选中（等待对手）时保持显示，避免 0.25s 补写把提示藏掉
    self.tipText = self:_tipWidget()
    if not self._chosen then
        setVisible(self:_widget(TIP_BACK), false)
        setVisible(self.tipText, false)
    else
        setVisible(self:_widget(TIP_BACK), true)
        setVisible(self.tipText, true)
    end
    -- 标题图三语（未配 key 时保留资源预置图）
    local titleKey = self:_langImgKey("skillpanel_title")
    print("[SkillSelect][DIAG] 语言 lang=" .. tostring(self:_lang()) ..
          " titleKey=" .. tostring(titleKey) .. " titleRef=" .. tostring(imgRef(titleKey) ~= nil))
    if titleKey then setImg(self:_widget("skillpanel_title"), titleKey) end
    self:RefreshContent()
    self:_refreshTip()   -- 进入界面即按当前语言写好提示文本（隐藏状态下写入也无害）
end

-- 当前语言
function SkillSelectPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

-- skill_panel_titleX：固定写「技能」二字（三语），与随机到的技能无关
function SkillSelectPanelClient:_slotTitle()
    local lang = self:_lang()
    return TITLE_TEXT[lang] or TITLE_TEXT[2]
end

-- 技能描述：中文 selectDesc，英/阿 SkillSelectTexts[key][lang]
function SkillSelectPanelClient:_skillDesc(key)
    local lang = self:_lang()
    if lang == 1 then
        return (Config.Skills and Config.Skills[key] and Config.Skills[key].selectDesc) or key
    end
    local t = Config.SkillSelectTexts and Config.SkillSelectTexts[key]
    if t then return t[lang] or key end
    return key
end

-- 图片三语：从 Config.SkillSelect.LangImages[控件名] = {zh,en,ar} 取 key；
-- 按钮若未配三语图，回退到技能大图三语（SkillBigTipImages）/ imageKey。
function SkillSelectPanelClient:_langImgKey(name)
    local map = (Config.SkillSelect or {}).LangImages or {}
    local keys = map[name]
    if type(keys) == "table" then return keys[self:_lang()] end
    return nil
end

-- 技能按钮图：优先配置的三语图；未配置则回退技能大图三语 / imageKey
function SkillSelectPanelClient:_skillButtonImgKey(key, name)
    local configured = self:_langImgKey(name)
    if configured then return configured end
    local lang = self:_lang()
    if lang > 1 then
        local tbl = Config.SkillBigTipImages and Config.SkillBigTipImages[key]
        if tbl and tbl[lang] then return tbl[lang] end
    end
    local def = Config.Skills and Config.Skills[key]
    return def and def.imageKey or nil
end

-- 写入 2 个槽位的标题/图标/按钮图/描述；描述先字号后文本并按候选集折行
function SkillSelectPanelClient:RefreshContent()
    if not self.canvas then return end
    local S = Config.SkillSelect or {}
    local wcfg = Config.SkillSelectWrap or Config.HelpWrap or {}
    local candidates = {}
    for _, key in ipairs(S.Pool or {}) do
        local d = self:_skillDesc(key)
        if d then candidates[#candidates + 1] = d end
    end
    local limit = TextWrap.Limit(TextWrap.MaxChars(candidates), self:_lang(), wcfg)
    local fontSize = TextWrap.FontSizeFor(self:_lang(), wcfg)

    for i, slot in ipairs(SLOTS) do
        local key = self.selectedSkills[i]
        if key then
            setText(self.widgets[slot.title], self:_slotTitle())
            local def = Config.Skills and Config.Skills[key]
            setImg(self.widgets[slot.icon], def and def.iconKey)
            setBtnImg(self.widgets[slot.button], self:_skillButtonImgKey(key, slot.button))
            local descW = self.widgets[slot.desc]
            if descW then
                local txt = self:_skillDesc(key)
                if fontSize then pcall(function() descW:SetTextFontSize(fontSize) end) end
                if txt then
                    local shown = (limit and TextWrap.WrapText) and TextWrap.WrapText(txt, limit, wcfg) or txt
                    setText(descW, shown)
                end
            end
        end
    end
end

-- 换语言：重刷全部内容 + 等待提示
function SkillSelectPanelClient:RefreshLang()
    if not self.visible then return end
    self:RefreshContent()
    self:_refreshTip()
end

function SkillSelectPanelClient:_refreshTip()
    local tip = self:_tipWidget()
    if not tip then
        print("[SkillSelect][DIAG] 提示文本控件未找到（skillpanel_tip / skillpaneltip 均无）")
        return
    end
    local lang = self:_lang()
    local texts = { "等待对方选择技能", "Waiting for opponent to choose a skill", "في انتظار اختيار الخصم لمهارة" }
    local txt = texts[lang] or texts[2]
    setText(tip, txt)
    print("[SkillSelect][DIAG] 提示文本刷新 lang=" .. tostring(lang) .. " text=" .. txt)
end

-- 洗牌抽 2 个候选（与旧 ClientUI:ShowSkillSelect 一致）
function SkillSelectPanelClient:DrawSkills()
    local S = Config.SkillSelect or {}
    local pool = {}
    for _, k in ipairs(S.Pool or {}) do pool[#pool + 1] = k end
    for i = #pool, 2, -1 do
        local j = math.random(1, i)
        pool[i], pool[j] = pool[j], pool[i]
    end
    self.selectedSkills = { pool[1] or S.DefaultSkill, pool[2] or "SK02" }
    self._chosen = false   -- 新一轮：提示背景重新回到隐藏状态
    return self.selectedSkills
end

-- 绑定按钮（幂等，避免 Open 重入重复触发）
function SkillSelectPanelClient:_bindButton(name, fn)
    if self._bound[name] then
        print("[SkillSelect][DIAG] 绑定跳过（已绑定）name=" .. tostring(name))
        return
    end
    local w = self.widgets[name]
    if not w then
        print("[SkillSelect][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[SkillSelect][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name) .. " uuid=" .. tostring(uuid))
        return
    end
    local handler = function(_self, _ps)
        print("[SkillSelect][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[SkillSelect][DIAG] 绑定 name=" .. tostring(name) .. " id=" .. tostring(n) ..
          " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function SkillSelectPanelClient:_build()
    for i, slot in ipairs(SLOTS) do
        local index = i
        self:_bindButton(slot.button, function()
            print("[SkillSelect][DIAG] onChoose index=" .. tostring(index) ..
                  " key=" .. tostring(self.selectedSkills and self.selectedSkills[index]))
            if self.deps.onChoose then self.deps.onChoose(index) end
        end)
    end
end

-- 显示技能面板（懒加载 canvas）
function SkillSelectPanelClient:Show()
    self.visible = true
    print("[SkillSelect][DIAG] Show 入口 canvas=" .. tostring(self.canvas ~= nil) ..
          " loading=" .. tostring(self.loading) .. " visible=" .. tostring(self.visible))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then
        print("[SkillSelect][DIAG] Show 跳过：正在加载中")
        return
    end
    local key = (Config.SkillSelect or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[SkillSelect] 资源未注册 key=" .. tostring(key))
        return
    end
    print("[SkillSelect][DIAG] Show 发起加载 key=" .. tostring(key) .. " ref=" .. tostring(ref))
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[SkillSelect][DIAG] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[SkillSelect] 动态加载返回 nil")
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            -- 父面板异步带出子控件，延迟补写一次
            self.host:AddTimerOnce(0.25, function()
                print("[SkillSelect][DIAG] 0.25s 补写 visible=" .. tostring(self.visible))
                if self.visible then
                    self:_showAll()
                    self:RefreshLang()
                end
            end)
        end)
    end)
    print("[SkillSelect][DIAG] ClientLoadUMGResAsync 返回 ok=" .. tostring(ok) ..
          " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

-- 选中技能后显示等待提示（提示背景 + 文本，与旧 OnSkillChosen 一致）
function SkillSelectPanelClient:ShowWaitHint()
    self._chosen = true
    setVisible(self:_widget(TIP_BACK), true)
    setVisible(self:_tipWidget(), true)
    self:_refreshTip()
    self.host:AddTimerOnce(0.4, function()
        if self.visible then self:ShowWaitHint() end
    end)
end

-- 全员就绪：隐藏面板
function SkillSelectPanelClient:Hide()
    self.visible = false
    setVisible(self.canvas, false)
end

function SkillSelectPanelClient:Destroy()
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

return SkillSelectPanelClient
