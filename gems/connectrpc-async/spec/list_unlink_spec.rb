# frozen_string_literal: true

require_relative "support/perturbed_require"

# connectrpc-async clears a removed Async::List node's tail (#322,
# socketry/async#485), only while the loaded async leaves it set.
RSpec.describe "Async::List removal unlinking" do
  include PerturbedRequire

  def unlink = AsyncHelpers::INTERNAL::ListUnlink

  # Prints whether the patch is installed and the tail a removed first node keeps.
  def installed
    <<~RUBY
      list = Async::List.new
      removed = Async::List::Node.new
      list.append(removed)
      list.append(Async::List::Node.new)
      list.remove(removed)
      unlink = ConnectRPC::Async.const_get(:Internal)::ListUnlink
      puts "installed=\#{Async::List.include?(unlink)} tail=\#{removed.tail.inspect}"
    RUBY
  end

  it "installs on the loaded async, which leaves a removed node's tail set" do
    output = require_perturbed("connectrpc/async", "", after: installed)
    expect(output).to include("loaded", "installed=true tail=nil")
  end

  it "installs nothing once async itself clears a removed node's tail" do
    output = require_perturbed("connectrpc/async", <<~RUBY, after: installed)
      Async::List.class_eval do
        private def remove!(node)
          node.head.tail = node.tail
          node.tail.head = node.head
          node.head = nil
          node.tail = nil
          removed(node)
        end
      end
    RUBY
    expect(output).to include("loaded", "installed=false tail=nil")
  end

  it "installs once" do
    expect(Async::List.ancestors.count(unlink)).to eq(1)
    unlink.install
    expect(Async::List.ancestors.count(unlink)).to eq(1)
  end

  it "clears a removed task's tail, keeps its siblings linked and returns what async's removal returns" do
    list = Async::Children.new
    first, middle, last = Array.new(3) { Async::Node.new }
    [first, middle, last].each { |node| list.append(node) }
    expect(list.remove(middle)).to equal(middle)
    expect([middle.head, middle.tail, first.tail, last.head]).to eq([nil, nil, last, first])
    expect([list.to_a, list.size]).to eq([[first, last], 2])
    expect(list.shift).to equal(first)
    expect([first.tail, list.to_a]).to eq([nil, [last]])
  end

  it "keeps the tail of a node that removal linked again" do
    other = Async::List.new
    relinking = Class.new(Async::List) do
      define_method(:removed) do |node|
        super(node)
        other.append(node)
      end
      private :removed
    end
    list = relinking.new
    node = Async::List::Node.new
    list.append(node)
    list.append(Async::List::Node.new)
    list.remove(node)
    expect([node.head, node.tail, other.to_a]).to eq([other, other, [node]])
  end
end
