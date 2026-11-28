-- UnlockConfirmPanel：解锁二次确认弹窗（客户端动态 UMG 加载），参考 SoundPanelClient 实现。
-- 资源：AssetRef["52_UMGCanvasPreset_23643899441466942"]
-- 结构：
--   querenjiesuopanel > bg / title>title / icon_bg>icon_0,yes,no,tip / value_bg>dou,value
-- 语义（用户 2026-11-28 对齐）：
--   - icon_0 = 待解锁皮肤图
--   - tip    = "消耗{price}解锁该皮肤"（三语）
--   - value  = 豆子余额（deps.getBeans 提供；GameItemAPI.GetCoinNum 是 ServerOnly，客户端不能直接读）
--   - yes/no = 确认/取消按钮，需 SetButtonText 设文字（三语）+ 状态图
--   - title  = 面板标题（三语）
-- 按钮：yes → deps.onConfirm(skinItem)，no → Close()
-- 按钮图：yes 可点=181443794414531 / no 默认=181441562535338 / 失活=181442282005140
-- 层级：UILayers "Modal"（250，在装扮面板 200 之上、loading 300 之下）
-- 权威 API：
--   WoWUIMgr:ClientLoadUMGResAsync / RemoveUMGRes（Core/SubManager/WoWUIMgr.lua）
--   WoWClientUserWidget:GetWidgetFromName / GetRootWidget / GetAllWidgets / SetVisible / SetZOrder
--   WoWClientCustomUIWidget:SetVisible / SetOpacity / SetInteraction
--   WoWClientCustomUIButton:SetButtonText / SetButtonNormalImage / SetButtonPressedImage
--   WoWClientCustomUIText:SetTextContent
--   CustomUIClicked=120000 @listen InstanceID number（Core/Define/RcEventIdDefine.lua）
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")

local UnlockConfirmPanel = {}
UnlockConfirmPanel.__index = UnlockConfirmPanel

local EV_CLICK = 120000
local ROOT = "querenjiesuopanel"
local CONTAINERS = { "querenjiesuopanel", "icon_bg", "value_bg", "title" }
local YES_BTN = "yes"
local NO_BTN = "no"
local ICON = "icon_0"
local TIP_TEXT = "tip"
local VALUE_TEXT = "value"
local TITLE_TEXT = "title"
-- 按钮状态图（与装扮面板同一组资源）
local IMG_YES_ON  = "23_ImagePreset_181443794414531"  -- yes 默认（可确认）
local IMG_NO_ON   = "23_ImagePreset_181441562535338"  -- no 默认（可取消）
local IMG_DISABLED = "23_ImagePreset_181442282005140" -- 失活（余额不足的 yes）

local I18N = {
    title   = { "确认解锁", "Confirm Unlock", "تأكيد الفتح" },
    tip     = { "消耗%d解锁该皮肤", "Unlock this skin for %d", "افتح هذه البشرة مقابل %d" },
    yes     = { "确认", "Confirm", "تأكيد" },
    no      = { "取消", "Cancel", "إلغاء" },
}

local function tr(tbl, lang)
    return (type(tbl) == "table" and tbl[lang]) or (type(tbl) == "table" and tbl[1]) or tostring(tbl or "")
end

function UnlockConfirmPanel:HasDynamicPanel()
    local key = (Config.UnlockConfirm or {}).ClientPanelKey
    return type(key) == "string" and key ~= "" and type(AssetRef) == "table" and AssetRef[key] ~= nil
end

function UnlockConfirmPanel:new(host, deps)
    local o = setmetatable({}, self)
    o.host, o.deps = host, deps or {}
    o.canvas, o.loading, o.visible = nil, false, false
    o.widgets = {}
    o.item = nil
    o._bound = {}      -- 已成功绑定的按钮名（防止 Open 重复注册导致一次点击多次扣豆）
    o._handlers = {}   -- 回调引用，Destroy 时 RemoveVPEvent
    return o
end

function UnlockConfirmPanel:_widget(name)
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

