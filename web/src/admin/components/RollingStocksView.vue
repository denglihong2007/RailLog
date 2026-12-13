<script setup lang="ts">
import { computed, onMounted, ref, watch } from 'vue'
import {
  ArrowRight,
  ArrowUpLeft,
  ChevronLeft,
  ChevronRight,
  Info,
  LoaderCircle,
  RefreshCw,
  Replace,
  Search,
  TrainFront,
  TriangleAlert,
  Wand2,
} from '@lucide/vue'
import {
  api,
  ApiError,
  PAGE_SIZE,
  type AdminRollingStockItem,
  type AdminRollingStockPage,
  type AdminRollingStockReplaceResult,
} from '../api'
import { confirmDestructive } from '../confirm'
import { formatNumber } from '../format'
import { toast } from '../toast'

// ---- 浏览现有原始串 ----

const query = ref('')
const submittedQuery = ref('')
const offset = ref(0)
const data = ref<AdminRollingStockPage | null>(null)
const loading = ref(true)
const error = ref('')
/** 只接受最后一次 load() 的结果，避免旧响应覆盖新筛选结果。 */
let loadSequence = 0

const pageStart = computed(() =>
  data.value && data.value.totalValues > 0 ? offset.value + 1 : 0,
)
const pageEnd = computed(() =>
  data.value ? Math.min(offset.value + PAGE_SIZE, data.value.totalValues) : 0,
)
const hasPrevious = computed(() => offset.value > 0)
const hasNext = computed(
  () => data.value !== null && offset.value + PAGE_SIZE < data.value.totalValues,
)

async function load(silent = false): Promise<void> {
  // 请求序号：快速切换筛选/分页时，先发的慢响应不能覆盖后发的快响应。
  const sequence = ++loadSequence
  if (!silent) loading.value = true
  error.value = ''
  try {
    const page = await api.rollingStocks(submittedQuery.value, offset.value, PAGE_SIZE)
    if (sequence !== loadSequence) return
    data.value = page
  } catch (exception) {
    if (sequence !== loadSequence) return
    error.value = exception instanceof ApiError ? exception.message : '读取车型记录失败'
  } finally {
    if (!silent && sequence === loadSequence) loading.value = false
  }
}

function search(): void {
  submittedQuery.value = query.value.trim()
  offset.value = 0
  void load()
}

function reset(): void {
  query.value = ''
  submittedQuery.value = ''
  offset.value = 0
  void load()
}

function previous(): void {
  if (!hasPrevious.value) return
  offset.value = Math.max(0, offset.value - PAGE_SIZE)
  void load()
}

function next(): void {
  if (!hasNext.value) return
  offset.value += PAGE_SIZE
  void load()
}

function useValue(item: AdminRollingStockItem): void {
  find.value = item.value
  toast(`已把「${item.value}」填入查找内容`, 'info')
  window.scrollTo({ top: 0, behavior: 'smooth' })
}

// ---- 查找替换 ----

const find = ref('')
const replace = ref('')
const caseSensitive = ref(false)
const notifyUsers = ref(true)
const preview = ref<AdminRollingStockReplaceResult | null>(null)
const previewing = ref(false)
const applying = ref(false)

// 改了任一条件，之前的预览就不再可信，必须先重新预览才能执行。
watch([find, replace, caseSensitive], () => {
  preview.value = null
})

function validate(): boolean {
  if (find.value.length === 0) {
    toast('请输入要查找的内容', 'error')
    return false
  }
  if (find.value.length > 100) {
    toast('查找内容最多 100 个字符', 'error')
    return false
  }
  if (replace.value.length > 100) {
    toast('替换内容最多 100 个字符', 'error')
    return false
  }
  if (find.value === replace.value) {
    toast('查找内容与替换内容相同，无需替换', 'info')
    return false
  }
  return true
}

async function runPreview(): Promise<void> {
  if (!validate()) return
  previewing.value = true
  try {
    preview.value = await api.replaceRollingStocks({
      find: find.value,
      replace: replace.value,
      caseSensitive: caseSensitive.value,
      dryRun: true,
      notifyUsers: false,
    })
    if (preview.value.totalTrips === 0) toast('没有匹配的车型记录', 'info')
  } catch (exception) {
    preview.value = null
    toast(exception instanceof ApiError ? exception.message : '预览失败', 'error')
  } finally {
    previewing.value = false
  }
}

