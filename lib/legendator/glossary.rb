require "json"

module Legendator
  # Reads the whole subtitle file once, cheaply, and decides the translation
  # choices that must hold across the entire film — before any chunk is
  # translated.
  #
  # Why this exists: chunks are translated independently, so each one decides
  # style on its own. Measured on a real run of Gone with the Wind, the same
  # source line "Miss Scarlett!" came back three different ways — "Miss
  # Scarlett!" in chunk 1, "Senhorita Scarlett!" in chunk 2, "Srta. Scarlett!"
  # in chunk 3. Proper nouns survived fine on their own; what drifted were the
  # judgement calls: honorifics, ranks, register, recurring interjections.
  #
  # This pass is input-heavy and output-light — it sends the film and gets back
  # a short glossary — so it costs a fraction of the translation it guards.
  class Glossary
    # Cap the text we send. Beyond this the glossary gains nothing and the pass
    # stops being cheap; a sample spread across the film covers late arrivals.
    MAX_SAMPLE_TOKENS = 60_000

    # error: nil on success, else a short "Class: message" explaining why the
    # glossary is empty — the pipeline surfaces it instead of failing silently.
    Result = Struct.new(:title, :summary, :terms, :input_tokens, :output_tokens, :cost, :error,
                        keyword_init: true) do
      def failed?
        !error.nil?
      end

      def empty?
        terms.nil? || terms.empty?
      end

      # The block appended to every chunk's system prompt.
      def to_prompt
        return nil if empty?

        lines = terms.map do |t|
          note = t["note"].to_s.strip
          "- \"#{t['source']}\" -> \"#{t['target']}\"#{note.empty? ? '' : " (#{note})"}"
        end

        <<~PROMPT.strip
          This is a chunk of a larger subtitle file. These decisions were made for
          the whole file and MUST be applied identically here — do not re-decide them:

          #{lines.join("\n")}

          Work: #{title}
          #{summary}
        PROMPT
      end
    end

    def initialize(texts, target_language:, model: nil, api_key: nil, context: nil, token_counter: nil)
      @texts = texts.transform_values { |t| Legendator.to_utf8(t) }
      @target_language = target_language
      @model = model || Config.model
      @api_key = api_key
      @context = Legendator.to_utf8(context)
      @token_counter = token_counter || TokenCounter.new(model: @model)
    end

    # Never raises: a failed glossary must degrade to "translate without one",
    # not kill a job the customer already paid for. The reason is kept in
    # Result#error so the caller can warn loudly instead of failing silently.
    def build
      response = client.chat(
        system_prompt: system_prompt,
        user_prompt: user_prompt,
        temperature: 0
      )

      parsed = parse(response.content)
      raise ParseError, "glossary response was not valid JSON" if parsed.empty?

      Result.new(
        title: parsed["title"].to_s,
        summary: parsed["summary"].to_s,
        terms: Array(parsed["terms"]).select { |t| t.is_a?(Hash) && t["source"] && t["target"] },
        input_tokens: response.input_tokens,
        output_tokens: response.output_tokens,
        cost: response.cost
      )
    rescue StandardError => e
      Result.new(title: "", summary: "", terms: [], input_tokens: 0, output_tokens: 0, cost: 0.0,
                 error: describe(e))
    end

    private

    # Short and key-free: API errors only carry the status code.
    def describe(error)
      msg = error.message.to_s
      msg = "#{msg[0, 120]}..." if msg.length > 120
      "#{error.class}: #{msg}"
    end

    def client
      @client ||= AiClient.new(model: @model, api_key: @api_key)
    end

    # Take entries evenly across the file rather than the first N, so a
    # character introduced in the third act still shows up.
    def sample_text
      ids = @texts.keys.sort
      full = ids.map { |id| @texts[id] }.join("\n")
      return full if @token_counter.count(full) <= MAX_SAMPLE_TOKENS

      keep = [(ids.size * MAX_SAMPLE_TOKENS.to_f / @token_counter.count(full)).floor, 1].max
      step = (ids.size.to_f / keep).ceil
      ids.each_slice(step).map { |slice| @texts[slice.first] }.join("\n")
    end

    def system_prompt
      <<~PROMPT
        You analyse a film or series subtitle file and decide, once, the
        translation choices that must stay consistent across the whole file when
        it is later translated to #{@target_language} in independent chunks.

        Focus on what independent translators get WRONG when they cannot see the
        rest of the file. Proper nouns usually take care of themselves; the
        things that drift are:
        - honorifics and forms of address (Miss, Mrs, Sir, Madam)
        - military or professional ranks and titles (Captain, Doctor, Major)
        - nicknames and diminutives
        - recurring interjections and catchphrases
        - the register between characters (formal vs informal address)
        - invented or setting-specific terms

        Return ONLY valid JSON:
        {
          "title": "the work's name if you can identify it, else a short description",
          "summary": "one or two sentences: genre, setting, tone",
          "terms": [
            {"source": "Miss", "target": "Srta.", "note": "honorific, keep abbreviated"}
          ]
        }

        Give at most 25 terms — only ones that genuinely recur. Targets must be in
        #{@target_language}. If a term should stay untranslated, set target to the
        original and say so in the note.
      PROMPT
    end

    def user_prompt
      parts = []
      parts << "User-supplied context (authoritative, overrides your own judgement): #{@context}" if @context && !@context.strip.empty?
      parts << "Subtitle lines:\n\n#{sample_text}"
      parts.join("\n\n")
    end

    def parse(content)
      JSON.parse(content)
    rescue JSON::ParserError
      content =~ /```(?:json)?\s*(\{.*?\})\s*```/m ? (JSON.parse($1) rescue {}) : {}
    end
  end
end
