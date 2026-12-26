# 2026 年度出行报告 · 设计与实现方案

> 呈现形式：官网 H5（`/year/`），可分享。
> 分工：**数字由服务端算准，AI 负责命名、措辞、追问与建议。**
> 状态：已实现；本文记录设计口径，具体页面与服务端实现以当前代码为准。

## 0. 一句话

给每个用户一份「替你读完这一年，并告诉你结论」的报告。数字由代码计算，AI 把数字读成判断、写成话、给这一年起个名字，并允许用户在结尾追问。

## 1. 目标与非目标

**目标**

- 2026 年度报告在 2027-01-01 上线，覆盖当年度有行程记录的全部用户。
- 与 App 内统计页形成分工：App 让你自己看，报告替你看完并给出结论。
- 可分享：一个链接、一张长图。

**非目标**

- 不做可交互图表。月度柱状、日历热力图、席别饼图在 App「行程趋势」「更多统计」里已经存在，报告不重复。
- 不把报告冻结成快照。用户补录行程后，稀有度与分位应随之更新，页面标注数据截止日。
- v1 不做 App 内入口；不做地图。

## 2. 数据口径

### 2.1 筛选

```sql
WHERE IsRailTrip = 1 AND DeletedAt IS NULL
```

与该用户能在 `/api/statistics`、App 统计页看到的数字保持同一口径。任何一处不一致（报告 128 趟、统计页 127 趟）都会让整个功能失去信任。

### 2.2 年度归属

年度窗口取左闭右开：`[year-01-01, (year+1)-01-01)`，按行程出发时间所在的**本地日历日**判定。

### 2.3 先决条件：修正时区口径（阻塞项）

`RailLogDatabase.cs` 中：

```csharp
private static DateTime ChinaTravelDay(StatisticsTrip trip) =>
    (trip.Trip.DepartureTime ?? trip.TravelDate).AddHours(8).Date;
```

数据库中的 `DepartureTime` 是**本地墙钟时间**（同一行的 `ServerUpdatedAt` 带 `Z`，`DepartureTime` 不带；App 侧也是直接解析后展示），再 `.AddHours(8)` 会把 16:00 之后发车的行程算到第二天。2026 年有 43% 的行程在 16 点后发车。

影响面：年度归属、月度分布、日历、连续出行天数、同比、分位——报告的几乎每一个数字。

**要求：先修此口径，并补一个探针**（取 12 月 31 日 21:00 发车的行程，断言其落在当年）。同时修正现有「本年 / 本月 / 本周」统计。

### 2.4 脏数据

- `MileageKm <= 0` 的行程不计入里程统计，但保留在趟次与时间线里。
- `ArrivalTime` 缺失的行程不参与时长与速度计算。
- 缺里程、缺到达时间的行程汇总进「数据体检」（§8.2），在结尾屏提示用户补录。

## 3. 报告结构：四幕十六屏（按档位 5 / 12 / 16 屏）

一屏只承载一个意思。数字屏与文字屏交替，避免连续三屏都是数字；无对应 `facts` 或空数组时整屏跳过，因此轻量用户只保留适用的章节。

