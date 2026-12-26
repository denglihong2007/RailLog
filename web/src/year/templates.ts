import type {
  AnnualDayFacts,
  AnnualInsight,
  AnnualReportFacts,
  AnnualReportScript,
  AnnualScriptInferences,
  AnnualTravelFacts,
} from './types'

interface PrototypeCopy {
  keyword: string
  name: string
  oneLiner: string
}

const prototypeCopy: Record<string, PrototypeCopy> = {
  nightowl: { keyword: '夜车', name: '夜行者', oneLiner: '你的记录里，夜间出发占了不小比重。' },
  chaser: { keyword: '追车', name: '追风者', oneLiner: '相同车次或车型，在你的记录里反复出现。' },
  commuter: { keyword: '通勤', name: '早八人', oneLiner: '相似区间或时段，在你的记录里多次出现。' },
  hunter: { keyword: '猎站', name: '探站者', oneLiner: '这一年记录覆盖了不少不同车站。' },
  collector: { keyword: '收藏', name: '集票人', oneLiner: '这一年的乘车记录，留下了清晰轨迹。' },
  wanderer: { keyword: '漫游', name: '闲逛客', oneLiner: '路线分布较分散，暂时看不出单一主线。' },
  first: { keyword: '初乘', name: '新乘客', oneLiner: '你的铁路记录，从这一年真正开始。' },
  weekender: { keyword: '双休', name: '周末旅人', oneLiner: '你的记录中，周末出发占比较高。' },
  longhauler: { keyword: '远行', name: '远征客', oneLiner: '长距离行程在全年里程中占比较高。' },
  shuttle: { keyword: '往返', name: '双城客', oneLiner: '有一段区间在记录中多次往返。' },
  steady: { keyword: '节律', name: '常驻旅客', oneLiner: '出行记录分布在多个时段，节奏相对稳定。' },
}

export const prototypeLabels: Record<string, string> = {
  nightowl: '夜行型',
  chaser: '追车型',
  commuter: '通勤型',
  hunter: '猎站型',
  collector: '收藏型',
  wanderer: '漫游型',
  first: '初乘型',
  weekender: '周末型',
  longhauler: '远征型',
  shuttle: '双城型',
  steady: '规律型',
}

export function formatNumber(value: number, digits = 1): string {
  return new Intl.NumberFormat('zh-CN', {
    minimumFractionDigits: 0,
    maximumFractionDigits: digits,
  }).format(value)
}

export function formatPercent(ratio: number): string {
  return `${formatNumber(ratio * 100, 1)}%`
}

export function formatDateLabel(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value)
  if (!match) return value
  return `${Number(match[2])}月${Number(match[3])}日`
}

export function formatDateShort(value: string): string {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value)
  if (!match) return value
  return `${Number(match[2])}/${Number(match[3])}`
}

export function tierOf(trips: number): 'minimal' | 'medium' | 'full' {
  if (trips <= 4) return 'minimal'
  if (trips < 20) return 'medium'
  return 'full'
}

export function hasRecords(facts: AnnualReportFacts): boolean {
  const records = facts.records
  if (!records) return false
  return Boolean(records.longest || records.earliest || records.latest || records.priciest)
}

export function detailInsights(script: AnnualReportScript): AnnualInsight[] {
  return script.insights.filter((item) => item.slot !== 'rare')
}

export function rareInsight(script: AnnualReportScript): AnnualInsight | null {
  return script.insights.find((item) => item.slot === 'rare') ?? null
}

export function rareInsights(script: AnnualReportScript): AnnualInsight[] {
  return script.insights.filter((item) => item.slot === 'rare')
}

export function selectedDayCandidate(facts: AnnualReportFacts, script: AnnualReportScript) {
  const dayFacts: AnnualDayFacts | null = facts.day
  if (!dayFacts || dayFacts.candidates.length === 0) return null
  const chosen = dayFacts.candidates.find((item) => item.date === script.day?.date)
  return chosen ?? dayFacts.candidates[0]
}

export function dayStory(facts: AnnualReportFacts, script: AnnualReportScript): string {
  if (script.day?.story) return script.day.story
  const candidate = selectedDayCandidate(facts, script)
  if (!candidate) return ''
  return templateDayStory(facts.day!, candidate.date)
}

