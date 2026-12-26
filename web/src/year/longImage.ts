import type { AnnualReportResponse, AnnualReportScript } from './types'
import {
  dayStory,
  formatDateLabel,
  formatNumber,
  formatPercent,
  prototypeLabels,
  rareInsight,
  resolveInferences,
  selectedDayCandidate,
} from './templates'

const WIDTH = 1080
const MAX_HEIGHT = 14000
const MARGIN = 88
const PAPER = '#f4efe6'
const INK = '#1b1a17'
const MUTED = '#6c665d'
const RED = '#b3261e'
const LINE = 'rgba(27, 26, 23, 0.16)'

function displayFont(size: number, weight = 700): string {
  return `${weight} ${size}px "Noto Serif SC", "Songti SC", "SimSun", "STSong", serif`
}

function sansFont(size: number, weight = 400): string {
  return `${weight} ${size}px Inter, "Noto Sans SC", "PingFang SC", "Microsoft YaHei", sans-serif`
}

function wrapLines(
  ctx: CanvasRenderingContext2D,
  text: string,
  maxWidth: number,
): string[] {
  const lines: string[] = []
  const paragraphs = text.split(/\r?\n/)
  for (const paragraph of paragraphs) {
    if (!paragraph) {
      lines.push('')
      continue
    }
    const tokens = paragraph.match(/[A-Za-z0-9#.,:%/+-]+|\s+|./gu) ?? [paragraph]
    let current = ''
    for (const token of tokens) {
      if (ctx.measureText(current + token).width <= maxWidth) {
        current += token
        continue
      }
      if (current.trim().length > 0) lines.push(current.trimEnd())
      current = token.trimStart()
      if (ctx.measureText(current).width > maxWidth) {
        let piece = ''
        for (const char of current) {
          if (ctx.measureText(piece + char).width > maxWidth && piece.length > 0) {
            lines.push(piece)
            piece = char
          } else {
            piece += char
          }
        }
        current = piece
      }
    }
    if (current.trim().length > 0) lines.push(current.trimEnd())
  }
  return lines
}

function drawAlignedText(
  ctx: CanvasRenderingContext2D,
  text: string,
  x: number,
  baselineY: number,
): void {
  ctx.fillText(text, x, baselineY)
}

function drawWrapped(
  ctx: CanvasRenderingContext2D,
  text: string,
  x: number,
  y: number,
  maxWidth: number,
  lineHeight: number,
  _maxLines = 99,
): number {
  const lines = wrapLines(ctx, text, maxWidth)
  lines.forEach((line, index) => drawAlignedText(ctx, line, x, y + index * lineHeight))
  return y + lines.length * lineHeight
}

function drawJoinedItems(
  ctx: CanvasRenderingContext2D,
  items: string[],
  x: number,
  y: number,
  maxWidth: number,
  lineHeight: number,
): number {
  for (const item of items) {
    y = drawWrapped(ctx, `· ${item}`, x, y, maxWidth, lineHeight, 3)
  }
  return y
}

function drawLabel(ctx: CanvasRenderingContext2D, y: number, label: string): number {
  ctx.fillStyle = RED
  ctx.font = sansFont(26, 700)
  drawAlignedText(ctx, label, MARGIN, y)
  const width = ctx.measureText(label).width
  ctx.strokeStyle = LINE
  ctx.lineWidth = 2
  ctx.beginPath()
  ctx.moveTo(MARGIN + width + 24, y - 9)
  ctx.lineTo(WIDTH - MARGIN, y - 9)
  ctx.stroke()
  return y + 88
}

function drawClosingRule(ctx: CanvasRenderingContext2D, y: number): void {
  ctx.strokeStyle = LINE
  ctx.lineWidth = 2
  ctx.beginPath()
  ctx.moveTo(MARGIN, y)
  ctx.lineTo(WIDTH - MARGIN, y)
  ctx.stroke()
}

export async function renderAnnualImage(
  report: AnnualReportResponse,
  script: AnnualReportScript,
  includeSensitive = true,
): Promise<Blob> {
  try {
    await document.fonts?.ready
  } catch {
    // 字体加载失败时用系统字体继续绘制。
  }

  const canvas = document.createElement('canvas')
  canvas.width = WIDTH
  canvas.height = MAX_HEIGHT
  const ctx = canvas.getContext('2d')
  if (!ctx) throw new Error('canvas unavailable')
  ctx.fillStyle = PAPER
  ctx.fillRect(0, 0, WIDTH, MAX_HEIGHT)
  ctx.textBaseline = 'alphabetic'

  const facts = report.facts
  const cover = facts.cover!
  let y = 96

  // ---- 封面 ----
  ctx.fillStyle = RED
  ctx.fillRect(MARGIN, y - 30, 64, 6)
  ctx.fillStyle = MUTED
  ctx.font = sansFont(26, 600)
  drawAlignedText(ctx, `RailLog 轨记 · ${report.year} 年度出行报告`, MARGIN, y)
  y += 80
  ctx.fillStyle = INK
  ctx.font = displayFont(176)
  drawAlignedText(ctx, String(report.year), MARGIN - 6, y + 150)
  y += 250
  ctx.fillStyle = INK
  ctx.font = displayFont(76)
  y = drawWrapped(ctx, script.persona.name, MARGIN, y, WIDTH - MARGIN * 2, 92, 1)
  ctx.fillStyle = MUTED
  ctx.font = displayFont(42, 500)
  y = drawWrapped(ctx, script.title, MARGIN, y + 18, WIDTH - MARGIN * 2, 56, 1)
  ctx.fillStyle = MUTED
  ctx.font = sansFont(28)
  y = drawWrapped(ctx, script.subtitle, MARGIN, y + 44, WIDTH - MARGIN * 2, 42, 2)
  y += 36
  drawClosingRule(ctx, y)
  y += 60
  const stats = [
    { value: formatNumber(cover.trips, 0), label: '趟铁路行程' },
    { value: formatNumber(cover.km), label: '公里' },
    { value: formatNumber(cover.stations, 0), label: '到访车站' },
  ]
  const columnWidth = (WIDTH - MARGIN * 2) / stats.length
  stats.forEach((item, index) => {
    const x = MARGIN + index * columnWidth
    ctx.fillStyle = INK
    ctx.font = displayFont(58)
    drawAlignedText(ctx, item.value, x, y + 42)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(24)
    drawAlignedText(ctx, item.label, x, y + 82)
  })
  y += 140
  if (report.dataThrough < `${report.year}-12-31`) {
    ctx.fillStyle = MUTED
    ctx.font = sansFont(24)
    drawAlignedText(ctx, `数据截至 ${formatDateLabel(report.dataThrough)}，报告仍在更新`, MARGIN, y)
    y += 40
  }
  y += 56

  // ---- 走了多远 ----
  y = drawLabel(ctx, y, '年度里程')
  const journey = facts.journey
  ctx.fillStyle = INK
  ctx.font = displayFont(150)
  const kmText = formatNumber(cover.km)
  drawAlignedText(ctx, kmText, MARGIN - 4, y + 128)
  const kmWidth = ctx.measureText(kmText).width
  ctx.fillStyle = MUTED
  ctx.font = sansFont(38, 500)
  drawAlignedText(ctx, '公里', MARGIN + kmWidth + 22, y + 120)
  y += 178
  if (journey?.prev && journey.delta) {
    const delta = journey.delta
    const tripDelta = delta.trips === 0
      ? '趟次与去年持平'
      : `比去年${delta.trips > 0 ? '多' : '少'} ${Math.abs(delta.trips)} 趟车`
    const kmDelta = delta.km === 0
      ? ''
      : `，里程${delta.km > 0 ? '多' : '少'}了 ${formatNumber(Math.abs(delta.km))} 公里`
    ctx.fillStyle = INK
    ctx.font = sansFont(32, 500)
    y = drawWrapped(ctx, `${tripDelta}${kmDelta}。`, MARGIN, y, WIDTH - MARGIN * 2, 46, 2)
  } else {
    ctx.fillStyle = INK
    ctx.font = sansFont(32, 500)
    y = drawWrapped(
      ctx,
      `生涯第 ${journey?.yearsRecorded ?? 1} 年，从这 ${cover.trips} 趟车开始。`,
      MARGIN,
      y,
      WIDTH - MARGIN * 2,
      46,
      2,
    )
  }
  y += 22
  if (journey) {
    const share = Math.max(0, Math.min(1, journey.lifetimeShare ?? 0))
    ctx.fillStyle = LINE
    ctx.fillRect(MARGIN, y, WIDTH - MARGIN * 2, 14)
    ctx.fillStyle = RED
    ctx.fillRect(MARGIN, y, (WIDTH - MARGIN * 2) * share, 14)
    y += 46
    ctx.fillStyle = MUTED
    ctx.font = sansFont(26)
    const shareText = journey.lifetimeShare === null
      ? `生涯累计 ${formatNumber(journey.lifetimeKm)} 公里`
      : `今年占了生涯 ${formatNumber(journey.lifetimeKm)} 公里里的 ${formatPercent(journey.lifetimeShare)}`
    y = drawWrapped(ctx, shareText, MARGIN, y, WIDTH - MARGIN * 2, 38, 2)
  }
  y += 50
  ctx.fillStyle = INK
  ctx.font = sansFont(30, 600)
  y = drawWrapped(ctx, script.sections.comparison, MARGIN, y, WIDTH - MARGIN * 2, 46, 3)
  y += 70

  // ---- 全量年度叙事：不再只挑五幕；按报告现有数据逐章收录 ----
  y = drawLabel(ctx, y, '年度关键词 · 这一年的开场白')
  ctx.fillStyle = RED
  ctx.font = displayFont(78)
  y = drawWrapped(ctx, `「${script.keyword}」`, MARGIN, y, WIDTH - MARGIN * 2, 96, 2)
  ctx.fillStyle = INK
  ctx.font = displayFont(38, 500)
  y = drawWrapped(ctx, script.opening, MARGIN, y + 18, WIDTH - MARGIN * 2, 56, 5)
  ctx.fillStyle = MUTED
  ctx.font = sansFont(27)
  y = drawWrapped(ctx, script.subtitle, MARGIN, y + 16, WIDTH - MARGIN * 2, 40, 4)
  y += 50

  const persona = facts.persona
  if (persona) {
    y = drawLabel(ctx, y, '你的铁路人格')
    ctx.fillStyle = INK
    ctx.font = displayFont(58)
    y = drawWrapped(ctx, script.persona.name, MARGIN, y, WIDTH - MARGIN * 2, 72, 2)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(30)
    y = drawWrapped(ctx, script.persona.oneLiner, MARGIN, y + 8, WIDTH - MARGIN * 2, 44, 3)
    y += 12
    persona.traits.forEach((trait, index) => {
      const narrative = script.persona.traits[index]
      ctx.fillStyle = RED
      ctx.font = sansFont(25, 700)
      drawAlignedText(ctx, trait.label, MARGIN, y)
      ctx.fillStyle = INK
      ctx.font = sansFont(28, 600)
      const value = trait.key === 'repeatRatio' ? formatPercent(trait.value) : formatNumber(trait.value, 0)
      drawAlignedText(ctx, value, WIDTH - MARGIN - ctx.measureText(value).width, y)
      y += 38
      if (narrative) {
        ctx.fillStyle = MUTED
        ctx.font = sansFont(24)
        y = drawWrapped(ctx, narrative, MARGIN, y, WIDTH - MARGIN * 2, 36, 2)
      }
      y += 18
    })
    ctx.fillStyle = MUTED
    ctx.font = sansFont(24)
    y = drawWrapped(ctx, `在 ${formatNumber(cover.totalUsers, 0)} 位有年度行程记录的用户中，约 ${formatPercent(persona.siteShare)} 与你同组。`, MARGIN, y, WIDTH - MARGIN * 2, 36, 2)
    y += 48
  }

  const travel = facts.travel
  const inferences = resolveInferences(facts, script)
  if (travel && inferences) {
    y = drawLabel(ctx, y, '行迹解读 · 推测，仅供参照')
    for (const item of [
      inferences.geography,
      inferences.purpose,
      inferences.rhythm,
      inferences.forms,
    ]) {
      ctx.fillStyle = RED
      ctx.font = sansFont(25, 700)
      drawAlignedText(ctx, item.label, MARGIN, y)
      y += 40
      ctx.fillStyle = INK
      ctx.font = sansFont(28, 500)
      y = drawWrapped(ctx, item.summary, MARGIN, y, WIDTH - MARGIN * 2, 42, 4)
      y += 14
    }
    y += 34
  }
  if (travel) {
    y = drawLabel(ctx, y, '出行节奏 · 一年如何展开')
    ctx.fillStyle = INK
    ctx.font = sansFont(30, 600)
    const weekdayTotal = travel.weekdayTrips + travel.weekendTrips
    const rhythmLines = [
      `活跃 ${travel.activeDays} 天，分布在 ${travel.activeMonths} 个月；共记录 ${travel.uniqueRoutes} 条不同区间。`,
      `工作日 ${travel.weekdayTrips} 趟，周末 ${travel.weekendTrips} 趟（${formatPercent(weekdayTotal ? travel.weekendTrips / weekdayTotal : 0)}）。`,
      `平均单程 ${formatNumber(travel.avgKm)} 公里；500 公里以上行程占总里程 ${formatPercent(travel.longDistanceShare)}。`,
      `已填写发车时间的记录中，夜间出发占 ${formatPercent(travel.nightShare)}（共 ${travel.timedTrips} 趟有时间记录）。`,
    ]
    for (const line of rhythmLines) {
      y = drawWrapped(ctx, line, MARGIN, y, WIDTH - MARGIN * 2, 42, 3)
      y += 12
    }
    ctx.fillStyle = RED
    ctx.font = sansFont(25, 700)
    drawAlignedText(ctx, '四季出发次数', MARGIN, y + 12)
    y += 54
    const quarterNames = ['春（1–3月）', '夏（4–6月）', '秋（7–9月）', '冬（10–12月）']
    travel.quarterTrips.forEach((count, index) => {
      ctx.fillStyle = INK
      ctx.font = sansFont(27, 500)
      drawAlignedText(ctx, quarterNames[index] ?? `第${index + 1}季度`, MARGIN, y)
      ctx.fillStyle = RED
      ctx.font = sansFont(27, 700)
      const value = `${count} 趟`
      drawAlignedText(ctx, value, WIDTH - MARGIN - ctx.measureText(value).width, y)
      y += 42
    })
    if (travel.longestActiveStreak > 1) {
      ctx.fillStyle = MUTED
      ctx.font = sansFont(25)
      y = drawWrapped(ctx, `最长连续出行 ${travel.longestActiveStreak} 天：${formatDateLabel(travel.streakFrom ?? '')} 至 ${formatDateLabel(travel.streakTo ?? '')}。`, MARGIN, y + 10, WIDTH - MARGIN * 2, 38, 2)
    }
    y += 46
  }

  const shape = facts.shape
  if (shape) {
    y = drawLabel(ctx, y, '十二个月的起伏')
    ctx.fillStyle = INK
    ctx.font = sansFont(28, 600)
    y = drawWrapped(ctx, `最忙的是 ${shape.busiestMonth} 月（${shape.byMonth[shape.busiestMonth - 1] ?? 0} 趟），最安静的是 ${shape.quietestMonth} 月（${shape.byMonth[shape.quietestMonth - 1] ?? 0} 趟）。`, MARGIN, y, WIDTH - MARGIN * 2, 42, 3)
    y += 12
    shape.byMonth.forEach((count, index) => {
      ctx.fillStyle = MUTED
      ctx.font = sansFont(23)
      drawAlignedText(ctx, `${index + 1}月`, MARGIN, y)
      const trackX = MARGIN + 100
      const trackWidth = WIDTH - MARGIN * 2 - 190
      ctx.fillStyle = LINE
      ctx.fillRect(trackX, y - 19, trackWidth, 18)
      ctx.fillStyle = RED
      ctx.fillRect(trackX, y - 19, trackWidth * count / Math.max(1, ...shape.byMonth), 18)
      ctx.fillStyle = INK
      ctx.font = sansFont(23, 600)
      const value = `${count} 趟`
      drawAlignedText(ctx, value, WIDTH - MARGIN - ctx.measureText(value).width, y)
      y += 38
    })
    ctx.fillStyle = MUTED
    ctx.font = sansFont(25)
    y = drawWrapped(ctx, `上半年 ${shape.firstHalf} 趟、下半年 ${shape.secondHalf} 趟。${shape.longestGapDays !== null ? `最长两次记录间隔 ${shape.longestGapDays} 天（${formatDateLabel(shape.gapFrom ?? '')} 至 ${formatDateLabel(shape.gapTo ?? '')}）。` : ''}`, MARGIN, y + 8, WIDTH - MARGIN * 2, 38, 4)
    ctx.fillStyle = INK
    ctx.font = sansFont(27, 600)
    y = drawWrapped(ctx, `年初第一程：${formatDateLabel(shape.firstTrip.date)} · ${shape.firstTrip.trainNumber}；年末最后一程：${formatDateLabel(shape.lastTrip.date)} · ${shape.lastTrip.trainNumber}。`, MARGIN, y + 12, WIDTH - MARGIN * 2, 40, 3)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(25)
    y = drawWrapped(ctx, script.sections.shape, MARGIN, y + 8, WIDTH - MARGIN * 2, 38, 4)
    y += 45
  }

  const places = facts.places
  if (places) {
    y = drawLabel(ctx, y, '足迹扩张 · 新认识的地方')
    ctx.fillStyle = INK
    ctx.font = displayFont(42)
    const placeSummary = `新车站 ${places.newStations} 座 · 新线路 ${places.newRoutes} 条${places.newCities === null ? '' : ` · 新城市 ${places.newCities} 座`}`
    y = drawWrapped(ctx, placeSummary, MARGIN, y, WIDTH - MARGIN * 2, 56, 3)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(26)
    for (const place of places.samples) {
      y = drawWrapped(ctx, `新站记录：${place.name}`, MARGIN, y + 8, WIDTH - MARGIN * 2, 38, 2)
    }
    ctx.fillStyle = INK
    ctx.font = sansFont(28, 500)
    y = drawWrapped(ctx, script.sections.newPlaces, MARGIN, y + 12, WIDTH - MARGIN * 2, 42, 4)
    y += 48
  }

  if (travel && (travel.topCorridors.length > 0 || travel.topCities.length > 0)) {
    y = drawLabel(ctx, y, '常走的线 · 记录里的路线关系')
    ctx.fillStyle = INK
    ctx.font = sansFont(27, 500)
    for (const route of travel.topCorridors) {
      y = drawWrapped(ctx, `${route.fromStation} ↔ ${route.toStation} · 同一区间记录 ${route.count} 趟`, MARGIN, y, WIDTH - MARGIN * 2, 40, 2)
      y += 8
    }
    for (const city of travel.topCities) {
      y = drawWrapped(ctx, `${city.name} · ${city.count} 趟关联记录`, MARGIN, y, WIDTH - MARGIN * 2, 40, 2)
      y += 8
    }
    y += 34
  }

  const records = facts.records
  if (records) {
    const recordRows: string[] = []
    if (records.longest) recordRows.push(`最长里程：${records.longest.fromStation} → ${records.longest.toStation}，${formatNumber(records.longest.km)} 公里（${formatDateLabel(records.longest.date)}）`)
    if (records.earliest) recordRows.push(`最早出发：${records.earliest.time}，${records.earliest.fromStation}（${formatDateLabel(records.earliest.date)}）`)
    if (records.latest) recordRows.push(`最晚出发：${records.latest.time}，${records.latest.fromStation}（${formatDateLabel(records.latest.date)}）`)
    if (records.priciest && includeSensitive) recordRows.push(`单程票价最高：${records.priciest.fromStation} → ${records.priciest.toStation}，${formatNumber(records.priciest.price)} 元`)
    if (recordRows.length > 0) {
      y = drawLabel(ctx, y, '年度纪录 · 被记住的几次出发')
      ctx.fillStyle = INK
      ctx.font = sansFont(27, 500)
      for (const row of recordRows) {
        y = drawWrapped(ctx, row, MARGIN, y, WIDTH - MARGIN * 2, 42, 3)
        y += 13
      }
      y = drawWrapped(ctx, script.sections.milestone, MARGIN, y + 8, WIDTH - MARGIN * 2, 42, 4)
      y += 42
    }
  }

  if (facts.achievements) {
    y = drawLabel(ctx, y, '解锁与成长')
    ctx.fillStyle = INK
    ctx.font = displayFont(42)
    y = drawWrapped(ctx, `${facts.achievements.unlocked} 项成就 · ${facts.achievements.experience} 点经验`, MARGIN, y, WIDTH - MARGIN * 2, 54, 2)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(26)
    for (const achievement of facts.achievements.samples) {
      y = drawWrapped(ctx, `✦  ${achievement.title}`, MARGIN, y + 8, WIDTH - MARGIN * 2, 38, 2)
    }
    ctx.fillStyle = INK
    ctx.font = sansFont(27, 500)
    y = drawWrapped(ctx, script.sections.achievements, MARGIN, y + 12, WIDTH - MARGIN * 2, 42, 4)
    y += 42
  }

  if (facts.health) {
    y = drawLabel(ctx, y, '记录完整度')
    ctx.fillStyle = MUTED
    ctx.font = sansFont(25)
    const healthLines = [
      `缺少里程：${facts.health.missingMileage} 趟`,
      `缺少到达时间：${facts.health.missingArrival} 趟`,
      `异常票价记录：${facts.health.abnormalPrice} 趟`,
    ]
    for (const line of healthLines) {
      y = drawWrapped(ctx, line, MARGIN, y, WIDTH - MARGIN * 2, 38, 2)
      y += 6
    }
    y += 35
  }

  const society = facts.society
  if (society) {
    y = drawLabel(ctx, y, '少见的足迹 · 全站比较')
    if (society.percentile !== null) {
      ctx.fillStyle = INK
      ctx.font = displayFont(68)
      y = drawWrapped(ctx, `超过全站 ${formatNumber(society.percentile)}%`, MARGIN, y, WIDTH - MARGIN * 2, 84, 2)
    }
    const rareGroups: { label: string; items: string[] }[] = [
      { label: '少有人到的车站', items: society.rareStations.map((item) => `${item.name}（${item.siteUsers} 人）`) },
      { label: '少有人走的线路', items: society.rareRoutes.map((item) => `${item.name}（${item.siteUsers} 人）`) },
      { label: '少有人坐的车次', items: society.rareTrains.map((item) => `${item.trainNumber}（${item.siteUsers} 人）`) },
    ].filter((group) => group.items.length > 0)
    for (const group of rareGroups) {
      ctx.fillStyle = RED
      ctx.font = sansFont(25, 700)
      drawAlignedText(ctx, group.label, MARGIN, y)
      y += 38
      ctx.fillStyle = INK
      ctx.font = sansFont(25, 500)
      y = drawJoinedItems(ctx, group.items, MARGIN, y, WIDTH - MARGIN * 2, 38)
      y += 15
    }
    ctx.fillStyle = MUTED
    ctx.font = sansFont(25, 500)
    y = drawWrapped(ctx, script.sections.ranking, MARGIN, y + 8, WIDTH - MARGIN * 2, 38, 4)
    y += 45
  }

  const candidate = selectedDayCandidate(facts, script)
  if (candidate) {
    y = drawLabel(ctx, y, '把某一天放大')
    ctx.fillStyle = INK
    ctx.font = displayFont(58)
    y = drawWrapped(ctx, formatDateLabel(candidate.date), MARGIN, y, WIDTH - MARGIN * 2, 72, 2)
    ctx.fillStyle = MUTED
    ctx.font = sansFont(27, 500)
    y = drawWrapped(ctx, dayStory(facts, script), MARGIN, y + 10, WIDTH - MARGIN * 2, 40, 4)
    y += 20
    for (const trip of candidate.timeline) {
      ctx.fillStyle = RED
      ctx.font = sansFont(24, 700)
      const time = trip.departure ? `${trip.departure}${trip.arrival ? ` – ${trip.arrival}` : ''}` : '时间未记'
      drawAlignedText(ctx, time, MARGIN, y)
      ctx.fillStyle = INK
      ctx.font = sansFont(26, 600)
      const routeBottom = drawWrapped(
        ctx,
        `${trip.trainNumber}  ${trip.fromStation} → ${trip.toStation}`,
        MARGIN + 190,
        y,
        WIDTH - MARGIN * 2 - 190,
        36,
        4,
      )
      y = Math.max(y + 34, routeBottom) + 5
      if (trip.km > 0) {
        ctx.fillStyle = MUTED
        ctx.font = sansFont(22)
        drawAlignedText(ctx, `${formatNumber(trip.km)} km`, MARGIN + 190, y)
        y += 29
      }
      ctx.strokeStyle = LINE
      ctx.lineWidth = 1.5
      ctx.beginPath()
      ctx.moveTo(MARGIN, y)
      ctx.lineTo(WIDTH - MARGIN, y)
      ctx.stroke()
      y += 28
    }
    y += 22
  }

  for (const insight of script.insights) {
    y = drawLabel(ctx, y, insight.title)
    ctx.fillStyle = INK
    ctx.font = sansFont(28, 500)
    y = drawWrapped(ctx, insight.body, MARGIN, y, WIDTH - MARGIN * 2, 42, 4)
    y += 30
  }

  // ---- 明年见 ----
  y = drawLabel(ctx, y, '明年见')
  ctx.fillStyle = INK
  ctx.font = displayFont(48)
  y = drawWrapped(ctx, script.closing, MARGIN, y + 40, WIDTH - MARGIN * 2, 68, 3)
  y += 36
  ctx.fillStyle = MUTED
  ctx.font = sansFont(24, 700)
  drawAlignedText(ctx, '明年可以试试', MARGIN, y)
  y += 44
  ctx.fillStyle = INK
  ctx.font = sansFont(30, 500)
  for (const suggestion of script.nextYear.suggestions) {
    ctx.fillStyle = RED
    drawAlignedText(ctx, '·', MARGIN, y)
    ctx.fillStyle = INK
    y = drawWrapped(ctx, suggestion, MARGIN + 28, y, WIDTH - MARGIN * 2 - 28, 44, 2)
    y += 18
  }
  y += 40
  drawClosingRule(ctx, y)
  y += 48
  ctx.fillStyle = MUTED
  ctx.font = sansFont(24)
  const role = prototypeLabels[script.persona.prototype] ?? script.persona.name
  drawAlignedText(ctx, `${script.persona.name} · ${role} · ${report.year} 年度出行报告`, MARGIN, y)
  y += 40
  drawAlignedText(ctx, `数据截至 ${formatDateLabel(report.dataThrough)} · www.raillog.top/year/${report.year}`, MARGIN, y)
  y += 40

  if (y + MARGIN / 2 > MAX_HEIGHT) {
    throw new Error('年度报告内容超过长图安全尺寸，请分段导出。')
  }
  const finalHeight = Math.ceil(y + MARGIN / 2)
  const out = document.createElement('canvas')
  out.width = WIDTH
  out.height = finalHeight
  const outCtx = out.getContext('2d')
  if (!outCtx) throw new Error('canvas unavailable')
  outCtx.drawImage(canvas, 0, 0, WIDTH, finalHeight, 0, 0, WIDTH, finalHeight)
  return await new Promise<Blob>((resolve, reject) => {
    out.toBlob((blob) => {
      if (blob) resolve(blob)
      else reject(new Error('无法生成长图'))
    }, 'image/png')
  })
}
