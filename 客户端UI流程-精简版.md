# 客户端 UMG 面板：加载 → 文本/图片 → 按钮 精简流程

面向客户端脚本（`EnvLua/Client/`）。所有 API 签名已核对 `EnvLua/Core/`，本工程实例见 `EnvLua/Client/Tetris/Audio/SoundPanelClient.lua`。

## 核心原则
- **文本/图片/显隐/交互/层级**：用 widget 对象方法（`SetTextContent` / `SetImageContent` / `SetVisible` / `SetInteraction` / `SetZOrder`），**不需要 UUID**。
- **按钮点击**：`AddVPEvent(CustomUIClicked, fn, self, uuid)` 第 4 参必须是从 `w:GetInstanceUUID()` 拿到的 **number**（string 会静默不匹配）。
- **资源**：加载用 `AssetRef["<Key>"]`（句柄），查询/日志用 `Preset["<Key>"]`（整数 ID）。禁止裸数字。
- **一切不确定 API 都 pcall**，避免单点失败中断整条流程。

## 流程（5 步）

### 1. 前置：注册资源
WOW Editor 注册 UMG CanvasPreset + 图片资源 → VSCode 插件 `update preset` → `AssetRef.lua` 出现对应 key。

### 2. 加载 canvas（ClientOnly，本地加载无 DS 往返）
```lua
local KEY = "52_UMGCanvasPreset_xxxxxxxxx"
local ref = AssetRef[KEY]
WoWUIMgr:ClientLoadUMGResAsync(ref, function(canvas)
    if not canvas then return end
    self.canvas = canvas
    canvas:SetVisible(true)
    canvas:SetZOrder(9999)           -- 提层级，避免被其它 UI 盖住
    -- 这里继续第 3/4/5 步
end)
```

### 3. 取子控件 + 设置文本/图片（对象方法，无需 UUID）
```lua
local w = canvas:GetWidgetFromName("audio_line_value_0")
-- 文本（wrapper 类型不同，候选调用 + pcall）
pcall(function() w:SetTextContent("60%") end)   -- WoWClientCustomUIText
pcall(function() w:SetButtonText("60%") end)    -- WoWClientCustomUIButton
-- 图片：ImageID 走 AssetRef 句柄
local img = AssetRef["<ImagePreset_Key>"]
pcall(function() w:SetImageContent(img) end)    -- WoWClientCustomUIImage
```

### 4. 显隐 / 交互 / 透明度（对象方法）
```lua
pcall(function() w:SetVisible(true) end)
pcall(function() w:SetInteraction(true) end)   -- 按钮必须开交互才收得到点击
pcall(function() w:SetOpacity(1.0) end)
pcall(function() w:SetImageOpacity(1.0) end)   -- 图片标志类隐藏靠 opacity 0（SetVisible 可能无效）
```

### 5. 绑定按钮点击（唯一需要 UUID 的地方）
```lua
local ok, uuid = pcall(function() return w:GetInstanceUUID() end)
local n = ok and tonumber(uuid) or nil
if n then
    self.host:AddVPEvent(120000, function(_self, _ps)   -- 120000 = CustomUIClicked
        -- 点击逻辑
    end, self, n)
end
```
- 事件 ID 真相源：`Core/Define/RcEventIdDefine.lua` 的 `CustomUIClicked`。
- 客户端点击回调：`function(_self, _ps)`，第 4 参 `@listen` 传 number InstanceID 过滤。
- 父面板 `SetVisible(true)` 会异步带出子控件并覆盖之前的隐藏 → 显示后 0.25~0.3s 补写一次子控件显隐。

### 销毁
```lua
if self.canvas then
    WoWUIMgr:RemoveUMGRes(self.canvas)   -- @Both
    self.canvas = nil
end
```
`AddVPEvent` / 定时器随宿主 `Release()` 自动清理。

## 踩坑速查
| 现象 | 原因 / 修复 |
|---|---|
| 文本没设上 | 用对象方法 `SetTextContent`/`SetButtonText`，别依赖 CustomUIAPI UUID 双写 |
| 图片不显示 | `SetImageContent(AssetRef[key])`；隐藏用 `SetImageOpacity(0)` 而非 `SetVisible(false)` |
| 按钮点不动 | 先 `SetInteraction(true)`；`AddVPEvent` 第 4 参 `tonumber(uuid)` |
| 点击无回调 | 第 4 参 string 会静默不匹配；动态 UMG 子控件 UUID 曾因官方 bug 不派发（已修正） |
| 面板被盖住 | `canvas:SetZOrder(9999)`（仅客户端 `WoWClientUserWidget` 有，服务端没有） |
| 显隐被冲掉 | 父面板显示后 0.3s 补写子控件显隐；用 `HideForce` 绕过幂等缓存 |
| 音量 80→89 | 浮点累积 `0.8+0.1=0.8999`；显示用 `math.floor(v*100+0.5)`，音量 `clamp` 量化到 2 位小数 |

## 权威 API 索引
- `Core/SubManager/WoWUIMgr.lua:12-17` `ClientLoadUMGResAsync(AssetRef, Func)` @ClientOnly
- `Core/WoWClientUserWidget.lua` `GetWidgetFromName` / `GetAllWidgets` / `GetRootWidget` / `SetVisible` / `SetZOrder` @ClientOnly
- `Core/WoWClientWidget.lua:18` `GetInstanceUUID()->number|nil`
- `Core/LuaHint/WoWClientCustomUIText.lua:18` `SetTextContent(Text)` @ClientOnly
- `Core/LuaHint/WoWClientCustomUIButton.lua:23` `SetButtonText(Text)` @ClientOnly
- `Core/LuaHint/WoWClientCustomUIImage.lua:18` `SetImageContent(ImageID)` @ClientOnly
- `Core/LuaHint/WoWClientCustomUIWidget.lua` `SetVisible` / `SetInteraction` / `SetOpacity` / `SetImageOpacity` @ClientOnly
- `Core/Define/RcEventIdDefine.lua` `CustomUIClicked = 120000`
