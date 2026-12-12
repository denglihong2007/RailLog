<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import {
  Eye,
  EyeOff,
  HandCoins,
  Inbox,
  Info,
  LoaderCircle,
  Pencil,
  Plus,
  Trash2,
  TriangleAlert,
  X,
} from '@lucide/vue'
import { api, ApiError, type AdminFinancialContributor } from '../api'
import { confirmDestructive } from '../confirm'
import { formatDate, formatDateTime, formatMoney, initials, shortId } from '../format'
import { toast } from '../toast'

const items = ref<AdminFinancialContributor[]>([])
const loading = ref(true)
const error = ref('')
const saving = ref(false)
const showEditor = ref(false)
const editingId = ref<string | null>(null)

const form = reactive({
  name: '',
  amount: 9.99,
  since: '',
  userId: '',
  isActive: true,
})

const activeCount = computed(() => items.value.filter((item) => item.isActive).length)
const activeTotal = computed(() =>
  items.value
    .filter((item) => item.isActive)
    .reduce((sum, item) => sum + item.amount, 0),
)

function resetForm(): void {
  form.name = ''
  form.amount = 9.99
  form.since = ''
  form.userId = ''
  form.isActive = true
}

async function load(): Promise<void> {
  loading.value = true
  error.value = ''
  try {
    items.value = await api.contributors()
  } catch (exception) {
    error.value = exception instanceof ApiError ? exception.message : '读取贡献者失败'
  } finally {
    loading.value = false
  }
}

function openCreate(): void {
  editingId.value = null
  resetForm()
  showEditor.value = true
}

function openEdit(item: AdminFinancialContributor): void {
  editingId.value = item.id
  form.name = item.name
  form.amount = item.amount
  form.since = item.since ?? ''
  form.userId = item.userId ?? ''
  form.isActive = item.isActive
  showEditor.value = true
}

function closeEditor(): void {
  if (saving.value) return
  showEditor.value = false
}

async function save(): Promise<void> {
  if (saving.value) return
  const name = form.name.trim()
  if (!name) {
    toast('昵称不能为空', 'error')
    return
  }
  const amount = Number(form.amount)
  if (!Number.isFinite(amount) || amount <= 0 || amount > 1_000_000) {
    toast('金额应大于 0 且不超过 1000000', 'error')
    return
  }
  saving.value = true
  try {
    await api.saveContributor({
      id: editingId.value,
      name,
      amount,
      since: form.since.trim() || null,
      userId: form.userId.trim() || null,
      isActive: form.isActive,
    })
    showEditor.value = false
    await load()
    toast(editingId.value ? '贡献者已更新' : '贡献者已添加')
  } catch (exception) {
    toast(exception instanceof ApiError ? exception.message : '保存失败', 'error')
  } finally {
    saving.value = false
  }
}

async function toggle(item: AdminFinancialContributor): Promise<void> {
  try {
    const updated = await api.saveContributor({
      id: item.id,
      name: item.name,
      amount: item.amount,
      since: item.since,
      userId: item.userId,
      isActive: !item.isActive,
    })
    const index = items.value.findIndex((entry) => entry.id === item.id)
    if (index >= 0) items.value[index] = updated
    toast(updated.isActive ? '已上线' : '已下线', 'info')
  } catch (exception) {
    toast(exception instanceof ApiError ? exception.message : '操作失败', 'error')
  }
}

async function remove(item: AdminFinancialContributor): Promise<void> {
  const confirmed = confirmDestructive({
    title: '删除贡献者',
    message: `${item.name}（${formatMoney(item.amount)}）\n\n删除后 App 鸣谢页将不再展示该贡献者。`,
  })
  if (!confirmed) return
  try {
    await api.deleteContributor(item.id)
    items.value = items.value.filter((entry) => entry.id !== item.id)
    toast('贡献者已删除')
  } catch (exception) {
    toast(exception instanceof ApiError ? exception.message : '删除失败', 'error')
  }
}

onMounted(load)
</script>

