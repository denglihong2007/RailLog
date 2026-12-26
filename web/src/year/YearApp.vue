<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import {
  AlertCircle,
  ArrowRight,
  Award,
  CalendarDays,
  CheckCircle2,
  CircleUserRound,
  Download,
  MapPin,
  Pause,
  Play,
  Route,
  Sparkles,
  TrainFront,
  UserRound,
  WalletCards,
} from '@lucide/vue'
import { achievementIcon } from '../achievementIcons'
import { renderAnnualImage } from './longImage'
import {
  buildTemplateScript,
  dayStory,
  detailInsights,
  formatDateLabel,
  formatDateShort,
  formatNumber,
  formatPercent,
  hasRecords,
  prototypeLabels,
  rareInsights,
  resolveInferences,
  selectedDayCandidate,
  tierOf,
} from './templates'
import type {
  AnnualAskResponse,
  AnnualInsight,
  AnnualPersonaTrait,
  AnnualReportFacts,
  AnnualReportResponse,
  AnnualReportScript,
  AnnualScriptInferences,
} from './types'

const props = defineProps<{ apiBase: string }>()

const TOKEN_KEY = 'raillog.annualReport.token'

type PageState = 'login' | 'confirm' | 'loading' | 'ready' | 'not-found' | 'error'
type ScreenKind =
  | 'cover'
  | 'keyword'
  | 'overview'
  | 'persona'
  | 'inference'
  | 'journey'
  | 'rhythm'
  | 'shape'
  | 'bookends'
  | 'places'
  | 'routes'
  | 'records'
  | 'society'
  | 'day'
  | 'achievements'
  | 'closing'

interface ScreenDescriptor {
  kind: ScreenKind
  label: string
}

const screenLabels: Record<ScreenKind, string> = {
  cover: '封面',
  keyword: '关键词',
  overview: '年度速写',
  persona: '铁路人格',
  inference: '行迹解读',
  journey: '走了多远',
  rhythm: '出行节奏',
  shape: '这一年的形状',
  bookends: '年初与年末',
  places: '新去的地方',
  routes: '常走的线',
  records: '年度之最',
  society: '只属于你的',
  day: '某一天',
  achievements: '成就',
  closing: '明年见',
}

const pathMatch = /^\/year\/(\d{4})\/?$/.exec(window.location.pathname)
const initialParams = new URLSearchParams(window.location.search)
const year = ref(Number(pathMatch?.[1] ?? initialParams.get('year') ?? new Date().getFullYear()))
const sharedUserId = ref(initialParams.get('u')?.trim() ?? '')
const token = ref('')
const state = ref<PageState>('loading')
const errorMessage = ref('')
const report = ref<AnnualReportResponse | null>(null)

const loginEmail = ref('')
const loginPassword = ref('')
const loginError = ref('')
const loginBusy = ref(false)

const shareCopied = ref(false)
const shareMessage = ref('')
const imageBusy = ref(false)
const askQuestion = ref('')
const askBusy = ref(false)
const askRemaining = ref(3)
const askNotice = ref('')
const askTurns = ref<{ question: string; answer: string }[]>([])
const activeScreen = ref<ScreenKind>('cover')
const BGM_SOURCE = '/audio/year-bgm.mp3'
const BGM_STATE_KEY = 'raillog.annualReport.bgm'
const bgmAudio = ref<HTMLAudioElement | null>(null)
const bgmPlaying = ref(false)

let observers: IntersectionObserver[] = []
let completeSent = false
let bgmUnlockAttached = false
let bgmUserPaused = false
let bgmTicker: number | null = null

const isShared = computed(() => Boolean(sharedUserId.value))
const resolvedScript = computed<AnnualReportScript | null>(() => {
  if (!report.value) return null
  return report.value.script ?? buildTemplateScript(report.value.facts, report.value.year)
})
const facts = computed<AnnualReportFacts | null>(() => report.value?.facts ?? null)
const cover = computed(() => facts.value?.cover ?? null)
const journey = computed(() => facts.value?.journey ?? null)
const shape = computed(() => facts.value?.shape ?? null)
const persona = computed(() => facts.value?.persona ?? null)
const places = computed(() => facts.value?.places ?? null)
const records = computed(() => facts.value?.records ?? null)
const society = computed(() => facts.value?.society ?? null)
const day = computed(() => facts.value?.day ?? null)
const achievements = computed(() => facts.value?.achievements ?? null)
const health = computed(() => facts.value?.health ?? null)
const travel = computed(() => facts.value?.travel ?? null)
const updating = computed(() => {
  if (!report.value) return false
  return report.value.dataThrough < `${report.value.year}-12-31`
})

const screens = computed<ScreenDescriptor[]>(() => {
  const f = facts.value
  if (!f || !cover.value) return []
  const list: ScreenKind[] = ['cover', 'keyword', 'overview']
  if (f.persona) list.push('persona')
  if (f.travel && f.persona) list.push('inference')
  if (f.journey) list.push('journey')
  if (f.travel) list.push('rhythm')
  if (f.shape) list.push('shape', 'bookends')
  if (f.places) list.push('places')
  if (f.travel && (f.travel.topCities.length > 0 || f.travel.topCorridors.length > 0)) list.push('routes')
  if (f.day) list.push('day')
  if (hasRecords(f)) list.push('records')
  if (f.society) list.push('society')
  if (f.achievements) list.push('achievements')
  list.push('closing')
  return list.map((kind) => ({ kind, label: screenLabels[kind] }))
})

const tier = computed(() => tierOf(cover.value?.trips ?? 0))

function hasScreen(kind: ScreenKind): boolean {
  return screens.value.some((item) => item.kind === kind)
}

function screenNumber(kind: ScreenKind): number {
  const index = screens.value.findIndex((item) => item.kind === kind)
  return index >= 0 ? index + 1 : 0
}

const keywordFactLine = computed(() => {
  if (!resolvedScript.value) return ''
  return resolvedScript.value.opening
})

const rareItems = computed<AnnualInsight[]>(() =>
  resolvedScript.value ? rareInsights(resolvedScript.value) : [],
)
const detailList = computed<AnnualInsight[]>(() =>
  resolvedScript.value ? detailInsights(resolvedScript.value) : [],
)
const inferences = computed<AnnualScriptInferences | null>(() => {
  if (!facts.value || !travel.value) return null
  return resolveInferences(facts.value, resolvedScript.value)
})

function insightTripIds(item: AnnualInsight): number[] {
  return item.evidence?.tripIds ?? []
}

const selectedDay = computed(() => {
  if (!facts.value || !resolvedScript.value) return null
  return selectedDayCandidate(facts.value, resolvedScript.value)
})
const dayStoryText = computed(() => {
  if (!facts.value || !resolvedScript.value) return ''
  return dayStory(facts.value, resolvedScript.value)
})

const monthMax = computed(() => Math.max(1, ...(shape.value?.byMonth ?? [0])))
const quarterMax = computed(() => Math.max(1, ...(travel.value?.quarterTrips ?? [0])))
const daypartNames = ['上午', '下午', '傍晚', '夜间']
const topDaypartIndex = computed(() => {
  const counts = travel.value?.daypartTrips ?? []
  return counts.reduce((best, count, index) => count > (counts[best] ?? 0) ? index : best, 0)
})

function quarterHeight(count: number): number {
  return count === 0 ? 3 : Math.max(9, Math.round((count / quarterMax.value) * 100))
}

function monthLevel(count: number): number {
  if (count <= 0) return 0
  return Math.max(1, Math.ceil((count / monthMax.value) * 6))
}

function traitValue(trait: AnnualPersonaTrait): string {
  if (trait.key === 'repeatRatio') return formatPercent(trait.value)
  return formatNumber(trait.value, 0)
}

const siteShareText = computed(() => {
  if (!persona.value) return ''
  return formatPercent(persona.value.siteShare)
})

const recordCards = computed(() => {
  const r = records.value
  if (!r) return []
  const cards: {
    key: string
    label: string
    value: string
    detail: string
    meta: string
    tripId: number
  }[] = []
  if (r.longest) {
    cards.push({
      key: 'longest',
      label: '最长的一趟',
      value: `${formatNumber(r.longest.km)} km`,
      detail: `${r.longest.fromStation} → ${r.longest.toStation}`,
      meta: formatDateLabel(r.longest.date),
      tripId: r.longest.tripId,
    })
  }
  if (r.earliest) {
    cards.push({
      key: 'earliest',
      label: '最早的一趟',
      value: r.earliest.time,
      detail: `从 ${r.earliest.fromStation} 出发`,
      meta: formatDateLabel(r.earliest.date),
      tripId: r.earliest.tripId,
    })
  }
  if (r.latest) {
    cards.push({
      key: 'latest',
      label: '最晚的一趟',
      value: r.latest.time,
      detail: `从 ${r.latest.fromStation} 出发`,
      meta: formatDateLabel(r.latest.date),
      tripId: r.latest.tripId,
    })
  }
  if (r.priciest) {
    cards.push({
      key: 'priciest',
      label: '最贵的一趟',
      value: `¥${formatNumber(r.priciest.price, 2)}`,
      detail: `${r.priciest.fromStation} → ${r.priciest.toStation}`,
      meta: '票价最高',
      tripId: r.priciest.tripId,
    })
  }
  return cards
})

const rareGroups = computed(() => {
  const s = society.value
  if (!s) return []
  const groups: { key: string; title: string; items: { name: string; siteUsers: number }[] }[] = []
  if (s.rareStations.length > 0) {
    groups.push({
      key: 'stations',
      title: '稀有的车站',
      items: s.rareStations.map((item) => ({ name: item.name, siteUsers: item.siteUsers })),
    })
  }
  if (s.rareRoutes.length > 0) {
    groups.push({
      key: 'routes',
      title: '稀有的线路',
      items: s.rareRoutes.map((item) => ({ name: item.name, siteUsers: item.siteUsers })),
    })
  }
  if (s.rareTrains.length > 0) {
    groups.push({
      key: 'trains',
      title: '稀有的车次',
      items: s.rareTrains.map((item) => ({ name: item.trainNumber, siteUsers: item.siteUsers })),
    })
  }
  return groups
})

const healthItems = computed(() => {
  const h = health.value
  if (!h) return []
  const items: { key: string; label: string; hint: string }[] = []
  if (h.missingMileage > 0) {
    items.push({
      key: 'mileage',
      label: `${h.missingMileage} 趟行程缺里程`,
      hint: '补齐后才能计入里程与速度统计',
    })
  }
  if (h.missingArrival > 0) {
    items.push({
      key: 'arrival',
      label: `${h.missingArrival} 趟行程缺到达时间`,
      hint: '补齐后可以算出完整时长',
    })
  }
  if (h.abnormalPrice > 0) {
    items.push({
      key: 'price',
      label: `${h.abnormalPrice} 趟票价异常`,
      hint: '单价超过中位数的 3 倍',
    })
  }
  return items
})

const shareLink = computed(() => {
  if (!report.value) return ''
  return `${window.location.origin}/year/${report.value.year}?u=${encodeURIComponent(report.value.userId)}`
})

const topTitle = computed(() => {
  if (isShared.value) return `${year.value} 年度报告分享`
  return `我的 ${year.value} 年度出行报告`
})

function readStoredToken(): string {
  try {
    return localStorage.getItem(TOKEN_KEY) ?? ''
  } catch {
    return ''
  }
}

function storeToken(value: string): void {
  token.value = value
  try {
    if (value) localStorage.setItem(TOKEN_KEY, value)
    else localStorage.removeItem(TOKEN_KEY)
  } catch {
    // 隐私模式下 localStorage 不可用时仅保留内存令牌。
  }
}

onMounted(async () => {
  document.title = `${year.value} 年度出行报告 - RailLog 轨记`
  document.addEventListener('visibilitychange', handleBgmVisibility)
  window.addEventListener('pageshow', handleBgmPageShow)
  window.addEventListener('pagehide', saveBgmState)
  bgmTicker = window.setInterval(saveBgmState, 1000)
  const queryToken = initialParams.get('token')?.trim()
  if (queryToken) {
    storeToken(queryToken)
    const cleaned = new URL(window.location.href)
    cleaned.searchParams.delete('token')
    window.history.replaceState(null, '', cleaned.toString())
  } else if (!sharedUserId.value) {
    token.value = readStoredToken()
  }
  if (sharedUserId.value) {
    await loadShared()
  } else if (token.value) {
    state.value = 'confirm'
  } else {
    state.value = 'login'
  }
})

