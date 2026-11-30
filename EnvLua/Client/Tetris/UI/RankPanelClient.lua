-- RankPanelClient：客户端动态排行榜面板（资源 UMG 方式），参考 SoundPanelClient 实现。
-- 点开始界面排行榜入口时由客户端本地加载 rank CanvasPreset；数据仍走 GameState 的
-- P5_RequestLeaderboard / P5_LeaderboardData → Battle.onLeaderboard → deps.onData 回调。
-- 资源层级（控件名见结构图）：
--   rankpanel > bg / rank_mid_pic
--            > rank_title[图片，三语 rank_title_0/1/2]
--              > rank_btn_close / rank_btn_dou(>rank_btn_biaoji_dou)
--              / rank_btn_win(>rank_btn_biaoji_win) / rank_title_tip
--            > title > rank_title_name_0 / 1 / 2
--            > rank_line_0..9 > rank_line_name_N / rank_line_score_N（0 基！）
--
-- 2026-11-28 实跑修正：
--   - 行控件名 0 基（rank_line_name_0~9），先前 1~10 循环导致第 0 行从未写入；
--   - rank_title 是图片，按当前语言换 rank_title_0/1/2（SetImageContent + AssetRef 句柄）；
--   - 标记图控件名与实际语义相反：dou 页签显示 biaoji_win，win 页签显示 biaoji_dou；
--   - 切页签时同步改 rank_title_name_2（胜场/豆）与 rank_title_tip（提示）三语。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientWidget.lua:18         GetInstanceUUID()->number|nil（CustomUIClicked @listen 用）
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity / SetImageOpacity @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
--
-- 设计：
--   - 表头/提示文案复用 Config.LangUI.Contents 既有条目（按 texts[1] 查三语）。
--   - 10 行数据由 deps.onData 回调里的 SetEntries 写入；Open 时先清空。
--   - dou/win 是两个榜页签，各自展开一张选中标记图；胜场榜/豆数榜数据由同一 RPC 回传，切页切数据。
--   - 资源未注册（AssetRef[key]=nil）时回退旧预置面板（ClientUI:OpenLeaderboard/...）。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local RankPanelClient = {}
RankPanelClient.__index = RankPanelClient

local EV_CLICK = 120000
local ROOT = "rankpanel"
local CONTAINERS = { "rankpanel", "rank_title", "title" }
local CLOSE_BTN = "rank_btn_close"
local DOU_BTN = "rank_btn_dou"
local WIN_BTN = "rank_btn_win"
-- 标记图：控件名与实际语义相反（用户 2026-11-28 实跑确认）
local DOU_MARK = "rank_btn_biaoji_win"   -- 豆榜页签显示这张
local WIN_MARK = "rank_btn_biaoji_dou"   -- 胜场榜页签显示这张
local TITLE_IMG = "rank_title"           -- 标题图（三语，见下）
local TITLE_IMGS = {
    "23_ImagePreset_181441662718554",    -- rank_title_0 中文
    "23_ImagePreset_181442214848193",    -- rank_title_1 英文
    "23_ImagePreset_181443529994338",    -- rank_title_2 阿语
}
local TIP_TEXT = "rank_title_tip"
local HEAD_TEXTS = { "rank_title_name_0", "rank_title_name_1", "rank_title_name_2" }
-- 表头/提示的中文原文（与 Config.LangUI.Contents 的 texts[1] 对齐）
local TEXT_KEYS = {
    TIP_TEXT,
    HEAD_TEXTS[1], HEAD_TEXTS[2], HEAD_TEXTS[3],
}
-- 胜场榜 / 豆榜 的提示与表头第 3 列（豆榜文案走独立三语表，不污染 LangUI.Contents）
local TEXT_ZH_BY_TAB = {
    win = {
        [HEAD_TEXTS[1]] = "排名",
        [HEAD_TEXTS[2]] = "玩家",
        [TIP_TEXT]      = "按最高胜场排名",
        [HEAD_TEXTS[3]] = "胜场",
    },
    dou = {
        [TIP_TEXT]      = "按最高豆排名",
        [HEAD_TEXTS[3]] = "豆",
    },
}
local DOU_TEXTS = {
    tip   = { "按最高豆排名", "Ranked by Most Beans", "الترتيب حسب عدد الحبوب" },
    col3  = { "豆", "Beans", "الحبوب" },
}

