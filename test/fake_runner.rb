# Scripted command runner. Responses match on the argv prefix; unmatched calls fail loudly.
class FakeRunner
  attr_reader :calls

  def initialize(responses = {})
    @responses = responses # { ["brew", "info"] => Result | ->(argv, env){ Result } }
    @calls = []
  end

  def call(argv, env: {}, **)
    @calls << [argv, env]
    key = @responses.keys.select { |k| argv.first(k.size) == k }.max_by(&:size)
    raise "FakeRunner: no response for #{argv.inspect}" unless key

    r = @responses[key]
    r.respond_to?(:call) ? r.call(argv, env) : r
  end

  def to_proc = method(:call).to_proc

  def self.ok(out = "") = Brewfleet::Result.new(true, out, "")
  def self.fail(err, out = "") = Brewfleet::Result.new(false, out, err)
end