onBeforeUnmount(() => {
  observers.forEach((observer) => observer.disconnect())
  observers = []
  document.removeEventListener('visibilitychange', handleBgmVisibility)
  window.removeEventListener('pageshow', handleBgmPageShow)
  window.removeEventListener('pagehide', saveBgmState)
  if (bgmTicker !== null) {
    window.clearInterval(bgmTicker)
    bgmTicker = null
  }
  saveBgmState()
  stopBgm()
})

function readSavedBgm(): { time: number; paused: boolean } | null {
  try {
    const raw = sessionStorage.getItem(BGM_STATE_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw) as { time?: unknown; paused?: unknown }
    const time = typeof parsed.time === 'number' && Number.isFinite(parsed.time) ? Math.max(0, parsed.time) : 0
    return { time, paused: parsed.paused === true }
  } catch {
    return null
  }
}

function saveBgmState(): void {
  const audio = bgmAudio.value
  if (!audio || state.value !== 'ready') return
  try {
    sessionStorage.setItem(
      BGM_STATE_KEY,
      JSON.stringify({ time: audio.currentTime, paused: bgmUserPaused }),
    )
  } catch {
    // sessionStorage 不可用时只保留本次页面内的播放状态。
  }
}

function clearBgmState(): void {
  try {
    sessionStorage.removeItem(BGM_STATE_KEY)
  } catch {
    // 忽略存储不可用。
  }
}

function startBgmForReport(): void {
  const saved = readSavedBgm()
  bgmUserPaused = saved?.paused === true
  const audio = bgmAudio.value
  if (!audio) return
  const apply = (): void => {
    if (saved && saved.time > 0) {
      try {
        audio.currentTime = saved.time
      } catch {
        // 媒体尚未可定位时忽略，从头播放。
      }
    }
    if (!bgmUserPaused) void playBgm()
  }
  if (audio.readyState >= 1) apply()
  else audio.addEventListener('loadedmetadata', apply, { once: true })
}

function handleBgmVisibility(): void {
  if (document.visibilityState === 'hidden') {
    saveBgmState()
    const audio = bgmAudio.value
    if (audio && !audio.paused) audio.pause()
  } else if (!bgmUserPaused) {
    void playBgm()
  }
}

function handleBgmPageShow(): void {
  if (document.visibilityState === 'hidden') return
  const saved = readSavedBgm()
  if (saved) bgmUserPaused = saved.paused
  if (!bgmUserPaused) void playBgm()
}

function attachBgmUnlock(): void {
  if (bgmUnlockAttached) return
  bgmUnlockAttached = true
  window.addEventListener('pointerdown', unlockBgm, { passive: true })
  window.addEventListener('keydown', unlockBgm)
}

function detachBgmUnlock(): void {
  if (!bgmUnlockAttached) return
  bgmUnlockAttached = false
  window.removeEventListener('pointerdown', unlockBgm)
  window.removeEventListener('keydown', unlockBgm)
}

function unlockBgm(event: Event): void {
  if (event.target instanceof Element && event.target.closest('.bgm-button')) return
  detachBgmUnlock()
  void playBgm()
}

async function playBgm(): Promise<void> {
  if (state.value !== 'ready' || bgmUserPaused) return
  const audio = bgmAudio.value
  if (!audio) return
  audio.volume = 0.45
  try {
    await audio.play()
    bgmPlaying.value = true
    detachBgmUnlock()
  } catch {
    bgmPlaying.value = false
    attachBgmUnlock()
  }
}

function toggleBgm(): void {
  const audio = bgmAudio.value
  if (!audio) return
  if (audio.paused) {
    bgmUserPaused = false
    void playBgm()
  } else {
    bgmUserPaused = true
    audio.pause()
    detachBgmUnlock()
  }
  saveBgmState()
}

function stopBgm(): void {
  const audio = bgmAudio.value
  detachBgmUnlock()
  if (audio) {
    audio.pause()
    audio.currentTime = 0
  }
  bgmPlaying.value = false
}

async function loadShared(): Promise<void> {
  state.value = 'loading'
  errorMessage.value = ''
  try {
    const response = await fetch(
      `${props.apiBase}/api/annual-report/shared/${year.value}/${encodeURIComponent(sharedUserId.value)}`,
    )
    if (response.status === 404) {
      state.value = 'not-found'
      return
    }
    if (response.status === 400) {
      errorMessage.value = await readError(response, '请求的年份不支持')
      state.value = 'error'
      return
    }
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    report.value = (await response.json()) as AnnualReportResponse
    state.value = 'ready'
    await nextTick()
    setupObservers()
    startBgmForReport()
  } catch {
    errorMessage.value = '暂时无法读取这份年度报告，请稍后重试。'
    state.value = 'error'
  }
}

function confirmAnnualReport(): void {
  void loadPrivate()
}

async function loadPrivate(): Promise<void> {
  state.value = 'loading'
  errorMessage.value = ''
  try {
    const response = await fetch(`${props.apiBase}/api/annual-report/${year.value}`, {
      headers: { Authorization: `Bearer ${token.value}` },
    })
    if (response.status === 401) {
      storeToken('')
      state.value = 'login'
      loginError.value = '登录已失效，请重新登录'
      return
    }
    if (response.status === 404) {
      state.value = 'not-found'
      return
    }
    if (response.status === 400) {
      errorMessage.value = await readError(response, '请求的年份不支持')
      state.value = 'error'
      return
    }
    if (!response.ok) throw new Error(`HTTP ${response.status}`)
    report.value = (await response.json()) as AnnualReportResponse
    state.value = 'ready'
    await nextTick()
    setupObservers()
    startBgmForReport()
  } catch {
    errorMessage.value = '暂时无法读取你的年度报告，请稍后重试。'
    state.value = 'error'
  }
}

async function readError(response: Response, fallback: string): Promise<string> {
  try {
    const body = (await response.json()) as { message?: string }
    return body.message?.trim() || fallback
  } catch {
    return fallback
  }
}

async function submitLogin(): Promise<void> {
  if (loginBusy.value) return
  const email = loginEmail.value.trim()
  const password = loginPassword.value
  if (!email || !password) {
    loginError.value = '请输入邮箱和密码'
    return
  }
  loginBusy.value = true
  loginError.value = ''
  try {
    const response = await fetch(`${props.apiBase}/api/auth/login`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email, password }),
    })
    if (!response.ok) {
      loginError.value = await readError(response, '邮箱或密码错误')
      return
    }
    const body = (await response.json()) as { token: string }
    storeToken(body.token)
    loginPassword.value = ''
    state.value = 'confirm'
  } catch {
    loginError.value = '网络异常，请稍后再试'
  } finally {
    loginBusy.value = false
  }
}

function logout(): void {
  const oldToken = token.value
  stopBgm()
  clearBgmState()
  bgmUserPaused = false
  storeToken('')
  report.value = null
  state.value = 'login'
  loginError.value = ''
  if (oldToken) {
    void fetch(`${props.apiBase}/api/auth/logout`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${oldToken}` },
    }).catch(() => undefined)
  }
}

function setupObservers(): void {
  observers.forEach((observer) => observer.disconnect())
  observers = []
  if (typeof IntersectionObserver === 'undefined') return
  const reveal = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) entry.target.classList.add('is-visible')
      })
    },
    { threshold: 0.12 },
  )
  document.querySelectorAll('.year-screen').forEach((element) => reveal.observe(element))
  observers.push(reveal)

  const active = new IntersectionObserver(
    (entries) => {
      entries.forEach((entry) => {
        if (entry.isIntersecting) {
          const kind = entry.target.getAttribute('data-screen') as ScreenKind | null
          if (kind) activeScreen.value = kind
        }
      })
    },
    { threshold: 0.45 },
  )
  document.querySelectorAll('.year-screen').forEach((element) => active.observe(element))
  observers.push(active)

  const closingElement = document.querySelector('[data-screen="closing"]')
  if (closingElement) {
    const complete = new IntersectionObserver(
      (entries) => {
        if (completeSent) return
        if (entries.some((entry) => entry.isIntersecting)) {
          completeSent = true
          sendEvent('complete')
        }
      },
      { threshold: 0.4 },
    )
    complete.observe(closingElement)
    observers.push(complete)
  }

}

function sendEvent(event: string, valueMs?: number): void {
  if (!report.value) return
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  if (token.value && !isShared.value) headers.Authorization = `Bearer ${token.value}`
  void fetch(`${props.apiBase}/api/annual-report/events`, {
    method: 'POST',
    headers,
    body: JSON.stringify({ year: report.value.year, event, valueMs }),
    keepalive: true,
  }).catch(() => undefined)
}

function scrollToScreen(kind: ScreenKind): void {
  const element = document.getElementById(`screen-${kind}`)
  if (!element) return
  const reduce = window.matchMedia?.('(prefers-reduced-motion: reduce)').matches
  element.scrollIntoView({ behavior: reduce ? 'auto' : 'smooth', block: 'start' })
}

async function copyShareLink(): Promise<void> {
  const link = shareLink.value
  if (!link) return
  try {
    await navigator.clipboard.writeText(link)
  } catch {
    const textarea = document.createElement('textarea')
    textarea.value = link
    textarea.style.position = 'fixed'
    textarea.style.opacity = '0'
    document.body.appendChild(textarea)
    textarea.select()
    try {
      document.execCommand('copy')
    } finally {
      textarea.remove()
    }
  }
  shareCopied.value = true
  shareMessage.value = '分享链接已复制'
  setTimeout(() => {
    shareCopied.value = false
  }, 2200)
  sendEvent('share_link')
}

async function downloadLongImage(): Promise<void> {
  if (!report.value || !resolvedScript.value || imageBusy.value) return
  imageBusy.value = true
  shareMessage.value = ''
  try {
    const blob = await renderAnnualImage(report.value, resolvedScript.value, !isShared.value)
    const url = URL.createObjectURL(blob)
    const anchor = document.createElement('a')
    anchor.href = url
    anchor.download = `raillog-${report.value.year}-annual-report.png`
    document.body.appendChild(anchor)
    anchor.click()
    anchor.remove()
    setTimeout(() => URL.revokeObjectURL(url), 4000)
    shareMessage.value = '长图已生成'
    sendEvent('share_image')
  } catch {
    shareMessage.value = '长图生成失败，请稍后再试'
  } finally {
    imageBusy.value = false
  }
}

async function submitAsk(): Promise<void> {
  if (askBusy.value || !report.value || !report.value.script) return
  const question = askQuestion.value.trim()
  if (!question) return
  if ([...question].length > 60) {
    askNotice.value = '问题不能超过 60 个字'
    return
  }
  askBusy.value = true
  askNotice.value = ''
  try {
    const response = await fetch(
      `${props.apiBase}/api/annual-report/${report.value.year}/ask`,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token.value}`,
        },
        body: JSON.stringify({ question }),
      },
    )
    if (response.status === 429) {
      const body = (await response.json().catch(() => null)) as AnnualAskResponse | null
      askRemaining.value = 0
      if (body?.answer) askTurns.value.push({ question, answer: body.answer })
      askNotice.value = body?.answer || '今天的 3 次追问已用完，明天再来。'
      askQuestion.value = ''
      return
    }
    if (!response.ok) {
      askNotice.value = await readError(response, '追问暂不可用，请稍后再试')
      return
    }
    const body = (await response.json()) as AnnualAskResponse
    askTurns.value.push({ question, answer: body.answer })
    askRemaining.value = body.remaining
    askQuestion.value = ''
    if (body.remaining <= 0) askNotice.value = '今天的 3 次追问已用完，明天再来。'
  } catch {
    askNotice.value = '网络异常，请稍后再试'
  } finally {
    askBusy.value = false
  }
}

function signed(value: number, suffix = ''): string {
  const sign = value > 0 ? '+' : ''
  return `${sign}${value}${suffix}`
}

function signedDeltaText(value: number, unit: string): string {
  if (value === 0) return `持平`
  return `${value > 0 ? '多' : '少'} ${Math.abs(value)} ${unit}`
}

function signedKmText(value: number): string {
  if (value === 0) return '里程持平'
  return `里程${value > 0 ? '多' : '少'}了 ${formatNumber(Math.abs(value))} 公里`
}

function roleLabel(prototype: string): string {
  return prototypeLabels[prototype] ?? prototype
}

function tripLink(tripId: number): string {
  return `/trip?id=${encodeURIComponent(tripId)}`
}
</script>

