import { runtimeValue } from '@/config/runtime'

type SentryModule = typeof import('@sentry/react')

let sentry: SentryModule | null = null

/** Browser-extension and layout noise that says nothing about our code. */
const IGNORED_ERRORS = [
  'ResizeObserver loop limit exceeded',
  'ResizeObserver loop completed with undelivered notifications',
  // A deploy replaced the hashed chunks under an open tab; ErrorBoundary already
  // offers a reload for this, and it is not a bug.
  /Failed to fetch dynamically imported module/i,
  /error loading dynamically imported module/i,
  /Importing a module script failed/i,
]

/**
 * Drops the query string and fragment. Password-reset and invitation links carry
 * their token there, and Sentry records the page URL on every event and
 * navigation breadcrumb.
 */
export function stripUrlSecrets(url: string): string {
  return url.replace(/[?#].*$/, '')
}

function scrubEvent<T extends { request?: { url?: string; query_string?: unknown; cookies?: unknown } }>(event: T): T {
  if (event.request) {
    if (event.request.url) event.request.url = stripUrlSecrets(event.request.url)
    delete event.request.query_string
    delete event.request.cookies
  }
  return event
}

function scrubBreadcrumb<T extends { data?: Record<string, unknown> }>(breadcrumb: T): T {
  const data = breadcrumb.data
  if (data) {
    for (const key of ['url', 'from', 'to']) {
      if (typeof data[key] === 'string') data[key] = stripUrlSecrets(data[key])
    }
  }
  return breadcrumb
}

/**
 * Starts error reporting when a DSN is configured; otherwise does nothing.
 * The DSN comes from the container's SENTRY_DSN (written into config.js at
 * start) or VITE_SENTRY_DSN, so one image serves every environment.
 *
 * Loaded lazily so the SDK never delays first paint. Errors thrown before it
 * finishes loading are not reported, which is the price of that.
 */
export function initMonitoring(): void {
  const dsn = runtimeValue('sentryDsn') ?? import.meta.env.VITE_SENTRY_DSN
  if (!dsn) return

  void import('@sentry/react')
    .then((mod) => {
      mod.init({
        dsn,
        environment: runtimeValue('sentryEnvironment') ?? import.meta.env.MODE,
        // Errors only: no performance tracing or session replay, and the SDK's
        // default of not attaching user data is left as is.
        tracesSampleRate: 0,
        ignoreErrors: IGNORED_ERRORS,
        beforeSend: scrubEvent,
        beforeBreadcrumb: scrubBreadcrumb,
      })
      sentry = mod
    })
    .catch(() => {
      // Blocked by an ad blocker or offline: monitoring must never break the app.
    })
}

/** Reports a caught error; a no-op until (and unless) monitoring is running. */
export function captureError(error: unknown, componentStack?: string | null): void {
  sentry?.captureException(error, componentStack ? { contexts: { react: { componentStack } } } : undefined)
}
