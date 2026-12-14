# Translation Engines use only the user's own, officially permitted access

Glossa's selling point is translating with the AI the user already pays for, but Glossa runs no service of its own and only uses access paths that the provider officially permits for third-party apps. Where a provider's policy is silent or forbids it, Glossa does not offer that path, even if other apps do. Each AI Engine defaults to that provider's fastest model, because translation needs speed more than reasoning; the user can change the model.

Engines offered:

- **Sign in with ChatGPT** — OpenAI's official OAuth flow for open-source apps to run requests on the user's ChatGPT plan.
- **API key** — the user's own key for any OpenAI-compatible endpoint (Anthropic, Gemini, xAI, DeepSeek, a local Ollama, …), billed to the key owner.
- **Claude Code (installed)** — a long-running process of the user's own, unmodified `claude` binary that the user signed in to themselves, driven over `--input-format stream-json` with the fastest model, no tools, no MCP, no settings and a translator-only system prompt (measured ~0.8 s per sentence warm, ~650 tokens). Anthropic: "Nor does it prevent an end user from signing in to the unmodified Claude Code binary with their own Claude subscription." Glossa keeps the conditions Anthropic sets for running Claude Code in a product: the binary is never modified or bundled, none of its sign-in methods are disabled, and each user authenticates with their own credentials, which Glossa never reads or stores.
- **Apple Translation** — on-device, no account.
- **Google Cloud Translation** — only with the user's own official API key.

## Considered Options

- **Claude Pro/Max OAuth inside Glossa.** Rejected: "Anthropic does not permit third-party developers to offer Claude.ai login into their own applications, or to route requests through Free, Pro, or Max plan credentials on behalf of their users." Enforced with account bans since April 2026.
- **Gemini / Antigravity subscription OAuth.** Rejected: Google's terms forbid third-party access; paid users were banned in 2026.
- **SuperGrok OAuth.** Rejected for now: xAI has published no policy permitting it. Revisit if it does.
- **Google's unofficial free endpoint (`translate_a/single?client=gtx`).** Rejected: not an official API; Google can block it or the user's IP at any time.
- **Other agent CLIs as engines (`codex app-server`, `grok`, `cursor-agent`, `agy`).** Rejected: measured warm 1.3 s to 43 s per sentence with 20–33k input tokens each, too slow for Hover Translate and wasteful of the user's quota; ChatGPT users get the faster official Sign in with ChatGPT instead.
- **Local proxies that re-expose subscriptions as an API (e.g. CLIProxyAPI).** Not supported or documented, since they route around the providers' rules above.

## Consequences

- Distribution follows the same rule: releases are not notarized until there is a paid Apple Developer account, and installers do not strip the quarantine flag; users open the app through System Settings → Privacy & Security → Open Anyway.

See the [engine choice and theme snapshot](../architecture/2026-12-14-engine-choice-and-themes.md) for the default, one-time switching and language pack controls.
