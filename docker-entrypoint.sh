#!/bin/sh
# Rewrites the runtime config baked into the image with the container's own
# environment before nginx starts. Dropped into /docker-entrypoint.d/, which the
# official nginx image executes on boot.
set -eu

CONFIG_FILE=/usr/share/nginx/html/config.js
API_URL="${VITE_API_URL:-/api/v1}"

# Empty is meaningful: it turns off subdomain storefronts, leaving stores
# reachable only at /store/<slug>.
ROOT_DOMAIN="${VITE_STOREFRONT_ROOT_DOMAIN:-}"

# Optional error reporting. Empty disables it (the bundle skips loading Sentry).
SENTRY_DSN="${SENTRY_DSN:-}"
SENTRY_ENVIRONMENT="${SENTRY_ENVIRONMENT:-production}"

cat > "$CONFIG_FILE" <<EOF
window.__APP_CONFIG__ = {
  apiUrl: '${API_URL}',
  storefrontRootDomain: '${ROOT_DOMAIN}',
  sentryDsn: '${SENTRY_DSN}',
  sentryEnvironment: '${SENTRY_ENVIRONMENT}',
}
EOF

echo "[entrypoint] runtime config written: apiUrl=${API_URL} storefrontRootDomain=${ROOT_DOMAIN:-<none>}"

# ---------------------------------------------------------------------------
# Link-preview prerendering.
#
# PRERENDER_UPSTREAM is the API's address on the internal network (in EasyPanel,
# "<project>_<service>:3000"). Left unset, the map below sends every request to
# an empty value and the conditional in default.conf never fires — the site
# behaves exactly as it does without this feature.
#
# Search-engine crawlers are absent from the list on purpose: they execute
# JavaScript and should index the real page, not this stub.
# ---------------------------------------------------------------------------
PRERENDER_UPSTREAM="${PRERENDER_UPSTREAM:-}"
DNS_RESOLVER="${DNS_RESOLVER:-127.0.0.11}"

# ---------------------------------------------------------------------------
# Product images (/uploads).
#
# The API serves uploaded files at /uploads (src/main.ts, useStaticAssets),
# outside its own /api/v1 prefix. Same-origin deployments used to rely on a
# second Traefik path rule ("<domain> -> /uploads -> api service") to route
# these requests directly to the API, bypassing this container entirely — but
# in practice that rule's priority against this service's catch-all
# Host(...) rule has proven unreliable to get right in EasyPanel, silently
# falling back to this container's SPA, which serves index.html for the
# request with a 200 (a broken image, not an error anyone notices).
#
# So nginx now proxies /uploads/ itself instead, the same way it already
# proxies link-preview requests below — one fewer moving part outside this
# image's control. Defaults to PRERENDER_UPSTREAM since it's almost always
# the same address; set UPLOADS_UPSTREAM separately only if it needs to
# differ. Left unset, /uploads/ 502s loudly instead of quietly serving HTML
# as if it were a JPEG.
# ---------------------------------------------------------------------------
UPLOADS_UPSTREAM="${UPLOADS_UPSTREAM:-$PRERENDER_UPSTREAM}"

# ---------------------------------------------------------------------------
# Storefront sitemap (/sitemap.xml).
#
# Same reasoning and same default as UPLOADS_UPSTREAM above — the API
# resolves which tenant's sitemap to serve from the Host header on the
# proxied request, so this only ever needs to reach the API, never a
# specific tenant. Left unset, /sitemap.xml 502s loudly instead of quietly
# serving the SPA's index.html as if it were XML.
# ---------------------------------------------------------------------------
SITEMAP_UPSTREAM="${SITEMAP_UPSTREAM:-$PRERENDER_UPSTREAM}"

{
  # Resolved per request rather than at startup, so nginx boots even when the
  # API container isn't up yet.
  echo "resolver ${DNS_RESOLVER} ipv6=off valid=30s;"
  echo ''
  # Requests for files (anything with an extension) are never documents.
  echo 'map $uri $prerender_is_document {'
  echo '    default 1;'
  echo '    "~*\.[a-z0-9]+$" 0;'
  echo '}'
  echo ''
  echo 'map "$prerender_is_document:$http_user_agent" $prerender_upstream {'
  echo '    default "";'
  if [ -n "$PRERENDER_UPSTREAM" ]; then
    echo "    \"~*^1:.*(facebookexternalhit|WhatsApp|Twitterbot|TelegramBot|LinkedInBot|Slackbot|Discordbot|Pinterest|SkypeUriPreview|vkShare|redditbot|Iframely|embedly)\" \"${PRERENDER_UPSTREAM}\";"
  fi
  echo '}'
  echo ''
  echo 'map "" $uploads_upstream {'
  echo "    default \"${UPLOADS_UPSTREAM}\";"
  echo '}'
  echo ''
  echo 'map "" $sitemap_upstream {'
  echo "    default \"${SITEMAP_UPSTREAM}\";"
  echo '}'
} > /etc/nginx/conf.d/00-prerender.conf

echo "[entrypoint] link-preview prerender: ${PRERENDER_UPSTREAM:-disabled}"
echo "[entrypoint] uploads proxy: ${UPLOADS_UPSTREAM:-disabled (will 502)}"
echo "[entrypoint] sitemap proxy: ${SITEMAP_UPSTREAM:-disabled (will 502)}"

# ---------------------------------------------------------------------------
# Security response headers (HSTS + Content-Security-Policy).
#
# Generated here, not hardcoded in nginx.conf, because two parts of the policy
# depend on the environment: connect-src must allow the Sentry ingest host
# (taken from SENTRY_DSN) and the API origin when it is not same-origin.
#
# nginx does not inherit add_header into a location that sets its own, so
# nginx.conf includes this file from the server block AND from every location
# that adds a header (Cache-Control) — otherwise the HTML, the one response the
# CSP exists for, would be the one without it.
#
# CSP_REPORT_ONLY=true sends the policy as Content-Security-Policy-Report-Only
# (the browser logs violations to the console but blocks nothing): the escape
# hatch if a legitimate integration turns out to be blocked.
# HSTS_INCLUDE_SUBDOMAINS=true also pins every store subdomain to HTTPS; enable
# it only once the wildcard certificate is working.
# ---------------------------------------------------------------------------
CONNECT_EXTRA=""
case "$API_URL" in
  http://*|https://*)
    CONNECT_EXTRA="$CONNECT_EXTRA $(printf '%s' "$API_URL" | sed -E 's#^(https?://[^/]+).*#\1#')"
    ;;
esac
if [ -n "$SENTRY_DSN" ]; then
  CONNECT_EXTRA="$CONNECT_EXTRA $(printf '%s' "$SENTRY_DSN" | sed -E 's#^(https?://)[^@/]*@([^/]+).*#\1\2#')"
fi

CSP="default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self'${CONNECT_EXTRA}; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'self'"

CSP_HEADER="Content-Security-Policy"
if [ "${CSP_REPORT_ONLY:-false}" = "true" ]; then
  CSP_HEADER="Content-Security-Policy-Report-Only"
fi

HSTS="max-age=31536000"
if [ "${HSTS_INCLUDE_SUBDOMAINS:-false}" = "true" ]; then
  HSTS="${HSTS}; includeSubDomains"
fi

cat > /etc/nginx/security-headers.conf <<EOF
add_header Strict-Transport-Security "${HSTS}" always;
add_header ${CSP_HEADER} "${CSP}" always;
add_header X-Content-Type-Options "nosniff" always;
add_header X-Frame-Options "SAMEORIGIN" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
EOF

echo "[entrypoint] security headers: ${CSP_HEADER}, HSTS ${HSTS}"
