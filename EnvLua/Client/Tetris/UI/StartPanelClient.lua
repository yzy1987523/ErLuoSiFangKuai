-- StartPanelClient：客户端动态开始界面（资源 UMG 方式），参考 SoundPanelClient 实现。
-- 2026-11-29 换资源：Config.StartScreen.PanelClientKey = 51_UMGPreset_CustomAsset（资源中心 UMG，
-- 首次使用会下载），与其它新面板（押注/签到/结算/成长）同走 PanelClientKey + ClientLoadUMGResAsync
-- 加载路径，不再用 52_UMGCanvasPreset 的旧路径。
-- 关闭 HelpUI 准备界面 / 结算退出后由客户端本地加载 start UMG，
-- 绑定 8 个入口按钮；点「开始游戏」时隐藏，回开始界面时重新显示。
-- 资源层级（控件名来自结构图）：
--   start > Background / 图层1 / startpanel_title
--         > startpanel_startbtn / startbtn_0 / startbtn_1 / startbtn_2 / startbtn_3
--         > startbtn_zb / startbtn_qd / startbtn_cj / addicon
--         > dou Group > dou / dou_value
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientWidget.lua:18         GetInstanceUUID()->number|nil（CustomUIClicked @listen 用）
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity @ClientOnly
--   Core/LuaHint/WoWClientCustomUIText.lua:18  SetTextContent(Text) @ClientOnly
--   Core/Define/RcEventIdDefine.lua     CustomUIClicked=120000 @listen InstanceID number
--
-- 入口映射（按用户确认）：
--   startbtn_0=排行榜  startbtn_1=多语言  startbtn_2=详细帮助  startbtn_3=声音
--   startbtn_zb=装扮   startbtn_qd=签到    startbtn_cj=成就（待加）
-- 未实现的签到/成就只打日志占位，不阻断界面。
-- [StartUI] 新增：qd_bz/zb_bz（签到/装扮红点，默认显示+呼吸灯，点击对应按钮后本次登录永久隐藏）；
--                tip_text（对手点开始时显示「对方正在等待开始」，默认隐藏）。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local StartPanelClient = {}
StartPanelClient.__index = StartPanelClient

local EV_CLICK = 120000
local ROOT = "start"
local CONTAINERS = { "start", "dou Group" }
local BEANS_TEXT = "dou_value"
local TIP_TEXT = "tip_text"
-- 红点控件 → 对应入口按钮：点按钮即永久隐藏（本次登录内）
local BADGES = {
    qd_bz = "startbtn_qd",
    zb_bz = "startbtn_zb",
}
-- 模块级标志：客户端 VM 生命周期内持久，重登录重载模块后复位（符合「本次登录永久不再显示」）
local badgeDismissed = { qd_bz = false, zb_bz = false }
-- 呼吸灯参数与技能就绪图一致：1.8s 周期、0.35~1.0 透明度、0.1s 步进
local BADGE_PERIOD = 1.8
local BADGE_STEP = 0.1
local BADGE_MIN = 0.35
local BADGE_MAX = 1.0
local BTNS = {
    { name = "startpanel_startbtn", key = "onStart" },
    { name = "startbtn_0", key = "onRank" },
    { name = "startbtn_1", key = "onLang" },
    { name = "startbtn_2", key = "onHelp" },
    { name = "startbtn_3", key = "onSound" },
    { name = "startbtn_zb", key = "onSkin" },
    { name = "startbtn_qd", key = "onSign" },
    { name = "startbtn_cj", key = "onAchieve" },
    { name = "addicon", key = "onBuyBeans" },
}

-- 资源 key：新路径读 PanelClientKey（51_UMGPreset_CustomAsset），
-- 兼容旧配置 ClientPanelKey（52_UMGCanvasPreset），避免同步不及时导致 nil。
local function panelKey()
    local cfg = Config.StartScreen or {}
    local key = cfg.PanelClientKey
    if type(key) ~= "string" or key == "" then key = cfg.ClientPanelKey end
    return key
end

-- 动态面板是否可用：配置 key 存在且 AssetRef 已注册（未注册时上层走旧预置面板）
function StartPanelClient:HasDynamicPanel()
    local key = panelKey()
    return type(key) == "string" and key ~= ""
        and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function StartPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.widgets = {}
    o.beansText = nil
    o.visible = false
    o.badgeBreath = {}   -- name -> { gen, timer }，每个红点独立呼吸链
    o.waitingTip = false -- tip_text 目标显隐（跨 _showAll 重入保持一致）
    return o
end

function StartPanelClient:_widget(name)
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

local function setOpacity(w, v)
    if not w then return end
    pcall(function() w:SetOpacity(v) end)
end

-- 停掉某个红点的呼吸链：递增 gen 让在途递归回调拒绝续期
function StartPanelClient:_stopBadgeBreath(name)
    local st = self.badgeBreath and self.badgeBreath[name]
    if not st then return end
    st.gen = (st.gen or 0) + 1
    if st.timer then
        pcall(function() self.host:RemoveTimer(st.timer) end)
        st.timer = nil
    end
