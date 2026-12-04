-- DressPanel：皮肤装扮面板（2026-11-28 迁移为客户端 UMG 动态加载）
-- 入口：开始界面装扮按钮 → TetrisClient:_openSkinPanel() → DressPanel.Open(host, ui)
-- 面板：AssetRef["52_UMGCanvasPreset_23643900957972139"]，
--       WoWUIMgr:ClientLoadUMGResAsync 本地加载 → panelWidget:GetWidgetFromName("zbpanel_*")
-- 写控件：子控件对象方法 SetVisible/SetTextContent/SetImageContent/SetButtonNormalImage/SetButtonPressedImage/SetSize
-- 数据：EnvLua.Client.Tetris.Data.SkinConfig（47 件皮肤）；默认项外按 OwnedItems 判定解锁
-- 层级：UILayers "Panel"（与声音/多语言/排行榜同层）
-- 回退：资源未注册时回退旧场景预置 UI（CreativeInstance[PANEL_KEY] + GetUIObjectByUUID）
local DressPanel = {}

local pcallOk, SkinConfig = pcall(require, "EnvLua.Client.Tetris.Data.SkinConfig")
if not pcallOk or type(SkinConfig) ~= "table" then
    SkinConfig = nil
    print("[Dress] SkinConfig 加载失败: " .. tostring(SkinConfig))
end
local UILayers = require("EnvLua.Client.Tetris.UI.UILayers")
local UnlockConfirmPanel = require("EnvLua.Client.Tetris.UI.UnlockConfirmPanel")
local Config = require("EnvLua.Common.Tetris.TetrisConfig")
local SaveConfig = require("EnvLua.Common.Tetris.TetrisSaveConfig")
local SkinUtil = require("EnvLua.Common.Tetris.SkinUtil")

local PANEL_KEY = "1_CreativeInstance_23643901112070395"   -- 旧场景预置 UI（回退用）
local UMG_KEY = "52_UMGCanvasPreset_23643900957972139"     -- 动态 UMG 资源（主路径）
local IMG_TAB_ON  = "23_ImagePreset_181444827680677"  -- Tab 选中（白）
local IMG_TAB_OFF = "23_ImagePreset_181444381621218"  -- Tab 未选中（灰）
-- zbpanel_btn_unlock 三种状态的按钮图（用户 2026-11-28 确认）
local IMG_EQUIPPED = "23_ImagePreset_181443794414531"  -- 已装备
local IMG_UNLOCKED = "23_ImagePreset_181441562535338"  -- 已解锁（可装备）
local IMG_LOCKED   = "23_ImagePreset_181442282005140"  -- 未解锁
local EV_CLICK = 120000
local PAGE_SIZE = 6
local TYPE_COUNT = 4

local panelWidget = nil   -- 面板真实 widget（动态 canvas 或场景预置）
local useCanvas = false   -- true=动态 UMG canvas，false=旧场景预置 UI
local hostRef = nil
local uiRef = nil
local psRef = nil
local opened = false
local selectedGlobal = 1  -- 当前选中项的「类型内全局索引」（1 基），翻页不清空
local unlockPanel = nil   -- 解锁确认弹窗实例（懒加载）
local optsRef = {}        -- Open 传入的外部回调（如开始界面豆数刷新）
local listeners = {}      -- {cb} 供 Close 时 RemoveVPEvent

