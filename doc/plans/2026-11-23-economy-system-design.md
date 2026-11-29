# 经济系统设计文档（欢乐豆 / 签到 / 经验 / 成就 / 商店 / 押注 / 外观）

> 在现有俄罗斯方块 EnvLua 工程上新增一套服务端权威的经济系统：欢乐豆（获取/押注/兑换）、
> 七日签到、经验与等级、成就、商店（按资源逐项购买）、双人档位押注，以及四类外观按项装备。
> 数值来源：`doc/俄罗斯方块_奖励与商店配置表.xlsx`（7 个工作表）；全部数值落到 `EnvLua/Common/EconomyConfig.lua`，随时可调。

日期：2026-11-23（2026-11-25 按配置表修订）
状态：设计定稿，待实现

---

## 1. 目标与范围

- **核心货币**：欢乐豆，唯一流通货币，用于押注与商店购买。
- **资源模型（按表）**：外观资源**逐项独立**获取与装备，共 **47 件**——2D背景 11 / 方块皮肤 4 / 配套框 5 / 头像 27。
  每件资源有独立 ID、名称、类型、获取途径、资源 Key（占位）；不是"整套皮肤打包"。
- **获取途径**：初始发放（1000 豆，每账号1次）、七日签到（1000 豆 + 4 组外观）、双人有效 PVP（经验，豆来自押注净赢）、
  升级（外观）、成就（外观）。**等级不奖豆、成就不奖豆/经验、人机对战不发豆不发经验**。
- **押注**：双人可选，4 档 `0 / 100 / 200 / 500`，双方各选档位、取 min 执行，赢家通吃（净赚 = 档位）。
- **成长**：经验 / 等级 / 成就；成就与升级只解锁外观，不发豆。

## 2. 权威模型与总体架构

- **服务端单一权威**：豆 / 经验 / 等级 / 成就 / 已解锁资源 / 当前装备 / 签到 / 统计 / 押金全部只在 Server 的 GameState 读写。
  存档走 `CustomSaveAPI`（`Core/LuaHint/CustomSaveAPI.lua`，ServerOnly，`GetPlayerCustomSaveData`/`SetPlayerCustomSaveData`，Value 标量，key 支持点号）。
  客户端只发 RPC + 展示回传，禁止自报数字。
- **时间源**：`CreativeGameAPI.GetCurrentServerTime()`（Both）得服务器秒级时间戳；天数 = `floor(ts/86400)`，用于签到判定。
- **新增模块**：
  - `EnvLua/Common/EconomyConfig.lua`（双端共享：档位、奖励表、经验表、成就表、资源表、AI 头像、统计 key 常量）
  - `EnvLua/Server/Economy/EconomyServer.lua`（存档读写、签到、初始发放、结算发奖/记统计、升级与成就检测、资源购买/装备）
  - `EnvLua/Server/Economy/EconomyBet.lua`（押注状态机）
  - 挂载点复用 `EnvLua/Server/Actor/ClassicGameState.lua`（已有 CustomSaveAPI 注入与 RPC 白名单，范式同 P9 存档）。
- **存档 key**（全部标量；列表用逗号分隔字符串）：

| key | 类型 | 含义 |
|---|---|---|
| `Tetris.Eco.Beans` | number | 欢乐豆余额 |
| `Tetris.Eco.Exp` / `Tetris.Eco.Level` | number | 累计经验 / 当前等级 |
| `Tetris.Eco.InitGranted` | number | 初始 1000 豆是否已发（0/1）|
| `Tetris.Eco.SignDay` | number | 已签到的累计天数（1..7）|
| `Tetris.Eco.SignDayStamp` | number | 最后一次签到的服务器天数（防同日重复）|
| `Tetris.Eco.Achievements` | string | 已达成成就 ID，逗号分隔 |
| `Tetris.Eco.OwnedItems` | string | 已解锁资源 ID，逗号分隔 |
| `Tetris.Eco.EquipBG` / `EquipBlock` / `EquipFrame` / `EquipAvatar` | string | 四个装备槽各自的资源 ID |
| `Tetris.Eco.PvPTotal` / `PvPWin` / `WinStreak` / `MaxWinStreak` | number | 有效 PVP 场数 / 胜场 / 当前连胜 / 最高连胜 |
| `Tetris.Eco.WonBeans` | number | 累计赢得对手投入的豆（成就"第一桶金"）|
| `Tetris.Eco.NoSkillWin` | number | 不释放技能获胜次数 |
| `Tetris.Eco.BestQuadInMatch` | number | 单场最多四行消除次数 |