end

-- 启动呼吸灯：从最亮起，先渐暗再渐亮，与 ClientUI 技能就绪图同参数
function StartPanelClient:_startBadgeBreath(name)
    if badgeDismissed[name] or not self.visible then return end
    local w = self.widgets[name] or self:_widget(name)
    if not w then return end
    self:_stopBadgeBreath(name)
    local st = { gen = 0, timer = nil }
    self.badgeBreath[name] = st
    local gen = st.gen
    local mid = (BADGE_MAX + BADGE_MIN) * 0.5
    local amp = (BADGE_MAX - BADGE_MIN) * 0.5
    local stepRad = (BADGE_STEP / BADGE_PERIOD) * math.pi * 2
    local phase = math.pi * 0.5
    local function tick()
        if badgeDismissed[name] or not self.visible or self.badgeBreath[name] ~= st or st.gen ~= gen then
            st.timer = nil
            return
        end
        phase = phase + stepRad
        setOpacity(w, mid + amp * math.sin(phase))
        st.timer = self.host:AddTimerOnce(BADGE_STEP, tick)
    end
    st.timer = self.host:AddTimerOnce(BADGE_STEP, tick)
end

-- 按当前标志刷新单个红点（_showAll 每次重入都调用，覆盖引擎异步重置）
function StartPanelClient:_applyBadge(name)
    local w = self.widgets[name] or self:_widget(name)
    if badgeDismissed[name] then
        self:_stopBadgeBreath(name)
        setOpacity(w, 1.0)
        setVisible(w, false)
    else
        setVisible(w, true)
        self:_startBadgeBreath(name)
    end
end

-- 点击签到/装扮按钮：本次登录永久隐藏对应红点
function StartPanelClient:DismissBadge(name)
    if not BADGES[name] or badgeDismissed[name] then return end
    badgeDismissed[name] = true
    self:_stopBadgeBreath(name)
    local w = self.widgets[name] or self:_widget(name)
    setOpacity(w, 1.0)
    setVisible(w, false)
    print("[StartUI][Badge] 点击后永久隐藏 name=" .. name)
end

function StartPanelClient:_tipText()
    local arr = (Config.StartScreen or {}).WaitingText or {}
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    return arr[lang] or arr[2]
end

-- 对手点开始 → 我方显示提示；false 隐藏。canvas 未加载时先存标志，Show 后应用。
function StartPanelClient:SetWaitingTip(show)
    self.waitingTip = show and true or false
    local w = self.widgets[TIP_TEXT] or self:_widget(TIP_TEXT)
    if not w then return end
    if self.waitingTip then
        local text = self:_tipText()
        if type(text) == "string" then pcall(function() w:SetTextContent(text) end) end
        setVisible(w, true)
    else
        setVisible(w, false)
    end
    print("[StartUI][Tip] show=" .. tostring(self.waitingTip))
end

-- 显示面板：canvas → root → 具名容器 → 全部子控件；缓存按钮 + 开交互 + 恢复不透明度 + 提层级
function StartPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Start")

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

    for _, b in ipairs(BTNS) do
        local w = self:_widget(b.name)
        if w then
            self.widgets[b.name] = w
            pcall(function() w:SetInteraction(true) end)
            pcall(function() w:SetOpacity(1.0) end)
        end
    end
    self.beansText = self:_widget(BEANS_TEXT)
    local langMap = (Config.StartScreen or {}).LangImages or {}
    for name in pairs(langMap) do
        if not self.widgets[name] then
            local w = self:_widget(name)
            if w then self.widgets[name] = w end
        end
    end
    -- [StartUI] GetAllWidgets 刚把全部控件设为可见，这里覆盖红点与提示的目标状态
    for name in pairs(BADGES) do
        self.widgets[name] = self.widgets[name] or self:_widget(name)
        self:_applyBadge(name)
    end
    self.widgets[TIP_TEXT] = self.widgets[TIP_TEXT] or self:_widget(TIP_TEXT)
    self:SetWaitingTip(self.waitingTip)
    self:RefreshLang()
end

-- 豆子数量文本（有 deps.getBeans 才写，避免覆盖 UMG 预置）
function StartPanelClient:Refresh()
    if not self.beansText or not self.deps.getBeans then return end
    local v = self.deps.getBeans() or 0
    pcall(function() self.beansText:SetTextContent(tostring(v)) end)
end