-- 动态 UMG 按钮换图：只取 AssetRef 句柄，normal/pressed 各写一次（禁止混写整数 ID 或其它 API）
local function setBtnImg(w, imgKey)
    if not w then return end
    local ref = (type(AssetRef) == "table") and AssetRef[imgKey] or nil
    if not ref then return end
    pcall(function() w:SetButtonNormalImage(ref) end)
    pcall(function() w:SetButtonPressedImage(ref) end)
end

-- canvas → root → 具名容器 → 全部子控件逐层显示（动态 UMG 子控件默认隐藏）
function UnlockConfirmPanel:_showAll()
    local canvas = self.canvas
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    UILayers.Apply(canvas, "Modal")
    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then setVisible(root, true) end
    for _, nm in ipairs(CONTAINERS) do
        local w = self:_widget(nm)
        if w then setVisible(w, true) end
    end
    local okAll, all = pcall(function() return canvas:GetAllWidgets() end)
    if okAll and all then
        local okN, n = pcall(function()
            return (type(all.Num) == "function") and all:Num() or #all
        end)
        if okN then
            for i = 0, (tonumber(n) or 0) - 1 do
                local okC, wgt = pcall(function()
                    return (type(all.Get) == "function") and all:Get(i) or all[i + 1]
                end)
                if okC and wgt then setVisible(wgt, true) end
            end
        end
    end
    local names = { ICON, YES_BTN, NO_BTN, TIP_TEXT, VALUE_TEXT, TITLE_TEXT }
    for _, name in ipairs(names) do
        local w = self:_widget(name)
        if w then
            self.widgets[name] = w
            if name == YES_BTN or name == NO_BTN then pcall(function() w:SetInteraction(true) end) end
            pcall(function() w:SetOpacity(1.0) end)
        else
            print("[UnlockConfirm][DIAG] 控件未找到 name=" .. name)
        end
    end
    -- [DIAG] 一次性打印新资源全部控件名与 UUID，确认 yes/no 的真实名字与 InstanceID
    if not self._diagDumped then
        self._diagDumped = true
        local okA, allA = pcall(function() return canvas:GetAllWidgets() end)
        if okA and allA then
            local okN, nA = pcall(function()
                return (type(allA.Num) == "function") and allA:Num() or #allA
            end)
            if okN then
                for i = 0, (tonumber(nA) or 0) - 1 do
                    local okC, wgt = pcall(function()
                        return (type(allA.Get) == "function") and allA:Get(i) or allA[i + 1]
                    end)
                    if okC and wgt then
                        local okNm, nm = pcall(function()
                            local pxy = wgt:GetProxy()
                            return pxy and pxy:GetName() or nil
                        end)
                        local okU, uu = pcall(function() return wgt:GetInstanceUUID() end)
                        print("[UnlockConfirm][DIAG] widget[" .. i .. "] name=" .. tostring(okNm and nm) ..
                              " uuid=" .. tostring(okU and uu) .. " uuidType=" .. type(okU and uu))
                    end
                end
            end
        end
    end
    self:Refresh()
end