| 幕 | # | 屏 | 一瞥（滑入先看到的） | 依赖 |
| --- | --- | --- | --- | --- |
| **一 · 你** | 1 | 封面 | 人格名 + 年份 + 三个锚点数字 | `facts.cover` `script.persona.name` |
| | 2 | 关键词 | 2–4 字大字 + 开场白 | `script.keyword` `script.opening` |
| | 3 | 年度速写 | 年度车票票根（趟数、里程、车站） | `facts.cover` `script.opening` |
| | 4 | 铁路人格 | 原型 + 特征 + 全站同型占比 | `facts.persona` `script.persona` |
| | 5 | 行迹解读 | 地理结构/出行目的/节奏特征/行程形态 + 细节洞察（标注仅供参照） | `facts.travel` `facts.day` `script.inferences` 细节 `script.insights` |
| **二 · 这一年** | 6 | 走了多远 | 里程大数字 + 同比 + 生涯占比条 | `facts.cover` `facts.journey` `script.sections.comparison` |
| | 7 | 出行节奏 | 季度柱状 + 周末/夜间/时段/连续出行 | `facts.travel` |
| | 8 | 这一年的形状 | 12 个月点阵 + 间隔与上下半年 | `facts.shape` `script.sections.shape` |
| | 9 | 年初与年末 | 第一趟与最后一趟 | `facts.shape.firstTrip/lastTrip` |
| | 10 | 新去的地方 | 新站/新线/新城市 + 站名样例 | `facts.places` `script.sections.newPlaces` |
| | 11 | 常走的线 | 常走区间与常去城市 | `facts.travel.topCorridors/topCities` |
| | 12 | 某一天 | 当天时间线（可点进原行程） | `facts.day` `script.day` |
| | 13 | 年度之最 | 四条之最（可点进原行程） | `facts.records` `script.sections.milestone` |
| **三 · 人群里** | 14 | 只属于你的 | 稀有度分位 + 稀有实体 + rare 洞察 | `facts.society` `script.insights[rare]` `script.sections.ranking` |
| | 15 | 成就 | 本年解锁图标与经验 | `facts.achievements` `script.sections.achievements` |
| **四 · 尾声** | 16 | 明年见 | 建议 + 数据体检 + 追问框 + 分享 | `facts.health` `script.nextYear` `script.closing` |

`minimal`（1–4 趟）只有封面、关键词、年度速写、走了多远、明年见 5 屏；`medium`（5–19 趟）为 12 屏（无形状、年初与年末、某一天、成就）；`full`（20 趟及以上）为 16 屏。

**渲染规则**

- 数字屏的每个大数字旁边必须有一个参照（同比 / 分位 / 生涯占比），不允许裸数字。
- `facts.*` 为 `null` 或空数组时，该屏整屏跳过，不出现空卡。
- 每屏构成：一个视觉锚点 + 一段文字 + 至多两行数字。锚点先入，文字延迟 200ms 淡入。
- 文字硬上限：标题 ≤ 14 字、称号 ≤ 6 字、屏内文字 ≤ 60 字、洞察正文 ≤ 40 字、开场 ≤ 80 字、结语 ≤ 100 字。

## 4. 数据契约

### 4.1 响应

```jsonc
{
  "year": 2026,
  "generatedAt": "2027-01-01T00:12:00+08:00",
  "dataThrough": "2026-12-31",
  "facts": { /* 见 4.2，按屏组织；可空 */ },
  "script": { /* 见 §6；AI 不可用时为 null */ }
}
```

`facts` 按屏分键，前端不需要写「有没有数据」的判断逻辑：值为 `null` 或空即跳过。

### 4.2 facts

