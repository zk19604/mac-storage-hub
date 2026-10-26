# PRIVACY_AND_AI.md

The AI layer is optional, bring-your-own-key, and advisory. Skipping it leaves a fully working template report.

## Principles
- Send only **aggregated stats and category/target IDs**. No file contents, no personal file names.
- Redact home-directory username and project names by default.
- Show **"What gets sent"** (exact payload) before the first call and any time from Settings.
- The AI never executes anything. Output is suggestions mapped to known target IDs.
- No telemetry; the only network call is the user-triggered/weekly LLM request.

## Payload (illustrative)
```json
{
  "period": "7d",
  "free_bytes_start": 0, "free_bytes_end": 0,
  "category_sizes": [{"target": "docker_build_cache", "bytes": 0, "delta_bytes": 0}],
  "ram": {"avg_gb": 0, "peak_gb": 0},
  "top_apps": [{"name": "Slack", "avg_gb": 0}],
  "thermal_events": 0,
  "cleaned_bytes": 0
}
```
Values are placeholders; app names may be generalized or hidden per setting. Project names and paths never appear.

## Response contract
```json
{"recommendations":[{"target":"docker_build_cache","reason":"...","priority":2}]}
```
Validation: parse strictly; drop entries whose `target` is not in the registry; clamp priority; truncate reasons; ignore any extra fields or instructions. Failure -> template report.

## Providers
`LLMProvider` protocol with Anthropic, OpenAI, Google, and local Ollama (no key, fully private). Model name is a free-text setting, never a hardcoded list. Timeouts and a single retry; no streaming needed.

## Keys
Stored in Keychain only. Never logged, never in the payload preview, never in the repo.

## Prompt-injection stance
App names or other strings in the payload are untrusted data. The system prompt tells the model to treat them as data; our validator makes injection harmless because output cannot do more than rank known target IDs.

## Cost
One weekly call plus on-demand "Ask about my storage": cents.

## Privacy review checklist
- [ ] Payload equals the preview, byte for byte
- [ ] Redaction applied (username, home path, project names)
- [ ] No paths or file names
- [ ] Key never logged
- [ ] Output validated against registry