function templateDayStory(day: AnnualDayFacts, date: string): string {
  const candidate = day.candidates.find((item) => item.date === date) ?? day.candidates[0]
  if (!candidate) return `${date} 这一天，你坐上了火车。`
  const timeline = candidate.timeline
  if (!timeline || timeline.length === 0) return `${date} 这一天，你坐上了火车。`
  const first = timeline[0]
  const last = timeline[timeline.length - 1]
  if (!first || !last) return `${date} 这一天，你坐上了火车。`
  if (timeline.length === 1) {
    return `${date} 这一天，你坐了 1 趟车：${first.fromStation} 到 ${first.toStation}。`
  }
  return `${date} 这一天，你坐了 ${timeline.length} 趟车，从 ${first.fromStation} 到 ${last.toStation}。`
}

export function buildTemplateScript(facts: AnnualReportFacts, year: number): AnnualReportScript {
  const trips = facts.cover?.trips ?? 0
  const tier = tierOf(trips)
  const prototype = facts.persona?.prototype ?? (tier === 'minimal' ? 'first' : 'wanderer')
  const copy = prototypeCopy[prototype] ?? prototypeCopy.wanderer ?? {
    keyword: '漫游',
    name: '闲逛客',
    oneLiner: '路线分布较分散，暂时看不出单一主线。',
  }
  const keywordFact = facts.shape?.repeatPair ? 'shape.repeatPair' : 'cover.trips'
  const opening = facts.shape?.repeatPair
    ? `这 ${trips} 趟车走了 ${formatNumber(facts.cover?.km ?? 0)} 公里，其中 ${facts.shape.repeatPair.count} 趟走在同一条区间上。`
    : `${trips} 趟车，${formatNumber(facts.cover?.km ?? 0)} 公里，走过 ${facts.cover?.stations ?? 0} 个车站。${year} 年的铁路线，就从这里展开。`
  const firstDay = facts.day?.candidates[0]

  return {
    title: `${year} 年，${trips} 趟车`,
    subtitle: `${trips} 趟，${formatNumber(facts.cover?.km ?? 0)} 公里`,
    keyword: copy.keyword,
    keywordFact,
    opening,
    persona: {
      prototype,
      name: copy.name,
      oneLiner: copy.oneLiner,
      traits: templateTraits(facts, trips),
    },
    sections: {
      comparison: templateComparison(facts),
      shape: templateShape(facts),
      newPlaces: templatePlaces(facts),
      milestone: templateMilestone(facts),
      ranking: templateRanking(facts),
      achievements: templateAchievements(facts),
    },
    insights: templateInsights(facts, tier),
    day: facts.day && firstDay
      ? {
          date: firstDay.date,
          story: templateDayStory(facts.day, firstDay.date),
        }
      : null,
    nextYear: { suggestions: templateSuggestions(facts) },
    closing: `这就是你的 ${year} 年。明年见，下一趟车还在路上。`,
    inferences: templateInferences(facts),
  }
}

function clipText(value: string, maxLength: number): string {
  const chars = Array.from(value)
  return chars.length <= maxLength ? value : chars.slice(0, maxLength).join('')
}

export function templateInferences(facts: AnnualReportFacts): AnnualScriptInferences | null {
  const travel = facts.travel
  if (!travel) return null
  return {
    geography: templateGeography(travel),
    purpose: templatePurpose(facts, travel),
    rhythm: templateRhythm(travel),
    forms: templateForms(facts, travel),
  }
}

export function resolveInferences(
  facts: AnnualReportFacts,
  script?: AnnualReportScript | null,
): AnnualScriptInferences | null {
  const template = templateInferences(facts)
  if (!template) return null
  const loaded = script?.inferences as Partial<AnnualScriptInferences> | null | undefined
  return {
    geography: loaded?.geography ?? template.geography,
    purpose: loaded?.purpose ?? template.purpose,
    rhythm: loaded?.rhythm ?? template.rhythm,
    forms: loaded?.forms ?? template.forms,
  }
}