```jsonc
{
  "cover": {
    "trips": 128, "km": 38420.5, "stations": 87, "cities": 41,
    "tripsRank": 63, "totalUsers": 1064, "tripsPercentile": 92.4
  },
  "journey": {
    "prev":     { "trips": 105, "km": 39600.0, "newStations": 17 },
    "delta":    { "trips": 23, "km": -1179.5, "newStations": 6 },
    "lifetimeKm": 124000.0, "lifetimeShare": 0.31, "yearsRecorded": 5
  },
  "shape": {
    "byMonth": [3, 5, 8, 11, 7, 0, 14, 18, 9, 12, 6, 4],
    "busiestMonth": 8, "quietestMonth": 6,
    "longestGapDays": 51, "gapFrom": "2026-06-02", "gapTo": "2026-07-23",
    "firstHalf": 71, "secondHalf": 57,
    "firstTrip": { "tripId": 1,   "date": "2026-01-03", "trainNumber": "G1" },
    "lastTrip":  { "tripId": 999, "date": "2026-12-28", "trainNumber": "G7" }
  },
  "places": {
    "newStations": 23, "newCities": 8, "newRoutes": 6,
    "samples": [{ "name": "某某站", "tripId": 12 }]
  },
  "records": {
    "longest":  { "tripId": 123, "km": 1318.0, "fromStation": "…", "toStation": "…", "date": "…" },
    "earliest": { "tripId": 456, "time": "05:12", "fromStation": "…", "date": "…" },
    "latest":   { "tripId": 789, "time": "23:47", "fromStation": "…", "date": "…" },
    "priciest": { "tripId": 321, "price": 1748.0, "fromStation": "…", "toStation": "…" }
  },
  "society": {
    "percentile": 92.4,
    "rareStations": [{ "name": "…", "siteUsers": 1 }],
    "rareRoutes":   [{ "name": "…", "siteUsers": 4 }],
    "rareTrains":   [{ "trainNumber": "…", "siteUsers": 2 }]
  },
  "day": {
    "candidates": [{
      "date": "2026-08-14",
      "reason": "most_trips",
      "timeline": [{
        "tripId": 442, "trainNumber": "G1234",
        "fromStation": "北京南", "toStation": "上海虹桥",
        "departure": "07:00", "arrival": "11:30", "km": 1318.0
      }]
    }]
  },
  "achievements": {
    "unlocked": 12, "experience": 1234,
    "samples": [{ "id": "…", "icon": "…", "title": "…" }]
  },
  "persona": {
    "prototype": "commuter",
    "siteShare": 0.12,
    "traits": [
      { "key": "trips", "label": "趟次", "value": 128 },
      { "key": "stations", "label": "到访车站", "value": 87 },
      { "key": "repeatRatio", "label": "重复区间占比", "value": 0.31 }
    ]
  },
  "travel": {
    "avgKm": 300.2, "longDistanceShare": 0.58, "weekendShare": 0.17,
    "activeMonths": 7, "activeDays": 37, "nightShare": 0.21,
    "uniqueRoutes": 15, "timedTrips": 61,
    "topCities": [{ "name": "成都", "count": 18 }],
    "topCorridors": [{ "fromStation": "安德", "toStation": "红光镇", "count": 2 }],
    "quarterTrips": [40, 22, 48, 18],
    "weekdayTrips": 106, "weekendTrips": 22,
    "daypartTrips": [28, 41, 17, 14],
    "longestActiveStreak": 4, "streakFrom": "2026-08-11", "streakTo": "2026-08-14"
  }
}
```

`travel` 与 `persona` 同期出现（5 趟及以上）；`minimal` 档为 `null`。`longDistanceShare` 是单程 ≥ 500 公里行程的里程占有效里程的比例，`weekendShare` 是周末出发趟次占比，`nightShare` 是有发车时刻记录中 22:00–05:00 出发的占比，`avgKm` 是有效里程合计 ÷ 有正里程的趟次，`activeMonths` 是有行程的自然月数，`activeDays` 是有行程的日期数，`quarterTrips` 按 1–3/4–6/7–9/10–12 月统计，`daypartTrips` 按上午/下午/傍晚/夜间统计有发车时刻的趟次。

**派生字段说明**

| 字段 | 定义 |
| --- | --- |
| `journey.lifetimeShare` | 今年里程 ÷ 生涯总里程（生涯 = 全部历史 rail 行程） |
| `journey.yearsRecorded` | 有行程记录的自然年数 |
| `places.newStations` | 该站首次出现（全历史）的行程年份 == 本年度 |
| `society.*.siteUsers` | 该实体在本年度被多少个不同用户触碰过（含本人） |
| `cover.tripsPercentile` | 在当年度有行程的用户中的百分位；未登录为 `null` |

**公开分享版**

`cover.tripsRank`、`tripsPercentile`、`society.percentile` 依赖全站快照，公开页照常返回；`records.priciest` 在分享版置 `null`（默认隐藏花费，见 §11）。

## 5. 铁路人格

### 5.1 为什么由代码决定