<template>
  <div class="year-app">
    <div v-if="state === 'loading'" class="gate-screen" aria-live="polite">
      <div class="gate-card">
        <span class="gate-mark"><TrainFront :size="26" /></span>
        <p class="gate-kicker">RailLog 年度出行报告</p>
        <h1>正在翻开 {{ year }} 年</h1>
        <p class="gate-note">正在整理这一年的铁路记录。报告生成可能需要几分钟，请保持页面打开。</p>
        <span class="loading-bar" aria-hidden="true"></span>
      </div>
    </div>

    <div v-else-if="state === 'login'" class="gate-screen">
      <div class="gate-card">
        <span class="gate-mark"><TrainFront :size="26" /></span>
        <p class="gate-kicker">RailLog 轨记 · {{ year }}</p>
        <h1>登录后查看你的 {{ year }} 年度出行报告</h1>
        <p class="gate-note">用 RailLog 账号登录，查看这一年坐过的车、走过的站和只属于你的数字。</p>
        <form class="login-form" @submit.prevent="submitLogin">
          <label for="year-login-email">邮箱</label>
          <div class="login-input">
            <UserRound :size="18" aria-hidden="true" />
            <input
              id="year-login-email"
              v-model="loginEmail"
              type="email"
              autocomplete="email"
              placeholder="你注册 RailLog 的邮箱"
            />
          </div>
          <label for="year-login-password">密码</label>
          <div class="login-input">
            <CircleUserRound :size="18" aria-hidden="true" />
            <input
              id="year-login-password"
              v-model="loginPassword"
              type="password"
              autocomplete="current-password"
              placeholder="登录密码"
            />
          </div>
          <p v-if="loginError" class="form-error" role="alert"><AlertCircle :size="16" />{{ loginError }}</p>
          <button type="submit" class="primary-button" :disabled="loginBusy">
            {{ loginBusy ? '正在登录' : '登录并查看报告' }}<ArrowRight :size="18" />
          </button>
        </form>
        <p class="gate-hint">
          还没有账号？在 App 内注册并同步行程后，再回到这里登录。
          <a href="/download">前往下载</a>
        </p>
      </div>
    </div>

    <div v-else-if="state === 'confirm'" class="gate-screen">
      <div class="gate-card confirm-card">
        <span class="gate-mark"><CalendarDays :size="26" /></span>
        <p class="gate-kicker">生成前请确认 · {{ year }}</p>
        <h1>准备生成 {{ year }} 年度报告？</h1>
        <p class="gate-note">年度报告仅可生成一次。请先确认已经录入 {{ year }} 年的所有铁路行程；确认后将开始整理报告，生成可能需要几分钟。</p>
        <div class="confirm-notice" role="note">
          <CheckCircle2 :size="19" aria-hidden="true" />
          <span>如果还有漏记或需要补充的行程，请先返回 App 完成录入，再回来生成。</span>
        </div>
        <div class="gate-actions confirm-actions">
          <button class="primary-button" type="button" @click="confirmAnnualReport">
            已确认，开始生成<ArrowRight :size="18" />
          </button>
          <button class="secondary-button" type="button" @click="state = 'login'">稍后再生成</button>
        </div>
      </div>
    </div>

    <div v-else-if="state === 'not-found'" class="gate-screen">
      <div class="gate-card">
        <span class="gate-mark"><CalendarDays :size="26" /></span>
        <p class="gate-kicker">{{ year }} 年度出行报告</p>
        <h1>这一年还没有铁路行程</h1>
        <p class="gate-note">到 App 里记录第一趟车，明年的报告就会从这里开始。</p>
        <div class="gate-actions">
          <a class="primary-button" href="/download"><Download :size="18" />前往下载 RailLog</a>
          <a class="secondary-button" href="/">返回首页</a>
        </div>
      </div>
    </div>

    <div v-else-if="state === 'error'" class="gate-screen">
      <div class="gate-card">
        <span class="gate-mark error"><AlertCircle :size="26" /></span>
        <p class="gate-kicker">{{ year }} 年度出行报告</p>
        <h1>暂时打不开这份报告</h1>
        <p class="gate-note">{{ errorMessage || '请稍后重试。' }}</p>
        <div class="gate-actions">
          <button class="primary-button" type="button" @click="isShared ? loadShared() : loadPrivate()">
            重新加载<ArrowRight :size="18" />
          </button>
          <a v-if="!isShared" class="secondary-button" href="/download">前往下载</a>
        </div>
      </div>
    </div>

    <template v-else-if="state === 'ready' && report && resolvedScript && facts && cover">
      <header class="year-topbar">
        <a class="topbar-brand" href="/">
          <img src="/raillog-icon.png" alt="" />
          <span>RailLog 轨记</span>
        </a>
        <span class="topbar-year">{{ report.year }} 年度出行报告</span>
        <div class="topbar-actions">
          <span v-if="isShared" class="shared-pill">分享页</span>
          <a v-if="isShared" class="topbar-link" :href="`/year/${report.year}`">看我的报告</a>
          <button v-else class="topbar-link" type="button" @click="logout">退出</button>
          <button
            type="button"
            :class="['bgm-button', { playing: bgmPlaying }]"
            :title="bgmPlaying ? '暂停背景音乐' : '播放背景音乐'"
            :aria-label="bgmPlaying ? '暂停背景音乐' : '播放背景音乐'"
            :aria-pressed="bgmPlaying"
            @click="toggleBgm"
          >
            <Pause v-if="bgmPlaying" :size="15" aria-hidden="true" />
            <Play v-else :size="15" aria-hidden="true" />
            <span class="bgm-text">{{ bgmPlaying ? '暂停' : '播放' }}</span>
          </button>
        </div>
      </header>
      <audio
        ref="bgmAudio"
        :src="BGM_SOURCE"
        loop
        preload="auto"
        aria-hidden="true"
        @play="bgmPlaying = true"
        @pause="bgmPlaying = false"
      ></audio>

      <nav class="progress-rail" aria-label="报告章节">
        <button
          v-for="screen in screens"
          :key="screen.kind"
          type="button"
          :class="['rail-dot', { active: activeScreen === screen.kind }]"
          :aria-label="screen.label"
          :title="screen.label"
          @click="scrollToScreen(screen.kind)"
        >
          <span class="rail-dot-line" aria-hidden="true"></span>
          <span class="rail-tooltip">{{ screen.label }}</span>
        </button>
      </nav>

      <main class="year-flow">
        <!-- 开场：封面 -->
        <section
          v-if="hasScreen('cover')"
          id="screen-cover"
          class="year-screen screen-cover is-visible"
          data-screen="cover"
        >
          <div class="screen-inner cover-inner">
            <div class="cover-header">
              <span class="cover-brand"><TrainFront :size="20" /> RailLog 轨记</span>
              <span class="cover-year-tag">{{ report.year }} 年度出行报告</span>
            </div>
            <div class="cover-main">
              <p class="cover-kicker">你的 {{ report.year }}</p>
              <div class="cover-year" aria-hidden="true">{{ report.year }}</div>
              <p class="cover-persona reveal">{{ resolvedScript.persona.name }}</p>
              <p class="cover-title reveal reveal-text">{{ resolvedScript.title }}</p>
              <p class="cover-subtitle reveal reveal-text">{{ resolvedScript.subtitle }}</p>
            </div>
            <dl class="cover-stats reveal reveal-text">
              <div>
                <dt>趟行程</dt>
                <dd>{{ formatNumber(cover.trips, 0) }}</dd>
              </div>
              <div>
                <dt>公里</dt>
                <dd>{{ formatNumber(cover.km, 0) }}</dd>
              </div>
              <div>
                <dt>到访车站</dt>
                <dd>{{ formatNumber(cover.stations, 0) }}</dd>
              </div>
            </dl>
            <div class="cover-foot">
              <p v-if="updating" class="cover-note">数据截至 {{ formatDateLabel(report.dataThrough) }}，报告仍在更新</p>
              <button class="scroll-hint" type="button" @click="scrollToScreen('keyword')">
                向下翻页<ArrowRight :size="16" />
              </button>
            </div>
          </div>
        </section>

        <!-- 开场：年度关键词 -->
        <section
          v-if="hasScreen('keyword')"
          id="screen-keyword"
          class="year-screen screen-keyword"
          data-screen="keyword"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('keyword')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>这一年</em>
            </div>
            <div class="keyword-stage">
              <span class="keyword-mark" aria-hidden="true">「</span>
              <h2 class="keyword-word reveal">{{ resolvedScript.keyword }}</h2>
              <span class="keyword-mark close" aria-hidden="true">」</span>
            </div>
            <p class="keyword-copy reveal reveal-text">{{ keywordFactLine }}</p>
            <p class="keyword-sub reveal reveal-text">{{ resolvedScript.sections.comparison }}</p>
          </div>
        </section>

        <!-- 第一幕：年度票根 -->
        <section
          v-if="hasScreen('overview')"
          id="screen-overview"
          class="year-screen screen-overview"
          data-screen="overview"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('overview')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>年度速写</em>
            </div>
            <p class="section-kicker reveal">{{ report.year }} · RAILLOG YEARBOOK</p>
            <h2 class="section-title reveal">如果把这一年<br />印成一张车票</h2>
            <div class="year-ticket reveal reveal-text">
              <div class="ticket-stamp"><TrainFront :size="25" /><span>年度<br />通行证</span></div>
              <div class="ticket-main">
                <span class="ticket-eyebrow">这一年，你一共</span>
                <strong>{{ formatNumber(cover.trips, 0) }}<small> 趟</small></strong>
                <span class="ticket-route">{{ formatNumber(cover.km, 0) }} 公里 · {{ formatNumber(cover.stations, 0) }} 座车站</span>
              </div>
              <div class="ticket-side"><span>RAIL<br />MEMORY</span><strong>{{ String(report.year).slice(-2) }}</strong></div>
            </div>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.opening }}</p>
          </div>
        </section>

        <!-- 第一幕：你是哪种旅人 -->
        <section
          v-if="hasScreen('persona') && persona"
          id="screen-persona"
          class="year-screen screen-persona"
          data-screen="persona"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('persona')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>铁路人格</em>
            </div>
            <div class="persona-hero reveal">
              <p class="section-kicker">{{ roleLabel(persona.prototype) }}</p>
              <h2>{{ resolvedScript.persona.name }}</h2>
              <p class="persona-oneliner">{{ resolvedScript.persona.oneLiner }}</p>
            </div>
            <ul class="trait-list">
              <li v-for="(trait, index) in persona.traits" :key="trait.key" class="trait-card reveal reveal-text">
                <span class="trait-index">{{ String(index + 1).padStart(2, '0') }}</span>
                <div class="trait-main">
                  <span class="trait-label">{{ trait.label }}</span>
                  <strong>{{ traitValue(trait) }}</strong>
                </div>
                <p>{{ resolvedScript.persona.traits[index] ?? '' }}</p>
              </li>
            </ul>
            <p class="site-share reveal reveal-text">
              <Sparkles :size="17" />
              按当前分类，约 <strong>{{ siteShareText }}</strong> 的年度用户与你同组
              <span>（{{ formatNumber(cover.totalUsers, 0) }} 位有年度行程记录的用户）</span>
            </p>
          </div>
        </section>

        <!-- 第一幕：行迹解读 -->
        <section
          v-if="hasScreen('inference') && travel && inferences"
          id="screen-inference"
          class="year-screen screen-inference"
          data-screen="inference"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('inference')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>行迹解读</em>
            </div>
            <p class="section-kicker reveal">行迹解读 · 仅供参照</p>
            <h2 class="section-title reveal">从记录里，<br />读出一点猜测</h2>
            <p class="inference-disclaimer reveal reveal-text">
              根据你的行程节奏、里程、地理分布与单日安排做出的试探性推测，不是事实判断。
            </p>
            <div class="inference-grid">
              <article class="inference-card reveal reveal-text">
                <span class="inference-tag"><MapPin :size="14" />地理结构 · 推测</span>
                <h3>{{ inferences.geography.label }}</h3>
                <p>{{ inferences.geography.summary }}</p>
              </article>
              <article class="inference-card reveal reveal-text">
                <span class="inference-tag"><Route :size="14" />出行目的 · 推测</span>
                <h3>{{ inferences.purpose.label }}</h3>
                <p>{{ inferences.purpose.summary }}</p>
              </article>
              <article class="inference-card reveal reveal-text">
                <span class="inference-tag"><CalendarDays :size="14" />节奏特征 · 推测</span>
                <h3>{{ inferences.rhythm.label }}</h3>
                <p>{{ inferences.rhythm.summary }}</p>
              </article>
              <article class="inference-card reveal reveal-text">
                <span class="inference-tag"><TrainFront :size="14" />行程形态 · 推测</span>
                <h3>{{ inferences.forms.label }}</h3>
                <p>{{ inferences.forms.summary }}</p>
              </article>
            </div>
            <div v-if="detailList.length > 0" class="inference-detail-block">
              <h3 class="inference-subtitle reveal reveal-text">记录里的细节</h3>
              <div class="insight-stack">
                <article
                  v-for="item in detailList"
                  :key="`${item.title}-${item.body}`"
                  class="insight-card reveal reveal-text"
                >
                  <span class="insight-tag">细节</span>
                  <h3>{{ item.title }}</h3>
                  <p>{{ item.body }}</p>
                  <div v-if="insightTripIds(item).length > 0" class="insight-links">
                    <a
                      v-for="tripId in insightTripIds(item)"
                      :key="tripId"
                      class="trip-link"
                      :href="tripLink(tripId)"
                    >
                      查看原行程 #{{ tripId }}<ArrowRight :size="15" />
                    </a>
                  </div>
                </article>
              </div>
            </div>
          </div>
        </section>

        <!-- 第二幕：这一年走到多远 -->
        <section
          v-if="hasScreen('journey') && journey"
          id="screen-journey"
          class="year-screen screen-journey"
          data-screen="journey"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('journey')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>{{ tier === 'minimal' ? '你的第一年' : '走了多远' }}</em>
            </div>
            <h2 class="section-title reveal">{{ tier === 'minimal' ? '你的第一年' : '走了多远' }}</h2>
            <div class="journey-number reveal">
              <span class="big-number">{{ formatNumber(cover.km) }}</span>
              <span class="big-unit">公里</span>
            </div>
            <p class="journey-sub reveal reveal-text">
              这一年，你坐了 <strong>{{ formatNumber(cover.trips, 0) }}</strong> 趟车，
              到访 <strong>{{ formatNumber(cover.stations, 0) }}</strong> 个车站<template v-if="cover.cities !== null">，
              去了 <strong>{{ formatNumber(cover.cities, 0) }}</strong> 座城市</template>。
            </p>
            <div v-if="journey.prev && journey.delta" class="delta-row reveal reveal-text">
              <span :class="['delta-chip', journey.delta.trips > 0 ? 'up' : journey.delta.trips < 0 ? 'down' : 'flat']">
                {{ signedDeltaText(journey.delta.trips, '趟') }}
              </span>
              <span :class="['delta-chip', journey.delta.km > 0 ? 'up' : journey.delta.km < 0 ? 'down' : 'flat']">
                {{ signedKmText(journey.delta.km) }}
              </span>
              <span :class="['delta-chip', journey.delta.newStations > 0 ? 'up' : journey.delta.newStations < 0 ? 'down' : 'flat']">
                新站 {{ signed(journey.delta.newStations, ' 个') }}
              </span>
            </div>
            <div class="lifetime-block reveal reveal-text">
              <div class="lifetime-head">
                <span>生涯累计 {{ formatNumber(journey.lifetimeKm) }} 公里</span>
                <strong v-if="journey.lifetimeShare !== null">今年占 {{ formatPercent(journey.lifetimeShare) }}</strong>
                <strong v-else>生涯记录的第 {{ journey.yearsRecorded }} 年</strong>
              </div>
              <div class="lifetime-track" role="img" :aria-label="`今年里程占生涯 ${formatPercent(journey.lifetimeShare ?? 0)}`">
                <span :style="{ width: `${Math.min(100, Math.max(0, (journey.lifetimeShare ?? 0) * 100))}%` }"></span>
              </div>
              <p class="lifetime-meta">有行程记录的自然年：{{ journey.yearsRecorded }} 年</p>
            </div>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.comparison }}</p>
          </div>
        </section>

        <!-- 第二幕：你的出发节奏 -->
        <section
          v-if="hasScreen('rhythm') && travel"
          id="screen-rhythm"
          class="year-screen screen-rhythm"
          data-screen="rhythm"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('rhythm')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>出行节奏</em>
            </div>
            <h2 class="section-title reveal">你的出发，<br />有自己的时刻表</h2>
            <p class="rhythm-lead reveal reveal-text">这一年有 {{ travel.activeDays }} 个不同的出行日，分布在 {{ travel.activeMonths }} 个月里。</p>
            <div class="quarter-chart reveal reveal-text" aria-label="四个季度的行程数量">
              <div v-for="(count, index) in travel.quarterTrips" :key="index" class="quarter-column">
                <strong>{{ count }}</strong>
                <span class="quarter-track"><i :style="{ height: `${quarterHeight(count)}%` }"></i></span>
                <small>{{ ['春', '夏', '秋', '冬'][index] }}</small>
              </div>
            </div>
            <div class="rhythm-details reveal reveal-text">
              <article>
                <span>一周里的选择</span>
                <strong>{{ formatPercent(travel.weekendTrips / Math.max(1, travel.weekendTrips + travel.weekdayTrips)) }}</strong>
                <small>记录在周末 · {{ travel.weekendTrips }} 趟</small>
              </article>
              <article v-if="travel.longestActiveStreak > 1">
                <span>最连贯的一段</span>
                <strong>{{ travel.longestActiveStreak }} 天</strong>
                <small>{{ formatDateShort(travel.streakFrom ?? '') }} – {{ formatDateShort(travel.streakTo ?? '') }} 连续有行程</small>
              </article>
              <article v-if="travel.timedTrips > 0">
                <span>发车时刻偏好</span>
                <strong>{{ daypartNames[topDaypartIndex] }}</strong>
                <small>在已填写发车时间的 {{ travel.timedTrips }} 趟中出现最多</small>
              </article>
              <article v-if="travel.timedTrips > 0">
                <span>夜间出发</span>
                <strong>{{ formatPercent(travel.nightShare) }}</strong>
                <small>按已有发车时间记录计算</small>
              </article>
            </div>
            <p class="section-copy reveal reveal-text">季度柱形依据出发日期统计；时段偏好只计算已填写发车时间的记录。</p>
          </div>
        </section>

        <!-- 第二幕：十二个月的起伏 -->
        <section
          v-if="hasScreen('shape') && shape"
          id="screen-shape"
          class="year-screen screen-shape"
          data-screen="shape"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('shape')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>这一年的形状</em>
            </div>
            <h2 class="section-title reveal">这一年的形状</h2>
            <div class="month-matrix reveal" role="img" aria-label="十二个月的出行点阵">
              <div
                v-for="(count, index) in shape.byMonth"
                :key="index"
                class="month-col"
                :title="`${index + 1} 月：${count} 趟`"
              >
                <div class="month-dots">
                  <span
                    v-for="level in 6"
                    :key="level"
                    :class="['month-dot', { filled: level <= monthLevel(count) }]"
                  ></span>
                </div>
                <span class="month-label">{{ index + 1 }}</span>
              </div>
            </div>
            <div class="shape-stats reveal reveal-text">
              <div>
                <span>最忙的月份</span>
                <strong>{{ shape.busiestMonth }} 月 · {{ shape.byMonth[shape.busiestMonth - 1] }} 趟</strong>
              </div>
              <div>
                <span>最安静的月份</span>
                <strong>{{ shape.quietestMonth }} 月 · {{ shape.byMonth[shape.quietestMonth - 1] }} 趟</strong>
              </div>
              <div>
                <span>上半年 / 下半年</span>
                <strong>{{ shape.firstHalf }} / {{ shape.secondHalf }} 趟</strong>
              </div>
              <div v-if="shape.longestGapDays !== null">
                <span>最长空档</span>
                <strong>{{ shape.longestGapDays }} 天</strong>
                <small>{{ formatDateShort(shape.gapFrom ?? '') }} – {{ formatDateShort(shape.gapTo ?? '') }}</small>
              </div>
            </div>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.shape }}</p>
          </div>
        </section>

        <!-- 第三幕：年初与年末 -->
        <section
          v-if="hasScreen('bookends') && shape"
          id="screen-bookends"
          class="year-screen screen-bookends"
          data-screen="bookends"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('bookends')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>年初与年末</em>
            </div>
            <h2 class="section-title reveal">从第一程，<br />到最后一程</h2>
            <div class="bookend-line reveal reveal-text">
              <a :href="tripLink(shape.firstTrip.tripId)" class="bookend-stop">
                <span class="bookend-mark">01</span><span class="bookend-caption">今年的第一程</span>
                <strong>{{ shape.firstTrip.trainNumber }}</strong>
                <small>{{ formatDateLabel(shape.firstTrip.date) }}</small>
              </a>
              <span class="bookend-connector" aria-hidden="true"><i></i><i></i><i></i><i></i><i></i></span>
              <a :href="tripLink(shape.lastTrip.tripId)" class="bookend-stop end">
                <span class="bookend-mark">{{ String(cover.trips).padStart(2, '0') }}</span><span class="bookend-caption">今年的最后一程</span>
                <strong>{{ shape.lastTrip.trainNumber }}</strong>
                <small>{{ formatDateLabel(shape.lastTrip.date) }}</small>
              </a>
            </div>
            <p class="bookend-route reveal reveal-text">{{ shape.firstTrip.trainNumber }} 开启记录，{{ shape.lastTrip.trainNumber }} 为这一年的行程落款。</p>
            <p v-if="shape.longestGapDays !== null" class="section-copy reveal reveal-text">两次出发之间最长隔了 {{ shape.longestGapDays }} 天（{{ formatDateShort(shape.gapFrom ?? '') }} 至 {{ formatDateShort(shape.gapTo ?? '') }}）。这里记录的是行程间隔，不代表这段时间没有出行。</p>
          </div>
        </section>

        <!-- 第三幕：足迹扩张 -->
        <section
          v-if="hasScreen('places') && places"
          id="screen-places"
          class="year-screen screen-places"
          data-screen="places"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('places')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>新去的地方</em>
            </div>
            <h2 class="section-title reveal">新去的地方</h2>
            <div class="places-counts reveal">
              <div>
                <strong>{{ formatNumber(places.newStations, 0) }}</strong>
                <span>座新车站</span>
              </div>
              <div v-if="places.newCities !== null">
                <strong>{{ formatNumber(places.newCities, 0) }}</strong>
                <span>座新城市</span>
              </div>
              <div>
                <strong>{{ formatNumber(places.newRoutes, 0) }}</strong>
                <span>条新线路</span>
              </div>
            </div>
            <ul v-if="places.samples.length > 0" class="place-chips reveal reveal-text">
              <li v-for="sample in places.samples" :key="`${sample.tripId}-${sample.name}`">
                <a :href="tripLink(sample.tripId)">
                  <MapPin :size="16" />{{ sample.name }}
                </a>
              </li>
            </ul>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.newPlaces }}</p>
          </div>
        </section>

        <!-- 第三幕：反复经过的线 -->
        <section
          v-if="hasScreen('routes') && travel"
          id="screen-routes"
          class="year-screen screen-routes"
          data-screen="routes"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('routes')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>常走的线</em>
            </div>
            <h2 class="section-title reveal">有些路，<br />会不止走一遍</h2>
            <p class="routes-intro reveal reveal-text">{{ travel.uniqueRoutes }} 条不同区间，组成这一年的路线底色。</p>
            <div v-if="travel.topCorridors.length" class="corridor-list reveal reveal-text">
              <div v-for="(route, index) in travel.topCorridors" :key="`${route.fromStation}-${route.toStation}`" class="corridor-row">
                <span class="corridor-index">{{ String(index + 1).padStart(2, '0') }}</span>
                <strong>{{ route.fromStation }}</strong><span class="corridor-line" aria-hidden="true"></span><strong>{{ route.toStation }}</strong>
                <small>同一区间记录 {{ route.count }} 趟</small>
              </div>
            </div>
            <div v-if="travel.topCities.length" class="city-ribbon reveal reveal-text">
              <span>记录里常出现的城市</span>
              <strong v-for="city in travel.topCities" :key="city.name">{{ city.name }}<small>{{ city.count }} 趟关联记录</small></strong>
            </div>
            <p class="section-copy reveal reveal-text">区间按不区分方向的车站组合统计；城市只在站点城市资料可匹配时计入。</p>
          </div>
        </section>

        <!-- 第三幕：把某一天放大 -->
        <section
          v-if="hasScreen('day') && day && selectedDay"
          id="screen-day"
          class="year-screen screen-day"
          data-screen="day"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('day')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>某一天</em>
            </div>
            <h2 class="section-title reveal">某一天</h2>
            <p class="day-date reveal">{{ formatDateLabel(selectedDay.date) }}</p>
            <p class="day-story reveal reveal-text">{{ dayStoryText }}</p>
            <ol class="day-timeline reveal reveal-text">
              <li v-for="trip in selectedDay.timeline" :key="trip.tripId">
                <a :href="tripLink(trip.tripId)">
                  <div class="timeline-time">
                    <strong>{{ trip.departure ?? '--:--' }}</strong>
                    <span>{{ trip.arrival ?? '--:--' }}</span>
                  </div>
                  <div class="timeline-main">
                    <span class="timeline-train"><TrainFront :size="15" />{{ trip.trainNumber }}</span>
                    <strong>{{ trip.fromStation }} → {{ trip.toStation }}</strong>
                  </div>
                  <span class="timeline-km">{{ trip.km > 0 ? `${formatNumber(trip.km)} km` : '' }}</span>
                </a>
              </li>
            </ol>
          </div>
        </section>

        <!-- 第四幕：年度纪录 -->
        <section
          v-if="hasScreen('records')"
          id="screen-records"
          class="year-screen screen-records"
          data-screen="records"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('records')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>年度之最</em>
            </div>
            <h2 class="section-title reveal">年度之最</h2>
            <div class="record-grid">
              <a
                v-for="card in recordCards"
                :key="card.key"
                :href="tripLink(card.tripId)"
                class="record-card reveal reveal-text"
              >
                <span class="record-label">{{ card.label }}</span>
                <strong class="record-value">{{ card.value }}</strong>
                <p class="record-detail">{{ card.detail }}</p>
                <span class="record-meta">{{ card.meta }} · 查看原行程<ArrowRight :size="14" /></span>
              </a>
            </div>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.milestone }}</p>
          </div>
        </section>

        <!-- 第四幕：少见的足迹 -->
        <section
          v-if="hasScreen('society') && society"
          id="screen-society"
          class="year-screen screen-society"
          data-screen="society"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('society')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>只属于你的</em>
            </div>
            <h2 class="section-title reveal">只属于你的</h2>
            <div v-if="society.percentile !== null" class="percentile-block reveal">
              <p class="percentile-value">超过全站 {{ formatNumber(society.percentile) }}% 的人</p>
              <div class="percentile-track" role="img" :aria-label="`足迹稀有度超过 ${formatNumber(society.percentile)}% 的人`">
                <span :style="{ width: `${Math.min(100, Math.max(0, society.percentile))}%` }"></span>
              </div>
              <p class="percentile-note">按到访车站、乘坐线路与车次的稀有程度综合计算</p>
            </div>
            <div v-if="rareGroups.length > 0" class="rare-grid reveal reveal-text">
              <div v-for="group in rareGroups" :key="group.key" class="rare-group">
                <h3>{{ group.title }}</h3>
                <ul>
                  <li v-for="item in group.items" :key="item.name">
                    <span>{{ item.name }}</span>
                    <small>全站 {{ item.siteUsers }} 人</small>
                  </li>
                </ul>
              </div>
            </div>
            <article
              v-for="item in rareItems"
              :key="`${item.title}-${item.body}`"
              class="insight-card rare-insight reveal reveal-text"
            >
              <span class="insight-tag">稀有</span>
              <h3>{{ item.title }}</h3>
              <p>{{ item.body }}</p>
            </article>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.ranking }}</p>
          </div>
        </section>

        <!-- 第四幕：解锁与成长 -->
        <section
          v-if="hasScreen('achievements') && achievements"
          id="screen-achievements"
          class="year-screen screen-achievements"
          data-screen="achievements"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('achievements')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>成就</em>
            </div>
            <h2 class="section-title reveal">这一年解锁的成就</h2>
            <div class="achievements-summary reveal">
              <div>
                <strong>{{ achievements.unlocked }}</strong>
                <span>项新成就</span>
              </div>
              <div>
                <strong>+{{ achievements.experience }}</strong>
                <span>点经验</span>
              </div>
            </div>
            <ul class="achievement-grid reveal reveal-text">
              <li v-for="item in achievements.samples" :key="item.id">
                <span class="material-icon achievement-icon" aria-hidden="true">{{ achievementIcon(item.icon) }}</span>
                <strong>{{ item.title }}</strong>
              </li>
            </ul>
            <p class="section-copy reveal reveal-text">{{ resolvedScript.sections.achievements }}</p>
            <a class="inline-link reveal reveal-text" :href="`/user?id=${encodeURIComponent(report.userId)}`">
              查看全部成就<ArrowRight :size="16" />
            </a>
          </div>
        </section>

        <!-- 尾声：下一站 -->
        <section
          v-if="hasScreen('closing')"
          id="screen-closing"
          class="year-screen screen-closing"
          data-screen="closing"
        >
          <div class="screen-inner">
            <div class="screen-meta">
              <span>{{ String(screenNumber('closing')).padStart(2, '0') }}</span>
              <span>{{ screens.length }}</span>
              <em>明年见</em>
            </div>
            <h2 class="section-title reveal">明年见</h2>
            <p class="closing-copy reveal">{{ resolvedScript.closing }}</p>

            <div class="closing-section reveal reveal-text">
              <h3><Sparkles :size="18" />明年可以试试</h3>
              <ul class="suggestion-list">
                <li v-for="suggestion in resolvedScript.nextYear.suggestions" :key="suggestion">
                  {{ suggestion }}
                </li>
              </ul>
            </div>

            <div class="closing-section data-health reveal reveal-text">
              <h3><WalletCards :size="18" />数据体检</h3>
              <p v-if="healthItems.length === 0" class="health-ok">
                <CheckCircle2 :size="17" />当前检查的里程与到达时间字段均已填写；这不代表所有行程信息都完整。
              </p>
              <ul v-else class="health-list">
                <li v-for="item in healthItems" :key="item.key">
                  <div>
                    <strong>{{ item.label }}</strong>
                    <span>{{ item.hint }}</span>
                  </div>
                  <a href="/download">回 App 修改<ArrowRight :size="14" /></a>
                </li>
              </ul>
            </div>

            <div v-if="!isShared" class="closing-section ask-panel reveal reveal-text">
              <h3><Sparkles :size="18" />问问你的 {{ report.year }}</h3>
              <p v-if="!report.script" class="ask-disabled-note">
                互动追问暂时不可用，报告仍以模板文字完整呈现。
              </p>
              <template v-else>
                <ul v-if="askTurns.length > 0" class="ask-turns">
                  <li v-for="(turn, index) in askTurns" :key="index">
                    <p class="ask-q">你：{{ turn.question }}</p>
                    <p class="ask-a">{{ turn.answer }}</p>
                  </li>
                </ul>
                <form class="ask-form" @submit.prevent="submitAsk">
                  <label for="annual-ask-input">问一个关于这一年的问题</label>
                  <div class="ask-input-row">
                    <input
                      id="annual-ask-input"
                      v-model="askQuestion"
                      type="text"
                      maxlength="60"
                      :disabled="askBusy || askRemaining <= 0"
                      placeholder="比如：我今年最像哪一天？"
                      autocomplete="off"
                    />
                    <button type="submit" :disabled="askBusy || askRemaining <= 0 || !askQuestion.trim()">
                      发送<ArrowRight :size="17" />
                    </button>
                  </div>
                  <p class="ask-meta">
                    <span v-if="askRemaining > 0">今天还可以追问 {{ askRemaining }} 次</span>
                    <span v-else>今天的 3 次追问已用完</span>
                    <span v-if="askNotice" class="ask-notice" role="status">{{ askNotice }}</span>
                  </p>
                </form>
              </template>
            </div>
            <div v-else class="closing-section shared-cta reveal reveal-text">
              <h3><UserRound :size="18" />也想看看自己的这一年？</h3>
              <p>登录 RailLog 账号，就能打开属于你的年度出行报告。</p>
              <a class="primary-button" :href="`/year/${report.year}`">看我的 {{ report.year }} 报告<ArrowRight :size="18" /></a>
            </div>

            <div class="closing-section share-panel reveal reveal-text">
              <h3><Download :size="18" />分享这一年</h3>
              <div class="share-actions">
                <button type="button" class="secondary-button" @click="copyShareLink">
                  {{ shareCopied ? '链接已复制' : '复制分享链接' }}<Route :size="16" />
                </button>
                <button type="button" class="secondary-button" :disabled="imageBusy" @click="downloadLongImage">
                  {{ imageBusy ? '正在生成长图' : '下载长图' }}<Download :size="16" />
                </button>
              </div>
              <p class="share-note">长图包含报告中的全部章节与统计；分享页默认隐藏票价。</p>
              <p v-if="shareMessage" class="share-message" role="status">{{ shareMessage }}</p>
            </div>

            <a class="app-deep-link reveal reveal-text" href="/download">
              <span><TrainFront :size="18" />在 App 里查看完整行程与修改行程</span>
              <ArrowRight :size="18" />
            </a>

            <footer class="year-footer">
              <p>数据截至 {{ formatDateLabel(report.dataThrough) }}<template v-if="updating">，报告仍在更新</template></p>
              <p>RailLog 轨记 · {{ report.year }} 年度出行报告</p>
            </footer>
          </div>
        </section>
      </main>
    </template>
  </div>
