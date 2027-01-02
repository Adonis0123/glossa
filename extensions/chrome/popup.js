const msg = (key) => chrome.i18n.getMessage(key) || key;

const titleEl = document.getElementById("ext-title");
const statusEl = document.getElementById("status-box");
const hintSelectionEl = document.getElementById("hint-selection");
const hintImageEl = document.getElementById("hint-image");
const recheckBtn = document.getElementById("recheck-btn");

titleEl.textContent = msg("extName");
hintSelectionEl.textContent = msg("hintSelection");
hintImageEl.textContent = msg("hintImage");
recheckBtn.textContent = msg("retryCheck");

function checkConnection() {
  statusEl.className = "status";
  statusEl.textContent = msg("statusChecking");

  chrome.runtime.sendMessage({ type: "pingKeyling" }, (res) => {
    if (chrome.runtime.lastError || !res || !res.ok) {
      statusEl.className = "status err";
      const detail = res?.error || chrome.runtime.lastError?.message;
      statusEl.textContent = detail
        ? `${msg("statusDisconnected")} (${detail})`
        : msg("statusDisconnected");
      return;
    }

    statusEl.className = "status ok";
    const base = res.running ? msg("statusConnected") : msg("statusReadyIdle");
    statusEl.textContent = res.version ? `${base} (v${res.version})` : base;
  });
}

recheckBtn.addEventListener("click", checkConnection);
checkConnection();