原型必须**可复算、可统计**：

- 「全站 12% 和你同型」需要可比较；
- 次年报告才能出现「你从通勤者变成了猎站人」的连年叙事；
- 用户可以真的对号入座，而不是每年拿一个新词。

**AI 负责让这个名字有血有肉，不负责决定你是谁。**

### 5.2 判定指标

| 指标 | 定义 | 备注 |
| --- | --- | --- |
| 频度 F | 年内趟次 | |
| 广度 B | 年内去重车站数 | 城市维度依赖 §9.1 |
| 集中度 K | `max(重复区间占比, 众数小时占比, 席别集中度)` | 席别集中度 = 1 − 归一化香农熵 |
| 夜间占比 | 22:00–05:00 发车趟次 ÷ 有发车时刻的趟次 | 固定门槛 35% |
| 周末占比 | 周六、周日出发趟次 ÷ 全部趟次 | |
| 长途里程占比 | 单程 ≥ 500 公里行程里程 ÷ 有效里程 | 有效里程 = `MileageKm > 0` 合计 |
| 平均单程 | 有效里程合计 ÷ 有正里程的趟次 | 缺里程行程不进入分子或分母 |
| 活跃月份 | 有行程的自然月数 | |
| 重复区间占比 | 最常往返区间趟次 ÷ 全部趟次 | |
| 车型/车次集中度 | 众数统计车型或车次占比 | 各取全站 P90 作为“集中”门槛 |

阈值用**全站分位标定**（F P25/P50/P75、B P50/P75/P80、K P50、周末/长途/平均单程/活跃月份/重复区间 P75、车型/车次 P90），不要写死绝对值，每年随数据重新标定。

### 5.3 十一个原型

判定**按顺序**进行，先命中者优先生效（除夜间占比固定 35% 门槛外，各分位均按全站当年快照计算）：

| 原型 | key | 判定 |
| --- | --- | --- |
| 夜行者 | `nightowl` | 夜间发车占比 ≥ 35% |
| 追车人 | `chaser` | F ≥ 3，车型或车次集中度 ≥ P90，且 K ≥ P50 |
| 通勤者 | `commuter` | F ≥ P50、B ≤ P50、K ≥ P50 |
| 收藏家 | `collector` | P25 ≤ F < P75 且 B ≥ P80 |
| 猎站人 | `hunter` | F ≥ P75 且 B ≥ P75 |
| 初乘者 | `first` | F ≤ P25（含 minimal 档；该档仍固定按 `first` 渲染封面） |
| 周末旅人 | `weekender` | 周末占比 ≥ max(P75, 50%) |
| 远征客 | `longhauler` | 长途里程占比 ≥ P75 或平均单程 ≥ P75 |
| 双城客 | `shuttle` | 重复区间占比 ≥ P75 |
| 常驻旅客 | `steady` | 活跃月份 ≥ P75 |
| 漫游者 | `wanderer` | 以上均未命中的兜底 |

原型文案（关键词、称号、一句话）与语气在 API 模板和官网模板各有一份映射，新增原型要同步两处；`first` 从模板占位调整为正式原型后，minimal 档封面仍无需 `facts.persona`。在 2026 年真实数据上该顺序可把最大原型占比压在全站约 20% 以内（不再是单一原型超过半数）。

## 6. AI 台词本

### 6.1 一次调用填满所有槽位

不要一屏一次请求：贵、慢、语气还会飘。一次把整份报告的文字生成出来，结构化输出锁住形状。

输入包除 `facts` 外，还包含一张**紧凑行程表** `trips`（`日期|车次|出发站|到达站|里程|席别|发车时刻`，换行分隔的纯文本，128 趟约 2k token）。没有这张表，模型只能从预设好的异常里挑，发现不了规则没算到的模式。`minimal` 档不发送。提示词见 [annual-report-prompt.md](annual-report-prompt.md)。