</template>

<style scoped>
.year-app {
  min-height: 100vh;
  background: var(--year-paper);
  color: var(--year-ink);
}

/* ---- 顶部与进度 ---- */
.year-topbar {
  position: fixed;
  inset: 0 0 auto;
  z-index: 30;
  height: 58px;
  padding: 0 max(18px, calc((100vw - 1180px) / 2));
  display: flex;
  align-items: center;
  gap: 14px;
  background: color-mix(in srgb, var(--year-paper) 88%, transparent);
  border-bottom: 1px solid var(--year-line);
  backdrop-filter: blur(12px);
}
.topbar-brand {
  display: inline-flex;
  align-items: center;
  gap: 9px;
  font-weight: 750;
}
.topbar-brand img {
  width: 28px;
  height: 28px;
  border-radius: 7px;
}
.topbar-year {
  color: var(--year-muted);
  font-size: 13px;
}
.topbar-actions {
  margin-left: auto;
  display: flex;
  align-items: center;
  gap: 10px;
}
.topbar-link {
  padding: 6px 12px;
  border: 1px solid var(--year-line);
  border-radius: 999px;
  background: transparent;
  color: var(--year-muted);
  font: inherit;
  font-size: 13px;
  cursor: pointer;
}
.topbar-link:hover {
  color: var(--year-ink);
  border-color: var(--year-ink);
}
.bgm-button {
  min-height: 32px;
  padding: 0 10px 0 8px;
  display: inline-flex;
  align-items: center;
  gap: 5px;
  border: 1px solid var(--year-line);
  border-radius: 999px;
  background: transparent;
  color: var(--year-muted);
  font: inherit;
  font-size: 12px;
  font-weight: 650;
  cursor: pointer;
  transition: border-color .15s ease, color .15s ease, background .15s ease;
}
.bgm-button:hover {
  color: var(--year-ink);
  border-color: var(--year-ink);
}
.bgm-button.playing {
  color: var(--year-red);
  border-color: color-mix(in srgb, var(--year-red) 50%, transparent);
  background: var(--year-red-soft);
}
.shared-pill {
  padding: 4px 10px;
  border-radius: 999px;
  background: var(--year-red-soft);
  color: var(--year-red);
  font-size: 12px;
  font-weight: 700;
}
.progress-rail {
  position: fixed;
  right: 22px;
  top: 50%;
  z-index: 25;
  transform: translateY(-50%);
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.rail-dot {
  position: relative;
  width: 18px;
  height: 18px;
  padding: 0;
  display: grid;
  place-items: center;
  border: 0;
  background: transparent;
  cursor: pointer;
}
.rail-dot-line {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--year-line);
  transition: transform .2s ease, background .2s ease;
}
.rail-dot.active .rail-dot-line,
.rail-dot:hover .rail-dot-line {
  background: var(--year-red);
  transform: scale(1.5);
}
.rail-tooltip {
  position: absolute;
  right: 24px;
  top: 50%;
  transform: translateY(-50%);
  padding: 4px 8px;
  border-radius: 6px;
  background: var(--year-ink);
  color: var(--year-paper);
  font-size: 12px;
  white-space: nowrap;
  opacity: 0;
  pointer-events: none;
  transition: opacity .15s ease;
}
.rail-dot:hover .rail-tooltip {
  opacity: 1;
}

