require_relative "test_helper"

# Bug: without a UTF-8 locale an accented --context arrived as BINARY, the
# glossary prompt raised Encoding::CompatibilityError, and a bare rescue turned
# that into "No glossary produced" — the run went on without it, silently.
class TestEncoding < Minitest::Test
  def setup
    Legendator.reset_configuration!
    Legendator.configure { |c| c.api_key = "sk-or-test" }
  end

  def teardown
    Legendator.reset_configuration!
  end

  # What ARGV looks like under LANG unset: right bytes, wrong label.
  def binary(str)
    str.dup.force_encoding(Encoding::BINARY)
  end

  def test_to_utf8_relabels_valid_utf8_bytes
    out = Legendator.to_utf8(binary("Sátántangó, de Béla Tarr"))

    assert_equal Encoding::UTF_8, out.encoding
    assert_equal "Sátántangó, de Béla Tarr", out
  end

  def test_to_utf8_converts_latin1_bytes
    out = Legendator.to_utf8("Bela Tarr: Sátántangó".encode("ISO-8859-1"))

    assert out.valid_encoding?
    assert_equal "Bela Tarr: Sátántangó", out
  end

  def test_to_utf8_keeps_nil
    assert_nil Legendator.to_utf8(nil)
  end

  def test_glossary_builds_with_a_binary_accented_context
    prompts = []
    handler = lambda do |user_prompt:, **|
      prompts << user_prompt
      fake_chat_response('{"title":"Sátántangó","summary":"Drama.","terms":[{"source":"Sir","target":"Senhor"}]}')
    end

    out = nil
    with_fake_chat(handler) do
      out = Legendator::Glossary.new(
        { 1 => "Irimiás está vivo.", 2 => "Ninguém acredita." },
        target_language: "pt-BR", model: "m", context: binary("Filme de Béla Tarr, Sátántangó")
      ).build
    end

    refute out.failed?, "glossary failed: #{out.error}"
    assert_equal 1, out.terms.size
    assert_includes prompts.first, "Sátántangó"
  end

  def test_failed_glossary_carries_the_reason
    with_fake_chat(->(**) { raise Legendator::TranslationError, "boom" }) do
      out = Legendator::Glossary.new({ 1 => "Hi" }, target_language: "pt-BR", model: "m").build

      assert out.empty?
      assert out.failed?
      assert_match(/TranslationError: boom/, out.error)
    end
  end

  def test_pipeline_warns_visibly_when_the_glossary_fails
    lines = []
    handler = lambda do |system_prompt:, user_prompt:, **|
      raise Legendator::TranslationError, "glossary down" if system_prompt.include?("You analyse")
      next fake_chat_response('{"1": true}') unless system_prompt.include?("subtitle translator")

      ids = user_prompt.scan(/^(\d+)\|/).flatten
      fake_chat_response(JSON.generate("translations" => ids.to_h { |id| [id, "Olá #{id}"] }))
    end

    result = nil
    with_fake_chat(handler) do
      result = Legendator::Pipeline.new(model: "m", logger: ->(m) { lines << m })
                                   .run(build_srt(1 => "Hello.", 2 => "Bye."))
    end

    assert(lines.any? { |l| l.include?("WARNING: glossary step failed") }, lines.join("\n"))
    assert result.glossary.failed?
  end

  def test_pipeline_accepts_a_binary_context
    seen = []
    handler = lambda do |system_prompt:, user_prompt:, **|
      seen << system_prompt
      next fake_chat_response('{"title":"x","summary":"y","terms":[{"source":"a","target":"á"}]}') if system_prompt.include?("You analyse")
      next fake_chat_response('{"1": true}') unless system_prompt.include?("subtitle translator")

      ids = user_prompt.scan(/^(\d+)\|/).flatten
      fake_chat_response(JSON.generate("translations" => ids.to_h { |id| [id, "Olá #{id}"] }))
    end

    with_fake_chat(handler) do
      Legendator::Pipeline.new(model: "m", context: binary("Béla Tarr"), logger: ->(_) {})
                          .run(build_srt(1 => "Hello.", 2 => "Bye."))
    end

    translation_prompt = seen.find { |p| p.include?("subtitle translator") }
    assert_includes translation_prompt, "Béla Tarr"
    assert_equal Encoding::UTF_8, translation_prompt.encoding
  end

  # The CLI must not depend on the caller's locale.
  def test_cli_forces_utf8_on_argv
    cli = File.expand_path("../bin/legendator", __dir__)
    src = File.read(cli)

    assert_includes src, "Encoding.default_external = Encoding::UTF_8"
    assert_includes src, "ARGV.map! { |arg| Legendator.to_utf8(arg) }"
  end
end
