import './year.css'
import { createApp } from 'vue'
import YearApp from './YearApp.vue'

const apiBase = (import.meta.env.VITE_API_URL ?? '').replace(/\/$/, '')
createApp(YearApp, { apiBase }).mount('#year-app')