/* ---- 屏幕通用 ---- */
.year-flow {
  padding-top: 58px;
}
.year-screen {
  position: relative;
  min-height: 100svh;
  padding: clamp(42px, 7vw, 88px) clamp(20px, 6vw, 64px);
  display: grid;
  align-items: center;
  scroll-snap-align: start;
  scroll-margin-top: 58px;
  border-bottom: 1px solid var(--year-line);
}
.screen-inner {
  width: 100%;
  max-width: 760px;
  margin: 0 auto;
  min-width: 0;
}
.screen-meta {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-bottom: 26px;
  color: var(--year-muted);
  font-size: 12px;
  letter-spacing: .08em;
}
.screen-meta span:first-child {
  color: var(--year-red);
  font-weight: 750;
}
.screen-meta em {
  margin-left: auto;
  font-style: normal;
  letter-spacing: .14em;
  text-transform: uppercase;
}
.section-kicker {
  margin: 0 0 8px;
  color: var(--year-red);
  font-size: 14px;
  font-weight: 750;
  letter-spacing: .12em;
}
.section-title {
  margin: 0 0 30px;
  font-family: var(--year-serif);
  font-size: clamp(34px, 5.4vw, 56px);
  font-weight: 700;
  letter-spacing: 0;
  line-height: 1.1;
}
.section-copy {
  margin: 32px 0 0;
  padding-top: 22px;
  border-top: 1px solid var(--year-line);
  color: var(--year-muted);
  font-size: 16px;
  line-height: 1.8;
}
.reveal {
  opacity: 0;
  transform: translateY(18px);
  transition: opacity .55s ease, transform .55s ease;
}
.reveal-text {
  transition-delay: .2s;
}
.year-screen.is-visible .reveal {
  opacity: 1;
  transform: none;
}

