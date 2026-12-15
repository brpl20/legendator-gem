# Changelog

## Unreleased

### Fixed

- Silent misalignment: when the model merged two cues and renumbered the rest
  (seen on Satantango, IDs 1599-1662), every later line sat one cue early and
  the consistency check still passed. A new `AlignmentChecker` flags length
  shifts against the neighbouring source line, adjacent duplicates and holes
  at the end of a batch; the pipeline redoes the damaged part of the batch in
  smaller batches, and `ConsistencyChecker#run` now fails with the affected
  ID range. The prompt also forbids merging or splitting cues.
- Glossary failing silently without a UTF-8 locale: CLI args are forced to
  UTF-8 (`Legendator.to_utf8`), the pipeline and glossary normalise the user
  context, and a failed glossary now logs a visible warning with the reason
  (`Glossary::Result#error`).
- Line breaks lost: cues are re-wrapped to at most 2 lines of ~42 characters,
  splitting two-speaker dialogue at the dash and keeping `<i>` balanced per line.
- The CLI prints the consistency result and exits with status 2 when it fails
  (the output file is still written).

## 0.1.0

- Initial release as a Ruby gem
- `Legendator.configure` block for programmatic configuration
- `Legendator.translate` and `Legendator.translate_content` public API
- `Legendator.dry_run` and `Legendator.dry_run_content` for token estimation
- CLI executable (`bin/legendator`)
- OpenAI and OpenRouter provider support
- SRT parsing with UTF-8/BOM handling
- Token-aware chunking via tiktoken
- Structured JSON translation responses