-- 从 Config.LangUI.Contents 按中文原文取三语文案（复用既有条目，避免重复登记）
local function tr(zh, lang)
    for _, item in ipairs((Config.LangUI or {}).Contents or {}) do
        if item.texts and item.texts[1] == zh then
            return item.texts[lang] or zh
        end
    end
    return zh
end

-- 动态面板是否可用：配置 key 存在且 AssetRef 已注册（未注册时上层走旧预置面板）
function RankPanelClient:HasDynamicPanel()
    local key = (Config.RankScreen or {}).ClientPanelKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function RankPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.widgets = {}
    o.rows = {}
    o.visible = false
    o.tab = "win"   -- 默认胜场榜
    return o
end

function RankPanelClient:_widget(name)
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

-- 显示面板：canvas → root → 具名容器 → 全部子控件；缓存所有需写入的控件
function RankPanelClient:_showAll()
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

    local names = { CLOSE_BTN, DOU_BTN, WIN_BTN, DOU_MARK, WIN_MARK, TITLE_IMG, TIP_TEXT,
                    HEAD_TEXTS[1], HEAD_TEXTS[2], HEAD_TEXTS[3] }
    for i = 0, 9 do
        names[#names + 1] = "rank_line_name_" .. i
        names[#names + 1] = "rank_line_score_" .. i
    end
    for _, name in ipairs(names) do
        local w = self:_widget(name)
        if w then
            self.widgets[name] = w
            if name == CLOSE_BTN or name == DOU_BTN or name == WIN_BTN then
                pcall(function() w:SetInteraction(true) end)
            end
            pcall(function() w:SetOpacity(1.0) end)
        end
    end
    self:SetEntries(self._winEntries, self._beanEntries)
    self:_applyTab()   -- 内部会调 RefreshLang（标题图 + 表头/提示）
end

-- 标题图 + 表头/提示三语（随当前页签切文案）
function RankPanelClient:RefreshLang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    -- rank_title 标题图：AssetRef 句柄 + SetImageContent（参照 DressPanel:setImg）
    local titleW = self.widgets[TITLE_IMG]
    local titleKey = TITLE_IMGS[lang]
    local titleRef = (type(titleKey) == "string" and type(AssetRef) == "table") and AssetRef[titleKey] or nil
    if titleW and titleRef then pcall(function() titleW:SetImageContent(titleRef) end) end
    -- 表头 0/1 固定，2 与提示随页签
    for i = 1, 2 do
        local w = self.widgets[HEAD_TEXTS[i]]
        if w then
            local ok, txt = pcall(function() return tr(TEXT_ZH_BY_TAB.win[HEAD_TEXTS[i]], lang) end)
            if ok and txt then pcall(function() w:SetTextContent(txt) end) end
        end
    end
    local zhMap = TEXT_ZH_BY_TAB[self.tab] or TEXT_ZH_BY_TAB.win
    local tipZh, col3Zh = zhMap[TIP_TEXT], zhMap[HEAD_TEXTS[3]]
    local tipTxt, col3Txt
    if self.tab == "dou" then
        tipTxt, col3Txt = DOU_TEXTS.tip[lang], DOU_TEXTS.col3[lang]
    else
        local okA, a = pcall(function() return tr(tipZh, lang) end)
        local okB, b = pcall(function() return tr(col3Zh, lang) end)
        tipTxt, col3Txt = okA and a or tipZh, okB and b or col3Zh
    end
    local tipW = self.widgets[TIP_TEXT]
    if tipW and tipTxt then pcall(function() tipW:SetTextContent(tipTxt) end) end
    local col3W = self.widgets[HEAD_TEXTS[3]]
    if col3W and col3Txt then pcall(function() col3W:SetTextContent(col3Txt) end) end
end

-- 两个榜页签：标记图控件名反置（dou 页亮 biaoji_win，win 页亮 biaoji_dou）
function RankPanelClient:_applyTab()
    for _, e in ipairs({ { DOU_MARK, self.tab == "dou" }, { WIN_MARK, self.tab == "win" } }) do
        local w = self.widgets[e[1]]
        if w then
            pcall(function() w:SetVisible(e[2]) end)
            pcall(function() w:SetImageOpacity(e[2] and 1.0 or 0.0) end)
        end
    end
    self:RefreshLang()   -- 页签切换时第 3 列与提示同步变化
end

-- 填充 10 行（两个 1 基列表：胜场榜 / 豆数榜；控件名 rank_line_*_0~9 为 0 基）
-- 传 nil 表示本榜数据暂未到达：保留上次缓存，不清空。
function RankPanelClient:SetEntries(winEntries, beanEntries)
    if winEntries ~= nil then self._winEntries = winEntries end
    if beanEntries ~= nil then self._beanEntries = beanEntries end
    self.entries = (self.tab == "dou") and self._beanEntries or self._winEntries
    for i = 0, 9 do
        local e = self.entries and self.entries[i + 1]
        local nw = self.widgets["rank_line_name_" .. i]
        local sw = self.widgets["rank_line_score_" .. i]
        if nw then pcall(function() nw:SetTextContent(e and e.Name or "") end) end
        if sw then pcall(function() sw:SetTextContent(e and tostring(e.Value) or "") end) end
    end
end

-- 打开面板时先清屏，等 P5_LeaderboardData 到达后由 SetEntries 填入；不动缓存。
function RankPanelClient:ClearRows()
    for i = 0, 9 do
        local nw = self.widgets["rank_line_name_" .. i]
        local sw = self.widgets["rank_line_score_" .. i]
        if nw then pcall(function() nw:SetTextContent("") end) end
        if sw then pcall(function() sw:SetTextContent("") end) end
    end
end

-- 官方标准按钮绑定：uuid 必须 number
function RankPanelClient:_bindButton(name, fn)
    local w = self.widgets[name]
    if not w then return end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then return end
    self.host:AddVPEvent(EV_CLICK, function(_self, _ps)
        fn()
    end, self, n)
end

function RankPanelClient:_build()
    self:_bindButton(CLOSE_BTN, function()
        if self.deps.onClose then self.deps.onClose() end
        self:Close()
    end)
    self:_bindButton(DOU_BTN, function()
        self.tab = "dou"
        self:_applyTab()
        self:SetEntries()   -- 按页签选豆数榜缓存
        print("[RankPanel] 切豆榜 dou")
    end)
    self:_bindButton(WIN_BTN, function()
        self.tab = "win"
        self:_applyTab()
        self:SetEntries()   -- 按页签选胜场榜缓存
        print("[RankPanel] 切胜场榜 win")
    end)
end

-- 显示排行榜：懒加载 canvas（首次）→ 显示 → 绑定；资源未注册时回退旧预置面板
function RankPanelClient:Open()
    self.visible = true
    if self.canvas then
        self:_showAll()
        return
    end
    if self.loading then return end
    local key = (Config.RankScreen or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then return end
    self.loading = true
    local ok = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            if not canvas then return end
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            if self.deps.onOpen then self.deps.onOpen() end
            self.host:AddTimerOnce(0.3, function()
                if self.canvas and self.visible then self:_showAll() end
            end)
        end)
    end)
    if not ok then self.loading = false end
end

function RankPanelClient:Close()
    self.visible = false
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
end

function RankPanelClient:Destroy()
    self.visible = false
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
end

return RankPanelClient
