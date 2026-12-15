require_relative "test_helper"

# Bug: two-line cues came back as one line of up to ~103 characters because
# the parser flattens each cue before translation and nothing re-wrapped it.
class TestLineWrapper < Minitest::Test
  W = Legendator::LineWrapper

  def lines(text)
    W.wrap(text).split("\n")
  end

  def visible(line)
    line.gsub(/<[^>]+>/, "")
  end

  def test_short_line_stays_on_one_line
    assert_equal "Cuidado ao se sentar aí,", W.wrap("Cuidado ao se sentar aí,")
  end

  def test_long_line_is_split_into_two_balanced_lines
    text = "Pois foram escolhidos para ajudar numa questão em que lealdade, devoção e prudência são necessárias."
    out = lines(text)

    assert_equal 2, out.size
    assert(out.all? { |l| l.length <= 55 }, out.inspect)
    assert_equal text, out.join(" ")
  end

  def test_line_that_fits_42_is_kept_and_over_42_is_wrapped
    assert_equal 1, lines("a" * 20 + " " + "b" * 21).size
    assert_equal 2, lines("a" * 21 + " " + "b" * 21).size
  end

  def test_lines_respect_the_42_char_limit_when_possible
    text = "Que possamos voltar com segurança e começar a trabalhar como planejado."
    assert(lines(text).all? { |l| visible(l).length <= 42 }, lines(text).inspect)
  end

  def test_never_more_than_two_lines
    text = (["palavra"] * 40).join(" ")
    assert_equal 2, lines(text).size
  end

  def test_two_speaker_dialogue_goes_one_speaker_per_line
    assert_equal ["- Sim.", "- Não, espere!"], lines("- Sim. - Não, espere!")
  end

  def test_hyphenated_words_are_not_speaker_dashes
    assert_equal ["Bem-vindo, guarda-chuva."], lines("Bem-vindo, guarda-chuva.")
  end

  def test_br_placeholder_becomes_a_line_break
    assert_equal ["Primeira linha", "segunda linha"], lines("Primeira linha<br>segunda linha")
  end

  def test_two_lines_already_within_limits_are_kept
    assert_equal ["Olhe, não tenho tempo", "nem disposição para isso."],
                 lines("Olhe, não tenho tempo\nnem disposição para isso.")
  end

  def test_italics_are_closed_and_reopened_on_each_line
    out = lines("<i>Numa manhã de outubro, antes que as primeiras gotas das longas chuvas caíssem</i>")

    assert_equal 2, out.size
    out.each do |l|
      assert l.start_with?("<i>"), l
      assert l.end_with?("</i>"), l
    end
    assert(out.all? { |l| visible(l).length <= 42 }, out.inspect)
  end

  def test_italic_dialogue_keeps_tags_balanced
    out = lines("<i>- Quem é? - Sou eu.</i>")

    assert_equal ["<i>- Quem é?</i>", "<i>- Sou eu.</i>"], out
  end

  def test_reconstructor_wraps_long_translations
    srt = Legendator::SrtReconstructor.new(
      { 1 => "que possamos voltar com segurança e começar a trabalhar como planejado." },
      { 1 => "00:00:01,000 --> 00:00:04,000" },
      { 1 => "that we can safely come back here and start working as planned." }
    ).build

    text_lines = srt.split("\n").drop(2)
    assert_equal 2, text_lines.size
    assert(text_lines.all? { |l| l.length <= 42 }, text_lines.inspect)
  end
end
