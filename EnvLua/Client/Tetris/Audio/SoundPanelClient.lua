-- SoundPanelClient：客户端动态声音设置面板（资源 UMG 方式）。
-- 点击声音入口时由客户端本地加载 UMG 资源，用控件对象方法填文本/开交互/显隐，按 UUID 绑定按钮点击。
-- 资源层级：audiopanel > bg / panel > audio_btn_close / line_0(背景音乐) / line_1(音效)
--   line_N: icon / audio_line_name_N / audio_line_btn_N_0(减) / audio_line_value_N / audio_line_btn_N_1(加)
--
-- 权威 API（逐项核对 Core）：
--   Core/SubManager/WoWUIMgr.lua:12-17  ClientLoadUMGResAsync(AssetRef, function(Widget)) @ClientOnly
--   Core/SubManager/WoWUIMgr.lua:39-42  RemoveUMGRes(Widget) @Both
--   Core/WoWClientUserWidget.lua        GetWidgetFromName / GetAllWidgets / GetRootWidget / SetVisible / SetZOrder @ClientOnly
--   Core/WoWClientWidget.lua:18         GetInstanceUUID()->number|nil（CustomUIClicked @listen 用）
--   Core/WoWClientCustomUIWidget.lua    SetVisible / SetInteraction / SetOpacity @ClientOnly（对象方法）
--   Core/LuaHint/WoWClientCustomUIText.lua:18   SetTextContent(Text) @ClientOnly
--   Core/LuaHint/WoWClientCustomUIButton.lua:23 SetButtonText(Text) @ClientOnly
--   Core/Define/RcEventIdDefine.lua:572-575 CustomUIClicked=120000 @listen InstanceID number
--
-- 关键做法：文本/显隐/交互全部走 widget 对象方法（不需要 UUID），只有 AddVPEvent 第4参按 UUID 过滤。
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local SoundPanelClient = {}
SoundPanelClient.__index = SoundPanelClient

local EV_CLICK = 120000

-- 面板资源内控件名（与 UI Editor 层级一致）
local CLOSE_BTN = "audio_btn_close"
local ROWS = {
    { label = "背景音乐", name = "audio_line_name_0", down = "audio_line_btn_0_0",
      value = "audio_line_value_0", up = "audio_line_btn_0_1", kind = "bgm" },
    { label = "音效",     name = "audio_line_name_1", down = "audio_line_btn_1_0",
      value = "audio_line_value_1", up = "audio_line_btn_1_1", kind = "sfx" },
}

local function pct(v)
    return tostring(math.floor((tonumber(v) or 0) * 100 + 0.5)) .. "%"
end

-- 多语言文本复用 Config.LangUI.Contents 既有条目（背景音乐/音效）
local function rowText(label, lang)
    for _, item in ipairs((Config.LangUI or {}).Contents or {}) do
        if item.texts and item.texts[1] == label then
            return item.texts[lang] or item.texts[1]
        end
    end
    return label
end

function SoundPanelClient:new(host, deps)
    local o = setmetatable({}, self)
    o.host = host
    o.deps = deps or {}
    o.canvas = nil
    o.loading = false
    o.widgets = {}
    o.visible = false
    return o
end

-- 按资源内控件名取子控件
function SoundPanelClient:_widget(name)
    local ok, w = pcall(function()
        if not self.canvas then return nil end
        return self.canvas:GetWidgetFromName(name)
    end)
    if not ok or not w then return nil end
    return w
end

-- 给文本控件写内容：不同 wrapper 暴露的方法不同，全部 pcall 静默尝试
function SoundPanelClient:_setText(name, text)
    local w = self.widgets[name]
    if not w then return end
    pcall(function() w:SetTextContent(text) end)
    pcall(function() w:SetButtonText(text) end)
    pcall(function() w:SetText(text) end)
end

-- 显隐单个控件：优先对象方法（无需 UUID），CustomUIAPI 按 UUID 双写作为兜底
local function setVisible(w, visible)
    if not w then return end
    pcall(function() w:SetVisible(visible) end)
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    if okU and uuid then
        pcall(function() CustomUIAPI.SetWidgetVisible(nil, uuid, visible) end)
        pcall(function() CustomUIAPI.SetWidgetVisible(nil, tostring(uuid), visible) end)
    end
