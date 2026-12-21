# frozen_string_literal: true

module H2Spec # rubocop:disable Metrics/ModuleLength
  GROUPS = {
    "Generic tests for HTTP/2 server" => "generic",
    "Hypertext Transfer Protocol Version 2 (HTTP/2)" => "http2",
    "HPACK: Header Compression for HTTP/2" => "hpack"
  }.freeze
  SECTION = /\A(\d+(?:\.\d+)*)\. .+\z/
  TITLE = /\A([1-9]\d*): .+\z/
  SUMMARY = /^Finished in \d+\.\d+ seconds\n(\d+) tests, (\d+) passed, 0 skipped, (\d+) failed\n\z/
  VERDICT = /^✔\ ([1-9]\d*:\ .+)$|
             ^using\ source\ address\ 127\.0\.0\.1:\d+\n
             ×\ ([1-9]\d*:\ .+)\n
             (?:Error:\ .+|
                ->\ .+\nExpected:\ .+\n
                (?:(?:\w+\ Frame.*|Connection\ closed)\n)*
                Actual:\ .+)$/x

  module_function

  def inventory(output) # rubocop:disable Metrics/MethodLength
    cases = {}
    group = section = nil
    output.each_line.map(&:strip).reject(&:empty?).each do |line|
      if GROUPS.key?(line)
        group = GROUPS.fetch(line)
        section = nil
      elsif (match = SECTION.match(line))
        section = match[1]
      else
        add_case(cases, group, section, line)
      end
    end
    raise "empty h2spec inventory" if cases.empty?

    cases
  end

  def add_case(cases, group, section, title)
    ordinal = title[TITLE, 1]
    raise "invalid h2spec case: #{title}" unless group && section && ordinal

    id = "#{group}/#{section}/#{ordinal}"
    raise "duplicate case #{id}" if cases.key?(id)

    cases[id] = title
  end

  # v2.6.0 overwrites progress with a verdict or source address. JUnit
  # calls assertion failures errors and omits ordinals. Use the console
  # titles and check the recap separately so failures count exactly once.
  def results(output, expected, code)
    summary = SUMMARY.match(output) or raise "missing h2spec summary or skipped cases"
    body, separator, recap = summary.pre_match.partition("Failures: \n")
    actual = verdicts(body, expected)
    failed = actual.select { |_, verdict| verdict == "fail" }
    check_recap(separator, recap, expected, failed)

    check_summary(summary, actual.size, failed.size, code)
    actual
  end

  def check_recap(separator, recap, expected, failed)
    raise "inconsistent failure recap" unless separator.empty? == failed.empty?
    raise "incorrect recap" if failed.any? && verdicts(recap, expected.slice(*failed.keys)) != failed
  end

  def check_summary(summary, total, failures, code)
    raise "inconsistent h2spec counts" unless summary.captures.map(&:to_i) == [total, total - failures, failures]
    raise "unexpected h2spec exit #{code.inspect}" unless code == (failures.zero? ? 0 : 1)
  end

  def verdicts(text, expected)
    outcomes = []
    titles = normalize(text).gsub(VERDICT) do
      pass, fail = Regexp.last_match.captures
      outcomes << (pass ? "pass" : "fail")
      pass || fail
    end
    verify_titles(titles, expected).zip(outcomes).to_h
  end

  def normalize(text)
    lines = text.gsub(/^ +\d+: [^\r\n]+\r/, "").lines.map(&:strip)
    raise "missing verdict" if lines.any? { |line| TITLE.match?(line) }

    lines.join("\n")
  end

  def verify_titles(titles, expected)
    found = inventory(titles)
    differences = drift(expected, found)
    raise "strict inventory mismatch: #{differences.join(', ')}" unless differences.empty?

    found.keys
  end

  # A package with an entry of its own has the same outcomes in both modes, and
  # shares none with the others. So does a target of an engine other than the
  # default, such as async-h2c-owned.
  def target_baseline(data, target)
    package, _, rest = target.partition("-")
    own = data[package] || (data.fetch(target) if rest.count("-").positive?)
    return baseline(own) if own

    baseline(data.fetch("common").merge(data.fetch(target)) { |_, common, extra| common + extra })
  end

  def baseline(data)
    raise "invalid baseline" unless data.keys.sort == %w[fail pass]

    data.each_with_object({}) do |(outcome, ids), cases|
      ids.each do |id|
        raise "invalid ID #{id}" unless %r{\A(generic|http2|hpack)/\d+(?:\.\d+)*/[1-9]\d*\z}.match?(id)
        raise "duplicate ID #{id}" if cases.key?(id)

        cases[id] = outcome
      end
    end
  end

  def drift(before, after)
    (before.keys | after.keys).filter_map do |id|
      if !before.key?(id)
        "#{id}: added (#{after[id]})"
      elsif !after.key?(id)
        "#{id}: removed (#{before[id]})"
      elsif after[id] != before[id]
        "#{id}: #{before[id]} -> #{after[id]}"
      end
    end
  end
end