/* ---- 封面 ---- */
.screen-cover {
  margin-top: -58px;
  padding: 86px clamp(20px, 6vw, 64px) 36px;
  border-bottom: 0;
  background:
    radial-gradient(circle at 82% 18%, rgba(179, 38, 30, .28), transparent 34%),
    radial-gradient(circle at 12% 88%, rgba(243, 236, 221, .08), transparent 36%),
    var(--year-cover);
  color: var(--year-cover-ink);
}
.screen-cover::after {
  content: '';
  position: absolute;
  inset: auto 0 0;
  height: 1px;
  background: linear-gradient(90deg, transparent, var(--year-cover-muted), transparent);
}
.cover-inner {
  max-width: 760px;
  display: flex;
  flex-direction: column;
  min-height: calc(100svh - 122px);
}
.cover-header {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  margin-bottom: clamp(36px, 6vh, 72px);
  color: var(--year-cover-muted);
  font-size: 13px;
  letter-spacing: .1em;
}
.cover-brand {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  color: var(--year-cover-ink);
  font-weight: 700;
}
.cover-kicker {
  margin: 0 0 4px;
  color: #ff9c8f;
  font-size: 15px;
  font-weight: 700;
  letter-spacing: .22em;
}
.cover-year {
  margin-left: -.06em;
  font-family: var(--year-serif);
  font-size: clamp(88px, 18vw, 190px);
  font-weight: 700;
  line-height: .92;
  letter-spacing: -.04em;
  color: var(--year-cover-ink);
}
.cover-persona {
  margin: clamp(14px, 3vh, 28px) 0 8px;
  font-family: var(--year-serif);
  font-size: clamp(38px, 7vw, 68px);
  font-weight: 700;
  line-height: 1.1;
}
.cover-title {
  margin: 0;
  font-size: clamp(19px, 2.6vw, 25px);
  font-weight: 600;
  line-height: 1.5;
}
.cover-subtitle {
  margin: 8px 0 0;
  color: var(--year-cover-muted);
  font-size: clamp(15px, 2vw, 18px);
}
.cover-stats {
  display: grid;
  grid-template-columns: repeat(3, minmax(0, 1fr));
  gap: 16px;
  margin: auto 0 0;
  padding-top: clamp(28px, 5vh, 56px);
}
.cover-stats div {
  min-width: 0;
  padding-top: 16px;
  border-top: 1px solid rgba(243, 236, 221, .22);
}
.cover-stats dt {
  color: var(--year-cover-muted);
  font-size: 12px;
  letter-spacing: .08em;
}
.cover-stats dd {
  margin: 6px 0 0;
  font-family: var(--year-serif);
  font-size: clamp(28px, 4.4vw, 44px);
  font-weight: 700;
  overflow-wrap: anywhere;
}
.cover-foot {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 16px;
  margin-top: 26px;
}
.cover-note {
  margin: 0;
  color: var(--year-cover-muted);
  font-size: 12px;
}
.scroll-hint {
  margin-left: auto;
  padding: 9px 14px;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  border: 1px solid rgba(243, 236, 221, .34);
  border-radius: 999px;
  background: transparent;
  color: var(--year-cover-ink);
  font: inherit;
  font-size: 13px;
  cursor: pointer;
}
.scroll-hint:hover {
  border-color: var(--year-cover-ink);
}
.scroll-hint svg {
  transform: rotate(90deg);
}

/* ---- 关键词 ---- */
.screen-keyword {
  background: var(--year-paper-deep);
}
.keyword-stage {
  display: flex;
  align-items: flex-start;
  gap: 4px;
  margin: 6px 0 28px;
}
.keyword-word {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(92px, 22vw, 210px);
  font-weight: 700;
  line-height: 1;
  letter-spacing: -.04em;
  color: var(--year-red);
}
.keyword-mark {
  color: var(--year-line);
  font-family: var(--year-serif);
  font-size: clamp(52px, 10vw, 110px);
  line-height: 1;
}
.keyword-mark.close {
  align-self: flex-end;
}
.keyword-copy {
  max-width: 620px;
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(21px, 3vw, 29px);
  line-height: 1.65;
}
.keyword-sub {
  margin: 22px 0 0;
  color: var(--year-muted);
  font-size: 15px;
  line-height: 1.8;
}

/* ---- 人格 ---- */
.persona-hero h2 {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(48px, 9vw, 92px);
  line-height: 1.05;
}
.persona-oneliner {
  margin: 16px 0 0;
  color: var(--year-muted);
  font-size: clamp(17px, 2.4vw, 21px);
  line-height: 1.7;
}
.trait-list {
  margin: 36px 0 0;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 12px;
}
.trait-card {
  padding: 18px 20px;
  display: grid;
  grid-template-columns: 34px minmax(0, 1fr);
  gap: 6px 14px;
  align-items: start;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
}
.trait-index {
  grid-row: span 2;
  color: var(--year-red);
  font-family: var(--year-serif);
  font-size: 18px;
  font-weight: 700;
}
.trait-main {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 14px;
}
.trait-label {
  color: var(--year-muted);
  font-size: 13px;
}
.trait-main strong {
  font-family: var(--year-serif);
  font-size: 26px;
}
.trait-card p {
  margin: 0;
  color: var(--year-muted);
  font-size: 14px;
  line-height: 1.65;
}
.site-share {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 6px;
  margin: 28px 0 0;
  font-size: 14px;
  line-height: 1.7;
}
.site-share svg {
  color: var(--year-red);
}
.site-share span {
  color: var(--year-muted);
}

/* ---- 里程 ---- */
.journey-number {
  display: flex;
  align-items: baseline;
  gap: 12px;
  margin: 4px 0 12px;
}
.big-number {
  font-family: var(--year-serif);
  font-size: clamp(68px, 16vw, 150px);
  font-weight: 700;
  line-height: 1;
  letter-spacing: -.04em;
  overflow-wrap: anywhere;
}
.big-unit {
  color: var(--year-muted);
  font-size: clamp(16px, 2.6vw, 24px);
  font-weight: 600;
}
.journey-sub {
  margin: 0;
  font-size: 16px;
  line-height: 1.8;
}
.delta-row {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 20px;
}
.delta-chip {
  padding: 6px 12px;
  border-radius: 999px;
  font-size: 13px;
  font-weight: 650;
  background: var(--year-paper-deep);
}
.delta-chip.up {
  color: #1f7a46;
  background: rgba(31, 122, 70, .1);
}
.delta-chip.down {
  color: var(--year-red);
  background: var(--year-red-soft);
}
.delta-chip.flat {
  color: var(--year-muted);
}
.lifetime-block {
  margin-top: 30px;
  padding: 20px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
}
.lifetime-head {
  display: flex;
  flex-wrap: wrap;
  justify-content: space-between;
  gap: 8px;
  font-size: 13px;
  color: var(--year-muted);
}
.lifetime-head strong {
  color: var(--year-ink);
}
.lifetime-track,
.percentile-track {
  height: 10px;
  margin-top: 12px;
  overflow: hidden;
  border-radius: 999px;
  background: var(--year-line);
}
.lifetime-track span,
.percentile-track span {
  display: block;
  height: 100%;
  border-radius: inherit;
  background: var(--year-red);
}
.lifetime-meta,
.percentile-note {
  margin: 10px 0 0;
  color: var(--year-muted);
  font-size: 12px;
}

/* ---- 形状 ---- */
.month-matrix {
  display: grid;
  grid-template-columns: repeat(12, minmax(0, 1fr));
  gap: 10px;
  padding: 24px 18px 18px;
  border: 1px solid var(--year-line);
  border-radius: 16px;
  background: var(--year-card);
}
.month-col {
  min-width: 0;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 10px;
}
.month-dots {
  display: flex;
  flex-direction: column-reverse;
  gap: 6px;
}
.month-dot {
  width: 13px;
  height: 13px;
  border-radius: 50%;
  background: var(--year-line);
}
.month-dot.filled {
  background: var(--year-red);
}
.month-label {
  color: var(--year-muted);
  font-size: 11px;
}
.shape-stats {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px;
  margin-top: 22px;
}
.shape-stats > div {
  min-width: 0;
  padding: 16px;
  border: 1px solid var(--year-line);
  border-radius: 12px;
  display: grid;
  gap: 4px;
}
.shape-stats span {
  color: var(--year-muted);
  font-size: 12px;
}
.shape-stats strong {
  font-family: var(--year-serif);
  font-size: 21px;
  overflow-wrap: anywhere;
}
.shape-stats small {
  color: var(--year-muted);
  font-size: 12px;
}
.first-last {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 12px;
  margin-top: 14px;
}
.mini-trip {
  min-width: 0;
  padding: 14px 16px;
  border: 1px dashed var(--year-line);
  border-radius: 12px;
  display: grid;
  gap: 4px;
}
.mini-trip:hover {
  border-color: var(--year-red);
}
.mini-trip span {
  color: var(--year-muted);
  font-size: 12px;
}
.mini-trip strong {
  font-size: 15px;
  overflow-wrap: anywhere;
}

/* ---- 行迹解读 ---- */
.inference-disclaimer {
  max-width: 620px;
  margin: -10px 0 24px;
  color: var(--year-muted);
  font-size: 14px;
  line-height: 1.8;
}
.inference-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px;
}
.inference-card {
  min-width: 0;
  padding: 22px;
  display: flex;
  flex-direction: column;
  gap: 10px;
  border: 1px solid var(--year-line);
  border-radius: 16px;
  background: var(--year-card);
}
.inference-card:nth-child(2) {
  background: color-mix(in srgb, var(--year-red-soft) 40%, var(--year-card));
}
.inference-tag {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  color: var(--year-red);
  font-size: 12px;
  font-weight: 700;
  letter-spacing: .05em;
}
.inference-card h3 {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(25px, 4vw, 34px);
  line-height: 1.2;
}
.inference-card p {
  margin: 0;
  color: var(--year-muted);
  font-size: 15px;
  line-height: 1.8;
}
.inference-detail-block {
  margin-top: 28px;
}
.inference-subtitle {
  margin: 0 0 14px;
  font-family: var(--year-serif);
  font-size: 21px;
}

/* ---- 洞察 ---- */
.insight-stack {
  display: grid;
  gap: 14px;
}
.insight-card {
  padding: 22px;
  border: 1px solid var(--year-line);
  border-left: 3px solid var(--year-red);
  border-radius: 14px;
  background: var(--year-card);
}
.insight-tag {
  display: inline-block;
  margin-bottom: 10px;
  padding: 3px 9px;
  border-radius: 999px;
  background: var(--year-red-soft);
  color: var(--year-red);
  font-size: 11px;
  font-weight: 700;
  letter-spacing: .08em;
}
.insight-card h3 {
  margin: 0 0 8px;
  font-family: var(--year-serif);
  font-size: 23px;
}
.insight-card p {
  margin: 0;
  color: var(--year-muted);
  font-size: 15px;
  line-height: 1.75;
}
.insight-links {
  display: flex;
  flex-wrap: wrap;
  gap: 8px 16px;
  margin-top: 14px;
}
.trip-link,
.inline-link {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  color: var(--year-red);
  font-size: 13px;
  font-weight: 650;
}
.trip-link:hover,
.inline-link:hover {
  text-decoration: underline;
}

