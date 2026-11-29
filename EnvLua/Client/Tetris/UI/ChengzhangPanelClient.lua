-- ChengzhangPanelClient：客户端动态成长界面（成就 / 等级），本期只展示，不接真实存档进度。
-- 结构（控件名来自结构图 chengzhangpanel）：
--   chengzhangpanel > bg > bground > btn_close / type_btn_chengjiu / type_btn_lev
--                                   > title > title_name
--                                   > type_lev_group      > lev_tip / lev_btn_left / lev_btn_right
--                                   |                       > bar_background > lev_text_0 / bar / lev_value
--                                   |                       > lev_group_0..3 > title_X / icon_X / line_X / btn_X
--                                   > type_chengjiu_group > title_back > cj_tip_0 / cj_tip_1 / cj_btn_left / cj_btn_right
--                                                        > cj_group_0..2 > cj_icon_X / cj_line_X / cj_btn_X
--                                                                          bar_background / bar_X / cj_bar_value_X / cj_no_X
-- 默认等级页；左右翻页（等级 4 项/页、成就 3 项/页）；页签/btn_X/cj_btn_X 按钮文字 + 状态图。
-- 进度条引擎坑：当前值 90% 要写 1-0.9=0.1（差值），SetValue 传 1-ratio。
-- 数据来自 Common/Tetris/TetrisProgressConfig（源自 xlsx「成就配置」「等级经验」「资源分配」）。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua   SetButtonText / SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/LuaHint/WoWClientCustomUIProgressBar.lua:23 SetValue(Value) @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local Progress = require("EnvLua.Common.Tetris.TetrisProgressConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")
local TextWrap = require("EnvLua.Common.Tetris.TetrisTextWrap")

local ChengzhangPanelClient = {}
ChengzhangPanelClient.__index = ChengzhangPanelClient

local EV_CLICK = 120000
local ROOT = "chengzhangpanel"

-- 页签状态图（高亮 / 未高亮）
local TAB_IMG_ON  = "23_ImagePreset_181444827680677"
local TAB_IMG_OFF = "23_ImagePreset_181444381621218"
-- 按钮三态图：已领取 / 领取 / 未达成(未解锁)
local BTN_IMG_CLAIMED   = "23_ImagePreset_181441562535338"
local BTN_IMG_CANCLAIM  = "23_ImagePreset_181443794414531"
local BTN_IMG_UNREACHED = "23_ImagePreset_181442282005140"

local function setVisible(w, visible)
    if not w then return end
    pcall(function() w:SetVisible(visible) end)
end

local function setText(w, s)
    if not w then return end
    pcall(function() w:SetTextContent(tostring(s)) end)
end

local function setOpacity(w, v)
    if not w then return end
    pcall(function() w:SetOpacity(v) end)
end

local function setFontSize(w, size)
    if not w then return end
    pcall(function() w:SetTextFontSize(size) end)
end

local function setBtnText(w, s)
    if not w then return end
    pcall(function() w:SetButtonText(tostring(s)) end)
end

local function imgRef(key)
    if type(key) ~= "string" or type(AssetRef) ~= "table" then return nil end
    return AssetRef[key]
end

-- 进度条：当前比例 r(0~1) → SetValue(1-r)（引擎差值坑）
local function setProgress(w, ratio)
    if not w then return end
    if ratio < 0 then ratio = 0 end
    if ratio > 1 then ratio = 1 end
    pcall(function() w:SetValue(1 - ratio) end)
end

local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

local function setImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetImageContent(ref) end)
end

function ChengzhangPanelClient:HasDynamicPanel()
    local key = (Config.AchievementUI or {}).PanelClientKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function ChengzhangPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    o.tab = "lev"       -- lev / cj，默认等级页
    o.levPage = 0       -- 0 基页号
    o.cjPage = 0
    return o
end

function ChengzhangPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

function ChengzhangPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

