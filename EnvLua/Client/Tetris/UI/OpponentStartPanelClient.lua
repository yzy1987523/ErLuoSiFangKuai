-- OpponentStartPanelClient：真人对战「对方已点开始游戏」确认弹窗（客户端动态 UMG）。
-- 触发链：一端点开始 → 服务端 P12_StartScreenClicked → P12_OpponentStartScreen 广播
--         → Client/Actor/ClassicGameState.lua → TetrisClient:OnOpponentStartScreen → 本模块 Show()。
-- 结构（控件名见 Config.OpponentStartPanel.TextName）：
--   title 文本「对方已进入对局」/ tip 文本「对局即将开始」/ num 倒计时数字
--   btn_yes 按钮「立即开始」→ deps.onYes()（等同直接点「开始游戏」）
--   btn_no  按钮「拒绝」→ 仅 Close()
-- 倒计时：num 从 5 每秒 -1 到 0；显示 0 后 AutoAgreeDelay 秒仍未选择 → 自动走 btn_yes。
-- 资源 key 见 Config.OpponentStartPanel.ClientPanelKey（51_UMGPreset_CustomAsset-3-2216-...）。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua          ClientLoadUMGResAsync(AssetRef, cb) @ClientOnly / RemoveUMGRes @Both
--   Core/WoWClientUserWidget.lua          GetWidgetFromName / GetRootWidget / GetAllWidgets / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientCustomUIWidget.lua      SetVisible / SetOpacity / SetInteraction @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua   SetTextContent(Text) @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua SetButtonText @ClientOnly
--   Core/Define/RcEventIdDefine.lua       CustomUIClicked=120000 @listen InstanceID(number)
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local OpponentStartPanelClient = {}
OpponentStartPanelClient.__index = OpponentStartPanelClient

local EV_CLICK = 120000

local function cfg()
    return Config.OpponentStartPanel or {}
end

local function panelKey()
    return cfg().ClientPanelKey
end

local function nameOf(k, default)
    local n = (cfg().TextName or {})[k]
    if type(n) == "string" and n ~= "" then return n end
    return default
end

local function tr(tbl, lang)
    if type(tbl) ~= "table" then return tostring(tbl or "") end
    return tbl[lang] or tbl[2] or tbl[1] or ""
end

function OpponentStartPanelClient:HasDynamicPanel()
    local key = panelKey()
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function OpponentStartPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host, o.deps = host, deps or {}
    o.canvas, o.loading, o.visible = nil, false, false
    o.widgets, o.bound, o.handlers = {}, {}, {}
    o.decided = false
    o.count = 5
    o.gen = 0
    o.tickTimer, o.autoTimer = nil, nil
    o._diagDumped = false
    return o
end

function OpponentStartPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

local function setVisible(w, v)
    if not w then return end
    pcall(function() w:SetVisible(v) end)
end

local function setButtonText(w, text)
    if not w then return end
    local ok = pcall(function() w:SetButtonText(text) end)
    if not ok then pcall(function() w:SetTextContent(text) end) end
end

local function lang(self)
    local l = (self.deps.getLang and self.deps.getLang()) or 2
    l = tonumber(l) or 2
    if l < 1 or l > 3 then l = 2 end
    return l
end

-- 文本按当前语言重写；num 始终显示当前倒计时数字
function OpponentStartPanelClient:_applyTexts()
    local l = lang(self)
    local T = cfg().Texts or {}
    if self.widgets.title then
        pcall(function() self.widgets.title:SetTextContent(tr(T.title, l)) end)
    end
    if self.widgets.tip then
        pcall(function() self.widgets.tip:SetTextContent(tr(T.tip, l)) end)
    end
    if self.widgets.num then
        pcall(function() self.widgets.num:SetTextContent(tostring(self.count)) end)
    end
    setButtonText(self.widgets.yes, tr(T.yes, l))
    setButtonText(self.widgets.no, tr(T.no, l))
end

function OpponentStartPanelClient:RefreshLang()
    self:_applyTexts()
end

-- 显示父画布后引擎会异步带出子控件并可能重置可见性，故显示/0.25s 后各补写一次
function OpponentStartPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, cfg().Layer or "Modal")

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

    local names = {
        title = nameOf("title", "title"), tip = nameOf("tip", "tip"),
        num = nameOf("num", "num"), yes = nameOf("yes", "btn_yes"),
        no = nameOf("no", "btn_no"),
    }
    for key, nm in pairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[key] = w
            if key == "yes" or key == "no" then pcall(function() w:SetInteraction(true) end) end
            pcall(function() w:SetOpacity(1.0) end)
        else
            print("[OpponentStart][DIAG] 控件未找到 key=" .. key .. " name=" .. nm)
        end
    end

    -- 一次性打印真实控件名/UUID，便于把 TextName 对齐编辑器的 UMG 子控件名
    if not self._diagDumped then
        self._diagDumped = true
        local okA, allA = pcall(function() return canvas:GetAllWidgets() end)
        if okA and allA then
            local okN, nA = pcall(function()
                return (type(allA.Num) == "function") and allA:Num() or #allA
            end)
            if okN then
                for i = 0, (tonumber(nA) or 0) - 1 do
                    local okW, w = pcall(function()
                        return (type(allA.Get) == "function") and allA:Get(i) or allA[i + 1]
                    end)
                    if okW and w then
                        local okNm, nm = pcall(function()
                            if type(w.GetProxy) == "function" then
                                local pxy = w:GetProxy()
                                if pxy and type(pxy.GetName) == "function" then return pxy:GetName() end
                            end
                            return nil
                        end)
                        local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
                        print("[OpponentStart][DIAG] widget[" .. i .. "] name=" .. tostring(okNm and nm) ..
                            " uuid=" .. tostring(okU and uuid))
                    end
                end
            end
        end
    end
    self:_applyTexts()
    UILayers.Apply(canvas, cfg().Layer or "Modal")
