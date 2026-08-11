require_relative "test_helper"

class TestConfiguration < Minitest::Test
  def setup
    Legendator.reset_configuration!
  end

  def teardown
    Legendator.reset_configuration!
  end

  # ─── Defaults ───────────────────────────────────────

  def test_default_model
    assert_kind_of String, Legendator.configuration.model
    refute_empty Legendator.configuration.model
  end

  def test_default_target_language
    assert_kind_of String, Legendator.configuration.target_language
    refute_empty Legendator.configuration.target_language
  end

  def test_default_max_tokens_per_chunk
    assert_kind_of Integer, Legendator.configuration.max_tokens_per_chunk
    assert Legendator.configuration.max_tokens_per_chunk > 0
  end

  def test_default_temperature
    assert_kind_of Float, Legendator.configuration.temperature
  end

  def test_default_api_key_is_nil
    assert_nil Legendator.configuration.api_key
  end

  # ─── Configure Block ────────────────────────────────

  def test_configure_block
    Legendator.configure do |config|
      config.model = "custom-model"
      config.target_language = "es"
    end

    assert_equal "custom-model", Legendator.configuration.model
    assert_equal "es", Legendator.configuration.target_language
  end

  def test_configure_api_key
    Legendator.configure do |config|
      config.api_key = "sk-test-key"
    end

    assert_equal "sk-test-key", Legendator.configuration.api_key
  end

  # ─── Reset ──────────────────────────────────────────

  def test_reset_configuration
    Legendator.configure do |config|
      config.model = "totally-custom"
    end

    assert_equal "totally-custom", Legendator.configuration.model

    Legendator.reset_configuration!

    refute_equal "totally-custom", Legendator.configuration.model
  end

  # ─── resolved_api_key ───────────────────────────────

  def test_resolved_api_key_uses_configured_key
    Legendator.configure { |config| config.api_key = "sk-or-configured" }

    assert_equal "sk-or-configured", Legendator.configuration.resolved_api_key
  end

  def test_resolved_api_key_falls_back_to_env
    Legendator.reset_configuration!

    with_env("OPENROUTER_API_KEY" => "sk-or-from-env") do
      assert_equal "sk-or-from-env", Legendator.configuration.resolved_api_key
    end
  end

  def test_resolved_api_key_is_nil_when_nothing_is_set
    Legendator.reset_configuration!

    without_env("OPENROUTER_API_KEY") do
      assert_nil Legendator.configuration.resolved_api_key
    end
  end

  def test_resolved_api_key_treats_empty_string_as_missing
    Legendator.configure { |config| config.api_key = "" }

    without_env("OPENROUTER_API_KEY") do
      assert_nil Legendator.configuration.resolved_api_key
    end
  end

  # ─── fallback_models ────────────────────────────────

  def test_fallback_models_defaults_to_empty
    assert_equal [], Legendator.configuration.fallback_models
  end

  def test_fallback_models_accepts_list_of_slugs
    Legendator.configure do |config|
      config.fallback_models = ["deepseek/deepseek-v4-flash-0731", "openai/gpt-5-nano"]
    end

    assert_equal ["deepseek/deepseek-v4-flash-0731", "openai/gpt-5-nano"],
                 Legendator.configuration.fallback_models
  end

  def test_fallback_models_rejects_non_array
    assert_raises(Legendator::ConfigurationError) do
      Legendator.configure { |config| config.fallback_models = "openai/gpt-5-nano" }
    end
  end

  def test_fallback_models_rejects_blank_entries
    assert_raises(Legendator::ConfigurationError) do
      Legendator.configure { |config| config.fallback_models = ["openai/gpt-5-nano", "  "] }
    end
  end

  # ─── Config Module Delegation ───────────────────────

  def test_config_module_delegates_to_configuration
    Legendator.configure { |config| config.model = "delegated-model" }

    assert_equal "delegated-model", Legendator::Config.model
  end

  # ─── Error Classes ──────────────────────────────────

  def test_error_hierarchy
    assert Legendator::Error < StandardError
    assert Legendator::ConfigurationError < Legendator::Error
    assert Legendator::TranslationError < Legendator::Error
    assert Legendator::ParseError < Legendator::Error
  end

  # ─── Version ────────────────────────────────────────

  def test_version_is_set
    refute_nil Legendator::VERSION
    assert_match(/\A\d+\.\d+\.\d+/, Legendator::VERSION)
  end
end