local L = {
    title = { "成长", "Growth", "النمو" },
    achievement = { "成就", "Achievement", "الإنجاز" },
    level = { "等级", "Level", "المستوى" },
    levTip = { "参与对局获得经验，升级解锁奖励", "Play matches to gain EXP and unlock rewards", "العب مباريات للحصول على الخبرة وفتح المكافآت" },
    curExp = { "当前经验", "Current EXP", "الخبرة الحالية" },
    doneAchievement = { "已完成成就", "Achievements Completed", "الإنجازات المكتملة" },
    achTip1 = { "完成成就，解锁专属奖励", "Complete achievements to unlock exclusive rewards", "أكمل الإنجازات لفتح المكافآت الحصرية" },
    claimed = { "已领取", "Claimed", "تم الاستلام" },
    canClaim = { "领取", "Claim", "استلم" },
    unreached = { "未达成", "Locked", "لم يتحقق" },
    notUnlocked = { "未解锁", "Locked", "مقفل" },
}
local function tr(key, lang) local a = L[key] or {}; return a[lang] or a[2] or key end

-- 成就达成条件折行：按语言固定行宽（中文 10 全角字、英文/阿文 20 半角字），PadToAlign 尾部补空格
local CJ_WRAP_X = { [1] = 8, [2] = 25, [3] = 20 }
local function wrapCjCondition(text, lang)
    local limit = CJ_WRAP_X[lang] or CJ_WRAP_X[2]
    if not text or #text == 0 then return text end
    return TextWrap.WrapText(text, limit, { PadToAlign = true })
end

-- ===== 页签切换（按钮文字 + 状态图）=====
function ChengzhangPanelClient:_refreshTabs()
    local lang = self:_lang()
    local levW = self.widgets.type_btn_lev
    local cjW  = self.widgets.type_btn_chengjiu
    setBtnText(levW, tr("level", lang))
    setBtnText(cjW, tr("achievement", lang))
    setBtnImg(levW, self.tab == "lev" and TAB_IMG_ON or TAB_IMG_OFF)
    setBtnImg(cjW, self.tab == "cj" and TAB_IMG_ON or TAB_IMG_OFF)
end

function ChengzhangPanelClient:SetTab(tab)
    self.tab = (tab == "cj") and "cj" or "lev"
    print("[Chengzhang][DIAG] SetTab tab=" .. self.tab)
    setVisible(self.widgets.type_lev_group, self.tab == "lev")
    setVisible(self.widgets.type_chengjiu_group, self.tab == "cj")
    self:_refreshTabs()
    if self.tab == "lev" then self:RefreshLevel() else self:RefreshAchievement() end
end

