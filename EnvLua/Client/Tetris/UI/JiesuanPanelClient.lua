-- JiesuanPanelClient：客户端动态结算界面（endpanel，新结算 UMG）。
-- 资源：Config.SettleUI.PanelClientKey（51_UMGPreset_CustomAsset-3-3478-...）。
-- 结构（控件名来自结构图）：
--   end
--     > endpanel_back > title_0 / title_1 / title_2
--     > win           > line_name_0 / line_score_0 / line_dou_0
--     > fail          > line_name_1 / line_score_1 / line_dou_1
--     > endpanel_btn
-- 3局2胜：回合结算 win/fail 组显示本局胜/负者（标题=获胜局数，豆数列=累计胜局）；
-- 最终结算标题=豆数，豆数列：PVP 按押注额输赢（+bet / -bet）；人机仅胜方真人得奖励（+aiReward / 0），输了两行均 0。
-- 按钮分「开始下一局 / 返回」。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua        ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID(number)

local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local JiesuanPanelClient = {}
JiesuanPanelClient.__index = JiesuanPanelClient

local EV_CLICK = 120000
local ROOT = "end"

local function setVisible(w, v)
    if not w then return end
    pcall(function() w:SetVisible(v) end)
end

local function setText(w, s)
    if not w then return end
    pcall(function() w:SetTextContent(tostring(s)) end)
end

local function setBtnText(w, s)
    if not w then return end
    pcall(function() w:SetButtonText(tostring(s)) end)
end

local function setFontSize(w, size)
    if not w then return end
    pcall(function() w:SetTextFontSize(size) end)
end

local function tr(v, lang)
    if type(v) == "string" then return v end
    if type(v) ~= "table" then return "" end
    return v[lang] or v[2] or v[1] or ""
end

function JiesuanPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    o.result = nil
    return o
end

function JiesuanPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

-- result 字段（由 TetrisClient:_endBattle 传入）：
--   final      = 是否最终结算（有人累计2胜）
--   winnerIsMe = 本局/本场胜者是否为我方
--   myName/oppName, myScore/oppScore = 双方名字与本局分数
--   myWins/oppWins = 双方累计胜局数（回合结算用）
--   bet        = 最终押注额（PVP 最终结算用，+bet / -bet）
--   aiMode     = 是否人机最终结算（true 时豆数列只显示真人奖励，不显示押注）
--   aiReward   = 人机获胜时的豆奖励；nil/0 = 未获得（输了显示 0）
-- win 组显示胜者、fail 组显示负者。
function JiesuanPanelClient:RefreshContent()
    if not self.canvas then return end
    local r = self.result or {}
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    local S = Config.SettleUI or {}
    local final = (r.final == true)
    local winnerIsMe = (r.winnerIsMe == true)

    -- 胜者/负者信息（本局）
    local winName  = winnerIsMe and r.myName  or r.oppName
    local loseName = winnerIsMe and r.oppName or r.myName
    local winScore = winnerIsMe and r.myScore or r.oppScore
    local loseScore= winnerIsMe and r.oppScore or r.myScore
    local winWins  = winnerIsMe and r.myWins  or r.oppWins
    local loseWins = winnerIsMe and r.oppWins or r.myWins
    local bet = tonumber(r.bet) or 0
    local aiMode = (r.aiMode == true)
    local aiReward = tonumber(r.aiReward) or 0

    -- 列标题：玩家 / 积分 / (获胜局数 | 豆数)
    setText(self.widgets.title_0, tr(S.TitlePlayer, lang))
    setText(self.widgets.title_1, tr(S.TitleScore, lang))
    setText(self.widgets.title_2, tr(final and S.TitleBeans or S.TitleWins, lang))
    for _, w in pairs({ self.widgets.title_0, self.widgets.title_1, self.widgets.title_2 }) do
        setFontSize(w, (lang == 3) and 14 or 13)
    end

    -- win 组：胜者；fail 组：负者
    setText(self.widgets.line_name_0, winName or "?")
    setText(self.widgets.line_score_0, tostring(winScore or 0))
    setText(self.widgets.line_name_1, loseName or "?")
    setText(self.widgets.line_score_1, tostring(loseScore or 0))
    for _, w in pairs({ self.widgets.line_name_0, self.widgets.line_score_0,
                        self.widgets.line_name_1, self.widgets.line_score_1,
                        self.widgets.line_dou_0, self.widgets.line_dou_1 }) do
        setFontSize(w, (lang == 3) and 14 or 13)
    end
    local winDou, loseDou
    if final then
        if aiMode then
            -- 人机：只有获胜才加豆；奖励真假人所在行，AI 行恒 0。输了 myDou=0，不出现 +0/-0。
            local myDou = aiReward > 0 and ("+" .. tostring(aiReward)) or "0"
            winDou  = winnerIsMe and myDou or "0"
            loseDou = winnerIsMe and "0" or myDou
        else
            winDou, loseDou = "+" .. tostring(bet), "-" .. tostring(bet)
        end
    else
        winDou, loseDou = tostring(winWins or 0), tostring(loseWins or 0)
    end
    setText(self.widgets.line_dou_0, winDou)
    setText(self.widgets.line_dou_1, loseDou)

    -- 按钮文字
    setBtnText(self.widgets.endpanel_btn, tr(final and S.BtnBack or S.BtnNext, lang))

    print("[Jiesuan][DIAG] 刷新 final=" .. tostring(final) .. " winnerIsMe=" .. tostring(winnerIsMe) ..
          " bet=" .. tostring(bet) .. " aiMode=" .. tostring(aiMode) .. " aiReward=" .. tostring(aiReward) ..
          " win=" .. tostring(winName) .. "/" .. tostring(winScore) .. "/" .. tostring(winDou) ..
          " fail=" .. tostring(loseName) .. "/" .. tostring(loseScore) .. "/" .. tostring(loseDou) ..
          " btn=" .. tostring(final and S.BtnBack or S.BtnNext))
