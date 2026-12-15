module Legendator
  # Detects translations that no longer sit on their own cue.
  #
  # Why this exists: when a sentence spans two cues, the model sometimes merges
  # them into one ID and renumbers everything after it. Every later line then
  # shows one cue early, the last ID of the chunk comes back empty, and the
  # repair step happily fills that single hole. Measured on Satantango (1882
  # cues), IDs 1599-1662 ended up shifted and every check still said "passed".
  #
  # Two cheap, offline signals catch it:
  # - length shift: a translation's length tracks its own source line. When a
  #   run of translations fits the *neighbouring* source lines much better than
  #   their own, the run is shifted.
  # - duplicates: two adjacent cues with different sources but the same
  #   (non-trivial) translation — the typical trace of a repair that filled the
  #   hole left by a shift.
  class AlignmentChecker
    WINDOW = 8
    # Mean |log length ratio - median| above which a window looks off.
    MIN_DRIFT = 0.25
    # A neighbouring offset must fit at least this much better to call a shift.
    SHIFT_GAIN = 0.6
    # Short lines ("Sim.", "Não.") legitimately repeat; only flag longer ones.
    MIN_DUPLICATE_LENGTH = 20

    Issue = Struct.new(:kind, :ids, keyword_init: true) do
      def message
        range = ids.size > 1 ? "#{ids.first}-#{ids.last}" : ids.first.to_s
        case kind
        when :shift then "Possible misalignment (merged/shifted cues) around IDs #{range}"
        when :duplicate then "Adjacent cues with different sources share one translation: IDs #{ids.join(', ')}"
        when :tail_missing then "Last cue(s) of the batch came back empty (typical of a merge + renumber): IDs #{range}"
        else "Alignment issue at IDs #{range}"
        end
      end
    end

    def initialize(source_texts, translations, window: WINDOW)
      @source = source_texts
      @translations = translations
      @window = window
      @ids = source_texts.keys.sort
      @pos = @ids.each_with_index.to_h
    end

    def issues
      shift_issues + duplicate_issues + tail_missing_issues
    end

    def aligned?
      issues.empty?
    end

    # First ID from which the batch should be redone, or nil if it looks fine.
    # Interior holes alone are left to the repair step.
    def first_suspect_id
      list = issues
      return nil if list.empty?
      return @ids.first if list.any? { |i| i.kind == :tail_missing }

      first = list.flat_map(&:ids).min
      @ids[[@pos[first] - @window, 0].max]
    end

    private

    def shift_issues
      return [] if @ids.size < @window + 1

      drift = median_log_ratio
      return [] unless drift

      flagged = []
      @ids.each_cons(@window).with_index do |win, k|
        next unless win.all? { |id| translated?(id) }

        own = mean_error(win, drift) { |_, j| @ids[k + j] }
        nxt = k + @window < @ids.size ? mean_error(win, drift) { |_, j| @ids[k + j + 1] } : Float::INFINITY
        prv = k.positive? ? mean_error(win, drift) { |_, j| @ids[k + j - 1] } : Float::INFINITY

        flagged.concat(win) if own > MIN_DRIFT && [nxt, prv].min < own * SHIFT_GAIN
      end

      group(flagged.uniq.sort).map { |ids| Issue.new(kind: :shift, ids: ids) }
    end

    def duplicate_issues
      @ids.each_cons(2).filter_map do |a, b|
        ta = normalize(@translations[a])
        next if ta.length < MIN_DUPLICATE_LENGTH
        next unless ta == normalize(@translations[b])
        next if normalize(@source[a]) == normalize(@source[b])

        Issue.new(kind: :duplicate, ids: [a, b])
      end
    end

    def tail_missing_issues
      tail = @ids.reverse.take_while { |id| !translated?(id) }.reverse
      return [] if tail.empty? || tail.size == @ids.size

      [Issue.new(kind: :tail_missing, ids: tail)]
    end

    def mean_error(win, drift)
      win.each_with_index.sum do |id, j|
        src_id = yield(id, j)
        (log_ratio(@translations[id], @source[src_id]) - drift).abs
      end / win.size
    end

    def median_log_ratio
      ratios = @ids.select { |id| translated?(id) }.map { |id| log_ratio(@translations[id], @source[id]) }
      return nil if ratios.empty?

      ratios.sort[ratios.size / 2]
    end

    def log_ratio(translated, source)
      Math.log((visible_length(translated) + 1.0) / (visible_length(source) + 1.0))
    end

    def visible_length(text)
      text.to_s.gsub(/<[^>]+>/, "").strip.length
    end

    def normalize(text)
      text.to_s.gsub(/<[^>]+>/, "").gsub(/\s+/, " ").strip.downcase
    end

    def translated?(id)
      t = @translations[id]
      t && !t.to_s.strip.empty?
    end

    # Split a sorted ID list into runs of consecutive source positions.
    def group(ids)
      ids.slice_when { |a, b| @pos[b] != @pos[a] + 1 }.to_a
    end
  end
end
