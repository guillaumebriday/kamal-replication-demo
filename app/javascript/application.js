// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"

// Poll the live panel, so the whole demo happens without a page reload: write a ping
// and watch it appear on the standby a beat later, then watch the DatabaseSelector
// flip from :writing back to :reading on its own when the session pin expires.
//
// Turbo has no built-in polling, and this is the whole of it: reload the frame on an
// interval, and only while the tab is actually visible.
const POLL_INTERVAL = 1000

let timer

function pollLivePanel() {
  clearInterval(timer)

  const frame = document.getElementById("live")
  if (!frame) return

  timer = setInterval(() => {
    if (document.visibilityState === "visible") frame.reload()
  }, POLL_INTERVAL)
}

document.addEventListener("turbo:load", pollLivePanel)