end

function JiesuanPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    print("[Jiesuan][DIAG] _showAll canvas=" .. tostring(canvas))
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

    local names = {
        ROOT,
        "endpanel_back",
        "title_0", "title_1", "title_2",
        "win", "line_name_0", "line_score_0", "line_dou_0",
        "fail", "line_name_1", "line_score_1", "line_dou_1",
        "endpanel_btn",
    }
    local found, missing = 0, 0
    for _, nm in ipairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[nm] = w
            found = found + 1
        else
            missing = missing + 1
            print("[Jiesuan][DIAG] 控件未找到 name=" .. nm)
        end
    end
    print("[Jiesuan][DIAG] 控件缓存 found=" .. tostring(found) .. " missing=" .. tostring(missing))
    self:RefreshContent()
end

function JiesuanPanelClient:_bindButton(name, fn)
    if self._bound[name] then return end
    local w = self.widgets[name]
    if not w then
        print("[Jiesuan][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[Jiesuan][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name))
        return
    end
    local handler = function(_self, _ps)
        print("[Jiesuan][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[Jiesuan][DIAG] 绑定 name=" .. tostring(name) .. " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function JiesuanPanelClient:_build()
    self:_bindButton("endpanel_btn", function()
        local final = (self.result and self.result.final == true)
        print("[Jiesuan][DIAG] endpanel_btn 点击 final=" .. tostring(final))
        if final then
            if self.deps.onBack then self.deps.onBack() end
        else
            if self.deps.onNextRound then self.deps.onNextRound() end
        end
    end)
end

function JiesuanPanelClient:Open(result)
    self.result = result
    self.visible = true
    print("[Jiesuan][DIAG] Open canvas=" .. tostring(self.canvas ~= nil) ..
          " win=" .. tostring(result and result.win))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then return end
    local key = (Config.SettleUI or {}).PanelClientKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[Jiesuan] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[Jiesuan][DIAG] 加载回调 canvas=" .. tostring(canvas))
            if not canvas then
                print("[Jiesuan] 动态加载返回 nil")
                return
            end
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
        end)
    end)
    print("[Jiesuan][DIAG] ClientLoadUMGResAsync ok=" .. tostring(ok) .. " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function JiesuanPanelClient:Close()
    self.visible = false
    setVisible(self.canvas, false)
end

function JiesuanPanelClient:Destroy()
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

return JiesuanPanelClient
