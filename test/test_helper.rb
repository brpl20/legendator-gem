$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "minitest/reporters"
Minitest::Reporters.use!(Minitest::Reporters::SpecReporter.new)

require "legendator"

FIXTURES_PATH = File.expand_path("fixtures", __dir__)

def fixture(name)
  File.read(File.join(FIXTURES_PATH, name), encoding: "UTF-8")
end

# Run a block with the given ENV vars unset, restoring them afterwards.
def without_env(*names)
  saved = names.to_h { |n| [n, ENV[n]] }
  names.each { |n| ENV.delete(n) }
  yield
ensure
  saved.each { |n, v| v.nil? ? ENV.delete(n) : ENV[n] = v }
end

# Run a block with the given ENV vars set, restoring them afterwards.
def with_env(vars)
  saved = vars.keys.to_h { |n| [n, ENV[n]] }
  vars.each { |n, v| ENV[n] = v }
  yield
ensure
  saved.each { |n, v| v.nil? ? ENV.delete(n) : ENV[n] = v }
end

# Build an SRT string from { id => text }, one second per cue.
def build_srt(texts)
  texts.keys.sort.map do |id|
    start = format("00:%02d:%02d,000", id / 60, id % 60)
    stop = format("00:%02d:%02d,900", id / 60, id % 60)
    "#{id}\n#{start} --> #{stop}\n#{texts[id]}"
  end.join("\n\n") + "\n"
end

# Deterministic dialogue lines of uneven length, so translation lengths carry
# a signal the alignment checker can follow.
WORDS = %w[the old man walked slowly toward the empty mill while rain kept falling on the road].freeze
def synthetic_source(count)
  (1..count).to_h do |id|
    n = [2, 9, 4, 12, 3, 7, 14, 5, 2, 10, 6, 13][id % 12]
    [id, Array.new(n) { |k| WORDS[(id + k) % WORDS.size] }.join(" ").capitalize + "."]
  end
end

# A "translation" that keeps the source length: easy to check by eye.
def fake_translate(text)
  "pt #{text}"
end

# Temporarily replace AiClient#chat for every instance (no network).
def with_fake_chat(handler)
  klass = Legendator::AiClient
  klass.send(:alias_method, :__real_chat, :chat)
  klass.send(:define_method, :chat) { |**kw| handler.call(**kw) }
  yield
ensure
  klass.send(:alias_method, :chat, :__real_chat)
  klass.send(:remove_method, :__real_chat)
end

def fake_chat_response(content)
  Legendator::AiClient::Response.new(
    content: content, input_tokens: 10, output_tokens: 10, model: "m", raw: {}, cost: 0.0001
  )
end