-- 子控件名 → CreativeInstance key（GetWidgetFromName 失败时的回退：数字 UUID → GetUIObjectByUUID）
local CK = {
    zbpanel_title_name = "1_CreativeInstance_23643898906478368",
    zbpanel_btn_unlock = "1_CreativeInstance_23643900651930017",
    zbpanel_btn_left = "1_CreativeInstance_23643899421513623",
    zbpanel_btn_right = "1_CreativeInstance_23643901081703507",
    zbpanel_btn_close = "1_CreativeInstance_23643901705200841",
    zbpanel_btn_title_0 = "1_CreativeInstance_23643899176440177",
    zbpanel_btn_title_1 = "1_CreativeInstance_23643899630373677",
    zbpanel_btn_title_2 = "1_CreativeInstance_23643898380398915",
    zbpanel_btn_title_3 = "1_CreativeInstance_23643899928965035",
}
local CK_GROUP = {"1_CreativeInstance_23643902127812457","1_CreativeInstance_23643902160078595","1_CreativeInstance_23643898280797147","1_CreativeInstance_23643901598421050","1_CreativeInstance_23643899098553539","1_CreativeInstance_23643898365305232"}
local CK_ICON = {"1_CreativeInstance_23643901866081142","1_CreativeInstance_23643899667476465","1_CreativeInstance_23643901865567224","1_CreativeInstance_23643902183491311","1_CreativeInstance_23643899615420209","1_CreativeInstance_23643901942877834"}
local CK_LINEA = {"1_CreativeInstance_23643899342953250","1_CreativeInstance_23643900959954353","1_CreativeInstance_23643901956353378","1_CreativeInstance_23643899823472059","1_CreativeInstance_23643900490162089","1_CreativeInstance_23643901424354642"}
local CK_LINEB = {"1_CreativeInstance_23643898643509751","1_CreativeInstance_23643898075956766","1_CreativeInstance_23643900738802786","1_CreativeInstance_23643900337458660","1_CreativeInstance_23643899686708477","1_CreativeInstance_23643901829603942"}
local CK_ICONDOU = {"1_CreativeInstance_23643899581850377","1_CreativeInstance_23643898108924927","1_CreativeInstance_23643900384763371","1_CreativeInstance_23643898337819022","1_CreativeInstance_23643901728269420","1_CreativeInstance_23643900994951146"}
local CK_BTNSEL = {"1_CreativeInstance_23643899710175847","1_CreativeInstance_23643901136231246","1_CreativeInstance_23643901015964197","1_CreativeInstance_23643899985433396","1_CreativeInstance_23643901011458982","1_CreativeInstance_23643900965009964"}
local CK_SELICON = {"1_CreativeInstance_23643898943370889","1_CreativeInstance_23643898896699541","1_CreativeInstance_23643898501202286","1_CreativeInstance_23643900389663295","1_CreativeInstance_23643901198491332","1_CreativeInstance_23643899587306727"}
local function ckOf(name)
    if CK[name] then return CK[name] end
    local i = tonumber(string.match(name, "_([0-5])$"))
    if not i then return nil end
    if name:find("^zbpanel_group_") then return CK_GROUP[i + 1] end
    if name:find("^zbpanel_icon_dou_") then return CK_ICONDOU[i + 1] end
    if name:find("^zbpanel_icon_") then return CK_ICON[i + 1] end
    if name:find("^zbpanel_lineA_") then return CK_LINEA[i + 1] end
    if name:find("^zbpanel_lineB_") then return CK_LINEB[i + 1] end
    if name:find("^zbpanel_btn_select_") then return CK_BTNSEL[i + 1] end
    if name:find("^zbpanel_select_icon_") then return CK_SELICON[i + 1] end
    return nil
end

-- ============ 数据层（SkinConfig） ============
-- 界面名称 + 4 个分类 Tab 文字（三语）
local PANEL_TITLE = { "装扮", "Dress Up", "الملابس" }
local LANGS = {
    { "棋盘", "Board",  "اللوحة" },
    { "方块", "Block",  "المكعب" },
    { "背景", "Background", "الخلفية" },
    { "头像", "Avatar", "الصورة الرمزية" },
}
local I18N = {
    equipped     = { "已装备",    "Equipped",    "مُجهّز" },
    unlocked     = { "已解锁",    "Unlocked",    "مُفتوح" },
    equip        = { "装备",      "Equip",       "ارتدِ" },
    unlock       = { "解锁",      "Unlock",      "افتح" },
    levelUnlock  = { "%d级解锁",  "Unlocks at Lv.%d", "يفتح عند المستوى %d" },
    dayUnlock    = { "第%d天解锁", "Unlocks on Day %d", "يفتح في اليوم %d" },
    achieveUnlock= { "成就解锁",  "Achievement", "إنجاز" },
}
-- Tab 类型 → SkinConfig 类型 key（SkinConfig.TypeItems 用中文键；棋盘对应配套框）
local TYPE_TO_SKIN = { "配套框", "方块皮肤", "2D背景", "头像" }
-- Tab 序号 → 服务端装备 RPC 类型名 / 反向映射（避免协议传中文）
local TAB_TO_SKIN_TYPE = { "frame", "block", "background", "avatar" }
local SKIN_TYPE_BY_ITEM_TYPE = {}
for tab, itemType in ipairs(TYPE_TO_SKIN) do
    SKIN_TYPE_BY_ITEM_TYPE[itemType] = TAB_TO_SKIN_TYPE[tab]