<template>
  <div class="page-stack">
    <section class="panel">
      <div class="panel-head">
        <div>
          <h2>资金贡献者</h2>
          <p>
            共 {{ items.length }} 人，其中 {{ activeCount }} 人在线，累计
            {{ formatMoney(activeTotal) }}。App 鸣谢页按累计金额从高到低展示。
          </p>
        </div>
        <button type="button" class="button primary" @click="openCreate">
          <Plus :size="17" /> 新增贡献者
        </button>
      </div>

      <div v-if="loading" class="state-card inline">
        <LoaderCircle :size="20" class="spin" /><span>正在读取贡献者…</span>
      </div>
      <div v-else-if="error" class="state-card inline error">
        <TriangleAlert :size="20" /><span>{{ error }}</span>
      </div>

      <div v-else-if="items.length === 0" class="empty-state">
        <span class="empty-icon"><Inbox :size="30" /></span>
        <h3>还没有资金贡献者</h3>
        <p>添加贡献者后，App 的「资金赞助者」页面会直接展示这份名单。</p>
        <button type="button" class="button primary" @click="openCreate">
          <Plus :size="17" /> 新增贡献者
        </button>
      </div>

      <div v-else class="table-wrap">
        <table class="data-table">
          <thead>
            <tr>
              <th>贡献者</th>
              <th>累计金额</th>
              <th class="col-time">首次支持</th>
              <th>软件用户</th>
              <th class="col-status">状态</th>
              <th class="col-time">更新时间</th>
              <th class="col-actions">操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="item in items" :key="item.id" :class="{ muted: !item.isActive }">
              <td>
                <div class="user-cell">
                  <img
                    v-if="item.avatarUrl"
                    :src="item.avatarUrl"
                    alt=""
                    class="avatar image"
                  />
                  <span v-else class="avatar">{{ initials(item.name) }}</span>
                  <div>
                    <strong>{{ item.name }}</strong>
                  </div>
                </div>
              </td>
              <td><span class="pill neutral">{{ formatMoney(item.amount) }}</span></td>
              <td class="muted-text">{{ formatDate(item.since) }}</td>
              <td class="muted-text">
                <span v-if="item.userId" :title="item.userId">{{ shortId(item.userId) }}</span>
                <span v-else>—</span>
              </td>
              <td>
                <span :class="['pill', item.isActive ? 'success' : 'neutral']">
                  {{ item.isActive ? '在线' : '已下线' }}
                </span>
              </td>
              <td class="muted-text">{{ formatDateTime(item.updatedAt) }}</td>
              <td>
                <div class="row-actions">
                  <button type="button" class="button subtle small" @click="toggle(item)">
                    <EyeOff v-if="item.isActive" :size="15" />
                    <Eye v-else :size="15" />
                    {{ item.isActive ? '下线' : '上线' }}
                  </button>
                  <button type="button" class="button subtle small" @click="openEdit(item)">
                    <Pencil :size="15" /> 编辑
                  </button>
                  <button
                    type="button"
                    class="icon-button danger"
                    title="删除贡献者"
                    aria-label="删除贡献者"
                    @click="remove(item)"
                  >
                    <Trash2 :size="16" />
                  </button>
                </div>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </section>

    <p class="info-note">
      <Info :size="16" />
      金额按累计支持填写。金额相同的贡献者在 App 中并列同一名次，并按首次支持日期排序；
      填写软件用户 ID 后会读取该用户的头像，否则显示昵称首字。
    </p>

    <Teleport to="body">
      <div v-if="showEditor" class="modal-backdrop" @click.self="closeEditor">
        <div class="modal narrow" role="dialog" aria-modal="true" aria-labelledby="contributor-editor-title">
          <header class="modal-head">
            <div>
              <h2 id="contributor-editor-title">{{ editingId ? '编辑贡献者' : '新增贡献者' }}</h2>
              <p>名单会直接展示在 App「关于 → 鸣谢 → 资金赞助者」页面</p>
            </div>
            <button type="button" class="icon-button" aria-label="关闭" @click="closeEditor">
              <X :size="19" />
            </button>
          </header>

          <div class="modal-body">
            <label class="field">
              <span class="field-label">昵称 <em>*</em></span>
              <input v-model="form.name" maxlength="50" placeholder="例如：星星不闪包退包换" />
              <span class="field-hint">{{ form.name.length }} / 50</span>
            </label>

            <div class="field-row">
              <label class="field">
                <span class="field-label">累计金额（元）<em>*</em></span>
                <input
                  v-model.number="form.amount"
                  type="number"
                  min="0.01"
                  max="1000000"
                  step="0.01"
                />
              </label>
              <label class="field">
                <span class="field-label">首次支持日期</span>
                <input v-model="form.since" type="date" />
                <span class="field-hint">留空表示不参与同额排序</span>
              </label>
            </div>

            <label class="field">
              <span class="field-label">软件用户 ID</span>
              <input
                v-model="form.userId"
                maxlength="64"
                placeholder="可选，用于显示头像"
              />
              <span class="field-hint">填写 RailLog 账户 ID 后自动读取该用户的头像</span>
            </label>

            <label class="switch-row">
              <span>
                <strong>立即上线</strong>
                <small>关闭后保留数据，但不在 App 中展示</small>
              </span>
              <input v-model="form.isActive" type="checkbox" class="switch" />
            </label>
          </div>

          <footer class="modal-foot">
            <button type="button" class="button subtle" :disabled="saving" @click="closeEditor">
              取消
            </button>
            <button type="button" class="button primary" :disabled="saving" @click="save">
              <HandCoins :size="16" /> {{ saving ? '保存中…' : '保存' }}
            </button>
          </footer>
        </div>
      </div>
    </Teleport>
  </div>
</template>
