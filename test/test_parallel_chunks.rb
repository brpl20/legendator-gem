require_relative "test_helper"

# Offline: the pool is exercised with a stubbed translate_chunk_with_fallback,
# so ordering, concurrency and error propagation are tested without the network.
class TestParallelChunks < Minitest::Test
  Chunk = Legendator::FileBreaker::Chunk

  def setup
    Legendator.reset_configuration!
    Legendator.configure { |c| c.api_key = "sk-or-test" }
  end

  def teardown
    Legendator.reset_configuration!
  end

  def chunks(n)
    (1..n).map { |i| Chunk.new(entries: { i => "line #{i}" }, token_count: 10) }
  end

  def fake_response(tokens: 1)
    Legendator::AiClient::Response.new(
      content: "", input_tokens: tokens, output_tokens: tokens,
      model: "m", raw: {}, cost: 0.001
    )
  end

  # Records call order and peak concurrency, then returns a result tagged with
  # the chunk's own id so we can prove the merge kept chunk order.
  def pipeline_with_recorder(concurrency:, delay: 0.02, fail_on: nil)
    pipeline = Legendator::Pipeline.new(concurrency: concurrency, glossary: nil)
    state = { active: 0, peak: 0, order: [], mutex: Mutex.new }
    response = fake_response   # captured: self inside the block is the pipeline

    pipeline.define_singleton_method(:translate_chunk_with_fallback) do |chunk_text, _chain, _ctx = nil|
      id = chunk_text[/\A(\d+)\|/, 1].to_i
      state[:mutex].synchronize do
        state[:active] += 1
        state[:peak] = [state[:peak], state[:active]].max
        state[:order] << id
      end
      sleep(delay)
      state[:mutex].synchronize { state[:active] -= 1 }

      raise Legendator::TranslationError, "boom on #{id}" if fail_on == id

      { translations: { id => "traduzido #{id}" },
        response: response, client: :client, active_model: "m" }
    end

    [pipeline, state]
  end

  def test_results_come_back_in_chunk_order_regardless_of_finish_order
    pipeline, = pipeline_with_recorder(concurrency: 4)
    # Later chunks finish first: the pool must still return them in order.
    results = pipeline.send(:translate_chunks, chunks(8), ["m"], nil)

    assert_equal 8, results.size
    ids = results.map { |r| r[:translations].keys.first }
    assert_equal (1..8).to_a, ids
  end

  def test_runs_chunks_concurrently_up_to_the_cap
    pipeline, state = pipeline_with_recorder(concurrency: 4)
    pipeline.send(:translate_chunks, chunks(8), ["m"], nil)

    assert_operator state[:peak], :>, 1, "expected chunks to overlap"
    assert_operator state[:peak], :<=, 4, "concurrency cap was exceeded"
  end

  def test_never_exceeds_cap_of_one
    pipeline, state = pipeline_with_recorder(concurrency: 1)
    pipeline.send(:translate_chunks, chunks(5), ["m"], nil)

    assert_equal 1, state[:peak]
  end

  def test_does_not_spawn_more_workers_than_chunks
    pipeline, state = pipeline_with_recorder(concurrency: 8)
    pipeline.send(:translate_chunks, chunks(2), ["m"], nil)

    assert_operator state[:peak], :<=, 2
  end

  def test_a_failing_chunk_propagates_instead_of_returning_a_hole
    pipeline, = pipeline_with_recorder(concurrency: 4, fail_on: 3)

    error = assert_raises(Legendator::TranslationError) do
      pipeline.send(:translate_chunks, chunks(8), ["m"], nil)
    end
    assert_match(/boom on 3/, error.message)
  end

  def test_empty_chunk_list_is_a_no_op
    pipeline, = pipeline_with_recorder(concurrency: 4)
    assert_equal [], pipeline.send(:translate_chunks, [], ["m"], nil)
  end

  def test_logger_is_not_interleaved_across_threads
    lines = []
    unsafe_logger = ->(msg) { lines << msg }
    pipeline = Legendator::Pipeline.new(concurrency: 4, glossary: nil, logger: unsafe_logger)
    pipeline.define_singleton_method(:translate_chunk_with_fallback) do |chunk_text, _chain, _ctx = nil|
      id = chunk_text[/\A(\d+)\|/, 1].to_i
      { translations: { id => "x" },
        response: Legendator::AiClient::Response.new(
          content: "", input_tokens: 1, output_tokens: 1, model: "m", raw: {}, cost: 0.0
        ),
        client: :c, active_model: "m" }
    end

    pipeline.send(:translate_chunks, chunks(20), ["m"], nil)

    assert_equal 20, lines.size, "a log line was lost to a data race"
    assert(lines.all? { |l| l.include?("Chunk") })
  end
end
