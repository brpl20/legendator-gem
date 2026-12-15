module Legendator
  # Lays a translated cue out on screen: at most MAX_LINES lines of about
  # MAX_CHARS visible characters each.
  #
  # Why this exists: the parser flattens every cue to one line before it goes
  # to the model, so two-line cues came back as a single line of up to ~100
  # characters. Lines that already fit are kept as the model returned them;
  # anything else is re-wrapped into balanced lines, splitting two-speaker
  # dialogue at the second dash and keeping <i> tags balanced on every line.
  module LineWrapper
    MAX_CHARS = 42
    MAX_LINES = 2

    # A speaker dash: "- Oi." / "-Oi." at the start or after a space, never
    # the hyphen inside a word ("bem-vindo").
    SPEAKER_DASH = /(?:\A|(?<=\s))(?:<i>)?-(?=\s|\p{L}|\p{N}|["'¿¡])/i

    module_function

    def wrap(text, max_chars: MAX_CHARS, max_lines: MAX_LINES)
      lines = text.to_s.gsub(/<br\s*\/?>/i, "\n").split("\n").map(&:strip).reject(&:empty?)
      return "" if lines.empty?

      flat = lines.join(" ")
      dialogue = split_dialogue(flat)

      fits = lines.size <= max_lines && lines.all? { |l| visible_length(l) <= max_chars }
      return lines.join("\n") if fits && !(lines.size == 1 && dialogue)

      out = dialogue || (visible_length(flat) <= max_chars ? [flat] : balanced_split(flat))
      balance_italics(out).join("\n")
    end

    def visible_length(line)
      line.gsub(/<[^>]+>/, "").length
    end

    # Exactly two speakers, the first one opening the cue => one per line.
    def split_dialogue(flat)
      starts = []
      flat.scan(SPEAKER_DASH) { starts << Regexp.last_match.begin(0) }
      return nil unless starts.size == 2 && flat[0, starts.first].gsub(/<[^>]+>/, "").strip.empty?

      [flat[0...starts[1]].strip, flat[starts[1]..].strip]
    end

    # Break at the space that makes the longer line as short as possible,
    # favouring a break after punctuation when both lines still fit.
    def balanced_split(flat, max_chars: MAX_CHARS)
      words = flat.split(" ")
      return [flat] if words.size < 2

      best = (1...words.size).min_by do |k|
        left = words[0, k].join(" ")
        right = words[k..].join(" ")
        longest = [visible_length(left), visible_length(right)].max
        bonus = longest <= max_chars && left.gsub(/<[^>]+>/, "") =~ /[,.;:!?…]\z/ ? 4 : 0
        [longest - bonus, k]
      end

      [words[0, best].join(" "), words[best..].join(" ")]
    end

    # "<i>a b</i>" split in two must read "<i>a</i>" / "<i>b</i>", not leave
    # the first line open and the second one closing a tag it never opened.
    def balance_italics(lines)
      open = false
      lines.map do |line|
        line = "<i>#{line}" if open && line !~ /\A<i>/i
        tags = line.scan(%r{</?i>}i)
        open = !tags.empty? && tags.last.downcase == "<i>"
        open ? "#{line}</i>" : line
      end
    end
  end
end