-- 按当前语言 + 选中皮肤刷新全部文本与图标
function UnlockConfirmPanel:Refresh()
    local lang = (self.deps.getLang and self.deps.getLang()) or 2
    if lang < 1 or lang > 3 then lang = 2 end
    local item = self.item or {}
    local price = tonumber(item.price) or 0

    -- 标题
    local titleW = self.widgets[TITLE_TEXT]
    if titleW then pcall(function() titleW:SetTextContent(tr(I18N.title, lang)) end) end
    -- 提示：消耗 XX 解锁该皮肤
    local tipW = self.widgets[TIP_TEXT]
    if tipW then
        local ok, txt = pcall(string.format, tr(I18N.tip, lang), price)
        pcall(function() tipW:SetTextContent(ok and txt or tr(I18N.tip, lang)) end)
    end
    -- 豆子余额（deps.getBeans；无数据源时 0）
    local beans = (self.deps.getBeans and self.deps.getBeans()) or 0
    local valueW = self.widgets[VALUE_TEXT]
    if valueW then
        pcall(function() valueW:SetTextContent(tostring(beans)) end)
    end
    -- 皮肤图标（item 的 dressImageKey/boardImageKey/imageKey，与 DressPanel:imageKeyOf 同规则）
    local iconW = self.widgets[ICON]
    local imgKey = item.dressImageKey or item.boardImageKey or item.imageKey
    if iconW and imgKey and type(AssetRef) == "table" and AssetRef[imgKey] then
        pcall(function() iconW:SetImageContent(AssetRef[imgKey]) end)
    elseif iconW then
        pcall(function() iconW:SetImageContent(nil) end)
    end
    -- yes/no 按钮文字（按钮必须用 SetButtonText）
    local yesW, noW = self.widgets[YES_BTN], self.widgets[NO_BTN]
    if yesW then pcall(function() yesW:SetButtonText(tr(I18N.yes, lang)) end) end
    if noW then pcall(function() noW:SetButtonText(tr(I18N.no, lang)) end) end
    -- 余额充足：yes/no 用默认图；不足：yes 换失活图且不可点（不再用透明度表示）
    self.enough = (beans >= price)
    if yesW then
        setBtnImg(yesW, self.enough and IMG_YES_ON or IMG_DISABLED)
        pcall(function() yesW:SetInteraction(self.enough) end)
    end
    if noW then
        setBtnImg(noW, IMG_NO_ON)
        pcall(function() noW:SetInteraction(true) end)
    end
end

function UnlockConfirmPanel:RefreshLang()
    self:Refresh()
end

function UnlockConfirmPanel:_bindButton(name, fn)
    if self._bound[name] then return end   -- 已绑定过：Open 重入不再注册，避免一次点击多次扣豆
    local w = self.widgets[name]
    if not w then
        print("[UnlockConfirm][DIAG] 绑定跳过：控件未找到 " .. name)
        return
    end
    local okU, uuid = pcall(function() return w:GetInstanceUUID() end)
    local n = okU and tonumber(uuid) or nil
    if not n then
        print("[UnlockConfirm][DIAG] 绑定跳过：UUID 非数字 " .. name .. " uuid=" .. tostring(uuid))
        return
    end
    local handler = function(_self, _ps)
        print("[UnlockConfirm][DIAG] 点击回调触发 btn=" .. name)
        fn()
    end
    local okB = pcall(function()
        self.host:AddVPEvent(EV_CLICK, handler, self, n)
    end)
    if okB then
        self._bound[name] = true
        self._handlers[name] = handler
    end
    print("[UnlockConfirm][DIAG] 绑定 " .. name .. " uuid=" .. tostring(n) .. " ok=" .. tostring(okB))
end

function UnlockConfirmPanel:_build()
    self:_bindButton(YES_BTN, function()
        if self.enough == false then
            print("[UnlockConfirm] 豆子余额不足，无法解锁")
            return
        end
        local item = self.item
        self:Close()
        if self.deps.onConfirm then self.deps.onConfirm(item) end
    end)
    self:_bindButton(NO_BTN, function() self:Close() end)
end

-- 打开确认弹窗；item = 待解锁皮肤条目（SkinConfig item）
function UnlockConfirmPanel:Open(item)
    self.item = item or {}
    self.visible = true
    if self.canvas then
        self:_showAll()
        self:_build()
        return
    end
    if self.loading then return end
    local key = (Config.UnlockConfirm or {}).ClientPanelKey
    local ref = (type(key) == "string" and key ~= "" and type(AssetRef) == "table") and AssetRef[key] or nil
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
            if self.host then
                self.host:AddTimerOnce(0.3, function()
                    if self.canvas and self.visible then self:Refresh() end
                end)
            end
        end)
    end)
    if not ok then self.loading = false end
end

function UnlockConfirmPanel:Close()
    self.visible = false
    if self.canvas then pcall(function() self.canvas:SetVisible(false) end) end
end

function UnlockConfirmPanel:Destroy()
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

return UnlockConfirmPanel
