# frozen_string_literal: true

# docs/fleets.md quotes the examples that example:verify and hyper:test run, so
# an excerpt that drifts from its file would no longer be code anyone ran.
RSpec.describe "docs/fleets.md" do
  root = File.expand_path("..", __dir__)
  unindent = ->(text) { text.lines.map(&:strip).join("\n") }
  examples = Dir[File.join(root, "examples/push/*.rb")].map { |file| unindent.call(File.read(file)) }
  excerpts = File.read(File.join(root, "docs/fleets.md")).scan(/^```ruby\n(.*?)^```$/m).flatten

  it "quotes examples/push verbatim" do
    expect(excerpts).not_to be_empty
    excerpts.each { |excerpt| expect(examples).to include(a_string_including(unindent.call(excerpt).strip)) }
  end
end