## 3. 欢乐豆与经验的获取（按表执行）

| 场景 | 欢乐豆 | 经验 | 依据 |
|---|---|---|---|
| 首次登录 | **+1000**（每账号1次）| — | 数值总览：初始发放 1000 豆 |
| 七日签到 | **+1000**（累计，逐日发放）| — | 签到奖励表：100+200+0+200+0+200+300 |
| 双人有效 PVP 完赛 | 0（豆只来自押注净赢）| **+50** | 等级经验表：完成有效PVP 50/局 |
| 双人有效 PVP 获胜 | 押注净赢 +N（N=stake）| **+5** | 等级经验表：获胜额外 +5 |
| 人机对战 | **0** | **0** | 等级经验表：人机或取消作废 = 0 |
| 主动退赛 / 取消 | 0 | 0（且不计 PvPTotal）| 等级经验表 |
| 升级 | 0 | — | 用户裁决：不奖豆；等级只发外观 |
| 成就达成 | 0 | 0 | 成就配置表：只发 1 组外观 |
| 签到/购买/加注操作 | 0 | 0 | 等级经验表 |

- **有效 PVP 定义**：双人 / 正常完赛 / 非主动退赛 / 非取消；只有有效 PVP 才计经验、计 PvPTotal/PvPWin、判成就。
- 押注净转移与对局奖励独立：对局奖励只给经验，豆子收益仅来自押注（赢家净 +N）。
- 人机难度不再挂钩豆/经验（`AIReward` 字段废弃）。

## 4. 双人押注（4 档 + 取 min）

1. 时机：双人点开始后进入押注界面（技能选择之前）。
2. 档位 **0 / 100 / 200 / 500**（配置 `BetTiers`）；每个按钮按**各自余额**置灰（余额 < 档位则不可点；0 档恒可点）。最终取 min 保证不超任一方。
3. 双方各点一档 `wA`、`wB` → 服务端算 `stake = min(wA, wB)`。
4. 广播 `P10_BetStart(stake)` 告知双方"本局押 N 开局"；双方各扣 N 托管进 `_bet`（本局内存，不写存档）。
5. 结算：赢家 `Beans += 2N`（净 +N），输家净 -N；`WonBeans += N`（赢家，供"第一桶金"成就）；随后清 `_bet`。
6. 异常：一方退出 / 掉线 / 未正常结算 → 全额退还押金，不记 WonBeans。
7. 任一方选 0 或超时（默认 20s，按 0 处理）→ 不押注直接开局。

## 5. 七日签到（补全实现）

- 累计天数制：玩家每天可领一次，`SignDay` 从 1 递增到 7；同日重复点击拒绝。
- 奖励按签到奖励表：

| 累计天数 | 外观 | 豆 |
|---|---|---|
| 1 | 银发花冠长者头像 | 100 |
| 2 | — | 200 |
| 3 | 冰雪极光背景 | 0 |
| 4 | — | 200 |
| 5 | 冰块方块皮肤 | 0 |
| 6 | — | 200 |
| 7 | 冰雪配套框 | 300 |
| 合计 | 4 组（冰雪套装）| 1000 |

- 外观奖励进 `OwnedItems`（首轮即解锁，不自动装备）；豆直接进 `Beans`；领后广播 `P10_SignInResult(day, beans, itemId)`。

