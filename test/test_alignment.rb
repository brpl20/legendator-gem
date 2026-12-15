require_relative "test_helper"

# Bug: the model merged two cues (a sentence spanning 1599+1600 in Satantango)
# and renumbered the rest, so every later line showed one cue early. The repair
# step filled only the last hole and the consistency check said "passed".
class TestAlignmentChecker < Minitest::Test
  def source
    @source ||= synthetic_source(60)
  end

  def aligned
    source.transform_values { |t| fake_translate(t) }
  end

  # Cue `at` absorbs the next one; everything after slides one ID up and the
  # last ID comes back empty — exactly what happened at 1599-1662.
  def merged_and_shifted(at)
    out = {}
    source.keys.sort.each do |id|
      if id < at
        out[id] = fake_translate(source[id])
      elsif id == at
        out[id] = fake_translate("#{source[id]} #{source[id + 1]}")
      elsif source.key?(id + 1)
        out[id] = fake_translate(source[id + 1])
      end
    end
    out
  end

  def test_aligned_translation_passes
    checker = Legendator::AlignmentChecker.new(source, aligned)
    assert checker.aligned?, checker.issues.map(&:message).inspect
    assert_nil checker.first_suspect_id
  end

  def test_merge_and_shift_is_detected
    checker = Legendator::AlignmentChecker.new(source, merged_and_shifted(20))

    kinds = checker.issues.map(&:kind)
    assert_includes kinds, :shift
    assert_includes kinds, :tail_missing
  end

  def test_shift_is_detected_even_after_the_hole_was_repaired
    repaired = merged_and_shifted(20)
    repaired[60] = repaired[59] # what the old repair step produced
    checker = Legendator::AlignmentChecker.new(source, repaired)

    shift = checker.issues.find { |i| i.kind == :shift }
    refute_nil shift, "the shift went unnoticed"
    assert_operator shift.ids.first, :<=, 24
    assert_operator shift.ids.last, :>=, 55
  end

  def test_first_suspect_id_goes_back_to_the_batch_start_on_a_tail_hole
    checker = Legendator::AlignmentChecker.new(source, merged_and_shifted(40))
    assert_equal 1, checker.first_suspect_id
  end

  def test_adjacent_duplicate_with_different_sources_is_flagged
    t = aligned
    t[31] = t[30]
    issue = Legendator::AlignmentChecker.new(source, t).issues.find { |i| i.kind == :duplicate }

    refute_nil issue
    assert_equal [30, 31], issue.ids
  end

  def test_short_repeated_answers_are_not_flagged
    src = { 1 => "Yes.", 2 => "Yeah." }
    t = { 1 => "Sim.", 2 => "Sim." }
    assert Legendator::AlignmentChecker.new(src, t).aligned?
  end

  # The "real" pt-BR fixture was itself produced by the old pipeline and is
  # shifted from cue 160 ("You know, like, um..." got merged with 161).
  def test_finds_the_shift_hidden_in_the_real_serie_fixture
    src = Legendator::SrtParser.new(fixture("serie-example.srt")).extract_texts
    trn = Legendator::SrtParser.new(fixture("serie-example-pt-BR.srt")).extract_texts
    shift = Legendator::AlignmentChecker.new(src, trn).issues.find { |i| i.kind == :shift }

    refute_nil shift
    assert_includes (shift.ids.first..shift.ids.last), 161
  end
end

class TestConsistencyCheckerAlignment < Minitest::Test
  def test_run_fails_loudly_on_a_shifted_translation
    source = synthetic_source(60)
    shifted = source.keys.sort.to_h do |id|
      next [id, fake_translate(source[id])] if id < 20

      [id, fake_translate(source[id + 1] || source[id])]
    end

    result = Legendator::ConsistencyChecker.new(
      original_srt: build_srt(source), translated_srt: build_srt(shifted), target_language: "pt-BR"
    ).run

    refute result.pass?, "a shifted file must not pass"
    assert(result.errors.any? { |e| e.include?("misalignment") }, result.errors.inspect)
  end

  def test_run_flags_the_real_serie_fixture
    result = Legendator::ConsistencyChecker.new(
      original_srt: fixture("serie-example.srt"),
      translated_srt: fixture("serie-example-pt-BR.srt"),
      target_language: "pt-BR"
    ).run

    refute result.pass?
  end
end

class TestPipelineRealignment < Minitest::Test
  def setup
    Legendator.reset_configuration!
    Legendator.configure { |c| c.api_key = "sk-or-test" }
    @source = synthetic_source(60)
  end

  def teardown
    Legendator.reset_configuration!
  end

  # Parse "ID|text" lines from the user prompt the way the model would see them.
  def batch_from(prompt)
    prompt.lines.filter_map do |line|
      id, text = line.chomp.split("|", 2)
      [id.to_i, text] if text && id =~ /\A\d+\z/
    end.to_h
  end

  # Translation calls get JSON keyed by ID; batches bigger than merge_above
  # come back merged (at their 10th cue, or 2nd if smaller) and shifted from
  # there on. Verification calls pass.
  def fake_model(merge_above:, calls:)
    lambda do |system_prompt:, user_prompt:, **|
      next fake_chat_response('{"1": true}') unless system_prompt.include?("subtitle translator")

      batch = batch_from(user_prompt)
      calls << batch.size
      ids = batch.keys.sort
      at = [9, 1].find { |i| i < ids.size - 1 }
      out = {}
      ids.each_with_index do |id, k|
        out[id] = if batch.size > merge_above && at && k >= at
                    nxt = ids[k + 1]
                    next unless nxt
                    k == at ? fake_translate("#{batch[id]} #{batch[nxt]}") : fake_translate(batch[nxt])
                  else
                    fake_translate(batch[id])
                  end
      end
      fake_chat_response(JSON.generate("translations" => out.compact.transform_keys(&:to_s)))
    end
  end

  def run_pipeline(merge_above:)
    calls = []
    lines = []
    result = nil
    with_fake_chat(fake_model(merge_above: merge_above, calls: calls)) do
      result = Legendator::Pipeline.new(
        model: "m", glossary: nil, max_tokens_per_chunk: 100_000, logger: ->(m) { lines << m }
      ).run(build_srt(@source))
    end
    [result, calls, lines]
  end

  def test_shifted_batch_is_retranslated_in_smaller_batches
    result, calls, lines = run_pipeline(merge_above: 30)

    assert_equal 60, calls.first
    assert(calls.drop(1).all? { |n| n <= 30 }, "expected smaller batches, got #{calls}")
    assert(lines.any? { |l| l.include?("Retranslating") }, lines.join("\n"))

    texts = Legendator::SrtParser.new(result.srt_content).extract_texts
    @source.each { |id, src| assert_equal fake_translate(src), texts[id], "cue #{id} is off" }
    assert result.consistency.pass?, result.consistency.errors.inspect
  end

  def test_checker_fails_loudly_when_the_shift_cannot_be_fixed
    result, _calls, lines = run_pipeline(merge_above: 0) # every batch drifts

    refute result.consistency.pass?, "the old pipeline reported 'passed' here"
    assert(lines.any? { |l| l.include?("CONSISTENCY CHECK FAILED") }, lines.join("\n"))
  end
end