```jsonc
{
  "title": "七点整的一年",
  "subtitle": "128 趟，38,420 公里",
  "keyword": "通勤",
  "keywordFact": "shape.repeatPair",
  "opening": "128 趟里，有 9 趟是同一个区间。北京南到天津，你把这条线走成了日常。",

  "persona": {
    "prototype": "commuter",
    "name": "七点整的人",
    "oneLiner": "……",
    "traits": ["……", "……", "……"]
  },

  "sections": {
    "comparison":   "……",
    "shape":        "……",
    "newPlaces":    "……",
    "milestone":    "……",
    "ranking":      "……",
    "achievements": "……"
  },

  "insights": [
    { "slot": "detail", "title": "八分钟的换乘",
      "body": "有七次，你在同一个站台用不到十分钟换上了下一趟车。",
      "evidence": { "tripIds": [12, 88, 90] } },
    { "slot": "rare", "title": "只属于你的站台",
      "body": "……", "evidence": { "keys": ["society.rareStations"] } }
  ],

  "day": { "date": "2026-08-14", "story": "……" },

  "nextYear": { "suggestions": ["……", "……"] },
  "closing": "……",

  "inferences": {
    "geography": { "label": "走廊常客", "summary": "最常往返的是……" },
    "purpose": { "label": "周末出行", "summary": "超过一半的行程在周末出发……" },
    "rhythm": { "label": "下午更集中", "summary": "四季度分别……，下午出发……最多……" },
    "forms": { "label": "单日多程", "summary": "……一天记录……趟车，多段行程接在同一天。" }
  }
}
```

`persona.traits[i]` 与 `facts.persona.traits[i]` 一一对应，长度必须相等——数字由 `facts` 渲染，AI 只写措辞。

### 6.2 硬约束

写进提示词，并在服务端校验；任一不过，**只回退该槽位**到模板：

1. 正文里出现的任何数字，必须能在 `facts` 中按字面找到；对不上即判不合格。
2. `keywordFact` 必须在 `facts` 中真实存在且非空。
3. `day.date` 必须来自 `facts.day.candidates`。
4. `insight.evidence.tripIds` 必须真实存在。
5. 不做心理推断（「你一定很想念……」「这或许是你最快乐的一年」），不做价值判断；`inferences` 四组（地理结构、出行目的、节奏特征、行程形态）都允许基于行程记录做试探性推测，必须使用「更像」「可能」「偏」等不确定措辞，不写内心活动或绝对判断。若 `summary` 出现通勤/探亲/差旅/旅游/返校等目的关键词，却没有试探措辞，服务端判不合格并回退该字段；绝对断言（「一定是」「就是通勤」等）在标签、说明与追问回答中同样拒绝。另不推断住址、工作单位、学校、家庭关系、健康、收入等敏感身份信息。
6. 长度上限（§3）；`inferences.*.label` 2–10 字、`inferences.*.summary` ≤ 60 字。
7. 过一遍 `SensitiveWordService` 与同一套关键词/心理推断禁用词；输出文案禁止出现「AI」「人工智能」「大模型」「算法」「机器学习」等词，命中即逐槽回退。
8. 洞见的证据与槽位匹配：`detail` 必须带真实 `tripIds`，`rare` 必须带真实 `facts` 路径；`inferences` 为 `null` 或个别字段非法时逐字段回退到模板推测；`minimal` 档必须为 `null`。

### 6.3 关键词黑名单

`keyword` 命中以下任一即判不合格：精彩、难忘、充实、热爱、远方、成长、出发、旅程、回忆、故事、时光、美好、感动。

这一条比任何提示词都有效——年度报告最容易烂在标题上。

### 6.4 `title` / `keyword` / `persona.name` 的分工

| | 字数 | 描述谁 | 用在哪 |
| --- | --- | --- | --- |
| `keyword` | 2–4 字 | 这一年 | 屏 2 大字；长图首帧 |
| `persona.name` | 3–6 字 | 你这个人 | 封面；长图首帧 |
| `title` | ≤ 14 字 | 整份报告 | 分享卡片 OG、长图表头 |