async function apply(): Promise<void> {
  if (applying.value) return
  const current = preview.value
  if (!current || current.totalTrips === 0) return
  const target = replace.value.length > 0 ? `「${replace.value}」` : '（空）'
  const confirmed = confirmDestructive({
    title: '批量替换车型/编组记录',
    message:
      `将在 ${formatNumber(current.totalTrips)} 条行程（${formatNumber(current.totalUsers)} 名用户）中` +
      `把「${find.value}」替换为${target}。` +
      '修改会同步到这些用户的客户端，并重新计算受影响的成就。',
    footnote:
      '替换会直接改写全部匹配记录（含已软删除的行程），无法撤销。' +
      '建议先确认预览无误，必要时先做一次数据备份。',
  })
  if (!confirmed) return

  applying.value = true
  try {
    const result = await api.replaceRollingStocks({
      find: find.value,
      replace: replace.value,
      caseSensitive: caseSensitive.value,
      dryRun: false,
      notifyUsers: notifyUsers.value,
    })
    if (!result.applied || result.totalTrips === 0) {
      toast('没有匹配的车型记录，未做修改', 'info')
    } else {
      const notified = notifyUsers.value
        ? `，已通知 ${formatNumber(result.notifiedUsers)} 人`
        : ''
      toast(
        `已替换 ${formatNumber(result.totalTrips)} 条行程的车型记录，` +
          `涉及 ${formatNumber(result.totalUsers)} 名用户${notified}`,
        'success',
      )
    }
    preview.value = null
    offset.value = 0
    await load(true)
  } catch (exception) {
    toast(exception instanceof ApiError ? exception.message : '替换失败', 'error')
  } finally {
    applying.value = false
  }
}

onMounted(() => {
  void load()
})
</script>

