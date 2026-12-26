# 年度出行报告

年度报告由 API 计算按年份的事实，再按档位返回给官网 `/year` 页面。事实与文案均只基于当年的铁路行程；个人报告需要登录，分享页免登录但隐藏花费且不触发生成。

## 获取个人年度报告

<Badge type="tip" text="GET" /> `/api/annual-report/{year}`

需要 `Authorization: Bearer <token>`。`year` 为 1900 到当前年份的四位年份；该用户在所选年份没有铁路行程时返回 `404`。

### 响应示例

```json
{
  "year": 2026,
  "generatedAt": "2026-12-26T20:17:54+08:00",
  "dataThrough": "2026-12-26",
  "userId": "50dfddc57de742f3b22d8ae74df7f9a1",
  "stale": false,
  "facts": {
    "cover": { "trips": 299, "km": 21413.2, "stations": 105, "cities": 43, "tripsRank": 1, "totalUsers": 1062, "tripsPercentile": 100 },
    "journey": { "prev": { "trips": 119, "km": 4717, "newStations": 47 }, "delta": { "trips": 180, "km": 16696.2, "newStations": 33 }, "lifetimeKm": 27090.2, "lifetimeShare": 0.79, "yearsRecorded": 4 },
    "shape": { "byMonth": [25, 26, 10, 7, 14, 15, 81, 52, 17, 37, 15, 0], "busiestMonth": 7, "quietestMonth": 12 },
    "persona": { "prototype": "hunter", "siteShare": 0.198, "traits": [] },
    "travel": {
      "avgKm": 289.4, "longDistanceShare": 0.58, "weekendShare": 0.17,
      "activeMonths": 12, "activeDays": 37, "nightShare": 0.21, "uniqueRoutes": 96,
      "topCities": [{ "name": "成都", "count": 152 }],
      "topCorridors": [{ "fromStation": "青白江东", "toStation": "成都东", "count": 76 }],
      "quarterTrips": [58, 33, 115, 68],
      "weekdayTrips": 248, "weekendTrips": 51,
      "daypartTrips": [42, 71, 36, 25], "timedTrips": 174,
      "longestActiveStreak": 6, "streakFrom": "2026-07-01", "streakTo": "2026-07-06"
    }
  },
  "script": {
    "title": "2026 年，299 趟车",
    "keyword": "猎站",
    "persona": { "prototype": "hunter", "name": "探站者", "oneLiner": "线路在地图上延伸，你总想到下一站看看。", "traits": [] },
    "opening": "……",
    "sections": {},
    "insights": [],
    "day": null,
    "nextYear": { "suggestions": [] },
    "closing": "……",
    "inferences": {
      "geography": { "label": "成都为轴，长线外扩", "summary": "……" },
      "purpose": { "label": "通勤打底，探线为峰", "summary": "……" },
      "rhythm": { "label": "工作日更集中", "summary": "……" },
      "forms": { "label": "单日多程", "summary": "……" }
    }
  }
}
```

`facts` 按当年铁路行程数分档：1–4 趟只返回 `cover`、`journey`、`health`；5–19 趟增加 `places`、`records`、`society`、`persona`、`travel`；20 趟及以上再增加 `shape`、`day`、`achievements`。`travel` 汇总有正里程行程的平均单程、500km+ 长途里程占比、周末出发占比、已知发车时间中的夜间占比、活跃月份、有行程记录的日期数、时段/季度分布、连续出行天数、常去城市与常走区间，供官网描述行程分布；`inferences` 可据此对地理结构、出行目的、节奏特征与行程形态做试探性推测（`minimal` 档 `travel` 为 `null`）。`dataThrough` 为数据截止日期（当年为今天，往年为该年 12 月 31 日）；`stale` 表示事实哈希已变化但仍在冷却期内、复用了旧文案。

人格原型按全站分位标定为 11 种：`nightowl`、`chaser`、`commuter`、`collector`、`hunter`、`first`、`weekender`、`longhauler`、`shuttle`、`steady`、`wanderer`。

AI 未启用时 `script` 为 `null`，官网使用同一套模板规则渲染（包括按 `facts.travel` 与 `facts.day` 生成的模板 `inferences`）。`script.inferences` 包含 `geography`、`purpose`、`rhythm`、`forms` 四组 `{ label, summary }`（分别对应地理结构、出行目的、节奏特征、行程形态；标签 2–10 字、说明 ≤ 60 字），均为试探性推测，必须使用「更像」「可能」「偏」等措辞；服务端对绝对断言、缺少试探措辞的目的关键词以及「AI」「人工智能」「大模型」「算法」等字样做校验，不合格字段回退模板文案。官网在「行迹解读」屏标注「仅供参照」并展示四组解读与 `detail` 洞察（含原行程链接），`rare` 洞察展示在「只属于你的」屏；旧缓存缺少字段或字段校验失败时，官网按字段回退到模板文案。`facts.records.priciest` 仅在个人报告里存在，不会出现在分享接口和传给 AI 的事实里。

## 如何回答“问问这一年”

<Badge type="tip" text="POST" /> `/api/annual-report/{year}/ask`

需要登录。请求体：

```json
{ "question": "我今年最像哪一天？" }
```

- `question` 去除首尾空白后 1–60 个字；不含敏感词。
- 每人每日最多 3 次（按用户、年份和当天日期计数）；生成失败会退回次数。
- 成功返回 `{ "answer": "……", "remaining": 2 }`；次数用尽返回 `429` 与 `{ "answer": "今天的 3 次追问已用完，明天再来。", "remaining": 0 }`；AI 未启用或调用失败返回 `503`。
- 回答不编造事实、不做心理推断或价值判断；数字必须能在报告事实或当年行程表中找到，否则回退为「这份报告里没有这方面的数据。」。涉及出行地理结构、目的、节奏或行程形态时，可基于事实做试探性推测，需使用「更像」「可能」「偏」等措辞，出现 AI 相关字样或缺少试探措辞同样回退。

## 公开分享页

<Badge type="tip" text="GET" /> `/api/annual-report/shared/{year}/{userId}`

无需认证，支持 `public-api` CORS。只读取已保存且事实哈希一致的文案，不会匿名触发 AI 生成；返回的 `facts.records.priciest` 为 `null`。私密信息（邮箱、用户资料）不会出现在响应中。

## 上报互动事件

<Badge type="tip" text="POST" /> `/api/annual-report/events`

允许匿名，已登录时自动记录用户 ID。请求体：

```json
{ "year": 2026, "event": "complete", "valueMs": null }
```

`event` 可为 `complete`、`share_link` 或 `share_image`。