end
local function imageKeyOf(item)
    if not item then return nil end
    if item.dressImageKey and item.dressImageKey ~= "" then return item.dressImageKey end
    if item.boardImageKey and item.boardImageKey ~= "" then return item.boardImageKey end
    if item.imageKey and item.imageKey ~= "" then return item.imageKey end
    return nil
end
-- 头像 Tab：按 SkinConfig.AvatarHeadOrder 的次序展示，未列入的项回退按 id 排序。
local function avatarOrderIndex(item)
    local order = SkinConfig and SkinConfig.AvatarHeadOrder
    if type(order) ~= "table" or not item then return nil end
    for i, id in ipairs(order) do
        if id == (item.id or 0) then return i end
    end
    return nil
end
local function typeList(t)
    if not SkinConfig or not SkinConfig.TypeItems then return {} end
    local map = SkinConfig.TypeItems[TYPE_TO_SKIN[t] or ""]
    if type(map) ~= "table" then return {} end
    local out = {}
    -- 默认项置顶（索引 1 为初始装备，装备状态由 EQUIPPED_BY_TYPE 判定）：
    -- 四类开局各装备一个默认皮肤（id=0），展示图均为装扮界面示意图/已有资源。
    if t == 1 and SkinConfig.BoardImageKeys and SkinConfig.BoardImageKeys[0] then
        out[1] = { id = 0, name = "默认棋盘", type = TYPE_TO_SKIN[t], source = "",
                   imageKey = SkinConfig.BoardImageKeys[0], price = 0, isDefault = true }
    elseif t == 2 and SkinConfig.DefaultBlockSkinDressImageKey then
        out[1] = { id = 0, name = "默认方块", type = TYPE_TO_SKIN[t], source = "",
                   imageKey = SkinConfig.DefaultBlockSkinDressImageKey, price = 0, isDefault = true }
    elseif t == 3 and SkinConfig.DefaultBackgroundDressImageKey then
        out[1] = { id = 0, name = "默认背景", type = TYPE_TO_SKIN[t], source = "",
                   imageKey = SkinConfig.DefaultBackgroundDressImageKey, price = 0, isDefault = true }
    elseif t == 4 and SkinConfig.DefaultAvatarDressImageKey then
        out[1] = { id = 0, name = "默认头像", type = TYPE_TO_SKIN[t], source = "",
                   imageKey = SkinConfig.DefaultAvatarDressImageKey, price = 0, isDefault = true }
    end
    for _, item in pairs(map) do
        -- 没有对应展示图的皮肤不在装扮界面出现（当前：头像 38~40、背景 46）。
        -- 头像 head_0 已由 out[1] 提供，跳过同样指向 head_0 的项，避免默认图重复。
        local key = imageKeyOf(item)
        if key then
            local isAvatarDefaultImage = (t == 4 and SkinConfig.DefaultAvatarDressImageKey and
                key == SkinConfig.DefaultAvatarDressImageKey)
            if not isAvatarDefaultImage then out[#out + 1] = item end
        end
    end
    if out[1] and out[1].isDefault then
        -- 默认项固定在首位；头像 Tab 按 head_N 顺序，其余分类仍按 id 排序
        local defaultItem = out[1]
        local rest = {}
        for i = 2, #out do rest[#rest + 1] = out[i] end
        if t == 4 and type(SkinConfig.AvatarHeadOrder) == "table" then
            table.sort(rest, function(a, b)
                local ia, ib = avatarOrderIndex(a), avatarOrderIndex(b)
                if ia and ib then return ia < ib end
                if ia then return true end
                if ib then return false end
                return (a.id or 0) < (b.id or 0)
            end)
        else
            table.sort(rest, function(a, b) return (a.id or 0) < (b.id or 0) end)
        end
        out = { defaultItem }
        for _, item in ipairs(rest) do out[#out + 1] = item end
    else
        table.sort(out, function(a, b) return (a.id or 0) < (b.id or 0) end)
    end
    return out
end
-- 装备状态：[类型 key] = 已装备 item.id（默认项也纳入，换装后可变回「已解锁」）
-- 解锁集合：解锁过的项恒为「已解锁」，被新装备替换后也保持「已解锁」（存档接入时替换）
local EQUIPPED_BY_TYPE = {}
local UNLOCKED_ITEMS = {}
local function unlockKey(item)
    return tostring(item.type or "") .. ":" .. tostring(item.id)
end
local function markUnlocked(item)
    if not item then return end
    UNLOCKED_ITEMS[unlockKey(item)] = true
end
-- 初始化：优先读服务端回传的存档镜像（Equip*），未回传时每类首件视为初始装备
local function initEquippedDefaults()
    for t = 1, TYPE_COUNT do
        local list = typeList(t)
        local first = list[1]
        if first then
            local saved = SkinUtil.GetEquipped(TAB_TO_SKIN_TYPE[t] or "")
            local equippedId = (saved ~= nil) and saved or first.id
            EQUIPPED_BY_TYPE[first.type] = equippedId
            markUnlocked(first)
        end
    end
end
local function getItemState(item, listIdx)
    if not item then return "locked" end
    local typeKey = item.type or ""
    if EQUIPPED_BY_TYPE[typeKey] == item.id then return "equipped" end
    -- 默认项（id=0）恒可用；其余皮肤一律先锁定，只有真实解锁记录才放行。
    if (item.id or 0) == 0 then return "unlocked" end
    if UNLOCKED_ITEMS[unlockKey(item)] then return "unlocked" end
    -- 服务端已在签到/升级/成就/欢乐豆直解锁时把 item.id 写入 OwnedItems。
    local owned = SaveConfig.ParseIds(SaveConfig.Get("OwnedItems"))
    if owned[item.id or 0] then return "unlocked" end
    return "locked"
end

-- 装备指定项：同类型旧的已装备项自动变回「已解锁」
local function equipItem(item)
    if not item then return end
    markUnlocked(item)
    EQUIPPED_BY_TYPE[item.type or ""] = item.id
    -- [Skin] 通知 TetrisClient：本地立即生效（4 个字段在关闭面板时统一写档）
    local skinType = SKIN_TYPE_BY_ITEM_TYPE[item.type or ""]
    print("[Skin][Dress] equipItem item=" .. tostring(item.id) .. " type=" .. tostring(item.type) ..
        " skinType=" .. tostring(skinType) .. " onEquip=" .. type(optsRef.onEquip))
    if skinType and type(optsRef.onEquip) == "function" then
        optsRef.onEquip(skinType, item.id or 0)
    end
end

-- ============ 工具 ============
local function langIdx()
    local l = uiRef and uiRef.lang or 1
    if type(l) ~= "number" or l < 1 or l > 3 then return 1 end
    return l
end
local function tr(tbl)
    if type(tbl) ~= "table" then return tostring(tbl or "") end
    return tostring(tbl[langIdx()] or tbl[1] or "")
end
local function fmt(fmtStr, v)
    local ok, s = pcall(string.format, fmtStr, v)
    return ok and s or tostring(fmtStr)
end
local function needText(item)
    if not item then return tr(I18N.unlock) end
    if item.level and item.level > 0 then return fmt(tr(I18N.levelUnlock), item.level) end
    if item.day and item.day > 0 then return fmt(tr(I18N.dayUnlock), item.day) end
    if item.achievement and item.achievement ~= "" then return tr(I18N.achieveUnlock) end
    return tr(I18N.unlock)
end

-- ============ 控件访问层（GetWidgetFromName，动态 canvas 主路径 / 场景预置回退） ============
local missingWarned = {}
local function w(name)
    -- 路径1：动态 UMG canvas 的 GetWidgetFromName（主路径）
    if panelWidget then
        local ok, widget = pcall(function() return panelWidget:GetWidgetFromName(name) end)
        if ok and widget then return widget end
    end
    -- 路径2：CreativeInstance key → 数字 UUID → GetUIObjectByUUID（场景 UI 临时方案）
    local key = ckOf(name)
    if key and type(CreativeInstance) == "table" then
        local uuid = CreativeInstance[key]
        local ok, widget = pcall(function()
            if not uuid then return nil end
            return WoWUIMgr:GetUIObjectByUUID(uuid)
        end)
        if ok and widget then return widget end
    end
    if not missingWarned[name] then
        print("[Dress] 控件未找到: " .. name)
        missingWarned[name] = true
    end
    return nil
end
local function setVisible(name, v)
    local widget = w(name)
    if widget then pcall(function() widget:SetVisible(v) end) end
end
local function setText(name, s)
    local widget = w(name)
    if widget then pcall(function() widget:SetTextContent(tostring(s)) end) end
end
-- 按钮文字：按钮对象是 WoWClientCustomUIButton，必须用 SetButtonText（SetTextContent 对按钮无效）
local function setBtnText(name, s)
    local widget = w(name)
    if widget then pcall(function() widget:SetButtonText(tostring(s)) end) end
end
local function setImg(name, imgKey)
    if not imgKey then return end
    local ref = (type(AssetRef) == "table") and AssetRef[imgKey] or nil
    local widget = w(name)
    if widget and ref then pcall(function() widget:SetImageContent(ref) end) end
end
local function setBtnImg(name, imgKey)
    if not imgKey then return end
    local ref = (type(AssetRef) == "table") and AssetRef[imgKey] or nil
    local widget = w(name)
    if widget and ref then
        pcall(function() widget:SetButtonNormalImage(ref) end)
        pcall(function() widget:SetButtonPressedImage(ref) end)
    end
end
local function setSize(name, width, height)
    local widget = w(name)
    if widget then pcall(function() widget:SetSize(width, height) end) end
end
local function listen(name, cb, tag)
    local widget = w(name)
    if not widget then return end
    local ok, uuid = pcall(function() return widget:GetInstanceUUID() end)
    if not ok or type(uuid) ~= "number" then
        print("[Dress] 绑定失败(uuid非number): " .. tag .. " uuid=" .. tostring(uuid))
        return
    end
    local fn = function() pcall(cb) end
    local okB = pcall(function() hostRef:AddVPEvent(EV_CLICK, fn, hostRef, uuid, nil) end)
    if okB then
        listeners[#listeners + 1] = { cb = fn }
    else
        print("[Dress] 绑定点击失败: " .. tag)
    end
end

-- ============ 数据刷新 ============
local function pageItems()
    local list = typeList(curType)
    local total = math.ceil(#list / PAGE_SIZE)
    if total < 1 then total = 1 end
    if curPage > total then curPage = total end
    if curPage < 1 then curPage = 1 end
    local out = {}
    local start = (curPage - 1) * PAGE_SIZE + 1
    for i = start, math.min(start + PAGE_SIZE - 1, #list) do
        out[#out + 1] = { item = list[i], globalIdx = i }
    end
    return out, total
end
local function iconSizeForType(t)
    if t == 4 then return 80 end      -- 头像
    if t == 2 then return 100 end     -- 方块
    return 120                        -- 棋盘/背景
end

local function refresh()
    local items, totalPages = pageItems()
    local L = langIdx()

    -- 界面名称 + 4 个 Tab 文字（三语）；Tab 按钮本身显示文字，不用换图
    setText("zbpanel_title", tr(PANEL_TITLE))
    setText("zbpanel_title_name", tr(PANEL_TITLE))   -- 兼容标题下挂的文本子控件
    for i = 0, TYPE_COUNT - 1 do
        local tabName = LANGS[i + 1] and tr(LANGS[i + 1]) or ""
        setBtnText("zbpanel_btn_title_" .. i, tabName)
        setBtnImg("zbpanel_btn_title_" .. i, (curType == i + 1) and IMG_TAB_ON or IMG_TAB_OFF)
    end

    for slot = 0, PAGE_SIZE - 1 do
        local data = items[slot + 1]
        setVisible("zbpanel_group_" .. slot, data ~= nil)
        if data then
            local item = data.item
            local state = getItemState(item, data.globalIdx)
            -- 无 imageKey 的项（如 id38~40 头像）必须清空图片，否则残留上一页的图
            local imgKey = imageKeyOf(item)
            if imgKey then
                setImg("zbpanel_icon_" .. slot, imgKey)
            else
                local iconW = w("zbpanel_icon_" .. slot)
                if iconW then pcall(function() iconW:SetImageContent(nil) end) end
            end
            setSize("zbpanel_icon_" .. slot, iconSizeForType(curType), iconSizeForType(curType))

            local lineText
            if state == "equipped" then
                lineText = tr(I18N.equipped)
            elseif state == "locked" then
                lineText = needText(item)
            else
                lineText = tr(I18N.unlocked)
            end
            setText("zbpanel_lineA_" .. slot, lineText)

            -- 只有「未解锁且标价>0」才显示豆图标+价格；已装备/已解锁都显示 lineA 状态文字
            local isBeans = (state == "locked" and (item.price or 0) > 0)
            setVisible("zbpanel_lineA_" .. slot, not isBeans)
            setVisible("zbpanel_icon_dou_" .. slot, isBeans)
            setVisible("zbpanel_lineB_" .. slot, isBeans)
            if isBeans then setText("zbpanel_lineB_" .. slot, tostring(item.price)) end

            -- 用全局索引比较（翻页切回后框选仍在原项）
            setVisible("zbpanel_select_icon_" .. slot, (selectedGlobal == data.globalIdx))
        end
    end

    setVisible("zbpanel_btn_left", curPage > 1)
    setVisible("zbpanel_btn_right", curPage < totalPages)

    -- 找到当前选中项（按全局索引），决定底部按钮文字
    local selData = nil
    for _, d in ipairs(items) do
        if d.globalIdx == selectedGlobal then selData = d break end
    end
    if selData then
        local item = selData.item
        local state = getItemState(item, selData.globalIdx)
        if state == "equipped" then
            setBtnText("zbpanel_btn_unlock", tr(I18N.equipped))
            setBtnImg("zbpanel_btn_unlock", IMG_EQUIPPED)
        elseif state == "unlocked" then
            setBtnText("zbpanel_btn_unlock", tr(I18N.equip))   -- 已解锁 → 显示“装备”
            setBtnImg("zbpanel_btn_unlock", IMG_UNLOCKED)
        elseif (item.price or 0) > 0 then
            setBtnText("zbpanel_btn_unlock", tr(I18N.unlock))  -- 商店未购 → 显示“解锁”
            setBtnImg("zbpanel_btn_unlock", IMG_LOCKED)
        else
            setBtnText("zbpanel_btn_unlock", needText(item))
            setBtnImg("zbpanel_btn_unlock", IMG_LOCKED)
        end
    else
        setBtnText("zbpanel_btn_unlock", "")
        setBtnImg("zbpanel_btn_unlock", IMG_LOCKED)
    end
    print("[Dress] refresh type=" .. tostring(curType) .. " page=" .. tostring(curPage) ..
          "/" .. tostring(totalPages) .. " items=" .. tostring(#items) .. " lang=" .. tostring(L))
end

local function bindAll()
    listeners = {}
    for i = 0, TYPE_COUNT - 1 do
        local idx = i
        listen("zbpanel_btn_title_" .. i, function()
            if curType == idx + 1 then return end
            curType = idx + 1
            curPage = 1
            selectedGlobal = 1   -- 新类型默认框选当前装备
            refresh()
        end, "title_" .. i)
    end
    for slot = 0, PAGE_SIZE - 1 do
        local s = slot
        listen("zbpanel_btn_select_" .. slot, function()
            local itemsNow = pageItems()
            local d = itemsNow[s + 1]
            if d then selectedGlobal = d.globalIdx end
            refresh()
        end, "select_" .. slot)
    end
    listen("zbpanel_btn_left", function() curPage = curPage - 1 refresh() end, "left")
    listen("zbpanel_btn_right", function() curPage = curPage + 1 refresh() end, "right")
    listen("zbpanel_btn_unlock", function()
        -- 找到当前选中项，按状态分流：已解锁→直接装备；未解锁→弹确认框
        local itemsNow = pageItems()
        local selItem, selState = nil, nil
        for _, d in ipairs(itemsNow) do
            if d.globalIdx == selectedGlobal then
                selItem = d.item
                selState = getItemState(d.item, d.globalIdx)
                break
            end
        end
        if not selItem then
            print("[Dress] 解锁按钮点击：无选中项")
            return
        end
        if selState == "unlocked" then
            equipItem(selItem)
            refresh()
            print("[Dress] 直接装备 id=" .. tostring(selItem.id))
            return
        end
        if selState == "equipped" then return end   -- 已装备无需操作
        -- 非欢乐豆解锁项（签到/成就/等级）：条件未达成时按钮不可用，不弹确认框，也不走本地 SpendBeans 白送
        if selState == "locked" and (selItem.price or 0) <= 0 then
            print("[Dress] 非欢乐豆项未达解锁条件，点击无效 id=" .. tostring(selItem.id) ..
                  " 条件=" .. tostring(needText(selItem)))
            return
        end
        -- 未解锁且为欢乐豆商品（price>0）：弹二次确认
        if not unlockPanel then
            unlockPanel = UnlockConfirmPanel:new(hostRef, {
                getLang = function() return langIdx() end,
                getBeans = function() return SaveConfig.GetBeans() end,
                onConfirm = function(item)
                    local price = tonumber(item and item.price) or 0
                    if type(optsRef.onUnlockByBeans) == "function" then
                        -- 服务端权威：扣豆 + 写 OwnedItems + 回传快照后自动刷新面板
                        optsRef.onUnlockByBeans(item)
                        print("[Dress] 欢乐豆解锁请求已提交 id=" .. tostring(item and item.id) ..
                              " price=" .. tostring(price))
                        return
                    end
                    -- 无服务端链路时的本地镜像回退（仅用于离线调试）
                    if not SaveConfig.SpendBeans(price) then
                        print("[Dress] 余额不足，解锁失败 id=" .. tostring(item and item.id))
                        return
                    end
                    print("[Dress] 本地镜像解锁 id=" .. tostring(item and item.id) .. " price=" .. tostring(price) ..
                          " 余额=" .. tostring(SaveConfig.GetBeans()))
                    markUnlocked(item)
                    refresh()
                    if optsRef.onBeansChanged then optsRef.onBeansChanged() end
                end,
            })
        end
        unlockPanel:Open(selItem)
    end, "unlock")
    listen("zbpanel_btn_close", function() DressPanel.Close() end, "close")
end

-- 动态 canvas 显示：canvas → root → 全部子控件逐层 SetVisible(true)
-- （动态 UMG 加载后子控件默认隐藏，只 Show canvas 不够——声音/语言/loading/排行榜都需全量展开）
local function showAllCanvas()
    local canvas = panelWidget
    if not canvas then return end
    pcall(function() canvas:SetVisible(true) end)
    pcall(function() canvas:SetZOrder(UILayers.Z("Panel")) end)
    local okRoot, root = pcall(function() return canvas:GetRootWidget() end)
    if okRoot and root then pcall(function() root:SetVisible(true) end) end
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
                if okC and wgt then pcall(function() wgt:SetVisible(true) end) end
            end
        end
    end
end

-- 动态 canvas / 场景预置 两种模式的显隐
local function showPanel(v)
    if useCanvas and panelWidget then
        if v then
            showAllCanvas()
        else
            pcall(function() panelWidget:SetVisible(false) end)
        end
        return
    end
    -- 回退：场景 UI 走 CustomUIAPI 数字 ID + UUID 双写
    psRef = uiRef and uiRef.ps or nil
    local id = (type(CreativeInstance) == "table") and CreativeInstance[PANEL_KEY] or nil
    if not id then
        print("[Dress] 面板 ID 未解析")
        return
    end
    local function write(target)
        pcall(function()
            CustomUIAPI.SetWidgetVisible(psRef, target, v)
            CustomUIAPI.SetWidgetImageOpacity(psRef, target, v and 1.0 or 0.0)
        end)
    end
    write(id)
    -- 反查 UUID 字符串双写
    if type(CreativeInstance) == "table" then
        for k, val in pairs(CreativeInstance) do
            if val == id then write(k) break end
        end
    end
    print("[Dress] 面板显隐=" .. tostring(v) .. " id=" .. tostring(id))
end

function DressPanel.Open(host, ui, opts)
    hostRef = host
    uiRef = ui
    optsRef = opts or {}
    if opened then
        showPanel(true)
        refresh()
        return
    end
    opened = true
    curType = 1
    curPage = 1
    initEquippedDefaults()
    selectedGlobal = 1   -- 默认框选当前装备（列表首项=默认/已装备）
    missingWarned = {}

    -- 主路径：客户端动态加载 UMG 资源
    local ref = nil
    local cfgKey = (Config.DressUI or {}).ClientPanelKey or UMG_KEY
    if type(AssetRef) == "table" then ref = AssetRef[cfgKey] or AssetRef[UMG_KEY] end
    if ref then
        useCanvas = true
        print("[Dress] Open 动态加载 UMG key=" .. tostring(cfgKey))
        local okLoad = pcall(function()
            return WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
                if not canvas then
                    print("[Dress] 动态加载返回 nil，回退场景 UI")
                    useCanvas = false
                    DressPanel._openFallback(host, ui)
                    return
                end
                panelWidget = canvas
                showPanel(true)
                bindAll()
                refresh()
                -- 引擎加载后可能异步重置可见性，0.3s 后补写一次（声音/语言/loading 同款保护）
                if hostRef then
                    hostRef:AddTimerOnce(0.3, function()
                        if useCanvas and panelWidget and opened then
                            showAllCanvas()
                            refresh()
                        end
                    end)
                end
            end)
        end)
        if not okLoad then
            useCanvas = false
            DressPanel._openFallback(host, ui)
        end
        return
    end

    -- 回退：旧场景预置 UI（资源未注册时）
    useCanvas = false
    DressPanel._openFallback(host, ui)
end

-- 旧场景预置 UI 路径（回退）
function DressPanel._openFallback(host, ui)
    hostRef, uiRef = host, ui
    local panelUuid = (type(CreativeInstance) == "table") and CreativeInstance[PANEL_KEY] or nil
    local okGet, widget = pcall(function()
        if not panelUuid then return nil end
        return WoWUIMgr:GetUIObjectByUUID(panelUuid)
    end)
    print("[Dress] Open(回退) panelUuid=" .. tostring(panelUuid) .. " widget=" .. tostring(okGet and widget or nil))
    panelWidget = (okGet and widget) or nil
    showPanel(true)
    bindAll()
    refresh()
end

function DressPanel.Close()
    if not opened then return end
    local onClose = optsRef.onClose
    if type(onClose) == "function" then pcall(onClose) end
    for _, l in ipairs(listeners) do
        pcall(function() hostRef:RemoveVPEvent(EV_CLICK, l.cb, hostRef) end)
    end
    listeners = {}
    if unlockPanel then unlockPanel:Destroy(); unlockPanel = nil end
    showPanel(false)
    local wasCanvas = useCanvas
    if wasCanvas and panelWidget then
        pcall(function() WoWUIMgr:RemoveUMGRes(panelWidget) end)  -- 动态资源用毕即释放，下次重开重新加载
    end
    panelWidget = nil
    useCanvas = false
    opened = false
    hostRef = nil
    uiRef = nil
    optsRef = {}
    print("[Dress] 已关闭" .. (wasCanvas and "(canvas)" or ""))
end

function DressPanel.IsOpen()
    return opened
end

-- 服务端经济快照回传后由 TetrisClient 调用，解锁/扣豆即时反映到面板
function DressPanel.Refresh()
    if opened then refresh() end
end

return DressPanel