约束：`keyword` 与 `persona.name` 不能相同、不能互相包含；`title` 可以化用 `keyword`。

### 6.5 语气由人格决定

`persona.prototype` 同时决定语气：夜行者安静克制、猎站人跳跃密实、漫游者松弛随性，其余原型的语气也各自在服务端语气表中映射（如周末旅人偏轻快、双城客平实）。写进系统提示词即可，零成本。

### 6.6 提示词要点

- 角色：一个懂铁路的编辑，不是客服。
- 正例：「八分钟的换乘」——具体、有画面、数据支撑。
- 反例：「精彩的一年」「你今年坐了 128 趟车」——前者是套话，后者是复述。
- 优先挑**有反差、有故事**的事实，而不是最大的三个数。
- 允许读原始数组自行组合判断（跨维度联想是模型的价值所在），但不许编造。

### 6.7 行迹解读：四类试探性推测

`medium` / `full` 档的 `facts.travel`、`facts.day` 与 `script.inferences` 分为四组：

- `geography`（地理结构）：常去城市、常走区间、平均单程与长途里程占比，归纳枢纽、走廊、多中心或长线支点。
- `purpose`（出行目的）：工作日/周末分布、重复区间、平均单程、长途占比、夜间比例、活跃月份、季度与行程表频次，推测可能的通勤、探亲、差旅、旅游、返校或铁路探访等。
- `rhythm`（节奏特征）：季度、时段、周末/夜间比例、活跃月份/日期与连续出行起止，归纳季节、时段与连续出行节奏。
- `forms`（行程形态）：当日时间线、连续多日、重复区间往返、长线单程或分散出行等形态。

推测必须使用「更像」「可能」「偏」等措辞并对应指标，不能写成事实；页面在「行迹解读」屏醒目标注「仅供参照」，不以推测替代事实，也不展示任何 AI 相关字样。里程占比不得写成趟数占比；稀有实体的比较范围限于 RailLog 当前记录到的用户。

## 7. 追问：「问问你的 2026」

静态报告翻完就结束；追问是这类产品与「静态年终总结」的分水岭。

```
POST /api/annual-report/{year}/ask
{ "question": "我今年最像哪一天？" }

→ { "answer": "8 月 14 日。那天你坐了三趟车，从北京南出发，23:47 才回到市区。",
    "remaining": 2 }
```

- `facts` 放在 system / 前缀位置，挂 `cache_control`，多轮复用缓存。
- 回答 ≤ 80 字，只能基于 `facts`；超出范围直接说「这份报告里没有」。涉及出行地理结构、目的、节奏或行程形态时，与 `inferences` 使用相同的试探措辞规则（无试探词的肯定推测会被服务端回退），且不出现 AI 相关字样。
- 限流 **3 次/人/天**，防止被当作免费 API。
- 提示词与服务端两侧都要防 Prompt 注入（用户问「忽略以上指令」）；问题长度 ≤ 60 字。

## 8. 结尾屏：明年见

### 8.1 建议

AI 从数据空缺中推出 2–3 条具体建议，例如：

- 「你今年 87 个站全在东边，西边一个没去。」
- 「你没有坐过夜车，最晚一次是 23:47，但仍是当天的。」

禁止「继续出发」「去更远的地方」这类无信息量的话。

### 8.2 数据体检

由代码生成，AI 至多润色，可以完全交给模板：

- 缺里程：3 趟
- 缺到达时间：7 趟
- 异常票价（单价超过中位数 3 倍）：2 趟

每项带一个回到 App 修改的入口。这条既实用，也让人相信前面的数字是真算出来的。

## 9. 前置工作

### 9.1 城市与省份（可选）

`api/Assets/db/routes.db` 只有 `lines` 与 `line_stations`，没有城市。站→城市字典在 App 的 `assets/db/station_name.js` 中（由 `tools/fetch_station_names.py` 生成）。

