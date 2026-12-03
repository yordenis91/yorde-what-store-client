import { afterEach, describe, expect, it, vi } from 'vitest'
import { captureError, initMonitoring, stripUrlSecrets } from './monitoring'

describe('stripUrlSecrets', () => {
  it('drops the query string, where reset and invite tokens live', () => {
    expect(stripUrlSecrets('https://shop.example.com/reset-password?token=abc123')).toBe(
      'https://shop.example.com/reset-password',
    )
  })

  it('drops the fragment', () => {
    expect(stripUrlSecrets('/orders/7#secret')).toBe('/orders/7')
  })

  it('leaves a clean URL alone', () => {
    expect(stripUrlSecrets('/store/acme/cart')).toBe('/store/acme/cart')
  })
})

describe('monitoring without a DSN', () => {
  afterEach(() => {
    delete window.__APP_CONFIG__
    vi.unstubAllEnvs()
  })

  it('initMonitoring does nothing and does not throw', () => {
    vi.stubEnv('VITE_SENTRY_DSN', '')
    expect(() => initMonitoring()).not.toThrow()
  })

  it('captureError is a no-op before monitoring has started', () => {
    expect(() => captureError(new Error('boom'), 'at Foo')).not.toThrow()
  })

  it('ignores the unsubstituted config.js placeholder', () => {
    window.__APP_CONFIG__ = { sentryDsn: '__SENTRY_DSN__' }
    vi.stubEnv('VITE_SENTRY_DSN', '')
    expect(() => initMonitoring()).not.toThrow()
  })
})
