# Legendator

Translate SRT subtitles using AI. Every model is reached through
[OpenRouter](https://openrouter.ai) — one key, one wire format.

## Installation

Add to your Gemfile:

```ruby
gem "legendator"
```

And run:

```sh
bundle install
```

Or install directly:

```sh
gem install legendator
```

## Configuration

```ruby
Legendator.configure do |config|
  config.api_key = "sk-or-..."              # OpenRouter key
  config.model   = "openai/gpt-5.6-luna"    # any OpenRouter model slug
  config.target_language = "pt-BR"
end
```

Environment variables (`.env`) work as defaults when no configuration block is set:

```
OPENROUTER_API_KEY=sk-or-...
DEFAULT_MODEL=openai/gpt-5.6-luna
DEFAULT_TARGET_LANGUAGE=pt-BR
```

## Usage

### Translate a file

```ruby
result = Legendator.translate("movie.srt", lang: "pt-BR", context: "Action movie")
result.srt_content   # translated SRT string
result.coverage      # { total_subtitles: 100, translated: 100, ... }
result.token_usage   # { input_tokens: 5000, output_tokens: 4000, ... }
```

### Translate a string

```ruby
srt_string = File.read("movie.srt")
result = Legendator.translate_content(srt_string, lang: "es")
```

### Dry run (estimate tokens, no API calls)

```ruby
info = Legendator.dry_run("movie.srt")
info[:subtitles]          # number of subtitles
info[:chunks]             # chunking details
info[:estimated_tokens]   # token estimate
```

### Rails initializer

```ruby
# config/initializers/legendator.rb
Legendator.configure do |config|
  config.api_key = Rails.application.credentials.dig(:openrouter, :api_key)
  config.model   = "openai/gpt-5.6-luna"
end
```

### Model fallback cascade

Configure fallback models so translation continues if the primary model fails:

```ruby
Legendator.configure do |config|
  config.api_key = "sk-or-..."
  config.model   = "openai/gpt-5.6-luna"

  # If the primary fails, try these in order
  config.fallback_models = [
    "deepseek/deepseek-v4-flash-0731",
    "openai/gpt-5-nano"
  ]

  config.max_retries = 3       # retries per model (default: 3)
  config.retry_base_delay = 2  # base delay in seconds (default: 2)
end
```

Each model gets `max_retries` attempts with exponential backoff before moving to the next. Retryable errors include HTTP 429, 500, 502, 503, 504, timeouts, and connection failures.

### Per-call overrides

```ruby
Legendator.translate_content(
  srt_string,
  lang: "pt-BR",
  model: "openai/gpt-5.6-luna",
  fallback_models: ["deepseek/deepseek-v4-flash-0731"]
)
```

## CLI

```sh
legendator translate movie.srt --lang=pt-BR --context="Action movie. Keep 'Cheese' as the nickname Queijo."
legendator dry-run movie.srt
legendator info movie.srt
legendator debug movie.srt
```

Options:

- `--model=openai/gpt-5.6-luna`
- `--lang=pt-BR`
- `--context="..."`
- `--max-tokens=6000`
- `--output=output.srt`

## Production Checklist

Items already implemented:

- [x] Model fallback cascade (primary + N fallbacks, all via OpenRouter)
- [x] Retry with exponential backoff and jitter per model
- [x] Retryable error classification (429, 5xx, timeouts, connection errors)
- [x] Consistency checker (structural + semantic via AI)
- [x] Missing subtitle repair (up to 2 attempts)
- [x] UTF-8 encoding fallback chain (UTF-8, ISO-8859-1, Windows-1252, UTF-16)

Pending items for future hardening:

- [ ] Structured logging (configurable logger with levels)
- [ ] Cost calculation fallback when API does not return cost data
- [ ] Strict mode option (fail on incomplete translations instead of continuing)
- [ ] Encoding loss warnings (log when invalid chars are replaced with `?`)
- [ ] Rate limiting / request queueing for high-volume usage
- [ ] Benchmarks and performance profiling for large files

## License

MIT License. See [LICENSE.txt](LICENSE.txt).