/* ---- 新地方 ---- */
.places-counts {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
  gap: 14px;
}
.places-counts > div {
  padding: 20px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
  display: grid;
  gap: 4px;
}
.places-counts strong {
  font-family: var(--year-serif);
  font-size: 44px;
  line-height: 1;
}
.places-counts span {
  color: var(--year-muted);
  font-size: 13px;
}
.place-chips {
  margin: 22px 0 0;
  padding: 0;
  list-style: none;
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
}
.place-chips a {
  padding: 8px 13px;
  display: inline-flex;
  align-items: center;
  gap: 5px;
  border: 1px solid var(--year-line);
  border-radius: 999px;
  background: var(--year-paper);
  font-size: 14px;
}
.place-chips a:hover {
  border-color: var(--year-red);
  color: var(--year-red);
}

/* ---- 年度之最 ---- */
.record-grid {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px;
}
.record-card {
  min-width: 0;
  padding: 20px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
  display: flex;
  flex-direction: column;
  gap: 6px;
  transition: border-color .18s ease, transform .18s ease;
}
.record-card:hover {
  border-color: var(--year-red);
  transform: translateY(-2px);
}
.record-label {
  color: var(--year-muted);
  font-size: 12px;
  letter-spacing: .06em;
}
.record-value {
  font-family: var(--year-serif);
  font-size: clamp(28px, 4vw, 38px);
  line-height: 1.1;
  overflow-wrap: anywhere;
}
.record-detail {
  margin: 0;
  font-size: 14px;
  line-height: 1.55;
  overflow-wrap: anywhere;
}
.record-meta {
  margin-top: auto;
  padding-top: 8px;
  display: inline-flex;
  align-items: center;
  gap: 4px;
  color: var(--year-muted);
  font-size: 12px;
}

/* ---- 稀有 ---- */
.percentile-block {
  padding: 22px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
}
.percentile-value {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(28px, 5vw, 46px);
  font-weight: 700;
  line-height: 1.2;
}
.rare-grid {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(190px, 1fr));
  gap: 14px;
  margin-top: 16px;
}
.rare-group {
  padding: 18px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
}
.rare-group h3 {
  margin: 0 0 10px;
  color: var(--year-muted);
  font-size: 12px;
  font-weight: 700;
  letter-spacing: .06em;
}
.rare-group ul {
  margin: 0;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 8px;
}
.rare-group li {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 10px;
  font-size: 14px;
}
.rare-group small {
  flex: 0 0 auto;
  color: var(--year-muted);
  font-size: 12px;
}
.rare-insight {
  margin-top: 16px;
}
.rare-insight + .rare-insight {
  margin-top: 12px;
}

/* ---- 某一天 ---- */
.day-date {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(38px, 7vw, 68px);
  font-weight: 700;
  line-height: 1.1;
}
.day-story {
  margin: 16px 0 0;
  color: var(--year-muted);
  font-size: 17px;
  line-height: 1.75;
}
.day-timeline {
  margin: 28px 0 0;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 10px;
}
.day-timeline a {
  padding: 14px 16px;
  display: grid;
  grid-template-columns: 74px minmax(0, 1fr) auto;
  gap: 14px;
  align-items: center;
  border: 1px solid var(--year-line);
  border-radius: 12px;
  background: var(--year-card);
}
.day-timeline a:hover {
  border-color: var(--year-red);
}
.timeline-time {
  display: grid;
  gap: 2px;
  font-variant-numeric: tabular-nums;
}
.timeline-time strong {
  color: var(--year-red);
  font-size: 16px;
}
.timeline-time span {
  color: var(--year-muted);
  font-size: 12px;
}
.timeline-main {
  min-width: 0;
  display: grid;
  gap: 3px;
}
.timeline-train {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  color: var(--year-muted);
  font-size: 12px;
}
.timeline-main strong {
  font-size: 15px;
  overflow-wrap: anywhere;
}
.timeline-km {
  color: var(--year-muted);
  font-size: 12px;
  white-space: nowrap;
}

/* ---- 成就 ---- */
.achievements-summary {
  display: grid;
  grid-template-columns: repeat(2, minmax(0, 1fr));
  gap: 14px;
}
.achievements-summary > div {
  padding: 20px;
  border: 1px solid var(--year-line);
  border-radius: 14px;
  background: var(--year-card);
  display: grid;
  gap: 4px;
}
.achievements-summary strong {
  font-family: var(--year-serif);
  font-size: 44px;
  line-height: 1;
}
.achievements-summary span {
  color: var(--year-muted);
  font-size: 13px;
}
.achievement-grid {
  margin: 16px 0 0;
  padding: 0;
  list-style: none;
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(150px, 1fr));
  gap: 10px;
}
.achievement-grid li {
  min-width: 0;
  padding: 14px;
  border: 1px solid var(--year-line);
  border-radius: 12px;
  background: var(--year-card);
  display: grid;
  gap: 8px;
  justify-items: start;
}
.achievement-icon {
  color: var(--year-red);
  font-size: 26px;
}
.achievement-grid strong {
  font-size: 14px;
  line-height: 1.45;
  overflow-wrap: anywhere;
}
.inline-link {
  margin-top: 20px;
}

/* ---- 明年见 ---- */
.closing-copy {
  margin: 0;
  font-family: var(--year-serif);
  font-size: clamp(23px, 3.6vw, 34px);
  font-weight: 600;
  line-height: 1.55;
}
.closing-section {
  margin-top: 26px;
  padding: 22px;
  border: 1px solid var(--year-line);
  border-radius: 16px;
  background: var(--year-card);
}
.closing-section h3 {
  margin: 0 0 14px;
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 15px;
  letter-spacing: .02em;
}
.closing-section h3 svg {
  color: var(--year-red);
}
.suggestion-list {
  margin: 0;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 10px;
}
.suggestion-list li {
  position: relative;
  padding-left: 18px;
  font-size: 15px;
  line-height: 1.65;
}
.suggestion-list li::before {
  content: '';
  position: absolute;
  left: 2px;
  top: .68em;
  width: 6px;
  height: 6px;
  border-radius: 50%;
  background: var(--year-red);
}
.health-ok {
  margin: 0;
  display: flex;
  align-items: center;
  gap: 7px;
  color: var(--year-muted);
  font-size: 14px;
}
.health-list {
  margin: 0;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 10px;
}
.health-list li {
  padding: 12px 14px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
  border-radius: 10px;
  background: var(--year-paper);
}
.health-list li > div {
  min-width: 0;
  display: grid;
  gap: 2px;
}
.health-list strong {
  font-size: 14px;
}
.health-list span {
  color: var(--year-muted);
  font-size: 12px;
}
.health-list a {
  flex: 0 0 auto;
  display: inline-flex;
  align-items: center;
  gap: 4px;
  color: var(--year-red);
  font-size: 13px;
  font-weight: 650;
}
.ask-disabled-note {
  margin: 0;
  color: var(--year-muted);
  font-size: 14px;
  line-height: 1.7;
}
.ask-turns {
  margin: 0 0 16px;
  padding: 0;
  list-style: none;
  display: grid;
  gap: 12px;
}
.ask-turns li {
  padding: 12px 14px;
  border-radius: 12px;
  background: var(--year-paper);
}
.ask-q {
  margin: 0;
  color: var(--year-muted);
  font-size: 13px;
}
.ask-a {
  margin: 6px 0 0;
  font-size: 14px;
  line-height: 1.7;
}
.ask-form label {
  display: block;
  margin-bottom: 8px;
  color: var(--year-muted);
  font-size: 12px;
}
.ask-input-row {
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto;
  gap: 8px;
}
.ask-input-row input {
  min-width: 0;
  min-height: 44px;
  padding: 0 14px;
  border: 1px solid var(--year-line);
  border-radius: 10px;
  background: var(--year-paper);
  color: var(--year-ink);
  font: inherit;
  font-size: 15px;
}
.ask-input-row input:focus {
  outline: 2px solid var(--year-red);
  outline-offset: 1px;
}
.ask-input-row button {
  min-height: 44px;
  padding: 0 16px;
  display: inline-flex;
  align-items: center;
  gap: 6px;
  border: 0;
  border-radius: 10px;
  background: var(--year-red);
  color: #fff;
  font: inherit;
  font-weight: 700;
  cursor: pointer;
}
.ask-input-row button:disabled {
  opacity: .5;
  cursor: not-allowed;
}
.ask-meta {
  margin: 10px 0 0;
  display: flex;
  flex-wrap: wrap;
  gap: 6px 12px;
  color: var(--year-muted);
  font-size: 12px;
}
.ask-notice {
  color: var(--year-red);
}
.shared-cta p {
  margin: 0 0 16px;
  color: var(--year-muted);
  font-size: 14px;
  line-height: 1.7;
}
.share-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
}
.secondary-button {
  min-height: 42px;
  padding: 0 15px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 7px;
  border: 1px solid var(--year-line);
  border-radius: 10px;
  background: transparent;
  color: var(--year-ink);
  font: inherit;
  font-size: 14px;
  font-weight: 650;
  cursor: pointer;
}
.secondary-button:hover {
  border-color: var(--year-red);
  color: var(--year-red);
}
.secondary-button:disabled {
  opacity: .55;
  cursor: wait;
}
.share-note {
  margin: 12px 0 0;
  color: var(--year-muted);
  font-size: 12px;
  line-height: 1.65;
}
.share-message {
  margin: 8px 0 0;
  color: var(--year-red);
  font-size: 13px;
}
.app-deep-link {
  margin-top: 22px;
  padding: 16px 18px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 14px;
  border-radius: 14px;
  background: var(--year-ink);
  color: var(--year-paper);
  font-size: 14px;
  font-weight: 650;
}
.app-deep-link span {
  display: inline-flex;
  align-items: center;
  gap: 8px;
}
.year-footer {
  margin-top: 30px;
  padding-top: 18px;
  border-top: 1px solid var(--year-line);
  color: var(--year-muted);
  font-size: 12px;
  line-height: 1.8;
}
.year-footer p {
  margin: 0;
}

/* ---- 登录/状态页 ---- */
.gate-screen {
  min-height: 100svh;
  padding: 36px 20px;
  display: grid;
  place-items: center;
  background:
    radial-gradient(circle at 80% 12%, var(--year-red-soft), transparent 34%),
    var(--year-paper);
}
.gate-card {
  width: 100%;
  max-width: 440px;
  padding: clamp(26px, 5vw, 40px);
  border: 1px solid var(--year-line);
  border-radius: 20px;
  background: var(--year-card);
  box-shadow: 0 24px 60px rgba(0, 0, 0, .08);
}
.gate-mark {
  width: 50px;
  height: 50px;
  display: grid;
  place-items: center;
  border-radius: 14px;
  background: var(--year-red-soft);
  color: var(--year-red);
}
.gate-mark.error {
  background: var(--year-red-soft);
}
.confirm-notice {
  margin: 0 0 18px;
  padding: 14px;
  display: flex;
  align-items: flex-start;
  gap: 10px;
  border: 1px solid var(--year-line);
  border-radius: 12px;
  background: var(--year-paper);
  color: var(--year-muted);
  font-size: 13px;
  line-height: 1.7;
}
.confirm-notice svg { flex: 0 0 auto; margin-top: 1px; color: var(--year-red); }
.confirm-actions { margin-top: 18px; }
.confirm-actions .primary-button { margin-top: 0; }
.gate-kicker {
  margin: 20px 0 6px;
  color: var(--year-red);
  font-size: 12px;
  font-weight: 750;
  letter-spacing: .12em;
}
.gate-card h1 {
  margin: 0 0 12px;
  font-family: var(--year-serif);
  font-size: clamp(26px, 5vw, 34px);
  line-height: 1.25;
}
.gate-note {
  margin: 0 0 22px;
  color: var(--year-muted);
  font-size: 14px;
  line-height: 1.75;
}
.login-form {
  display: grid;
  gap: 10px;
}
.login-form label {
  color: var(--year-muted);
  font-size: 12px;
}
.login-input {
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 0 12px;
  border: 1px solid var(--year-line);
  border-radius: 10px;
  background: var(--year-paper);
  color: var(--year-muted);
}
.login-input input {
  width: 100%;
  min-width: 0;
  min-height: 44px;
  border: 0;
  background: transparent;
  color: var(--year-ink);
  font: inherit;
  font-size: 15px;
  outline: none;
}
.login-input:focus-within {
  border-color: var(--year-red);
  outline: 2px solid var(--year-red-soft);
}
.form-error {
  margin: 2px 0 0;
  display: flex;
  align-items: center;
  gap: 6px;
  color: var(--year-red);
  font-size: 13px;
}
.primary-button {
  min-height: 46px;
  margin-top: 8px;
  padding: 0 18px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 7px;
  border: 0;
  border-radius: 10px;
  background: var(--year-red);
  color: #fff;
  font: inherit;
  font-weight: 700;
  cursor: pointer;
}
.primary-button:disabled {
  opacity: .6;
  cursor: wait;
}
.gate-hint {
  margin: 20px 0 0;
  color: var(--year-muted);
  font-size: 12px;
  line-height: 1.7;
}
.gate-hint a {
  color: var(--year-red);
  font-weight: 650;
}
.gate-actions {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
}
.gate-actions .primary-button {
  margin-top: 0;
}
.gate-actions .secondary-button {
  min-height: 46px;
}
.loading-bar {
  display: block;
  height: 4px;
  overflow: hidden;
  border-radius: 999px;
  background: var(--year-line);
  position: relative;
}
.loading-bar::after {
  content: '';
  position: absolute;
  inset: 0;
  width: 38%;
  border-radius: inherit;
  background: var(--year-red);
  animation: year-loading 1.1s ease-in-out infinite;
}
@keyframes year-loading {
  0% { transform: translateX(-110%); }
  100% { transform: translateX(300%); }
}


