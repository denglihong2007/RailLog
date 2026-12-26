export interface AnnualCoverFacts {
  trips: number
  km: number
  stations: number
  cities: number | null
  tripsRank: number
  totalUsers: number
  tripsPercentile: number | null
}

export interface AnnualJourneyBaseline {
  trips: number
  km: number
  newStations: number
}

export interface AnnualJourneyDelta {
  trips: number
  km: number
  newStations: number
}

export interface AnnualJourneyFacts {
  prev: AnnualJourneyBaseline | null
  delta: AnnualJourneyDelta | null
  lifetimeKm: number
  lifetimeShare: number | null
  yearsRecorded: number
}

export interface AnnualRepeatPair {
  fromStation: string
  toStation: string
  count: number
}

export interface AnnualTripRef {
  tripId: number
  date: string
  trainNumber: string
}

export interface AnnualShapeFacts {
  byMonth: number[]
  busiestMonth: number
  quietestMonth: number
  longestGapDays: number | null
  gapFrom: string | null
  gapTo: string | null
  firstHalf: number
  secondHalf: number
  firstTrip: AnnualTripRef
  lastTrip: AnnualTripRef
  repeatPair: AnnualRepeatPair | null
  repeatRatio: number
}

export interface AnnualPlaceSample {
  name: string
  tripId: number
}

export interface AnnualPlacesFacts {
  newStations: number
  newCities: number | null
  newRoutes: number
  samples: AnnualPlaceSample[]
}

export interface AnnualLongestRecord {
  tripId: number
  km: number
  fromStation: string
  toStation: string
  date: string
}

export interface AnnualClockRecord {
  tripId: number
  time: string
  fromStation: string
  date: string
}

export interface AnnualPriciestRecord {
  tripId: number
  price: number
  fromStation: string
  toStation: string
}

export interface AnnualRecordsFacts {
  longest: AnnualLongestRecord | null
  earliest: AnnualClockRecord | null
  latest: AnnualClockRecord | null
  priciest: AnnualPriciestRecord | null
}

export interface AnnualRareEntity {
  name: string
  siteUsers: number
}

export interface AnnualRareTrain {
  trainNumber: string
  siteUsers: number
}

export interface AnnualSocietyFacts {
  percentile: number | null
  rareStations: AnnualRareEntity[]
  rareRoutes: AnnualRareEntity[]
  rareTrains: AnnualRareTrain[]
}

export interface AnnualTimelineTrip {
  tripId: number
  trainNumber: string
  fromStation: string
  toStation: string
  departure: string | null
  arrival: string | null
  km: number
}

export interface AnnualDayCandidate {
  date: string
  reason: string
  timeline: AnnualTimelineTrip[]
}

export interface AnnualDayFacts {
  candidates: AnnualDayCandidate[]
}

export interface AnnualAchievementSample {
  id: string
  icon: string
  title: string
}

export interface AnnualAchievementsFacts {
  unlocked: number
  experience: number
  samples: AnnualAchievementSample[]
}

export interface AnnualPersonaTrait {
  key: string
  label: string
  value: number
}

export interface AnnualPersonaFacts {
  prototype: string
  siteShare: number
  traits: AnnualPersonaTrait[]
}

export interface AnnualHealthFacts {
  missingMileage: number
  missingArrival: number
  abnormalPrice: number
}

export interface AnnualCountedName {
  name: string
  count: number
}

export interface AnnualTravelFacts {
  avgKm: number
  longDistanceShare: number
  weekendShare: number
  activeMonths: number
  activeDays: number
  nightShare: number
  uniqueRoutes: number
  topCities: AnnualCountedName[]
  topCorridors: AnnualRepeatPair[]
  quarterTrips: number[]
  weekdayTrips: number
  weekendTrips: number
  daypartTrips: number[]
  timedTrips: number
  longestActiveStreak: number
  streakFrom: string | null
  streakTo: string | null
}

export interface AnnualReportFacts {
  cover: AnnualCoverFacts | null
  journey: AnnualJourneyFacts | null
  shape: AnnualShapeFacts | null
  places: AnnualPlacesFacts | null
  records: AnnualRecordsFacts | null
  society: AnnualSocietyFacts | null
  day: AnnualDayFacts | null
  achievements: AnnualAchievementsFacts | null
  persona: AnnualPersonaFacts | null
  health: AnnualHealthFacts | null
  travel?: AnnualTravelFacts | null
}

export interface AnnualScriptPersona {
  prototype: string
  name: string
  oneLiner: string
  traits: string[]
}

export interface AnnualScriptSections {
  comparison: string
  shape: string
  newPlaces: string
  milestone: string
  ranking: string
  achievements: string
}

export interface AnnualInsightEvidence {
  tripIds: number[] | null
  keys: string[] | null
}

export interface AnnualInsight {
  slot: string
  title: string
  body: string
  evidence: AnnualInsightEvidence | null
}

export interface AnnualScriptDay {
  date: string
  story: string
}

export interface AnnualScriptNextYear {
  suggestions: string[]
}

export interface AnnualScriptInference {
  label: string
  summary: string
}

export interface AnnualScriptInferences {
  geography: AnnualScriptInference
  purpose: AnnualScriptInference
  rhythm: AnnualScriptInference
  forms: AnnualScriptInference
}

export interface AnnualReportScript {
  title: string
  subtitle: string
  keyword: string
  keywordFact: string
  opening: string
  persona: AnnualScriptPersona
  sections: AnnualScriptSections
  insights: AnnualInsight[]
  day: AnnualScriptDay | null
  nextYear: AnnualScriptNextYear
  closing: string
  inferences?: AnnualScriptInferences | null
}

export interface AnnualReportResponse {
  year: number
  generatedAt: string
  dataThrough: string
  facts: AnnualReportFacts
  script: AnnualReportScript | null
  stale: boolean
  userId: string
}

export interface AnnualAskResponse {
  answer: string
  remaining: number
}