end

-- 官方标准按钮绑定：@listen InstanceUUID 必须是 number（string 会静默不匹配）
function OpponentStartPanelClient:_bindButton(key, fn)
    if self.bound[key] then return end
    local w = self.widgets[key]
    if not w then return end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[OpponentStart][DIAG] 绑定跳过：UUID 非数字 key=" .. key .. " uuid=" .. tostring(uuid))
        return
    end
    local handler = function(_self, _ps)
        print("[OpponentStart][DIAG] 点击 key=" .. key .. " uuid=" .. tostring(n))
        fn()
    end
    local okB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    if okB then
        self.bound[key] = true
        self.handlers[key] = handler
    end
    print("[OpponentStart][DIAG] 绑定 key=" .. key .. " uuid=" .. tostring(n) .. " ok=" .. tostring(okB))
end

function OpponentStartPanelClient:_build()
    self:_bindButton("yes", function() self:_accept("button") end)
    self:_bindButton("no", function() self:_reject() end)
end

function OpponentStartPanelClient:_stopTimers()
    self.gen = (self.gen or 0) + 1   -- 代际令牌：旧回调一律拒绝续期
    if self.tickTimer then
        pcall(function() self.host:RemoveTimer(self.tickTimer) end)
        self.tickTimer = nil
    end
    if self.autoTimer then
        pcall(function() self.host:RemoveTimer(self.autoTimer) end)
        self.autoTimer = nil
    end
end

function OpponentStartPanelClient:_startCountdown()
    self:_stopTimers()
    self.decided = false
    self.count = math.max(0, tonumber(cfg().CountdownFrom) or 5)
    self:_paintNum()
    print("[OpponentStart][Client] 倒计时开始 from=" .. tostring(self.count))
    local gen = self.gen
    local tickSec = tonumber(cfg().TickSec) or 1.0
    local function tick()
        if not self.visible or self.decided or self.gen ~= gen then return end
        self.count = self.count - 1
        if self.count < 0 then self.count = 0 end
        self:_paintNum()
        if self.count <= 0 then
            local delay = tonumber(cfg().AutoAgreeDelay) or 0.25
            self.autoTimer = self.host:AddTimerOnce(delay, function()
                if not self.visible or self.decided or self.gen ~= gen then return end
                self:_accept("timeout")
            end)
            print("[OpponentStart][Client] 倒计时到 0，" .. tostring(delay) .. "s 后自动同意")
        else
            self.tickTimer = self.host:AddTimerOnce(tickSec, tick)
        end
    end
    self.tickTimer = self.host:AddTimerOnce(tickSec, tick)
end

function OpponentStartPanelClient:_paintNum()
    local w = self.widgets.num
    if not w then return end
    pcall(function() w:SetTextContent(tostring(self.count)) end)
end

function OpponentStartPanelClient:_accept(reason)
    if self.decided then return end
    self.decided = true
    print("[OpponentStart][Client] 同意 reason=" .. tostring(reason))
    self:Close()
    if self.deps.onYes then self.deps.onYes(reason) end
end

function OpponentStartPanelClient:_reject()
    if self.decided then return end
    self.decided = true
    print("[OpponentStart][Client] 拒绝 → 关闭面板")
    self:Close()
    if self.deps.onNo then self.deps.onNo() end
end

-- 对方点开始：懒加载 canvas → Modal 层显示 → 写 5 个控件 → 起倒计时
function OpponentStartPanelClient:Show()
    if self.visible then
        self:_showAll()   -- 已弹出：只补写状态，不重置倒计时
        return
    end
    self.visible = true
    self.decided = false
    if self.canvas then
        self:_showAll()
        self:_build()
        self:_startCountdown()
        return
    end
    if self.loading then return end
    local key = panelKey()
    local ref = (type(key) == "string" and key ~= "" and type(AssetRef) == "table") and AssetRef[key] or nil
    if not ref then
        print("[OpponentStart][WARN] 资源未注册（占位 key?）key=" .. tostring(key) .. "，弹窗不显示")
        self.visible = false
        return
    end
    self.loading = true
    local ok = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            if not canvas then
                print("[OpponentStart][WARN] 动态加载返回 nil")
                return
            end
            -- 异步加载期间已关闭：不弹面板，直接回收
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            self:_startCountdown()
            self.host:AddTimerOnce(0.25, function()
                if self.visible and self.canvas then self:_showAll() end
            end)
        end)
    end)
    print("[OpponentStart][DIAG] Show 发起加载 key=" .. tostring(key) .. " ok=" .. tostring(ok))
    if not ok then self.loading = false end
end

function OpponentStartPanelClient:Close()
    self.visible = false
    self:_stopTimers()
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
end

function OpponentStartPanelClient:Destroy()
    self:Close()
    for key, handler in pairs(self.handlers or {}) do
        pcall(function() self.host:RemoveVPEvent(EV_CLICK, handler, self) end)
        self.handlers[key] = nil
    end
    self.bound = {}
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
end

return OpponentStartPanelClient
