/* Dar Afia — FCM service worker (Phase 5, free parts).
   ----------------------------------------------------------------------
   This worker is registered ONLY by src/push.js, and ONLY when a
   Firebase project is configured (VITE_FIREBASE_* env vars). It is
   inert otherwise: it is never registered when Firebase is absent,
   and it does nothing at all until the page hands it the public
   Firebase config.

   Why the config arrives by message: a file in public/ is copied to
   dist/ verbatim — Vite does not inject env vars into it. The page
   (src/push.js) posts { type: 'da-fcm-config', config } right after
   registering this worker and on every app launch while push is
   enabled. The config values are PUBLIC by design (apiKey etc. are
   not secrets — FCM security lives in the VAPID key + server key,
   which never appear here).

   Background messages: when a push arrives while the app is closed,
   the handler below shows a system notification. Tapping it focuses
   the open app tab (or opens the app at the notification's link).
   Foreground messages are handled in the page itself (src/push.js
   onMessage) and saved as in-app notifications.

   This worker NEVER touches the platform's own /sw.js (registered in
   src/main.jsx) — it is a separate registration for push only. If
   Firebase is never configured, this file is never registered and
   never runs. */

let firebaseApp = null
let messaging = null
let firebaseReady = false

function initFirebase(config) {
  if (firebaseReady) return true
  try {
    if (!config || !config.apiKey || !config.projectId || !config.messagingSenderId || !config.appId) return false
    if (typeof importScripts !== 'function') return false
    importScripts('https://www.gstatic.com/firebasejs/10.14.1/firebase-app-compat.js')
    importScripts('https://www.gstatic.com/firebasejs/10.14.1/firebase-messaging-compat.js')
    firebaseApp = firebase.initializeApp(config)
    messaging = firebase.messaging()
    messaging.onBackgroundMessage((payload) => {
      try {
        const n = payload.notification || {}
        const data = payload.data || {}
        const title = n.title || data.title || 'دار عافية'
        const body = n.body || data.body || ''
        const link = data.link || '/'
        self.registration.showNotification(title, {
          body: body || undefined,
          tag: 'da-' + (data.kind || 'push'),
          data: { link, kind: data.kind || 'push' },
        })
      } catch (e) {
        /* a bad payload never breaks the worker */
      }
    })
    firebaseReady = true
    return true
  } catch (e) {
    return false
  }
}

self.addEventListener('message', (event) => {
  try {
    const data = event.data || {}
    if (data.type === 'da-fcm-config' && data.config) {
      initFirebase(data.config)
    }
  } catch (e) {
    /* ignore */
  }
});

self.addEventListener('notificationclick', (event) => {
  try {
    event.notification.close()
    const link = (event.notification.data && event.notification.data.link) || '/'
    const url = new URL(link, self.location.origin).href
    event.waitUntil(
      clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
        for (const client of list) {
          if ('focus' in client) {
            try {
              if (client.url === url) return client.focus()
            } catch (e) {
              /* fall through to open */
            }
          }
        }
        if (clients.openWindow) return clients.openWindow(url)
        return undefined
      }),
    )
  } catch (e) {
    /* ignore */
  }
})
