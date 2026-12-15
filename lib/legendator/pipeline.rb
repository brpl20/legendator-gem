module Legendator
  class Pipeline
    Result = Struct.new(
      :srt_content, :coverage, :token_usage, :chunks_info, :model, :cost, :consistency,
      :glossary,
      keyword_init: true
    )

    def initialize(
      model: Config.model,
      target_language: Config.target_language,
      context: nil,
      max_tokens_per_chunk: Config.max_tokens_per_chunk,
      api_key: nil,
      logger: nil,
      fallback_models: nil,
      concurrency: nil,
      glossary: :build
    )
      @model = model
      @target_language = target_language
      @context = Legendator.to_utf8(context)
      @max_tokens = max_tokens_per_chunk
      @api_key = api_key
      @logger = logger
      @logger_mutex = Mutex.new
      @fallback_models = fallback_models || Legendator.configuration.fallback_models || []
      @concurrency = concurrency || Legendator.configuration.concurrency
      # :build => derive one, nil/false => skip, a Glossary::Result => reuse it
      @glossary = glossary

      @token_counter = TokenCounter.new(model: @model)
      @file_breaker = FileBreaker.new(
        token_counter: @token_counter,
        max_tokens_per_chunk: @max_tokens
      )
    end

    MAX_REPAIR_ATTEMPTS = 2
    # A misaligned batch is redone in halves; stop splitting at this size or depth.
    MIN_REALIGN_BATCH = 8
    MAX_REALIGN_DEPTH = 4

    # Run the full pipeline on an SRT file
    def run(srt_content)
      log "[1/7] Parsing SRT file..."
      parser = SrtParser.new(srt_content)
      texts = parser.extract_texts
      timestamps = parser.extract_timestamps

      if texts.empty?
        raise "No subtitles found in the file"
      end

      log "     Found #{texts.size} subtitles"
      log "     Token counting method: #{@token_counter.method_used}"

      log "[2/7] Breaking into chunks..."
      chunks = @file_breaker.break_into_chunks(texts)
      chunks_info = @file_breaker.summary(chunks)
      log "     #{chunks_info[:total_chunks]} chunks, ~#{chunks_info[:total_tokens]} tokens total"

      # Build model chain: primary first, then fallbacks (excluding duplicates of the primary)
      model_chain = [@model] + @fallback_models.reject { |m| m == @model }

      total_input_tokens = 0
      total_output_tokens = 0
      total_cost = 0.0

      glossary = resolve_glossary(texts)
      if glossary && !glossary.empty?
        total_input_tokens += glossary.input_tokens
        total_output_tokens += glossary.output_tokens
        total_cost += glossary.cost.to_f
      end

      log "[3/7] Translating #{chunks.size} chunks with #{@model} (#{@concurrency} at a time)..."
      results = translate_chunks(chunks, model_chain, chunk_context(glossary))

      # Merge in chunk order, on this thread only — the worker threads never
      # touch shared state, so ordering and totals stay deterministic.
      all_translations = {}
      active_model = nil
      client = nil
      results.each_with_index do |result, i|
        all_translations.merge!(result[:translations])
        total_input_tokens += result[:response].input_tokens
        total_output_tokens += result[:response].output_tokens
        if result[:response].cost
          total_cost += result[:response].cost
        else
          log "     Warning: no cost data returned for chunk #{i + 1}"
        end
        active_model ||= result[:active_model]
        client ||= result[:client]
      end

      # Use a successful client for repairs
      client ||= AiClient.new(model: @model, api_key: @api_key)

      log "[4/7] Repairing missing subtitles..."
      repair_result = repair_missing(client, texts, all_translations)
      total_input_tokens += repair_result[:input_tokens]
      total_output_tokens += repair_result[:output_tokens]
      total_cost += repair_result[:cost]

      # Remove extra IDs not in original
      extra_ids = all_translations.keys - texts.keys
      if extra_ids.any?
        log "     Removing #{extra_ids.size} extra IDs: #{extra_ids.sort.join(', ')}"
        extra_ids.each { |id| all_translations.delete(id) }
      end

      log "[5/7] Reconstructing SRT..."
      reconstructor = SrtReconstructor.new(all_translations, timestamps, texts)
      srt_output = reconstructor.build
      coverage = reconstructor.coverage_report
      log "     Coverage: #{coverage[:coverage_percent]}% (#{coverage[:translated]}/#{coverage[:total_subtitles]})"

      if coverage[:missing_ids].any?
        log "     Missing IDs after repair: #{coverage[:missing_ids].join(', ')}"
      end

      log "[6/7] Checking consistency..."
      consistency_checker = ConsistencyChecker.new(
        original_srt: srt_content,
        translated_srt: srt_output,
        target_language: @target_language,
        model: active_model || @model,
        api_key: @api_key
      )
      consistency = consistency_checker.run

      if consistency.pass?
        log "     Consistency check passed"
      else
        log "     !!! CONSISTENCY CHECK FAILED — review before using this file !!!"
        consistency.errors.each { |e| log "     - #{e}" }
      end

      log "[7/7] Done!"

      Result.new(
        srt_content: srt_output,
        coverage: coverage,
        token_usage: {
          input_tokens: total_input_tokens,
          output_tokens: total_output_tokens,
          total_tokens: total_input_tokens + total_output_tokens
        },
        chunks_info: chunks_info,
        model: active_model || @model,
        cost: total_cost,
        consistency: consistency,
        glossary: glossary
      )
    end

    # Dry run: parse + chunk but don't call AI
    def dry_run(srt_content)
      parser = SrtParser.new(srt_content)
      texts = parser.extract_texts

      chunks = @file_breaker.break_into_chunks(texts)
      chunks_info = @file_breaker.summary(chunks)

      request_estimate = @token_counter.estimate_request(
        texts.values.join("\n"),
        prompt_overhead: 200 * chunks.size
      )

      {
        subtitles: texts.size,
        chunks: chunks_info,
        estimated_tokens: request_estimate,
        model: @model,
        target_language: @target_language
      }
    end

    private

    # Derive the glossary, reuse one that was passed in, or skip entirely.
    def resolve_glossary(texts)
      return nil unless @glossary
      return @glossary if @glossary.is_a?(Glossary::Result)

      log "[2.5/7] Reading the whole file to fix terms across chunks..."
      result = Glossary.new(
        texts,
        target_language: @target_language,
        model: @model,
        api_key: @api_key,
        context: @context,
        token_counter: @token_counter
      ).build

      if result.failed?
        log "     WARNING: glossary step failed (#{result.error}) — translating WITHOUT a glossary; " \
            "terms may drift between chunks"
      elsif result.empty?
        log "     No glossary produced — translating without one"
      else
        log "     #{result.terms.size} terms fixed#{result.title.empty? ? '' : " (#{result.title})"}"
      end

      result
    end

    # The user's own context always wins; the glossary is appended under it.
    def chunk_context(glossary)
      parts = []
      parts << @context if @context && !@context.strip.empty?
      parts << glossary.to_prompt if glossary && !glossary.empty?
      parts.empty? ? nil : parts.join("\n\n")
    end

    # Translate every chunk, at most @concurrency in flight. Chunks are
    # independent by construction, so this is pure wall-clock savings: a
    # 7-chunk film went from 7 serial round trips to 2 waves.
    #
    # Net::HTTP releases the GVL while waiting on the socket, so plain threads
    # are enough — no need for a process pool.
    def translate_chunks(chunks, model_chain, context)
      return [] if chunks.empty?

      queue = Queue.new
      chunks.each_with_index { |chunk, i| queue << [chunk, i] }

      results = Array.new(chunks.size)
      failure = nil
      failure_mutex = Mutex.new

      workers = [@concurrency, chunks.size].min
      threads = Array.new(workers) do
        Thread.new do
          loop do
            chunk, i = begin
              queue.pop(true)
            rescue ThreadError
              break
            end

            # Another chunk already failed for good — stop burning tokens.
            break if failure_mutex.synchronize { !failure.nil? }

            begin
              log "     Chunk #{i + 1}/#{chunks.size} (#{chunk.entries.size} subtitles, ~#{chunk.token_count} tokens)..."
              results[i] = translate_batch(chunk.entries, model_chain, context, "Chunk #{i + 1}")
            rescue StandardError => e
              failure_mutex.synchronize { failure ||= e }
              break
            end
          end
        end
      end
      threads.each(&:join)

      raise failure if failure

      results
    end

    # Translate a batch and check that every translation still sits on its own
    # cue. If the model merged two cues and renumbered the rest (see
    # AlignmentChecker), keep what came before the damage and redo the rest in
    # halves — smaller batches give the model less room to drift.
    def translate_batch(entries, model_chain, context, label, depth = 0)
      chunk = FileBreaker::Chunk.new(entries: entries, token_count: 0)
      result = translate_chunk_with_fallback(@file_breaker.format_chunk(chunk), model_chain, context)

      checker = AlignmentChecker.new(entries, result[:translations])
      start = checker.first_suspect_id
      return result unless start

      reasons = checker.issues.map(&:message).join("; ")
      if entries.size <= MIN_REALIGN_BATCH || depth >= MAX_REALIGN_DEPTH
        log "     WARNING: #{label}: still misaligned after #{depth} retry level(s): #{reasons}"
        return result
      end

      redo_ids = entries.keys.sort.select { |id| id >= start }
      log "     #{label}: #{reasons}. Retranslating #{redo_ids.size} subtitle(s) from ID #{start} in smaller batches"

      kept = result[:translations].select { |id, _| entries.key?(id) && id < start }
      parts = redo_ids.each_slice((redo_ids.size / 2.0).ceil).map do |ids|
        translate_batch(entries.slice(*ids), model_chain, context, label, depth + 1)
      end

      combine(result, kept, parts, redo_ids)
    end

    # Merge sub-batch results; token and cost totals include the discarded try.
    def combine(first, kept, parts, redo_ids)
      all = [first] + parts
      responses = all.map { |r| r[:response] }
      costs = responses.map(&:cost)
      response = AiClient::Response.new(
        content: "",
        input_tokens: responses.sum(&:input_tokens),
        output_tokens: responses.sum(&:output_tokens),
        model: first[:response].model,
        raw: {},
        cost: costs.compact.empty? ? nil : costs.sum(&:to_f)
      )
      allowed = redo_ids.to_h { |id| [id, true] }
      translations = parts.each_with_object(kept.dup) do |r, h|
        h.merge!(r[:translations].select { |id, _| allowed.key?(id) })
      end

      { translations: translations, response: response,
        client: first[:client], active_model: first[:active_model] }
    end

    # Try translating a chunk with the primary model, falling back to alternatives on failure.
    # Each model in the chain gets full retry attempts (configured in AiClient) before
    # moving to the next. Raises if ALL models in the chain fail.
    def translate_chunk_with_fallback(chunk_text, model_chain, context = @context)
      errors_by_model = []

      model_chain.each_with_index do |mod, idx|
        begin
          client = AiClient.new(model: mod, api_key: @api_key)
          result = client.translate(
            chunk_text,
            target_language: @target_language,
            context: context
          )

          log "     Fallback successful: using #{mod}" if idx > 0

          return {
            translations: result[:translations],
            response: result[:response],
            client: client,
            active_model: mod
          }
        rescue AiClient::RetriesExhaustedError, Legendator::ConfigurationError, Legendator::Error => e
          # Retries exhausted, bad config, or a known translation/parse error — cascade to next
          errors_by_model << { model: mod, error: sanitize_error(e) }
          log_fallback(mod, e, model_chain, idx)
        end
        # Note: unexpected errors (NoMethodError, etc.) propagate immediately
      end

      # All models exhausted — use sanitized error summaries
      error_details = errors_by_model.map { |e| "#{e[:model]}: #{e[:error]}" }.join("; ")
      raise Legendator::TranslationError,
        "All models failed. Tried #{model_chain.size} model(s): #{error_details}"
    end

    def log_fallback(mod, error, model_chain, idx)
      return unless idx < model_chain.size - 1
      log "     FALLBACK: #{mod} failed (#{sanitize_error(error)}). Trying #{model_chain[idx + 1]}..."
    end

    # Strip potentially sensitive details (API response bodies, keys) from error messages
    def sanitize_error(error)
      case error
      when AiClient::ApiError
        "HTTP #{error.status_code}"
      when AiClient::RetriesExhaustedError
        msg = error.message
        msg = "HTTP #{error.status_code} (retries exhausted)" if error.status_code
        msg
      else
        # Truncate to avoid leaking full API responses
        msg = error.message.to_s
        msg.length > 120 ? "#{msg[0, 120]}..." : msg
      end
    end

    # Re-translate subtitles that the AI dropped from chunk responses.
    # Tries up to MAX_REPAIR_ATTEMPTS times, sending only the missing IDs.
    def repair_missing(client, original_texts, all_translations)
      total_input = 0
      total_output = 0
      total_cost = 0.0

      MAX_REPAIR_ATTEMPTS.times do |attempt|
        missing_ids = original_texts.keys - all_translations.keys
        break if missing_ids.empty?

        log "     Attempt #{attempt + 1}/#{MAX_REPAIR_ATTEMPTS}: repairing #{missing_ids.size} missing subtitle(s) (IDs: #{missing_ids.sort.join(', ')})"

        # Build a mini-chunk with just the missing subtitles
        missing_texts = missing_ids.sort.each_with_object({}) { |id, h| h[id] = original_texts[id] }
        chunk = FileBreaker::Chunk.new(entries: missing_texts, token_count: 0)
        chunk_text = @file_breaker.format_chunk(chunk)

        result = client.translate(
          chunk_text,
          target_language: @target_language,
          context: @context
        )

        all_translations.merge!(result[:translations])
        total_input += result[:response].input_tokens
        total_output += result[:response].output_tokens
        total_cost += result[:response].cost.to_f

        still_missing = original_texts.keys - all_translations.keys
        if still_missing.empty?
          log "     All missing subtitles repaired"
          break
        end
      end

      remaining = original_texts.keys - all_translations.keys
      if remaining.any?
        log "     WARNING: #{remaining.size} subtitle(s) still missing after #{MAX_REPAIR_ATTEMPTS} repair attempts (IDs: #{remaining.sort.join(', ')})"
      end

      { input_tokens: total_input, output_tokens: total_output, cost: total_cost }
    end

    # Serialised: worker threads log concurrently and a user-supplied logger
    # (often a bare puts) would otherwise interleave mid-line.
    def log(message)
      return unless @logger
      @logger_mutex.synchronize { @logger.call(message) }
    end
  end
end