<template>
  <div class="page-stack">
    <section class="panel">
      <div class="panel-head">
        <div>
          <h2><Replace :size="17" /> 批量查找替换</h2>
          <p>
            在全部行程的车型/编组原始串内做字面替换，用于修复用户填写的不规范命名
            （大小写、多余空格、错别字等）。替换不解析车型，只按字符串处理；
            一次替换会应用到所有匹配的行程，包括已软删除的记录。
          </p>
        </div>
      </div>

      <div class="field-grid">
        <label class="field">
          <span class="field-label">查找内容 <em>必填</em></span>
          <input
            v-model="find"
            type="text"
            maxlength="100"
            placeholder="例如 crh380a 或 25G-"
            autocomplete="off"
          />
          <span class="field-hint">首尾空格会原样参与匹配，可用来清理多余空格。</span>
        </label>
        <label class="field">
          <span class="field-label">替换为</span>
          <input
            v-model="replace"
            type="text"
            maxlength="100"
            placeholder="留空表示删除查找到的内容"
            autocomplete="off"
          />
          <span class="field-hint">替换后的原始串不能超过 100 个字符。</span>
        </label>
      </div>

      <div class="replace-options">
        <label class="switch-row">
          <span>
            <strong>区分大小写</strong>
            <small>关闭时不区分大小写，可把 crh380a 统一成 CRH380A</small>
          </span>
          <input v-model="caseSensitive" type="checkbox" class="switch" />
        </label>
        <label class="switch-row">
          <span>
            <strong>通知受影响用户</strong>
            <small>按用户汇总成一条行程修改通知，只改到已删除行程的用户不会收到</small>
          </span>
          <input v-model="notifyUsers" type="checkbox" class="switch" />
        </label>
      </div>

      <div class="replace-actions">
        <button
          type="button"
          class="button primary"
          :disabled="previewing || applying"
          @click="runPreview"
        >
          <LoaderCircle v-if="previewing" :size="16" class="spin" />
          <Search v-else :size="16" />
          {{ previewing ? '统计中…' : '预览影响' }}
        </button>
        <button
          type="button"
          class="button danger"
          :disabled="applying || previewing || !preview || preview.totalTrips === 0"
          @click="apply"
        >
          <LoaderCircle v-if="applying" :size="16" class="spin" />
          <Wand2 v-else :size="16" />
          {{ applying ? '替换中…' : '执行替换' }}
        </button>
      </div>
    </section>

    <section v-if="preview" class="panel">
      <div class="panel-head">
        <div>
          <h2><ArrowRight :size="17" /> 影响预览</h2>
          <p>
            共 <strong>{{ formatNumber(preview.totalValues) }}</strong> 种原始串、
            <strong>{{ formatNumber(preview.totalTrips) }}</strong> 条行程、
            <strong>{{ formatNumber(preview.totalUsers) }}</strong> 名用户
            <template v-if="preview.deletedTrips > 0">
              （其中已删除 {{ formatNumber(preview.deletedTrips) }} 条）
            </template>
            。确认无误后点击「执行替换」。
          </p>
        </div>
        <div class="panel-head-actions">
          <button
            type="button"
            class="button danger small"
            :disabled="applying || previewing || preview.totalTrips === 0"
            @click="apply"
          >
            <LoaderCircle v-if="applying" :size="15" class="spin" />
            <Wand2 v-else :size="15" />
            {{ applying ? '替换中…' : '执行替换' }}
          </button>
        </div>
      </div>

      <div class="info-note compact">
        <Info :size="16" />
        <span>
          下表按使用量列出将要改写的原始串。
          <template v-if="preview.truncated">
            共 {{ formatNumber(preview.totalValues) }} 种，这里只显示前
            {{ formatNumber(preview.items.length) }} 种；执行时仍会替换全部匹配记录。
          </template>
          <template v-else>上方统计数字即为全部匹配范围。</template>
        </span>
      </div>

      <div class="table-wrap">
        <table class="data-table">
          <thead>
            <tr>
              <th>原值</th>
              <th>替换后</th>
              <th class="col-number">行程</th>
              <th class="col-number">用户</th>
              <th class="col-number">已删除</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in preview.items" :key="item.value">
              <td><code class="file-name">{{ item.value }}</code></td>
              <td>
                <code v-if="item.resultValue" class="file-name">{{ item.resultValue }}</code>
                <span v-else class="pill amber">变为空</span>
              </td>
              <td class="col-number">{{ formatNumber(item.tripCount) }}</td>
              <td class="col-number">{{ formatNumber(item.userCount) }}</td>
              <td class="col-number">{{ formatNumber(item.deletedTripCount) }}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>

    <section class="panel">
      <div class="panel-head">
        <div>
          <h2><TrainFront :size="17" /> 现有车型原始串</h2>
          <p>
            全站行程中出现过的车型/编组原始串，按使用量排序。点「填入查找」可直接把
            某个原始串放进上方的查找框，再补上替换内容即可。
          </p>
        </div>
        <div class="panel-head-actions">
          <button type="button" class="button ghost small" :disabled="loading" @click="load()">
            <RefreshCw :size="15" /> 刷新
          </button>
        </div>
      </div>

      <form class="search-bar" @submit.prevent="search">
        <span class="search-input">
          <Search :size="18" />
          <input
            v-model="query"
            type="search"
            placeholder="搜索车型或编组，不区分大小写"
            autocomplete="off"
          />
        </span>
        <button type="submit" class="button primary" :disabled="loading">
          <Search :size="16" /> 搜索
        </button>
        <button type="button" class="button ghost" :disabled="loading" @click="reset">
          <RefreshCw :size="16" /> 重置
        </button>
      </form>

      <div v-if="loading" class="state-card inline">
        <LoaderCircle :size="20" class="spin" /><span>正在读取车型记录…</span>
      </div>
      <div v-else-if="error" class="state-card inline error">
        <TriangleAlert :size="20" /><span>{{ error }}</span>
        <button type="button" class="button ghost small" @click="load()">
          <RefreshCw :size="15" /> 重试
        </button>
      </div>
      <div v-else-if="!data || data.items.length === 0" class="empty-state">
        <span class="empty-icon"><TrainFront :size="30" /></span>
        <h3>{{ submittedQuery ? '没有匹配的车型记录' : '还没有车型记录' }}</h3>
        <p>
          {{
            submittedQuery
              ? '换一个关键词再试一次。'
              : '用户填写车型/编组后，会在这里按原始串汇总。'
          }}
        </p>
      </div>

      <template v-else>
        <div class="table-wrap">
          <table class="data-table">
            <thead>
              <tr>
                <th>原始串</th>
                <th class="col-number">行程</th>
                <th class="col-number">用户</th>
                <th class="col-number">已删除</th>
                <th class="col-actions">操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="item in data.items" :key="item.value">
                <td><code class="file-name">{{ item.value }}</code></td>
                <td class="col-number">{{ formatNumber(item.tripCount) }}</td>
                <td class="col-number">{{ formatNumber(item.userCount) }}</td>
                <td class="col-number">{{ formatNumber(item.deletedTripCount) }}</td>
                <td class="col-actions">
                  <button
                    type="button"
                    class="button ghost small"
                    title="把这个原始串填入查找内容"
                    @click="useValue(item)"
                  >
                    <ArrowUpLeft :size="14" /> 填入查找
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div class="pagination">
          <span class="pagination-summary">
            <TrainFront :size="15" />
            第 {{ pageStart }}–{{ pageEnd }} 种，共
            {{ formatNumber(data.totalValues) }} 种 /
            {{ formatNumber(data.totalTrips) }} 条行程
          </span>
          <div class="pagination-actions">
            <button
              type="button"
              class="button ghost small"
              :disabled="!hasPrevious || loading"
              @click="previous"
            >
              <ChevronLeft :size="16" /> 上一页
            </button>
            <button
              type="button"
              class="button ghost small"
              :disabled="!hasNext || loading"
              @click="next"
            >
              下一页 <ChevronRight :size="16" />
            </button>
          </div>
        </div>
      </template>
    </section>
  </div>
</template>
