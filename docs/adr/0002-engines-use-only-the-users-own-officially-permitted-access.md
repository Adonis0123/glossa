# Translation Engines use only the user's own, officially permitted access

Glossa lets you translate with services you already use. Glossa runs no translation server. It uses only access methods the provider explicitly allows for third-party apps. If a provider forbids a method or leaves its status unclear, Glossa leaves it out. Model selection favors fast, concise replies for short lookups.

Supported engines:

- **Sign in with ChatGPT** — OpenAI's official OAuth flow enabling open-source apps to send requests under the user's ChatGPT plan.
- **API key** — the user's own key for any OpenAI-compatible endpoint (Anthropic, Gemini, xAI, DeepSeek, a local Ollama, …), billed directly to the key owner.
- **Claude Code (installed)** — a long-running process using the user's own unmodified `claude` binary signed in by the user, driven over `--input-format stream-json` with the fastest model, no tools, no MCP, no settings, and a translator-only system prompt (measured ~0.8 s per sentence warm, ~650 tokens). As Anthropic states, "Nor does it prevent an end user from signing in to the unmodified Claude Code binary with their own Claude subscription." Glossa adheres to Anthropic's conditions for running Claude Code in a product: the binary is never modified or bundled, none of its sign-in methods are disabled, and each user authenticates with their own credentials, which Glossa never reads or stores.
- **Apple Translation** — runs on-device with no account required.
- **Google Cloud Translation** — requires the user's own official API key.
- **Gemini** — you supply a separate Google AI Studio key. Glossa sends the requested text and translation instructions to the [Gemini Developer API](https://aistudio.google.com/api-reference/generate-content) using [Gemini 3.5 Flash-Lite](https://aistudio.google.com/docs/models/gemini-3.5-flash-lite) and streams the reply as it arrives. Canceling a request stops local processing and closes the stream, though charges may still apply.

Gemini API access is restricted to adults developing for professional or business use in [supported regions](https://aistudio.google.com/docs/available-regions). Do not offer it in clients directed at or likely to be used by minors. The EEA, UK, and Switzerland require paid services. Google may use free-tier content for product improvement and human review. Review the [terms](https://aistudio.google.com/docs/terms) before enabling this integration or distributing a build that includes it.

## Considered Options

- **Claude Pro/Max OAuth inside Glossa.** Rejected because "Anthropic does not permit third-party developers to offer Claude.ai login into their own applications, or to route requests through Free, Pro, or Max plan credentials on behalf of their users." Anthropic has enforced this policy with account bans since April 2026.
- **Gemini or Antigravity subscription sign-in.** Glossa never imports another application’s credentials. Use the dedicated Gemini Developer API with a key you supply.
- **[Agent Client Protocol](https://agentclientprotocol.com/get-started/introduction) (ACP).** Both [Gemini CLI](https://geminicli.com/docs/cli/acp-mode/) and [Antigravity CLI](https://antigravity.google/docs/ide/extensions/acp/) support ACP. [Gemini CLI saves conversations](https://geminicli.com/docs/cli/session-management/). Antigravity can run preapproved actions and global hooks. [ACP leaves sandboxing to the host](https://agentclientprotocol.com/protocol/v1/security). Neither agent advertised [session deletion](https://agentclientprotocol.com/protocol/v1/session-delete) in local v1 initialization checks with Gemini CLI 0.73.0 and Antigravity CLI 1.5.30. These checks did not send prompts or measure translation speed. Reconsider ACP when an officially supported mode can disable tools, hooks, and local conversation recording before the first prompt. Do not assume an agent login authorizes a different client.
- **SuperGrok OAuth.** Rejected for now because xAI has not published a policy permitting it. We will revisit this if xAI does.
- **Google's unofficial free endpoint (`translate_a/single?client=gtx`).** Rejected because it is not an official API, and Google can block the endpoint or the user's IP at any time.
- **Other agent CLIs as engines (`codex app-server`, `grok`, `cursor-agent`, `agy`).** Rejected after measuring 1.3 s to 43 s per sentence warm with 20–33k input tokens each, which is too slow for Hover Translate and wasteful of user quota. ChatGPT users can use the faster official Sign in with ChatGPT flow instead.
- **Local proxies that re-expose subscriptions as an API (e.g. CLIProxyAPI).** Neither supported nor documented, because they bypass the provider rules listed above.

## Consequences

- ChatGPT, Claude Code, Gemini, and API Key share one translation contract. A term lookup can add a short gloss. Paragraphs and image text use the translation alone. Each adapter keeps its own authorization and wire format. The first nonblank text starts the visible answer. A blocked or interrupted response cannot populate the cache. Users can switch to Apple Translation themselves.
- Keep the first-launch checks intact. Explain the self-signed community build and the Developer ID option in the [release guide](../release.md). Stop on a warning about damage or malware. Never strip the quarantine flag.

See the [engine choice and theme snapshot](../architecture/2026-12-14-engine-choice-and-themes.md) for details on defaults, one-time switching, and language pack controls.

See [engine trials and Gemini](../architecture/2026-12-14-engine-trials.md) for request routing, isolation, and error handling.
