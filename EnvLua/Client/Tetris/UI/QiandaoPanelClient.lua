-- QiandaoPanelClient：客户端动态签到界面（累计七日），本期只展示，不接真实签到状态/领取。
-- 结构（控件名来自结构图 qiandaopanel）：
--   qiandaopanel > bg
--                 > bground > back / tip / btn_close
--                          > title > title_name
--                          > group_0..6 > icon_X / day_name_X / line_X / zbpanel_btn_select_X
-- 数据来自 Common/Tetris/TetrisSignInConfig（源自 xlsx「签到奖励」sheet）。
-- 每次签到只取一种：有外观显示外观图、不显示豆子；无外观显示豆子图 +「+XXX」。
-- 按钮三态图与成长界面一致（已领取/领取/未解锁）。
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly / :23 SetTextFontSize
--   Core/LuaHint/WoWClientCustomUIButton.lua   SetButtonText / SetButtonNormalImage / SetButtonPressedImage @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local SignIn = require("EnvLua.Common.Tetris.TetrisSignInConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local QiandaoPanelClient = {}
QiandaoPanelClient.__index = QiandaoPanelClient

local EV_CLICK = 120000
local ROOT = "qiandaopanel"
local DAYS = 7

-- 按钮三态图（与成长界面一致）
local BTN_IMG_CLAIMED   = "23_ImagePreset_181441562535338"
local BTN_IMG_CANCLAIM  = "23_ImagePreset_181443794414531"
local BTN_IMG_UNREACHED = "23_ImagePreset_181442282005140"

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

local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = imgRef(imgKey)
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

local L = {
    title = { "签到", "Sign In", "تسجيل الدخول" },
    tip = { "累计登录，领取好礼", "Log in daily to claim rewards", "سجّل الدخول يوميًا احصل على المكافآت" },
    day = { "第", "Day ", "اليوم " },
    claimed = { "已领取", "Claimed", "تم الاستلام" },
    canClaim = { "领取", "Claim", "استلم" },
    unreached = { "未解锁", "Locked", "مقفل" },
}
local function tr(key, lang) local a = L[key] or {}; return a[lang] or a[2] or key end

function QiandaoPanelClient:HasDynamicPanel()
    local key = (Config.SignInUI or {}).PanelClientKey
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function QiandaoPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.visible = false
    o.widgets = {}
    o._bound = {}
    o._handlers = {}
    -- [Eco] 服务端权威签到：signDay=已登录天数(可领上限)，signClaimed=已领天数位掩码 bit0..6
    o.signDay = 0
    o.signClaimed = 0
    o.pendingDay = nil
    return o
end

-- [Eco] 服务端快照回传后更新进度并刷新界面
function QiandaoPanelClient:SetProgress(signDay, signClaimed)
    self.signDay = math.max(0, math.min(7, tonumber(signDay) or 0))
    self.signClaimed = math.max(0, math.floor(tonumber(signClaimed) or 0))
    self.pendingDay = nil
    if self.canvas then self:RefreshContent() end
    print("[Qiandao] 进度更新 login=" .. tostring(self.signDay) .. " mask=" .. tostring(self.signClaimed))
end

-- 按钮状态：1=已领取 2=领取(可点) 3=未解锁
function QiandaoPanelClient:_buttonState(day)
    if self.pendingDay == day then return 1 end              -- 已点领取等待回传，乐观置已领取
    local bit = 2 ^ (day - 1)
    if math.floor(self.signClaimed / bit) % 2 >= 1 then return 1 end  -- 位掩码：该天已领取
    if day <= self.signDay then return 2 end                 -- 已登录、可领取（含补领）
    return 3
end

function QiandaoPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

function QiandaoPanelClient:_lang()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return lang
end

-- 写 7 天卡片
function QiandaoPanelClient:RefreshContent()
    if not self.canvas then return end
    local lang = self:_lang()
    setText(self.widgets.title_name, tr("title", lang))
    setText(self.widgets.tip, tr("tip", lang))
    local list = SignIn.Days or {}

    for i = 0, DAYS - 1 do
        local item = list[i + 1]
        local groupW = self.widgets["group_" .. i]
        local iconW  = self.widgets["icon_" .. i]
        local dayW   = self.widgets["day_name_" .. i]
        local lineW  = self.widgets["line_" .. i]
        local btnW   = self.widgets["zbpanel_btn_select_" .. i]
        setVisible(groupW, item ~= nil)
        if item then
            local day = item.day or (i + 1)
            -- day_name_X：中文「第X天」；英/阿「Day X / اليوم X」
            if lang == 1 then
                setText(dayW, "第" .. tostring(day) .. "天")
            else
                setText(dayW, tr("day", lang) .. tostring(day))
            end
            -- line_X：与成长界面一致——头像/背景/方块皮肤不显示；豆数显示「+XXX」；其他奖励正常显示
            local kind = item.kind or "none"
            local hideLine = (kind == "avatar" or kind == "background" or kind == "block")
            setVisible(lineW, not hideLine)
            setOpacity(lineW, hideLine and 0.0 or 1.0)
            setFontSize(lineW, (lang == 3) and 14 or 13)
            if not hideLine then
                if kind == "none" and (item.beans or 0) > 0 then
                    setText(lineW, "+" .. tostring(item.beans))
                else
                    setText(lineW, SignIn.Text(item.reward, lang) or "")
                end
            end
            -- icon_X：有外观显示外观图；无外观显示豆子图
            if item.imageKey then
                setImg(iconW, item.imageKey)
            else
                setImg(iconW, SignIn.BeanImageKey)
            end
            -- 按钮三态：1=已领取 2=领取 3=未解锁
            local st = self:_buttonState(day)
            local stImg = (st == 1) and BTN_IMG_CLAIMED or ((st == 2) and BTN_IMG_CANCLAIM or BTN_IMG_UNREACHED)
            local stTxt = (st == 1) and tr("claimed", lang) or ((st == 2) and tr("canClaim", lang) or tr("unreached", lang))
            setBtnText(btnW, stTxt)
            setBtnImg(btnW, stImg)
            print("[Qiandao][DIAG] 天=" .. tostring(day) .. " kind=" .. tostring(kind) ..
                  " beans=" .. tostring(item.beans) .. " line=" .. tostring(not hideLine) .. " state=" .. tostring(st))
        end
    end
end

-- 领取：[Eco] 只发服务端 RPC，不本地加豆；服务端回传 P10_EcoUpdate 更新进度。
function QiandaoPanelClient:Claim(day)
    local item = (SignIn.Days or {})[day]
    if not item or self:_buttonState(day) ~= 2 then return end
    self.pendingDay = day
    self:RefreshContent()
    print("[Qiandao] 请求领取第" .. tostring(day) .. "天（服务端权威）")
    if self.deps.onClaim then self.deps.onClaim(day) end
end

function QiandaoPanelClient:RefreshLang()
    if not self.canvas then return end
    self:RefreshContent()
end

function QiandaoPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    print("[Qiandao][DIAG] _showAll canvas=" .. tostring(canvas))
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

    local names = { ROOT, "bg", "bground", "back", "tip", "btn_close", "title", "title_name" }
    for i = 0, DAYS - 1 do
        names[#names + 1] = "group_" .. i
        names[#names + 1] = "icon_" .. i
        names[#names + 1] = "day_name_" .. i
        names[#names + 1] = "line_" .. i
        names[#names + 1] = "zbpanel_btn_select_" .. i
    end
    local found, missing = 0, 0
    for _, nm in ipairs(names) do
        local w = self:_widget(nm)
        if w then
            self.widgets[nm] = w
            found = found + 1
        else
            missing = missing + 1
            print("[Qiandao][DIAG] 控件未找到 name=" .. nm)
        end
    end
    print("[Qiandao][DIAG] 控件缓存 found=" .. tostring(found) .. " missing=" .. tostring(missing))
    self:RefreshContent()
end

function QiandaoPanelClient:_bindButton(name, fn)
    if self._bound[name] then return end
    local w = self.widgets[name]
    if not w then
        print("[Qiandao][DIAG] 绑定失败：控件未找到 name=" .. tostring(name))
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[Qiandao][DIAG] 绑定失败：UUID 非数字 name=" .. tostring(name))
        return
    end
    local handler = function(_self, _ps)
        print("[Qiandao][DIAG] 按钮点击触发 name=" .. tostring(name) .. " id=" .. tostring(n))
        fn()
    end
    local okB, errB = pcall(function() self.host:AddVPEvent(EV_CLICK, handler, self, n) end)
    print("[Qiandao][DIAG] 绑定 name=" .. tostring(name) .. " ok=" .. tostring(okB) .. " err=" .. tostring(errB))
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
end

function QiandaoPanelClient:_build()
    self:_bindButton("btn_close", function()
        self:Close()
        if self.deps.onClose then self.deps.onClose() end
    end)
    -- 7 个天数卡片按钮：本期只展示，点击打日志（后续接领取时在此扩展）
    for i = 0, DAYS - 1 do
        local day = i + 1
        self:_bindButton("zbpanel_btn_select_" .. i, function()
            local st = self:_buttonState(day)
            print("[Qiandao][DIAG] 点击天=" .. tostring(day) .. " state=" .. tostring(st))
            if st ~= 2 then return end   -- 只有「领取」状态有效
            self:Claim(day)
        end)
    end
end

function QiandaoPanelClient:Open()
    self.visible = true
    print("[Qiandao][DIAG] Open canvas=" .. tostring(self.canvas ~= nil))
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then return end
    local key = (Config.SignInUI or {}).PanelClientKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        print("[Qiandao] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[Qiandao][DIAG] 加载回调 canvas=" .. tostring(canvas))
            if not canvas then
                print("[Qiandao] 动态加载返回 nil")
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
                if self.visible then self:RefreshContent() end
            end)
        end)
    end)
    print("[Qiandao][DIAG] ClientLoadUMGResAsync ok=" .. tostring(ok) .. " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

function QiandaoPanelClient:Close()
    self.visible = false
    setVisible(self.canvas, false)
end

function QiandaoPanelClient:Destroy()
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

return QiandaoPanelClient
