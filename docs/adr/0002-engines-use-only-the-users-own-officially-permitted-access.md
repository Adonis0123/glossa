# Translation Engines use only the user's own, officially permitted access

Glossa lets users translate with the AI services they already pay for, while running no backend service of its own and using only access paths officially permitted by each provider for third-party apps. If a provider's policy forbids or does not address a path, Glossa will not offer it, even when other apps do. Each AI Engine defaults to that provider's fastest model since translation prioritizes speed over reasoning, though users can change the model.

Supported engines:

- **Sign in with ChatGPT** — OpenAI's official OAuth flow enabling open-source apps to send requests under the user's ChatGPT plan.
- **API key** — the user's own key for any OpenAI-compatible endpoint (Anthropic, Gemini, xAI, DeepSeek, a local Ollama, …), billed directly to the key owner.
- **Claude Code (installed)** — a long-running process using the user's own unmodified `claude` binary signed in by the user, driven over `--input-format stream-json` with the fastest model, no tools, no MCP, no settings, and a translator-only system prompt (measured ~0.8 s per sentence warm, ~650 tokens). As Anthropic states, "Nor does it prevent an end user from signing in to the unmodified Claude Code binary with their own Claude subscription." Glossa adheres to Anthropic's conditions for running Claude Code in a product: the binary is never modified or bundled, none of its sign-in methods are disabled, and each user authenticates with their own credentials, which Glossa never reads or stores.
- **Apple Translation** — runs on-device with no account required.
- **Google Cloud Translation** — requires the user's own official API key.

## Considered Options

- **Claude Pro/Max OAuth inside Glossa.** Rejected because "Anthropic does not permit third-party developers to offer Claude.ai login into their own applications, or to route requests through Free, Pro, or Max plan credentials on behalf of their users." Anthropic has enforced this policy with account bans since April 2026.
- **Gemini / Antigravity subscription OAuth.** Rejected because Google's terms prohibit third-party access, and paid users faced bans in 2026.
- **SuperGrok OAuth.** Rejected for now because xAI has not published a policy permitting it. We will revisit this if xAI does.
- **Google's unofficial free endpoint (`translate_a/single?client=gtx`).** Rejected because it is not an official API, and Google can block the endpoint or the user's IP at any time.
- **Other agent CLIs as engines (`codex app-server`, `grok`, `cursor-agent`, `agy`).** Rejected after measuring 1.3 s to 43 s per sentence warm with 20–33k input tokens each, which is too slow for Hover Translate and wasteful of user quota. ChatGPT users can use the faster official Sign in with ChatGPT flow instead.
- **Local proxies that re-expose subscriptions as an API (e.g. CLIProxyAPI).** Neither supported nor documented, because they bypass the provider rules listed above.

## Consequences

- Distribution follows the same principle. Releases remain unnotarized until a paid Apple Developer account is obtained, and installers never strip the quarantine flag, so users open the app via System Settings → Privacy & Security → Open Anyway.

See the [engine choice and theme snapshot](../architecture/2026-12-14-engine-choice-and-themes.md) for details on defaults, one-time switching, and language pack controls.
