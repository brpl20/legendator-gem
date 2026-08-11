module Legendator
  class Configuration
    attr_accessor :model, :target_language,
                  :max_tokens_per_chunk, :prompt_overhead, :temperature,
                  :api_key

    attr_reader :fallback_models, :max_retries, :retry_base_delay, :concurrency

    # Sane default: cheap, 1M input context, 128k output ceiling.
    DEFAULT_MODEL = "openai/gpt-5.6-luna".freeze

    def initialize
      @model                = ENV.fetch("DEFAULT_MODEL", DEFAULT_MODEL)
      @target_language      = ENV.fetch("DEFAULT_TARGET_LANGUAGE", "pt-BR")
      @max_tokens_per_chunk = ENV.fetch("MAX_TOKENS_PER_CHUNK", "6000").to_i
      @prompt_overhead      = ENV.fetch("PROMPT_OVERHEAD", "200").to_i
      @temperature          = ENV.fetch("TEMPERATURE", "0.1").to_f
      @api_key              = nil
      @fallback_models      = []
      @max_retries          = 3        # retries per model (total attempts = max_retries + 1)
      @retry_base_delay     = 2        # base delay in seconds for exponential backoff
      @concurrency          = ENV.fetch("CONCURRENCY", "4").to_i  # chunks in flight at once
    end

    def max_retries=(value)
      value = value.to_i
      raise Legendator::ConfigurationError, "max_retries must be between 0 and 10 (got #{value})" unless (0..10).include?(value)
      @max_retries = value
    end

    def retry_base_delay=(value)
      value = value.to_f
      raise Legendator::ConfigurationError, "retry_base_delay must be between 0.1 and 30 (got #{value})" unless value >= 0.1 && value <= 30
      @retry_base_delay = value
    end

    # Chunks translated at the same time. Higher is faster but courts 429s;
    # the per-model retry with backoff absorbs the occasional one.
    def concurrency=(value)
      value = value.to_i
      raise Legendator::ConfigurationError, "concurrency must be between 1 and 16 (got #{value})" unless (1..16).include?(value)
      @concurrency = value
    end

    # Models tried in order when the primary model fails.
    def fallback_models=(list)
      raise Legendator::ConfigurationError, "fallback_models must be an Array" unless list.is_a?(Array)
      list.each_with_index do |entry, i|
        raise Legendator::ConfigurationError, "fallback_models[#{i}] must be a non-empty String" unless entry.is_a?(String) && !entry.strip.empty?
      end
      @fallback_models = list
    end

    # The single OpenRouter key. Falls back to ENV when not configured.
    def resolved_api_key
      key = @api_key || ENV["OPENROUTER_API_KEY"]
      key.to_s.empty? ? nil : key
    end
  end
end