## 6. 经验 / 等级 / 成就

- **等级**（按等级经验表，只发外观、不奖豆）：

| 等级 | 累计经验 | 本级所需 | 外观奖励 |
|---|---|---|---|
| 1 | 0 | 0 | 默认外观 |
| 2 | 100 | 100 | 翡翠弓箭手头像 |
| 3 | 250 | 150 | 蓝巾剑士头像 |
| 4 | 450 | 200 | 罗马斗兽场背景 |
| 5 | 700 | 250 | 花冠少女头像 |
| 6 | 1000 | 300 | 豪爽勇士头像 |
| 7 | 1400 | 400 | 蓝围巾骑士头像 |
| 8 | 1900 | 500 | 金属方块皮肤 |
| 9 | 2500 | 600 | 白金女战士头像 |
| 10 | 3200 | 700 | 军事配套框 |

- **成就**（按成就配置表，11 项，每项只发外观、发一次；达成条件基于第 2 节统计字段）：

| 成就 | 条件 | 外观奖励 |
|---|---|---|
| 初露锋芒 | 首次赢得 1 场有效 PVP | 绯红骑士头像 |
| 方块常客 | 累计完成 20 场有效 PVP | 冒险工程师头像 |
| 连胜新星 | 连续赢得 3 场 PVP | 蓝衣贵族战士头像 |
| 势不可挡 | 连续赢得 5 场 PVP | 赤瞳暗王头像 |
| 十连霸主 | 连续赢得 10 场 PVP | 埃及金字塔背景 |
| 第一桶金 | 累计赢豆 ≥ 1000（`WonBeans`）| 珠宝商人头像 |
| 徒手高手 | 全场未成功释放主动技能并获胜 | 祖母绿游侠头像 |
| 四消达人 | 单场 ≥3 次四行消除并获胜 | 紫冠女法师头像 |
| 初试身手 | 累计完成 5 场有效 PVP | 青巾旅人头像 |
| 稳扎稳打 | 累计完成 50 场有效 PVP | 绿兜帽游侠头像 |
| 百战镀金 | 累计赢得 30 场有效 PVP | 黄金配套框 |

- 在结算路径统一检测 `EconomyServer:CheckAchievements(ctx)`，ctx 含胜负、PvP 是否有效、连胜、WonBeans、NoSkillWin、本场四消次数、等级。
- 达成即写 `Achievements` 并把外观追加到 `OwnedItems`，广播 `P10_AchievementUnlocked(id, itemId)`。配置表驱动，加成就只改配置。

## 7. 商店（按表逐项购买）

- 23 件商品，合计 14600 豆；单价 200–2000。配置 `ShopItems = { [itemId] = {name, type, cost, resKey} }`（明细按"商店价格"+"资源分配"表录入）。
- `P10_BuyItem(id)`：校验 ID 在商店表、未拥有、余额充足 → 扣豆 → 追加 `OwnedItems` → 广播 `P10_EcoUpdate`。
- 已拥有商品不可重复购买；其他途径（签到/成就/等级）获得的资源也不再出现在可购买列表（客户端按 `OwnedItems` 置灰）。

## 8. 外观联动（按项装备 + 资源占位）

四类装备槽：`EquipBG`（2D背景）、`EquipBlock`（方块皮肤）、`EquipFrame`（配套框=大框/小框/人物信息框 3 张一组）、`EquipAvatar`（头像）。

- `P10_EquipItem(id)`：校验 ID 属于对应类型且已拥有 → 写对应槽位 → 广播 `P10_ItemEquipped(type, id)` 触发重刷。
- 资源 Key 全部占位（`resKey` 先填默认现有资源），用户后续在 WOW Editor 注册 47 件资源 + update preset 后替换。
- **方块皮肤**：7 种常规方块各 1 张图整套（`PieceImages` + `PieceTint` 切图/染色）。
- **头像**：真人头像取 `EquipAvatar` 对应资源，**不再按 `playerKey` 随机分配**；
  服务端 `P7_RequestPlayerInfo` 改为下发各玩家装备头像，客户端 `ClientUI:SetPlayerInfo` 按此写图。
  **AI 头像固定 3 个**（配置 `AIAvatarKeys[3]`，按 AI 序号/难度取），与真人皮肤无关，
  不进 `OwnedItems`、不受玩家装备影响；本轮 3 个 Key **先用占位**（沿用现有默认头像资源 Key 填入），
  后续你在 WOW Editor 注册固定 AI 头像并 update preset 后替换配置即可。