end

-- 显示整个面板：canvas → root → 具名容器 → 全部子控件；并开交互、恢复不透明度、提层级
function SoundPanelClient:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Panel")

    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    for _, nm in ipairs({ "audiopanel", "bg", "panel", "line_0", "line_1" }) do
        local ok, w = pcall(function() return canvas:GetWidgetFromName(nm) end)
        if ok and w then setVisible(w, true) end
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

    -- 缓存按钮/文本控件 + 开交互 + 恢复不透明度
    for _, name in ipairs({ CLOSE_BTN, ROWS[1].name, ROWS[1].value, ROWS[1].down, ROWS[1].up,
                           ROWS[2].name, ROWS[2].value, ROWS[2].down, ROWS[2].up }) do
        local w = self:_widget(name)
        if w then
            self.widgets[name] = w
            pcall(function() w:SetInteraction(true) end)
            pcall(function() w:SetOpacity(1.0) end)
        end
    end
    self:Refresh()
end

-- 官方标准按钮绑定：uuid 必须是 number（string 会静默不匹配）
function SoundPanelClient:_bindButton(name, fn)
    local w = self.widgets[name]
    if not w then return end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then return end
    self.host:AddVPEvent(EV_CLICK, function(_self, _ps)
        fn()
        self:Refresh()
    end, self, n)
end

-- 首次加载完成后：缓存控件 + 绑定 5 个按钮
function SoundPanelClient:_build()
    self:_bindButton(CLOSE_BTN, function() self:Close() end)
    for _, row in ipairs(ROWS) do
        local kind = row.kind
        self:_bindButton(row.down, function()
            if self.deps.adjustVolume then self.deps.adjustVolume(kind, -1) end
        end)
        self:_bindButton(row.up, function()
            if self.deps.adjustVolume then self.deps.adjustVolume(kind, 1) end
        end)
    end
end

-- 刷新两行文本：名字（当前语言）+ 音量百分比
function SoundPanelClient:Refresh()
    if not self.canvas then return end
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    local vols = (self.deps.getVolumes and self.deps.getVolumes()) or {}
    self:_setText(ROWS[1].name, rowText(ROWS[1].label, lang))
    self:_setText(ROWS[1].value, pct(vols[ROWS[1].kind]))
    self:_setText(ROWS[2].name, rowText(ROWS[2].label, lang))
    self:_setText(ROWS[2].value, pct(vols[ROWS[2].kind]))
end

function SoundPanelClient:RefreshLang()
    self:Refresh()
end

-- 点击入口：懒加载 canvas（首次）→ 显示 → 绑定 → 刷新；资源未注册时回退旧预置面板
function SoundPanelClient:Open()
    self.visible = true
    if self.canvas then
        self:_showAll()
        return
    end
    if self.loading then return end
    local key = (Config.SoundSettings or {}).ClientPanelKey
    local ref = nil
    if type(key) == "string" and key ~= "" and type(AssetRef) == "table" then ref = AssetRef[key] end
    if not ref then
        if self.deps.fallbackOpen then self.deps.fallbackOpen() end
        return
    end
    self.loading = true
    local ok = pcall(function()
        return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
            self.loading = false
            if not canvas then return end
            self.canvas = canvas
            self:_showAll()   -- 显示 + 提层级 + 缓存控件 + 开交互 + 填文本
            self:_build()     -- 绑定按钮点击
            if self.deps.onOpen then self.deps.onOpen() end
            -- 引擎加载后可能异步重置可见性：0.3s 后补写一次
            self.host:AddTimerOnce(0.3, function()
                if self.canvas and self.visible then self:_showAll() end
            end)
        end)
    end)
    if not ok then self.loading = false end
end

-- 关闭：隐藏 canvas（不销毁，便于再次打开复用）+ 恢复 screen + 写存档
function SoundPanelClient:Close()
    self.visible = false
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
    if self.deps.onClose then self.deps.onClose() end
end

function SoundPanelClient:Destroy()
    if self.canvas then
        pcall(function() WoWUIMgr:RemoveUMGRes(self.canvas) end)
        self.canvas = nil
    end
    self.widgets = {}
    self.visible = false
end

return SoundPanelClient