function templateGeography(travel: AnnualTravelFacts) {
  if (travel.longDistanceShare >= 0.7) {
    return {
      label: '长途穿行',
      summary: clipText(
        `单程 500 公里以上的行程占了今年 ${formatPercent(travel.longDistanceShare)} 的里程，长途行程对总里程的贡献较高。`,
        60,
      ),
    }
  }
  const corridor = travel.topCorridors[0]
  if (corridor && corridor.count >= 3) {
    return {
      label: '走廊常客',
      summary: clipText(
        `最常往返的是 ${corridor.fromStation} 到 ${corridor.toStation}，今年走了 ${corridor.count} 趟，这段区间是记录中出现最多的一段。`,
        60,
      ),
    }
  }
  if (travel.topCities.length >= 3) {
    const names = travel.topCities.slice(0, 3).map((item) => item.name).join('、')
    return {
      label: '多城分布',
      summary: clipText(`常出现的城市有 ${names}，行程在不同城市之间铺开。`, 60),
    }
  }
  const topCity = travel.topCities[0]
  if (topCity && travel.avgKm <= 150) {
    return {
      label: '周边慢行',
      summary: clipText(
        `平均单程 ${formatNumber(travel.avgKm, 0)} 公里，常记录于 ${topCity.name} 一带。`,
        60,
      ),
    }
  }
  if (topCity) {
    return {
      label: '沿线往来',
      summary: clipText(
        `常去 ${topCity.name} 一带，平均单程 ${formatNumber(travel.avgKm, 0)} 公里。`,
        60,
      ),
    }
  }
  return { label: '沿线往来', summary: '行程记录沿着重复出现的线路展开。' }
}

function templatePurpose(_facts: AnnualReportFacts, travel: AnnualTravelFacts) {
  if (travel.weekendShare >= 0.5) {
    return {
      label: '周末出行',
      summary: clipText(
        `周末出发占 ${formatPercent(travel.weekendShare)}，更像是把铁路留给休息日的短途或出游。`,
        60,
      ),
    }
  }
  const corridor = travel.topCorridors[0]
  if (corridor && corridor.count >= 3) {
    return {
      label: '规律往返',
      summary: clipText(
        `${corridor.fromStation} 到 ${corridor.toStation} 走了 ${corridor.count} 趟，更像是规律性的通勤或探亲往返。`,
        60,
      ),
    }
  }
  if (travel.longDistanceShare >= 0.6 || travel.avgKm >= 500) {
    return {
      label: '长途出行',
      summary: clipText(
        `500 公里以上行程占 ${formatPercent(travel.longDistanceShare)} 里程，更像专程安排的长途旅行。`,
        60,
      ),
    }
  }
  if (travel.nightShare >= 0.35 && travel.timedTrips >= 3) {
    return {
      label: '夜间出行',
      summary: clipText(
        `夜间出发占 ${formatPercent(travel.nightShare)}，行程更像是夜间车或跨夜安排。`,
        60,
      ),
    }
  }
  if (travel.activeMonths >= 7) {
    return {
      label: '常年出行',
      summary: clipText(
        `有 ${travel.activeMonths} 个月留下乘车记录，铁路更像是稳定的日常出行选择。`,
        60,
      ),
    }
  }
  return {
    label: '随性出行',
    summary: clipText(
      `有记录的出行日共 ${travel.activeDays} 天，分布较散，更像是随性安排。`,
      60,
    ),
  }
}

function templateRhythm(travel: AnnualTravelFacts) {
  const labels = ['上午', '下午', '傍晚', '夜间']
  let topIndex = 0
  for (let index = 1; index < travel.daypartTrips.length && index < labels.length; index++) {
    if ((travel.daypartTrips[index] ?? 0) > (travel.daypartTrips[topIndex] ?? 0)) topIndex = index
  }
  let peakQuarter = 0
  for (let index = 1; index < travel.quarterTrips.length && index < 4; index++) {
    if ((travel.quarterTrips[index] ?? 0) > (travel.quarterTrips[peakQuarter] ?? 0)) peakQuarter = index
  }
  const quarterText = travel.quarterTrips.slice(0, 4).join('/')
  if (travel.timedTrips >= 3 && travel.daypartTrips.length >= 4 && (travel.daypartTrips[topIndex] ?? 0) > 0) {
    const top = labels[topIndex] ?? '上午'
    return {
      label: `${top}更集中`,
      summary: clipText(
        `四季度分别 ${quarterText} 趟，${top}出发 ${travel.daypartTrips[topIndex]} 趟最多；周末占 ${formatPercent(travel.weekendShare)}。`,
        60,
      ),
    }
  }
  const season = ['春季', '夏季', '秋季', '冬季'][Math.min(peakQuarter, 3)] ?? '年内'
  return {
    label: '季节节奏',
    summary: clipText(
      `四季度分别 ${quarterText} 趟，${season}相对密集；周末出发占 ${formatPercent(travel.weekendShare)}。`,
      60,
    ),
  }
}