/* ---- 新增叙事章节 ---- */
.year-ticket {
  position: relative;
  display: grid;
  grid-template-columns: 92px minmax(0, 1fr) 74px;
  align-items: stretch;
  overflow: hidden;
  border: 1px solid color-mix(in srgb, var(--year-red) 25%, var(--year-line));
  border-radius: 18px;
  background: linear-gradient(115deg, var(--year-card), color-mix(in srgb, var(--year-red-soft) 30%, var(--year-card)));
  box-shadow: 0 20px 48px rgba(28, 20, 13, .08);
}
.year-ticket::before,
.year-ticket::after {
  position: absolute;
  right: 64px;
  width: 16px;
  height: 16px;
  border: 1px solid var(--year-line);
  border-radius: 50%;
  background: var(--year-paper);
  content: '';
  transform: translateX(50%);
}
.year-ticket::before { top: -9px; }
.year-ticket::after { bottom: -9px; }
.ticket-stamp,
.ticket-side {
  display: flex;
  flex-direction: column;
  align-items: center;
  justify-content: center;
  gap: 10px;
  color: var(--year-red);
}
.ticket-stamp { border-right: 1px dashed var(--year-line); }
.ticket-stamp span { font-size: 11px; line-height: 1.35; text-align: center; }
.ticket-main { min-width: 0; padding: 22px clamp(14px, 4vw, 32px); display: flex; flex-direction: column; justify-content: center; }
.ticket-eyebrow { color: var(--year-muted); font-size: 12px; }
.ticket-main > strong { margin: 4px 0; font-family: var(--year-serif); font-size: clamp(42px, 8vw, 70px); line-height: 1; }
.ticket-main > strong small { font-family: var(--year-sans); font-size: 17px; }
.ticket-route { color: var(--year-muted); font-size: 13px; }
.ticket-side { border-left: 1px dashed var(--year-line); color: var(--year-muted); }
.ticket-side span { font-size: 9px; letter-spacing: .12em; line-height: 1.5; text-align: center; }
.ticket-side strong { font-family: var(--year-serif); font-size: 25px; }
.screen-overview .section-copy { max-width: 630px; }
.rhythm-lead,
.routes-intro { max-width: 650px; margin: -10px 0 26px; color: var(--year-muted); font-size: 16px; line-height: 1.8; }
.quarter-chart { height: 220px; padding: 16px 20px 14px; display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: clamp(12px, 4vw, 38px); align-items: end; border: 1px solid var(--year-line); border-radius: 16px; background: var(--year-card); }
.quarter-column { height: 100%; display: grid; grid-template-rows: 24px minmax(0, 1fr) 22px; justify-items: center; align-items: end; gap: 5px; }
.quarter-column > strong { color: var(--year-ink); font-size: 13px; }
.quarter-column > small { color: var(--year-muted); font-size: 12px; }
.quarter-track { width: min(48px, 70%); height: 100%; display: flex; align-items: end; overflow: hidden; border-radius: 999px; background: var(--year-red-soft); }
.quarter-track i { width: 100%; min-height: 3px; border-radius: inherit; background: linear-gradient(0deg, var(--year-red), color-mix(in srgb, var(--year-red) 55%, #e9a35d)); transition: height .5s ease; }
.rhythm-details { margin-top: 16px; display: grid; grid-template-columns: repeat(auto-fit, minmax(155px, 1fr)); gap: 10px; }
.rhythm-details article { min-height: 108px; padding: 16px; display: flex; flex-direction: column; gap: 7px; border: 1px solid var(--year-line); border-radius: 13px; background: var(--year-card); }
.rhythm-details span,.rhythm-details small { color: var(--year-muted); font-size: 12px; }
.rhythm-details strong { font-family: var(--year-serif); font-size: 25px; }
.bookend-line { display: grid; grid-template-columns: minmax(0, 1fr) minmax(54px, .5fr) minmax(0, 1fr); align-items: center; gap: 14px; }
.bookend-stop { min-height: 170px; padding: 18px; display: flex; flex-direction: column; align-items: flex-start; justify-content: flex-end; gap: 6px; border: 1px solid var(--year-line); border-radius: 15px; background: var(--year-card); }
.bookend-stop.end { background: color-mix(in srgb, var(--year-red-soft) 45%, var(--year-card)); }
.bookend-mark { margin-bottom: auto; color: var(--year-red); font-family: var(--year-serif); font-size: 25px; }
.bookend-caption,.bookend-stop small { color: var(--year-muted); font-size: 12px; }
.bookend-stop strong { font-family: var(--year-serif); font-size: clamp(20px, 3vw, 30px); }
.bookend-connector { display: flex; justify-content: space-around; }
.bookend-connector i { width: 5px; height: 5px; border-radius: 50%; background: var(--year-red); opacity: .5; }
.bookend-route { margin: 20px 0 0; color: var(--year-muted); text-align: center; }
.corridor-list { display: grid; gap: 9px; }
.corridor-row { min-height: 58px; padding: 11px 14px; display: grid; grid-template-columns: 28px minmax(0, 1fr) 40px minmax(0, 1fr) auto; align-items: center; gap: 10px; border: 1px solid var(--year-line); border-radius: 12px; background: var(--year-card); }
.corridor-index { color: var(--year-red); font-size: 11px; font-weight: 750; }
.corridor-row strong { overflow: hidden; font-size: 13px; text-overflow: ellipsis; white-space: nowrap; }
.corridor-line { height: 1px; background: linear-gradient(90deg, var(--year-red), var(--year-line)); }
.corridor-row small { grid-column: 2 / -1; color: var(--year-muted); font-size: 11px; }
.city-ribbon { margin-top: 22px; padding: 16px; display: flex; flex-wrap: wrap; align-items: center; gap: 10px; border-radius: 14px; background: var(--year-paper-deep); }
.city-ribbon > span { flex-basis: 100%; color: var(--year-muted); font-size: 12px; }
.city-ribbon > strong { padding: 8px 11px; display: flex; flex-direction: column; gap: 3px; border: 1px solid var(--year-line); border-radius: 10px; background: var(--year-card); font-size: 13px; }
.city-ribbon small { color: var(--year-muted); font-size: 10px; font-weight: 400; }
@media (max-width: 640px) {
  .year-ticket { grid-template-columns: 62px minmax(0, 1fr) 52px; }
  .ticket-main { padding: 18px 12px; }
  .ticket-side span { font-size: 8px; }
  .quarter-chart { height: 190px; padding-inline: 12px; }
  .bookend-line { grid-template-columns: minmax(0, 1fr) 26px minmax(0, 1fr); gap: 6px; }
  .bookend-stop { min-height: 145px; padding: 13px 10px; }
  .bookend-connector { overflow: hidden; }
  .corridor-row { grid-template-columns: 22px minmax(0, 1fr) 22px minmax(0, 1fr); gap: 7px; }
  .corridor-row small { grid-column: 2 / -1; }
}

@media (max-width: 880px) {
  .progress-rail {
    position: fixed;
    inset: auto 50% max(12px, env(safe-area-inset-bottom));
    z-index: 35;
    width: min(calc(100vw - 28px), 520px);
    max-height: 52px;
    padding: 7px 10px;
    transform: translateX(50%);
    flex-direction: row;
    align-items: center;
    justify-content: flex-start;
    gap: 3px;
    overflow-x: auto;
    overscroll-behavior-x: contain;
    scrollbar-width: none;
    border: 1px solid var(--year-line);
    border-radius: 999px;
    background: color-mix(in srgb, var(--year-paper) 92%, transparent);
    box-shadow: 0 8px 28px rgba(0, 0, 0, .14);
    backdrop-filter: blur(16px);
  }
  .progress-rail::-webkit-scrollbar { display: none; }
  .rail-dot { flex: 0 0 28px; width: 28px; height: 30px; }
  .rail-dot.active { flex-basis: 62px; }
  .rail-dot-line { width: 6px; height: 6px; }
  .rail-dot.active .rail-dot-line { width: 100%; height: 24px; border-radius: 999px; transform: none; }
  .rail-tooltip {
    right: auto;
    left: 50%;
    top: 50%;
    padding: 0;
    transform: translate(-50%, -50%);
    background: transparent;
    color: #fff;
    font-size: 11px;
  }
  .rail-dot.active .rail-tooltip { opacity: 1; }
}

@media (max-width: 640px) {
  .year-topbar { padding-inline: 14px; }
  .topbar-brand { gap: 7px; font-size: 13px; }
  .topbar-actions { gap: 6px; }
  .topbar-link { padding: 6px 9px; font-size: 12px; }
  .year-screen:not(.screen-cover) { padding-bottom: 84px; }
  .section-title { margin-bottom: 22px; font-size: clamp(32px, 9vw, 44px); line-height: 1.16; }
  .section-copy { margin-top: 24px; padding-top: 18px; font-size: 14px; }
  .screen-meta { margin-bottom: 20px; }
}

@media (min-width: 881px) {
  .year-screen:not(.screen-cover) {
    background-image: radial-gradient(ellipse at 100% 0%, color-mix(in srgb, var(--year-red-soft) 45%, transparent), transparent 34%);
  }
  .screen-inner { max-width: 820px; }
  .year-screen:not(.screen-cover) .screen-meta {
    width: fit-content;
    padding: 7px 11px;
    border: 1px solid var(--year-line);
    border-radius: 999px;
    background: var(--year-card);
  }
}

.year-app :is(a, button, input):focus-visible {
  outline: 3px solid color-mix(in srgb, var(--year-red) 72%, white);
  outline-offset: 3px;
}
@media (max-width: 640px) {
  .year-topbar {
    height: 52px;
    padding-inline: 14px;
  }
  .topbar-year {
    display: none;
  }
  .bgm-button {
    width: 32px;
    padding: 0;
    justify-content: center;
  }
  .bgm-text {
    display: none;
  }
  .year-flow {
    padding-top: 52px;
  }
  .year-screen {
    padding: 40px 18px 52px;
    scroll-margin-top: 52px;
  }
  .screen-cover {
    margin-top: -52px;
    padding: 76px 18px 30px;
  }
  .cover-inner {
    min-height: calc(100svh - 106px);
  }
  .cover-stats {
    gap: 10px;
  }
  .shape-stats,
  .record-grid,
  .achievements-summary,
  .inference-grid {
    grid-template-columns: 1fr;
  }
  .month-matrix {
    gap: 4px;
    padding: 16px 10px 12px;
  }
  .month-dots {
    gap: 3px;
  }
  .month-dot {
    width: 9px;
    height: 9px;
  }
  .day-timeline a {
    grid-template-columns: 64px minmax(0, 1fr);
  }
  .timeline-km {
    grid-column: 2;
  }
  .ask-input-row {
    grid-template-columns: 1fr;
  }
  .health-list li {
    align-items: flex-start;
    flex-direction: column;
  }
  .app-deep-link {
    align-items: flex-start;
  }
}
@media (prefers-reduced-motion: reduce) {
  .reveal {
    opacity: 1;
    transform: none;
    transition: none;
  }
  .loading-bar::after {
    animation: none;
    width: 100%;
    transform: none;
  }
}
</style>