- **背景**：**仅真人对战用 `EquipBG` 对应背景图**（`TetrisBackgroundServer` 按玩家装备刷图）；
  **AI 对战保持现状**——按 AI 难度取 `OpponentImages` 的 Human/Easy/Normal/Hard，不读玩家装备背景。
  判定沿用 `P7_ModeInfo` / `IsVersusMode`，服务端背景刷新处按模式分流。
- **配套框**：按 `EquipFrame` 切大框（`BigFrame3D.ImageKeys`）、小框、人物信息框三处图。

## 9. RPC 清单（GameState 白名单）

客户端 → 服务端（先 `RegisterServerFunction`）：
- `P10_QueryEco`（登录/开局拉取全量经济快照；内含初始发放检查）
- `P10_SignIn`、`P10_BetPick(wager)`（0/100/200/500）、`P10_BuyItem(id)`、`P10_EquipItem(id)`

服务端 → 客户端（`CallClientFunctionMulticast`，按 selfKey 过滤）：
- `P10_BetStart(stake)`、`P10_EcoUpdate(snapshot)`、`P10_LevelUp(lv, itemId)`、
  `P10_AchievementUnlocked(id, itemId)`、`P10_ItemEquipped(type, id)`、`P10_SignInResult(day, beans, itemId)`

## 10. 关键边界与安全

- 金额服务端二次校验：档位只能是 `BetTiers` 合法值、商品 ID 必须在商店表、余额/拥有状态校验。
- 押金只在结算写档，异常全额退；签到同日只领一次（比较 `SignDayStamp` 与当日服务器天数）。
- 人机对战不发豆不发经验、不计有效 PVP；主动退赛不计统计；取消作废。
- 资源 Key 未注册时购买/装备只记解锁与槽位、外观不变（等资源补齐后自动生效）。
- 存档写入失败（返回 false）记录日志并回传失败，不静默吞。
- "累计完成 20/50 场 PVP"用 `PvPTotal`；连胜在有效 PVP 胜/负时更新（胜+1 并刷 `MaxWinStreak`，负清零）；人机不影响连胜。

## 11. 实现任务拆分（待执行）

1. **资源明细录入**：把 xlsx 的 47 件资源 + 23 件商店 + 签到/成就/等级表逐项录入 `EconomyConfig.lua`，每件分配稳定 ID，资源 Key 用占位。
2. **`EconomyServer.lua`**：CustomSaveAPI 读写封装、初始发放、`QueryEco`、签到、结算发奖/统计、升级与成就检测、资源购买/装备。
3. **`EconomyBet.lua`**：`BetPick` 收齐 → `BetStart` 广播 → 押金托管 → 结算派彩 / 异常退还。
4. **服务端 `ClassicGameState.lua`**：注册 RPC 白名单 + 转发；`P5_ReportResult` 接入经验发放与统计/成就/升级检测（仅有效 PVP）；头像改按装备/AI 固定 3 个；背景按模式分流。
5. **客户端**：`TetrisClient`/`ClientUI` 新增押注 4 档按钮（按余额置灰）、经济 HUD、签到入口、商店/外观界面；`ClientUI:SetPlayerInfo` 改用回传头像。
6. **实跑验证**：初始发放、签到逐日、押注取 min 与派彩/退还、有效 PVP 经验与统计、升级/成就发外观、商店购买与装备、AI 背景保持现状、头像真人/AI 分流。