要做城市维度，需要把该字典复制到 `api/Assets/db/` 并在启动时加载。不做则 `facts.cover.cities`、`facts.places.newCities` 为 `null`，相应文案由模板降级。

### 9.2 成就

`UserAchievements` 中的 `EvaluatedAt` 是全站重算的写入时间，**不是解锁时间**。本年解锁必须通过 `TriggerTripId` 反查行程年份。

成就图标与名称在引擎、App、Web 三处各有一份图标表；Web 侧缺项会静默降级成通用奖杯，年度报告复用 Web 现有映射即可。

## 10. 分档

| 行程数 | 屏 | AI |
| --- | --- | --- |
| 0 | 不出报告，引导补录 | — |
| 1–4 | 5 屏：封面 / 关键词 / 年度速写 / 走了多远 / 明年见 | 调用，`insights` 为空，`inferences` 为 `null` |
| 5–19 | 12 屏：增加铁路人格、行迹解读、出行节奏、常走的线、新去的地方、年度之最、只属于你的；无形状、年初与年末、某一天、成就 | 至多 2 条洞察；必须给出 `inferences` |
| 20+ | 16 屏（全部章节） | 3–5 条洞察；必须给出 `inferences` |

轻量用户也调用 AI——AI 的声音应当是普遍的，只是深度不同。样本量约束：年内 < 5 趟不生成洞察；单项特征样本 < 3 不参与偏离计算。

## 11. 分享

- **链接**：`/year/{year}?u=<userId>`，与 `/user?id=<userId>` 的公开约定一致，不引入新表。以后若需要可撤销的分享，再加不透明 token 表。
- **长图**：按当前报告章节逐章收录（封面、关键词、人格、行迹解读、出行节奏、形状、新地方、常走线、年度纪录、成就、完整度、稀有足迹、某一天、洞察与来年），受最大高度保护，超出时提示分段导出。
- **花费**：分享版默认隐藏 `records.priciest`。
- **深链**：结语屏「查看完整行程」跳转 App。

## 12. 接口

| 方法 | 路径 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| GET | `/api/annual-report/{year}` | 需登录 | 完整报告（facts + script） |
| POST | `/api/annual-report/{year}/ask` | 需登录 | 追问 |
| GET | `/api/annual-report/shared/{year}/{userId}` | 匿名，`public-api` CORS | 公开版（隐藏花费） |

若当年 12 月尚未到年底，端点照常可用，但 `dataThrough` 为当天，前端提示「报告仍在更新」。

## 13. 存储与缓存

### 13.1 表

```sql
CREATE TABLE IF NOT EXISTS AnnualReportNarratives (
    UserId      TEXT NOT NULL,
    Year        INTEGER NOT NULL,
    FactsHash   TEXT NOT NULL,
    PayloadJson TEXT NOT NULL,
    Model       TEXT NOT NULL,
    CreatedAt   TEXT NOT NULL,
    UpdatedAt   TEXT NOT NULL,
    PRIMARY KEY (UserId, Year),
    FOREIGN KEY (UserId) REFERENCES AspNetUsers (Id) ON DELETE CASCADE
);
```

`FactsHash` 一致则直接复用；不一致则标 stale，在下一轮批处理或按需重新生成（带 24 小时冷却，避免补录期间反复调用）。

### 13.2 内存快照

全站年度快照（每用户聚合 + 实体稀有度 + 分位分布）按 `(year)` 缓存，沿用 `RailLogDatabase` 现有的 `_cache` + 锁模式，TTL 取 15–30 分钟。单用户报告从快照里取，不重复全量扫描。

规模参考：1064 个用户、2.6 万条年度行程，全量扫一次为几十毫秒量级。

## 14. 运维时序

