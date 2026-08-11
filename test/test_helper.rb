$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "minitest/reporters"
Minitest::Reporters.use!(Minitest::Reporters::SpecReporter.new)

require "legendator"

FIXTURES_PATH = File.expand_path("fixtures", __dir__)

def fixture(name)
  File.read(File.join(FIXTURES_PATH, name))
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