-- 三语按钮图：照搬 DressPanel:setBtnImg 已验证写法——取 AssetRef[key] 句柄调对象方法。
-- 不要额外写 ImagePreset 整数 ID 或 CustomUIAPI，否则会覆盖已设好的正确图片。
-- 常态图 + 按下态图都换（引擎只暴露这两个状态接口）。
function StartPanelClient:RefreshLang()
    self:Refresh()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    local map = (Config.StartScreen or {}).LangImages or {}
    for name, keys in pairs(map) do
        local key = keys[lang]
        if type(key) == "string" then
            local ref = (type(AssetRef) == "table") and AssetRef[key] or nil
            local w = self.widgets[name] or self:_widget(name)
            if w and ref then
                pcall(function() w:SetButtonNormalImage(ref) end)
                pcall(function() w:SetButtonPressedImage(ref) end)
            end
            print("[StartPanel][Lang] name=" .. tostring(name) .. " lang=" .. tostring(lang) ..
                " key=" .. key .. " ref=" .. tostring(ref ~= nil) .. " widget=" .. tostring(w ~= nil))
        end
    end
    -- 按钮说明文本三语（排行榜/语言/帮助/声音/装扮/签到/成就）
    local labelMap = (Config.StartScreen or {}).LabelTexts or {}
    for name, arr in pairs(labelMap) do
        local text = type(arr) == "table" and arr[lang] or nil
        if type(text) == "string" then
            local w = self.widgets[name] or self:_widget(name)
            if w then
                pcall(function() w:SetTextContent(text) end)
                print("[StartPanel][Label] name=" .. name .. " lang=" .. lang .. " text=" .. text)
            else
                print("[StartPanel][Label] 控件未找到 name=" .. name)
            end
        end
    end
    -- [StartUI] 语言切换时同步刷新等待提示
    if self.waitingTip then
        local w = self.widgets[TIP_TEXT] or self:_widget(TIP_TEXT)
        if w then
            local text = self:_tipText()
            if type(text) == "string" then pcall(function() w:SetTextContent(text) end) end
        end
    end
end

-- 官方标准按钮绑定：uuid 必须 number（string 会静默不匹配）
function StartPanelClient:_bindButton(name, fn)
    local w = self.widgets[name]
    if not w then
        print("[StartPanel][DIAG] 绑定跳过：控件未找到 name=" .. name)
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[StartPanel][DIAG] 绑定跳过：UUID 非数字 name=" .. name .. " uuid=" .. tostring(uuid))
        return
    end
    local okB = pcall(function()
        self.host:AddVPEvent(EV_CLICK, function(_self, _ps)
            print("[StartPanel][DIAG] 按钮点击触发 name=" .. name .. " uuid=" .. tostring(n))
            fn()
        end, self, n)
    end)
    print("[StartPanel][DIAG] 绑定 name=" .. name .. " uuid=" .. tostring(n) .. " ok=" .. tostring(okB))
end

function StartPanelClient:_build()
    for _, b in ipairs(BTNS) do
        self:_bindButton(b.name, function()
            print("[StartPanel][DIAG] 入口回调 name=" .. b.name .. " key=" .. b.key)
            -- [StartUI] 点签到/装扮入口即永久隐藏对应红点（本次登录），不依赖面板是否打开成功
            if b.key == "onSign" then self:DismissBadge("qd_bz") end
            if b.key == "onSkin" then self:DismissBadge("zb_bz") end
            local fn = self.deps[b.key]
            if fn then
                fn()
            else
                print("[StartPanel] 入口尚未接入: " .. b.name)
            end
        end)
    end
end

-- 显示开始界面：懒加载 canvas（首次）→ 显示 → 绑定；资源未注册时回退旧预置面板
-- 加载路径与其它新面板一致：PanelClientKey → AssetRef 句柄 → WoWUIMgr:ClientLoadUMGResAsync。
function StartPanelClient:Show()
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
        print("[StartPanel] 资源未注册 key=" .. tostring(key))
        return
    end
    self.loading = true
    local ok, reqId = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            print("[StartPanel][DIAG] 加载回调 canvas=" .. tostring(canvas) .. " visible=" .. tostring(self.visible))
            if not canvas then
                print("[StartPanel] 动态加载返回 nil")
                return
            end
            -- 异步加载期间可能已点开始进入后续界面 → 不再弹出开始界面
            if not self.visible then
                pcall(function() WoWUIMgr:RemoveUMGRes(canvas) end)
                return
            end
            self.canvas = canvas
            self:_showAll()
            self:_build()
            if self.deps.onOpen then self.deps.onOpen() end
            -- 引擎加载后可能异步重置可见性：0.3s 后补写一次
            self.host:AddTimerOnce(0.3, function()
                if self.canvas and self.visible then self:_showAll() end
            end)
        end)
    end)
    print("[StartPanel][DIAG] Show 发起加载 key=" .. tostring(key) .. " ref=" .. tostring(ref) ..
        " ok=" .. tostring(ok) .. " reqId=" .. tostring(reqId))
    if not ok then self.loading = false end
end

-- 隐藏开始界面：只隐藏不销毁，便于重开复用（资源在 OnDestroy 才移除）
function StartPanelClient:Hide()
    self.visible = false
    for name in pairs(BADGES) do self:_stopBadgeBreath(name) end
    self:SetWaitingTip(false)
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
end

function StartPanelClient:Destroy()
    self.visible = false
    for name in pairs(BADGES) do self:_stopBadgeBreath(name) end
    self.badgeBreath = {}
    self.waitingTip = false
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
    self.beansText = nil
end

return StartPanelClient