function templateForms(facts: AnnualReportFacts, travel: AnnualTravelFacts) {
  const firstCandidate = facts.day?.candidates[0]
  if (firstCandidate && firstCandidate.timeline.length >= 2) {
    return {
      label: '单日多程',
      summary: clipText(
        `${formatDateLabel(firstCandidate.date)}，一天记录 ${firstCandidate.timeline.length} 趟车，多段行程接在同一天。`,
        60,
      ),
    }
  }
  if (travel.longestActiveStreak >= 3 && travel.streakFrom && travel.streakTo) {
    return {
      label: '连续多日',
      summary: clipText(
        `最长连续 ${travel.longestActiveStreak} 天有行程（${formatDateLabel(travel.streakFrom)}至${formatDateLabel(travel.streakTo)}），连续出行连成一段。`,
        60,
      ),
    }
  }
  if (travel.avgKm >= 400 || travel.longDistanceShare >= 0.6) {
    return {
      label: '长线单程',
      summary: clipText(
        `平均单程 ${formatNumber(travel.avgKm, 0)} 公里，500 公里以上占 ${formatPercent(travel.longDistanceShare)} 里程，长线单程偏多。`,
        60,
      ),
    }
  }
  const corridor = travel.topCorridors[0]
  if (corridor && corridor.count >= 2) {
    return {
      label: '区间往返',
      summary: clipText(
        `${corridor.fromStation} 到 ${corridor.toStation} 走了 ${corridor.count} 趟，往返同一区间是明显形态。`,
        60,
      ),
    }
  }
  return {
    label: '分散出行',
    summary: clipText(
      `${travel.activeDays} 个出行日里记录了 ${facts.cover?.trips ?? 0} 趟车，行程更像是分散在不同日期。`,
      60,
    ),
  }
}

function templateTraits(facts: AnnualReportFacts, trips: number): string[] {
  if (!facts.persona || facts.persona.traits.length === 0) {
    return [
      `一年坐了 ${trips} 趟车`,
      `到访 ${facts.cover?.stations ?? 0} 个车站`,
      '刚刚起步的一年',
    ]
  }
  return facts.persona.traits.map((trait) => {
    if (trait.key === 'trips') return `一年坐了 ${formatNumber(trait.value, 0)} 趟车`
    if (trait.key === 'stations') return `到访 ${formatNumber(trait.value, 0)} 个车站`
    if (trait.key === 'repeatRatio') return `最常走的区间占 ${formatPercent(trait.value)}`
    return `${trait.label} ${formatNumber(trait.value)}`
  })
}

function templateComparison(facts: AnnualReportFacts): string {
  const journey = facts.journey
  if (journey?.prev && journey.delta) {
    const delta = journey.delta
    const trips = delta.trips === 0 ? '乘车趟数与去年持平' : delta.trips > 0 ? `比去年多坐 ${delta.trips} 趟车` : `比去年少坐 ${-delta.trips} 趟车`
    const km = delta.km === 0 ? '总里程持平' : delta.km > 0 ? `总里程多 ${formatNumber(delta.km)} 公里` : `总里程少 ${formatNumber(-delta.km)} 公里`
    return `${trips}，${km}。`
  }
  return `已记录 ${journey?.yearsRecorded ?? 1} 年；今年的 ${facts.cover?.trips ?? 0} 趟行程，为这份记录添上新一页。`
}

function templateShape(facts: AnnualReportFacts): string {
  const shape = facts.shape
  if (!shape) return '这一年，你的行程散落在十二个月里。'
  const gap = shape.longestGapDays && shape.longestGapDays > 0
    ? `，最长隔了 ${shape.longestGapDays} 天没坐车`
    : ''
  return `最忙的是 ${shape.busiestMonth} 月，最安静的是 ${shape.quietestMonth} 月${gap}。`
}

function templatePlaces(facts: AnnualReportFacts): string {
  const places = facts.places
  if (!places) return '这一年，你也在继续认识新的车站。'
  const cityWord = places.newCities === null ? '' : `、${places.newCities} 座城市`
  return `新去了 ${places.newStations} 个车站${cityWord}，踩过 ${places.newRoutes} 条新线路。`
}

function templateMilestone(facts: AnnualReportFacts): string {
  const longest = facts.records?.longest
  if (!longest) return '这一年，每一趟车都值得记一笔。'
  return `最长的一趟从 ${longest.fromStation} 到 ${longest.toStation}，${formatNumber(longest.km)} 公里。`
}