-- ===== 等级页：每页 4 项 =====
function ChengzhangPanelClient:RefreshLevel()
    local list = Progress.Levels or {}
    local size = (Progress.PageSize or {}).Level or 4
    local totalPages = math.max(1, math.ceil(#list / size))
    if self.levPage < 0 then self.levPage = 0 end
    if self.levPage >= totalPages then self.levPage = totalPages - 1 end
    local lang = self:_lang()

    -- title_name=成长（三语）；lev_tip=参与对局获得经验，升级解锁奖励（三语）
    setText(self.widgets.title_name, tr("title", lang))
    setText(self.widgets.lev_tip, tr("levTip", lang))

    for slot = 0, size - 1 do
        local idx = self.levPage * size + slot + 1
        local item = list[idx]
        local groupW = self.widgets["lev_group_" .. slot]
        local titleW = self.widgets["title_" .. slot]
        local iconW  = self.widgets["icon_" .. slot]
        local lineW  = self.widgets["line_" .. slot]
        local btnW   = self.widgets["btn_" .. slot]
        setVisible(groupW, item ~= nil)   -- 最后一页多余的框整组隐藏
        setVisible(titleW, item ~= nil)
        setVisible(iconW, item ~= nil)
        setVisible(lineW, item ~= nil)
        setVisible(btnW, item ~= nil)
        if item then
            local lv = item.level or 0
            setText(titleW, "Lv " .. tostring(lv))   -- 注意空格，不用多语言
            if item.imageKey then setImg(iconW, item.imageKey) end
            -- line_X：头像/背景/方块皮肤类不显示（连背景图一起隐藏）；其他显示奖励名（如豆 x1000）
            local rewardZh = Progress.Text(item.reward, 1) or ""
            local hideType = rewardZh:find("头像", 1, true) or rewardZh:find("背景", 1, true) or rewardZh:find("方块皮肤", 1, true)
            local showLine = not hideType
            setVisible(lineW, showLine)
            setOpacity(lineW, showLine and 1.0 or 0.0)
            setFontSize(lineW, (lang == 3) and 14 or 13)   -- 中文/英文 13，阿文 14
            if showLine then setText(lineW, Progress.Text(item.reward, lang) or "") end
            -- btn_X：已领取 / 领取 / 未解锁（本期只展示：Lv1 默认解锁已领取，其余未解锁）
            local state = (lv == 1) and "claimed" or "notUnlocked"
            setBtnText(btnW, tr(state, lang))
            local img = (state == "claimed") and BTN_IMG_CLAIMED or BTN_IMG_UNREACHED
            setBtnImg(btnW, img)
            -- lev_text_0 只显示「当前经验」；lev_cur 显示 "Lv X"（X=玩家当前等级，本期展示用 Lv1）
            -- lev_value = "当前经验/需要的经验"（当前 0）
            if slot == 0 then
                local curLv = 1
                setText(self.widgets.lev_text_0, tr("curExp", lang))
                setText(self.widgets.lev_cur, "Lv " .. tostring(curLv))
                setText(self.widgets.lev_value, "0/" .. tostring(item.total or 0))
                setProgress(self.widgets.bar, 0)
            end
            print("[Chengzhang][DIAG] 等级 slot=" .. slot .. " lv=" .. tostring(lv) ..
                  " reward=" .. tostring(rewardZh) .. " state=" .. state)
        end
    end
end

function ChengzhangPanelClient:TurnLevel(delta)
    local size = (Progress.PageSize or {}).Level or 4
    local totalPages = math.max(1, math.ceil(#(Progress.Levels or {}) / size))
    self.levPage = math.max(0, math.min(totalPages - 1, self.levPage + delta))
    self:RefreshLevel()
end

-- ===== 成就页：每页 3 项 =====
function ChengzhangPanelClient:RefreshAchievement()
    local list = Progress.Achievements or {}
    local size = (Progress.PageSize or {}).Achievement or 3
    local totalPages = math.max(1, math.ceil(#list / size))
    if self.cjPage < 0 then self.cjPage = 0 end
    if self.cjPage >= totalPages then self.cjPage = totalPages - 1 end
    local lang = self:_lang()

    setText(self.widgets.title_name, tr("title", lang))
    -- cj_tip_0 = "已完成成就 8/24"（本期只展示：X=8）；cj_tip_1 固定文案
    setText(self.widgets.cj_tip_0, tr("doneAchievement", lang) .. " 8/24")
    setText(self.widgets.cj_tip_1, tr("achTip1", lang))

    for slot = 0, size - 1 do
        local idx = self.cjPage * size + slot + 1
        local item = list[idx]
        local groupW = self.widgets["cj_group_" .. slot]
        local iconW = self.widgets["cj_icon_" .. slot]
        local lineW = self.widgets["cj_line_" .. slot]
        local noW   = self.widgets["cj_no_" .. slot]
        local valW  = self.widgets["cj_bar_value_" .. slot]
        local btnW  = self.widgets["cj_btn_" .. slot]
        local barW  = self.widgets["bar_" .. slot]
        setVisible(groupW, item ~= nil)   -- 最后一页多余的框整组隐藏
        setVisible(iconW, item ~= nil)
        setVisible(lineW, item ~= nil)
        setVisible(noW, item ~= nil)
        setVisible(valW, item ~= nil)
        setVisible(btnW, item ~= nil)
        setVisible(barW, item ~= nil)
        if item then
            setFontSize(lineW, (lang == 3) and 14 or 13)   -- 中文/英文 13，阿文 14
            setText(lineW, wrapCjCondition(Progress.Text(item.condition, lang) or "", lang))  -- 达成条件（按语言固定行宽换行）
            setText(noW, tostring(idx))                    -- 编号从 1 开始
            setText(valW, "0/0")                           -- 完成度/需要的完成度（本期只展示占位）
            if item.imageKey then setImg(iconW, item.imageKey) end
            setProgress(barW, 0)
            -- cj_btn_X：已领取 / 领取 / 未达成（本期只展示：默认未达成）
            setBtnText(btnW, tr("unreached", lang))
            setBtnImg(btnW, BTN_IMG_UNREACHED)
            print("[Chengzhang][DIAG] 成就 slot=" .. slot .. " name=" .. tostring(Progress.Text(item.name, 1)) ..
                  " reward=" .. tostring(Progress.Text(item.reward, 1)))
        end
    end
end

function ChengzhangPanelClient:TurnAchievement(delta)
    local size = (Progress.PageSize or {}).Achievement or 3
    local totalPages = math.max(1, math.ceil(#(Progress.Achievements or {}) / size))
    self.cjPage = math.max(0, math.min(totalPages - 1, self.cjPage + delta))
    self:RefreshAchievement()
end

function ChengzhangPanelClient:RefreshLang()
    if not self.canvas then return end
    self:SetTab(self.tab)
end

function ChengzhangPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    print("[Chengzhang][DIAG] _showAll canvas=" .. tostring(canvas))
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

    local names = { ROOT, "bg", "bground", "btn_close", "type_btn_chengjiu", "type_btn_lev",
                    "title", "title_name", "back", "type_lev_group", "type_chengjiu_group",
                    "lev_tip", "lev_btn_left", "lev_btn_right",
                    "bar_background", "lev_text_0", "lev_cur", "bar", "lev_value",
                    "title_back", "cj_tip_0", "cj_tip_1", "cj_btn_left", "cj_btn_right" }
    for slot = 0, 3 do
        names[#names + 1] = "lev_group_" .. slot
        names[#names + 1] = "title_" .. slot
        names[#names + 1] = "icon_" .. slot
        names[#names + 1] = "line_" .. slot
        names[#names + 1] = "btn_" .. slot
        names[#names + 1] = "cj_group_" .. slot
        names[#names + 1] = "cj_icon_" .. slot
        names[#names + 1] = "cj_line_" .. slot
        names[#names + 1] = "cj_btn_" .. slot
        names[#names + 1] = "cj_bar_value_" .. slot
        names[#names + 1] = "cj_no_" .. slot
        names[#names + 1] = "bar_" .. slot
    end
    for _, nm in ipairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[nm] = w
        else
            print("[Chengzhang][DIAG] 控件未找到 name=" .. nm)
        end
    end
    self:SetTab(self.tab)
end

function ChengzhangPanelClient:_bindButton(name, fn)
    if self._bound[name] then return end
    local w = self.widgets[name]
    if not w then
        print("[Chengzhang][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[Chengzhang][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name))
        return
    end
    local handler = function(_self, _ps)
        print("[Chengzhang][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[Chengzhang][DIAG] 绑定 name=" .. tostring(name) .. " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function ChengzhangPanelClient:_build()
    self:_bindButton("btn_close", function()
        self:Close()
        if self.deps.onClose then self.deps.onClose() end
    end)
    self:_bindButton("type_btn_lev", function() self:SetTab("lev") end)
    self:_bindButton("type_btn_chengjiu", function() self:SetTab("cj") end)
    self:_bindButton("lev_btn_left", function() self:TurnLevel(-1) end)
    self:_bindButton("lev_btn_right", function() self:TurnLevel(1) end)
    self:_bindButton("cj_btn_left", function() self:TurnAchievement(-1) end)
    self:_bindButton("cj_btn_right", function() self:TurnAchievement(1) end)
end

function ChengzhangPanelClient:Open()
    self.visible = true
    print("[Chengzhang][DIAG] Open canvas=" .. tostring(self.canvas ~= nil))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then return end
    local key = (Config.AchievementUI or {}).PanelClientKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[Chengzhang] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[Chengzhang][DIAG] 加载回调 canvas=" .. tostring(canvas))
            if not canvas then
                print("[Chengzhang] 动态加载返回 nil")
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
                if self.visible then self:SetTab(self.tab) end
            end)
        end)
    end)
    print("[Chengzhang][DIAG] ClientLoadUMGResAsync ok=" .. tostring(ok) .. " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function ChengzhangPanelClient:Close()
    self.visible = false
    setVisible(self.canvas, false)
end

function ChengzhangPanelClient:Destroy()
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

return ChengzhangPanelClient
