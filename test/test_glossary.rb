require_relative "test_helper"

class TestGlossary < Minitest::Test
  def setup
    Legendator.reset_configuration!
    Legendator.configure { |c| c.api_key = "sk-or-test" }
  end

  def teardown
    Legendator.reset_configuration!
  end

  def result(terms:, title: "E o Vento Levou", summary: "Drama historico.")
    Legendator::Glossary::Result.new(
      title: title, summary: summary, terms: terms,
      input_tokens: 100, output_tokens: 50, cost: 0.001
    )
  end

  # ─── Result#to_prompt ───────────────────────────────

  def test_empty_when_no_terms
    assert result(terms: []).empty?
    assert result(terms: nil).empty?
    assert_nil result(terms: []).to_prompt
  end

  def test_prompt_lists_each_decision
    prompt = result(terms: [
      { "source" => "Miss", "target" => "Srta.", "note" => "honorific" },
      { "source" => "Captain", "target" => "Capitao" }
    ]).to_prompt

    assert_includes prompt, '"Miss" -> "Srta." (honorific)'
    assert_includes prompt, '"Captain" -> "Capitao"'
    refute_includes prompt, "Captain\" -> \"Capitao\" ()"
  end

  def test_prompt_states_the_decisions_are_binding
    prompt = result(terms: [{ "source" => "Miss", "target" => "Srta." }]).to_prompt

    assert_match(/MUST be applied identically/, prompt)
    assert_includes prompt, "E o Vento Levou"
  end

  # ─── build: failure must degrade, never raise ───────

  def test_build_returns_empty_result_when_the_call_fails
    glossary = Legendator::Glossary.new(
      { 1 => "Hello" }, target_language: "pt-BR", model: "m", api_key: "k"
    )
    glossary.define_singleton_method(:client) { raise Legendator::TranslationError, "down" }

    out = glossary.build

    assert out.empty?, "a failed glossary must not abort a paid job"
    assert_equal 0, out.input_tokens
  end

  def test_build_survives_unparseable_json
    glossary = Legendator::Glossary.new(
      { 1 => "Hello" }, target_language: "pt-BR", model: "m", api_key: "k"
    )
    fake = Object.new
    fake.define_singleton_method(:chat) do |**|
      Legendator::AiClient::Response.new(
        content: "desculpa, nao consegui", input_tokens: 10, output_tokens: 5,
        model: "m", raw: {}, cost: 0.0
      )
    end
    glossary.define_singleton_method(:client) { fake }

    assert glossary.build.empty?
  end

  def test_build_parses_a_well_formed_response
    payload = {
      "title" => "Rocky",
      "summary" => "Drama de boxe.",
      "terms" => [
        { "source" => "Champ", "target" => "Campeao", "note" => "apelido" },
        { "source" => "bad",  "note" => "sem target, deve ser descartado" }
      ]
    }
    glossary = Legendator::Glossary.new(
      { 1 => "Yo Adrian" }, target_language: "pt-BR", model: "m", api_key: "k"
    )
    fake = Object.new
    fake.define_singleton_method(:chat) do |**|
      Legendator::AiClient::Response.new(
        content: JSON.generate(payload), input_tokens: 900, output_tokens: 120,
        model: "m", raw: {}, cost: 0.002
      )
    end
    glossary.define_singleton_method(:client) { fake }

    out = glossary.build

    assert_equal "Rocky", out.title
    assert_equal 1, out.terms.size, "entries without a target must be dropped"
    assert_equal "Campeao", out.terms.first["target"]
    assert_equal 900, out.input_tokens
    assert_in_delta 0.002, out.cost
  end

  # ─── sampling ───────────────────────────────────────

  def test_small_file_is_sent_whole
    texts = (1..50).to_h { |i| [i, "line #{i}"] }
    glossary = Legendator::Glossary.new(texts, target_language: "pt-BR", model: "m", api_key: "k")

    sample = glossary.send(:sample_text)

    assert_includes sample, "line 1"
    assert_includes sample, "line 50"
  end

  # A character introduced late must still be visible to the glossary, which is
  # why the sample is spread across the file instead of taking the first N.
  def test_large_file_is_sampled_across_its_whole_length
    texts = (1..40_000).to_h { |i| [i, "uma linha de dialogo razoavelmente longa numero #{i}"] }
    glossary = Legendator::Glossary.new(texts, target_language: "pt-BR", model: "m", api_key: "k")

    sample = glossary.send(:sample_text)
    counter = Legendator::TokenCounter.new(model: "openai/gpt-5.6-luna")

    assert_operator counter.count(sample), :<=, Legendator::Glossary::MAX_SAMPLE_TOKENS
    assert_match(/numero 1$/, sample.lines.first.chomp, "should start at the opening")
    last_third = sample[(sample.length * 2 / 3)..]
    assert_match(/numero 3\d{4}/, last_third, "should reach the final act")
  end

  # ─── user context wins ──────────────────────────────

  def test_user_context_is_marked_authoritative
    glossary = Legendator::Glossary.new(
      { 1 => "Hello" }, target_language: "pt-BR", model: "m", api_key: "k",
      context: "Traduzir Snow como Neve"
    )

    prompt = glossary.send(:user_prompt)

    assert_includes prompt, "Traduzir Snow como Neve"
    assert_match(/authoritative/i, prompt)
  end

  def test_no_context_line_when_user_gave_none
    glossary = Legendator::Glossary.new(
      { 1 => "Hello" }, target_language: "pt-BR", model: "m", api_key: "k", context: "  "
    )

    refute_match(/authoritative/i, glossary.send(:user_prompt))
  end
end