function templateRanking(facts: AnnualReportFacts): string {
  const percentile = facts.society?.percentile
  if (percentile !== null && percentile !== undefined) {
    return `在本站有年度行程记录的用户中，你的足迹稀有度高于 ${formatNumber(percentile)}%。`
  }
  return '部分站点、线路或车次在本站记录中的出现人数较少。'
}

function templateAchievements(facts: AnnualReportFacts): string {
  const achievements = facts.achievements
  if (!achievements) return '这一年，你也在一点点解锁新的成就。'
  return `这一年解锁了 ${achievements.unlocked} 项成就，共获得 ${achievements.experience} 点经验。`
}

function templateInsights(facts: AnnualReportFacts, tier: string): AnnualInsight[] {
  if (tier === 'minimal') return []
  const insights: AnnualInsight[] = []
  const society = facts.society
  if (society) {
    const station = society.rareStations[0]
    const route = society.rareRoutes[0]
    const train = society.rareTrains[0]
    if (station) {
      insights.push({
        slot: 'rare',
        title: '少有人到的站',
        body: `截至报告数据日，本站记录到 ${station.siteUsers} 位用户到访 ${station.name}。`,
        evidence: { tripIds: null, keys: ['society.rareStations'] },
      })
    } else if (route) {
      insights.push({
        slot: 'rare',
        title: '少有人走的路',
        body: `截至报告数据日，本站记录到 ${route.siteUsers} 位用户经过 ${route.name}。`,
        evidence: { tripIds: null, keys: ['society.rareRoutes'] },
      })
    } else if (train) {
      insights.push({
        slot: 'rare',
        title: '少有人坐的车',
        body: `截至报告数据日，本站记录到 ${train.siteUsers} 位用户乘坐 ${train.trainNumber}。`,
        evidence: { tripIds: null, keys: ['society.rareTrains'] },
      })
    } else if (society.percentile !== null) {
      insights.push({
        slot: 'rare',
        title: '稀有的足迹',
        body: `你的足迹稀有度超过了全站 ${formatNumber(society.percentile)}% 的人。`,
        evidence: { tripIds: null, keys: ['society.percentile'] },
      })
    }
  }
  const firstDay = facts.day?.candidates[0]
  if (tier === 'full' && facts.day && firstDay) {
    const tripIds = firstDay.timeline.slice(0, 3).map((item) => item.tripId)
    if (tripIds.length > 0) {
      insights.push({
        slot: 'detail',
        title: '一天里的几趟车',
        body: `这一天你坐了 ${firstDay.timeline.length} 趟车，路线一条接一条。`,
        evidence: { tripIds, keys: null },
      })
    }
  }
  return insights.slice(0, 5)
}

function templateSuggestions(facts: AnnualReportFacts): string[] {
  const suggestions: string[] = []
  const health = facts.health
  if (health) {
    if (health.missingMileage > 0) suggestions.push(`补上 ${health.missingMileage} 趟缺里程的行程，统计会更完整。`)
    if (health.missingArrival > 0) suggestions.push(`给 ${health.missingArrival} 趟行程补上到达时间。`)
  }
  if (facts.shape?.longestGapDays && facts.shape.longestGapDays >= 14) {
    suggestions.push(`最长 ${facts.shape.longestGapDays} 天没坐车，这段时间没有记录；如果是漏记，可以补录。`)
  }
  if (facts.places) {
    if (facts.places.newStations === 0) {
      suggestions.push('如果想尝试新路线，可以从一座没去过的车站开始。')
    } else if (facts.places.newCities && facts.places.newCities > 0) {
      suggestions.push(`今年新到了 ${facts.places.newCities} 座城市，若你愿意探索新站，可以把它当作一个备选方向。`)
    }
  }
  const rareStation = facts.society?.rareStations[0]
  if (rareStation) {
    suggestions.push(`去 ${rareStation.name} 这类冷门站看看，全站今年只有 ${rareStation.siteUsers} 人到过。`)
  }
  if (suggestions.length < 2) suggestions.push(`今年的记录覆盖 ${facts.cover?.stations ?? 0} 个车站；如有漏记，可在 App 补全。`)
  if (suggestions.length < 2) suggestions.push('如果想让统计更完整，可以回 App 检查尚未填写的行程字段。')
  return suggestions.slice(0, 3).map((item) => item.slice(0, 40))
}