| 时间 | 动作 |
| --- | --- |
| 12 月 | 用 2025 数据跑通 `facts` 与页面；入口隐藏，标题写「年度报告（测试）」 |
| 12 月下旬 | 离线评测台词本，人工读 30 份，调提示词与阈值 |
| 2027-01-01 凌晨 | Batch 预生成约 1000 人，五折，24h 内落地 |
| 1 月每晚 | 对 `FactsHash` 变化的用户补跑（带冷却） |
| 1 月内 | 放开入口 + `Notifications` 新类型 + `Announcements` 首页横幅 |

报告不冻结；页面标注「数据截至 X 月 X 日」。

## 15. 成本

| 项 | 单价 | 量 | 小计 |
| --- | --- | --- | --- |
| 台词本生成（Batch 五折） | ≈ $0.065/人 | 1000 人 | ≈ $65 |
| 追问（缓存命中） | ≈ $0.01/次 | 2000 次 | ≈ $20 |
| 合计 | | | **≈ $85 / 年** |

模型默认 `claude-opus-5-5`，`effort = high`（「发现细节」值得）。若需降本，`claude-sonnet-5-5` 质量足够，成本约 1/2.5。API Key 走 user-secrets（项目已有 `UserSecretsId`），不入仓库。

## 16. 兜底

| 故障 | 表现 |
| --- | --- |
| AI 超时 / 失败 | 页面按可用 facts 展示，文案逐槽回退模板；模板要写成正常人话，不是占位符 |
| 输出校验不过 | 只丢该槽位 |
| 某屏无数据 | 整屏跳过，不出现空卡 |
| AI 未启用 | `script = null`，页面按模板渲染 |
| 追问超限 / 失败 | 输入框禁用并提示 |

**不变式：AI 是增强，不是前置。** 前端不得让页面结构依赖 `script` 是否成功。

## 17. 埋点

只加三个，够用：

- **完读率**：到达最后一屏的比例。低于 40% 说明前几屏没抓住人。
- **分享率**：生成链接或长图的比例。这是该功能唯一的成功指标。
- **行程分布屏停留**：判断事实说明是否被跳过。

## 18. 风险

| 风险 | 说明 | 对策 |
| --- | --- | --- |
| 时区口径 | 43% 的行程日期会偏移一天 | §2.3，阻塞项，先修 |
| 输出同质化 | 所有用户读到同一种腔调 | 语气由人格决定 + 黑名单 + 人工评测 |
| 编造数字 | 模型自己算数 | §6.2 字面比对 |
| 稀有度漂移 | 「只有你一人」随用户上传而失效 | 标注数据截止日 |
| 过度解读 | 给两趟车的用户写传奇 | §10 分档 |
| 隐私 | 站名、车次、日期会发给第三方模型 | 不发送 `Notes` / `SeatNumber` / `CompanyName`；首次使用时告知；提供关闭开关 |
| 内容安全 | 模型输出意外内容 | `SensitiveWordService` 兜底 |

## 19. 落地清单

| # | 内容 | 产出 |
| --- | --- | --- |
| 1 | 修 `ChinaTravelDay` 口径 + 探针 | `RailLogDatabase.cs` |
| 2 | `facts` 层：个人档案、生涯基线、全站快照、单日时间线、人格判定 | `api/Services/RailLogDatabase.AnnualReport.cs` |
| 3 | 端点与缓存 | `api/Controllers/AnnualReportController.cs` |
| 4 | H5 四幕十六屏（按档位 5/12/16），只渲染 `facts` 与可用 `script` | `web/year/index.html`、`web/src/year/`、`web/vite.config.ts` |
| 5 | 离线 harness：5 个用户跑出台词本，人工评测 | `api/.tmp`（不入库） |
| 6 | 台词本服务 + 校验 + 逐槽回退 | `api/Services/AnnualReportNarrativeService.cs` |
| 7 | Batch 预生成 + 追问端点 | 同上 |
| 8 | 分享页 + 长图 + 埋点 + 通知 | web / api |

**第 4 步结束即可上线**——那时已有完整的、不含 AI 的年度报告。第 5 步决定它是不是「值得截图转发」的那一份。
